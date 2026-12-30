//! Git in the main window: which repository a panel is in, the signs in its list, and the commands of the menu.
//! The list never waits for Git. What Git says is added later, and moves neither the cursor nor the order.

use super::badge::{Badge, Guard};
use super::commands;
use super::dialogs::{self, Answer};
use super::gitwindow::{GitWindow, Page};
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{background, blocking, spawn};
use super::tools::{button, field};
use super::versions::{Asked, End, Versions};
use super::{App, label};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::folder::{Folder, Mark};
use margib_core::git::address::Address;
use margib_core::git::branches::{Branch, Refs};
use margib_core::git::run::{Progress, Step};
use margib_core::git::server::Sent;
use margib_core::git::status::{Change, Next, Sign, Status};
use margib_core::git::trust::{Found, Trusted};
use margib_core::git::{self, Glance, Head, Place, Problem, Reason, Repository, Unfinished};
use margib_core::names::{date_text, display_name};
use margib_core::text::{t, tf};
use margib_core::{Cancel, disks};
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

/// Changes that come close together are looked at once.
/// All of a repository that takes long is looked at only this often, or after a command
const SLOW: Duration = Duration::from_secs(300);
const COLLECT: Duration = Duration::from_millis(300);
/// So many repositories are remembered after their folders were left
const REMEMBERED: usize = 20;
/// More branches than this are only in the window
const BRANCHES_IN_MENU: usize = 20;

/// What is known about one repository. Both panels, all tabs and the Git window share it.
pub struct Repo {
    pub place: Place,
    pub glance: RefCell<Glance>,
    pub status: RefCell<Option<Rc<Status>>>,
    pub refs: RefCell<Rc<Refs>>,
    guard: Cell<Guard>,
    unfinished: Cell<Option<Unfinished>>,
    /// GitHub did not let Git in the last time
    refused: Cell<bool>,
    /// When all of a slow repository was looked at the last time
    slow_since: Cell<Option<Instant>>,
    /// A look at it is planned, is under way, and is wanted once more
    waits: Cell<bool>,
    runs: Cell<bool>,
    again: Cell<bool>,
    monitors: RefCell<Vec<gio::FileMonitor>>,
}

impl Repo {
    pub fn name(&self) -> String {
        display_name(&self.place.root)
    }

    /// The branch, or the commit when there is no branch.
    pub fn branch(&self) -> String {
        match &self.glance.borrow().head {
            Head::Branch(name) | Head::Commit(name) => name.clone(),
            Head::Unknown => self.status.borrow().as_ref().and_then(|s| s.branch.clone()).unwrap_or_else(|| "…".into()),
        }
    }

    /// Whether logging in with the browser helps after GitHub has refused. It does not help with a key.
    fn can_log_in(&self, words: &str) -> bool {
        matches!(self.glance.borrow().address, Address::GitHub(..)) && !words.contains("Permission denied (")
    }

    pub fn is_only_here(&self) -> bool {
        self.glance.borrow().address == Address::OnlyHere
    }

    /// Commits to send and to get.
    pub fn distance(&self) -> (u32, u32) {
        self.status.borrow().as_ref().and_then(|s| s.distance).unwrap_or_default()
    }

    pub fn badge(&self) -> Badge {
        let status = self.status.borrow();
        let (ahead, behind) = self.distance();
        Badge {
            branch: self.branch(),
            changes: status.as_ref().filter(|s| !s.is_partial).map(|s| s.changes.len()),
            is_large: status.as_ref().is_some_and(|s| s.is_partial),
            ahead: ahead as usize,
            behind: behind as usize,
            is_remote: matches!(self.glance.borrow().address, Address::GitHub(..) | Address::Server(..)),
            guard: self.guard.get(),
            is_past: false,
            archive: None,
            web: None,
        }
    }

    /// Where the repository lives, in words.
    fn server(&self) -> String {
        match &self.glance.borrow().address {
            Address::OnlyHere => t("Only on this computer").into(),
            Address::GitHub(owner, name) => tf("{0} on GitHub", &[&format!("{owner}/{name}")]),
            Address::Server(host, _) => host.clone(),
            Address::Folder(path) => tf("Server: folder {0}", &[path]),
        }
    }

    fn checked(&self) -> Option<String> {
        if self.is_only_here() {
            return None;
        }
        Some(self.place.last_fetch().map_or_else(|| t("The server has not been checked yet").into(), |time| tf("Server checked: {0}", &[&date_text(time)])))
    }

    /// What makes sense to do now.
    pub fn next(&self) -> Option<Next> {
        self.status.borrow().as_ref().filter(|s| !s.is_partial).and_then(|s| s.next(self.unfinished.get(), !self.is_only_here()))
    }

    pub fn is_on_github(&self) -> bool {
        matches!(self.glance.borrow().address, Address::GitHub(..))
    }

    /// The page of the repository in the internet.
    pub fn page(&self) -> Option<String> {
        self.glance.borrow().address.page().filter(|p| p.starts_with("https://"))
    }

    pub fn tip(&self) -> String {
        let why = match self.guard.get() {
            Guard::Unusual => Some(t("This repository has its own programs. Click to decide whether you trust it.").to_string()),
            Guard::Foreign => Some(t("This folder belongs to another user, so Git does not open it.").to_string()),
            Guard::None => None,
        };
        [Some(tf("Branch: {0}", &[&self.branch()])), Some(self.server()), self.checked(), why].into_iter().flatten().collect::<Vec<_>>().join("\n")
    }
}

/// The repository that a panel shows.
#[derive(Default)]
pub struct Link {
    repo: RefCell<Option<Rc<Repo>>>,
    /// The shown folder, from the folder of the repository
    inside: RefCell<PathBuf>,
    ignored: RefCell<HashSet<OsString>>,
    /// Grows with every question, so late answers are recognized
    number: Cell<u32>,
}

/// The part of the program that knows Git.
pub struct State {
    program: RefCell<Option<git::Git>>,
    /// It was looked for and is not there, or it is too old
    is_missing: Cell<bool>,
    /// The version of one that is too old
    old: Cell<Option<(u32, u32)>>,
    pub trusted: Trusted,
    known: RefCell<Vec<Rc<Repo>>>,
    windows: RefCell<Vec<Rc<GitWindow>>>,
}

impl Default for State {
    fn default() -> Self {
        State {
            program: Default::default(),
            is_missing: Default::default(),
            old: Default::default(),
            trusted: Trusted::load("git-trusted.ini"),
            known: Default::default(),
            windows: Default::default(),
        }
    }
}

/// Where a command was given. Its questions and notes appear there.
#[derive(Clone)]
pub enum Desk {
    Main,
    Window(Rc<GitWindow>),
    Versions(Rc<Versions>),
}

impl Desk {
    pub fn window(&self, app: &App) -> gtk::Window {
        match self {
            Desk::Main => app.window.clone().upcast(),
            Desk::Window(own) => own.window.clone(),
            Desk::Versions(own) => own.window.clone(),
        }
    }

    /// A short note that goes away.
    pub fn say(&self, app: &Rc<App>, text: &str) {
        match self {
            Desk::Main => app.toast(text),
            Desk::Window(own) => own.say(text),
            Desk::Versions(own) => own.say(text),
        }
    }
}

/// Passes the count of Git on to whoever waits.
pub fn counter(cancel: &Cancel) -> impl FnMut(Progress) {
    let cancel = cancel.clone();
    let mut last = 0;
    move |progress| {
        if matches!(progress.step, Step::Receiving | Step::Sending) && progress.percent > last {
            cancel.expect(100);
            cancel.advance(usize::from(progress.percent - last));
            last = progress.percent;
        }
    }
}

impl App {
    // ── Which repository ──

    /// Looks for Git itself, once at the start and when the user has installed it.
    pub fn find_git_program(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            let found = background(git::Git::find).await;
            app.git.is_missing.set(found.is_err());
            app.git.old.set(found.as_ref().err().copied().flatten());
            app.git.program.replace(found.ok());
            (0..2).for_each(|side| app.find_repo(side));
            app.show_tools();
        });
    }

    /// Outside of repositories nothing of Git is seen.
    pub fn show_git_tools(&self) {
        let is_there = self.repo().is_some() || self.seen().is_some();
        self.menus.show("Git", is_there);
        self.show_tool("gitWindow", is_there);
    }

    pub fn old_git(&self) -> Option<(u32, u32)> {
        self.git.old.get()
    }

    pub fn has_git(&self) -> bool {
        !self.git.is_missing.get()
    }

    /// The repository of the active panel.
    pub fn repo(&self) -> Option<Rc<Repo>> {
        self.repo_of(self.active())
    }

    pub fn repo_of(&self, side: usize) -> Option<Rc<Repo>> {
        self.panel(side).git.repo.borrow().clone()
    }

    /// Whether commands of Git can be used in the active panel.
    pub fn can_git(&self) -> bool {
        self.has_git() && self.repo().is_some()
    }

    pub fn repository(&self, repo: &Repo) -> Option<Repository> {
        self.repository_at().map(|make| make(repo.place.clone()))
    }

    /// Makes repositories, also in the background. None without Git.
    pub fn git_program(&self) -> Option<git::Git> {
        self.git.program.borrow().clone()
    }

    pub fn repository_at(&self) -> Option<impl Fn(Place) -> Repository + Clone + Send + 'static> {
        let (program, trusted) = (self.git.program.borrow().clone()?, self.git.trusted.clone());
        Some(move |place| Repository::new(place, program.clone(), trusted.clone()))
    }

    /// A repository that was seen before is shown together with the folder, and checked right after.
    pub fn guess_repo(self: &Rc<Self>, side: usize, path: &Path) {
        let known = self.git.known.borrow().iter().filter(|r| path.starts_with(&r.place.root)).max_by_key(|r| r.place.root.as_os_str().len()).cloned();
        let found = known.filter(|_| self.options().git).and_then(|repo| path.strip_prefix(&repo.place.root).ok().map(|inside| (repo.clone(), inside.to_path_buf())));
        self.link_repo(side, found);
        if side == self.active() {
            self.show_tools();
        }
    }

    pub fn find_repo(self: &Rc<Self>, side: usize) {
        let link = &self.panel(side).git;
        link.number.set(link.number.get() + 1);
        if !self.options().git {
            return self.link_repo(side, None);
        }
        let (app, number, path) = (self.clone(), link.number.get(), self.panel(side).path());
        spawn(async move {
            let look = move || {
                let place = git::find(&path)?;
                Some((place.relative(&path)?, place.glance(), place))
            };
            let found = blocking(look).await.ok().flatten();
            if app.panel(side).git.number.get() != number {
                return;
            }
            let found = found.map(|(inside, glance, place)| (app.repo_at(place, glance), inside));
            let repo = found.as_ref().map(|f| f.0.clone());
            app.link_repo(side, found);
            if let Some(repo) = repo {
                app.refresh_repo(&repo);
            }
        });
    }

    pub fn repo_at(self: &Rc<Self>, place: Place, glance: Glance) -> Rc<Repo> {
        let mut known = self.git.known.borrow_mut();
        if let Some(at) = known.iter().position(|r| r.place == place) {
            // The latest one is the last one
            let repo = known.remove(at);
            repo.glance.replace(glance);
            known.push(repo.clone());
            return repo;
        }
        if known.len() >= REMEMBERED {
            known.remove(0);
        }
        let repo = Rc::new(Repo {
            place,
            glance: RefCell::new(glance),
            status: Default::default(),
            refs: Default::default(),
            guard: Default::default(),
            unfinished: Default::default(),
            refused: Default::default(),
            slow_since: Default::default(),
            waits: Default::default(),
            runs: Default::default(),
            again: Default::default(),
            monitors: Default::default(),
        });
        known.push(repo.clone());
        repo
    }

    fn link_repo(self: &Rc<Self>, side: usize, found: Option<(Rc<Repo>, PathBuf)>) {
        let panel = self.panel(side);
        let (repo, inside) = found.map_or((None, PathBuf::new()), |(repo, inside)| (Some(repo), inside));
        let was = panel.git.repo.replace(repo.clone());
        let is_same = match (&was, &repo) {
            (Some(a), Some(b)) => Rc::ptr_eq(a, b),
            (a, b) => a.is_none() && b.is_none(),
        };
        if panel.git.inside.replace(inside.clone()) != inside || !is_same {
            panel.git.ignored.borrow_mut().clear();
        }
        if !is_same {
            self.watch_repos();
        }
        if repo.is_some() || !is_same {
            self.show_repo(side);
            self.show_footer(side);
        }
        if side == self.active() && !is_same {
            self.show_tools();
        }
    }

    /// Only repositories on the screen are watched.
    pub fn watch_repos(self: &Rc<Self>) {
        for repo in self.git.known.borrow().iter() {
            let is_shown = (0..2).any(|side| self.repo_of(side).is_some_and(|r| Rc::ptr_eq(&r, repo))) || self.git.windows.borrow().iter().any(|w| Rc::ptr_eq(&w.repo, repo));
            let is_shown = is_shown || self.versions.borrow().as_ref().is_some_and(|v| Rc::ptr_eq(&v.repo(), repo));
            if !is_shown {
                repo.monitors.take();
            } else if repo.monitors.borrow().is_empty() && disks::is_built_in(&repo.place.own) {
                let mut folders = vec![repo.place.own.clone(), repo.place.common.clone(), repo.place.common.join("refs/heads")];
                folders.dedup();
                let monitor = |folder: PathBuf| {
                    let monitor = gio::File::for_path(folder).monitor_directory(gio::FileMonitorFlags::NONE, gio::Cancellable::NONE).ok()?;
                    let (app, repo) = (Rc::downgrade(self), Rc::downgrade(repo));
                    monitor.connect_changed(move |_, file, _, _| {
                        // Locks come and go around every change
                        let is_lock = file.basename().is_some_and(|n| n.extension().is_some_and(|e| e == "lock"));
                        if let (Some(app), Some(repo), false) = (app.upgrade(), repo.upgrade(), is_lock) {
                            app.refresh_repo(&repo);
                        }
                    });
                    Some(monitor)
                };
                repo.monitors.replace(folders.into_iter().filter_map(monitor).collect());
            }
        }
    }

    // ── What has changed ──

    /// The user came back to the window, and may have worked with Git elsewhere.
    pub fn refresh_repos(self: &Rc<Self>) {
        for repo in [self.repo_of(0), self.repo_of(1)].into_iter().flatten() {
            self.refresh_repo(&repo);
        }
    }

    pub fn refresh_repo(self: &Rc<Self>, repo: &Rc<Repo>) {
        if repo.waits.replace(true) {
            return;
        }
        let is_first = repo.status.borrow().is_none() && !repo.runs.get();
        let (app, repo) = (self.clone(), repo.clone());
        glib::timeout_add_local_once(if is_first { Duration::ZERO } else { COLLECT }, move || {
            repo.waits.set(false);
            if repo.runs.replace(true) {
                return repo.again.set(true);
            }
            spawn(async move {
                app.read_repo(&repo).await;
                repo.runs.set(false);
                if repo.again.replace(false) {
                    app.refresh_repo(&repo);
                }
            });
        });
    }

    async fn read_repo(self: &Rc<Self>, repo: &Rc<Repo>) {
        let Some(repository) = self.repository(repo) else { return };
        let shown = [self.active(), 1 - self.active()].into_iter().find(|side| self.repo_of(*side).is_some_and(|r| Rc::ptr_eq(&r, repo)));
        let folder = shown.map(|side| self.panel(side).git.inside.borrow().clone()).unwrap_or_default();
        let is_slow = repo.slow_since.get().is_some_and(|time| time.elapsed() < SLOW);
        let look =
            move || (repository.place.glance(), if is_slow { repository.status_of(&folder) } else { repository.status(&folder) }, repository.refs(), repository.place.unfinished());
        let Ok((glance, status, refs, unfinished)) = blocking(look).await else { return };
        repo.glance.replace(glance);
        repo.unfinished.set(unfinished);
        repo.guard.set(match &status {
            Err(Problem::NotTrusted(_)) => Guard::Unusual,
            Err(Problem::Git(Reason::NotOwner, _)) => Guard::Foreign,
            _ => Guard::None,
        });
        repo.refs.replace(Rc::new(refs.unwrap_or_default()));
        if !is_slow {
            repo.slow_since.set(status.as_ref().is_ok_and(|s| s.is_partial).then(Instant::now));
        }
        match status {
            Ok(status) => drop(repo.status.replace(Some(Rc::new(status)))),
            Err(_) if repo.guard.get() != Guard::None => drop(repo.status.take()),
            Err(_) => {}
        }
        self.project_changed(repo);
        for side in 0..2 {
            if self.repo_of(side).is_some_and(|r| Rc::ptr_eq(&r, repo)) {
                self.show_repo(side);
                self.show_footer(side);
                self.read_ignored(side);
            }
        }
        let windows: Vec<_> = self.git.windows.borrow().iter().filter(|w| Rc::ptr_eq(&w.repo, repo)).cloned().collect();
        windows.iter().for_each(|w| w.show_status());
        let versions = self.versions.borrow().clone();
        if let Some(versions) = versions.filter(|v| Rc::ptr_eq(&v.repo(), repo)) {
            versions.refresh();
        }
    }

    /// Asks which names in the list Git passes over.
    fn read_ignored(self: &Rc<Self>, side: usize) {
        let link = &self.panel(side).git;
        let folder = self.panel(side).list.folder();
        let Some(repo) = link.repo.borrow().clone().filter(|r| r.guard.get() == Guard::None && !folder.is_list && self.options().git_ignored) else { return };
        let Some(repository) = self.repository(&repo) else { return };
        let (app, inside, number) = (self.clone(), link.inside.borrow().clone(), link.number.get());
        spawn(async move {
            let ask = move || repository.ignored(&inside, folder.items.iter().filter(|i| !i.is_parent).map(|i| folder.raw_name(i).to_os_string()));
            let Ok(Ok(names)) = blocking(ask).await else { return };
            let link = &app.panel(side).git;
            if link.number.get() == number && *link.ignored.borrow() != names {
                link.ignored.replace(names);
                app.show_repo(side);
            }
        });
    }

    /// What stands after the path: a branch, or what is known about an archive, a version of the past or a website.
    pub fn show_badge(&self, side: usize) {
        let missing =
            |own: Badge| Badge { branch: t(if self.old_git().is_some() { "Git is too old" } else { "Install Git" }).into(), is_remote: own.is_remote, ..Badge::default() };
        let (badge, tip) = match self.repo_of(side) {
            Some(repo) if self.has_git() => (Some(repo.badge()), repo.tip()),
            Some(repo) => (Some(missing(repo.badge())), String::new()),
            None => match self.spot(side).filter(|s| s.is_there) {
                Some(spot) => (Some(Badge { web: Some(spot.web.badge()), ..Badge::default() }), spot.web.about().join("\n")),
                None => (self.archive_badge(side).or_else(|| self.past_badge(side)), String::new()),
            },
        };
        self.panel(side).path_bar.set_badge(badge, &tip);
    }

    pub fn has_web_badge(&self, side: usize) -> bool {
        self.repo_of(side).is_none() && self.spot(side).is_some_and(|s| s.is_there)
    }

    /// The badge and the signs of a panel, from what is known now.
    pub fn show_repo(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        let repo = self.repo_of(side);
        self.show_git_tools();
        self.show_badge(side);
        panel.list.set_versioned(repo.is_some());
        let folder = panel.list.folder();
        let status = repo.as_ref().and_then(|r| r.status.borrow().clone());
        let sign = |sign: Sign| match sign {
            Sign::Inside => Mark::Inside,
            Sign::Changed => Mark::Changed,
            Sign::New => Mark::New,
            Sign::Renamed => Mark::Renamed,
            Sign::Conflict => Mark::Conflict,
            Sign::Deleted => Mark::None,
        };
        if let (Some(repo), Some(status), true) = (&repo, &status, folder.is_list) {
            // Files of many folders: each is looked for by its path, or is in a new folder
            let changes: HashMap<&Path, &Change> = status.changes.iter().map(|c| (c.path.as_path(), c)).collect();
            for item in folder.items.iter() {
                let path = folder.path_of(item);
                let own = path.strip_prefix(&repo.place.root).ok().filter(|_| !changes.is_empty());
                let of = |path: &Path| {
                    changes.get(path).map(|c| sign(c.sign)).or_else(|| path.ancestors().skip(1).any(|a| changes.get(a).is_some_and(|c| c.is_folder)).then_some(Mark::New))
                };
                item.set_mark(own.and_then(of).unwrap_or_default());
            }
        } else {
            let signs = status.map(|s| s.signs_in(&panel.git.inside.borrow())).unwrap_or_default();
            let ignored = panel.git.ignored.borrow();
            let dims = self.options().git_ignored;
            for item in folder.items.iter().filter(|i| !i.is_parent) {
                let name = folder.raw_name(item);
                let mark = if dims && ignored.contains(name) { Mark::Ignored } else { signs.get(name).map(sign).unwrap_or_default() };
                item.set_mark(mark);
            }
        }
        panel.list.refresh();
    }

    /// What the line below the list says about Git.
    pub fn git_footer(&self, side: usize) -> Option<String> {
        let repo = self.repo_of(side)?;
        let status = repo.status.borrow();
        let status = status.as_ref()?;
        let conflicts = status.changes.iter().filter(|c| c.sign == Sign::Conflict).count();
        if conflicts > 0 {
            return Some(tf("Git: files with a conflict: {0}", &[&conflicts]));
        }
        if repo.unfinished.get().is_some() {
            return Some(t("Git: something is not finished yet").into());
        }
        if !status.changes.is_empty() && !status.is_partial {
            return Some(tf("Changed in Git: {0}", &[&status.changes.len()]));
        }
        repo.is_only_here().then(|| t("Git: only on this computer").into())
    }

    // ── Running Git ──

    /// Runs a command in the background. Questions about trust are asked on the way, and errors are explained.
    /// `note` is for what takes longer and can be cancelled.
    pub async fn run_git<T: Send + 'static>(
        self: &Rc<Self>,
        desk: &Desk,
        repo: &Rc<Repo>,
        title: &str,
        note: Option<&str>,
        run: impl Fn(&Repository, &Cancel) -> git::Result<T> + Clone + Send + 'static,
    ) -> Option<T> {
        loop {
            let Some(repository) = self.repository(repo) else {
                self.offer_git(&desk.window(self));
                return None;
            };
            let cancel = Cancel::default();
            let is_over = Rc::new(Cell::new(false));
            let number = note.map(|note| self.show_work(desk, note, &cancel, &is_over));
            let (run, own, stop) = (run.clone(), repository.clone(), cancel.clone());
            let result = blocking(move || run(&own, &stop)).await;
            is_over.set(true);
            if let Some(number) = number {
                self.hide_work(desk, number);
            }
            match result {
                Ok(Ok(done)) => return Some(done),
                Ok(Err(Problem::NotTrusted(found))) => {
                    if !ask_trust(&desk.window(self), repo, &found).await {
                        return None;
                    }
                    if let Err(e) = repository.trust(&found) {
                        dialogs::info(&desk.window(self), title, &e.to_string());
                        return None;
                    }
                    self.refresh_repo(repo);
                }
                Ok(Err(Problem::Cancelled)) => {
                    desk.say(self, t("Cancelled"));
                    return None;
                }
                Ok(Err(Problem::Git(Reason::Login, words))) if repo.can_log_in(&words) => {
                    repo.refused.set(true);
                    if !self.log_in_to_github(&desk.window(self), &repo.place.root).await {
                        return None;
                    }
                    repo.refused.set(false);
                }
                Ok(Err(problem)) => {
                    self.explain(desk, repo, title, problem);
                    self.refresh_repo(repo);
                    return None;
                }
                Err(_) => return None,
            }
        }
    }

    pub fn show_work(self: &Rc<Self>, desk: &Desk, note: &str, cancel: &Cancel, is_over: &Rc<Cell<bool>>) -> u32 {
        let number = match desk {
            Desk::Main => {
                let number = self.show_note(&tf("{0}   Esc cancels", &[&note]));
                self.works.borrow_mut().push((number, cancel.clone()));
                number
            }
            Desk::Window(own) => {
                own.show_work(note, Some(cancel));
                0
            }
            Desk::Versions(_) => 0,
        };
        let (app, desk, plain) = (self.clone(), desk.clone(), note.trim_end_matches('…').to_string());
        let (cancel, is_over) = (cancel.clone(), is_over.clone());
        glib::timeout_add_local(Duration::from_millis(250), move || {
            if is_over.get() {
                return glib::ControlFlow::Break;
            }
            if let Some(percent) = cancel.percent() {
                let text = format!("{plain}: {percent} %");
                match &desk {
                    Desk::Main => app.change_note(number, &tf("{0}   Esc cancels", &[&text])),
                    Desk::Window(own) => own.show_work(&text, Some(&cancel)),
                    Desk::Versions(_) => {}
                }
            }
            glib::ControlFlow::Continue
        });
        number
    }

    pub fn hide_work(&self, desk: &Desk, number: u32) {
        match desk {
            Desk::Main => {
                self.works.borrow_mut().retain(|w| w.0 != number);
                self.hide_note(number);
            }
            Desk::Window(own) => own.show_work("", None),
            Desk::Versions(_) => {}
        }
    }

    /// After a command, and when the user asks: all of it, however long that takes.
    pub fn read_whole_repo(self: &Rc<Self>, repo: &Rc<Repo>) {
        repo.slow_since.set(None);
        self.refresh_repo(repo);
    }

    /// After a command that changed the repository, and perhaps its files.
    pub fn repo_changed(self: &Rc<Self>, repo: &Rc<Repo>) {
        repo.slow_since.set(None);
        self.refresh_repo(repo);
        for side in 0..2 {
            if self.repo_of(side).is_some_and(|r| Rc::ptr_eq(&r, repo)) && !self.panel(side).list.folder().is_list {
                self.reload(side);
            }
        }
    }

    // ── Explaining ──

    /// Tells what went wrong and what can be done about it.
    fn explain(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, title: &str, problem: Problem) {
        self.explain_with(desk, repo, title, problem, None);
    }

    /// The same with one more way out.
    fn explain_with(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, title: &str, problem: Problem, more: Option<Way>) {
        let window = desk.window(self);
        let (app, own) = (self.clone(), repo.clone());
        let terminal: Way = (t("Terminal"), Box::new(move || app.terminal_in(&own.place.root, "")));
        let (text, command, details, mut ways) = match problem {
            Problem::Cancelled | Problem::NotTrusted(_) => return,
            Problem::Conflict => {
                self.repo_changed(repo);
                return GitWindow::open(self, repo, Page::Conflicts);
            }
            Problem::TooLong => (t("Git did not answer in time.").to_string(), None, String::new(), vec![]),
            Problem::Other(e) => (e.to_string(), None, String::new(), vec![]),
            Problem::ChangedMeanwhile(file) => {
                (tf("{0} has changed in the meantime. Look at the changes and choose the parts again.", &[&file.display()]), None, String::new(), vec![])
            }
            Problem::Unfinished(what) => {
                let name = match what {
                    Unfinished::Merge => "merge",
                    Unfinished::Rebase => "rebase",
                    Unfinished::CherryPick => "cherry-pick",
                    Unfinished::Revert => "revert",
                    Unfinished::Bisect => "bisect",
                };
                (tf("Another program has begun something here that is not finished ({0}). Finish it in the terminal first.", &[&name]), None, String::new(), vec![terminal])
            }
            Problem::WouldOverwrite(files) => {
                let (app, own) = (self.clone(), repo.clone());
                let changes: Way = (t("Changes and Commit…"), Box::new(move || GitWindow::open(&app, &own, Page::Changes)));
                let names: Vec<String> = files.iter().map(|f| f.to_string_lossy().into_owned()).collect();
                let mut text =
                    t("Your changes in these files would be lost, so nothing was done. Commit them first.").to_string() + "\n\n" + &names[..names.len().min(8)].join("\n");
                // Many names go to the details
                let details = if names.len() > 8 { names.join("\n") } else { String::new() };
                if !details.is_empty() {
                    text += "\n…";
                }
                (text, None, details, vec![changes])
            }
            Problem::Git(reason, details) => {
                let is_github = matches!(repo.glance.borrow().address, Address::GitHub(..));
                let (text, command) = match reason {
                    Reason::NotOwner => {
                        let command = format!("git config --global --add safe.directory {}", glib::shell_quote(&repo.place.root).to_string_lossy());
                        (t("This folder belongs to another user, so Git does not open it. If you trust it, run this command in the terminal:"), Some(command))
                    }
                    Reason::Busy => (t("Another program is using this repository now. Try again in a moment."), None),
                    Reason::Login if is_github => (
                        t("GitHub does not know the SSH key of this computer. Add it on the page with keys, and check it in the terminal:"),
                        Some("ssh -T git@github.com".to_string()),
                    ),
                    Reason::Login => (t("The server did not let Git in. Log in once in the terminal, for example with git fetch."), Some("git fetch".into())),
                    Reason::ServerKey => (t("Git does not know the key of this server yet, or the key has changed. Check it in the terminal:"), Some("git fetch".into())),
                    Reason::Unreachable => (t("The server cannot be reached. Check the connection with the internet."), None),
                    Reason::Behind => (t("The server has changes that you do not have yet. Pull them first."), None),
                    Reason::BothSides => (t("There are different changes on the server and on this computer."), None),
                    Reason::Sent => (t("The server has these commits already, so they are not changed any more. Use Merge."), None),
                    Reason::HasMerges => (t("Branches are joined among these commits, and that would be lost. Use Merge."), None),
                    Reason::Refused => (t("The server did not accept the changes."), None),
                    Reason::NoAuthor => (t("Git does not know your name yet."), None),
                    Reason::NoServer => (t("This branch has no server yet."), None),
                    Reason::Gone => (t("There is no repository at the address of the server any more. It may have been moved or deleted, or its disk is not attached."), None),
                    Reason::Unknown => (t("Git could not do it."), None),
                };
                let mut ways = if command.is_some() { vec![terminal] } else { vec![] };
                if reason == Reason::Login && is_github {
                    let app = self.clone();
                    ways.push((t("Keys on GitHub"), Box::new(move || app.open_link("https://github.com/settings/keys"))));
                }
                (text.to_string(), command, details, ways)
            }
        };
        ways.extend(more);
        tell(&window, title, &text, command.as_deref(), &details, ways);
    }

    pub fn explain_unfinished(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, what: Unfinished) {
        self.explain(desk, repo, "Git", Problem::Unfinished(what));
    }

    /// Git of the system is needed, and the user installs it.
    // ── The menu of the badge ──

    pub fn show_repo_menu(self: &Rc<Self>, side: usize, at: gdk::Rectangle) {
        let place = (f64::from(at.x()), f64::from(at.y() + at.height()));
        let Some(repo) = self.repo_of(side) else { return self.choose_version(Some(place)) };
        if !self.has_git() {
            return self.offer_git(self.window.upcast_ref());
        }
        if repo.guard.get() != Guard::None {
            // The command itself finds out what is wrong, and asks or explains
            let app = self.clone();
            spawn(async move {
                if app.run_git(&Desk::Main, &repo, "Git", None, |r, _| r.status(Path::new(""))).await.is_some() {
                    app.refresh_repo(&repo);
                }
            });
            return;
        }
        let mut list = vec![Entry::Head(self.repo_head(&repo, &Desk::Main))];
        if repo.refused.get() {
            let (app, own) = (self.clone(), repo.clone());
            let log_in = move || {
                let (app, repo) = (app.clone(), own.clone());
                spawn(async move {
                    if app.log_in_to_github(app.window.upcast_ref(), &repo.place.root).await {
                        repo.refused.set(false);
                        app.git_fetch(Desk::Main, repo);
                    }
                });
            };
            list.push(Entry::Choice(Choice { symbol: "person", ..Choice::new(t("Log In to GitHub…"), || false, log_in) }));
        }
        list.extend(commands::menu(self, "Git").into_iter().filter(|e| !matches!(e, Entry::Command(c) if matches!(c.id, "gitFetch" | "gitPull" | "gitPush"))));
        menu::popup(self, &self.panel(side).path_bar, Some(place), list);
    }

    pub fn repo_head(self: &Rc<Self>, repo: &Rc<Repo>, desk: &Desk) -> gtk::Widget {
        let head = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["repohead"]).build();
        let title = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        title.append(&Icon::new(if repo.badge().is_remote { "cloud" } else { "computer" }, 16));
        title.append(&label(&repo.server(), "repotitle"));
        head.append(&title);
        let (ahead, behind) = repo.distance();
        let changes = repo.status.borrow().as_ref().map(|s| if s.is_partial { t("large repository").into() } else { tf("changed files: {0}", &[&s.changes.len()]) });
        let first = [Some(tf("Branch: {0}", &[&repo.branch()])), changes].into_iter().flatten().collect::<Vec<_>>().join(" • ");
        let lines = [Some(first), (ahead > 0).then(|| tf("Commits to send: {0}", &[&ahead])), (behind > 0).then(|| tf("Commits to pull: {0}", &[&behind])), repo.checked()];
        for line in lines.into_iter().flatten() {
            head.append(&label(&line, "small"));
        }
        if !repo.is_only_here() {
            let line = gtk::Box::builder().spacing(8).homogeneous(true).margin_top(6).build();
            for (id, _) in SERVER {
                let (app, desk, own) = (self.clone(), desk.clone(), repo.clone());
                let made = server_button(repo, id, move || match id {
                    "gitFetch" => app.git_fetch(desk.clone(), own.clone()),
                    "gitPull" => app.git_pull(desk.clone(), own.clone()),
                    _ => app.git_push(desk.clone(), own.clone()),
                });
                made.connect_clicked(|b| {
                    if let Some(menu) = b.ancestor(gtk::Popover::static_type()).and_downcast::<gtk::Popover>() {
                        menu.popdown();
                    }
                });
                line.append(&made);
            }
            head.append(&line);
        }
        head.upcast()
    }

    pub fn branch_menu(self: &Rc<Self>) -> Entry {
        match self.repo().filter(|_| self.has_git()) {
            Some(repo) => self.branch_list(&repo, &Desk::Main),
            None => Entry::Group("gitWindow", t("Branch").into(), Vec::new()),
        }
    }

    pub fn branch_list(self: &Rc<Self>, repo: &Rc<Repo>, desk: &Desk) -> Entry {
        let mut list = Vec::new();
        {
            for branch in repo.refs.borrow().here.iter().take(BRANCHES_IN_MENU) {
                let (is_current, app, repo, own, desk) = (branch.is_current, self.clone(), repo.clone(), branch.clone(), desk.clone());
                list.push(Entry::Choice(Choice::new(&branch.name, move || is_current, move || app.switch_branch(&desk, &repo, &own))));
            }
            list.push(Entry::Line);
            let (app, own, desk) = (self.clone(), repo.clone(), desk.clone());
            list.push(Entry::Choice(Choice { symbol: "plus", ..Choice::new(t("New Branch…"), || false, move || app.new_branch(&desk, &own, None)) }));
            let (app, repo) = (self.clone(), repo.clone());
            list.push(Entry::Choice(Choice { symbol: "gitWindow", ..Choice::new(t("All Branches…"), || false, move || GitWindow::open(&app, &repo, Page::Branches)) }));
        }
        Entry::Group("gitWindow", t("Branch").into(), list)
    }

    // ── Commands ──

    pub fn open_git(self: &Rc<Self>) {
        match self.repo() {
            Some(repo) if self.has_git() => GitWindow::open(self, &repo, Page::Changes),
            Some(_) => self.offer_git(self.window.upcast_ref()),
            None => self.open_git_of_past(),
        }
    }

    /// The item with the cursor, or the shown folder: its path in the repository, and whether it is a file.
    fn git_item(&self) -> Option<(Rc<Repo>, PathBuf, bool)> {
        let repo = self.repo()?;
        let folder = self.list().folder();
        let item = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent);
        let path = item.map_or_else(|| self.panel(self.active()).path(), |i| folder.path_of(i));
        let inside = repo.place.relative(&path)?;
        Some((repo, inside, item.is_some_and(|i| !i.is_folder)))
    }

    pub fn show_git_diff(self: &Rc<Self>) {
        if let Some(seen) = self.seen() {
            return self.compare_past(seen);
        }
        let Some((repo, path, is_file)) = self.git_item() else { return };
        let folder = self.list().folder();
        let selected: Vec<_> = self.list().selected().into_iter().filter_map(|i| repo.place.relative(&folder.path_of(&folder.items[i as usize]))).collect();
        if selected.len() > 1 {
            return self.compare_versions(&repo, Asked { before: End::last(), after: End::disk(), paths: selected, file: None, note: String::new() });
        }
        let is_changed = repo
            .status
            .borrow()
            .as_ref()
            .is_none_or(|s| s.changes.iter().any(|c| c.path == path || path.starts_with(&c.path) && c.is_folder || !is_file && c.path.starts_with(&path)));
        if is_changed {
            // The whole repository when it was asked for the folder of all of it
            let paths = if path.as_os_str().is_empty() { Vec::new() } else { vec![path] };
            self.compare_versions(&repo, Asked { before: End::last(), after: End::disk(), paths, file: None, note: String::new() });
        } else {
            self.toast(t("Nothing has changed here since the last commit."));
        }
    }

    pub fn show_git_history(self: &Rc<Self>) {
        if let Some(seen) = self.seen() {
            return self.show_past_history(seen);
        }
        if let Some((repo, path, is_file)) = self.git_item() {
            GitWindow::open(self, &repo, Page::History(path, is_file));
        }
    }

    pub fn show_only_changed(self: &Rc<Self>) {
        let Some(repo) = self.repo() else { return };
        let (app, side) = (self.clone(), self.active());
        spawn(async move {
            let look = |r: &Repository, _: &Cancel| {
                let status = r.with_new_files(r.status(Path::new(""))?)?;
                Ok(Folder::of_files(&r.place.root, status.changes.iter().filter(|c| c.sign != Sign::Deleted).map(|c| &c.path)))
            };
            let Some(list) = app.run_git(&Desk::Main, &repo, t("Show Only Changed Files"), None, look).await else { return };
            if list.items.is_empty() {
                app.toast(t("Nothing has changed here since the last commit."));
            } else {
                app.show_results(side, list, "Changed Files");
                app.show_repo(side);
            }
        });
    }

    pub fn git_fetch(self: &Rc<Self>, desk: Desk, repo: Rc<Repo>) {
        let app = self.clone();
        spawn(async move {
            let fetch = |r: &Repository, cancel: &Cancel| r.fetch(cancel, &mut counter(cancel));
            if app.run_git(&desk, &repo, t("Check Server"), Some(t("Checking the server…")), fetch).await.is_some() {
                desk.say(&app, t("The server was checked."));
                app.read_whole_repo(&repo);
            }
        });
    }

    pub fn git_pull(self: &Rc<Self>, desk: Desk, repo: Rc<Repo>) {
        let app = self.clone();
        spawn(async move {
            let pull = |r: &Repository, cancel: &Cancel| {
                let last = r.last_step()?;
                match r.pull(cancel, &mut counter(cancel)) {
                    Err(Problem::Git(Reason::BothSides, _)) => Ok(None),
                    done => done.and_then(|()| Ok(Some(r.last_step()? != last))),
                }
            };
            let done = app.run_git(&desk, &repo, t("Pull"), Some(t("Pulling changes…")), pull).await;
            if done == Some(None) {
                return app.join_both_sides(&desk, &repo).await;
            }
            if let Some(Some(is_new)) = done {
                let done = t("You have the latest version.");
                match &desk {
                    Desk::Window(own) if is_new => own.say_done(done),
                    _ => desk.say(&app, done),
                }
                app.repo_changed(&repo);
            }
        });
    }

    pub fn git_push(self: &Rc<Self>, desk: Desk, repo: Rc<Repo>) {
        let app = self.clone();
        spawn(async move { app.push_now(&desk, &repo).await });
    }

    pub async fn push_now(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>) {
        let push = |r: &Repository, cancel: &Cancel| {
            let target = r.target()?;
            Ok((r.push(cancel, &mut counter(cancel))?, target))
        };
        let Some((sent, target)) = self.run_git(desk, repo, t("Push"), Some(t("Sending changes…")), push).await else { return };
        let place = target.map(|t| format!("{}/{}", t.remote, t.branch)).unwrap_or_default();
        desk.say(self, &if sent == Sent::Nothing { t("The server already has everything.").into() } else { tf("Sent to {0}.", &[&place]) });
        self.read_whole_repo(repo);
    }

    pub fn switch_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch) {
        if branch.is_current {
            return;
        }
        let (app, desk, repo, branch) = (self.clone(), desk.clone(), repo.clone(), branch.clone());
        spawn(async move {
            let own = branch.clone();
            let switch = move |r: &Repository, _: &Cancel| match r.switch(&own) {
                Err(Problem::WouldOverwrite(files)) => Ok(Some(files)),
                done => done.map(|()| None),
            };
            match app.run_git(&desk, &repo, t("Branch"), None, switch).await {
                None => {}
                Some(None) => {
                    desk.say(&app, &tf("Branch: {0}", &[&branch.name]));
                    app.repo_changed(&repo);
                }
                Some(Some(files)) => {
                    let (own, place, on) = (app.clone(), repo.clone(), desk.clone());
                    let aside: Way = (t("Put Aside and Switch"), Box::new(move || own.put_aside_and_switch(&on, &place, &branch)));
                    app.explain_with(&desk, &repo, t("Branch"), Problem::WouldOverwrite(files), Some(aside));
                }
            }
        });
    }

    fn put_aside_and_switch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, branch: &Branch) {
        let (app, desk, repo, branch) = (self.clone(), desk.clone(), repo.clone(), branch.clone());
        spawn(async move {
            let own = branch.clone();
            if app.run_git(&desk, &repo, t("Branch"), None, move |r, _| r.shelve_and_switch(&own)).await.is_some() {
                desk.say(&app, &tf("Branch: {0}. Your changes are put aside in the Git window.", &[&branch.name]));
                app.repo_changed(&repo);
            }
        });
    }

    /// A new branch from the present commit, or from another one, which has its short name.
    pub fn new_branch(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, from: Option<(String, String)>) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let title = t("New Branch");
            let mut name = String::new();
            loop {
                let prompt = tf("The new branch begins at {0}. Changes that are not committed go with you.", &[&from.as_ref().map_or_else(|| repo.branch(), |f| f.1.clone())]);
                let known = repo.refs.borrow().clone();
                let check = move |name: &str| match name {
                    "" => Some(t("Enter a name.").to_string()),
                    name if known.here.iter().any(|b| b.name == name) => Some(t("This name is already taken.").to_string()),
                    _ => None,
                };
                let Some(typed) = dialogs::ask(&desk.window(&app), title, &prompt, &name, t("Create"), -1, check).await else { return };
                name = typed;
                let (own, id) = (name.clone(), from.as_ref().map(|f| f.0.clone()));
                let create = move |r: &Repository, _: &Cancel| if r.is_branch_name(&own)? { r.create_branch(&own, id.as_deref()).map(|()| true) } else { Ok(false) };
                match app.run_git(&desk, &repo, title, None, create).await {
                    Some(true) => break,
                    Some(false) => dialogs::info(&desk.window(&app), title, t("Git does not allow this name. Leave out spaces and signs such as ~ ^ : ? * [.")),
                    None => return,
                }
            }
            desk.say(&app, &tf("Branch: {0}", &[&name]));
            app.repo_changed(&repo);
        });
    }

    pub fn open_repo_page(self: &Rc<Self>) {
        if let Some(page) = self.repo_page() {
            self.open_link(&page);
        }
    }

    pub fn repo_page(&self) -> Option<String> {
        self.repo()?.page()
    }

    pub fn is_on_github(&self) -> bool {
        self.repo().is_some_and(|r| r.is_on_github())
    }

    pub fn copy_git_link(self: &Rc<Self>) {
        let Some((repo, path, is_file)) = self.git_item() else { return };
        let app = self.clone();
        spawn(async move {
            let title = t("Copy Link to File");
            let Some(Some(link)) = app.run_git(&Desk::Main, &repo, title, None, move |r, _| r.link(&path, !is_file)).await else { return };
            app.window.clipboard().set_text(&link.address);
            app.toast(t(if link.is_sent { "Link copied." } else { "Link copied. It will work after you send your commits." }));
        });
    }

    /// The selected files that have a last version.
    pub fn restore_selected(self: &Rc<Self>) {
        let Some(repo) = self.repo() else { return };
        let paths: Vec<PathBuf> = self.selected_paths().iter().filter_map(|p| repo.place.relative(p)).collect();
        let status = repo.status.borrow().clone();
        let all = status.iter().flat_map(|s| &s.changes);
        let changes: Vec<Change> = all.filter(|c| Repository::can_restore(c) && paths.iter().any(|p| c.path.starts_with(p))).cloned().collect();
        if changes.is_empty() {
            return self.toast(t("Nothing here has an earlier version to go back to."));
        }
        self.restore_changes(Desk::Main, repo, changes);
    }

    pub fn restore_changes(self: &Rc<Self>, desk: Desk, repo: Rc<Repo>, changes: Vec<Change>) {
        let app = self.clone();
        spawn(async move {
            let title = t("Restore Last Version");
            let names = super::tools::list_of_problems(&changes.iter().map(|c| c.path.to_string_lossy().into_owned()).collect::<Vec<_>>());
            let message = format!("{}\n\n{names}", t("These files go back to the last commit. The present versions go to the Trash."));
            if !dialogs::confirm(&desk.window(&app), title, &message, t("Restore"), true).await {
                return;
            }
            if app.run_git(&desk, &repo, title, None, move |r, _| r.restore(&changes)).await.is_some() {
                desk.say(&app, t("Restored. The previous versions are in the Trash."));
                app.repo_changed(&repo);
            }
        });
    }

    // ── Windows ──

    pub fn git_window(&self, repo: &Rc<Repo>) -> Option<Rc<GitWindow>> {
        self.git.windows.borrow().iter().find(|w| Rc::ptr_eq(&w.repo, repo)).cloned()
    }

    pub fn add_git_window(self: &Rc<Self>, window: &Rc<GitWindow>) {
        self.git.windows.borrow_mut().push(window.clone());
        self.add_project(&window.repo);
        self.watch_repos();
    }

    pub fn remove_git_window(self: &Rc<Self>, window: &GitWindow) {
        self.git.windows.borrow_mut().retain(|w| !std::ptr::eq(w.as_ref(), window));
        self.watch_repos();
    }
}

/// The commands that speak with the server, with short names for buttons.
pub const SERVER: [(&str, &str); 3] = [("gitFetch", "Check|server"), ("gitPull", "Pull"), ("gitPush", "Push")];

/// The number of commits is on the button. Pulling also asks the server first, so it needs only a branch that is there.
pub fn show_server_button(button: &gtk::Button, repo: &Repo, id: &str) {
    let name = SERVER.iter().find(|s| s.0 == id).map_or("", |s| s.1);
    let (ahead, behind) = repo.distance();
    let is_known = repo.status.borrow().as_ref().is_some_and(|s| s.distance.is_some());
    let has_commit = repo.status.borrow().as_ref().is_some_and(|s| s.commit.is_some());
    let (count, can) = match id {
        "gitPull" => (behind, is_known),
        // A branch that the server does not know yet can always be sent
        "gitPush" => (ahead, ahead > 0 || !is_known && has_commit),
        _ => (0, true),
    };
    let next = repo.next();
    let is_next = matches!((id, next), ("gitPull", Some(Next::Pull(_))) | ("gitPush", Some(Next::Push(_) | Next::PushBranch)));
    let title = match next {
        Some(Next::PushBranch) if id == "gitPush" => t("Push Branch").to_string(),
        _ if count > 0 => format!("{} {count}", t(name)),
        _ => t(name).to_string(),
    };
    set_face(button, id, &title, is_next);
    button.set_sensitive(can && !repo.is_only_here());
    if id == "gitFetch" {
        button.set_tooltip_text(repo.checked().as_deref());
    }
}

/// Always the same button; only what makes sense now has the color.
pub fn show_commit_button(button: &gtk::Button, repo: &Repo) {
    let next = repo.next();
    let count = repo.status.borrow().as_ref().map_or(0, |s| s.changes.len());
    let (symbol, title) = match next {
        Some(Next::Solve) => ("warning", t("Solve the Conflict").to_string()),
        Some(Next::Finish(_)) => ("warning", t("Finish…").into()),
        _ if count > 0 => ("check", format!("{} {count}", t("Commit"))),
        _ => ("check", t("Commit").into()),
    };
    set_face(button, symbol, &title, matches!(next, Some(Next::Solve | Next::Finish(_) | Next::Commit(_))));
    button.set_sensitive(count > 0 || matches!(next, Some(Next::Finish(_))));
}

pub fn set_face(button: &gtk::Button, symbol: &str, title: &str, is_next: bool) {
    let line = gtk::Box::builder().spacing(7).halign(gtk::Align::Center).build();
    line.append(&Icon::new(symbol, 14));
    line.append(&gtk::Label::builder().label(title).ellipsize(gtk::pango::EllipsizeMode::End).build());
    button.set_child(Some(&line));
    // The words that the button had before would still be its name for a screen reader
    button.reset_relation(gtk::AccessibleRelation::LabelledBy);
    button.update_property(&[gtk::accessible::Property::Label(title)]);
    button.set_css_classes(&[if is_next { "primary" } else { "button" }]);
}

fn server_button(repo: &Repo, id: &str, run: impl Fn() + 'static) -> gtk::Button {
    let made = button("", "button", run);
    show_server_button(&made, repo, id);
    made
}

/// Asks before Git may run the programs of a repository. No is the answer of Enter.
async fn ask_trust(parent: &gtk::Window, repo: &Repo, found: &[Found]) -> bool {
    let (window, content) = dialogs::frame(parent, t("Do you trust this repository?"), 560);
    window.set_modal(true);
    content.append(&dialogs::text(t("This repository has its own programs or settings, which Git will run or use. Allow it only if you know where the folder comes from.")));
    content.append(&dialogs::text(&repo.place.root.to_string_lossy()));
    let line = |f: &Found| {
        let what = if f.hook.is_some() { tf("Program: {0}", &[&f.what]) } else { f.what.clone() };
        f.within.as_ref().map_or(what.clone(), |folder| format!("{what}   ({})", folder.display()))
    };
    content.append(&details_of(&found.iter().map(line).collect::<Vec<_>>().join("\n")));
    let (answer, receiver) = Answer::new(&window);
    dialogs::buttons(&content, &answer, &[(t("I trust it"), "button", Some(())), (t("I do not trust it"), "primary", None)]).last().inspect(|no| {
        no.grab_focus();
    });
    window.present();
    receiver.await.is_ok()
}

pub fn details_of(text: &str) -> gtk::ScrolledWindow {
    let body = dialogs::text(text);
    body.add_css_class("mono");
    body.set_selectable(true);
    body.set_focusable(false);
    gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .max_content_height(220)
        .css_classes(["box", "details"])
        .child(&body)
        .build()
}

/// The name of a button and what it does.
pub type Way = (&'static str, Box<dyn Fn()>);

/// An explanation with a command to copy, the words of Git for those who want them, and ways out.
pub fn tell(parent: &gtk::Window, title: &str, text: &str, command: Option<&str>, details: &str, ways: Vec<Way>) {
    let (window, content) = dialogs::frame(parent, title, 520);
    content.append(&dialogs::text(text));
    if let Some(command) = command {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        let entry = gtk::Entry::builder().text(command).editable(false).hexpand(true).css_classes(["field", "mono"]).build();
        line.append(&entry);
        let (own, command) = (window.downgrade(), command.to_string());
        line.append(&button(t("Copy"), "button", move || {
            if let Some(window) = own.upgrade() {
                window.clipboard().set_text(&command);
            }
        }));
        content.append(&line);
    }
    if !details.trim().is_empty() {
        content.append(&gtk::Expander::builder().label(t("Show details")).child(&details_of(details.trim())).build());
    }
    let (answer, _) = Answer::<()>::new(&window);
    let made = dialogs::buttons(&content, &answer, &[(t("Close"), "primary", None)]);
    let line = made[0].parent().and_downcast::<gtk::Box>();
    for (name, act) in ways {
        let own = window.downgrade();
        let way = button(name, "button", move || {
            if let Some(window) = own.upgrade() {
                window.close();
            }
            act();
        });
        if let Some(line) = &line {
            line.prepend(&way);
        }
    }
    window.present();
    made[0].grab_focus();
}

/// Git writes a name and an address into every commit. They are kept only in this repository.
pub async fn ask_author(parent: &gtk::Window) -> Option<(String, String)> {
    let (window, content) = dialogs::frame(parent, t("Who commits?"), 460);
    window.set_modal(true);
    content.append(&dialogs::text(t("Git writes your name and e-mail address into every commit. Everyone who sees the repository can read them.")));
    let (name, email) = (gtk::Entry::builder().text(glib::real_name().to_string_lossy().trim_matches(',').replace("Unknown", "")).build(), gtk::Entry::new());
    content.append(&field(t("Name"), &name));
    content.append(&field(t("E-mail address"), &email));
    let (answer, receiver) = Answer::new(&window);
    let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None)]);
    let (one, two) = (name.clone(), email.clone());
    let accept = button(t("Save"), "primary", move || answer.give((one.text().trim().to_string(), two.text().trim().to_string())));
    if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
        line.append(&accept);
    }
    let (one, two, own) = (name.clone(), email.clone(), accept.clone());
    let check = Rc::new(move || own.set_sensitive(!one.text().trim().is_empty() && two.text().contains('@')));
    check();
    for entry in [&name, &email] {
        let check = check.clone();
        entry.connect_changed(move |_| check());
        entry.set_activates_default(true);
    }
    window.set_default_widget(Some(&accept));
    window.present();
    if name.text().is_empty() {
        name.grab_focus()
    } else {
        email.grab_focus()
    };
    receiver.await.ok()
}
