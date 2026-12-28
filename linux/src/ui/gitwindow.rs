//! The Git window: what has changed and can be committed, the history, and the branches. One for each repository.

use super::diff::DiffPane;
use super::files::{File, Files};
use super::git::{Desk, Repo, SERVER, ask_author, show_server_button};
use super::pathbar::PathBar;
use super::style::spawn;
use super::table::{Table, column};
use super::tools::button;
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::Cancel;
use margib_core::git::Repository;
use margib_core::git::branches::Branch;
use margib_core::git::changes::Doubt;
use margib_core::git::history::{Commit, Filter, Log};

/// So many commits are read at once
const PAGE: usize = 200;
use margib_core::git::status::{Change, Sign};
use margib_core::names::date_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

/// What the window opens with.
pub enum Page {
    Changes,
    /// The changes of one file
    File(PathBuf),
    /// Commits that touched a path, which is a file or a folder
    History(PathBuf, bool),
    Branches,
}

const TABS: [(&str, &str); 3] = [("changes", "Changes"), ("history", "History"), ("branches", "Branches")];
const LEGEND: [(Sign, &str); 5] = [(Sign::Changed, "changed"), (Sign::New, "new|file"), (Sign::Deleted, "deleted"), (Sign::Renamed, "renamed"), (Sign::Conflict, "conflict")];

pub struct GitWindow {
    app: Rc<App>,
    pub repo: Rc<Repo>,
    pub window: gtk::Window,
    name: PathBar,
    tabs: Vec<gtk::ToggleButton>,
    pages: gtk::Stack,
    server: Vec<(&'static str, gtk::Button)>,
    note: gtk::Label,
    stop: gtk::Button,
    work: RefCell<Option<Cancel>>,
    said: Cell<u32>,

    files: Rc<Files>,
    all: gtk::CheckButton,
    count: gtk::Label,
    message: gtk::TextView,
    hint: gtk::Label,
    author: gtk::Label,
    commit: gtk::Button,
    commit_and_push: gtk::Button,
    diff: DiffPane,
    edit: gtk::Button,
    restore: gtk::Button,
    /// Files that the user has checked or unchecked
    decided: RefCell<HashMap<PathBuf, bool>>,
    /// The file to go to when the list comes
    wanted: RefCell<Option<PathBuf>>,
    shown: RefCell<Option<Change>>,
    is_committing: Cell<bool>,
    /// Late answers are recognized by these
    list_number: Cell<u32>,
    diff_number: Cell<u32>,

    log: Table,
    log_name: gtk::Label,
    log_all: gtk::Button,
    commits: RefCell<Vec<Commit>>,
    /// The path whose history is shown, and whether it is a file
    log_path: RefCell<(PathBuf, bool)>,
    log_number: Cell<u32>,
    log_reads: Cell<bool>,
    reader: RefCell<Option<Log>>,
    log_ended: Cell<bool>,
    words: gtk::Label,
    old_files: Rc<Files>,
    old_diff: DiffPane,

    branches: Table,
    switch: gtk::Button,
    listed: RefCell<Rc<Vec<Branch>>>,
}

impl GitWindow {
    pub fn open(app: &Rc<App>, repo: &Rc<Repo>, page: Page) {
        if let Some(own) = app.git_window(repo) {
            own.window.present();
            return own.go_to(page);
        }
        let (app, repo) = (app.clone(), repo.clone());
        spawn(async move {
            // Here the question about trust comes, before there is a window with nothing in it
            let look = |r: &Repository, _: &Cancel| r.status(Path::new(""));
            let Some(status) = app.run_git(&Desk::Main, &repo, "Git", None, look).await else { return };
            repo.status.replace(Some(Rc::new(status)));
            if let Some(own) = app.git_window(&repo) {
                own.window.present();
                return own.go_to(page);
            }
            let own = GitWindow::build(&app, &repo);
            app.add_git_window(&own);
            own.go_to(page);
            own.window.present();
            // Git may remember what it has looked at, so that it is quick from now on
            if let Some(repository) = app.repository(&repo) {
                let _ = gio::spawn_blocking(move || repository.refresh()).await;
            }
            app.refresh_repo(&repo);
        });
    }

    fn build(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, &format!("Git — {}", repo.name()), 1180.min(screen.width() - 60));
        window.set_default_height(740.min(screen.height() - 90));
        window.set_resizable(true);
        window.set_size_request(900, 560);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        window.add_css_class("git");
        body.set_spacing(8);
        let make = |title: &str, class: &str| button(title, class, || ());
        let (edit, restore) = (make(&format!("{} F4", t("Edit")), "button"), make(t("Restore Last Version…"), "button"));
        let wrapped = |class: &str| gtk::Label::builder().xalign(0.0).wrap(true).css_classes([class]).build();
        let own = Rc::new(GitWindow {
            app: app.clone(),
            repo: repo.clone(),
            window,
            name: PathBar::default(),
            tabs: TABS.iter().map(|(_, title)| gtk::ToggleButton::builder().label(t(title)).css_classes(["segment"]).build()).collect(),
            pages: gtk::Stack::builder().vexpand(true).build(),
            server: SERVER.iter().map(|(id, _)| (*id, make("", "button"))).collect(),
            note: label("", "status"),
            stop: make(t("Cancel"), "button"),
            work: Default::default(),
            said: Default::default(),
            files: Files::new(true),
            all: gtk::CheckButton::new(),
            count: label("", "dim"),
            message: gtk::TextView::builder().wrap_mode(gtk::WrapMode::WordChar).accepts_tab(false).css_classes(["message"]).build(),
            hint: gtk::Label::builder().label(t("Describe the changes")).halign(gtk::Align::Start).valign(gtk::Align::Start).can_target(false).css_classes(["hint"]).build(),
            author: wrapped("small"),
            commit: make("", "primary"),
            commit_and_push: make(t("Commit and Push"), "button"),
            diff: DiffPane::new(app, &[&edit, &restore]),
            edit,
            restore,
            decided: Default::default(),
            wanted: Default::default(),
            shown: Default::default(),
            is_committing: Default::default(),
            list_number: Default::default(),
            diff_number: Default::default(),
            log: Table::new(&[column(t("Description"), 0), column(t("Author|column"), 104), column(t("Date|column"), 134)], false),
            log_name: label("", "dim"),
            log_all: make(t("Whole Repository"), "chip"),
            commits: Default::default(),
            log_path: Default::default(),
            log_number: Default::default(),
            log_reads: Default::default(),
            reader: Default::default(),
            log_ended: Default::default(),
            words: wrapped("words"),
            old_files: Files::new(false),
            old_diff: DiffPane::new(app, &[]),
            branches: Table::new(&[column(t("Branch"), 0), column(t("Server|column"), 300), column(t("Last commit"), 160)], false),
            switch: make(t("Switch"), "primary"),
            listed: Default::default(),
        });
        own.lay_out(&body);
        own.connect();
        own
    }

    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let head = gtk::CenterBox::new();
        self.name.set_size_request(240, 32);
        self.name.show(vec![(self.repo.name(), self.repo.place.root.clone())]);
        head.set_start_widget(Some(&self.name));
        let tabs = gtk::Box::builder().css_classes(["segments"]).valign(gtk::Align::Center).build();
        for (n, tab) in self.tabs.iter().enumerate() {
            tab.set_group(self.tabs.first().filter(|_| n > 0));
            tabs.append(tab);
        }
        head.set_center_widget(Some(&tabs));
        let server = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        server.set_margin_start(10);
        self.server.iter().for_each(|(_, b)| server.append(b));
        head.set_end_widget(Some(&server));
        body.append(&head);
        self.pages.add_named(&self.lay_out_changes(), Some(TABS[0].0));
        self.pages.add_named(&self.lay_out_history(), Some(TABS[1].0));
        self.pages.add_named(&self.lay_out_branches(), Some(TABS[2].0));
        body.append(&self.pages);

        let foot = gtk::Box::builder().spacing(10).css_classes(["gitfoot"]).build();
        self.note.set_hexpand(true);
        foot.append(&self.note);
        self.stop.set_visible(false);
        foot.append(&self.stop);
        for (sign, word) in LEGEND {
            let mark = label(sign.letter(), "sign");
            mark.add_css_class(super::files::sign_class(sign));
            let pair = gtk::Box::new(gtk::Orientation::Horizontal, 4);
            pair.append(&mark);
            pair.append(&label(t(word), "status"));
            foot.append(&pair);
        }
        body.append(&foot);
    }

    fn lay_out_changes(&self) -> gtk::Paned {
        let left = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "changes"]).build();
        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        top.append(&self.all);
        self.all.update_property(&[gtk::accessible::Property::Label(t("Select All"))]);
        top.append(&self.count);
        left.append(&top);
        left.append(&self.files.root);
        left.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        let below = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["describe"]).build();
        let scroll = gtk::ScrolledWindow::builder().child(&self.message).height_request(84).css_classes(["messagebox"]).overflow(gtk::Overflow::Hidden).build();
        self.message.update_property(&[gtk::accessible::Property::Label(t("Describe the changes"))]);
        let field = gtk::Overlay::builder().child(&scroll).build();
        field.add_overlay(&self.hint);
        below.append(&field);
        below.append(&self.author);
        let line = gtk::Box::builder().spacing(8).homogeneous(true).build();
        line.append(&self.commit);
        line.append(&self.commit_and_push);
        for button in [&self.commit, &self.commit_and_push] {
            if let Some(name) = button.child().and_downcast::<gtk::Label>() {
                name.set_ellipsize(gtk::pango::EllipsizeMode::End);
            }
        }
        below.append(&line);
        left.append(&below);
        side_by_side(&left, &self.diff.root, 360)
    }

    fn lay_out_history(&self) -> gtk::Paned {
        let left = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).overflow(gtk::Overflow::Hidden).build();
        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        self.log_name.set_hexpand(true);
        self.log_name.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        top.append(&self.log_name);
        top.append(&self.log_all);
        left.append(&top);
        self.log.root.remove_css_class("box");
        left.append(&self.log.root);
        let right = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).build();
        let about = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).overflow(gtk::Overflow::Hidden).build();
        self.words.set_selectable(true);
        self.words.set_focusable(false);
        let limit = |child: &gtk::Widget, most: i32| {
            gtk::ScrolledWindow::builder().child(child).hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(most).build()
        };
        about.append(&limit(self.words.upcast_ref(), 110));
        self.old_files.root.set_propagate_natural_height(true);
        self.old_files.root.set_max_content_height(150);
        self.old_files.root.set_min_content_height(64);
        self.old_files.view.set_vexpand(false);
        about.append(&self.old_files.root);
        right.append(&about);
        right.append(&self.old_diff.root);
        side_by_side(&left, &right, 470)
    }

    fn lay_out_branches(self: &Rc<Self>) -> gtk::Box {
        let page = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(10).build();
        page.append(&self.branches.root);
        let own = Rc::downgrade(self);
        let make = button(t("New Branch…"), "button", move || {
            if let Some(own) = own.upgrade() {
                own.app.new_branch(&Desk::Window(own.clone()), &own.repo);
            }
        });
        let note = label(t("Switching the branch changes the files in the folder. Nothing is lost: if your changes are in the way, Git refuses."), "small");
        page.append(&super::tools::bottom(&note, &[&make, &self.switch]));
        page
    }

    fn connect(self: &Rc<Self>) {
        let when = |button: &gtk::Button, run: fn(&Rc<GitWindow>)| {
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            });
        };
        when(&self.commit, |w| w.start_commit(false));
        when(&self.commit_and_push, |w| w.start_commit(true));
        when(&self.edit, |w| w.edit_file());
        when(&self.restore, |w| {
            if let Some(change) = w.files.current() {
                w.app.restore_changes(Desk::Window(w.clone()), w.repo.clone(), vec![change]);
            }
        });
        when(&self.stop, |w| w.cancel());
        when(&self.log_all, |w| w.show_history(PathBuf::new(), false));
        when(&self.switch, |w| w.switch_to(w.branches.selected().first().copied()));
        for (id, button) in &self.server {
            let id = *id;
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                let Some(own) = own.upgrade() else { return };
                let (desk, repo) = (Desk::Window(own.clone()), own.repo.clone());
                match id {
                    "gitFetch" => own.app.git_fetch(desk, repo),
                    "gitPull" => own.app.git_pull(desk, repo),
                    _ => own.app.git_push(desk, repo),
                }
            });
        }
        for (n, tab) in self.tabs.iter().enumerate() {
            let own = Rc::downgrade(self);
            tab.connect_toggled(move |tab| {
                if let Some(own) = own.upgrade().filter(|_| tab.is_active()) {
                    own.show_page(n);
                }
            });
        }
        let on = |run: fn(&Rc<GitWindow>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        self.files.on_select(on(|w| w.show_diff()));
        self.files.on_check(on(|w| {
            let mut decided = w.decided.borrow_mut();
            for file in w.files.list.borrow().iter() {
                decided.insert(file.change.path.clone(), file.checked.get());
            }
            drop(decided);
            w.show_count();
        }));
        let edit = on(|w| w.edit_file());
        self.files.view.connect_activate(move |_, _| edit());
        self.old_files.on_select(on(|w| w.show_old_diff()));
        self.log.on_select(on(|w| w.show_commit()));
        let more = on(|w| w.read_log());
        self.log.root.vadjustment().connect_value_changed(move |a| {
            if a.value() + a.page_size() * 2.0 > a.upper() {
                more();
            }
        });
        let own = Rc::downgrade(self);
        self.branches.on_open(move |row| {
            if let Some(own) = own.upgrade() {
                own.switch_to(Some(row));
            }
        });
        self.branches.on_select(on(|w| {
            let row = w.branches.selected().first().copied();
            w.switch.set_sensitive(row.and_then(|r| w.listed.borrow().get(r).map(|b| !b.is_current)).unwrap_or(false));
        }));
        let own = Rc::downgrade(self);
        self.all.connect_toggled(move |all| {
            // Only a click of the user, not the box following the list
            if let Some(own) = own.upgrade().filter(|w| !w.is_all_right(all.is_active())) {
                own.files.check_all(all.is_active());
            }
        });
        let changed = on(|w| w.show_count());
        self.message.buffer().connect_changed(move |_| changed());

        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, code, state| {
            let Some(own) = own.upgrade() else { return glib::Propagation::Proceed };
            let ctrl = state.contains(gdk::ModifierType::CONTROL_MASK);
            match super::commands::plain_key(key, code) {
                gdk::Key::Return if ctrl => own.start_commit(false),
                gdk::Key::w if ctrl => own.window.close(),
                gdk::Key::F4 => own.edit_file(),
                gdk::Key::Escape if own.work.borrow().is_some() => own.cancel(),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.window.add_controller(keys);
        let own = self.clone();
        self.window.connect_close_request(move |_| {
            own.cancel();
            own.app.remove_git_window(&own);
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(self);
        self.window.connect_is_active_notify(move |window| {
            if let Some(own) = own.upgrade().filter(|_| window.is_active()) {
                own.app.refresh_repo(&own.repo);
            }
        });
    }

    fn go_to(self: &Rc<Self>, page: Page) {
        let n = match page {
            Page::Changes => 0,
            Page::File(path) => {
                self.wanted.replace(Some(path));
                0
            }
            Page::History(path, is_file) => {
                self.show_history(path, is_file);
                1
            }
            Page::Branches => 2,
        };
        self.tabs[n].set_active(true);
        self.show_page(n);
        self.show_status();
    }

    fn show_page(self: &Rc<Self>, n: usize) {
        self.pages.set_visible_child_name(TABS[n].0);
        if n == 1 && self.commits.borrow().is_empty() && !self.log_ended.get() {
            let (path, is_file) = self.log_path.borrow().clone();
            self.show_history(path, is_file);
        }
    }

    /// Everything that depends on the state of the repository, after it was read again.
    pub fn show_status(self: &Rc<Self>) {
        self.name.set_badge(Some(self.repo.badge()), "");
        self.server.iter().for_each(|(id, button)| show_server_button(button, &self.repo, id));
        self.show_branches();
        self.read_changes();
        // A new commit is at the top of the history
        let commit = self.repo.status.borrow().as_ref().and_then(|s| s.commit.clone());
        let is_old = self.log_path.borrow().0.as_os_str().is_empty() && self.commits.borrow().first().is_some_and(|c| Some(&c.id) != commit.as_ref());
        if is_old {
            self.show_history(PathBuf::new(), false);
        }
    }

    // ── Notes ──

    /// Stays for a few seconds in the bottom line.
    pub fn say(self: &Rc<Self>, text: &str) {
        self.said.set(self.said.get() + 1);
        self.note.set_text(text);
        self.note.announce(text, gtk::AccessibleAnnouncementPriority::Medium);
        let (own, number) = (Rc::downgrade(self), self.said.get());
        glib::timeout_add_local_once(Duration::from_secs(6), move || {
            if let Some(own) = own.upgrade().filter(|w| w.said.get() == number) {
                own.note.set_text("");
            }
        });
    }

    /// Something longer is under way; without a way to cancel it is over.
    pub fn show_work(&self, text: &str, cancel: Option<&Cancel>) {
        self.said.set(self.said.get() + 1);
        self.note.set_text(text);
        self.stop.set_visible(cancel.is_some());
        self.server.iter().for_each(|(id, button)| {
            show_server_button(button, &self.repo, id);
            if cancel.is_some() {
                button.set_sensitive(false);
            }
        });
        self.work.replace(cancel.cloned());
    }

    fn cancel(&self) {
        if let Some(work) = self.work.borrow().as_ref() {
            work.cancel();
        }
    }

    // ── Changes ──

    fn read_changes(self: &Rc<Self>) {
        let (Some(status), Some(repository)) = (self.repo.status.borrow().as_deref().cloned(), self.app.repository(&self.repo)) else { return };
        self.list_number.set(self.list_number.get() + 1);
        let (own, number) = (self.clone(), self.list_number.get());
        spawn(async move {
            let read = move || {
                let status = repository.with_new_files(status)?;
                let doubts: Vec<_> = status.changes.iter().map(|c| repository.doubt(c)).collect();
                Ok::<_, margib_core::git::Problem>((status.changes, doubts, repository.author()?, repository.target().ok().flatten()))
            };
            let Ok(Ok((changes, doubts, author, target))) = gio::spawn_blocking(read).await else { return };
            if own.list_number.get() != number {
                return;
            }
            let files = {
                let mut decided = own.decided.borrow_mut();
                decided.retain(|path, _| changes.iter().any(|c| c.path == *path));
                let file = |(change, doubt): (Change, Option<Doubt>)| {
                    let checked = decided.get(&change.path).copied().unwrap_or(doubt.is_none() && change.sign != Sign::Conflict);
                    let doubt = match doubt {
                        Some(Doubt::Secret) => "may hold a password or a key",
                        Some(Doubt::Large) => "a very large file",
                        Some(Doubt::Folder) => "a repository of its own",
                        None => "",
                    };
                    File { change, checked: Cell::new(checked), doubt }
                };
                changes.into_iter().zip(doubts).map(file).collect::<Vec<_>>()
            };
            own.tabs[0].set_label(&if files.is_empty() { t("Changes").into() } else { format!("{} {}", t("Changes"), files.len()) });
            let is_same =
                own.files.list.borrow().len() == files.len() && own.files.list.borrow().iter().zip(&files).all(|(a, b)| a.change == b.change && a.checked.get() == b.checked.get());
            let wanted = own.wanted.take();
            if is_same && wanted.is_none() {
                own.show_diff();
            } else {
                own.files.set(files, wanted.as_deref());
            }
            own.author.set_text(&match author {
                Some(name) => tf("As {0} • stays on this computer until you push it", &[&name]),
                None => t("Git will ask for your name first").to_string(),
            });
            let tip = target.map(|t| format!("{}/{}", t.remote, t.branch)).unwrap_or_default();
            own.server.iter().filter(|b| b.0 == "gitPush").for_each(|(_, b)| b.set_tooltip_text(Some(&tip).filter(|t| !t.is_empty()).map(String::as_str)));
            own.show_count();
        });
    }

    fn message_text(&self) -> String {
        let buffer = self.message.buffer();
        buffer.text(&buffer.start_iter(), &buffer.end_iter(), false).trim().to_string()
    }

    fn show_count(&self) {
        let (all, chosen) = (self.files.list.borrow().len(), self.files.chosen().len());
        self.count.set_text(&if all == 0 { t("No changes").into() } else { tf("Selected: {0} of {1}", &[&chosen, &all]) });
        self.all.set_sensitive(all > 0);
        self.all.set_inconsistent(chosen > 0 && chosen < all);
        self.all.set_active(chosen > 0 && chosen == all);
        let can = chosen > 0 && !self.message_text().is_empty() && !self.is_committing.get();
        self.commit.set_label(&if chosen > 0 { tf("Commit ({0})", &[&chosen]) } else { t("Commit").into() });
        self.commit.set_tooltip_text(Some("Ctrl+Enter"));
        self.commit.set_sensitive(can);
        self.commit_and_push.set_sensitive(can && !self.repo.is_only_here());
        let buffer = self.message.buffer();
        self.hint.set_visible(buffer.char_count() == 0);
    }

    fn is_all_right(&self, on: bool) -> bool {
        let list = self.files.list.borrow();
        list.is_empty() || list.iter().all(|f| f.checked.get()) == on
    }

    fn show_diff(self: &Rc<Self>) {
        self.diff_number.set(self.diff_number.get() + 1);
        let Some(change) = self.files.current() else {
            self.edit.set_visible(false);
            self.restore.set_visible(false);
            self.shown.take();
            return self.diff.say(t("Nothing has changed here since the last commit."));
        };
        self.edit.set_visible(change.sign != Sign::Deleted && !change.is_folder);
        self.restore.set_visible(Repository::can_restore(&change));
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (own, number) = (self.clone(), self.diff_number.get());
        spawn(async move {
            let asked = change.clone();
            let Ok(result) = gio::spawn_blocking(move || repository.diff(&asked)).await else { return };
            if own.diff_number.get() != number {
                return;
            }
            let is_same = own.shown.replace(Some(change.clone())).is_some_and(|c| c.path == change.path);
            match result {
                Ok(diff) => own.diff.show(&change, &diff, is_same),
                Err(_) => own.diff.say(t("Git could not do it.")),
            }
        });
    }

    fn edit_file(self: &Rc<Self>) {
        if self.pages.visible_child_name().as_deref() != Some(TABS[0].0) {
            return;
        }
        if let Some(change) = self.files.current().filter(|c| c.sign != Sign::Deleted && !c.is_folder) {
            self.app.view_file(&self.repo.place.root.join(&change.path), true);
        }
    }

    fn start_commit(self: &Rc<Self>, push: bool) {
        let (text, changes) = (self.message_text(), self.files.chosen());
        if text.is_empty() || changes.is_empty() || self.is_committing.replace(true) {
            return;
        }
        self.show_count();
        let own = self.clone();
        spawn(async move {
            if own.commit_now(text, changes).await && push {
                own.app.push_now(&Desk::Window(own.clone()), &own.repo).await;
            }
            own.is_committing.set(false);
            own.show_count();
        });
    }

    async fn commit_now(self: &Rc<Self>, text: String, changes: Vec<Change>) -> bool {
        let desk = Desk::Window(self.clone());
        let title = t("Commit");
        let Some(author) = self.app.run_git(&desk, &self.repo, title, None, |r, _| r.author()).await else { return false };
        if author.is_none() {
            let Some((name, email)) = ask_author(&self.window).await else { return false };
            if self.app.run_git(&desk, &self.repo, title, None, move |r, _| r.set_author(&name, &email)).await.is_none() {
                return false;
            }
        }
        let count = changes.len();
        if self.app.run_git(&desk, &self.repo, title, None, move |r, _| r.commit(&text, &changes)).await.is_none() {
            return false;
        }
        self.message.buffer().set_text("");
        self.decided.borrow_mut().clear();
        self.say(&tf("Committed files: {0}", &[&count]));
        self.app.refresh_repo(&self.repo);
        true
    }

    // ── History ──

    fn show_history(self: &Rc<Self>, path: PathBuf, is_file: bool) {
        let is_whole = path.as_os_str().is_empty();
        self.log_name.set_text(&if is_whole { t("Whole Repository").to_string() } else { path.to_string_lossy().into_owned() });
        self.log_all.set_visible(!is_whole);
        self.log_path.replace((path, is_file));
        self.log_number.set(self.log_number.get() + 1);
        self.log_ended.set(false);
        self.log_reads.set(false);
        self.reader.take();
        self.commits.borrow_mut().clear();
        self.log.set([]);
        self.read_log();
    }

    /// The next page of commits.
    fn read_log(self: &Rc<Self>) {
        if self.log_ended.get() || self.log_reads.replace(true) {
            return;
        }
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let ((path, is_file), number, skip) = (self.log_path.borrow().clone(), self.log_number.get(), self.commits.borrow().len());
        let own = self.clone();
        spawn(async move {
            let reader = own.reader.take();
            let read = move || {
                let filter = Filter { path, is_file, ..Filter::default() };
                let mut log = reader.map_or_else(|| repository.log(&filter), Ok)?;
                Ok::<_, margib_core::git::Problem>((log.next(PAGE)?, log))
            };
            let Ok(answer) = gio::spawn_blocking(read).await else { return };
            if own.log_number.get() != number {
                return;
            }
            own.log_reads.set(false);
            let page: Vec<_> = answer.map_or_else(
                |_| Vec::new(),
                |(page, log)| {
                    own.reader.replace(Some(log));
                    page.into_iter().map(|c| c.0).collect()
                },
            );
            own.log_ended.set(page.len() < PAGE);
            let rows: Vec<_> = page.iter().map(|c| vec![c.subject.clone(), c.author.clone(), date_text(c.time)]).collect();
            own.commits.borrow_mut().extend(page);
            own.log.add(rows);
            if skip == 0 {
                own.show_commit();
            }
        });
    }

    fn show_commit(self: &Rc<Self>) {
        let row = self.log.selected().first().copied().unwrap_or(0);
        let Some(commit) = self.commits.borrow().get(row).cloned() else {
            self.words.set_text("");
            self.old_files.set(Vec::new(), None);
            return self.old_diff.say(t("There are no commits here yet."));
        };
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (own, path) = (self.clone(), self.log_path.borrow().0.clone());
        spawn(async move {
            let asked = commit.clone();
            let Ok((words, files)) = gio::spawn_blocking(move || (repository.message(&asked), repository.files_of(&asked))).await else { return };
            let now = own.log.selected().first().copied().unwrap_or(0);
            if own.commits.borrow().get(now).is_none_or(|c| c.id != commit.id) {
                return;
            }
            let words = words.unwrap_or_else(|_| commit.subject.clone());
            own.words.set_text(&format!("{words}\n\n{} • {} • {}", commit.author, date_text(commit.time), &commit.id[..commit.id.len().min(7)]));
            let files = files.unwrap_or_default().into_iter().map(|(change, _)| File { change, checked: Cell::new(false), doubt: "" }).collect();
            own.old_files.set(files, Some(&path).filter(|p| !p.as_os_str().is_empty()).map(PathBuf::as_path));
        });
    }

    fn show_old_diff(self: &Rc<Self>) {
        let row = self.log.selected().first().copied().unwrap_or(0);
        let (Some(commit), Some(change)) = (self.commits.borrow().get(row).cloned(), self.old_files.current()) else {
            return self.old_diff.say(t("No files have changed in this commit."));
        };
        let Some(repository) = self.app.repository(&self.repo) else { return };
        self.diff_number.set(self.diff_number.get() + 1);
        let (own, number) = (self.clone(), self.diff_number.get());
        spawn(async move {
            let asked = change.clone();
            let Ok(result) = gio::spawn_blocking(move || repository.diff_in(&commit, &asked)).await else { return };
            if own.diff_number.get() == number {
                match result {
                    Ok(diff) => own.old_diff.show(&change, &diff, false),
                    Err(_) => own.old_diff.say(t("Git could not do it.")),
                }
            }
        });
    }

    // ── Branches ──

    fn show_branches(&self) {
        let branches = {
            let refs = self.repo.refs.borrow();
            Rc::new(refs.here.iter().chain(&refs.server).cloned().collect::<Vec<_>>())
        };
        if *self.listed.borrow() == branches {
            return;
        }
        let row = |b: &Branch| {
            let server = match (&b.remote, &b.upstream) {
                (Some(remote), _) => tf("only on the server ({0})", &[remote]),
                (None, Some(upstream)) if b.is_gone => tf("{0}, removed there", &[upstream]),
                (None, Some(upstream)) => upstream.clone(),
                (None, None) => t("only on this computer").to_string(),
            };
            vec![format!("{} {}", if b.is_current { "✓" } else { "   " }, b.name), server, date_text(b.last.time)]
        };
        self.listed.replace(branches.clone());
        self.branches.set(branches.iter().map(row));
        self.switch.set_sensitive(branches.first().is_some_and(|b| !b.is_current));
    }

    fn switch_to(self: &Rc<Self>, row: Option<usize>) {
        let branch = row.and_then(|row| self.listed.borrow().get(row).cloned());
        if let Some(branch) = branch {
            self.app.switch_branch(&Desk::Window(self.clone()), &self.repo, &branch);
        }
    }
}

/// The lists on the left, narrower than what they show.
fn side_by_side(left: &impl IsA<gtk::Widget>, right: &impl IsA<gtk::Widget>, width: i32) -> gtk::Paned {
    left.set_size_request(300, -1);
    right.set_size_request(420, -1);
    let line = gtk::Paned::builder().shrink_start_child(false).shrink_end_child(false).resize_start_child(false).position(width).build();
    line.set_start_child(Some(left));
    line.set_end_child(Some(right));
    line
}
