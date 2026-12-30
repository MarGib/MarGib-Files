//! The Git window: what has changed and can be committed, the history, and all branches. One for each repository.

use super::columns::Columns;
use super::diff::{DiffPane, one_line};
use super::files::{File, Files};
use super::git::{Desk, Repo, SERVER, ask_author, set_face, show_commit_button, show_server_button};
use super::gitconflict::Conflicts;
use super::githistory::History;
use super::gitline::Line;
use super::gitshelf::Shelf;
use super::gitside::{Place, Side};
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::pathbar::{Click, PathBar};
use super::style::{blocking, icon_color, spawn};
use super::tools::button;
use super::versions::{Asked, End};
use super::{App, dialogs, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::Cancel;
use margib_core::git::Repository;
use margib_core::git::branches::Branch;
use margib_core::git::changes::{Diff, Doubt};
use margib_core::git::guard::{ending, pattern, without_comments};
use margib_core::git::history::Filter;
use margib_core::git::parts::{Chosen, Last};
use margib_core::git::status::{Change, Next, Sign};
use margib_core::git::undo::{Operation, Step, Way};
use margib_core::names::size_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

/// What the window opens with.
pub enum Page {
    Changes,
    /// The history as it was left
    Log,
    /// Commits that touched a path, which is a file or a folder
    History(PathBuf, bool),
    /// One commit in the history
    Commit(String),
    Branches,
    /// Files that both sides have changed
    Conflicts,
    /// Changes put aside, as long as there are any
    Aside,
}

/// The pages of the window by their names, and the part of the width that the list gets on each
const PAGES: [(&str, f64); 3] = [("changes", 0.42), ("history", 0.55), ("aside", 0.42)];

/// A longer first line of a description is cut in many places that show it
const LONG: i32 = 72;

pub struct GitWindow {
    pub(super) app: Rc<App>,
    pub repo: Rc<Repo>,
    pub window: gtk::Window,
    name: PathBar,
    columns: Columns,
    pub side: Rc<Side>,
    history: Rc<History>,
    shelf: Rc<Shelf>,
    conflicts: Rc<Conflicts>,
    aside: gtk::Button,
    middle: gtk::Stack,
    right: gtk::Stack,
    page: Cell<usize>,
    /// The part of the width of the list, for each page
    widths: Cell<[f64; PAGES.len()]>,
    act: gtk::Button,
    server: Vec<(&'static str, gtk::Button)>,
    note: gtk::Label,
    pub(super) line: Line,
    /// The columns with the output of a command below them
    halves: gtk::Paned,
    stop: gtk::Button,
    back: gtk::Button,
    /// The last operation that a button can take back
    last: RefCell<Option<(Step, Way)>>,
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
    compare: gtk::Button,
    /// Files that the user has checked or unchecked
    decided: RefCell<HashMap<PathBuf, bool>>,
    shown: RefCell<Option<(Change, Diff)>>,
    /// Files of which only some parts are chosen
    parts: RefCell<HashMap<PathBuf, Chosen>>,
    amend: gtk::CheckButton,
    last_commit: RefCell<Last>,
    /// What was typed before the description of the last commit came in its place
    typed: RefCell<String>,
    /// What a description begins with by the settings of Git
    template: RefCell<String>,
    recent: gtk::Button,
    /// Shown when the first line gets long
    length: gtk::Label,
    is_committing: Cell<bool>,
    /// Late answers are recognized by these
    list_number: Cell<u32>,
    diff_number: Cell<u32>,
}

impl GitWindow {
    pub fn open(app: &Rc<App>, repo: &Rc<Repo>, page: Page) {
        if let Some(own) = app.git_window(repo) {
            own.take_folder();
            own.window.present();
            return own.go_to(page);
        }
        let (app, repo) = (app.clone(), repo.clone());
        spawn(async move {
            // Here the question about trust comes, before there is a window with nothing in it
            let look = |r: &Repository, _: &Cancel| Ok((r.status(Path::new(""))?, r.refs()?));
            let Some((status, refs)) = app.run_git(&Desk::Main, &repo, "Git", None, look).await else { return };
            repo.status.replace(Some(Rc::new(status)));
            repo.refs.replace(Rc::new(refs));
            if let Some(own) = app.git_window(&repo) {
                own.window.present();
                return own.go_to(page);
            }
            let own = GitWindow::build(&app, &repo);
            app.add_git_window(&own);
            own.show_status();
            own.go_to(page);
            own.window.present();
            // Git may remember what it has looked at, so that it is quick from now on
            if let Some(repository) = app.repository(&repo) {
                let _ = blocking(move || repository.refresh()).await;
            }
            app.refresh_repo(&repo);
        });
    }

    fn build(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, &format!("Git — {}", repo.name()), 1240.min(screen.width() - 40));
        window.set_default_height(760.min(screen.height() - 70));
        window.set_resizable(true);
        window.set_size_request(900, 560);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        window.add_css_class("git");
        body.set_spacing(8);
        let make = |title: &str, class: &str| button(title, class, || ());
        let (edit, restore) = (make(&format!("{} F4", t("Edit")), "button"), make(t("Restore…"), "button"));
        set_tip(&restore, t("Restore Last Version…"));
        let compare = make(t("Side by Side"), "button");
        set_tip(&compare, &format!("{}   Ctrl+E", t("Compare Versions")));
        let side = Side::new(app);
        let history = History::new(app, repo);
        let shelf = Shelf::new(app, repo);
        let conflicts = Conflicts::new(app, repo);
        let stack = || gtk::Stack::builder().hhomogeneous(false).vhomogeneous(false).build();
        let (middle, right) = (stack(), stack());
        let own = Rc::new(GitWindow {
            app: app.clone(),
            repo: repo.clone(),
            window,
            name: PathBar::default(),
            columns: Columns::new(side.root.upcast_ref(), middle.upcast_ref(), right.upcast_ref()),
            side,
            history,
            shelf,
            conflicts,
            aside: make(t("Put Aside for Later…"), "link"),
            middle,
            right,
            page: Default::default(),
            widths: Cell::new(PAGES.map(|p| p.1)),
            act: make("", "button"),
            server: SERVER.iter().map(|(id, _)| (*id, make("", "button"))).collect(),
            note: label("", "status"),
            line: Line::new(),
            halves: gtk::Paned::builder()
                .orientation(gtk::Orientation::Vertical)
                .vexpand(true)
                .shrink_start_child(false)
                .shrink_end_child(false)
                .resize_end_child(false)
                .css_classes(["halves"])
                .build(),
            stop: make(t("Cancel"), "button"),
            back: make("", "button"),
            last: Default::default(),
            work: Default::default(),
            said: Default::default(),
            files: Files::new(t("Changes"), true),
            all: gtk::CheckButton::new(),
            count: label("", "dim"),
            message: gtk::TextView::builder().wrap_mode(gtk::WrapMode::WordChar).accepts_tab(false).css_classes(["message"]).build(),
            hint: gtk::Label::builder().label(t("Describe the changes")).halign(gtk::Align::Start).valign(gtk::Align::Start).can_target(false).css_classes(["hint"]).build(),
            author: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["small"]).build(),
            commit: make("", "primary"),
            commit_and_push: make(t("Commit and Push"), "button"),
            diff: DiffPane::new(app, &[&compare, &edit, &restore]),
            edit,
            restore,
            compare,
            decided: Default::default(),
            shown: Default::default(),
            parts: Default::default(),
            amend: gtk::CheckButton::builder().label(t("Correct the last commit")).css_classes(["amend"]).build(),
            last_commit: RefCell::new(Last::None),
            typed: Default::default(),
            template: Default::default(),
            recent: make(&format!("{} ▾", t("Recent Descriptions")), "link"),
            length: label("", "small"),
            is_committing: Default::default(),
            list_number: Default::default(),
            diff_number: Default::default(),
        });
        own.side.belong_to(&own);
        own.side.show_person();
        own.history.belong_to(&own);
        own.shelf.belong_to(&own);
        own.conflicts.belong_to(&own);
        own.lay_out(&body);
        own.connect();
        own
    }

    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let head = gtk::Box::builder().spacing(8).build();
        let icon = Icon::new("gitWindow", 20);
        icon.set_color(icon_color("color", super::commands::own_color("gitWindow")));
        icon.set_margin_start(4);
        head.append(&icon);
        self.name.set_size_request(200, 32);
        self.name.set_hexpand(true);
        self.name.show(vec![(self.repo.name(), self.repo.place.root.clone())]);
        head.append(&self.name);
        head.append(&self.act);
        self.server.iter().for_each(|(_, b)| head.append(b));
        body.append(&head);
        self.middle.add_named(&self.lay_out_changes(), Some(PAGES[0].0));
        self.middle.add_named(&self.history.middle, Some(PAGES[1].0));
        self.middle.add_named(&self.shelf.middle, Some(PAGES[2].0));
        self.right.add_named(&self.diff.root, Some(PAGES[0].0));
        self.right.add_named(&self.history.right, Some(PAGES[1].0));
        self.right.add_named(&self.shelf.right, Some(PAGES[2].0));
        let settings = self.app.settings.borrow();
        let mut widths = self.widths.get();
        for (width, (name, usual)) in widths.iter_mut().zip(PAGES) {
            *width = settings.number(&format!("gitWidth.{name}"), usual, 0.1, 0.9);
        }
        self.widths.set(widths);
        self.columns.set_sizes(settings.number("gitWidth.side", super::columns::LEFT_WIDTH, 100.0, 1000.0), widths[0]);
        let top = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).build();
        top.append(&self.conflicts.strip);
        top.append(&self.conflicts.root);
        top.append(&self.columns);
        self.halves.set_start_child(Some(&top));
        self.halves.set_end_child(Some(&self.line.pane));
        self.line.pane.set_height_request(110);
        // Suggestions lie over everything else and need no window of their own
        let all = gtk::Overlay::builder().child(&self.halves).build();
        all.add_overlay(&self.line.list);
        body.append(&all);

        self.note.set_ellipsize(gtk::pango::EllipsizeMode::End);
        self.line.bar.append(&self.note);
        self.stop.set_visible(false);
        self.line.bar.append(&self.stop);
        self.back.set_visible(false);
        self.line.bar.append(&self.back);
        self.line.bar.append(&label("Ctrl+L", "tabkey"));
        body.append(&self.line.bar);
    }

    fn lay_out_changes(&self) -> gtk::Box {
        let left = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "changes"]).overflow(gtk::Overflow::Hidden).build();
        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        top.append(&self.all);
        self.all.update_property(&[gtk::accessible::Property::Label(t("Select All"))]);
        top.append(&self.count);
        self.aside.set_hexpand(true);
        self.aside.set_halign(gtk::Align::End);
        top.append(&self.aside);
        left.append(&top);
        left.append(&self.files.root);
        left.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        let below = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["describe"]).build();
        let scroll = gtk::ScrolledWindow::builder().child(&self.message).height_request(84).css_classes(["messagebox"]).overflow(gtk::Overflow::Hidden).build();
        self.message.update_property(&[gtk::accessible::Property::Label(t("Describe the changes"))]);
        let field = gtk::Overlay::builder().child(&scroll).build();
        field.add_overlay(&self.hint);
        below.append(&field);
        let recent = gtk::Box::builder().spacing(8).build();
        recent.append(&self.recent);
        self.length.set_hexpand(true);
        self.length.set_halign(gtk::Align::End);
        self.length.set_visible(false);
        recent.append(&self.length);
        below.append(&recent);
        below.append(&self.amend);
        let line = gtk::Box::builder().spacing(8).homogeneous(true).build();
        line.append(&self.commit);
        line.append(&self.commit_and_push);
        for button in [&self.commit, &self.commit_and_push] {
            if let Some(name) = button.child().and_downcast::<gtk::Label>() {
                name.set_ellipsize(gtk::pango::EllipsizeMode::End);
            }
        }
        below.append(&line);
        below.append(&self.author);
        left.append(&below);
        left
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
        when(&self.recent, |w| w.show_recent());
        when(&self.aside, |w| {
            let words = w.message_text().lines().next().unwrap_or_default().to_string();
            w.put_aside(words, w.files.chosen(), w.files.list.borrow().len());
        });
        when(&self.compare, |w| w.compare());
        when(&self.restore, |w| {
            if let Some(change) = w.files.current() {
                w.app.restore_changes(Desk::Window(w.clone()), w.repo.clone(), vec![change]);
            }
        });
        when(&self.stop, |w| w.cancel());
        when(&self.act, |w| match w.repo.next() {
            Some(Next::Solve) => w.go_to(Page::Conflicts),
            Some(Next::Finish(_)) if w.conflicts.is_ready() => w.conflicts.finish(),
            // What only another program can finish. The message says so
            Some(Next::Finish(what)) => w.app.explain_unfinished(&Desk::Window(w.clone()), &w.repo, what),
            _ => w.go_to(Page::Changes),
        });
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
        let on = |run: fn(&Rc<GitWindow>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        self.columns.connect_moved(on(|w| {
            let (side, part) = w.columns.sizes();
            let mut widths = w.widths.get();
            widths[w.page.get()] = part;
            w.widths.set(widths);
            let mut settings = w.app.settings.borrow_mut();
            settings.set("gitWidth.side", format!("{side:.0}"));
            settings.set(&format!("gitWidth.{}", PAGES[w.page.get()].0), format!("{part:.4}"));
            drop(settings);
            w.app.save_soon();
        }));
        let own = Rc::downgrade(self);
        self.name.connect(move |click| {
            let Some(own) = own.upgrade() else { return };
            match click {
                Click::Branch(_) if own.columns.is_narrow() => own.columns.open_left(!own.columns.is_open()),
                Click::Branch(place) => own.show_repo_menu(place),
                _ => {}
            }
        });
        self.files.on_select(on(|w| w.show_diff()));
        self.files.on_check(on(|w| {
            let mut decided = w.decided.borrow_mut();
            for file in w.files.list.borrow().iter() {
                decided.insert(file.change.path.clone(), file.checked.get());
            }
            drop(decided);
            w.parts.borrow_mut().retain(|path, _| w.files.list.borrow().iter().any(|f| f.is_part.get() && f.change.path == *path));
            w.show_parts();
            w.show_count();
        }));
        self.files.on_ignore(on(|w| w.ignore_current(false)));
        let own = Rc::downgrade(self);
        self.files.on_menu(move |widget, at| {
            if let Some(own) = own.upgrade() {
                own.show_file_menu(widget, at);
            }
        });
        let own = Rc::downgrade(self);
        self.diff.on_part(move |n, is_on| {
            if let Some(own) = own.upgrade() {
                own.choose_part(n, is_on);
            }
        });
        let amend = on(|w| w.amend_changed());
        self.amend.connect_toggled(move |_| amend());
        let edit = on(|w| w.edit_file());
        self.files.view.connect_activate(move |_, _| edit());
        let own = Rc::downgrade(self);
        self.all.connect_toggled(move |all| {
            // Only a click of the user, not the box following the list
            if let Some(own) = own.upgrade().filter(|w| !w.is_all_right(all.is_active())) {
                own.files.check_all(all.is_active());
            }
        });
        let changed = on(|w| w.show_count());
        self.message.buffer().connect_changed(move |_| changed());

        let undo = on(|w| w.undo());
        self.back.connect_clicked(move |_| undo());

        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, code, state| {
            let Some(own) = own.upgrade() else { return glib::Propagation::Proceed };
            let ctrl = state.contains(gdk::ModifierType::CONTROL_MASK);
            let shift = state.contains(gdk::ModifierType::SHIFT_MASK);
            match super::commands::plain_key(key, code) {
                gdk::Key::l if ctrl && !shift => own.line.focus(),
                // The line has its own meaning for it, and only then the window
                gdk::Key::Escape if own.line.has_focus() => return glib::Propagation::Proceed,
                gdk::Key::Return if ctrl && own.is_solving() => own.conflicts.finish_file(),
                gdk::Key::Escape if own.is_solving() && own.work.borrow().is_none() => own.go_to(Page::Changes),
                gdk::Key::e | gdk::Key::F6 | gdk::Key::F4 if own.is_solving() => return glib::Propagation::Proceed,
                gdk::Key::Return if ctrl => own.start_commit(false),
                gdk::Key::w if ctrl => own.window.close(),
                gdk::Key::e if ctrl => own.compare(),
                // In a text field it takes back what was typed
                gdk::Key::z if ctrl && !shift && !own.is_typing() => own.undo(),
                gdk::Key::_1 if ctrl => own.go_to(Page::Changes),
                gdk::Key::_2 if ctrl => own.go_to(Page::Log),
                gdk::Key::_3 if ctrl => own.go_to(Page::Aside),
                gdk::Key::f if ctrl && shift => {
                    own.columns.open_left(true);
                    own.side.search.grab_focus();
                }
                gdk::Key::f if ctrl => {
                    own.go_to(Page::Log);
                    own.history.search.grab_focus();
                }
                gdk::Key::F4 => own.edit_file(),
                gdk::Key::F5 => own.app.read_whole_repo(&own.repo),
                gdk::Key::F6 => own.next_part(shift),
                gdk::Key::Escape if own.work.borrow().is_some() => own.cancel(),
                gdk::Key::Escape if own.columns.is_open() && own.side.search.text().is_empty() => own.columns.open_left(false),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.window.add_controller(keys);
        self.connect_line();
        self.connect_halves();
        let own = self.clone();
        self.window.connect_close_request(move |_| {
            own.cancel();
            own.history.stop();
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

    /// The output gets the height that it had the last time, up to half of the window.
    fn connect_halves(self: &Rc<Self>) {
        const KEY: &str = "gitOutput.height";
        let own = Rc::downgrade(self);
        let place = move || {
            let Some(own) = own.upgrade().filter(|w| w.line.pane.is_visible() && w.halves.height() > 0) else { return };
            let whole = f64::from(own.halves.height());
            let height = own.app.settings.borrow().number(KEY, 230.0, 60.0, 4000.0).min(whole / 2.0);
            own.halves.set_position((whole - height) as i32);
        };
        let again = place.clone();
        self.line.pane.connect_visible_notify(move |_| place());
        self.halves.connect_max_position_notify(move |_| again());
        let drag = gtk::GestureDrag::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(self);
        drag.connect_drag_end(move |_, _, _| {
            let Some(own) = own.upgrade().filter(|w| w.line.pane.is_visible()) else { return };
            own.app.settings.borrow_mut().set(KEY, own.line.pane.height().to_string());
            own.app.save_soon();
        });
        self.halves.add_controller(drag);
    }

    pub fn is_working(&self) -> bool {
        self.work.borrow().is_some()
    }

    pub fn go_to(self: &Rc<Self>, page: Page) {
        match page {
            Page::Changes => self.show_page(0),
            Page::Log => {
                if self.history.is_empty() {
                    self.history.show(Filter::default());
                }
                self.show_page(1);
            }
            Page::History(path, is_file) => {
                self.history.show_path(path, is_file);
                self.show_page(1);
            }
            Page::Commit(id) => {
                self.history.go_to(&id);
                self.show_page(1);
            }
            Page::Conflicts => {
                self.columns.set_visible(false);
                self.conflicts.show_page(true);
                self.show_buttons();
                self.conflicts.focus();
            }
            Page::Aside if self.shelf.is_empty() => {}
            Page::Aside => self.show_page(2),
            Page::Branches => {
                self.go_to(Page::Log);
                self.columns.open_left(true);
                self.side.search.grab_focus();
            }
        }
    }

    pub fn is_solving(&self) -> bool {
        self.conflicts.root.is_visible()
    }

    fn show_page(self: &Rc<Self>, n: usize) {
        self.conflicts.show_page(false);
        self.columns.set_visible(true);
        self.page.set(n);
        self.side.show_page(n);
        self.middle.set_visible_child_name(PAGES[n].0);
        self.right.set_visible_child_name(PAGES[n].0);
        self.columns.set_sizes(self.columns.sizes().0, self.widths.get()[n]);
        let focus = gtk::prelude::GtkWindowExt::focus(&self.window);
        let stays = focus.is_some_and(|f| f.is_ancestor(&self.side.root)) && !self.columns.is_narrow();
        self.columns.open_left(false);
        self.show_buttons();
        if !stays {
            self.focus_list();
        }
    }

    pub(super) fn focus_list(&self) -> bool {
        match self.page.get() {
            0 => self.files.view.grab_focus(),
            1 => self.history.focus(),
            _ => self.shelf.focus(),
        }
    }

    /// The keyboard goes around: the left part, the list, and what it is about.
    fn next_part(&self, back: bool) {
        let focus = gtk::prelude::GtkWindowExt::focus(&self.window);
        let parts: [&gtk::Widget; 3] = [self.side.root.upcast_ref(), self.middle.upcast_ref(), self.right.upcast_ref()];
        let now = parts.iter().position(|p| focus.as_ref().is_some_and(|f| f.is_ancestor(*p)));
        let first = if self.columns.is_narrow() && !self.columns.is_open() { 1 } else { 0 };
        let after = |n: usize| match back {
            true => n.checked_sub(1).filter(|n| *n >= first).unwrap_or(2),
            false => Some(n + 1).filter(|n| *n < 3).unwrap_or(first),
        };
        // A part with nothing in it is left out
        let mut next = now.map_or(first, after);
        for _ in 0..3 {
            let is_there = match next {
                1 => self.focus_list(),
                2 if self.page.get() == 1 => self.history.focus_files(),
                2 if self.page.get() == 2 => self.shelf.focus_files(),
                n => parts[n].child_focus(gtk::DirectionType::TabForward),
            };
            if is_there {
                break;
            }
            next = after(next);
        }
    }

    fn show_buttons(&self) {
        self.server.iter().for_each(|(id, button)| {
            show_server_button(button, &self.repo, id);
            if self.work.borrow().is_some() {
                button.set_sensitive(false);
            }
        });
        show_commit_button(&self.act, &self.repo);
        // Among the changes the button is below the description
        if self.is_solving() {
            set_face(&self.act, "check", t("Finish"), true);
            self.act.set_sensitive(self.conflicts.is_ready());
        }
        self.act.set_visible(self.page.get() != 0 || self.is_solving() || matches!(self.repo.next(), Some(Next::Finish(_) | Next::Solve)));
    }

    /// Everything that depends on the state of the repository, after it was read again.
    pub fn show_status(self: &Rc<Self>) {
        self.name.set_badge(Some(self.repo.badge()), &self.repo.tip());
        self.show_buttons();
        let refs = self.repo.refs.borrow().clone();
        self.side.set_refs(&refs);
        let (count, commit) = self.repo.status.borrow().as_ref().map_or((0, None), |s| (s.changes.len(), s.commit.clone()));
        self.side.show_count(count);
        self.history.refresh(&refs, count, commit);
        self.conflicts.refresh(matches!(self.repo.next(), Some(Next::Solve | Next::Finish(_))));
        self.read_changes();
        self.forget_files();
    }

    // ── Branches and tags ──

    fn show_repo_menu(self: &Rc<Self>, place: gdk::Rectangle) {
        let at = (f64::from(place.x()), f64::from(place.y() + place.height()));
        menu::popup(
            &self.app,
            &self.name,
            Some(at),
            [Entry::Head(self.app.repo_head(&self.repo, &Desk::Window(self.clone()))), Entry::Line, self.app.branch_list(&self.repo, &Desk::Window(self.clone()))]
                .into_iter()
                .chain(self.undo_entry())
                .collect(),
        );
    }

    /// Its history.
    pub fn show_place(self: &Rc<Self>, place: &Place) {
        self.history.show_place(place);
        self.show_page(1);
    }

    pub fn show_author(self: &Rc<Self>, email: &str) {
        self.history.show_author(Some(email.to_string()));
        self.show_page(1);
    }

    pub fn switch_to(self: &Rc<Self>, branch: &Branch) {
        self.app.switch_branch(&Desk::Window(self.clone()), &self.repo, branch);
    }

    pub fn show_place_menu(self: &Rc<Self>, place: &Place, widget: &gtk::Widget, at: (f64, f64)) {
        let entry = |symbol: &'static str, title: &str, run: fn(&Rc<GitWindow>, &Place)| {
            let (own, place) = (self.clone(), place.clone());
            Entry::Choice(Choice { symbol, ..Choice::new(title, || false, move || run(&own, &place)) })
        };
        let mut list = Vec::new();
        if let Place::Branch(branch) = place {
            if !branch.is_current {
                list.push(entry("check", t("Switch"), |w, p| {
                    if let Place::Branch(branch) = p {
                        w.switch_to(branch);
                    }
                }));
            }
            list.push(entry("gitHistory", t("Show History"), |w, p| w.show_place(p)));
            list.push(entry("gitDiff", t("Compare with the Main Branch"), |w, p| {
                if let Place::Branch(branch) = p {
                    w.compare_with_main(branch);
                }
            }));
            list.push(entry("plus", t("New Branch from Here…"), |w, p| {
                if let Place::Branch(branch) = p {
                    w.app.new_branch(&Desk::Window(w.clone()), &w.repo, Some((branch.last.id.clone(), branch.name.clone())));
                }
            }));
            list.push(entry("otherRight", t("Open in the Other Panel"), GitWindow::open_place));
            list.push(Entry::Line);
            let own = |run: fn(&Rc<App>, &Desk, &Rc<Repo>, &Branch)| {
                let (w, branch) = (self.clone(), branch.clone());
                move || run(&w.app, &Desk::Window(w.clone()), &w.repo, &branch)
            };
            let present = self.repo.branch();
            if !branch.is_current {
                let run = own(App::merge_branch);
                list.push(Entry::Choice(Choice { symbol: "gitWindow", ..Choice::new(tf("Merge into {0}…", &[&present]), || false, run) }));
                let run = own(App::move_onto_branch);
                list.push(Entry::Choice(Choice { symbol: "goUp", ..Choice::new(tf("Move {0} onto It…", &[&present]), || false, run) }));
            }
            let is_main = matches!(branch.name.as_str(), "main" | "master");
            if branch.remote.is_none() {
                if !branch.is_current && !is_main {
                    list.push(Entry::Choice(Choice { symbol: "moveToTrash", ..Choice::new(t("Delete Branch…"), || false, own(App::delete_branch)) }));
                }
                list.push(Entry::Choice(Choice {
                    symbol: "", ..Choice::new(t("Clean Up Merged Branches…"), || false, own(|app, desk, repo, _| app.clean_branches(desk, repo)))
                }));
            }
            // The branch of the server with its own name there
            let there =
                branch.remote.clone().map(|r| (r, branch.name.clone())).or_else(|| self.repo.place.config().upstream(&branch.name).map(|(r, n)| (r.to_string(), n.to_string())));
            if let Some((remote, name)) = there.filter(|(_, name)| !is_main && !branch.is_gone && !matches!(name.as_str(), "main" | "master")) {
                let w = self.clone();
                let run = move || w.app.delete_branch_on_server(&Desk::Window(w.clone()), &w.repo, remote.clone(), name.clone());
                list.push(Entry::Choice(Choice { symbol: "moveToTrash", ..Choice::new(t("Delete Branch on the Server…"), || false, run) }));
            }
        } else {
            list.push(entry("gitHistory", t("Show in History"), |w, p| {
                if let Place::Tag(tag) = p {
                    w.go_to(Page::Log);
                    w.history.go_to(&tag.last.id);
                }
            }));
            list.push(entry("gitDiff", t("Compare with Files on Disk"), |w, p| {
                if let Place::Tag(tag) = p {
                    let before = End::named(&tag.last.id, "tags", &tag.name);
                    w.app.compare_versions(&w.repo, Asked { before, after: End::disk(), paths: Vec::new(), file: None, note: String::new() });
                }
            }));
            list.push(entry("otherRight", t("Open in the Other Panel"), GitWindow::open_place));
            list.push(Entry::Line);
            if !self.repo.is_only_here() {
                list.push(entry("gitPush", t("Push Tag"), |w, p| {
                    if let Place::Tag(tag) = p {
                        w.app.send_tag(&Desk::Window(w.clone()), &w.repo, tag);
                    }
                }));
            }
            list.push(entry("moveToTrash", t("Delete Tag"), |w, p| {
                if let Place::Tag(tag) = p {
                    w.app.delete_tag(&Desk::Window(w.clone()), &w.repo, tag);
                }
            }));
        }
        list.push(Entry::Line);
        list.push(entry("copy", t("Copy Name"), |w, p| {
            w.window.clipboard().set_text(p.name());
            w.say(t("Name copied."));
        }));
        if let (Place::Branch(branch), Some(page)) = (place, self.repo.page().filter(|_| self.repo.is_on_github()))
            && (branch.remote.is_some() || branch.upstream.is_some() && !branch.is_gone)
        {
            let (app, address) = (self.app.clone(), format!("{page}/tree/{}", glib::Uri::escape_string(&branch.name, Some("/"), false)));
            list.push(Entry::Choice(Choice { symbol: "siteManager", ..Choice::new(t("Open on GitHub"), || false, move || app.open_link(&address)) }));
        }
        menu::popup(&self.app, widget, Some(at), list);
    }

    /// All files as they were there, next to those of today.
    fn open_place(self: &Rc<Self>, place: &Place) {
        let last = match place {
            Place::Branch(branch) => &branch.last,
            Place::Tag(tag) => &tag.last,
        };
        self.app.open_version(&self.repo, &last.id, place.name(), Path::new(""));
    }

    // ── Notes ──

    /// Stays for a few seconds in the bottom line.
    pub fn say(self: &Rc<Self>, text: &str) {
        self.say_with(text, None, Duration::from_secs(6));
    }

    /// The same with a button that takes the operation back.
    pub fn say_done(self: &Rc<Self>, text: &str) {
        self.say_with(text, Some(t("Undo")), Duration::from_secs(10));
    }

    fn say_with(self: &Rc<Self>, text: &str, back: Option<&str>, time: Duration) {
        self.said.set(self.said.get() + 1);
        self.note.set_text(text);
        self.back.set_visible(back.is_some());
        self.back.set_label(back.unwrap_or_default());
        self.note.announce(text, gtk::AccessibleAnnouncementPriority::Medium);
        let (own, number) = (Rc::downgrade(self), self.said.get());
        glib::timeout_add_local_once(time, move || {
            if let Some(own) = own.upgrade().filter(|w| w.said.get() == number) {
                own.note.set_text("");
                own.back.set_visible(false);
            }
        });
    }

    /// Something longer is under way; without a way to cancel it is over.
    pub fn show_work(&self, text: &str, cancel: Option<&Cancel>) {
        self.said.set(self.said.get() + 1);
        self.note.set_text(text);
        self.stop.set_visible(cancel.is_some());
        self.back.set_visible(false);
        self.work.replace(cancel.cloned());
        self.show_buttons();
    }

    pub(super) fn cancel(&self) {
        if let Some(work) = self.work.borrow().as_ref() {
            work.cancel();
        }
    }

    // ── The way back ──

    fn undo_entry(self: &Rc<Self>) -> Option<Entry> {
        let last = self.last.borrow();
        let (step, way) = last.as_ref().filter(|(_, way)| *way != Way::Sent)?;
        let title = if *way == Way::Broken { t("Return to the State Before").into() } else { tf("Undo: {0}", &[&name(step.operation)]) };
        let own = self.clone();
        Some(Entry::Choice(Choice { keys: "Ctrl+Z", ..Choice::new(&title, || false, move || own.undo()) }))
    }

    /// Whether a text field has the cursor.
    fn is_typing(&self) -> bool {
        gtk::prelude::GtkWindowExt::focus(&self.window).is_some_and(|w| w.is::<gtk::Editable>() || w.is::<gtk::TextView>())
    }

    /// Takes the last operation back. What it is, is asked anew, because another program may have been here.
    fn undo(self: &Rc<Self>) {
        if self.work.borrow().is_some() || self.is_committing.replace(true) {
            return;
        }
        self.show_count();
        let own = self.clone();
        spawn(async move {
            own.undo_now().await;
            own.is_committing.set(false);
            own.show_count();
        });
    }

    async fn undo_now(self: &Rc<Self>) {
        let desk = Desk::Window(self.clone());
        let undo = |r: &Repository, _: &Cancel| {
            let Some(step) = r.last_step()? else { return Ok(None) };
            let way = r.way_back(&step)?;
            let words = if matches!(way, Way::Free | Way::Broken) { r.undo(&step)? } else { None };
            Ok(Some((step, way, words)))
        };
        let Some(done) = self.app.run_git(&desk, &self.repo, t("Undo"), None, undo).await else { return };
        match done {
            None => self.say(t("There is nothing to undo.")),
            Some((_, Way::Sent, _)) => self.say(t("It is already on the server, so it cannot be undone.")),
            Some((_, Way::Changed, _)) => self.say(t("Something has changed since then, so it is not undone automatically.")),
            Some((step, _, words)) => {
                if let Some(words) = words {
                    let typed = self.message_text();
                    self.message.buffer().set_text(&if typed.is_empty() { words } else { format!("{words}\n\n{typed}") });
                }
                self.say(&tf("Undone: {0}", &[&name(step.operation)]));
                self.app.repo_changed(&self.repo);
                self.app.read_whole_repo(&self.repo);
            }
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
                let keys = repository.with_keys(&status.changes)?;
                let doubts: Vec<_> = status.changes.iter().map(|c| repository.doubt(c).or_else(|| keys.contains(&c.path).then_some(Doubt::Key))).collect();
                Ok::<_, margib_core::git::Problem>((
                    status.changes,
                    doubts,
                    repository.author()?,
                    repository.target().ok().flatten(),
                    repository.last_way().ok().flatten(),
                    repository.last_commit()?,
                    repository.template().ok().flatten(),
                    repository.shelved().unwrap_or_default(),
                ))
            };
            let Ok(Ok((changes, doubts, author, target, last, last_commit, template, shelved))) = blocking(read).await else { return };
            if own.list_number.get() != number {
                return;
            }
            own.set_last_commit(last_commit);
            own.set_template(template.unwrap_or_default());
            own.side.show_aside(shelved.len());
            own.shelf.set(shelved);
            if own.page.get() == 2 && own.shelf.is_empty() {
                own.go_to(Page::Changes);
            }
            let is_broken = last.as_ref().is_some_and(|l| l.1 == Way::Broken);
            let was_broken = own.last.replace(last).is_some_and(|l| l.1 == Way::Broken);
            let is_unfinished = matches!(own.repo.next(), Some(Next::Solve | Next::Finish(_)));
            if is_broken && !was_broken && !is_unfinished && own.work.borrow().is_none() {
                own.say_with(t("The last operation was interrupted."), Some(t("Return to the State Before")), Duration::from_secs(60));
            }
            let files = {
                let mut decided = own.decided.borrow_mut();
                decided.retain(|path, _| changes.iter().any(|c| c.path == *path));
                let mut parts = own.parts.borrow_mut();
                parts.retain(|_, chosen| changes.contains(&chosen.change));
                let file = |(change, doubt): (Change, Option<Doubt>)| {
                    let checked = decided.get(&change.path).copied().unwrap_or(doubt.is_none() && change.sign != Sign::Conflict);
                    let doubt = match doubt {
                        Some(Doubt::Secret) => t("May hold passwords or keys").into(),
                        Some(Doubt::Large(size)) => tf("Large file, {0}. GitHub takes up to 100 MB.", &[&size_text(size as i64)]),
                        Some(Doubt::Folder) => t("A repository of its own").into(),
                        Some(Doubt::Key) => t("Holds something that looks like a key").into(),
                        None => String::new(),
                    };
                    let is_part = Cell::new(parts.contains_key(&change.path));
                    File { checked: Cell::new(checked), is_part, doubt, ..File::new(change) }
                };
                changes.into_iter().zip(doubts).map(file).collect::<Vec<_>>()
            };
            own.side.show_count(files.len());
            own.side.set_mine(author.as_ref().map(|a| a.1.clone()));
            let is_same = own.files.list.borrow().len() == files.len()
                && own.files.list.borrow().iter().zip(&files).all(|(a, b)| a.change == b.change && a.checked == b.checked && a.is_part == b.is_part && a.doubt == b.doubt);
            if is_same {
                own.show_diff();
            } else {
                own.files.set(files, None);
            }
            own.author.set_text(&match author {
                Some((name, email)) => format!("{}\n{}", tf("As {0}, {1}", &[&name, &email]), t("It stays on this computer until you push it.")),
                None => t("Git will ask for your name first").to_string(),
            });
            let tip = target.map(|t| format!("{}/{}", t.remote, t.branch)).unwrap_or_default();
            own.server.iter().filter(|b| b.0 == "gitPush").for_each(|(_, b)| b.set_tooltip_text(Some(&tip).filter(|t| !t.is_empty()).map(String::as_str)));
            own.show_count();
        });
    }

    fn message_text(&self) -> String {
        let buffer = self.message.buffer();
        let text = buffer.text(&buffer.start_iter(), &buffer.end_iter(), false);
        let template = self.template.borrow();
        if template.is_empty() {
            return text.trim().to_string();
        }
        // The template alone says nothing
        let text = without_comments(&text);
        if text == without_comments(&template) { String::new() } else { text }
    }

    fn set_template(&self, text: String) {
        let buffer = self.message.buffer();
        let before = self.template.replace(text.clone());
        let shown = buffer.text(&buffer.start_iter(), &buffer.end_iter(), false);
        if before != text && (shown.is_empty() || shown == before.as_str()) {
            buffer.set_text(&text);
        }
    }

    fn show_recent(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move {
            let desk = Desk::Window(own.clone());
            let Some(list) = own.app.run_git(&desk, &own.repo, t("Recent Descriptions"), None, |r, _| r.descriptions()).await else { return };
            if list.is_empty() {
                return own.say(t("You have written no descriptions here yet."));
            }
            let entry = |text: String| {
                let first: String = text.lines().next().unwrap_or_default().chars().take(70).collect();
                let own = own.clone();
                Entry::Choice(Choice::new(one_line(&first), || false, move || own.insert_description(&text)))
            };
            let place = Some((0.0, f64::from(own.recent.height())));
            menu::popup(&own.app, &own.recent, place, list.into_iter().map(entry).collect());
        });
    }

    fn insert_description(&self, text: &str) {
        let buffer = self.message.buffer();
        if self.message_text().is_empty() {
            buffer.set_text(text);
        } else {
            buffer.insert_at_cursor(text);
        }
        self.message.grab_focus();
    }

    // ── Files that Git should not keep ──

    fn show_file_menu(self: &Rc<Self>, widget: &gtk::Widget, at: (f64, f64)) {
        let Some(change) = self.files.current() else { return };
        let entry = |symbol: &'static str, title: &str, keys: &'static str, run: fn(&Rc<GitWindow>)| {
            let own = self.clone();
            Entry::Choice(Choice { symbol, keys, ..Choice::new(title, || false, move || run(&own)) })
        };
        let mut list = vec![entry("gitDiff", t("Side by Side"), "Ctrl+E", |w| w.compare())];
        if change.sign != Sign::Deleted && !change.is_folder {
            list.push(entry("edit", t("Edit"), "F4", |w| w.edit_file()));
        }
        list.push(Entry::Line);
        list.push(entry("", t("Ignore"), "", |w| w.ignore_current(false)));
        if let Some(ending) = ending(&change.path).filter(|_| change.is_untracked && !change.is_folder) {
            list.push(entry("", &tf("Ignore All {0}", &[&String::from_utf8_lossy(&ending)]), "", |w| w.ignore_current(true)));
        }
        menu::popup(&self.app, widget, Some(at), list);
    }

    /// Writes the current file, or all with the same ending, into the list of ignored ones.
    fn ignore_current(self: &Rc<Self>, all: bool) {
        let Some(change) = self.files.current() else { return };
        let line = if all { ending(&change.path) } else { None }.unwrap_or_else(|| pattern(&change.path));
        let shown = if all { String::from_utf8_lossy(&line).into_owned() } else { change.path.display().to_string() };
        let own = self.clone();
        spawn(async move {
            let title = t("Ignore");
            let is_kept = !change.is_untracked;
            let message = t(
                "Git already keeps this file, so ignoring alone changes nothing. Should Git stop keeping it? The file stays on the disk, and the next commit removes it from the repository.",
            );
            if is_kept && !dialogs::confirm(&own.window, title, message, t("Stop Keeping"), false).await {
                return;
            }
            let path = change.path.clone();
            let run = move |r: &Repository, _: &Cancel| {
                r.ignore(&line)?;
                if is_kept { r.stop_keeping(&path) } else { Ok(()) }
            };
            if own.app.run_git(&Desk::Window(own.clone()), &own.repo, title, None, run).await.is_some() {
                own.say(&tf("Added to .gitignore: {0}", &[&shown]));
                own.app.repo_changed(&own.repo);
            }
        });
    }

    fn show_count(&self) {
        let (all, chosen) = (self.files.list.borrow().len(), self.files.chosen().len());
        self.count.set_text(&if all == 0 { t("No changes").into() } else { tf("Selected: {0} of {1}", &[&chosen, &all]) });
        self.all.set_sensitive(all > 0);
        // Before the first commit there is nothing to return to
        let has_commit = self.repo.status.borrow().as_ref().is_some_and(|s| s.commit.is_some());
        self.aside.set_visible(all > 0 && has_commit);
        self.all.set_inconsistent(chosen > 0 && chosen < all || !self.parts.borrow().is_empty());
        self.all.set_active(chosen > 0 && chosen == all);
        let is_amend = self.amend.is_active();
        let can = (chosen > 0 || is_amend) && !self.message_text().is_empty() && !self.is_committing.get();
        self.commit.set_label(&match (is_amend, chosen) {
            (false, 0) => t("Commit").into(),
            (false, _) => tf("Commit ({0})", &[&chosen]),
            (true, 0) => t("Correct Commit").into(),
            (true, _) => tf("Correct Commit ({0})", &[&chosen]),
        });
        self.commit.set_tooltip_text(Some("Ctrl+Enter"));
        self.commit.set_sensitive(can);
        self.commit_and_push.set_sensitive(can && !self.repo.is_only_here());
        let buffer = self.message.buffer();
        self.hint.set_visible(buffer.char_count() == 0);
        let first = buffer.start_iter();
        let mut end = first;
        if !end.ends_line() {
            end.forward_to_line_end();
        }
        self.length.set_visible(end.line_offset() >= LONG);
        self.length.set_text(&tf("First line: {0} characters", &[&end.line_offset()]));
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
            let Ok(result) = blocking(move || repository.diff(&asked)).await else { return };
            if own.diff_number.get() != number {
                return;
            }
            let is_same = own.shown.borrow().as_ref().is_some_and(|(c, _)| c.path == change.path);
            match result {
                Ok(diff) => {
                    let is_other = own.parts.borrow().get(&change.path).is_some_and(|chosen| chosen.diff != diff);
                    own.diff.show(&change, &diff, is_same);
                    own.shown.replace(Some((change, diff)));
                    if is_other {
                        own.forget_parts();
                    }
                    own.show_parts();
                }
                Err(_) => own.diff.say(t("Git could not do it.")),
            }
        });
    }

    // ── Parts of a file ──

    /// The boxes in the comparison follow the list of files.
    fn show_parts(&self) {
        let shown = self.shown.borrow();
        let Some((change, _)) = shown.as_ref() else { return };
        let is_checked = self.files.list.borrow().iter().any(|f| f.change.path == change.path && f.checked.get());
        let parts = self.parts.borrow();
        let chosen = parts.get(&change.path);
        self.diff.choose(|n| is_checked && chosen.is_none_or(|c| c.parts.contains(&n)));
    }

    fn choose_part(&self, n: usize, is_on: bool) {
        let shown = self.shown.borrow();
        let Some((change, diff)) = shown.as_ref() else { return };
        let list = self.files.list.borrow().clone();
        let Some(file) = list.iter().find(|f| f.change == *change) else { return };
        let count = diff.parts(change);
        let mut parts = self.parts.borrow_mut();
        let before = parts.remove(&change.path).map(|c| c.parts);
        let mut chosen = before.unwrap_or_else(|| if file.checked.get() { (0..count).collect() } else { Vec::new() });
        chosen.retain(|p| *p != n);
        if is_on {
            chosen.push(n);
        }
        file.checked.set(!chosen.is_empty());
        file.is_part.set(!chosen.is_empty() && chosen.len() < count);
        if file.is_part.get() {
            parts.insert(change.path.clone(), Chosen { change: change.clone(), diff: diff.clone(), parts: chosen });
        }
        drop(parts);
        self.decided.borrow_mut().insert(change.path.clone(), file.checked.get());
        self.files.show_checks();
        self.show_count();
    }

    /// The file on the screen has changed, so its parts are not what was chosen. Nothing of it is chosen now.
    fn forget_parts(self: &Rc<Self>) {
        let Some(path) = self.shown.borrow().as_ref().map(|(change, _)| change.path.clone()) else { return };
        self.parts.borrow_mut().remove(&path);
        self.decided.borrow_mut().insert(path.clone(), false);
        for file in self.files.list.borrow().iter().filter(|f| f.change.path == path) {
            file.checked.set(false);
            file.is_part.set(false);
        }
        self.files.show_checks();
        self.show_count();
        self.say(&tf("{0} has changed in the meantime. Look at the changes and choose the parts again.", &[&path.display()]));
    }

    // ── The last commit ──

    fn set_last_commit(&self, last: Last) {
        let is_free = matches!(last, Last::Free(_));
        self.amend.set_visible(last != Last::None);
        self.amend.set_sensitive(is_free);
        self.amend.set_tooltip_text(match last {
            Last::Sent => Some(t("This commit is already on the server. Make a new one.")),
            Last::Merge => Some(t("This commit joins two branches, so it cannot be corrected here.")),
            _ => None,
        });
        self.last_commit.replace(last);
        if !is_free {
            self.amend.set_active(false);
        }
    }

    fn amend_changed(&self) {
        let text = match &*self.last_commit.borrow() {
            Last::Free(words) if self.amend.is_active() => {
                self.typed.replace(self.message_text());
                words.clone()
            }
            _ => self.typed.take(),
        };
        self.message.buffer().set_text(&text);
        self.show_count();
    }

    /// The versions next to each other, in a window of their own.
    fn compare(self: &Rc<Self>) {
        match self.page.get() {
            0 => {}
            1 => return self.history.compare(),
            _ => return,
        }
        let file = self.files.current().map(|c| c.path);
        self.app.compare_versions(&self.repo, Asked { before: End::last(), after: End::disk(), paths: Vec::new(), file, note: String::new() });
    }

    /// Only what was added in a branch since it left the main one.
    fn compare_with_main(self: &Rc<Self>, branch: &Branch) {
        let (own, branch) = (self.clone(), branch.clone());
        spawn(async move {
            let desk = Desk::Window(own.clone());
            let id = branch.last.id.clone();
            let look = move |r: &Repository, _: &Cancel| {
                let Some(main) = r.main_branch()? else { return Ok(None) };
                Ok(Some((r.fork(&main, &id)?, r.distance(&main, &id)?, main)))
            };
            let Some(found) = own.app.run_git(&desk, &own.repo, t("Compare Versions"), None, look).await else { return };
            let Some((fork, (new, missing), main)) = found else { return own.say(t("There is no main or master branch in this repository.")) };
            if main == branch.whole_name() {
                return own.say(t("This is the main branch."));
            }
            let Some(fork) = fork else { return own.say(t("These branches have nothing in common.")) };
            let main = main.trim_start_matches("refs/heads/").trim_start_matches("refs/remotes/");
            let note = tf("{0} against {1}: new commits {2}, missing {3}", &[&branch.name, &main, &new, &missing]);
            let before = End::named(&fork, "gitWindow", tf("{0} when {1} began", &[&main, &branch.name]));
            let after = End::named(&branch.last.id, "gitWindow", &branch.name);
            own.app.compare_versions(&own.repo, Asked { before, after, paths: Vec::new(), file: None, note });
        });
    }

    fn edit_file(self: &Rc<Self>) {
        if self.page.get() != 0 {
            return;
        }
        if let Some(change) = self.files.current().filter(|c| c.sign != Sign::Deleted && !c.is_folder) {
            self.app.view_file(&self.repo.place.root.join(&change.path), true);
        }
    }

    fn start_commit(self: &Rc<Self>, push: bool) {
        let (text, changes) = (self.message_text(), self.files.chosen());
        if self.page.get() != 0 || text.is_empty() || changes.is_empty() && !self.amend.is_active() || self.is_committing.replace(true) {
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
        let doubtful: Vec<String> = {
            let list = self.files.list.borrow();
            let is_chosen = |f: &&File| !f.doubt.is_empty() && changes.contains(&f.change);
            list.iter().filter(is_chosen).map(|f| format!("{}: {}", f.change.path.display(), f.doubt)).collect()
        };
        if !doubtful.is_empty() {
            let message = format!("{}\n\n{}", t("Should these files really be committed? After a push, others can see them."), super::tools::list_of_problems(&doubtful));
            if !dialogs::confirm_unlikely(&self.window, title, &message, t("Commit")).await {
                return false;
            }
        }
        let count = changes.len();
        let committed: Vec<_> = changes.iter().map(|c| c.path.clone()).collect();
        let parts: Vec<Chosen> = self.parts.borrow().values().filter(|c| committed.contains(&c.change.path)).cloned().collect();
        let whole: Vec<Change> = changes.into_iter().filter(|c| parts.iter().all(|p| p.change.path != c.path)).collect();
        let is_amend = self.amend.is_active();
        let rest: Vec<_> = parts.iter().map(|p| p.change.path.clone()).collect();
        if self.app.run_git(&desk, &self.repo, title, None, move |r, _| r.commit_parts(&text, &whole, &parts, is_amend)).await.is_none() {
            return false;
        }
        self.typed.replace(self.template.borrow().clone());
        self.amend.set_active(false);
        self.message.buffer().set_text(&self.template.borrow());
        // What was left out stays left out
        let mut decided = self.decided.borrow_mut();
        decided.retain(|path, _| !committed.contains(path));
        decided.extend(rest.into_iter().map(|path| (path, false)));
        drop(decided);
        self.parts.borrow_mut().clear();
        self.say_done(&if is_amend { t("The commit is corrected.").into() } else { tf("Committed files: {0}", &[&count]) });
        self.app.read_whole_repo(&self.repo);
        true
    }
}

/// An operation after "Undo: ".
fn name(operation: Operation) -> &'static str {
    t(match operation {
        Operation::Commit => "commit|undo",
        Operation::Amend => "correction of a commit|undo",
        Operation::Pull => "pull|undo",
        Operation::Merge => "merge|undo",
        Operation::Rebase => "moving a branch|undo",
        Operation::Tidy => "tidying up commits|undo",
        Operation::Revert => "safe undoing|undo",
        Operation::Move => "copying commits|undo",
        Operation::DeleteBranch => "deleting a branch|undo",
        Operation::DeleteTag => "deleting a tag|undo",
        Operation::DropStash => "deleting changes put aside|undo",
        Operation::Typed => "a typed command|undo",
    })
}
