//! "My Projects" in the sidebar: repositories and websites that the user works in, with what waits in each of them.

use super::badge::Mood;
use super::git::{Desk, Repo};
use super::menu::{Choice, Entry};
use super::style::{blocking, spawn};
use super::website::Web;
use super::{App, label};
use gtk::glib;
use gtk::prelude::*;
use margib_core::disks::is_built_in;
use margib_core::git::address::Address;
use margib_core::git::status::Status;
use margib_core::git::{self, Problem, Reason, Repository};
use margib_core::names::{date_text, readable};
use margib_core::projects::{Project, Projects};
use margib_core::text::{t, tf};
use margib_core::www::site::Website;
use margib_core::{Cancel, Error};
use std::cell::{Cell, OnceCell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

/// The rest is behind "More…"
const SHOWN: usize = 8;
/// Numbers are read again after this time, and only while somebody can see them
const PAUSE: Duration = Duration::from_secs(300);

#[derive(Clone, Copy, Default, PartialEq)]
struct Numbers {
    changes: usize,
    ahead: u32,
    behind: u32,
    /// When the server was asked the last time
    fetched: Option<i64>,
}

/// What was found out about a project.
#[derive(Clone, Copy, PartialEq)]
enum State {
    /// Its folder was moved, or its disk is not there
    Gone,
    /// On a server, or not trusted yet
    Quiet,
    Known(Numbers),
}

#[derive(Default)]
pub struct Mine {
    /// Read when the sidebar is built for the first time
    list: OnceCell<RefCell<Projects>>,
    states: RefCell<HashMap<PathBuf, State>>,
    read: Cell<Option<Instant>>,
    is_reading: Cell<bool>,
    /// What the rows of websites show now
    signs: RefCell<HashMap<String, Vec<(&'static str, String)>>>,
    shows_all: Cell<bool>,
}

impl Mine {
    fn projects(&self) -> &RefCell<Projects> {
        self.list.get_or_init(|| RefCell::new(Projects::load()))
    }

    pub fn websites(&self) -> Vec<Website> {
        self.projects().borrow().websites()
    }

    pub fn put_website(&self, site: &Website) {
        self.projects().borrow_mut().put_website(site);
    }

    pub fn remove_website(&self, id: &str) {
        self.projects().borrow_mut().remove_website(id);
    }
}

/// One line about what went wrong.
pub fn short_problem(problem: &Problem) -> String {
    match problem {
        Problem::NotTrusted(_) => t("You have not said yet that you trust it."),
        Problem::TooLong => t("Git did not answer in time."),
        Problem::Other(e) => return e.to_string(),
        Problem::Git(Reason::Login, _) => t("The server did not let Git in."),
        Problem::Git(Reason::Unreachable, _) => t("The server cannot be reached."),
        Problem::Git(Reason::ServerKey, _) => t("Git does not know the key of this server."),
        _ => t("Git could not do it."),
    }
    .into()
}

fn numbers(status: &Status, place: &git::Place) -> Numbers {
    let (ahead, behind) = status.distance.unwrap_or_default();
    Numbers { changes: status.changes.len(), ahead, behind, fetched: place.last_fetch() }
}

/// What this computer knows, without asking a server.
fn look(path: &Path, open: impl Fn(git::Place) -> Repository) -> State {
    if !is_built_in(path) {
        return if path.is_dir() { State::Quiet } else { State::Gone };
    }
    let Some(place) = git::find(path).filter(|p| p.root == path) else { return State::Gone };
    let repository = open(place);
    match repository.status(Path::new("")) {
        Ok(status) if !status.is_partial => State::Known(numbers(&status, &repository.place)),
        _ => State::Quiet,
    }
}

impl App {
    pub fn is_project(&self, path: &Path) -> bool {
        self.mine.projects().borrow().has(path)
    }

    pub fn project_paths(&self) -> Vec<PathBuf> {
        self.mine.projects().borrow().list().into_iter().map(|p| p.path).collect()
    }

    /// The user works in it: its Git window was opened, or it was added by hand.
    pub fn add_project(self: &Rc<Self>, repo: &Repo) {
        if self.mine.projects().borrow_mut().add(&repo.place.root) {
            self.project_changed(repo);
            self.build_sidebar();
        }
    }

    pub fn remove_project(self: &Rc<Self>, path: &Path) {
        self.mine.projects().borrow_mut().remove(path);
        self.build_sidebar();
    }

    /// From the menu, for the repository of the active panel.
    pub fn toggle_project(self: &Rc<Self>) {
        let Some(repo) = self.repo() else { return };
        if self.is_project(&repo.place.root) { self.remove_project(&repo.place.root) } else { self.add_project(&repo) }
    }

    /// The panels have looked at a repository, so its numbers are known without asking again.
    pub fn project_changed(self: &Rc<Self>, repo: &Repo) {
        let status = repo.status.borrow().clone();
        let state = status.filter(|s| !s.is_partial).map(|s| State::Known(numbers(&s, &repo.place)));
        if let Some(state) = state.filter(|_| self.is_project(&repo.place.root)) {
            self.set_state(&repo.place.root, state);
        }
    }

    fn set_state(self: &Rc<Self>, path: &Path, state: State) {
        if self.mine.states.borrow_mut().insert(path.into(), state) != Some(state) {
            self.build_sidebar();
        }
    }

    pub(super) fn show_projects(self: &Rc<Self>) {
        let sites = self.websites();
        let mut list = self.mine.projects().borrow().list();
        list.retain(|p| self.options().git && !sites.iter().any(|s| s.here == p.path));
        if list.is_empty() && sites.is_empty() {
            return;
        }
        let has_projects = !list.is_empty();
        let heading = self.sidebar.heading(t("My Projects"));
        self.add_menu(&heading, move |app| {
            let own = app.clone();
            if !has_projects {
                return Vec::new();
            }
            vec![Entry::Choice(Choice { symbol: "refresh", ..Choice::new(t("Check All Servers"), || false, move || own.check_servers()) })]
        });
        sites.iter().for_each(|s| self.website_row(s));
        let shown = if self.mine.shows_all.get() || list.len() <= SHOWN { list.len() } else { SHOWN };
        for project in &list[..shown] {
            self.project_row(project);
        }
        if list.len() > SHOWN {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            let title = if shown < list.len() { t("More…") } else { t("Fewer") };
            line.append(&label(title, "small"));
            self.row(&line, "", None, |app, _| {
                app.mine.shows_all.set(!app.mine.shows_all.get());
                app.build_sidebar();
            });
        }
        self.read_projects();
    }

    fn project_row(self: &Rc<Self>, project: &Project) {
        let state = self.mine.states.borrow().get(&project.path).copied();
        let mut tip = vec![readable(&project.path)];
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 7);
        if let Some(State::Known(n)) = state {
            for (count, text, class) in
                [(n.changes as u32, format!("● {}", n.changes), "changes"), (n.ahead, format!("↑ {}", n.ahead), "ahead"), (n.behind, format!("↓ {}", n.behind), "behind")]
            {
                if count > 0 {
                    line.append(&label(&text, class));
                }
            }
            tip.extend((n.changes > 0).then(|| tf("changed files: {0}", &[&n.changes])));
            tip.extend((n.ahead > 0).then(|| tf("Commits to send: {0}", &[&n.ahead])));
            tip.extend((n.behind > 0).then(|| tf("Commits to pull: {0}", &[&n.behind])));
            tip.extend(n.fetched.map(|time| tf("Server checked: {0}", &[&date_text(time)])));
        }
        let is_gone = state == Some(State::Gone);
        if is_gone {
            tip.push(t("This folder is not there now.").into());
        }
        let row = self.path_row("gitWindow", &project.name, &project.path, &tip.join("\n"), Some(&line), None, {
            let path = project.path.clone();
            move |app| {
                let (own, path) = (app.clone(), path.clone());
                vec![Entry::Choice(Choice { symbol: "minus", ..Choice::new(t("Remove from List"), || false, move || own.remove_project(&path)) })]
            }
        });
        if is_gone {
            row.add_css_class("gone");
        }
    }

    /// What stands at the end of the row of a website: only the most important, the rest is in the hint.
    fn signs(&self, web: &Web, state: Option<State>) -> Vec<(&'static str, String)> {
        let badge = web.badge();
        let changes = match state {
            Some(State::Known(n)) if self.options().git => n.changes,
            _ => 0,
        };
        let is_quiet = badge.is_known && badge.is_on && badge.mood == Mood::Fine;
        let first = [
            (badge.both > 0 || badge.mood != Mood::Fine).then(|| ("decide", "!".into())),
            (badge.up > 0).then(|| ("ahead", format!("↑ {}", badge.up))),
            (changes > 0).then(|| ("changes", format!("● {changes}"))),
            is_quiet.then(|| ("fine", "●".into())),
        ];
        first.into_iter().flatten().take(1).collect()
    }

    fn website_row(self: &Rc<Self>, site: &Website) {
        let mut tip = vec![readable(&site.here)];
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 7);
        let state = self.mine.states.borrow().get(&site.here).copied();
        if let Some(web) = self.web(&site.id) {
            let signs = self.signs(&web, state);
            signs.iter().for_each(|(class, text)| line.append(&label(text, class)));
            self.mine.signs.borrow_mut().insert(site.id.clone(), signs);
            tip.extend(web.about());
        }
        if let Some(State::Known(n)) = state.filter(|_| self.options().git) {
            tip.extend((n.changes > 0).then(|| tf("changed files: {0}", &[&n.changes])));
        }
        let own = site.clone();
        self.path_row(
            "siteManager",
            &site.name,
            &site.here,
            &tip.join("\n"),
            Some(&line),
            Some(Rc::new({
                let site = site.clone();
                move |app: &Rc<App>| app.show_website(&site)
            })),
            move |app| {
                let entry = |symbol, title, run: fn(&Rc<App>, &Website)| {
                    let (app, site) = (app.clone(), own.clone());
                    Entry::Choice(Choice { symbol, ..Choice::new(t(title), || false, move || run(&app, &site)) })
                };
                vec![
                    entry("computer", "Show Both Folders", |app, site| app.show_website(site)),
                    entry("settings", "Settings of the Website…", |app, site| app.web_settings(site)),
                    entry("minus", "Remove from List", |app, site| app.forget_website(site)),
                ]
            },
        );
    }

    /// The rows are made again only when they would look different.
    pub fn website_changed(self: &Rc<Self>, web: &Web) {
        let site = web.site.borrow();
        let signs = self.signs(web, self.mine.states.borrow().get(&site.here).copied());
        if self.mine.signs.borrow().get(&site.id) != Some(&signs) {
            self.build_sidebar();
        }
    }

    /// One after another, so that only one Git runs, and only for what this computer can answer itself.
    fn read_projects(self: &Rc<Self>) {
        let mine = &self.mine;
        if mine.is_reading.get() || !self.has_git() || !self.sidebar.root.is_mapped() || mine.read.get().is_some_and(|t| t.elapsed() < PAUSE) {
            return;
        }
        mine.is_reading.set(true);
        let app = self.clone();
        spawn(async move {
            // The program is shown first
            glib::timeout_future(Duration::from_millis(500)).await;
            let list = app.mine.projects().borrow().list();
            let mut has_changed = false;
            for path in list.into_iter().map(|p| p.path) {
                let Some(open) = app.repository_at() else { break };
                let own = path.clone();
                if let Ok(state) = blocking(move || look(&own, open)).await {
                    has_changed |= app.mine.states.borrow_mut().insert(path, state) != Some(state);
                }
            }
            app.mine.read.set(Some(Instant::now()));
            app.mine.is_reading.set(false);
            if has_changed {
                app.build_sidebar();
            }
        });
    }

    /// Asks the server of every project, one after another.
    fn check_servers(self: &Rc<Self>) {
        let Some(open) = self.repository_at() else { return self.offer_git(self.window.upcast_ref()) };
        let app = self.clone();
        let list = self.mine.projects().borrow().list();
        spawn(async move {
            let title = t("Check All Servers");
            let run = move |cancel: &Cancel| {
                cancel.expect(list.len() as u64);
                let mut failed = Vec::new();
                for project in list {
                    cancel.check()?;
                    let place = git::find(&project.path).filter(|p| p.root == project.path);
                    let has_server = |p: &git::Place| matches!(p.glance().address, Address::GitHub(..) | Address::Server(..));
                    match place.filter(has_server).map(|place| open(place).fetch(cancel, &mut |_| {})) {
                        Some(Err(Problem::Cancelled)) => return Err(Error::Cancelled),
                        Some(Err(problem)) => failed.push(format!("{}: {}", project.name, short_problem(&problem))),
                        _ => {}
                    }
                    cancel.advance(1);
                }
                Ok(failed)
            };
            let Some(failed) = app.work(title, t("Checking the server…"), run).await else { return };
            app.mine.read.set(None);
            app.read_projects();
            app.refresh_repos();
            if failed.is_empty() {
                Desk::Main.say(&app, t("All servers were checked."));
            } else {
                super::dialogs::info(&app.window, title, &failed.join("\n"));
            }
        });
    }
}
