//! The history in the Git window: commits with the graph of their branches, a search, and what one commit changed.

use super::diff::DiffPane;
use super::files::{File, Files};
use super::git::{Desk, Repo};
use super::gitrows::{CommitRow, Content, Hit, Line, Mark, Rows, Sort, words};
use super::gitside::Place;
use super::gitwindow::{GitWindow, Page};
use super::menu::{self, Choice, Entry};
use super::style::{background, spawn};
use super::tools::button;
use super::versions::{Asked, End};
use super::{App, dialogs, icon_button, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::git::branches::{Branch, Refs};
use margib_core::git::compare::Version;
use margib_core::git::history::{Commit, Filter, Log, Look};
use margib_core::git::past::Seen;
use margib_core::git::run::Stopper;
use margib_core::git::status::Sign;
use margib_core::git::{Problem, Repository};
use margib_core::names::date_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, OnceCell, RefCell};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::rc::{Rc, Weak};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// The first screen comes quickly, and the rest in larger parts
const FIRST: usize = 200;
const PAGE: usize = 3000;

/// Where the search looks.
#[derive(Clone, Copy, PartialEq)]
enum Way {
    Words,
    Changed,
    Name,
    /// In the files as they were at the chosen commit
    Files,
}
const WAYS: [(Way, &str); 4] =
    [(Way::Words, "Description and Author"), (Way::Changed, "Changed Text"), (Way::Name, "Identifier, Branch or Tag"), (Way::Files, "Files of This Version")];

/// Where to go once there is something to go to.
#[derive(Clone, Copy, PartialEq)]
enum Step {
    Next,
    Previous,
}

/// What the search has found so far. It is filled from another thread.
#[derive(Default)]
struct Found {
    ids: Mutex<Vec<String>>,
    is_done: AtomicBool,
}

pub struct History {
    app: Rc<App>,
    repo: Rc<Repo>,
    owner: OnceCell<Weak<GitWindow>>,
    pub middle: gtk::Box,
    pub right: gtk::Box,

    pub search: gtk::Entry,
    way: Cell<Way>,
    way_button: gtk::Button,
    place: gtk::Label,
    moves: gtk::Box,
    from: gtk::Button,
    from_name: gtk::Label,
    /// The path and the person that the history is limited to
    limits: gtk::Box,
    /// Shown when there are unsent commits that can be put in order
    unsent: gtk::Box,
    unsent_count: gtk::Label,

    view: gtk::ListView,
    scroll: gtk::ScrolledWindow,
    rows: Rows,
    selection: gtk::MultiSelection,
    note: gtk::Label,
    pages: gtk::Stack,
    lines: RefCell<Vec<Rc<Line>>>,
    /// The number of each commit in the list above
    places: RefCell<HashMap<String, usize>>,
    /// How many files have changes that are not committed
    changes: Cell<usize>,
    lanes: Cell<usize>,
    marks: RefCell<HashMap<String, Rc<Vec<Mark>>>>,
    present: RefCell<Option<String>>,
    filter: RefCell<Filter>,
    /// Late answers are recognized by this
    number: Cell<u32>,
    reader: RefCell<Option<Log>>,
    reads: Cell<bool>,
    ended: Cell<bool>,
    /// The user wants to see the oldest commit
    to_end: Cell<bool>,
    is_read: Cell<bool>,
    /// The commit to go to when it comes
    wanted: RefCell<Option<String>>,

    asked: RefCell<Option<(Way, String)>>,
    search_number: Cell<u32>,
    stoppers: RefCell<Vec<Stopper>>,
    is_searching: Cell<bool>,
    found: RefCell<HashSet<String>>,
    /// Those that are in the list already, by their numbers in it
    hits: RefCell<Vec<usize>>,
    at_hit: Cell<Option<usize>>,
    step: Cell<Option<Step>>,

    subject: gtk::Label,
    about: gtk::Label,
    text: gtk::Label,
    text_scroll: gtk::ScrolledWindow,
    files: Rc<Files>,
    diff: DiffPane,
    compare: gtk::Button,
    /// The commit that was marked as the first of two to compare
    first: RefCell<Option<Commit>>,
    shown: RefCell<Option<Commit>>,
    show_number: Cell<u32>,
    diff_number: Cell<u32>,
}

impl History {
    pub fn new(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let rows = Rows::default();
        let selection = gtk::MultiSelection::new(Some(rows.clone()));
        let chosen = |name: &gtk::Label| {
            let line = gtk::Box::builder().spacing(6).build();
            line.append(name);
            line.append(&super::icons::Icon::new("down", 12));
            gtk::Button::builder().child(&line).css_classes(["button", "chooser"]).valign(gtk::Align::Center).build()
        };
        let from_name = gtk::Label::builder().ellipsize(gtk::pango::EllipsizeMode::Middle).max_width_chars(18).build();
        let wrapped = |class: &str| gtk::Label::builder().xalign(0.0).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).css_classes([class]).build();
        let vertical = |class: &str| gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes([class]).overflow(gtk::Overflow::Hidden).build();
        let compare = button(t("Side by Side"), "button", || ());
        set_tip(&compare, &format!("{}   Ctrl+E", t("Compare Versions")));
        let history = Rc::new(History {
            app: app.clone(),
            repo: repo.clone(),
            owner: OnceCell::new(),
            middle: vertical("card"),
            right: vertical("card"),
            search: gtk::Entry::builder().css_classes(["field", "searched"]).hexpand(true).build(),
            way: Cell::new(Way::Words),
            way_button: icon_button("down", 13, "small"),
            place: label("", "status"),
            moves: gtk::Box::new(gtk::Orientation::Horizontal, 0),
            from: chosen(&from_name),
            from_name,
            limits: gtk::Box::builder().spacing(6).css_classes(["limits"]).visible(false).build(),
            unsent: gtk::Box::builder().spacing(8).css_classes(["limits"]).visible(false).build(),
            unsent_count: label("", "dim"),
            view: gtk::ListView::builder().model(&selection).css_classes(["commits"]).build(),
            scroll: gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build(),
            rows,
            selection,
            note: gtk::Label::builder().wrap(true).justify(gtk::Justification::Center).css_classes(["note"]).build(),
            pages: gtk::Stack::builder().vexpand(true).build(),
            lines: Default::default(),
            places: Default::default(),
            changes: Default::default(),
            lanes: Default::default(),
            marks: Default::default(),
            present: Default::default(),
            filter: Default::default(),
            number: Default::default(),
            reader: Default::default(),
            reads: Default::default(),
            ended: Default::default(),
            to_end: Default::default(),
            is_read: Default::default(),
            wanted: Default::default(),
            asked: Default::default(),
            search_number: Default::default(),
            stoppers: Default::default(),
            is_searching: Default::default(),
            found: Default::default(),
            hits: Default::default(),
            at_hit: Default::default(),
            step: Default::default(),
            subject: wrapped("commitname"),
            about: wrapped("commitabout"),
            text: wrapped("words"),
            text_scroll: gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(96).build(),
            files: Files::new(t("Changed Files"), false),
            diff: DiffPane::new(app, &[&compare]),
            compare,
            first: Default::default(),
            shown: Default::default(),
            show_number: Default::default(),
            diff_number: Default::default(),
        });
        history.lay_out();
        history.connect();
        history.show_way();
        history
    }

    pub fn belong_to(&self, owner: &Rc<GitWindow>) {
        let _ = self.owner.set(Rc::downgrade(owner));
    }

    fn owner(&self) -> Option<Rc<GitWindow>> {
        self.owner.get()?.upgrade()
    }

    fn desk(&self) -> Desk {
        self.owner().map_or(Desk::Main, Desk::Window)
    }

    fn lay_out(&self) {
        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        let field = gtk::Overlay::builder().child(&self.search).hexpand(true).build();
        self.way_button.set_halign(gtk::Align::End);
        self.way_button.set_margin_end(3);
        field.add_overlay(&self.way_button);
        field.add_overlay(&super::style::lens());
        top.append(&field);
        for (symbol, title) in [("up", "Previous"), ("down", "Next|found")] {
            let step = icon_button(symbol, 13, "small");
            set_tip(&step, t(title));
            self.moves.append(&step);
        }
        self.moves.set_visible(false);
        self.place.set_width_chars(1);
        self.place.set_visible(false);
        top.append(&self.place);
        top.append(&self.moves);
        top.append(&self.from);
        self.middle.append(&top);
        self.middle.append(&self.limits);
        self.unsent_count.set_hexpand(true);
        self.unsent.append(&self.unsent_count);
        self.middle.append(&self.unsent);
        self.scroll.set_child(Some(&self.view));
        self.view.update_property(&[gtk::accessible::Property::Label(t("History"))]);
        self.pages.add_child(&self.scroll);
        self.pages.add_child(&self.note);
        self.middle.append(&self.pages);

        let head = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["commithead"]).build();
        for text in [&self.subject, &self.about, &self.text] {
            text.set_selectable(true);
            text.set_focusable(false);
        }
        head.append(&self.subject);
        head.append(&self.about);
        self.text_scroll.set_child(Some(&self.text));
        head.append(&self.text_scroll);
        self.right.append(&head);
        self.files.root.set_propagate_natural_height(true);
        self.files.root.set_max_content_height(170);
        self.files.root.set_min_content_height(38);
        self.files.view.set_vexpand(false);
        self.right.append(&self.files.root);
        self.right.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        self.diff.root.remove_css_class("card");
        self.diff.root.set_vexpand(true);
        self.right.append(&self.diff.root);
    }

    fn connect(self: &Rc<Self>) {
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(self);
        factory.connect_setup(move |_, item| {
            let (Some(history), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) else { return };
            let row = CommitRow::default();
            row.set_has_tooltip(true);
            let (own, item_of) = (Rc::downgrade(&history), item.downgrade());
            row.connect_query_tooltip(move |_, _, _, _, tip| {
                let (Some(history), Some(item)) = (own.upgrade(), item_of.upgrade()) else { return false };
                let text = history.content(item.position()).and_then(|c| if let Content::Commit { line, marks, .. } = c { Some(about_row(&line.commit, &marks)) } else { None });
                tip.set_text(text.as_deref());
                text.is_some()
            });
            let shown = row.clone();
            item.connect_selected_notify(move |item| shown.set_selected(item.is_selected()));
            let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
            let (own, item_of) = (Rc::downgrade(&history), item.downgrade());
            click.connect_released(move |click, _, x, y| {
                if let (Some(history), Some(item), Some(row)) = (own.upgrade(), item_of.upgrade(), click.widget()) {
                    if !item.is_selected() {
                        history.selection.select_item(item.position(), true);
                    }
                    history.show_menu(item.position(), &row, (x, y));
                }
            });
            row.add_controller(click);
            item.set_child(Some(&row));
        });
        let own = Rc::downgrade(self);
        factory.connect_bind(move |_, item| {
            let (Some(history), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) else { return };
            if let (Some(row), Some(content)) = (item.child().and_downcast::<CommitRow>(), history.content(item.position())) {
                item.set_accessible_label(&words(&content));
                row.set(content, item.position(), history.lanes.get());
                row.set_selected(item.is_selected());
            }
        });
        self.view.set_factory(Some(&factory));

        let own = Rc::downgrade(self);
        let order = super::tools::button(&format!("{}…", t("Put in Order")), "chip", move || {
            if let Some(history) = own.upgrade() {
                history.app.tidy_commits(&history.desk(), &history.repo);
            }
        });
        self.unsent.append(&order);

        let own = Rc::downgrade(self);
        self.selection.connect_selection_changed(move |_, _, _| {
            if let Some(history) = own.upgrade() {
                history.show_chosen();
            }
        });
        let own = Rc::downgrade(self);
        self.view.connect_activate(move |_, row| {
            if let Some(history) = own.upgrade().filter(|h| h.line_of(row).is_none())
                && let Some(owner) = history.owner()
            {
                owner.go_to(Page::Changes);
            }
        });
        let own = Rc::downgrade(self);
        self.scroll.vadjustment().connect_value_changed(move |a| {
            if let Some(history) = own.upgrade().filter(|_| a.value() + a.page_size() * 3.0 > a.upper()) {
                history.read_more();
            }
        });
        let own = Rc::downgrade(self);
        self.files.on_select(move || {
            if let Some(history) = own.upgrade() {
                history.show_diff();
            }
        });
        let own = Rc::downgrade(self);
        self.compare.connect_clicked(move |_| {
            if let Some(history) = own.upgrade() {
                history.compare();
            }
        });
        let own = Rc::downgrade(self);
        self.files.view.connect_activate(move |_, _| {
            if let Some(history) = own.upgrade() {
                history.compare();
            }
        });
        let own = Rc::downgrade(self);
        self.files.on_menu(move |widget, at| {
            if let Some(history) = own.upgrade() {
                history.show_file_menu(widget, at);
            }
        });
        let own = Rc::downgrade(self);
        self.about.connect_activate_link(move |_, link| {
            if let Some(history) = own.upgrade() {
                match link.strip_prefix("copy:") {
                    Some(id) => history.copy(id, t("Identifier copied.")),
                    None => history.go_to(link),
                }
            }
            glib::Propagation::Stop
        });

        let own = Rc::downgrade(self);
        self.from.connect_clicked(move |button| {
            if let Some(history) = own.upgrade() {
                menu::popup(&history.app, button, Some((0.0, f64::from(button.height()))), history.from_menu());
            }
        });
        let own = Rc::downgrade(self);
        self.way_button.connect_clicked(move |button| {
            if let Some(history) = own.upgrade() {
                menu::popup(&history.app, button, Some((0.0, f64::from(button.height()))), history.way_menu());
            }
        });
        let own = Rc::downgrade(self);
        self.search.connect_changed(move |_| {
            if let Some(history) = own.upgrade() {
                history.search_soon();
            }
        });
        let own = Rc::downgrade(self);
        self.search.connect_activate(move |_| {
            if let Some(history) = own.upgrade() {
                history.go(Step::Next);
            }
        });
        for (n, child) in std::iter::successors(self.moves.first_child(), |w| w.next_sibling()).filter_map(|w| w.downcast::<gtk::Button>().ok()).enumerate() {
            let own = Rc::downgrade(self);
            child.connect_clicked(move |_| {
                if let Some(history) = own.upgrade() {
                    history.go(if n == 0 { Step::Previous } else { Step::Next });
                }
            });
        }
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, _, state| {
            let Some(history) = own.upgrade() else { return glib::Propagation::Proceed };
            match key {
                gdk::Key::Return | gdk::Key::KP_Enter if state.contains(gdk::ModifierType::SHIFT_MASK) => history.go(Step::Previous),
                gdk::Key::Escape if !history.search.text().is_empty() => history.search.set_text(""),
                gdk::Key::Down | gdk::Key::KP_Down => drop(history.focus()),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.search.add_controller(keys);
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, _, state| {
            let is_end = matches!(key, gdk::Key::End | gdk::Key::KP_End) && !state.contains(gdk::ModifierType::SHIFT_MASK);
            let Some(history) = own.upgrade() else { return glib::Propagation::Proceed };
            // Another key means that the user does not wait for the end any more
            history.to_end.set(is_end && !history.ended.get());
            if !history.to_end.get() {
                return glib::Propagation::Proceed;
            }
            history.read_more();
            glib::Propagation::Stop
        });
        self.view.add_controller(keys);
        let keys = gtk::EventControllerKey::new();
        let own = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, state| {
            let is_menu = key == gdk::Key::Menu || key == gdk::Key::F10 && state.contains(gdk::ModifierType::SHIFT_MASK);
            let Some(history) = own.upgrade().filter(|_| is_menu) else { return glib::Propagation::Proceed };
            if let Some(row) = history.chosen().first() {
                let widget = history.view.focus_child().unwrap_or_else(|| history.view.clone().upcast());
                history.show_menu(*row, &widget, (40.0, f64::from(widget.height())));
            }
            glib::Propagation::Stop
        });
        self.view.add_controller(keys);
    }

    // ── The list ──

    /// The row for changes that are not committed is there only in the history of everything that leads here.
    fn has_first_row(&self) -> bool {
        let filter = self.filter.borrow();
        self.changes.get() > 0 && filter.has_graph() && filter.from.as_deref().is_none_or(|f| f == "HEAD")
    }

    fn line_of(&self, row: u32) -> Option<usize> {
        (row as usize).checked_sub(usize::from(self.has_first_row()))
    }

    fn row_of(&self, line: usize) -> u32 {
        (line + usize::from(self.has_first_row())) as u32
    }

    fn content(&self, row: u32) -> Option<Content> {
        let Some(n) = self.line_of(row) else {
            let is_next = self.lines.borrow().first().is_some_and(|l| Some(&l.commit.id) == self.present.borrow().as_ref());
            return Some(Content::Changes(tf("Changes not committed yet: {0}", &[&self.changes.get()]), is_next));
        };
        let line = self.lines.borrow().get(n)?.clone();
        let marks = self.marks.borrow().get(&line.commit.id).cloned().unwrap_or_default();
        let hit = match self.found.borrow().contains(&line.commit.id) {
            true if self.at_hit.get() == Some(n) => Hit::Current,
            true => Hit::Found,
            false => Hit::None,
        };
        Some(Content::Commit { line, marks, hit })
    }

    /// Rows on the screen show again what they are about.
    fn redraw(&self) {
        let mut child = self.view.first_child();
        while let Some(cell) = child {
            child = cell.next_sibling();
            let Some(row) = cell.first_child().and_downcast::<CommitRow>() else { continue };
            if let Some(content) = self.content(row.place()) {
                row.set(content, row.place(), self.lanes.get());
            }
        }
    }

    pub fn is_empty(&self) -> bool {
        !self.is_read.get()
    }

    pub fn show(self: &Rc<Self>, filter: Filter) {
        self.is_read.set(true);
        if let Some(owner) = self.owner() {
            owner.side.pick(filter.from.as_deref());
        }
        self.from_name.set_text(&match filter.from.as_deref() {
            None => t("All Branches").to_string(),
            Some("HEAD") => t("Current Branch").into(),
            Some(name) => ["refs/heads/", "refs/remotes/", "refs/tags/"].iter().find_map(|p| name.strip_prefix(p)).unwrap_or(name).into(),
        });
        self.filter.replace(filter);
        self.show_limits();
        self.read_again();
        self.stop_search();
        self.search_now();
    }

    fn change(self: &Rc<Self>, change: impl FnOnce(&mut Filter)) {
        let mut filter = self.filter.borrow().clone();
        change(&mut filter);
        if *self.filter.borrow() != filter || self.is_empty() {
            self.show(filter);
        }
    }

    pub fn show_from(self: &Rc<Self>, name: Option<String>) {
        self.change(|f| f.from = name);
    }

    pub fn show_author(self: &Rc<Self>, email: Option<String>) {
        self.change(|f| f.author = email);
    }

    pub fn show_path(self: &Rc<Self>, path: PathBuf, is_file: bool) {
        self.change(|f| *f = Filter { path, is_file, ..Filter::default() });
    }

    /// What the history is limited to, each with a way to end it.
    fn show_limits(self: &Rc<Self>) {
        while let Some(child) = self.limits.first_child() {
            self.limits.remove(&child);
        }
        let filter = self.filter.borrow().clone();
        let add = |text: String, end: fn(&Rc<History>)| {
            let line = gtk::Box::builder().spacing(6).build();
            line.append(&gtk::Label::builder().label(&text).ellipsize(gtk::pango::EllipsizeMode::Middle).build());
            line.append(&super::icons::Icon::new("close", 10));
            let chip = gtk::Button::builder().child(&line).css_classes(["chip"]).build();
            set_tip(&chip, &tf("Show all, not only {0}", &[&text]));
            let own = Rc::downgrade(self);
            chip.connect_clicked(move |_| {
                if let Some(history) = own.upgrade() {
                    end(&history);
                }
            });
            self.limits.append(&chip);
        };
        if !filter.path.as_os_str().is_empty() {
            add(filter.path.to_string_lossy().into_owned(), |h| {
                h.change(|f| {
                    f.path = PathBuf::new();
                    f.is_file = false;
                });
            });
        }
        if let Some(email) = &filter.author {
            let name = self.repo.refs.borrow().people().into_iter().find(|p| p.email.eq_ignore_ascii_case(email)).map_or(email.clone(), |p| p.name);
            add(name, |h| h.show_author(None));
        }
        self.limits.set_visible(self.limits.first_child().is_some());
    }

    fn count_unsent(self: &Rc<Self>) {
        let from = self.filter.borrow().from.clone();
        let present = self.present.borrow().as_ref().map(|name| format!("refs/heads/{name}"));
        let is_present = from.as_deref().is_none_or(|f| f == "HEAD" || Some(f) == present.as_deref());
        let (own, repository) = (self.clone(), self.app.repository(&self.repo).filter(|_| is_present));
        let number = self.number.get() + 1;
        spawn(async move {
            let unsent = background(move || repository.and_then(|r| r.unsent().ok()).unwrap_or_default()).await;
            if own.number.get() == number {
                own.unsent_count.set_text(&tf("Commits not sent yet: {0}", &[&unsent.len()]));
                own.unsent.set_visible(super::gittidy::can_tidy(&unsent));
            }
        });
    }

    /// From the beginning, because the repository or the filter has changed. The chosen commit stays chosen.
    fn read_again(self: &Rc<Self>) {
        self.count_unsent();
        if self.wanted.borrow().is_none() {
            let was = self.shown.borrow().as_ref().map(|c| c.id.clone());
            self.wanted.replace(was);
        }
        self.number.set(self.number.get() + 1);
        self.reads.set(false);
        self.ended.set(false);
        self.to_end.set(false);
        self.reader.take();
        self.read_more();
    }

    /// The next part of the history. The old list stays until the new one comes.
    fn read_more(self: &Rc<Self>) {
        if self.ended.get() || self.reads.get() {
            return;
        }
        let Some(repository) = self.app.repository(&self.repo) else { return };
        self.reads.set(true);
        let (history, number, filter) = (self.clone(), self.number.get(), self.filter.borrow().clone());
        let reader = self.reader.take();
        let is_first = reader.is_none();
        let count = match self.to_end.get() {
            _ if is_first => FIRST,
            true => usize::MAX,
            false => PAGE,
        };
        spawn(async move {
            let read = move || {
                let mut log = reader.map_or_else(|| repository.log(&filter), Ok)?;
                let page = log.next(count)?;
                Ok::<_, Problem>((page, log))
            };
            let Ok(answer) = gio::spawn_blocking(read).await else { return };
            if history.number.get() != number {
                return;
            }
            history.reads.set(false);
            match answer {
                Ok((page, log)) => {
                    history.ended.set(page.len() < count);
                    history.reader.replace(Some(log));
                    history.add(page, is_first);
                }
                Err(_) => {
                    history.ended.set(true);
                    history.add(Vec::new(), is_first);
                }
            }
        });
    }

    fn add(self: &Rc<Self>, page: Vec<(Commit, Option<margib_core::git::lanes::Row>)>, is_first: bool) {
        if is_first {
            self.lines.borrow_mut().clear();
            self.places.borrow_mut().clear();
            self.hits.borrow_mut().clear();
            self.at_hit.set(None);
            self.lanes.set(0);
        }
        let start = self.lines.borrow().len();
        let mut lanes = self.lanes.get();
        {
            let (mut lines, mut places) = (self.lines.borrow_mut(), self.places.borrow_mut());
            for (commit, row) in page {
                lanes = lanes.max(row.as_ref().map_or(0, |r| r.width()));
                places.insert(commit.id.clone(), lines.len());
                lines.push(Rc::new(Line { commit, row }));
            }
        }
        let is_wider = self.lanes.replace(lanes) != lanes;
        let count = self.row_of(self.lines.borrow().len()) as usize;
        if is_first {
            self.rows.replace(count);
        } else {
            self.rows.grow(count);
            if is_wider {
                self.redraw();
            }
        }
        if count == 0 {
            let filter = self.filter.borrow();
            let is_limited = !filter.path.as_os_str().is_empty() || filter.author.is_some();
            self.note.set_text(t(if is_limited { "Nothing found" } else { "There are no commits yet." }));
        }
        self.pages.set_visible_child(if count == 0 { self.note.upcast_ref::<gtk::Widget>() } else { self.scroll.upcast_ref() });
        self.find_hits(start);
        let wanted = self.wanted.borrow().clone();
        match wanted.as_ref().map(|id| self.places.borrow().get(id).copied()) {
            Some(Some(line)) => {
                self.wanted.take();
                self.choose(self.row_of(line), !is_first || self.selection.selection().is_empty());
            }
            // It can be far down, but in a filtered history it can be missing
            Some(None) if !self.ended.get() => self.read_more(),
            Some(None) => {
                self.wanted.take();
                self.choose(0, true);
            }
            None if is_first => self.choose(self.row_of(0).min(count.saturating_sub(1) as u32), false),
            None => {}
        }
        if count == 0 {
            self.show_chosen();
        }
        if self.to_end.get() {
            if self.ended.get() {
                self.to_end.set(false);
                self.choose(count.saturating_sub(1) as u32, true);
            } else {
                self.read_more();
            }
        }
        self.go_on();
    }

    fn chosen(&self) -> Vec<u32> {
        let set = self.selection.selection();
        (0..set.size()).map(|n| set.nth(n as u32)).collect()
    }

    /// Selects a row; when it is far away, it comes to the middle of the list.
    fn choose(self: &Rc<Self>, row: u32, bring: bool) {
        if row >= self.rows.n_items() {
            return;
        }
        if !self.selection.is_selected(row) || self.chosen().len() > 1 {
            self.selection.select_item(row, true);
        } else {
            self.show_chosen();
        }
        if bring {
            let (view, scroll) = (self.view.clone(), self.scroll.vadjustment());
            // Once the rows have their places
            glib::timeout_add_local_once(Duration::from_millis(30), move || {
                view.scroll_to(row, gtk::ListScrollFlags::FOCUS, None);
                let height = scroll.upper() / f64::from(view.model().map_or(1, |m| m.n_items().max(1)));
                let place = f64::from(row) * height;
                let is_edge = place < scroll.value() + height * 1.5 || place > scroll.value() + scroll.page_size() - height * 2.5;
                if is_edge && scroll.page_size() > height * 6.0 {
                    scroll.set_value(place - scroll.page_size() * 0.4);
                }
            });
        }
    }

    /// Goes to a commit wherever it is, even when the present filter hides it.
    pub fn go_to(self: &Rc<Self>, id: &str) {
        let known = self.places.borrow().get(id).copied();
        if let Some(line) = known {
            return self.choose(self.row_of(line), true);
        }
        self.wanted.replace(Some(id.to_string()));
        if self.is_empty() || self.ended.get() && *self.filter.borrow() != Filter::default() {
            return self.show(Filter::default());
        }
        self.read_more();
    }

    /// The state of the repository was read again.
    pub fn refresh(self: &Rc<Self>, refs: &Rc<Refs>, changes: usize, present: Option<String>) {
        let marks = marks_of(refs);
        let has_moved = *self.marks.borrow() != marks || *self.present.borrow() != present;
        let had_row = self.has_first_row();
        let is_other = self.changes.replace(changes) != changes;
        self.marks.replace(marks);
        self.present.replace(present);
        if self.is_empty() {
            return;
        }
        if has_moved {
            self.show_limits();
            return self.read_again();
        }
        if had_row != self.has_first_row() {
            let was = self.shown.borrow().as_ref().and_then(|c| self.places.borrow().get(&c.id).copied());
            self.rows.replace(self.row_of(self.lines.borrow().len()) as usize);
            self.choose(was.map_or(0, |line| self.row_of(line)), false);
        } else if is_other {
            self.redraw();
            if self.chosen() == [0] {
                self.show_chosen();
            }
        }
    }

    // ── What is shown ──

    fn from_menu(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |title: String, symbol: &'static str, from: Option<String>| {
            let (one, two, whose) = (self.clone(), self.clone(), from.clone());
            Entry::Choice(Choice { symbol, ..Choice::new(title, move || one.filter.borrow().from == whose, move || two.show_from(from.clone())) })
        };
        let mut list = vec![entry(t("All Branches").into(), "", None), entry(t("Current Branch").into(), "", Some("HEAD".into())), Entry::Line];
        let refs = self.repo.refs.borrow();
        list.extend(refs.here.iter().take(12).map(|b| entry(b.name.clone(), "gitWindow", Some(b.whole_name()))));
        list
    }

    fn way_menu(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |(way, title): &(Way, &'static str)| {
            let (one, two, way) = (self.clone(), self.clone(), *way);
            let choose = move || {
                two.way.set(way);
                two.show_way();
                two.search.grab_focus();
                two.search_now();
            };
            Entry::Choice(Choice::new(t(title), move || one.way.get() == way, choose))
        };
        WAYS.iter().map(entry).collect()
    }

    fn show_way(&self) {
        let title = t(WAYS.iter().find(|w| w.0 == self.way.get()).map_or("", |w| w.1));
        self.search.set_placeholder_text(Some(&tf("Search: {0}", &[&title.to_lowercase()])));
        set_tip(&self.search, &format!("{}   Ctrl+F", tf("Search: {0}", &[&title.to_lowercase()])));
        set_tip(&self.way_button, t("Where to search"));
    }

    fn show_chosen(self: &Rc<Self>) {
        let rows = self.chosen();
        let number = self.show_number.get() + 1;
        self.show_number.set(number);
        let line = rows.first().and_then(|row| self.line_of(*row)).and_then(|n| self.lines.borrow().get(n).cloned());
        let say = |subject: &str, about: &str| {
            self.shown.take();
            self.subject.set_text(subject);
            self.about.set_text(about);
            self.text_scroll.set_visible(false);
            self.files.set(Vec::new(), None);
            self.diff.say("");
        };
        if rows.len() > 1 {
            return say(&tf("Selected commits: {0}", &[&rows.len()]), t("Two commits can be compared: click them with the right button."));
        }
        let Some(line) = line else {
            return if rows.is_empty() || !self.has_first_row() {
                say("", "")
            } else {
                say(&tf("Changes not committed yet: {0}", &[&self.changes.get()]), t("Double-click or press Enter to see and commit them."))
            };
        };
        let commit = line.commit.clone();
        if self.shown.replace(Some(commit.clone())).is_some_and(|c| c.id == commit.id) {
            return;
        }
        self.subject.set_text(&commit.subject);
        self.show_about(&commit, None);
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (history, path) = (self.clone(), self.filter.borrow().path.clone());
        spawn(async move {
            // Keys that are held down go over many commits, and only the last one is wanted
            glib::timeout_future(Duration::from_millis(25)).await;
            if history.show_number.get() != number {
                return;
            }
            let own = commit.clone();
            let ask = move || (repository.message(&own), repository.files_of(&own), repository.is_sent(&own.id));
            let Ok((message, files, is_sent)) = gio::spawn_blocking(ask).await else { return };
            if history.show_number.get() != number {
                return;
            }
            history.show_about(&commit, is_sent.ok());
            let message = message.unwrap_or_default();
            let rest = message.split_once('\n').map_or("", |m| m.1).trim();
            history.text.set_text(rest);
            history.text_scroll.set_visible(!rest.is_empty());
            let files = files
                .unwrap_or_default()
                .into_iter()
                .map(|(change, counts)| File { change, checked: Cell::new(false), is_part: Cell::new(false), doubt: String::new(), counts })
                .collect();
            history.files.set(files, Some(&path).filter(|p| !p.as_os_str().is_empty()).map(PathBuf::as_path));
        });
    }

    fn show_about(&self, commit: &Commit, is_sent: Option<bool>) {
        let link = |id: &str| format!("<a href=\"{id}\">{}</a>", short(id));
        let mut text = format!("{} • {} • <a href=\"copy:{}\">{}</a>", glib::markup_escape_text(&commit.author), date_text(commit.time), commit.id, short(&commit.id));
        if is_sent == Some(false) {
            text += &format!(" • {}", t(if self.repo.is_only_here() { "only on this computer" } else { "not sent yet" }));
        }
        let before: Vec<_> = commit.parents.iter().map(|p| link(p)).collect();
        // Those that were made from it are always above
        let lines = self.lines.borrow();
        let place = self.places.borrow().get(&commit.id).copied().unwrap_or(0);
        let after: Vec<_> = lines[..place].iter().filter(|l| l.commit.parents.contains(&commit.id)).map(|l| link(&l.commit.id)).collect();
        let list = [("Before: {0}", before), ("After: {0}", after)].into_iter().filter(|l| !l.1.is_empty());
        let near: Vec<_> = list.map(|(title, links)| tf(title, &[&links.join(", ")])).collect();
        if !near.is_empty() {
            text += &format!("\n{}", near.join("   "));
        }
        self.about.set_markup(&text);
    }

    fn show_diff(self: &Rc<Self>) {
        let Some(commit) = self.shown.borrow().clone() else { return };
        let Some(change) = self.files.current() else { return self.diff.say(t("No files have changed in this commit.")) };
        let Some(repository) = self.app.repository(&self.repo) else { return };
        self.diff_number.set(self.diff_number.get() + 1);
        let (history, number) = (self.clone(), self.diff_number.get());
        spawn(async move {
            let asked = change.clone();
            let Ok(result) = gio::spawn_blocking(move || repository.diff_in(&commit, &asked)).await else { return };
            if history.diff_number.get() == number {
                match result {
                    Ok(diff) => history.diff.show(&change, &diff, false),
                    Err(_) => history.diff.say(t("Git could not do it.")),
                }
            }
        });
    }

    // ── Search ──

    fn stop_search(&self) {
        self.search_number.set(self.search_number.get() + 1);
        self.stoppers.take().iter().for_each(Stopper::stop);
        self.is_searching.set(false);
        self.asked.take();
        self.found.borrow_mut().clear();
        self.hits.borrow_mut().clear();
        self.at_hit.set(None);
        self.step.set(None);
    }

    /// When the typing pauses. Looking through all changed lines is long, so it waits for Enter.
    fn search_soon(self: &Rc<Self>) {
        self.stop_search();
        self.redraw();
        self.show_count();
        let (own, number) = (Rc::downgrade(self), self.search_number.get());
        if !matches!(self.way.get(), Way::Changed | Way::Files) {
            glib::timeout_add_local_once(Duration::from_millis(350), move || {
                if let Some(history) = own.upgrade().filter(|h| h.search_number.get() == number) {
                    history.search_now();
                }
            });
        }
    }

    fn search_now(self: &Rc<Self>) {
        self.stop_search();
        let text = self.search.text().trim().to_string();
        self.redraw();
        if text.is_empty() {
            return self.show_count();
        }
        if self.way.get() == Way::Files {
            return self.search_files(&text);
        }
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (way, filter) = (self.way.get(), self.filter.borrow().clone());
        self.asked.replace(Some((way, text.clone())));
        self.is_searching.set(true);
        self.step.set(Some(Step::Next));
        self.show_count();
        let found = Arc::new(Found::default());
        let (sender, receiver) = futures_channel::oneshot::channel();
        let filled = found.clone();
        std::thread::spawn(move || {
            look(&repository, way, &filter, &text, &filled, sender);
            filled.is_done.store(true, Ordering::Release);
        });
        let (history, number) = (self.clone(), self.search_number.get());
        spawn(async move {
            let stoppers = receiver.await.unwrap_or_default();
            if history.search_number.get() != number {
                return stoppers.iter().for_each(Stopper::stop);
            }
            history.stoppers.replace(stoppers);
            loop {
                let is_done = found.is_done.load(Ordering::Acquire);
                let new = std::mem::take(&mut *found.ids.lock().unwrap());
                if history.search_number.get() != number {
                    return;
                }
                history.is_searching.set(!is_done);
                if !new.is_empty() || is_done {
                    history.found.borrow_mut().extend(new);
                    history.hits.borrow_mut().clear();
                    history.find_hits(0);
                    history.redraw();
                    history.go_on();
                }
                if is_done {
                    return;
                }
                glib::timeout_future(Duration::from_millis(60)).await;
            }
        });
    }

    /// In a window of its own, because files are found and not commits.
    fn search_files(&self, text: &str) {
        let shown = self.shown.borrow().clone();
        let (id, label) = match &shown {
            Some(commit) => (commit.id.clone(), super::past::day(commit.time)),
            None => match self.present.borrow().clone() {
                Some(id) => (id.clone(), short(&id).to_string()),
                None => return,
            },
        };
        let seen = Seen { root: self.repo.place.root.clone(), id, label, inside: PathBuf::new() };
        super::search::open(&self.app, Some(seen), text);
    }

    /// Which commits of the list, from this one on, were found.
    fn find_hits(&self, start: usize) {
        let found = self.found.borrow();
        if !found.is_empty() {
            let lines = self.lines.borrow();
            self.hits.borrow_mut().extend((start..lines.len()).filter(|n| found.contains(&lines[*n].commit.id)));
        }
    }

    fn go(self: &Rc<Self>, step: Step) {
        let text = self.search.text().trim().to_string();
        let is_same = self.asked.borrow().as_ref().is_some_and(|a| *a == (self.way.get(), text));
        if is_same {
            self.step.set(Some(step));
            self.go_on();
        } else {
            self.search_now();
        }
    }

    /// Makes the step that was asked for, as soon as the place to go to is known.
    fn go_on(self: &Rc<Self>) {
        let Some(step) = self.step.get() else { return self.show_count() };
        let hits = self.hits.borrow().clone();
        let here = self.chosen().first().and_then(|r| self.line_of(*r));
        let is_whole = !self.is_searching.get() && hits.len() >= self.found.borrow().len() || self.ended.get();
        let is_new = self.at_hit.get().is_none();
        let next = match step {
            // The chosen commit is the first result when it was found
            Step::Next => hits.iter().find(|n| here.is_none_or(|h| **n > h || is_new && **n == h)).or(hits.first().filter(|_| is_whole)),
            Step::Previous => hits.iter().rev().find(|n| here.is_some_and(|h| **n < h)).or(hits.last().filter(|_| is_whole)),
        };
        match next.copied() {
            Some(line) => {
                self.step.set(None);
                self.at_hit.set(Some(line));
                self.redraw();
                let row = self.row_of(line);
                self.choose(row, true);
            }
            None if self.found.borrow().is_empty() => {
                if !self.is_searching.get() {
                    self.step.set(None);
                }
            }
            // Something was found further down than the list goes now
            None if !self.ended.get() => self.read_more(),
            None => self.step.set(None),
        }
        self.show_count();
    }

    fn show_count(&self) {
        let count = self.found.borrow().len();
        let text = match (self.asked.borrow().is_some(), self.is_searching.get()) {
            (false, _) => String::new(),
            (true, true) if count == 0 => t("Searching…").into(),
            (true, false) if count == 0 => t("Nothing found").into(),
            (true, is_searching) => {
                let at = self.at_hit.get().and_then(|n| self.hits.borrow().binary_search(&n).ok()).map_or(0, |n| n + 1);
                tf("{0} of {1}", &[&at, &format!("{count}{}", if is_searching { "…" } else { "" })])
            }
        };
        self.place.set_visible(!text.is_empty());
        self.place.set_width_chars(text.chars().count() as i32);
        self.place.set_text(&text);
        self.moves.set_visible(count > 1);
        if count == 0 && !text.is_empty() {
            self.search.add_css_class("wrong");
        }
        if count > 0 || text.is_empty() || self.is_searching.get() {
            self.search.remove_css_class("wrong");
        }
    }

    // ── The menu ──

    fn copy(&self, text: &str, said: &str) {
        self.view.clipboard().set_text(text);
        if let Some(owner) = self.owner() {
            owner.say(said);
        }
    }

    fn compare_ends(self: &Rc<Self>, before: End, after: End, file: Option<PathBuf>) {
        self.app.compare_versions(&self.repo, Asked { before, after, paths: Vec::new(), file, note: String::new() });
    }

    /// What is selected: a commit with the one before it, two commits, or the files with the last commit.
    pub fn compare(self: &Rc<Self>) {
        let rows = self.chosen();
        let commits: Vec<Commit> = rows.iter().filter_map(|r| self.line_of(*r)).filter_map(|n| self.lines.borrow().get(n).map(|l| l.commit.clone())).collect();
        match commits.as_slice() {
            [commit] => self.compare_ends(End::before(commit), End::commit(commit), self.files.current().map(|c| c.path)),
            // The older one is further down
            [newer, .., older] => self.compare_ends(End::commit(older), End::commit(newer), None),
            [] => self.compare_ends(End::last(), End::disk(), None),
        }
    }

    fn show_file_menu(self: &Rc<Self>, widget: &gtk::Widget, at: (f64, f64)) {
        let (Some(change), Some(commit)) = (self.files.current(), self.shown.borrow().clone()) else { return };
        let entry = |symbol: &'static str, title: &str, run: fn(&Rc<History>, PathBuf, Commit)| {
            let (own, path, commit) = (self.clone(), change.path.clone(), commit.clone());
            Entry::Choice(Choice { symbol, ..Choice::new(title, || false, move || run(&own, path.clone(), commit.clone())) })
        };
        let mut list = vec![entry("gitDiff", t("Compare Versions"), |h, _, _| h.compare()), entry("gitHistory", t("History of This File"), |h, path, _| h.show_path(path, true))];
        if change.sign != Sign::Deleted && !change.is_folder {
            list.push(entry("exportList", t("Save This Version As…"), |h, path, commit| h.save_version(path, commit)));
        }
        list.push(Entry::Line);
        list.push(entry("copy", t("Copy Path"), |h, path, _| h.copy(&h.repo.place.root.join(path).to_string_lossy(), t("Path copied."))));
        menu::popup(&self.app, widget, Some(at), list);
    }

    fn save_version(self: &Rc<Self>, path: PathBuf, commit: Commit) {
        let Some(owner) = self.owner() else { return };
        let history = self.clone();
        spawn(async move {
            let title = t("Save This Version As");
            let name = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            let name = match name.rsplit_once('.').filter(|n| !n.0.is_empty()) {
                Some((start, end)) => format!("{start} ({}).{end}", short(&commit.id)),
                None => format!("{name} ({})", short(&commit.id)),
            };
            let dialog = gtk::FileDialog::builder().title(title).initial_name(name).build();
            if let Some(folder) = history.repo.place.root.join(&path).parent() {
                dialog.set_initial_folder(Some(&gio::File::for_path(folder)));
            }
            let Some(to) = dialog.save_future(Some(&owner.window)).await.ok().and_then(|f| f.path()) else { return };
            let read = move |r: &Repository, _: &margib_core::Cancel| r.content(&Version::Commit(commit.id.clone()), &path, u64::MAX);
            let Some(content) = history.app.run_git(&history.desk(), &history.repo, title, None, read).await else { return };
            write_file(&owner, title, to, content.bytes).await;
        });
    }

    fn show_menu(self: &Rc<Self>, row: u32, widget: &gtk::Widget, at: (f64, f64)) {
        let Some(line) = self.line_of(row).and_then(|n| self.lines.borrow().get(n).cloned()) else { return };
        let commit = line.commit.clone();
        let name = short(&commit.id).to_string();
        let entry = |symbol: &'static str, title: String, run: Box<dyn Fn(&Rc<History>)>| {
            let own = self.clone();
            Entry::Choice(Choice { symbol, ..Choice::new(title, || false, move || run(&own)) })
        };
        let mut list = Vec::new();
        if self.chosen().len() == 2 {
            list.push(entry("gitDiff", t("Compare Selected").into(), Box::new(|h| h.compare())));
        }
        let own = commit.clone();
        list.push(entry("gitDiff", t("Compare with Files on Disk").into(), Box::new(move |h| h.compare_ends(End::commit(&own), End::disk(), None))));
        let first = self.first.borrow().clone();
        if let Some(first) = first.filter(|f| f.id != commit.id) {
            let title = tf("Compare with {0}, Marked First", &[&short(&first.id)]);
            let own = commit.clone();
            list.push(entry("gitDiff", title, Box::new(move |h| h.compare_ends(End::commit(&first), End::commit(&own), None))));
        }
        let own = commit.clone();
        list.push(entry(
            "check",
            t("Mark as First to Compare").into(),
            Box::new(move |h| {
                h.first.replace(Some(own.clone()));
                if let Some(owner) = h.owner() {
                    owner.say(t("Now choose the other commit from its menu."));
                }
            }),
        ));
        let (id, day) = (commit.id.clone(), super::past::day(commit.time));
        list.push(entry(
            "otherRight",
            t("Open in the Other Panel").into(),
            Box::new(move |h| {
                let filter = h.filter.borrow();
                let folder = if filter.is_file { filter.path.parent().unwrap_or(&filter.path) } else { &filter.path };
                h.app.open_version(&h.repo, &id, &day, folder);
            }),
        ));
        list.push(Entry::Line);
        let id = commit.id.clone();
        let short_name = name.clone();
        list.push(entry("plus", t("New Branch Here…").into(), Box::new(move |h| h.app.new_branch(&h.desk(), &h.repo, Some((id.clone(), short_name.clone()))))));
        let id = commit.id.clone();
        list.push(entry("tags", t("New Tag…").into(), Box::new(move |h| h.app.new_tag(&h.desk(), &h.repo, id.clone(), name.clone()))));
        let branches: Vec<Branch> = self.repo.refs.borrow().here.iter().filter(|b| b.last.id == commit.id && !b.is_current).take(8).cloned().collect();
        for branch in branches {
            let title = tf("Switch to {0}", &[&branch.name]);
            list.push(entry("gitWindow", title, Box::new(move |h| h.app.switch_branch(&h.desk(), &h.repo, &branch))));
        }
        list.push(Entry::Line);
        // Those that were chosen, or only this one. A joined branch cannot be taken over as one commit.
        let mut chosen: Vec<Commit> = self.chosen().into_iter().filter_map(|row| self.lines.borrow().get(self.line_of(row)?).map(|l| l.commit.clone())).collect();
        if !chosen.iter().any(|c| c.id == commit.id) {
            chosen = vec![commit.clone()];
        }
        chosen.reverse();
        if chosen.iter().all(|c| c.parents.len() < 2) {
            list.push(entry("copyToOther", t("Take Over to the Current Branch…").into(), Box::new(move |h| h.app.take_over(&h.desk(), &h.repo, chosen.clone()))));
        }
        let own = commit.clone();
        list.push(entry("undo", t("Revert Safely…").into(), Box::new(move |h| h.app.revert_commit(&h.desk(), &h.repo, own.clone()))));
        list.push(Entry::Line);
        let id = commit.id.clone();
        list.push(entry("copy", t("Copy Identifier").into(), Box::new(move |h| h.copy(&id, t("Identifier copied.")))));
        if commit.parents.len() < 2 {
            let own = commit.clone();
            list.push(entry("exportList", t("Save Changes as Patch…").into(), Box::new(move |h| h.save_patch(own.clone()))));
        }
        if let Some(page) = self.repo.page() {
            let title = if self.repo.is_on_github() { t("Open on GitHub") } else { t("Open Repository Page") };
            let address = if self.repo.is_on_github() { format!("{page}/commit/{}", commit.id) } else { page };
            list.push(entry("siteManager", title.into(), Box::new(move |h| h.app.open_link(&address))));
        }
        menu::popup(&self.app, widget, Some(at), list);
    }

    fn save_patch(self: &Rc<Self>, commit: Commit) {
        let Some(owner) = self.owner() else { return };
        let history = self.clone();
        spawn(async move {
            let title = t("Save Changes as Patch");
            let id = commit.id.clone();
            let desk = history.desk();
            let Some(patch) = history.app.run_git(&desk, &history.repo, title, None, move |r, _| r.patch(&id)).await else { return };
            // A name like the one that Git gives, without anything that a name cannot have
            let words: String = commit.subject.chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).take(50).collect();
            let name = words.split('-').filter(|w| !w.is_empty()).collect::<Vec<_>>().join("-");
            let dialog = gtk::FileDialog::builder().title(title).initial_name(format!("{name}.patch")).build();
            if let Some(folder) = history.repo.place.root.parent() {
                dialog.set_initial_folder(Some(&gio::File::for_path(folder)));
            }
            let Some(path) = dialog.save_future(Some(&owner.window)).await.ok().and_then(|f| f.path()) else { return };
            write_file(&owner, title, path, patch).await;
        });
    }

    pub fn show_place(self: &Rc<Self>, place: &Place) {
        self.show_from(Some(place.whole_name()));
    }

    pub fn focus_files(&self) -> bool {
        self.files.current().is_some() && self.files.view.grab_focus()
    }

    pub fn focus(&self) -> bool {
        // A list that was filled anew would begin at its first row
        if let Some(row) = self.chosen().first() {
            self.view.scroll_to(*row, gtk::ListScrollFlags::FOCUS, None);
        }
        self.view.grab_focus()
    }

    pub fn stop(&self) {
        self.stop_search();
        self.reader.take();
        self.number.set(self.number.get() + 1);
    }
}

/// Looks for commits on a thread of its own, and hands over a way to stop it first.
fn look(repository: &Repository, way: Way, filter: &Filter, text: &str, found: &Found, stoppers: futures_channel::oneshot::Sender<Vec<Stopper>>) {
    let streams = match way {
        Way::Name => {
            let id = repository.find_commit(text).ok().flatten();
            found.ids.lock().unwrap().extend(id);
            return;
        }
        Way::Words => repository.search(filter, Look::Words, text),
        Way::Changed => repository.search(filter, Look::Changed, text),
        Way::Files => return,
    };
    let Ok(streams) = streams else { return };
    let _ = stoppers.send(streams.iter().map(|s| s.stopper()).collect());
    for mut stream in streams {
        while let Ok(Some(id)) = stream.next() {
            found.ids.lock().unwrap().push(String::from_utf8_lossy(&id).into_owned());
        }
    }
}

fn marks_of(refs: &Refs) -> HashMap<String, Rc<Vec<Mark>>> {
    let mut all: HashMap<String, Vec<Mark>> = HashMap::new();
    let mut add = |id: &str, sort: Sort, name: String| all.entry(id.to_string()).or_default().push(Mark { sort, name });
    for branch in &refs.here {
        add(&branch.last.id, if branch.is_current { Sort::Present } else { Sort::Here }, branch.name.clone());
    }
    refs.tags.iter().for_each(|tag| add(&tag.last.id, Sort::Tag, tag.name.clone()));
    for branch in &refs.server {
        add(&branch.last.id, Sort::Server, format!("{}/{}", branch.remote.as_deref().unwrap_or_default(), branch.name));
    }
    all.into_iter().map(|(id, marks)| (id, Rc::new(marks))).collect()
}

fn about_row(commit: &Commit, marks: &[Mark]) -> String {
    let mut lines = vec![commit.subject.clone(), format!("{} <{}>", commit.author, commit.email), format!("{} • {}", date_text(commit.time), short(&commit.id))];
    lines.extend(marks.iter().map(Mark::words));
    lines.join("\n")
}

/// As long as people write it.
async fn write_file(owner: &Rc<GitWindow>, title: &str, path: PathBuf, bytes: Vec<u8>) {
    let to = path.clone();
    match gio::spawn_blocking(move || std::fs::write(to, bytes)).await {
        Ok(Ok(())) => owner.say(&tf("Saved: {0}", &[&path.file_name().unwrap_or_default().to_string_lossy()])),
        Ok(Err(e)) => dialogs::info(&owner.window, title, &e.to_string()),
        Err(_) => {}
    }
}

pub fn short(id: &str) -> &str {
    &id[..id.len().min(7)]
}

impl App {
    /// A tag at a commit. It stays on this computer.
    pub fn new_tag(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>, id: String, short: String) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let title = t("New Tag");
            let mut name = String::new();
            loop {
                let prompt = tf("The tag marks {0}, for example as a version. It stays on this computer.", &[&short]);
                let known = repo.refs.borrow().clone();
                let check = move |name: &str| match name {
                    "" => Some(t("Enter a name.").to_string()),
                    name if known.tags.iter().any(|t| t.name == name) => Some(t("This name is already taken.").to_string()),
                    _ => None,
                };
                let Some(typed) = dialogs::ask(&desk.window(&app), title, &prompt, &name, t("Create"), -1, check).await else { return };
                name = typed;
                let (own, id) = (name.clone(), id.clone());
                let create = move |r: &Repository, _: &margib_core::Cancel| if r.is_tag_name(&own)? { r.create_tag(&own, &id, "").map(|()| true) } else { Ok(false) };
                match app.run_git(&desk, &repo, title, None, create).await {
                    Some(true) => break,
                    Some(false) => dialogs::info(&desk.window(&app), title, t("Git does not allow this name. Leave out spaces and signs such as ~ ^ : ? * [.")),
                    None => return,
                }
            }
            desk.say(&app, &tf("Tag: {0}", &[&name]));
            app.refresh_repo(&repo);
        });
    }
}
