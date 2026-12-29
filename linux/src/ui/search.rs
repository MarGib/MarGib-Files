//! The window that looks for files.

use super::App;
use super::label;
use super::panel::Cursor;
use super::style::{background, spawn};
use super::table::{Table, column, number};
use super::tools::{bottom, button, close_button, field, wide_frame};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::Cancel;
use margib_core::disks::is_folder;
use margib_core::folder::kind_of;
use margib_core::names::{date_text, size_text};
use margib_core::search::{self, Found, MOST};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::time::Duration;

struct Search {
    app: Rc<App>,
    window: glib::WeakRef<gtk::Window>,
    /// The panel that it was opened from
    side: usize,
    name: gtk::Entry,
    text: gtk::Entry,
    place: gtk::Entry,
    table: Table,
    note: gtk::Label,
    go: gtk::Button,
    feed: gtk::Button,
    root: RefCell<PathBuf>,
    found: RefCell<Arc<Mutex<Vec<Found>>>>,
    /// What the results in the table are; their list itself is locked while the rows are made
    kinds: RefCell<Vec<Kind>>,
    running: RefCell<Cancel>,
}

pub fn show(app: &Rc<App>) {
    let side = app.active();
    let (window, content) = wide_frame(app, t("Search files"), 920, 600);
    let columns = [column(t("Name"), 260), column(t("Folder"), 0), number(t("Size"), 90), column(t("Modified"), 140)];
    let (go, feed) = (button(t("Go to file"), "button", || ()), button(t("Feed to panel"), "button", || ()));
    let search = Rc::new(Search {
        app: app.clone(),
        window: window.downgrade(),
        side,
        name: gtk::Entry::new(),
        text: gtk::Entry::new(),
        place: gtk::Entry::builder().text(app.panel(side).path().to_string_lossy()).build(),
        table: Table::new(&columns, false),
        note: label(t("Search by a part of the name, by the text inside, or by both."), "small"),
        go,
        feed,
        root: RefCell::default(),
        found: RefCell::default(),
        kinds: RefCell::default(),
        running: RefCell::default(),
    });
    let first = gtk::Box::builder().spacing(14).homogeneous(true).build();
    first.append(&field(t("part of a name or *.jpg"), &search.name));
    first.append(&field(t("text inside files (optional)"), &search.text));
    content.append(&first);
    let place = gtk::Box::builder().spacing(8).build();
    place.append(&field(t("Folder"), &search.place));
    let own = Rc::downgrade(&search);
    let choose = button(t("Choose…"), "button", move || {
        if let Some(search) = own.upgrade() {
            search.choose_folder();
        }
    });
    choose.set_valign(gtk::Align::End);
    choose.add_css_class("beside");
    place.append(&choose);
    content.append(&place);
    content.append(&search.table.root);
    let own = Rc::downgrade(&search);
    search.table.add_icons(move |row| own.upgrade()?.kinds.borrow().get(row).copied());
    search.allow(false);

    let own = Rc::downgrade(&search);
    let main = button(t("Search"), "primary", move || {
        if let Some(search) = own.upgrade() {
            search.start();
        }
    });
    content.append(&bottom(&search.note, &[&close_button(&window), &search.feed, &search.go, &main]));
    for entry in [&search.name, &search.text, &search.place] {
        let own = Rc::downgrade(&search);
        entry.connect_activate(move |_| {
            if let Some(search) = own.upgrade() {
                search.start();
            }
        });
    }
    let own = Rc::downgrade(&search);
    search.go.connect_clicked(move |_| {
        if let Some(search) = own.upgrade() {
            search.go_to(search.table.selected().first().copied());
        }
    });
    let own = Rc::downgrade(&search);
    search.feed.connect_clicked(move |_| {
        if let Some(search) = own.upgrade() {
            search.feed_panel();
        }
    });
    let own = Rc::downgrade(&search);
    search.table.on_open(move |row| {
        if let Some(search) = own.upgrade() {
            search.go_to(Some(row));
        }
    });
    let own = Rc::downgrade(&search);
    search.table.on_space(move |row| {
        if let Some(search) = own.upgrade()
            && let Some(path) = search.path_of(row)
        {
            search.app.view_file(&path, false);
        }
    });
    window.present();
    search.name.grab_focus();
    // The window keeps its search alive, and the end of the window ends the search
    window.connect_close_request(move |_| {
        search.running.borrow().cancel();
        glib::Propagation::Proceed
    });
}

impl Search {
    fn allow(&self, on: bool) {
        self.go.set_sensitive(on);
        self.feed.set_sensitive(on);
    }

    fn choose_folder(self: &Rc<Self>) {
        let dialog = gtk::FileDialog::builder().title(t("Folder")).build();
        let near = self.app.full_path(self.side, &self.place.text());
        let own = self.clone();
        spawn(async move {
            let near = background(move || is_folder(&near).then_some(near)).await;
            dialog.set_initial_folder(near.map(gio::File::for_path).as_ref());
            if let Some(path) = dialog.select_folder_future(own.window.upgrade().as_ref()).await.ok().and_then(|f| f.path()) {
                own.place.set_text(&path.to_string_lossy());
            }
        });
    }

    fn path_of(&self, row: usize) -> Option<PathBuf> {
        let found = self.found.borrow();
        let found = found.lock().unwrap();
        found.get(row).map(|f| self.root.borrow().join(&f.path))
    }

    fn start(self: &Rc<Self>) {
        let (name, text) = (self.name.text().trim().to_string(), self.text.text().to_string());
        self.running.borrow().cancel();
        if name.is_empty() && text.is_empty() {
            self.name.grab_focus();
            return;
        }
        let root = self.app.full_path(self.side, &self.place.text());
        let (cancel, found) = (Cancel::default(), Arc::new(Mutex::new(Vec::new())));
        self.running.replace(cancel.clone());
        self.found.replace(found.clone());
        self.root.replace(root.clone());
        self.kinds.take();
        self.table.set([]);
        self.allow(false);
        self.note.set_text(t("Searching…"));

        // Results appear while the search goes on
        let own = Rc::downgrade(self);
        let mine = cancel.clone();
        let is_over = Rc::new(Cell::new(false));
        let over = is_over.clone();
        glib::timeout_add_local(Duration::from_millis(300), move || match own.upgrade() {
            Some(search) if !over.get() && !mine.is_set() => {
                search.show_new(false);
                glib::ControlFlow::Continue
            }
            _ => glib::ControlFlow::Break,
        });
        let own = Rc::downgrade(self);
        spawn(async move {
            let mine = cancel.clone();
            let _ = gio::spawn_blocking(move || search::find(&root, &name, &text, &mine, &found)).await;
            is_over.set(true);
            if let Some(search) = own.upgrade().filter(|_| !cancel.is_set()) {
                search.show_new(true);
            }
        });
    }

    /// Adds what was found since the last time.
    fn show_new(&self, is_end: bool) {
        let found = self.found.borrow();
        let mut found = found.lock().unwrap();
        let mut before = self.kinds.borrow().len();
        let selected = self.table.selected().first().filter(|_| is_end).map(|row| found[*row].path.clone());
        if is_end {
            search::sort(&mut found);
            self.table.set([]);
            before = 0;
            self.kinds.take();
        }
        self.kinds.borrow_mut().extend(found[before..].iter().map(|f| if f.info.is_folder() { Kind::Dir } else { kind_of(&f.path) }));
        let root = self.root.borrow();
        self.table.add(found[before..].iter().map(|f| {
            let folder = f.path.parent().map(|p| root.join(p)).unwrap_or_default();
            let name = f.path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            let size = if f.info.is_folder() { String::new() } else { size_text(f.info.size) };
            // "join" leaves a slash behind a folder with nothing after it
            let folder = folder.to_string_lossy();
            let folder = if folder.len() > 1 { folder.trim_end_matches('/') } else { &folder };
            vec![name, folder.to_string(), size, date_text(f.info.modified)]
        }));
        if let Some(row) = selected.and_then(|path| found.iter().position(|f| f.path == path)) {
            self.table.show_row(row);
        }
        let count = found.len();
        self.note.set_text(&match count {
            0 => t(if is_end { "Nothing found" } else { "Searching…" }).to_string(),
            MOST.. => tf("First {0} results", &[&MOST]),
            _ => tf("Found: {0}", &[&count]) + if is_end { "" } else { "…" },
        });
        self.allow(count > 0);
    }

    fn close(&self) {
        if let Some(window) = self.window.upgrade() {
            window.close();
        }
    }

    fn go_to(&self, row: Option<usize>) {
        let Some(path) = row.and_then(|row| self.path_of(row)) else { return };
        self.close();
        self.app.activate(self.side, true);
        let cursor = Cursor { name: path.file_name().map(|n| n.to_os_string()), row: None };
        self.app.navigate_to(self.side, path.parent().unwrap_or(&path), cursor);
    }

    fn feed_panel(&self) {
        self.running.borrow().cancel();
        let list = search::as_folder(&self.root.borrow(), &self.found.borrow().lock().unwrap());
        self.close();
        self.app.show_results(self.side, list);
    }
}
