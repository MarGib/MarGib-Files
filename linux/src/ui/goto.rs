//! "Go To…": one field that finds bookmarks, visited folders, disks, servers and commands.

use super::App;
use super::commands::{self, Command};
use super::icons::Icon;
use super::menu::{Choice, Entry as MenuEntry};
use super::style::{background, blocking, spawn};
use super::{complete, dialogs, label, set_name};
use gtk::prelude::*;
use gtk::{gdk, gio, glib, pango};
use margib_core::archives::place as archives;
use margib_core::goto::{Entry, Finder, Kind, View, marks};
use margib_core::names::{date_text, display_name, now};
use margib_core::places::{self, Label, Visit};
use margib_core::text::{t, tf};
use margib_core::{disks, place, sites, store};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

/// How long a folder has to be open to count as visited
const STAY: Duration = Duration::from_secs(2);
const SAVED_EVERY: Duration = Duration::from_secs(30);
/// Visits from which a row tells how many there were, and not when the last one was
const MANY: u32 = 10;
/// More rows nobody reads
const MOST: usize = 200;
const PAGE: i32 = 8;

#[derive(Default)]
pub struct GoTo {
    open: RefCell<Option<Rc<Window>>>,
    /// The folder of each panel that was counted already
    counted: [RefCell<PathBuf>; 2],
    save_waits: Cell<bool>,
}

struct Window {
    app: Rc<App>,
    side: usize,
    veil: gtk::CenterBox,
    field: gtk::Entry,
    view: Cell<View>,
    /// In the view of bookmarks a letter opens one at once, until the user begins to search
    takes_letters: Cell<bool>,
    finder: RefCell<Finder>,
    visits: RefCell<HashMap<String, Visit>>,
    commands: RefCell<HashMap<String, &'static Command>>,
    shown: RefCell<Vec<usize>>,
    rows: gio::ListStore,
    selection: gtk::SingleSelection,
    list: gtk::ListView,
    scroll: gtk::ScrolledWindow,
    hint: gtk::Label,
    problem: gtk::Box,
}

fn symbol_of(kind: Kind) -> &'static str {
    match kind {
        Kind::Bookmark => "bookmark",
        Kind::Tab | Kind::Folder => "openSelected",
        Kind::Disk => "disk",
        Kind::Cloud => "cloud",
        Kind::Server => "network",
        Kind::Project => "gitWindow",
        Kind::Command => "",
    }
}

/// The path as people read it.
fn shown_path(entry: &Entry) -> String {
    let path = Path::new(&entry.path);
    sites::address_of(path).unwrap_or_else(|| margib_core::names::readable(path))
}

impl App {
    // ── Visited folders ──

    /// Counts the folder of a panel when it stays open for a while.
    pub fn linger(self: &Rc<Self>, side: usize) {
        let path = self.panel(side).path();
        if *self.goto.counted[side].borrow() == path {
            return;
        }
        let app = self.clone();
        glib::timeout_add_local_once(STAY, move || {
            if app.panel(side).path() == path {
                app.count_visit(side);
            }
        });
    }

    /// Something was done in the folder, or it was open long enough.
    pub fn count_visit(self: &Rc<Self>, side: usize) {
        let path = self.panel(side).path();
        if !self.options().remember_folders || self.goto.counted[side].replace(path.clone()) == path {
            return;
        }
        // Not folders of a phone or from the past; those of an archive have a path of their own
        let path = if place::of(&path).is_some() { archives::plain_path(&path) } else { Some(path) };
        let Some(path) = path.filter(|p| p.is_absolute()) else { return };
        places::visit(&path, now());
        if !self.goto.save_waits.replace(true) {
            let app = self.clone();
            glib::timeout_add_local_once(SAVED_EVERY, move || {
                app.goto.save_waits.set(false);
                drop(blocking(places::save));
            });
        }
    }

    // ── The window ──

    pub fn show_goto(self: &Rc<Self>, view: View) {
        let open = self.goto.open.borrow().clone();
        match open {
            Some(window) => window.set_view(if window.view.get() == View::Bookmarks { View::All } else { View::Bookmarks }),
            None => {
                let window = Window::new(self);
                self.layer.add_overlay(&window.veil);
                *self.goto.open.borrow_mut() = Some(window.clone());
                window.field.grab_focus();
                window.set_view(view);
            }
        }
    }

    /// Whether the key was for the window; nothing when it is closed.
    pub fn goto_key(self: &Rc<Self>, key: gdk::Key, typed: gdk::Key, mods: gdk::ModifierType) -> Option<bool> {
        let window = self.goto.open.borrow().clone();
        window.map(|w| w.key(key, typed, mods))
    }

    fn close_goto(self: &Rc<Self>) {
        if let Some(window) = self.goto.open.take() {
            self.layer.remove_overlay(&window.veil);
            self.panel(window.side).list.grab_focus();
        }
    }

    fn goto_entries(self: &Rc<Self>, side: usize) -> (Vec<Entry>, HashMap<String, Visit>, HashMap<String, &'static Command>) {
        let mut all = Vec::new();
        let labels = places::labels();
        let mut add = |kind, name: String, path: &Path| {
            if let Some(path) = path.to_str() {
                all.push(Entry::new(kind, name, path.into()));
            }
        };
        for path in store::bookmarks() {
            add(Kind::Bookmark, bookmark_name(&labels, &path), &path);
        }
        for side in 0..2 {
            for path in self.panel(side).tab_paths() {
                add(Kind::Tab, display_name(&path), &path);
            }
        }
        let places = self.sidebar.places();
        for (kind, name, path) in &places {
            add(*kind, name.clone(), path.as_deref().unwrap_or(Path::new("")));
        }
        for site in sites::load().into_iter().filter(|s| !places.iter().any(|p| p.0 == Kind::Server && p.1 == s.name)) {
            add(Kind::Server, site.name.clone(), Path::new(&site.uri()));
        }
        for project in self.project_paths() {
            add(Kind::Project, display_name(&project), &project);
        }
        let mut visits = HashMap::new();
        for visit in places::visits() {
            add(Kind::Folder, display_name(&visit.path), &visit.path);
            if let Some(path) = visit.path.to_str() {
                visits.insert(path.to_string(), visit);
            }
        }
        let (now, here) = (now(), self.panel(side).path());
        // The folder that is open already is no place to go to
        all.retain(|e| Path::new(&e.path) != here || e.path.is_empty());
        for entry in &mut all {
            if let Some(visit) = visits.get(&entry.path) {
                (entry.often, entry.last) = (places::often(visit, now), visit.last);
            }
            if entry.kind == Kind::Bookmark {
                entry.letter = labels.iter().find(|l| l.path == Path::new(&entry.path)).and_then(|l| l.letter);
            }
        }
        let mut known = HashMap::new();
        for command in commands::usable(self) {
            let title = command.whole_title(self);
            // Two commands for the same thing differ only in their keys
            if known.insert(title.clone(), command).is_none() {
                all.push(Entry::new(Kind::Command, title, String::new()));
            }
        }
        (all, visits, known)
    }

    // ── Names and letters of bookmarks ──

    pub fn rename_bookmark_entry(self: &Rc<Self>, path: &Path) -> MenuEntry {
        let (app, path) = (self.clone(), path.to_path_buf());
        MenuEntry::Choice(Choice { symbol: "rename", ..Choice::new(t("Rename Bookmark…"), || false, move || app.rename_bookmark(&path)) })
    }

    fn rename_bookmark(self: &Rc<Self>, path: &Path) {
        let labels = places::labels();
        let own = labels.iter().find(|l| l.path == path).cloned();
        let (window, content) = dialogs::frame(&self.window, t("Rename Bookmark…").trim_end_matches('…'), 420);
        window.set_modal(true);
        let name = gtk::Entry::builder().text(own.as_ref().map_or("", |l| &l.name)).placeholder_text(display_name(path)).css_classes(["field"]).activates_default(true).build();
        content.append(&super::servers::titled(t("Name:"), &name));
        let letter = gtk::Entry::builder().max_length(1).width_chars(3).halign(gtk::Align::Start).css_classes(["field"]).activates_default(true).build();
        letter.set_text(&own.and_then(|l| l.letter).map(String::from).unwrap_or_default());
        content.append(&super::servers::titled(t("Letter (Ctrl+P twice, then the letter)"), &letter));
        let note = label("", "problem");
        content.append(&note);
        let (answer, _) = dialogs::Answer::<()>::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None)]);
        let accept = gtk::Button::builder().label(t("Save")).css_classes(["primary"]).build();
        if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
            line.append(&accept);
        }
        window.set_default_widget(Some(&accept));
        let is_taken = {
            let (path, accept, note) = (path.to_path_buf(), accept.clone(), note.clone());
            move |field: &gtk::Entry| {
                let letter = field.text().chars().next().map(places::capital);
                let other = labels.iter().find(|l| l.letter.is_some() && l.letter == letter && l.path != path && store::is_bookmark(&l.path));
                note.set_text(&other.map(|l| tf("This letter belongs to: {0}", &[&bookmark_name(&labels, &l.path)])).unwrap_or_default());
                accept.set_label(t(if other.is_some() { "Move It Here" } else { "Save" }));
            }
        };
        letter.connect_changed(is_taken);
        let (app, path, own) = (self.clone(), path.to_path_buf(), name.clone());
        accept.connect_clicked(move |_| {
            let label = Label { path: path.clone(), name: own.text().trim().into(), letter: letter.text().trim().chars().next() };
            answer.close();
            let app = app.clone();
            spawn(async move {
                background(move || places::set_labels(vec![label])).await;
                app.build_sidebar();
            });
        });
        window.present();
        name.grab_focus();
    }
}

/// Its own name, or the one of the folder.
pub fn bookmark_name(labels: &[Label], path: &Path) -> String {
    labels.iter().find(|l| l.path == path).map(|l| l.name.clone()).filter(|n| !n.is_empty()).unwrap_or_else(|| display_name(path))
}

impl Window {
    fn new(app: &Rc<App>) -> Rc<Self> {
        let side = app.active();
        let field = gtk::Entry::builder().css_classes(["field"]).placeholder_text(t("Folder, server or command")).build();
        set_name(&field, t("Folder, server or command"));
        let rows = gio::ListStore::new::<gtk::StringObject>();
        let selection = gtk::SingleSelection::new(Some(rows.clone()));
        let list = gtk::ListView::builder().model(&selection).css_classes(["files"]).focusable(false).single_click_activate(true).build();
        set_name(&list, t("Go To…").trim_end_matches('…'));
        let scroll = gtk::ScrolledWindow::builder().child(&list).hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(414).build();
        let hint = label("", "small");
        let problem = gtk::Box::builder().spacing(10).visible(false).build();
        let card = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).valign(gtk::Align::Start).css_classes(["goto"]).build();
        card.set_width_request(620);
        card.set_hexpand(false);
        card.append(&field);
        card.append(&problem);
        card.append(&scroll);
        card.append(&hint);
        let veil = gtk::CenterBox::builder().center_widget(&card).build();
        let window = Rc::new(Window {
            app: app.clone(),
            side,
            veil,
            field,
            view: Cell::new(View::All),
            takes_letters: Default::default(),
            finder: RefCell::new(Finder::new(Vec::new())),
            visits: Default::default(),
            commands: Default::default(),
            shown: Default::default(),
            rows,
            selection,
            list,
            scroll,
            hint,
            problem,
        });
        window.read();
        let factory = gtk::SignalListItemFactory::new();
        factory.connect_setup(|_, item| {
            if let Some(item) = item.downcast_ref::<gtk::ListItem>() {
                item.set_child(Some(&empty_row()));
            }
        });
        let own = Rc::downgrade(&window);
        factory.connect_bind(move |_, item| {
            if let (Some(window), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) {
                window.fill_row(item);
            }
        });
        window.list.set_factory(Some(&factory));
        let own = Rc::downgrade(&window);
        window.list.connect_activate(move |_, n| {
            if let Some(window) = own.upgrade() {
                window.selection.set_selected(n);
                window.choose(false);
            }
        });
        let own = Rc::downgrade(&window);
        window.field.connect_changed(move |_| {
            if let Some(window) = own.upgrade() {
                window.takes_letters.set(false);
                window.refresh();
            }
        });
        let here = app.clone();
        complete::attach(&window.field, false, move || here.panel(side).path());
        // A click next to it closes it, and one in the field begins a search
        let click = gtk::GestureClick::new();
        let (own, inside) = (Rc::downgrade(&window), card.downgrade());
        click.connect_pressed(move |click, _, x, y| {
            let (Some(window), Some(card), Some(veil)) = (own.upgrade(), inside.upgrade(), click.widget()) else { return };
            if !card.compute_bounds(&veil).is_some_and(|b| b.contains_point(&gtk::graphene::Point::new(x as f32, y as f32))) {
                window.app.close_goto();
            } else if window.field.compute_bounds(&veil).is_some_and(|b| b.contains_point(&gtk::graphene::Point::new(x as f32, y as f32))) {
                window.takes_letters.set(false);
            }
        });
        click.set_propagation_phase(gtk::PropagationPhase::Capture);
        window.veil.add_controller(click);
        window
    }

    fn read(&self) {
        let (entries, visits, commands) = self.app.goto_entries(self.side);
        self.finder.replace(Finder::new(entries));
        self.visits.replace(visits);
        self.commands.replace(commands);
    }

    fn set_view(self: &Rc<Self>, view: View) {
        self.view.set(view);
        self.field.set_text("");
        self.takes_letters.set(view == View::Bookmarks);
        self.hint.set_text(&match view {
            View::Bookmarks => t("Press a letter to open a bookmark").into(),
            _ => tf("Enter opens here · {0} in the other panel · Esc closes", &[&commands::show_keys("Ctrl+Enter")]),
        });
        self.refresh();
    }

    fn refresh(&self) {
        let text = self.field.text();
        let mut shown = if places::is_path(&text) || sites::is_address(&text) { Vec::new() } else { self.finder.borrow().find(&text, self.view.get()) };
        shown.truncate(MOST);
        let nothing = shown.is_empty() && !(text.is_empty() && self.view.get() == View::All) && !places::is_path(&text) && !sites::is_address(&text);
        self.tell(nothing.then(|| t("Nothing found")), None);
        let fresh: Vec<_> = shown.iter().map(|_| gtk::StringObject::new("")).collect();
        self.shown.replace(shown);
        self.rows.splice(0, self.rows.n_items(), &fresh);
        self.scroll.set_visible(!fresh.is_empty());
        self.select(0);
    }

    /// A line instead of the list, with a button for the row that it is about.
    fn tell(&self, words: Option<&str>, remove: Option<Box<dyn Fn()>>) {
        while let Some(child) = self.problem.first_child() {
            self.problem.remove(&child);
        }
        self.problem.set_visible(words.is_some());
        let Some(words) = words else { return };
        let text = label(words, "name");
        text.set_hexpand(true);
        self.problem.append(&text);
        if let Some(remove) = remove {
            let button = gtk::Button::builder().label(t("Remove from the list")).css_classes(["button"]).build();
            button.connect_clicked(move |_| remove());
            self.problem.append(&button);
        }
        self.field.announce(words, gtk::AccessibleAnnouncementPriority::Medium);
    }

    fn select(&self, n: u32) {
        if n < self.rows.n_items() {
            self.list.scroll_to(n, gtk::ListScrollFlags::SELECT, None);
        }
    }

    fn fill_row(&self, item: &gtk::ListItem) {
        let (finder, shown) = (self.finder.borrow(), self.shown.borrow());
        let Some(entry) = shown.get(item.position() as usize).and_then(|n| finder.entries.get(*n)) else { return };
        let Some(row) = item.child().and_downcast::<gtk::Box>() else { return };
        let mut parts = std::iter::successors(row.first_child(), |w| w.next_sibling());
        let (Some(icon), Some(words), Some(note)) = (parts.next().and_downcast::<Icon>(), parts.next(), parts.next().and_downcast::<gtk::Label>()) else { return };
        let (Some(name), Some(path)) = (words.first_child().and_downcast::<gtk::Label>(), words.last_child().and_downcast::<gtk::Label>()) else { return };
        let command = self.commands.borrow().get(&entry.name).copied().filter(|_| entry.kind == Kind::Command);
        icon.set_symbol(command.map_or(symbol_of(entry.kind), |c| c.symbol()));
        name.set_text(&entry.name);
        let bold = pango::AttrList::new();
        for mark in marks(&entry.name, &self.field.text()) {
            let mut heavy = pango::AttrInt::new_weight(pango::Weight::Heavy);
            let mut line = pango::AttrInt::new_underline(pango::Underline::Single);
            for attribute in [&mut heavy, &mut line] {
                attribute.set_start_index(mark.start as u32);
                attribute.set_end_index(mark.end as u32);
            }
            bold.insert(heavy);
            bold.insert(line);
        }
        name.set_attributes(Some(&bold));
        let way = if entry.path.is_empty() { String::new() } else { shown_path(entry) };
        path.set_text(&way);
        path.set_visible(!way.is_empty());
        note.set_text(&self.note(entry));
        item.set_accessible_label(&[entry.name.as_str(), &note.text(), &way].into_iter().filter(|w| !w.is_empty()).collect::<Vec<_>>().join(", "));
    }

    /// What kind of a place it is.
    fn note(&self, entry: &Entry) -> String {
        let kind = match entry.kind {
            Kind::Bookmark => t("bookmark"),
            Kind::Tab => t("tab"),
            Kind::Disk => t("disk"),
            Kind::Cloud => t("cloud"),
            Kind::Server => t("server"),
            Kind::Project => t("project"),
            Kind::Command => return self.commands.borrow().get(&entry.name).map(|c| commands::show_keys(c.first_key())).unwrap_or_default(),
            Kind::Folder => {
                let visits = self.visits.borrow();
                return match visits.get(&entry.path) {
                    Some(visit) if visit.count >= MANY => tf("often, {0} times", &[&visit.count]),
                    _ => date_text(entry.last),
                };
            }
        };
        entry.letter.map_or_else(|| kind.to_string(), |l| format!("{kind} · {l}"))
    }

    fn key(self: &Rc<Self>, key: gdk::Key, typed: gdk::Key, mods: gdk::ModifierType) -> bool {
        use gdk::ModifierType as Mods;
        // The list of folders below the field has its own keys
        let is_path = places::is_path(&self.field.text());
        let (now, count) = (self.selection.selected() as i32, self.rows.n_items() as i32);
        let step = match key {
            gdk::Key::Up => -1,
            gdk::Key::Down => 1,
            gdk::Key::Page_Up => -PAGE,
            gdk::Key::Page_Down => PAGE,
            _ => 0,
        };
        if is_path && (step != 0 || key == gdk::Key::Tab || key == gdk::Key::Escape && self.has_folders()) {
            return false;
        }
        if step != 0 {
            self.takes_letters.set(false);
            if count > 0 {
                self.select((now + step).clamp(0, count - 1) as u32);
            }
            return true;
        }
        match key {
            gdk::Key::Escape => self.app.close_goto(),
            gdk::Key::Return => self.choose(mods.contains(Mods::CONTROL_MASK)),
            gdk::Key::Tab => {}
            gdk::Key::Delete if self.field.text().is_empty() => self.forget(),
            _ if mods == Mods::CONTROL_MASK && key == gdk::Key::p => self.app.show_goto(View::All),
            _ if self.takes_letters.get() && !mods.intersects(Mods::CONTROL_MASK | Mods::ALT_MASK) => {
                let found = typed.to_unicode().filter(|c| !c.is_control()).and_then(|c| self.finder.borrow().by_letter(c));
                if let Some(n) = found {
                    self.open(n, false);
                }
            }
            // The field takes its own, and commands wait until the window is closed
            _ => return commands::for_key(key, mods, true).is_some(),
        }
        true
    }

    fn has_folders(&self) -> bool {
        std::iter::successors(self.field.first_child(), |w| w.next_sibling()).any(|w| w.is::<gtk::Popover>() && w.is_visible())
    }

    fn chosen(&self) -> Option<usize> {
        self.shown.borrow().get(self.selection.selected() as usize).copied()
    }

    /// Takes a visited folder out of the list.
    fn forget(self: &Rc<Self>) {
        let at = self.selection.selected();
        let Some(n) = self.chosen() else { return };
        let path = Some(&self.finder.borrow().entries[n]).filter(|e| e.kind == Kind::Folder).map(|e| e.path.clone());
        if let Some(path) = path {
            places::forget(Path::new(&path));
            self.read();
            self.refresh();
            self.select(at.min(self.rows.n_items().saturating_sub(1)));
        }
    }

    fn choose(self: &Rc<Self>, other: bool) {
        let text = self.field.text();
        let side = if other { 1 - self.side } else { self.side };
        match text.trim() {
            address if sites::is_address(address) => {
                self.app.close_goto();
                self.app.open_server(side, address.into());
            }
            path if places::is_path(path) => {
                self.app.close_goto();
                self.app.go_to_typed(side, self.app.full_path(side, path));
            }
            _ => self.chosen().into_iter().for_each(|n| self.open(n, other)),
        }
    }

    fn open(self: &Rc<Self>, n: usize, other: bool) {
        let side = if other { 1 - self.side } else { self.side };
        let (kind, name, path) = {
            let entry = &self.finder.borrow().entries[n];
            (entry.kind, entry.name.clone(), PathBuf::from(&entry.path))
        };
        let app = &self.app;
        match kind {
            Kind::Command if other => {}
            Kind::Command => {
                app.close_goto();
                self.commands.borrow().get(&name).into_iter().for_each(|c| c.run(app));
            }
            Kind::Server if sites::is_address(&path.to_string_lossy()) => {
                app.close_goto();
                app.open_server(side, path.to_string_lossy().into());
            }
            Kind::Disk | Kind::Cloud | Kind::Server if !path.is_absolute() => {
                app.close_goto();
                app.open_place(side, &name);
            }
            Kind::Tab if !other && app.panel(side).tab_paths().contains(&path) => {
                app.close_goto();
                app.show_in_tab(side, &path);
            }
            _ if !path.is_absolute() || !disks::is_near(&path) => {
                app.close_goto();
                app.visit(side, &path);
            }
            _ => self.open_folder(side, kind, path),
        }
    }

    /// Only now the disk is asked whether the folder is still there. Esc ends the waiting.
    fn open_folder(self: &Rc<Self>, side: usize, kind: Kind, path: PathBuf) {
        let own = self.clone();
        spawn(async move {
            let asked = path.clone();
            // An archive on the way counts as a folder
            let is_there = background(move || asked.is_dir() || archives::from_plain_path(&asked).is_some()).await;
            let is_open = own.app.goto.open.borrow().as_ref().is_some_and(|w| Rc::ptr_eq(w, &own));
            if !is_open {
                return;
            }
            if is_there {
                own.app.close_goto();
                return own.app.go_to_typed(side, path);
            }
            let is_away = background({
                let path = path.clone();
                move || disks::is_unplugged(&path)
            })
            .await;
            if is_away {
                return own.tell(Some(t("The disk is not connected")), None);
            }
            let weak = Rc::downgrade(&own);
            let remove = move || {
                let Some(own) = weak.upgrade() else { return };
                if kind == Kind::Bookmark {
                    store::toggle_bookmark(&path);
                    own.app.build_sidebar();
                }
                places::forget(&path);
                own.read();
                own.refresh();
                own.field.grab_focus();
            };
            let can_go = matches!(kind, Kind::Bookmark | Kind::Folder);
            own.tell(Some(t("This folder is no longer there")), can_go.then(|| Box::new(remove) as _));
        });
    }
}

fn empty_row() -> gtk::Box {
    let row = gtk::Box::builder().spacing(11).build();
    row.append(&Icon::new("", 17));
    let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).valign(gtk::Align::Center).build();
    let name = label("", "name");
    name.set_ellipsize(pango::EllipsizeMode::Middle);
    words.append(&name);
    let path = label("", "dim");
    path.set_ellipsize(pango::EllipsizeMode::Start);
    words.append(&path);
    row.append(&words);
    row.append(&label("", "dim"));
    row
}
