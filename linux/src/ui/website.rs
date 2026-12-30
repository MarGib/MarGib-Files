//! Websites: a folder here and the one on a server that belongs to it. What differs between them, the panels that walk
//! together, and the files that go from one to the other.

use super::badge::{Mood, WebBadge};
use super::panel::Cursor;
use super::style::{background, blocking, spawn};
use super::webwindow::SiteWindow;
use super::{App, dialogs};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::folder::{Item, Way};
use margib_core::log::Area;
use margib_core::names::{date_text, grouped, now};
use margib_core::sites::{self, Site};
use margib_core::text::{t, tf};
use margib_core::www::ask::{Ask, Question};
use margib_core::www::compare::{Row, State, Survey, Theirs, check_contents, look_there, survey};
use margib_core::www::kept::How;
use margib_core::www::server::{self, Problem, connect, has_no_sftp};
use margib_core::www::site::{Books, Website};
use margib_core::www::watch::{Phase, Reason, Status, Watcher, can_watch};
use margib_core::www::work::{Job, Line, Open, Problems, Task};
use margib_core::{Cancel, disks, files};
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::mpsc::{RecvTimeoutError, channel};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// Many changes at a time are looked at once
const COLLECT: Duration = Duration::from_millis(300);
/// Contents are compared without a question up to this
const FEW: (usize, u64) = (200, 50 << 20);

/// A website that the program works with.
pub struct Web {
    pub site: RefCell<Website>,
    pub books: Arc<Books>,
    pub line: Arc<Line>,
    pub survey: RefCell<Rc<Survey>>,
    /// Nothing is said about files before the first comparison
    pub is_known: Cell<bool>,
    /// Why the last look at the server has failed
    pub problem: RefCell<Option<String>>,
    pub status: RefCell<Status>,
    watcher: RefCell<Option<Watcher>>,
    looks: RefCell<Option<Cancel>>,
    /// The look is one into the files
    compares: Cell<bool>,
    /// Files found on the server so far, while it is being looked at
    pub found: Arc<AtomicUsize>,
    waits: Cell<bool>,
    runs: Cell<bool>,
    again: Cell<bool>,
    /// Files that are on their way because of the user
    pub busy: Cell<usize>,
}

/// A folder of a panel inside of a website.
#[derive(Clone)]
pub struct Spot {
    pub web: Rc<Web>,
    pub inside: PathBuf,
    pub is_there: bool,
}

#[derive(Default)]
pub struct Webs {
    open: RefCell<Vec<Rc<Web>>>,
    opening: RefCell<Vec<String>>,
    spots: [RefCell<Option<Spot>>; 2],
    pub windows: RefCell<Vec<Rc<SiteWindow>>>,
    /// The user has answered what to do with unsent changes
    pub is_leaving: Cell<bool>,
}

/// Runs something in the window and waits for its answer in this thread.
fn in_window<T: Send + 'static, F: Future<Output = Option<T>> + 'static>(cancel: &Cancel, run: impl FnOnce(Rc<App>) -> F + Send + 'static) -> Option<T> {
    let (sender, receiver) = channel();
    glib::MainContext::default().invoke(move || {
        spawn(async move {
            if let Some(app) = App::running() {
                let _ = sender.send(run(app).await);
            }
        });
    });
    loop {
        match receiver.recv_timeout(Duration::from_millis(100)) {
            Ok(answer) => return answer,
            Err(RecvTimeoutError::Timeout) if !cancel.is_set() => {}
            Err(_) => return None,
        }
    }
}

/// Connects with what is known, and asks the user for the rest when that is allowed.
fn opener(site: &Website) -> Open {
    let (id, name, server) = (site.id.clone(), site.name.clone(), site.server.clone());
    let certificate = Arc::new(Mutex::new(site.certificate.clone()));
    let password = Arc::new(Mutex::new(None::<String>));
    Box::new(move |asks, cancel| {
        let mut known = password.lock().unwrap_or_else(|e| e.into_inner()).clone();
        if known.is_none() {
            let server = server.clone();
            known = in_window(cancel, move |app| async move { app.known_password(&server).await });
        }
        let typed = Arc::new(Mutex::new(None));
        let ask: Ask = {
            let (id, name, server) = (id.clone(), name.clone(), server.clone());
            let (certificate, typed, cancel) = (certificate.clone(), typed.clone(), cancel.clone());
            Arc::new(move |question| {
                if matches!(&question, Question::Certificate(print) if *print == *certificate.lock().unwrap_or_else(|e| e.into_inner())) {
                    return Some(String::new());
                }
                if !asks {
                    return None;
                }
                let (own, name, server) = (question.clone(), name.clone(), server.clone());
                let answer = in_window(&cancel, move |app| async move { app.ask_for_server(&name, &server, own).await })?;
                match question {
                    Question::Password => *typed.lock().unwrap_or_else(|e| e.into_inner()) = Some(answer.clone()),
                    Question::Certificate(print) => {
                        *certificate.lock().unwrap_or_else(|e| e.into_inner()) = print.clone();
                        let id = id.clone();
                        in_window(&cancel, move |app| async move {
                            app.change_website(&id, |s| s.certificate = print);
                            Some(())
                        });
                    }
                    _ => {}
                }
                Some(answer)
            })
        };
        let mut result = connect(&server, known.clone(), ask.clone(), cancel);
        // The password has been changed since then
        if asks && known.is_some() && matches!(result, Err(Problem::Login)) {
            known = None;
            result = connect(&server, None, ask, cancel);
        }
        if result.is_ok() {
            *password.lock().unwrap_or_else(|e| e.into_inner()) = typed.lock().unwrap_or_else(|e| e.into_inner()).take().or(known);
        }
        result
    })
}

impl Web {
    pub fn id(&self) -> String {
        self.site.borrow().id.clone()
    }

    pub fn count(&self, way: Way) -> usize {
        self.survey.borrow().count(|s| s.way() == way)
    }

    /// Files to send, without those that would be deleted there.
    pub fn to_send(&self) -> usize {
        self.survey.borrow().count(State::is_to_send)
    }

    pub fn is_looking(&self) -> bool {
        self.looks.borrow().is_some()
    }

    /// What is being looked at now, and how far it is.
    pub fn look(&self) -> Option<String> {
        let looks = self.looks.borrow();
        let cancel = looks.as_ref()?;
        Some(match (self.compares.get(), self.found.load(Relaxed)) {
            (true, _) => cancel.percent().map_or(t("Comparing contents…").into(), |p| format!("{} {p} %", t("Comparing contents…"))),
            (_, 0) => t("Checking the server…").into(),
            (_, found) => tf("Checking the server… files: {0}", &[&grouped(found as i64)]),
        })
    }

    async fn wait(&self) {
        while self.is_looking() {
            glib::timeout_future(Duration::from_millis(100)).await;
        }
    }

    pub fn stop_looking(&self) {
        self.looks.borrow().iter().for_each(Cancel::cancel);
    }

    pub fn watcher(&self) -> std::cell::Ref<'_, Option<Watcher>> {
        self.watcher.borrow()
    }

    fn mood(&self) -> Mood {
        match &self.status.borrow().phase {
            Phase::Stopped(_) if self.site.borrow().at_once => Mood::Paused,
            Phase::NoConnection => Mood::Lost,
            _ if self.problem.borrow().is_some() => Mood::Lost,
            _ => Mood::Fine,
        }
    }

    pub fn badge(&self) -> WebBadge {
        WebBadge {
            is_on: self.site.borrow().at_once,
            up: self.count(Way::Up),
            down: self.count(Way::Down),
            both: self.count(Way::Both),
            is_known: self.is_known.get(),
            mood: self.mood(),
        }
    }

    /// The same in words, for the hint and the screen reader.
    pub fn about(&self) -> Vec<String> {
        let site = self.site.borrow();
        let count = |way, words: &'static str| Some(self.count(way)).filter(|n| *n > 0).map(|n| tf(words, &[&n]));
        let mut lines = vec![format!("{}: {}", site.server.host, site.there.display())];
        lines.extend(self.problem.borrow().clone());
        lines.extend(self.notice().map(|(title, _)| title));
        lines.extend(count(Way::Up, "To send: {0}"));
        lines.extend(count(Way::Down, "Newer on the server: {0}"));
        lines.extend(count(Way::Both, "Need your decision: {0}"));
        lines.extend((self.survey.borrow().at > 0).then(|| tf("Server checked: {0}", &[&date_text(self.survey.borrow().at)])));
        lines.extend(site.at_once.then(|| t("Changes are sent at once.").to_string()));
        lines
    }

    /// Why nothing is sent at once now: in short, and what it means.
    pub fn notice(&self) -> Option<(String, String)> {
        let status = self.status.borrow();
        let nothing = t("Nothing was sent yet.").to_string();
        Some(match &status.phase {
            Phase::Stopped(Reason::Many(count, branches)) => {
                let branch = branches.as_ref().map(|(from, to)| tf("The Git branch has changed: {0} → {1}.", &[from, to]));
                (tf("Files changed at the same time: {0}", &[count]), branch.into_iter().chain([nothing]).collect::<Vec<_>>().join("\n"))
            }
            Phase::Stopped(Reason::Unfinished) => (t("Git has not finished joining").into(), nothing),
            Phase::Stopped(Reason::Login) => (t("Sign in to go on sending.").into(), t("The server asks for a password or a code.").into()),
            Phase::Stopped(Reason::Direct) => (t("The server does not let a file be replaced safely.").into(), t("Decide in “Compare and Send” how it should be done.").into()),
            Phase::Stopped(Reason::NoFolder) => (t("The folder of the website is not there").into(), t("Is its disk connected? Nothing is deleted on the server.").into()),
            Phase::Stopped(Reason::Server(why)) => (t("Paused").into(), why.clone()),
            Phase::NoConnection => (t("No connection").into(), t("The program tries again by itself.").into()),
            _ if status.held.values().any(|w| *w != margib_core::www::watch::Why::Gone) => {
                (tf("Files that wait for your decision: {0}", &[&status.held.len()]), t("The other ones are sent.").into())
            }
            _ => (t("The server was not checked").into(), self.problem.borrow().clone()?),
        })
    }

    /// Where the panel of the server shows this path.
    fn there_folder(&self) -> Option<PathBuf> {
        let site = self.site.borrow();
        gio::File::for_uri(&Site { folder: site.there.to_string_lossy().into_owned(), ..site.server.clone() }.uri()).path()
    }
}

/// The folder of a website that holds a path, as far below it as the path is.
fn place_in(site: &Website, path: &Path, address: Option<&Site>) -> Option<(PathBuf, bool)> {
    if let Ok(inside) = path.strip_prefix(&site.here) {
        return Some((inside.into(), false));
    }
    let server = address?;
    let is_same = Site { folder: String::new(), ..server.clone() }.address() == site.server.address();
    Path::new(if server.folder.is_empty() { "/" } else { &server.folder }).strip_prefix(&site.there).ok().filter(|_| is_same).map(|inside| (inside.into(), true))
}

impl App {
    pub fn websites(&self) -> Vec<Website> {
        self.mine.websites()
    }

    /// The website of a path and the place in it. The innermost one, when there are more.
    pub fn website_of(&self, path: &Path) -> Option<(Website, PathBuf, bool)> {
        let sites = self.websites();
        if sites.is_empty() || !path.is_absolute() {
            return None;
        }
        let address = sites::address_of(path).and_then(|a| Site::at(&a));
        let found = sites.into_iter().filter_map(|s| place_in(&s, path, address.as_ref()).map(|(inside, is_there)| (s, inside, is_there)));
        found.min_by_key(|(_, inside, _)| inside.components().count())
    }

    pub fn web(&self, id: &str) -> Option<Rc<Web>> {
        self.webs.open.borrow().iter().find(|w| w.site.borrow().id == id).cloned()
    }

    pub fn spot(&self, side: usize) -> Option<Spot> {
        self.webs.spots[side].borrow().clone()
    }

    /// The website of the active panel, or of the other one.
    pub fn web_here(&self) -> Option<Rc<Web>> {
        self.spot(self.active()).or_else(|| self.spot(1 - self.active())).map(|s| s.web)
    }

    pub async fn open_web(self: &Rc<Self>, site: &Website) -> Option<Rc<Web>> {
        loop {
            if let Some(web) = self.web(&site.id) {
                return Some(web);
            }
            if !self.webs.opening.borrow().contains(&site.id) {
                break;
            }
            glib::timeout_future(Duration::from_millis(30)).await;
        }
        self.webs.opening.borrow_mut().push(site.id.clone());
        let own = site.clone();
        let books = blocking(move || Books::open(&own)).await;
        self.webs.opening.borrow_mut().retain(|id| *id != site.id);
        let books = match books {
            Ok(Ok(books)) => Arc::new(books),
            Ok(Err(e)) => {
                self.toast(&e.to_string());
                return None;
            }
            Err(_) => return None,
        };
        let web = Rc::new(Web {
            site: RefCell::new(site.clone()),
            books,
            line: Arc::new(Line::new(site, opener(site))),
            survey: Default::default(),
            is_known: Default::default(),
            problem: Default::default(),
            status: Default::default(),
            watcher: Default::default(),
            looks: Default::default(),
            compares: Default::default(),
            found: Default::default(),
            waits: Default::default(),
            runs: Default::default(),
            again: Default::default(),
            busy: Default::default(),
        });
        self.webs.open.borrow_mut().push(web.clone());
        if site.at_once {
            self.start_watching(&web);
        }
        self.refresh_web(&web);
        Some(web)
    }

    /// Those that send at once work from the beginning, whatever the panels show. The numbers of all are for the sidebar.
    pub fn start_websites(self: &Rc<Self>) {
        let sites = self.websites();
        if sites.is_empty() {
            return;
        }
        let app = self.clone();
        spawn(async move {
            glib::timeout_future(Duration::from_millis(700)).await;
            for site in sites {
                app.open_web(&site).await;
            }
        });
    }

    /// Settings of a website, kept at once. Another server or folder begins from the start.
    pub fn change_website(self: &Rc<Self>, id: &str, change: impl FnOnce(&mut Website)) {
        let Some(web) = self.web(id) else { return };
        let mut site = web.site.borrow().clone();
        change(&mut site);
        if site == *web.site.borrow() {
            return;
        }
        self.put_website(site);
    }

    /// The same for two folders that are compared without being saved as a website.
    pub fn change_or_keep(self: &Rc<Self>, web: &Rc<Web>, change: impl FnOnce(&mut Website)) {
        let id = web.id();
        if self.websites().iter().any(|s| s.id == id) {
            return self.change_website(&id, change);
        }
        change(&mut web.site.borrow_mut());
        *web.books.theirs() = None;
    }

    pub fn put_website(self: &Rc<Self>, site: Website) {
        self.mine.put_website(&site);
        let open = self.web(&site.id);
        let Some(web) = open else { return self.show_webs() };
        let old = web.site.replace(site.clone());
        if (&old.server, &old.here, &old.there) != (&site.server, &site.here, &site.there) {
            self.close_web(&web);
            let app = self.clone();
            spawn(async move {
                app.open_web(&site).await;
                app.show_webs();
            });
            return;
        }
        if old.skip != site.skip {
            // What was on the server is not known for files that were left out until now
            *web.books.theirs() = None;
            web.survey.replace(Rc::default());
        }
        if site.at_once && (old.at_once, &old.skip, old.direct) != (site.at_once, &site.skip, site.direct) {
            self.start_watching(&web);
        } else if !site.at_once {
            web.watcher.take();
            web.status.take();
        }
        self.refresh_web(&web);
        self.show_webs();
    }

    pub fn close_web(&self, web: &Rc<Web>) {
        web.watcher.take();
        web.stop_looking();
        self.webs.open.borrow_mut().retain(|w| !Rc::ptr_eq(w, web));
        for spot in &self.webs.spots {
            if spot.borrow().as_ref().is_some_and(|s| Rc::ptr_eq(&s.web, web)) {
                spot.take();
            }
        }
        let line = web.line.clone();
        drop(blocking(move || line.close()));
    }

    /// Only the program forgets it. Both folders stay as they are.
    pub fn remove_website(self: &Rc<Self>, site: &Website) {
        if let Some(web) = self.web(&site.id) {
            self.close_web(&web);
        }
        self.mine.remove_website(&site.id);
        let own = site.clone();
        drop(blocking(move || own.erase()));
        self.show_webs();
    }

    /// The panels and the sidebar, after the list of websites has changed.
    fn show_webs(self: &Rc<Self>) {
        (0..2).for_each(|side| {
            self.find_web(side);
            self.show_web(side);
        });
        self.build_sidebar();
        self.show_tools();
    }

    // ── What differs ──

    /// Looks through the folder here again, soon, and compares it with what is known about the server.
    pub fn refresh_web(self: &Rc<Self>, web: &Rc<Web>) {
        if web.waits.replace(true) {
            return;
        }
        let (app, web) = (self.clone(), web.clone());
        glib::timeout_add_local_once(COLLECT, move || {
            web.waits.set(false);
            if web.runs.replace(true) {
                return web.again.set(true);
            }
            spawn(async move {
                let (site, books) = (web.site.borrow().clone(), web.books.clone());
                let compare = move || {
                    let mut record = books.record();
                    let theirs = books.theirs().clone();
                    if theirs.is_none() && record.sent.is_empty() || !site.here.is_dir() {
                        return None;
                    }
                    let theirs = theirs.unwrap_or_else(|| Theirs::as_sent(&record));
                    Some(survey(&site.here, &site.skip, &theirs, &mut record, &Cancel::default()))
                };
                match blocking(compare).await {
                    Ok(Some(Ok(survey))) => app.set_survey(&web, survey),
                    Ok(Some(Err(e))) => drop(web.problem.replace(Some(e.to_string()))),
                    _ => {}
                }
                web.runs.set(false);
                app.show_web_everywhere(&web);
                if web.again.replace(false) {
                    app.refresh_web(&web);
                }
            });
        });
    }

    fn set_survey(&self, web: &Rc<Web>, survey: Survey) {
        web.is_known.set(true);
        web.survey.replace(Rc::new(survey));
    }

    fn show_web_everywhere(self: &Rc<Self>, web: &Rc<Web>) {
        for side in 0..2 {
            if self.spot(side).is_some_and(|s| Rc::ptr_eq(&s.web, web)) {
                self.show_web(side);
                self.show_footer(side);
            }
        }
        self.website_changed(web);
        self.show_site_windows(web);
    }

    /// Reads the folder on the server and compares. With `asks` the user can be asked for a password.
    pub fn check_web(self: &Rc<Self>, web: &Rc<Web>, asks: bool) {
        let (app, web) = (self.clone(), web.clone());
        spawn(async move {
            app.look_at_web(&web, asks).await;
        });
    }

    /// Whether the server was looked at.
    pub async fn look_at_web(self: &Rc<Self>, web: &Rc<Web>, asks: bool) -> bool {
        if web.is_looking() {
            web.wait().await;
            return web.problem.borrow().is_none();
        }
        let cancel = Cancel::default();
        web.looks.replace(Some(cancel.clone()));
        web.found.store(0, Relaxed);
        self.show_web_everywhere(web);
        let (site, books, line, found) = (web.site.borrow().clone(), web.books.clone(), web.line.clone(), web.found.clone());
        let look = move || -> server::Result<Survey> {
            let server = line.to_look(asks, &cancel)?;
            let theirs = look_there(&site.there, &site.skip, &*server, &cancel, &mut |n| found.store(n, Relaxed))?;
            *books.theirs() = Some(theirs.clone());
            let mut survey = survey(&site.here, &site.skip, &theirs, &mut books.record(), &cancel)?;
            let (count, size) = survey.small_unchecked();
            if count > 0 && count <= FEW.0 && size <= FEW.1 {
                check_contents(&site.here, &site.there, &mut survey, &books.record, &*server, &|row| is_small(row), &cancel)?;
            }
            books.record().keep();
            Ok(survey)
        };
        let result = blocking(look).await.unwrap_or(Err(Problem::Cancelled));
        web.looks.take();
        let is_done = result.is_ok();
        match result {
            Ok(survey) => {
                web.problem.take();
                self.set_survey(web, survey);
            }
            Err(Problem::Cancelled) => {}
            Err(e) => {
                e.log(Area::Sync, &web.site.borrow().here);
                web.problem.replace(Some(e.to_string()));
            }
        }
        self.show_web_everywhere(web);
        is_done
    }

    /// Compares contents that only a download can tell about.
    pub async fn check_web_contents(self: &Rc<Self>, web: &Rc<Web>, paths: HashSet<PathBuf>) {
        web.wait().await;
        let cancel = Cancel::default();
        web.looks.replace(Some(cancel.clone()));
        web.compares.set(true);
        self.show_web_everywhere(web);
        let (site, books, line) = (web.site.borrow().clone(), web.books.clone(), web.line.clone());
        let mut survey = Survey::clone(&web.survey.borrow());
        let work = move || {
            let done = line
                .to_look(true, &cancel)
                .and_then(|server| check_contents(&site.here, &site.there, &mut survey, &books.record, &*server, &|row| paths.contains(&row.path), &cancel));
            books.record().keep();
            (survey, done)
        };
        let result = blocking(work).await;
        web.compares.set(false);
        web.looks.take();
        if let Ok((survey, done)) = result {
            self.set_survey(web, survey);
            if let Err(e) = done.or_else(|e| if matches!(e, Problem::Cancelled) { Ok(()) } else { Err(e) }) {
                e.log(Area::Sync, &web.site.borrow().here);
                dialogs::info(&self.window_of_server(&web.site.borrow().server), t("Check Contents"), &e.to_string());
            }
        }
        self.show_web_everywhere(web);
    }

    // ── In the panels ──

    /// Which website the folder of a panel belongs to.
    pub fn find_web(self: &Rc<Self>, side: usize) {
        let path = self.panel(side).path();
        let found = self.website_of(&path);
        let Some((site, inside, is_there)) = found else {
            if self.webs.spots[side].take().is_some() {
                self.show_web(side);
            }
            return;
        };
        let app = self.clone();
        let link = move |web: Rc<Web>| {
            let is_first = is_there && web.survey.borrow().at == 0 && web.problem.borrow().is_none() && !web.is_looking();
            app.webs.spots[side].replace(Some(Spot { web: web.clone(), inside, is_there }));
            app.show_web(side);
            if is_first {
                app.check_web(&web, false);
            } else if !is_there {
                app.refresh_web(&web);
            }
        };
        match self.web(&site.id) {
            Some(web) => link(web),
            None => {
                let app = self.clone();
                spawn(async move {
                    if let Some(web) = app.open_web(&site).await
                        && app.panel(side).path() == path
                    {
                        link(web);
                        app.show_footer(side);
                        app.show_tools();
                    }
                });
            }
        }
    }

    /// Signs next to the names, and the badge above the list.
    pub fn show_web(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        let spot = self.spot(side);
        self.show_badge(side);
        panel.list.set_paired(spot.is_some());
        let folder = panel.list.folder();
        let ways: HashMap<OsString, Way> = match &spot {
            Some(s) if !folder.is_list => s.web.survey.borrow().ways_in(&s.inside, s.is_there),
            _ => HashMap::new(),
        };
        let of_list = |item: &Item| {
            let spot = spot.as_ref().filter(|_| folder.is_list)?;
            let path = folder.path_of(item);
            let inside = path.strip_prefix(&spot.web.site.borrow().here).ok()?.to_path_buf();
            spot.web.survey.borrow().rows.iter().find(|r| r.here_path == inside).map(|r| r.state.way())
        };
        for item in folder.items.iter().filter(|i| !i.is_parent) {
            item.set_way(ways.get(folder.raw_name(item)).copied().or_else(|| of_list(item)).unwrap_or_default());
        }
        panel.list.refresh();
    }

    /// What the line below the list says about the website.
    pub fn web_footer(&self, side: usize) -> Option<String> {
        let Spot { web, is_there, .. } = self.spot(side)?;
        let status = web.status.borrow();
        if is_there {
            return Some(match (&status.phase, &status.last) {
                _ if web.is_looking() => web.look().unwrap_or_default(),
                (Phase::Sending(path), _) => tf("Sending {0}…", &[path]),
                (Phase::Stopped(_), _) => t("Paused: it waits for your decision").into(),
                (Phase::NoConnection, _) => t("No connection").into(),
                (_, Some((path, at))) => tf("Sent: {0}, {1}", &[&path.display(), &clock(*at)]),
                _ if web.problem.borrow().is_some() => t("The server was not checked").into(),
                _ => return None,
            });
        }
        let skipped = web.survey.borrow().skipped.len();
        let parts = [("To send: {0}", web.count(Way::Up)), ("Need your decision: {0}", web.count(Way::Both)), ("Left out: {0}", skipped)];
        let parts: Vec<String> = parts.into_iter().filter(|p| p.1 > 0).map(|(words, n)| tf(words, &[&n])).collect();
        (!parts.is_empty()).then(|| parts.join(" • "))
    }

    /// In place of free space, which a server does not tell.
    pub fn web_protocol(&self, side: usize) -> Option<String> {
        let spot = self.spot(side).filter(|s| s.is_there)?;
        let protocol = spot.web.site.borrow().server.protocol.clone();
        let protocol = if has_no_sftp(&spot.web.site.borrow().server) { "SCP".into() } else { protocol };
        Some(if protocol == "FTP" { tf("{0}, not encrypted", &[&protocol]) } else { tf("{0}, encrypted", &[&protocol]) })
    }

    /// Goes to the same folder on the other side, when both panels are in one website.
    pub fn walk_together(self: &Rc<Self>, side: usize) {
        let other = 1 - side;
        self.panel(other).set_missing(None);
        self.panel(side).set_missing(None);
        let path = self.panel(side).path();
        let Some((site, inside, is_there)) = self.website_of(&path).filter(|f| f.0.together) else { return };
        let beside = self.panel(other).path();
        let Some((_, its, _)) = self.website_of(&beside).filter(|(s, _, there)| s.id == site.id && *there != is_there) else { return };
        if its == inside {
            return;
        }
        let Some(top) = beside.ancestors().nth(its.components().count()).map(Path::to_path_buf) else { return };
        let target = if inside.as_os_str().is_empty() { top } else { top.join(&inside) };
        let app = self.clone();
        spawn(async move {
            let own = target.clone();
            let is_folder = app.work_at(&target, move || own.is_dir()).await;
            // Meanwhile one of them may have gone on
            if app.panel(side).path() != path || app.panel(other).path() != beside {
                return;
            }
            if is_folder {
                app.navigate_to(other, &target, Cursor::default());
            } else {
                let words = if is_there { "This folder is not on this computer" } else { "This folder is not on the server" };
                app.panel(other).set_missing(Some((t(words), target)));
            }
        });
    }

    /// Makes the folder that the other panel shows already.
    pub fn make_missing(self: &Rc<Self>, side: usize) {
        let Some(path) = self.panel(side).missing.take() else { return };
        self.panel(side).set_missing(None);
        let app = self.clone();
        spawn(async move {
            let own = path.clone();
            let make = move || {
                let missing: Vec<_> = own.ancestors().take_while(|p| !p.is_dir()).map(Path::to_path_buf).collect();
                missing.iter().rev().try_for_each(|p| files::make_folder(p))
            };
            match app.work_at(&path, make).await {
                Ok(()) => app.navigate_to(side, &path, Cursor::default()),
                Err(e) => dialogs::info(&app.window, t("New folder"), &e.to_string()),
            }
        });
    }

    /// Shows both folders of a website next to each other.
    pub fn show_website(self: &Rc<Self>, site: &Website) {
        let app = self.clone();
        let site = site.clone();
        spawn(async move {
            let Some(web) = app.open_web(&site).await else { return };
            app.navigate(0, &site.here);
            let there = web.there_folder().filter(|p| disks::is_attached(p));
            match there {
                Some(path) => app.navigate(1, &path),
                None if has_no_sftp(&site.server) => app.open_site_window(&web),
                None => app.open_server(1, Site { folder: site.there.to_string_lossy().into_owned(), ..site.server.clone() }.uri()),
            }
        });
    }

    // ── Signing in ──

    /// The password that was typed in this run of the program, or the one in the keyring.
    async fn known_password(self: &Rc<Self>, server: &Site) -> Option<String> {
        if server.is_anonymous() {
            return Some(String::new());
        }
        if let Some(typed) = self.servers.typed_password(&server.address()) {
            return Some(typed);
        }
        let own = server.clone();
        blocking(move || super::servers::kept_password(&own)).await.ok().flatten()
    }

    /// None is a refusal.
    async fn ask_for_server(self: &Rc<Self>, name: &str, server: &Site, question: Question) -> Option<String> {
        // Over the window that waits for the answer, or it would stay behind the main one
        let window = self.window_of_server(server);
        let ask = |prompt: String| {
            let window = window.clone();
            async move { dialogs::password(&window, name, &prompt, t("Connect"), false, "").await }
        };
        match question {
            Question::Key(print) => {
                let text = tf("Fingerprint of the key: {0}\n\nCompare it with the one that the hosting company gives.", &[&print]);
                dialogs::confirm_unlikely(&window, &tf("First connection to {0}", &[&server.host]), &text, t("Connect")).await.then(String::new)
            }
            Question::Certificate(print) => {
                let text =
                    tf("Nobody confirms that this certificate belongs to the server. Its fingerprint: {0}\n\nCompare it with the one that the hosting company gives.", &[&print]);
                dialogs::confirm_unlikely(&window, &tf("First connection to {0}", &[&server.host]), &text, t("Connect")).await.then(String::new)
            }
            Question::Password => ask(format!("{} {}", t("Password:"), server.user)).await,
            Question::Passphrase(_) => ask(t("Password of the key:").into()).await,
            Question::Other(words) => ask(words).await,
        }
    }

    // ── Sending ──

    /// Puts files into the queue. Questions that concern the whole website come at the end, and then the rest goes.
    pub fn run_web(self: &Rc<Self>, web: &Rc<Web>, title: String, how: How, tasks: Vec<(Task, Row)>) {
        let (app, web) = (self.clone(), web.clone());
        spawn(async move { app.carry_web(&web, title, how, tasks).await });
    }

    pub async fn carry_web(self: &Rc<Self>, web: &Rc<Web>, title: String, how: How, mut tasks: Vec<(Task, Row)>) {
        let mut no_copy = false;
        web.busy.set(web.busy.get() + tasks.len());
        let count = tasks.len();
        while !tasks.is_empty() {
            let mut job = Job::new(title.clone(), web.site.borrow().clone(), web.books.clone(), web.line.clone(), how, tasks.clone());
            job.allowed.no_copy = no_copy;
            let job = Arc::new(job);
            self.queue.add(job.clone());
            let work = job.clone();
            let problems: Problems = blocking(move || work.run()).await.unwrap_or_default();
            self.queue.remove_later(job.clone(), !problems.is_empty());
            let is_cancelled = job.cancel.is_set();
            self.refresh_web(web);
            self.reload_web(web);
            if is_cancelled || problems.is_empty() {
                break;
            }
            let has = |is: fn(&Problem) -> bool| problems.iter().any(|p| is(&p.1));
            // Nothing of the site may stay borrowed while a question is open: its settings can change then
            let (window, direct) = (self.window_of_server(&web.site.borrow().server), web.site.borrow().direct);
            let again = if has(|p| matches!(p, Problem::NoSwap)) && !direct {
                let text = t(
                    "This server cannot replace a file in one step. The program can write into the file itself: if the connection breaks, half of it stays there until the next attempt. The earlier version stays on this computer.",
                );
                let is_sure = dialogs::confirm_unlikely(
                    &window,
                    t("The server does not let a file be replaced safely."),
                    text,
                    t("Write into Files"),
                )
                .await;
                if is_sure {
                    self.change_website(&web.id(), |s| s.direct = true);
                }
                is_sure.then_some((|p: &Problem| matches!(p, Problem::NoSwap)) as fn(&Problem) -> bool)
            } else if has(|p| matches!(p, Problem::TooLarge)) && !no_copy {
                let names: Vec<_> = problems.iter().filter(|p| matches!(p.1, Problem::TooLarge)).map(|p| p.0.display().to_string()).collect();
                let text =
                    format!("{}\n\n{}", t("The earlier version is too large to keep it on this computer. Replace it without a copy?"), super::tools::list_of_problems(&names));
                no_copy = dialogs::confirm_unlikely(&window, &title, &text, t("Replace")).await;
                no_copy.then_some((|p: &Problem| matches!(p, Problem::TooLarge)) as fn(&Problem) -> bool)
            } else {
                None
            };
            let rest: Vec<String> = problems
                .iter()
                .filter(|p| !again.is_some_and(|is| is(&p.1)) && !matches!(p.1, Problem::NoSwap | Problem::TooLarge))
                .map(|(path, why)| format!("{}: {why}", path.display()))
                .collect();
            if !rest.is_empty() {
                dialogs::info(&window, &title, &super::tools::list_of_problems(&rest));
                if has(|p| matches!(p, Problem::Changed)) {
                    self.check_web(web, false);
                }
            }
            let Some(is) = again else { break };
            tasks.retain(|(_, row)| problems.iter().any(|(path, why)| *path == row.path && is(why)));
        }
        web.busy.set(web.busy.get().saturating_sub(count));
    }

    /// Panels that show a folder of the website read it again.
    fn reload_web(self: &Rc<Self>, web: &Rc<Web>) {
        for side in 0..2 {
            if self.spot(side).is_some_and(|s| Rc::ptr_eq(&s.web, web)) {
                self.reload(side);
            }
        }
    }

    // ── At once ──

    /// Whether it had to begin again, because the user has disconnected the server.
    pub fn restart_web(self: &Rc<Self>, web: &Rc<Web>) -> bool {
        let is_needed = web.site.borrow().at_once && web.watcher.borrow().is_none();
        if is_needed {
            web.status.take();
            self.start_watching(web);
        }
        is_needed
    }

    /// Nothing is sent to a server that the user has disconnected, until they connect it again.
    pub fn leave_webs_of(self: &Rc<Self>, server: &Path) {
        let Some(address) = sites::address_of(server) else { return };
        let webs: Vec<_> = self.webs.open.borrow().iter().filter(|w| w.site.borrow().server.address() == address).cloned().collect();
        for web in webs {
            web.stop_looking();
            if web.watcher.take().is_some() {
                web.status.replace(Status { phase: Phase::Stopped(Reason::Server(t("The server was disconnected.").into())), ..Default::default() });
            }
            let line = web.line.clone();
            drop(blocking(move || line.close()));
            self.show_web_everywhere(&web);
        }
    }

    /// Changes made while another program was in front.
    pub fn refresh_webs(self: &Rc<Self>) {
        let webs = self.webs.open.borrow().clone();
        webs.iter().for_each(|w| self.refresh_web(w));
    }

    fn start_watching(self: &Rc<Self>, web: &Rc<Web>) {
        web.watcher.take();
        let id = web.id();
        let tell = move || {
            let id = id.clone();
            glib::MainContext::default().invoke(move || {
                if let Some(app) = App::running() {
                    app.watcher_told(&id);
                }
            });
        };
        match Watcher::start(web.site.borrow().clone(), web.books.clone(), web.line.clone(), tell) {
            Ok(watcher) => drop(web.watcher.replace(Some(watcher))),
            Err(e) => self.toast(&e.to_string()),
        }
    }

    fn watcher_told(self: &Rc<Self>, id: &str) {
        let Some(web) = self.web(id) else { return };
        let Some(status) = web.watcher.borrow().as_ref().map(Watcher::status) else { return };
        let before = web.status.replace(status.clone());
        let is_sent = before.last != status.last;
        if is_sent {
            web.problem.take();
        }
        if before.phase != status.phase && matches!(status.phase, Phase::Stopped(_) | Phase::NoConnection) && !self.window.is_active() {
            self.notify_about(&web);
        }
        if matches!(status.phase, Phase::Sending(_)) {
            (0..2).for_each(|side| self.show_footer(side));
        } else {
            self.refresh_web(&web);
        }
        if is_sent {
            for side in 0..2 {
                if self.spot(side).is_some_and(|s| s.is_there && Rc::ptr_eq(&s.web, &web)) {
                    self.reload(side);
                }
            }
        }
    }

    fn notify_about(&self, web: &Web) {
        let (Some(application), Some((title, text))) = (self.window.application(), web.notice()) else { return };
        let note = gio::Notification::new(&format!("{}: {title}", web.site.borrow().name));
        note.set_body(Some(&text));
        application.send_notification(Some(&web.id()), &note);
    }

    pub fn set_at_once(self: &Rc<Self>, web: &Rc<Web>, on: bool) {
        let id = web.id();
        if !on {
            self.change_website(&id, |s| s.at_once = false);
            return self.toast(t("Changes wait until you send them."));
        }
        let (app, web) = (self.clone(), web.clone());
        spawn(async move {
            let here = web.site.borrow().here.clone();
            if !background(move || can_watch(&here)).await {
                let text = t("The folder of the website is on a server or in a cloud, where the system does not tell about changes. “Compare and Send” works.");
                return dialogs::info(&app.window_of_server(&web.site.borrow().server), t("Send Changes at Once"), text);
            }
            // Only after both sides were compared the program knows what is a change
            if web.survey.borrow().at == 0 && !app.look_at_web(&web, true).await {
                app.show_web_everywhere(&web);
                return dialogs::info(&app.window_of_server(&web.site.borrow().server), t("Send Changes at Once"), &web.problem.borrow().clone().unwrap_or_default());
            }
            let unknown = web.survey.borrow().count(|s| matches!(s, State::Unchecked | State::Differs));
            if unknown > 0 {
                app.open_site_window(&web);
                return app.toast(t("First decide about the files that differ. Then changes can be sent at once."));
            }
            app.change_website(&id, |s| s.at_once = true);
            app.toast(t("From now on every saved file goes to the server."));
        });
    }

    /// Changes of websites that send at once, which are still here.
    pub fn unsent_changes(&self) -> usize {
        self.webs.open.borrow().iter().filter(|w| w.site.borrow().at_once).map(|w| w.to_send()).sum()
    }

    /// Whether to send them before the program ends. None is to stay.
    pub async fn ask_unsent(&self, count: usize) -> Option<bool> {
        let (window, content) = dialogs::frame(&self.window, t("Not everything is on the server"), 460);
        window.set_modal(true);
        content.append(&dialogs::text(&tf("Changes that wait to be sent: {0}", &[&count])));
        let (answer, receiver) = dialogs::Answer::new(&window);
        let list = [(t("Cancel"), "button", None), (t("Close"), "button", Some(false)), (t("Send and Close"), "primary", Some(true))];
        let made = dialogs::buttons(&content, &answer, &list);
        window.present();
        made[2].grab_focus();
        receiver.await.ok()
    }

    /// The folder of a server as the panel has just read it. When it is not as it was at the last look, somebody else or
    /// another program has been there.
    pub fn notice_there(self: &Rc<Self>, side: usize) {
        let Some(Spot { web, inside, is_there: true }) = self.spot(side) else { return };
        let folder = self.panel(side).list.folder();
        let at = web.survey.borrow().at;
        if folder.is_list || folder.error.is_some() || at == 0 || now() - at < 3 || web.is_looking() || web.busy.get() > 0 || web.problem.borrow().is_some() {
            return;
        }
        let shown: HashMap<&std::ffi::OsStr, u64> =
            folder.items.iter().filter(|i| !i.is_parent && !i.is_folder && !i.is_link).map(|i| (folder.raw_name(i), i.size().max(0) as u64)).collect();
        let (hides, skip) = (!self.options().hidden, web.site.borrow().skip.clone());
        let is_different = {
            let theirs = web.books.theirs();
            let Some(theirs) = theirs.as_ref() else { return };
            let known: HashMap<&std::ffi::OsStr, u64> =
                theirs.files.values().filter(|(path, _)| path.parent() == Some(&inside)).filter_map(|(path, there)| Some((path.file_name()?, there.size))).collect();
            let is_hidden = |name: &std::ffi::OsStr| hides && name.as_encoded_bytes().starts_with(b".");
            shown.iter().any(|(name, size)| known.get(name) != Some(size) && !skip.has_within(&inside.join(name)))
                || known.keys().any(|name| !shown.contains_key(name) && !is_hidden(name))
        };
        if is_different {
            self.check_web(&web, false);
        }
    }

    /// Everything that waits, before the program ends.
    pub async fn send_all_webs(self: &Rc<Self>) {
        let webs: Vec<_> = self.webs.open.borrow().iter().filter(|w| w.site.borrow().at_once).cloned().collect();
        for web in webs {
            let rows = margib_core::www::work::to_send(&web.survey.borrow().rows);
            self.send_rows(&web, rows).await;
        }
    }

    pub async fn send_rows(self: &Rc<Self>, web: &Rc<Web>, rows: Vec<Row>) {
        if !rows.is_empty() {
            let title = tf("Sending to {0}", &[&web.site.borrow().name]);
            let tasks = rows.into_iter().map(|r| (if r.here.is_some() { Task::Send } else { Task::Delete }, r)).collect();
            self.carry_web(web, title, How::ByHand, tasks).await;
            // What was held is decided now
            if let Some(watcher) = web.watcher.borrow().as_ref() {
                watcher.go_on();
            }
        }
    }
}

pub fn is_small(row: &Row) -> bool {
    row.there.is_some_and(|t| t.size <= 2 << 20)
}

/// "14:02" today, and the date on other days.
pub fn clock(at: i64) -> String {
    let text = date_text(at);
    let today = date_text(now());
    match (text.split_once(' '), today.split_once(' ')) {
        (Some((day, time)), Some((today, _))) if day == today => time.into(),
        _ => text,
    }
}
