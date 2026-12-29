//! The window that looks for files, on the disk or in a version that Git keeps.

use super::App;
use super::label;
use super::panel::Cursor;
use super::projects::short_problem;
use super::style::{background, blocking, spawn};
use super::table::{Table, column, number};
use super::tools::{bottom, button, close_button, field, wide_frame};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::Cancel;
use margib_core::album::Album;
use margib_core::archives::place as archives;
use margib_core::disks::is_folder;
use margib_core::folder::{SharedFolder, kind_of};
use margib_core::git::past::{self, Seen};
use margib_core::git::{self, Repository};
use margib_core::names::{date_text, display_name, size_text};
use margib_core::place;
use margib_core::search::{self, Found, MOST, as_folder};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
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
    /// Only what Git takes care of
    is_git: gtk::CheckButton,
    /// The folder of an archive, whose path in a panel is not for people
    inside: Option<(PathBuf, String)>,
    /// Everything is looked for in this version and not on the disk
    version: Option<Seen>,
    tables: gtk::Stack,
    table: Table,
    /// Lines with the text
    lines: Table,
    note: gtk::Label,
    go: gtk::Button,
    feed: gtk::Button,
    root: RefCell<PathBuf>,
    found: RefCell<Arc<Mutex<Vec<Found>>>>,
    /// The text that was looked for
    asked: RefCell<String>,
    /// What the results in the table are; their list itself is locked while the rows are made
    kinds: RefCell<Vec<Kind>>,
    running: RefCell<Cancel>,
}

pub fn show(app: &Rc<App>) {
    open(app, app.seen(), "");
}

/// Looks for a text in a version at once, when there is one.
pub fn open(app: &Rc<App>, version: Option<Seen>, text: &str) {
    let side = app.active();
    let (window, content) = wide_frame(app, t("Search files"), 920, 600);
    let columns = [column(t("Name"), 260), column(t("Folder"), 0), number(t("Size"), 90), column(t("Modified"), 140)];
    let (go, feed) = (button(t("Go to file"), "button", || ()), button(t("Feed to panel"), "button", || ()));
    let lines = Table::new(t("Search results"), &[column(t("Name"), 220), number(t("Line"), 60), column(t("Text"), 0), column(t("Folder"), 210)], false);
    let path = app.panel(side).path();
    let inside = archives::plain_path(&path).map(|plain| (path, plain.to_string_lossy().into_owned()));
    let place = version.as_ref().map_or_else(
        || inside.as_ref().map_or_else(|| app.panel(side).path().to_string_lossy().into_owned(), |i| i.1.clone()),
        |v| format!("{} @ {}{}{}", display_name(&v.root), v.label, if v.inside.as_os_str().is_empty() { "" } else { "/" }, v.inside.display()),
    );
    let search = Rc::new(Search {
        app: app.clone(),
        window: window.downgrade(),
        side,
        name: gtk::Entry::new(),
        text: gtk::Entry::builder().text(text).sensitive(inside.is_none()).build(),
        place: gtk::Entry::builder().text(place).sensitive(version.is_none()).build(),
        is_git: gtk::CheckButton::builder().label(t("Only files kept in Git")).valign(gtk::Align::End).visible(version.is_none() && app.can_git()).build(),
        version,
        inside,
        tables: gtk::Stack::new(),
        table: Table::new(t("Search results"), &columns, false),
        lines,
        note: label(t("Search by a part of the name, by the text inside, or by both."), "small"),
        go,
        feed,
        root: RefCell::default(),
        found: RefCell::default(),
        asked: RefCell::default(),
        kinds: RefCell::default(),
        running: RefCell::default(),
    });
    let first = gtk::Box::builder().spacing(14).homogeneous(true).build();
    first.append(&field(t("part of a name or *.jpg"), &search.name));
    first.append(&field(t("text inside files (optional)"), &search.text));
    content.append(&first);
    let second = gtk::Box::builder().spacing(8).build();
    second.append(&field(t("Folder"), &search.place));
    let own = Rc::downgrade(&search);
    let choose = button(t("Choose…"), "button", move || {
        if let Some(search) = own.upgrade() {
            search.choose_folder();
        }
    });
    choose.set_valign(gtk::Align::End);
    choose.add_css_class("beside");
    choose.set_visible(search.version.is_none());
    second.append(&choose);
    second.append(&search.is_git);
    content.append(&second);
    for table in [&search.table, &search.lines] {
        let own = Rc::downgrade(&search);
        table.add_icons(move |row| own.upgrade()?.kinds.borrow().get(row).copied());
        search.tables.add_child(&table.root);
    }
    content.append(&search.tables);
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
            search.go_to(search.now().selected().first().copied());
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
        if let Some(search) = own.upgrade() {
            search.view(row);
        }
    });
    let own = Rc::downgrade(&search);
    let view = move |row| {
        if let Some(search) = own.upgrade() {
            search.view(row);
        }
    };
    search.lines.on_open(view.clone());
    search.lines.on_space(view);
    window.present();
    if text.is_empty() {
        search.name.grab_focus();
    } else {
        search.text.grab_focus();
        search.start();
    }
    // The window keeps its search alive, and the end of the window ends the search
    window.connect_close_request(move |_| {
        search.running.borrow().cancel();
        glib::Propagation::Proceed
    });
}

impl Search {
    fn allow(&self, on: bool) {
        self.go.set_sensitive(on);
        self.feed.set_sensitive(on && self.version.is_none());
    }

    /// The table with the results: files, or lines of files.
    fn now(&self) -> &Table {
        if self.tables.visible_child().as_ref() == Some(self.lines.root.upcast_ref()) { &self.lines } else { &self.table }
    }

    /// Shows the file, at the line that was found.
    fn view(&self, row: usize) {
        let Some(path) = self.path_of(row) else { return };
        let place = self.found.borrow().lock().unwrap().get(row).and_then(|f| f.hit.as_ref().map(|h| (h.line, h.column, self.asked.borrow().chars().count())));
        let app = self.app.clone();
        if place::of(&path).is_none() {
            let folder: SharedFolder = as_folder(&self.root.borrow(), &self.found.borrow().lock().unwrap()).into();
            let n = folder.items.iter().position(|i| folder.path_of(i) == path);
            let rows: Vec<u32> = (0..folder.items.len() as u32).collect();
            return app.view_at(&path, place, n.map(|n| Album::new(folder, &rows, &[], n as u32)));
        }
        spawn(async move {
            if let Some(path) = app.one_local_file(&path).await {
                app.view_at(&path, place, None);
            }
        });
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
        let root = match &self.version {
            Some(v) => past::path(&v.root, &v.id, &v.label, &v.inside),
            None => match &self.inside {
                Some((path, plain)) if *plain == self.place.text() => path.clone(),
                _ => self.app.full_path(self.side, &self.place.text()),
            },
        };
        let is_git = self.version.is_some() || self.is_git.is_visible() && self.is_git.is_active();
        self.tables.set_visible_child(if is_git && !text.is_empty() { &self.lines.root } else { &self.table.root });
        self.asked.replace(text.clone());
        let (cancel, found) = (Cancel::default(), Arc::new(Mutex::new(Vec::new())));
        self.running.replace(cancel.clone());
        self.found.replace(found.clone());
        self.root.replace(root.clone());
        self.kinds.take();
        self.now().set([]);
        self.allow(false);
        self.note.set_text(t("Searching…"));
        let open = if is_git { self.app.repository_at() } else { None };
        if is_git && open.is_none() {
            return self.note.set_text(t("Git could not do it."));
        }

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
            let look = move || match open {
                Some(open) => find_in_git(open, &root, &name, &text, &mine, &found).err(),
                None if place::of(&root).is_some() => search::find_in_place(&root, &name, &mine, &found).err().map(|e| e.to_string()),
                None => {
                    search::find(&root, &name, &text, &mine, &found);
                    None
                }
            };
            let problem = blocking(look).await.ok().flatten();
            is_over.set(true);
            if let Some(search) = own.upgrade().filter(|_| !cancel.is_set()) {
                search.show_new(true);
                if let Some(problem) = problem {
                    search.note.set_text(&problem);
                }
            }
        });
    }

    /// Adds what was found since the last time.
    fn show_new(&self, is_end: bool) {
        let found = self.found.borrow();
        let mut found = found.lock().unwrap();
        let mut before = self.kinds.borrow().len();
        let table = self.now();
        let is_lines = std::ptr::eq(table, &self.lines);
        let selected = table.selected().first().filter(|_| is_end).filter(|_| !is_lines).map(|row| found[*row].path.clone());
        // Lines come from Git in their order
        if is_end && !is_lines {
            search::sort(&mut found);
            table.set([]);
            before = 0;
            self.kinds.take();
        }
        self.kinds.borrow_mut().extend(found[before..].iter().map(|f| if f.info.is_folder() { Kind::Dir } else { kind_of(&f.path) }));
        let root = self.root.borrow();
        table.add(found[before..].iter().map(|f| {
            let folder = f.path.parent().map(|p| if is_lines { p.to_path_buf() } else { self.shown_root(&root).join(p) }).unwrap_or_default();
            let name = f.path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            if let Some(hit) = &f.hit {
                return vec![name, hit.line.to_string(), hit.text.clone(), folder.to_string_lossy().into_owned()];
            }
            let size = if f.info.is_folder() { String::new() } else { size_text(f.info.size) };
            // "join" leaves a slash behind a folder with nothing after it
            let folder = folder.to_string_lossy();
            let folder = if folder.len() > 1 { folder.trim_end_matches('/') } else { &folder };
            vec![name, folder.to_string(), size, if f.info.modified == 0 { String::new() } else { date_text(f.info.modified) }]
        }));
        if let Some(row) = selected.and_then(|path| found.iter().position(|f| f.path == path)) {
            table.show_row(row);
        }
        let count = found.len();
        self.note.set_text(&match count {
            0 => t(if is_end { "Nothing found" } else { "Searching…" }).to_string(),
            MOST.. if is_lines => tf("First {0} results. Search for more words or in a smaller folder.", &[&MOST]),
            MOST.. => tf("First {0} results", &[&MOST]),
            _ => tf("Found: {0}", &[&count]) + if is_end { "" } else { "…" },
        });
        self.allow(count > 0);
    }

    /// The path of a version in a panel is not for people.
    fn shown_root(&self, root: &Path) -> PathBuf {
        self.version.as_ref().map_or_else(|| archives::plain_path(root).unwrap_or_else(|| root.into()), |v| v.inside.clone())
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
        self.app.show_results(self.side, list, "Search results");
    }
}

/// In words what went wrong.
fn find_in_git(open: impl Fn(git::Place) -> Repository, root: &Path, name: &str, text: &str, cancel: &Cancel, found: &Mutex<Vec<Found>>) -> Result<(), String> {
    let seen = past::seen(root);
    let (folder, id) = seen.as_ref().map_or((root, None), |s| (s.root.as_path(), Some(s.id.as_str())));
    let place = git::find(folder).ok_or_else(|| t("This folder is not in a Git repository.").to_string())?;
    let inside = seen.as_ref().map(|s| s.inside.clone()).or_else(|| place.relative(root)).unwrap_or_default();
    open(place).search_files(id, &inside, name, text, cancel, found).map_err(|p| short_problem(&p))
}
