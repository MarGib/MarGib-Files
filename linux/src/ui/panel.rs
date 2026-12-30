//! Opening and refreshing folders in the panels.

use super::fit::Fit;
use super::goto::bookmark_name;
use super::list::{Event, FileList, Place, sign_name, way_name};
use super::pathbar::{Click, PathBar};
use super::sidebar::space_of;
use super::style::{background, blocking, spawn};
use super::{App, commands, dialogs, icon_button, label, menu, set_tip};
use super::{icons::Icon, menu::Choice, menu::Entry};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::archives::{is_archive_name, place as archives};
use margib_core::connection::server_with;
pub use margib_core::folder::Sort;
use margib_core::folder::{By, Compared, Differences, Folder, Item, SharedFolder, clear_compared, compare, compare_contents, kind_of};
use margib_core::names::{display_name, folder_above, grouped, is_place, now, readable, size_text, space_text};
use margib_core::patterns::Patterns;
use margib_core::place::{self, Likeness, Wish};
use margib_core::places;
use margib_core::store::{self, Settings};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use margib_core::{Cancel, clouds, disks, sites, sizes};
use std::cell::{Cell, Ref, RefCell};
use std::collections::HashMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::time::Duration;

const CHIPS: [&str; 4] = ["Photos", "Videos", "Over 1 GB", "Without a copy"];

#[derive(Clone, Default)]
pub struct Tab {
    path: PathBuf,
    back: Vec<PathBuf>,
    forward: Vec<PathBuf>,
    /// How the folder was sorted and what was under the cursor when the program ended, until the tab is opened
    last: Option<(Sort, Option<OsString>)>,
    /// What was selected before the last change of the whole selection
    kept: Option<Selection>,
}

/// Numbers of the selected items, with the folder as it was then
pub type Selection = (SharedFolder, Vec<u32>);

impl Tab {
    fn new(path: PathBuf) -> Self {
        Tab { path, ..Default::default() }
    }
}

/// What a panel shows and what it is waiting for.
struct State {
    tabs: Vec<Tab>,
    /// With their places, the last one at the end
    closed_tabs: Vec<(usize, Tab)>,
    tab: usize,
    folder: SharedFolder,
    /// Items in order, before the filter
    order: Vec<u32>,
    sort: Sort,
    message: String,
    /// The place on the screen: its path, and whether it shows all files from subfolders
    shown: Option<(PathBuf, bool)>,
    flat: bool,
    /// The name of a list of found files, when one is shown in place of the folder
    results: Option<&'static str>,
    /// Grows with every opening, so late answers are recognized
    load: u64,
    waiting: bool,
    reading: Cancel,
    counting: Cancel,
    monitor: Option<gio::FileMonitor>,
    refresh_waits: bool,
}

pub struct Panel {
    name: &'static str,
    pub root: gtk::Box,
    tabs_bar: gtk::Box,
    /// Many tabs move sideways instead of taking the room of everything else
    tabs_view: gtk::Viewport,
    back: gtk::Button,
    forward: gtk::Button,
    up: gtk::Button,
    drive: gtk::Button,
    /// Shows the folder in the other panel
    other: gtk::Button,
    find: gtk::Button,
    star: gtk::Button,
    new_tab: gtk::Button,
    fold: gtk::Button,
    pub path_bar: PathBar,
    path_field: gtk::Entry,
    pub filter: gtk::Entry,
    /// Above all photos of a phone: what to show
    chips: [gtk::ToggleButton; 4],
    chips_bar: gtk::Box,
    /// About a version of the past
    note_bar: gtk::Box,
    note: [gtk::Label; 2],
    /// Above the last list of a server that went away
    away: gtk::Box,
    away_text: gtk::Label,
    /// The other panel is in a folder that this side of the website does not have
    missing_bar: gtk::Box,
    missing_text: gtk::Label,
    make: gtk::Button,
    pub missing: RefCell<Option<PathBuf>>,
    connect: gtk::Button,
    pub list: FileList,
    status: gtk::Label,
    free: gtk::Label,
    state: RefCell<State>,
    pub git: super::git::Link,
}

/// A folder seen before: its rows and where the cursor was.
struct KnownFolder {
    folder: SharedFolder,
    sort: Sort,
    hidden: bool,
    place: Place,
    used: u64,
}

/// Folders seen before appear at once and are compared with the disk afterwards.
#[derive(Default)]
pub struct Known {
    folders: HashMap<PathBuf, KnownFolder>,
    clock: u64,
}

impl Known {
    const FOLDERS: usize = 80;
    const ROWS: usize = 150_000;

    pub fn clear(&mut self) {
        self.folders.clear();
    }

    /// Everything at a path and below it.
    pub fn forget(&mut self, top: &Path) {
        self.folders.retain(|path, _| !path.starts_with(top));
    }

    fn add(&mut self, path: &Path, mut known: KnownFolder) {
        self.clock += 1;
        known.used = self.clock;
        self.folders.insert(path.to_path_buf(), known);
        let mut rows: usize = self.folders.values().map(|k| k.folder.items.len()).sum();
        while self.folders.len() > 2 && (self.folders.len() > Self::FOLDERS || rows > Self::ROWS) {
            let Some(oldest) = self.folders.iter().min_by_key(|k| k.1.used).map(|k| k.0.clone()) else { break };
            rows -= self.folders.remove(&oldest).map_or(0, |k| k.folder.items.len());
        }
    }
}

/// The home folder is called so in every language, not by the name of its owner.
pub fn place_name(path: &Path) -> String {
    if path == glib::home_dir() { t("Home").to_string() } else { display_name(path) }
}

/// The name of a folder in the one above; an archive has the name of its file.
fn name_above(path: &Path) -> Option<OsString> {
    let archive = archives::of(path).filter(|_| archives::is_top(path));
    archive.as_ref().map_or(path, |a| &a.path).file_name().map(OsString::from)
}

/// Where the cursor goes after a folder was read.
#[derive(Clone, Default)]
pub struct Cursor {
    pub name: Option<OsString>,
    pub row: Option<usize>,
}

impl Panel {
    pub fn tab_paths(&self) -> Vec<PathBuf> {
        self.state.borrow().tabs.iter().map(|t| t.path.clone()).collect()
    }

    pub fn has_closed_tab(&self) -> bool {
        !self.state.borrow().closed_tabs.is_empty()
    }

    pub fn new(name: &'static str, settings: &Settings) -> Self {
        let saved = |what: &str| settings.text(&format!("{name}{what}"));
        let folders_first = settings.flag("foldersFirst", true);
        let mut sorts = saved("Sorts").unwrap_or("").split('/');
        let mut cursors = saved("Cursors").unwrap_or("").split('/');
        let last = |path: &str| {
            let (sort, cursor) = (sorts.next(), cursors.next());
            let last = sort.and_then(|s| Sort::read(s, folders_first)).map(|s| (s, cursor.filter(|c| !c.is_empty()).map(OsString::from)));
            Tab { last, ..Tab::new(path.into()) }
        };
        let mut tabs: Vec<Tab> = saved("Tabs")
            .unwrap_or("")
            .split('|')
            .map(last)
            .filter(|t| t.path.is_absolute() || place::of(&t.path).is_some())
            // A server that is not attached any more
            .filter(|t| disks::is_attached(&t.path))
            .collect();
        if tabs.is_empty() {
            // On the very first start the other panel has what most often needs tidying
            let downloads = glib::user_special_dir(glib::UserDirectory::Downloads).filter(|d| name == "right" && saved("Tabs").is_none() && d.is_dir());
            tabs.push(Tab::new(downloads.unwrap_or_else(glib::home_dir)));
        }
        let tab = settings.number(&format!("{name}Tab"), 0.0, 0.0, tabs.len() as f64 - 1.0) as usize;
        let state = State {
            tabs,
            closed_tabs: Vec::new(),
            tab,
            folder: Default::default(),
            order: Vec::new(),
            sort: Sort { by: By::Name, descending: false, folders_first: true },
            message: String::new(),
            shown: None,
            flat: false,
            results: None,
            load: 0,
            waiting: false,
            reading: Cancel::default(),
            counting: Cancel::default(),
            monitor: None,
            refresh_waits: false,
        };
        let field = |class: &str| gtk::Entry::builder().css_classes(["field", class]).visible(false).build();
        let button = |symbol| icon_button(symbol, 19, "small");
        let panel = Panel {
            name,
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "panel"]).build(),
            tabs_bar: gtk::Box::builder().css_classes(["tabs"]).build(),
            tabs_view: gtk::Viewport::builder().scroll_to_focus(false).build(),
            back: button("back"),
            forward: button("forward"),
            up: button("up"),
            drive: button("disk"),
            other: button(if name == "left" { "otherRight" } else { "otherLeft" }),
            find: button("filter"),
            star: button("bookmark"),
            new_tab: button("plus"),
            fold: button(if name == "left" { "foldLeft" } else { "toPanel" }),
            path_bar: Default::default(),
            path_field: field("path"),
            filter: field("filter"),
            chips: CHIPS.map(|_| gtk::ToggleButton::builder().css_classes(["chip"]).focusable(false).build()),
            chips_bar: gtk::Box::builder().css_classes(["chips"]).spacing(6).visible(false).build(),
            note_bar: gtk::Box::builder().css_classes(["past"]).spacing(8).visible(false).build(),
            note: ["strong", ""].map(|class| label("", class)),
            away: gtk::Box::builder().css_classes(["chips"]).spacing(8).visible(false).build(),
            away_text: label("", "problem"),
            missing_bar: gtk::Box::builder().css_classes(["chips"]).spacing(8).visible(false).build(),
            missing_text: label("", "problem"),
            make: gtk::Button::builder().css_classes(["chip"]).focusable(false).build(),
            missing: Default::default(),
            connect: gtk::Button::builder().css_classes(["chip"]).focusable(false).build(),
            list: Default::default(),
            status: label("", "status"),
            free: label("", "status"),
            state: RefCell::new(state),
            git: Default::default(),
        };
        panel.path_field.set_hexpand(true);
        panel.filter.set_width_chars(14);
        panel.filter.set_max_width_chars(14);
        let way = Fit::generous();
        way.set_hexpand(true);
        way.append(&panel.path_bar);
        way.append(&panel.other);
        // Without much room the name of the folder matters more than the arrows
        let top = Fit::new(true);
        top.add_css_class("pathline");
        for part in
            [panel.back.upcast_ref::<gtk::Widget>(), panel.forward.upcast_ref(), panel.up.upcast_ref(), panel.drive.upcast_ref(), way.upcast_ref(), panel.path_field.upcast_ref()]
        {
            top.append(part);
        }
        for part in [panel.filter.upcast_ref::<gtk::Widget>(), panel.find.upcast_ref(), panel.star.upcast_ref(), panel.new_tab.upcast_ref(), panel.fold.upcast_ref()] {
            top.append(part);
        }
        let foot = gtk::Box::builder().css_classes(["foot"]).spacing(10).build();
        panel.status.set_hexpand(true);
        foot.append(&panel.status);
        foot.append(&panel.free);
        panel.tabs_view.set_child(Some(&panel.tabs_bar));
        let tabs = gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::External).vscrollbar_policy(gtk::PolicyType::Never).child(&panel.tabs_view).build();
        panel.tabs_bar.bind_property("visible", &tabs, "visible").sync_create().build();
        panel.chips.iter().for_each(|c| panel.chips_bar.append(c));
        panel.note_bar.append(&Icon::new("gitHistory", 15));
        // The author and the date stay readable next to a long subject
        panel.note[0].set_max_width_chars(40);
        for part in &panel.note {
            part.set_ellipsize(gtk::pango::EllipsizeMode::End);
            panel.note_bar.append(part);
        }
        panel.away.append(&panel.away_text);
        panel.away.append(&panel.connect);
        panel.missing_bar.append(&panel.missing_text);
        panel.missing_bar.append(&panel.make);
        for part in [
            tabs.upcast_ref::<gtk::Widget>(),
            top.upcast_ref(),
            panel.chips_bar.upcast_ref(),
            panel.note_bar.upcast_ref(),
            panel.away.upcast_ref(),
            panel.missing_bar.upcast_ref(),
            panel.list.upcast_ref(),
            foot.upcast_ref(),
        ] {
            panel.root.append(part);
        }
        panel
    }

    pub fn tab_count(&self) -> usize {
        self.state.borrow().tabs.len()
    }
    pub fn show_fold(&self, on: bool) {
        self.fold.set_visible(on);
    }
    pub fn stop_counting(&self) {
        self.state.borrow().counting.cancel();
    }

    fn tab(&self) -> Ref<'_, Tab> {
        Ref::map(self.state.borrow(), |s| &s.tabs[s.tab])
    }
    pub fn path(&self) -> PathBuf {
        self.tab().path.clone()
    }
    pub fn sort(&self) -> Sort {
        self.state.borrow().sort
    }
    pub fn is_flat(&self) -> bool {
        self.state.borrow().flat
    }
    fn has_chip(&self) -> bool {
        self.chips.iter().any(|c| c.is_active())
    }

    /// Photos and films together are the same as neither of them.
    fn passes_chips(&self, item: &Item) -> bool {
        let [photos, films, large, uncopied] = [0, 1, 2, 3].map(|n| self.chips[n].is_active());
        let is_kind = photos == films || item.kind == if photos { Kind::Img } else { Kind::Video };
        is_kind && (!large || item.size() > 1 << 30) && (!uncopied || !item.has_copy)
    }

    pub fn has_filter(&self) -> bool {
        self.filter.get_visible() || self.has_chip()
    }
    pub fn is_filtering_now(&self) -> bool {
        self.filter.get_visible() && self.filter.focus_child().is_some()
    }

    /// A server that went away: its last list stays, dimmed, with a button that connects it again.
    fn set_away(&self, why: Option<&str>) {
        self.away.set_visible(why.is_some());
        self.away.set_tooltip_text(why);
        self.list.set_opacity(if why.is_some() { 0.45 } else { 1.0 });
    }

    /// Says that a folder is not here, and offers to make it.
    pub fn set_missing(&self, what: Option<(&str, PathBuf)>) {
        self.missing_bar.set_visible(what.is_some());
        let (text, path) = what.unzip();
        self.missing_text.set_text(text.unwrap_or_default());
        self.missing.replace(path);
    }

    pub fn set_active(&self, active: bool) {
        self.list.set_active(active);
        if active { self.root.add_css_class("active") } else { self.root.remove_css_class("active") }
    }

    pub fn save(&self, s: &mut Settings, known: &Known) {
        let state = self.state.borrow();
        let last = |(n, tab): (usize, &Tab)| match (&state.shown, known.folders.get(&tab.path)) {
            (Some((shown, false)), _) if n == state.tab && *shown == tab.path => Some((state.sort, self.list.place().cursor)),
            (_, Some(known)) if tab.last.is_none() => Some((known.sort, known.place.cursor.clone())),
            _ => tab.last.clone(),
        };
        let last: Vec<_> = state.tabs.iter().enumerate().map(last).collect();
        let mut set = |what, value| s.set(&format!("{}{what}", self.name), value);
        set("Tabs", state.tabs.iter().map(|t| t.path.to_string_lossy()).collect::<Vec<_>>().join("|"));
        set("Tab", state.tab.to_string());
        // No name has a slash in it
        set("Sorts", last.iter().map(|l| l.as_ref().map(|l| l.0.write()).unwrap_or_default()).collect::<Vec<_>>().join("/"));
        let cursor = |l: &Option<(Sort, Option<OsString>)>| l.as_ref().and_then(|l| l.1.as_ref()?.to_str()).unwrap_or_default().to_string();
        set("Cursors", last.iter().map(cursor).collect::<Vec<_>>().join("/"));
    }

    /// The path, or in its place the field where one is written.
    fn show_way(&self, on: bool) {
        self.path_bar.parent().inspect(|way| way.set_visible(on));
    }

    /// There is a sentence in place of the list.
    pub fn is_empty(&self) -> bool {
        !self.state.borrow().message.is_empty()
    }

    pub fn apply_language(&self, app: &App) {
        self.away_text.set_text(t("Connection interrupted"));
        self.connect.set_label(t("Connect again"));
        self.make.set_label(t("Create"));
        self.set_missing(None);
        let disk = if self.name == "left" { "leftDisk" } else { "rightDisk" };
        for (button, id) in [
            (&self.back, "goBack"),
            (&self.forward, "goForward"),
            (&self.up, "goUp"),
            (&self.drive, disk),
            (&self.other, "sameFolder"),
            (&self.find, "focusFilter"),
            (&self.new_tab, "newTab"),
        ] {
            if let Some(command) = commands::find(id) {
                set_tip(button, &command.tip(app));
            }
        }
        set_tip(&self.star, t("Bookmarks"));
        set_tip(&self.fold, &format!("{} (Shift+F9)", t("Fold This Panel")));
        self.chips.iter().zip(CHIPS).for_each(|(chip, title)| chip.set_label(t(title)));
        self.filter.set_tooltip_text(Some(t("Filter: part of a name, *.jpg, >10MB, <50KB")));
        let mut state = self.state.borrow_mut();
        if state.results.is_none() && state.folder.error.is_none() && !state.message.is_empty() {
            state.message = t("This folder is empty.").to_string();
        }
        drop(state);
        self.list.queue_draw();
    }
}

impl App {
    pub fn connect_panel(self: &Rc<Self>, side: usize) {
        let app = self.clone();
        self.panel(side).connect.connect_clicked(move |_| {
            let app = app.clone();
            spawn(async move {
                let path = app.panel(side).path();
                app.doubt(&path);
                match app.reach(&path, true).await {
                    Ok(()) => app.reload(side),
                    Err(refusal) => {
                        app.panel(side).set_away(Some(&refusal.why));
                        app.toast(&refusal.why);
                    }
                }
            });
        });
        let app = self.clone();
        self.panel(side).make.connect_clicked(move |_| app.make_missing(side));
        let panel = self.panel(side);
        let on = |button: &gtk::Button, act: fn(&Rc<App>, usize)| {
            let app = self.clone();
            button.connect_clicked(move |_| {
                app.activate(side, true);
                act(&app, side);
            });
        };
        on(&panel.back, |a, side| a.go_back(side));
        on(&panel.forward, |a, side| a.go_forward(side));
        on(&panel.up, |a, side| a.go_up(side));
        on(&panel.drive, |a, side| a.show_disks(side));
        on(&panel.find, |a, side| if a.panel(side).has_filter() { a.close_filter(side) } else { a.open_filter(side, "") });
        let app = self.clone();
        // Which panel is active does not matter, and does not change
        panel.other.connect_clicked(move |_| app.navigate(1 - side, &app.panel(side).path()));
        on(&panel.star, |a, side| a.show_bookmarks(side));
        on(&panel.new_tab, |a, side| a.add_tab(side, None));
        let app = self.clone();
        panel.fold.connect_clicked(move |_| app.fold_panel(Some(side), false));

        let app = self.clone();
        panel.path_bar.connect(move |click| {
            app.activate(side, true);
            match click {
                // The name of the folder ends the list of all files inside
                Click::Part(path) if app.panel(side).is_flat() && path == app.panel(side).path() => app.go_up(side),
                Click::Part(path) => app.navigate(side, &path),
                Click::Branch(place) if app.archive_of(side).is_some() => app.show_archive_menu(side, place),
                Click::Branch(place) if app.has_web_badge(side) => app.show_web_menu(side, place),
                Click::Switch => app.toggle_at_once(side),
                Click::Branch(place) => app.show_repo_menu(side, place),
                Click::Empty => app.edit_path(side),
                Click::More(parts) => {
                    let entry = |(name, path): (String, PathBuf)| {
                        let app = app.clone();
                        Entry::Choice(Choice { symbol: "openSelected", ..Choice::new(name, || false, move || app.navigate(side, &path)) })
                    };
                    menu::popup(&app, &app.panel(side).path_bar, None, parts.into_iter().rev().map(entry).collect());
                }
            }
        });

        let app = self.clone();
        panel.path_field.connect_activate(move |field| {
            let text = field.text();
            app.end_path_edit(side);
            match text.trim() {
                address if sites::is_address(address) => app.open_server(side, address.into()),
                typed => app.go_to_typed(side, app.full_path(side, typed)),
            }
        });
        let app = self.clone();
        super::complete::attach(&panel.path_field, true, move |text| margib_core::places::full_path(text, &app.panel(side).path()));
        let keys = gtk::EventControllerKey::new();
        let app = self.clone();
        keys.connect_key_pressed(move |_, key, _, _| {
            if key != gtk::gdk::Key::Escape {
                return glib::Propagation::Proceed;
            }
            app.end_path_edit(side);
            glib::Propagation::Stop
        });
        panel.path_field.add_controller(keys);
        let leave = gtk::EventControllerFocus::new();
        let app = self.clone();
        leave.connect_leave(move |_| app.hide_path_field(side));
        panel.path_field.add_controller(leave);

        let app = self.clone();
        panel.filter.connect_changed(move |_| app.show_rows(side));
        for chip in &panel.chips {
            let app = self.clone();
            chip.connect_toggled(move |_| app.show_rows(side));
        }
        let leave = gtk::EventControllerFocus::new();
        let app = self.clone();
        leave.connect_leave(move |_| {
            if app.panel(side).filter.text().is_empty() {
                app.close_filter(side);
            }
        });
        panel.filter.add_controller(leave);

        let app = self.clone();
        panel.list.connect(move |event| app.list_event(side, event));
        let app = self.clone();
        panel.list.set_tip(move |item| app.describe(side, item));
        self.connect_drops(side);
    }

    fn list_event(self: &Rc<Self>, side: usize, event: Event) {
        match event {
            Event::Selection => self.show_selected(side),
            Event::Clearing => self.keep_selection(side),
            Event::Focus => {
                if self.active() != side {
                    self.activate(side, false);
                }
            }
            Event::Sort(by) => self.sort_by(side, by),
            Event::Activate => self.open_selected(side),
            Event::Middle(item) => {
                let folder = self.panel(side).list.folder();
                if folder.items[item as usize].is_folder {
                    self.add_tab(side, Some(folder.path_of(&folder.items[item as usize])));
                }
            }
            Event::Menu(x, y) => self.show_context_menu(side, x, y),
            Event::ColumnsResized => {
                let columns = self.panel(side).list.widths();
                self.change(|o| o.columns = columns);
            }
        }
    }

    pub fn show_context_menu(self: &Rc<Self>, side: usize, x: f64, y: f64) {
        self.activate(side, true);
        menu::popup(self, &self.panel(side).list, Some((x, y)), commands::context_menu(self, side));
    }

    // ── Going to folders ──

    pub fn navigate(self: &Rc<Self>, side: usize, path: &Path) {
        self.navigate_to(side, path, Cursor::default());
    }

    pub fn navigate_to(self: &Rc<Self>, side: usize, path: &Path, cursor: Cursor) {
        {
            let mut state = self.panel(side).state.borrow_mut();
            let n = state.tab;
            let tab = &mut state.tabs[n];
            if tab.path != path {
                let before = std::mem::replace(&mut tab.path, path.to_path_buf());
                tab.back.push(before);
                tab.forward.clear();
                tab.kept = None;
            }
        }
        self.walk_together(side);
        self.open(side, cursor);
    }

    fn step(self: &Rc<Self>, side: usize, back: bool) {
        let from = {
            let mut state = self.panel(side).state.borrow_mut();
            let n = state.tab;
            let tab = &mut state.tabs[n];
            let Some(path) = (if back { tab.back.pop() } else { tab.forward.pop() }) else { return };
            let before = std::mem::replace(&mut tab.path, path);
            tab.kept = None;
            if back {
                tab.forward.push(before.clone())
            } else {
                tab.back.push(before.clone())
            }
            before
        };
        self.walk_together(side);
        // Coming back from a subfolder, the cursor is on it
        let name = folder_above(&from).filter(|p| *p == self.panel(side).path()).and_then(|_| name_above(&from));
        self.open(side, Cursor { name, row: None });
    }

    pub fn go_back(self: &Rc<Self>, side: usize) {
        self.step(side, true);
    }

    pub fn go_forward(self: &Rc<Self>, side: usize) {
        self.step(side, false);
    }

    pub fn go_up(self: &Rc<Self>, side: usize) {
        let path = self.panel(side).path();
        // From files of many folders the way up leads to the folder itself
        if self.panel(side).list.folder().is_list {
            self.panel(side).state.borrow_mut().flat = false;
            return self.open(side, Cursor::default());
        }
        if let Some(up) = folder_above(&path) {
            self.navigate_to(side, &up, Cursor { name: name_above(&path), row: None });
        }
    }

    pub fn open_selected(self: &Rc<Self>, side: usize) {
        let list = &self.panel(side).list;
        let folder = list.folder();
        let Some(n) = list.current() else { return };
        let item = &folder.items[n as usize];
        let path = folder.path_of(item);
        if item.is_parent {
            self.go_up(side);
        } else if item.is_folder {
            self.navigate(side, &path);
        } else {
            let app = self.clone();
            spawn(async move {
                if app.enter_archive(side, &folder, n, false).await {
                    return;
                }
                if archives::of(&path).is_some() && kind_of(&path) == Kind::Exe {
                    return dialogs::info(&app.window, &display_name(&path), t("Programs are not started from inside an archive. Copy it out first (F5)."));
                }
                let own = app.same_here(&path);
                // No other program opens it. What is not on a disk has to be copied out first
                if own.is_none() && place::of(&path).is_none() && app.decrypt_file(path.clone()) {
                    return;
                }
                if let Some(path) = if own.is_some() { own } else { app.local_file(&folder, n, true).await } {
                    app.open_file(&path);
                }
            });
        }
    }

    /// Asked for by the user, so nothing is taken from memory.
    pub fn refresh(self: &Rc<Self>) {
        if let Some(place) = place::of(&self.panel(self.active()).path()) {
            place.forget();
        }
        self.reload(self.active());
    }

    pub fn reload(self: &Rc<Self>, side: usize) {
        self.open(side, Cursor::default());
    }

    /// Shows the folder of the current tab. One that was seen before appears at once, with the cursor where it was,
    /// and is compared with the disk in the background; the list changes only if the folder did.
    pub fn open(self: &Rc<Self>, side: usize, cursor: Cursor) {
        let app = self.clone();
        spawn(async move { app.open_now(side, cursor).await });
    }

    pub async fn open_now(self: &Rc<Self>, side: usize, mut cursor: Cursor) {
        let panel = self.panel(side);
        let hidden = self.options().hidden;
        let (path, flat, is_new, load, cancel, last) = {
            let mut guard = panel.state.borrow_mut();
            let s = &mut *guard;
            s.counting.cancel();
            s.reading.cancel();
            s.reading = Cancel::default();
            s.load += 1;
            let path = s.tabs[s.tab].path.clone();
            // Another folder leaves the list of all files
            if s.shown.as_ref().is_some_and(|(shown, _)| *shown != path) {
                s.flat = false;
            }
            let is_new = s.results.is_some() || s.shown.as_ref() != Some(&(path.clone(), s.flat));
            let last = s.tabs[s.tab].last.take();
            (path, s.flat, is_new, s.load, s.reading.clone(), last)
        };
        if is_new {
            self.remember_place(side);
            panel.set_away(None);
        }
        let mut shown = !is_new;
        let mut sort = if is_new { self.options().sort() } else { panel.sort() };
        if let Some((its_sort, name)) = last {
            sort = its_sort;
            cursor.name = cursor.name.or(name);
        }
        let known = self.known.borrow().folders.get(&path).filter(|k| is_new && !flat && k.hidden == hidden).map(|k| (k.folder.clone(), k.sort, k.place.clone()));
        if let Some((folder, its_sort, place)) = known {
            sort = its_sort;
            clear_compared(&folder);
            let order = folder.order(sort);
            self.show_folder(side, &path, flat, folder, order, sort, true);
            let scroll = cursor.name.is_none().then_some(place.scroll);
            panel.list.go_to(cursor.name.as_deref().or(place.cursor.as_deref()), cursor.row.unwrap_or(0), scroll);
            shown = true;
        }

        panel.state.borrow_mut().waiting = true;
        let app = self.clone();
        let name = display_name(&path);
        glib::timeout_add_local_once(Duration::from_millis(400), move || {
            let state = app.panel(side).state.borrow();
            if state.load == load && state.waiting {
                app.panel(side).list.set_busy(&tf("Opening “{0}”…   Esc cancels", &[&name]));
            }
        });
        let before = panel.state.borrow().folder.clone();
        let own = path.clone();
        let source = place::of(&path);
        let of_past = source.clone();
        let done = Arc::new(AtomicUsize::new(0));
        if source.as_ref().is_some_and(|p| p.is_media(&path)) {
            self.tell_count(side, load, done.clone());
        }
        let read = move || {
            let folder = match &source {
                Some(place) => {
                    let all = if flat { place.read_flat(&own, hidden, &cancel) } else { None };
                    all.unwrap_or_else(|| place.read(&own, hidden, &cancel, &|n| done.store(n, Relaxed)))
                }
                None if flat => Folder::read_flat(&own, hidden, &cancel),
                None => Folder::read(&own, hidden, &cancel),
            };
            let same = shown && before.same_as(&folder);
            let order = folder.order(sort);
            (folder, order, same)
        };
        let mut is_second = false;
        let (folder, mut order, same) = loop {
            let there = self.reach(&archives::on_disk(&path), false).await;
            if panel.state.borrow().load != load {
                return; // something newer was opened, or Esc was pressed
            }
            if let Err(refusal) = there {
                return self.show_away(side, &path, &refusal.why);
            }
            let read = self.work_at(&path, read.clone()).await;
            if panel.state.borrow().load != load {
                return;
            }
            // A server that has just gone away gives an error, or only the beginning of the list
            if is_second || server_with(&path).is_none() || read.0.error.is_none() && disks::is_attached(&path) {
                break read;
            }
            self.doubt(&path);
            is_second = true;
        };
        self.hear(&path);
        panel.set_away(None);
        // Without a password there is nothing to show, so the panel stays where it was
        let is_left = folder.error.as_deref() == Some(t("Cancelled")) && panel.state.borrow().shown.as_ref().is_some_and(|s| s.0 != path);
        if is_left && archives::of(&path).is_some() && self.cancel_opening(side) {
            return;
        }
        panel.state.borrow_mut().waiting = false;
        panel.list.set_busy("");
        if folder.error.is_some()
            && let Some(now) = of_past.and_then(|p| p.instead(&path))
        {
            return self.leave_past(side, now);
        }

        if !shown || !same {
            // The list may have been sorted while the disk was being read
            if shown && panel.sort() != sort {
                sort = panel.sort();
                order = folder.order(sort);
            }
            let folder = SharedFolder::new(folder);
            let kept: std::collections::HashSet<OsString> = {
                let old = panel.list.folder();
                let marked = if shown && panel.list.is_marking() { panel.list.selected() } else { Vec::new() };
                marked.into_iter().map(|i| old.raw_name(&old.items[i as usize]).to_os_string()).collect()
            };
            let place = if shown { panel.list.place() } else { Place::default() };
            let row = if shown { panel.list.cursor() } else { 0 };
            self.show_folder(side, &path, flat, folder, order, sort, !shown);
            let scroll = (shown && cursor.name.is_none()).then_some(place.scroll);
            panel.list.go_to(cursor.name.as_deref().or(place.cursor.as_deref()), cursor.row.unwrap_or(row), scroll);
            if !kept.is_empty() && cursor.name.is_none() {
                panel.list.select_where(|folder, item, _| kept.contains(folder.raw_name(item)));
            }
        } else if cursor.name.is_some() {
            panel.list.go_to(cursor.name.as_deref(), panel.list.cursor(), None);
        }
        self.show_footer(side);
        self.find_repo(side);
        if flat {
            panel.state.borrow_mut().monitor = None;
            return;
        }
        let folder = panel.state.borrow().folder.clone();
        if folder.asks_again {
            let app = self.clone();
            glib::timeout_add_local_once(Duration::from_secs(3), move || {
                if app.panel(side).state.borrow().load == load {
                    app.reload(side);
                }
            });
        }
        if folder.error.is_some() {
            self.known.borrow_mut().folders.remove(&path);
            // It may come back, and the system tells about it
            return self.watch(side, &path);
        }
        let place = panel.list.place();
        self.known.borrow_mut().add(&path, KnownFolder { folder: folder.clone(), sort: panel.sort(), hidden, place, used: 0 });
        self.watch(side, &path);
        if self.options().auto_sizes {
            self.count(side, folder, false);
        }
        if is_new {
            self.save_soon();
        }
    }

    /// The version is gone, for example after its branch was deleted long ago.
    fn leave_past(self: &Rc<Self>, side: usize, path: PathBuf) {
        if self.archive_of(side).is_some() {
            self.toast(t("This archive is not there any more."));
        } else {
            self.toast(&tf("This version is not in the repository any more. The folder is shown as it is now: {0}", &[&path.display()]));
        }
        {
            let mut state = self.panel(side).state.borrow_mut();
            let n = state.tab;
            state.tabs[n].path = path;
        }
        self.open(side, Cursor::default());
    }

    /// The server of the folder did not come back.
    fn show_away(self: &Rc<Self>, side: usize, path: &Path, why: &str) {
        let panel = self.panel(side);
        panel.state.borrow_mut().waiting = false;
        panel.list.set_busy("");
        if panel.state.borrow().shown.as_ref().is_none_or(|(shown, _)| shown != path) {
            let mut folder = Folder::default();
            (folder.path, folder.error) = (path.into(), Some(why.into()));
            self.show_folder(side, path, false, SharedFolder::new(folder), Vec::new(), panel.sort(), true);
        }
        panel.set_away(Some(why));
    }

    /// The system says that the server at this path has gone. The next thing that is done there connects it again.
    pub fn server_gone(self: &Rc<Self>, gone: &Path) {
        self.doubt(gone);
        for side in 0..2 {
            let panel = self.panel(side);
            if panel.path().starts_with(gone) && !panel.state.borrow().waiting {
                panel.set_away(Some(t("Connection interrupted")));
            }
        }
    }

    /// The server is here again, perhaps because of the other panel or a copy under way.
    pub fn server_back(self: &Rc<Self>, server: &Path) {
        (0..2).filter(|side| self.panel(*side).away.is_visible() && self.panel(*side).path().starts_with(server)).for_each(|side| self.reload(side));
    }

    /// How many files were found, because a list of thousands takes a phone a while.
    fn tell_count(self: &Rc<Self>, side: usize, load: u64, done: Arc<AtomicUsize>) {
        let app = self.clone();
        glib::timeout_add_local(Duration::from_millis(500), move || {
            let state = app.panel(side).state.borrow();
            if state.load != load || !state.waiting {
                return glib::ControlFlow::Break;
            }
            app.panel(side).list.set_busy(&tf("Reading the list: {0} files", &[&grouped(done.load(Relaxed) as i64)]));
            glib::ControlFlow::Continue
        });
    }

    /// Files found by searching, in place of the folder. Going up or refreshing brings the folder back.
    pub fn show_results(self: &Rc<Self>, side: usize, list: Folder, name: &'static str) {
        self.cancel_opening(side);
        self.remember_place(side);
        let panel = self.panel(side);
        let sort = panel.sort();
        let path = panel.path();
        {
            let mut guard = panel.state.borrow_mut();
            let s = &mut *guard;
            s.load += 1;
            s.counting.cancel();
            s.monitor = None;
        }
        let order = list.order(sort);
        self.show_folder(side, &path, false, SharedFolder::new(list), order, sort, true);
        panel.state.borrow_mut().results = Some(name);
        panel.list.go_to(None, 0, None);
        self.show_head(side);
        self.show_footer(side);
        self.activate(side, true);
    }

    #[allow(clippy::too_many_arguments)]
    fn show_folder(self: &Rc<Self>, side: usize, path: &Path, flat: bool, folder: SharedFolder, order: Vec<u32>, sort: Sort, is_new: bool) {
        let panel = self.panel(side);
        {
            let mut s = panel.state.borrow_mut();
            s.message = match &folder.error {
                Some(error) => error.clone(),
                None if folder.is_empty() => t("This folder is empty.").to_string(),
                None => String::new(),
            };
            (s.folder, s.order, s.sort) = (folder, order, sort);
            s.shown = Some((path.to_path_buf(), flat));
            s.results = None;
        }
        if is_new {
            panel.filter.set_visible(false);
            panel.filter.set_text("");
            panel.chips.iter().for_each(|c| c.set_active(false));
            panel.chips_bar.set_visible(place::of(path).is_some_and(|p| p.is_media(path)));
        }
        if self.comparing.get() {
            self.compare_now(false);
        }
        self.guess_repo(side, path);
        self.show_rows(side);
        self.find_web(side);
        self.notice_there(side);
        self.show_head(side);
    }

    /// Path, tabs and buttons above the list.
    /// After the clouds were found: the way above the list and the line below it may name one.
    pub fn show_drive(self: &Rc<Self>, side: usize) {
        let is_cloud = self.sidebar.cloud_with(&self.panel(side).path()).is_some();
        if let Some(icon) = self.panel(side).drive.child().and_downcast::<Icon>() {
            icon.set_symbol(if is_cloud { "cloud" } else { "disk" });
        }
    }

    pub fn show_head(self: &Rc<Self>, side: usize) {
        self.linger(side);
        let panel = self.panel(side);
        let path = panel.path();
        let home = glib::home_dir();
        let mut way: Vec<PathBuf> = path.ancestors().map(Path::to_path_buf).collect();
        // An archive lies in a folder, or in another archive
        while let Some(archive) = way.iter().rev().nth(1).and_then(|top| archives::of(top)) {
            way.pop();
            way.extend(archive.path.ancestors().skip(1).map(Path::to_path_buf));
        }
        let name = |p: &Path| if place::of(p).is_some() { display_name(p) } else { p.file_name().map_or("/".into(), |n| n.to_string_lossy().into_owned()) };
        let mut parts: Vec<(String, PathBuf)> = way.into_iter().filter(|p| !p.as_os_str().is_empty()).map(|p| (name(&p), p)).collect();
        // The home folder has its own name instead of a long way to it
        if let Some(at) = parts.iter().position(|p| p.1 == home) {
            parts.truncate(at + 1);
            parts[at].0 = t("Home").into();
        }
        // So does a cloud
        if let Some((folder, name)) = self.sidebar.cloud_with(&path)
            && let Some(at) = parts.iter().position(|p| p.1 == folder)
        {
            parts.truncate(at + 1);
            parts[at].0 = name;
        }
        // And a server
        if let Some(at) = parts.iter().position(|p| is_place(&p.1)) {
            parts.truncate(at + 1);
            parts[at].0 = display_name(&parts[at].1);
        }
        let results = panel.state.borrow().results;
        if let Some(name) = results {
            parts.insert(0, (t(name).into(), path.clone()));
        } else if panel.is_flat() {
            parts.insert(0, (t("All Files in Subfolders").into(), path.clone()));
        }
        parts.reverse();
        panel.path_bar.show(parts);
        self.show_drive(side);
        panel.back.set_sensitive(!panel.tab().back.is_empty());
        panel.forward.set_sensitive(!panel.tab().forward.is_empty());
        panel.up.set_sensitive(folder_above(&path).is_some());
        if let Some(icon) = panel.star.child().and_downcast::<Icon>() {
            icon.set_filled(store::is_bookmark(&path));
        }
        let note = place::of(&path).and_then(|p| p.note());
        panel.note_bar.set_visible(note.is_some());
        if let Some((first, rest)) = note {
            panel.note[0].set_text(&first);
            panel.note[1].set_text(&rest);
            panel.note_bar.set_tooltip_text(Some(&format!("{first}\n{rest}")));
        }
        if self.repo_of(side).is_none() {
            self.show_badge(side);
            self.show_git_tools();
        }
        self.show_tabs(side);
        self.forget_archives();
        if self.fold.side() == Some(side) {
            self.show_strip();
        }
        if side == self.active() {
            self.show_place();
        }
    }

    /// Rows in order, without those that the filter hides.
    pub fn show_rows(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        let s = panel.state.borrow();
        let text = panel.filter.text();
        let pattern = Patterns::filter(&text, now());
        let is_filtered = !pattern.is_empty() || panel.has_chip();
        let fits = |item: &Item| item.is_parent || panel.passes_chips(item) && pattern.fit(&s.folder.name(item), item);
        let rows: Vec<u32> = if is_filtered { s.order.iter().copied().filter(|i| fits(&s.folder.items[*i as usize])).collect() } else { s.order.clone() };
        let nothing = is_filtered && rows.iter().all(|i| s.folder.items[*i as usize].is_parent) && !s.folder.is_empty();
        let message = if nothing { t("Nothing matches the filter.") } else { &s.message };
        panel.list.show(s.folder.clone(), rows, s.sort, message);
        drop(s);
        if is_filtered && panel.list.selected().is_empty() {
            // The first file that matches is ready to be opened
            let row = panel.list.folder().items.first().is_some_and(|i| i.is_parent) as usize;
            panel.list.go_to(None, row, None);
        }
        self.show_footer(side);
        self.tell_viewers(side);
    }

    fn remember_place(&self, side: usize) {
        let panel = self.panel(side);
        let state = panel.state.borrow();
        if let Some((path, false)) = state.shown.as_ref().filter(|_| state.results.is_none())
            && let Some(known) = self.known.borrow_mut().folders.get_mut(path)
        {
            known.place = panel.list.place();
            known.sort = state.sort;
        }
    }

    /// Esc: stops waiting for a disk and stays in the folder that is on the screen.
    pub fn cancel_opening(self: &Rc<Self>, side: usize) -> bool {
        let panel = self.panel(side);
        {
            let mut guard = panel.state.borrow_mut();
            let s = &mut *guard;
            if !s.waiting {
                return false;
            }
            s.load += 1; // the answer, if it ever comes, is ignored
            s.waiting = false;
            s.reading.cancel();
            let tab = &mut s.tabs[s.tab];
            if let Some((path, _)) = s.shown.as_ref().filter(|(shown, _)| *shown != tab.path) {
                if tab.back.last() == Some(path) {
                    tab.back.pop();
                }
                tab.path = path.clone();
            }
        }
        panel.list.set_busy("");
        self.show_head(side);
        true
    }

    // ── Order ──

    pub fn is_sorted(&self, by: By) -> bool {
        self.panel(self.active()).sort().by == by
    }

    pub fn sort_by(self: &Rc<Self>, side: usize, by: By) {
        let now = self.panel(side).sort();
        // Sizes and dates are most often wanted from the largest and the newest
        let descending = if now.by == by { !now.descending } else { matches!(by, By::Size | By::Modified) };
        self.set_sort(side, Sort { by, descending, ..now });
        self.show_footer(side);
    }

    pub fn set_sort(self: &Rc<Self>, side: usize, sort: Sort) {
        {
            let mut s = self.panel(side).state.borrow_mut();
            s.sort = sort;
            s.order = s.folder.order(sort);
        }
        self.show_rows(side);
        let list = &self.panel(side).list;
        if !list.is_marking() {
            list.go_to(list.place().cursor.as_deref(), 0, None);
        }
        self.save_soon();
    }

    // ── Changes made by other programs ──

    fn watch(self: &Rc<Self>, side: usize, path: &Path) {
        let panel = self.panel(side);
        // An open watcher could keep a stick from being taken out
        let monitor = disks::is_built_in(path).then(|| gio::File::for_path(path).monitor_directory(gio::FileMonitorFlags::WATCH_MOVES, gio::Cancellable::NONE).ok()).flatten();
        if let Some(monitor) = &monitor {
            let app = self.clone();
            monitor.connect_changed(move |_, _, _, _| app.refresh_soon(side));
        }
        panel.state.borrow_mut().monitor = monitor;
    }

    /// Not put off by further changes: during a long copy the list refreshes regularly.
    fn refresh_soon(self: &Rc<Self>, side: usize) {
        if std::mem::replace(&mut self.panel(side).state.borrow_mut().refresh_waits, true) {
            return;
        }
        let app = self.clone();
        glib::timeout_add_local_once(Duration::from_millis(400), move || {
            let ready = {
                let mut s = app.panel(side).state.borrow_mut();
                s.refresh_waits = false;
                s.monitor.is_some() && !s.waiting && s.results.is_none()
            };
            if ready {
                app.reload(side);
            }
        });
    }

    // ── Folder sizes ──

    /// Counts sizes in the background: by itself only on fast disks in this computer, on request everywhere.
    fn count(self: &Rc<Self>, side: usize, folder: SharedFolder, asked: bool) {
        let cancel = Cancel::default();
        self.panel(side).state.borrow_mut().counting = cancel.clone();
        // Sizes that nobody sees wait until the panel comes back
        if self.fold.side() == Some(side)
            || !folder.items.iter().any(|i| i.is_folder && !i.is_parent && (asked || i.size() < 0))
            || !(asked || disks::is_worth_counting(&folder.path))
        {
            return;
        }
        let app = self.clone();
        spawn(async move {
            if !asked {
                glib::timeout_future(Duration::from_millis(250)).await; // passing quickly through folders starts no counting
            }
            let (counted, stop) = (folder.clone(), cancel.clone());
            let work = blocking(move || sizes::count(&counted, asked, &stop));
            let finished = Rc::new(Cell::new(false));
            let (done, watcher, stop) = (finished.clone(), app.clone(), cancel.clone());
            glib::timeout_add_local(Duration::from_millis(450), move || {
                if done.get() || stop.is_set() {
                    return glib::ControlFlow::Break;
                }
                watcher.show_sizes(side);
                glib::ControlFlow::Continue
            });
            let _ = work.await;
            finished.set(true);
            if !cancel.is_set() {
                app.show_sizes(side);
                if asked {
                    app.toast(t("Done"));
                }
            }
        });
    }

    fn show_sizes(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        if panel.sort().by == By::Size {
            let mut s = panel.state.borrow_mut();
            s.order = s.folder.order(s.sort);
            drop(s);
            self.show_rows(side);
        } else {
            panel.list.refresh();
        }
        self.show_footer(side);
    }

    pub fn count_again(self: &Rc<Self>, side: usize) {
        let folder = self.panel(side).state.borrow().folder.clone();
        self.count(side, folder, false);
    }

    pub fn count_sizes(self: &Rc<Self>) {
        self.toast(t("Calculating folder sizes…"));
        let folder = self.panel(self.active()).state.borrow().folder.clone();
        self.count(self.active(), folder, true);
    }

    /// Space as in Total Commander: marks the row and stays there, and a folder tells its size.
    pub fn mark_and_count(self: &Rc<Self>) {
        let side = self.active();
        let Some(n) = self.panel(side).list.mark_here() else { return };
        let folder = self.panel(side).state.borrow().folder.clone();
        if !folder.items[n].is_folder || folder.items[n].size() >= 0 {
            return;
        }
        let app = self.clone();
        spawn(async move {
            let own = folder.clone();
            // Another folder does not stop it: it is known when the user comes back
            let _ = blocking(move || sizes::count_one(&own, n, &Cancel::default())).await;
            if Arc::ptr_eq(&folder, &app.panel(side).state.borrow().folder.clone()) {
                app.show_sizes(side);
            }
        });
    }

    // ── The line below the list ──

    pub fn show_footer(self: &Rc<Self>, side: usize) {
        self.show_selected(side);
        self.show_free(side);
    }

    /// How much room there is. Only disks in this computer are asked, and never by the window itself.
    fn show_free(self: &Rc<Self>, side: usize) {
        let app = self.clone();
        spawn(async move {
            let folder = app.panel(side).state.borrow().folder.clone();
            if let Some(about) = app.archive_of(side).and_then(|a| a.about()) {
                return app.panel(side).free.set_text(&tf("{0} after unpacking", &[&size_text(about.unpacked)]));
            }
            if let Some(protocol) = app.web_protocol(side) {
                return app.panel(side).free.set_text(&protocol);
            }
            let path = Some(folder.path.clone()).filter(|_| folder.error.is_none());
            let cloud = clouds::around(&folder.path);
            let look = move || match cloud {
                Some(true) => clouds::space(&path?),
                // The size of the disk in this computer says nothing about the account
                Some(false) => None,
                None => space_of(&path.filter(|p| !p.is_absolute() || disks::is_near(p))?),
            };
            let free = background(look).await;
            if app.panel(side).state.borrow().folder.path == folder.path {
                let words = if cloud.is_some() { "{0} free in the account" } else { "Free {0}" };
                app.panel(side).free.set_text(&free.map(|f| tf(words, &[&space_text(f.free, None)])).unwrap_or_default());
            }
        });
    }

    fn show_selected(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        let s = panel.state.borrow();
        let selected = panel.list.selected();
        let items = &s.folder.items;
        let text = if selected.len() > 1 || panel.list.is_marking() {
            let size: i64 = selected.iter().map(|i| items[*i as usize].size().max(0)).sum();
            let total: i64 = items.iter().map(|i| i.size().max(0)).sum();
            tf("Selected {0} ({1}) · {2}", &[&selected.len(), &size_text(size), &size_text(total)])
        } else {
            let total = size_text(items.iter().map(|i| i.size().max(0)).sum());
            if !panel.filter.text().is_empty() || panel.has_chip() {
                tf("Shown: {0}, Esc clears the filter · {1}", &[&panel.list.shown(), &total])
            } else {
                let folders = items.iter().filter(|i| i.is_folder && !i.is_parent).count();
                let files = items.iter().filter(|i| !i.is_folder).count();
                tf("Folders: {0}, files: {1} · {2}", &[&folders, &files, &total])
            }
        };
        let is_fixed = s.folder.place.as_ref().is_some_and(|p| p.refuses(Wish::Write).is_some() && p.refuses(Wish::Delete).is_some());
        let more =
            if is_fixed { Some(t("Read only").to_string()) } else { [self.git_footer(side), self.web_footer(side)].into_iter().flatten().reduce(|a, b| format!("{a} • {b}")) };
        panel.status.set_text(&(text + &more.map(|more| format!(" · {more}")).unwrap_or_default()));
        if side == self.active() {
            self.show_preview();
        }
    }

    /// The tooltip of a file.
    fn describe(&self, side: usize, item: u32) -> String {
        let folder = self.panel(side).list.folder();
        let Some(item) = folder.items.get(item as usize).filter(|i| !i.is_parent) else { return String::new() };
        let mut lines = vec![folder.name(item).into_owned()];
        if item.size() >= 0 {
            lines.push(format!("{}: {} ({} B)", t("Size"), size_text(item.size()), margib_core::names::grouped(item.size())));
        }
        lines.push(format!("{}: {}", t("Modified"), margib_core::names::date_text_long(item.modified)));
        if folder.place.is_some() {
            if item.has_copy {
                lines.push(t("Copied and verified").into());
            }
            if item.compared() == Compared::LineEnds {
                lines.push(t("The same text with other line ends").into());
            }
            return lines.join("\n");
        }
        lines.push(format!("{}: {}", t("Permissions"), margib_core::folder::mode_text(item.mode)));
        let sign = sign_name(item.mark());
        if !sign.is_empty() {
            lines.push(format!("Git: {}", t(sign)));
        }
        let way = way_name(item.way());
        if !way.is_empty() {
            lines.push(format!("{}: {}", t("Website"), t(way)));
        }
        if item.is_link
            && disks::is_near(&folder.path)
            && let Ok(target) = std::fs::read_link(folder.path_of(item))
        {
            lines.push(format!("→ {}", target.display()));
        }
        lines.join("\n")
    }

    // ── Tabs ──

    fn show_tabs(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        while let Some(child) = panel.tabs_bar.first_child() {
            panel.tabs_bar.remove(&child);
        }
        let s = panel.state.borrow();
        panel.tabs_bar.set_visible(s.tabs.len() > 1);
        if s.tabs.len() < 2 {
            return;
        }
        for (n, tab) in s.tabs.iter().enumerate() {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 4);
            let name = label(&place_name(&tab.path), "tabname");
            name.set_hexpand(true);
            name.set_max_width_chars(18);
            name.set_width_chars(6);
            line.append(&name);
            let close = icon_button("close", 12, "tabclose");
            close.set_tooltip_text(Some(&commands::find("closeTab").map(|c| c.tip(self)).unwrap_or_default()));
            let app = self.clone();
            close.connect_clicked(move |_| app.close_tab(side, Some(n)));
            line.append(&close);
            let button = gtk::Button::builder().child(&line).css_classes(["tab"]).focusable(false).tooltip_text(readable(&tab.path)).build();
            if n == s.tab {
                button.add_css_class("current");
                // Once it has its place
                let frames = Cell::new(0);
                let view = panel.tabs_view.clone();
                button.add_tick_callback(move |tab, _| {
                    if frames.replace(frames.get() + 1) == 0 {
                        return glib::ControlFlow::Continue;
                    }
                    view.scroll_to(tab, None);
                    glib::ControlFlow::Break
                });
            }
            let app = self.clone();
            button.connect_clicked(move |_| app.go_to_tab(side, n));
            let middle = gtk::GestureClick::builder().button(gtk::gdk::BUTTON_MIDDLE).build();
            let app = self.clone();
            middle.connect_released(move |_, _, _, _| app.close_tab(side, Some(n)));
            button.add_controller(middle);
            self.add_menu(&button, move |app| {
                let entry = |id, act: fn(&Rc<App>, usize, usize)| {
                    let (command, app) = (commands::find(id)?, app.clone());
                    Some(Entry::Choice(Choice { symbol: command.id, keys: command.keys(), ..Choice::new(command.title(&app), || false, move || act(&app, side, n)) }))
                };
                let close = [entry("closeTab", |a, side, n| a.close_tab(side, Some(n))), entry("closeOtherTabs", |a, side, n| a.close_other_tabs(side, Some(n)))];
                let reopen = app.panel(side).has_closed_tab().then(|| entry("reopenTab", |a, side, _| a.reopen_tab(side))).flatten();
                close.into_iter().flatten().chain(reopen).collect()
            });
            let path = tab.path.clone();
            self.accept_files(&button, move |_, _| Some(path.clone()));
            if n != s.tab {
                self.open_when_held(&button, side, n);
            }
            panel.tabs_bar.append(&button);
        }
    }

    /// Files held over a tab for a while open it, to be let go in one of its folders.
    fn open_when_held(self: &Rc<Self>, tab: &gtk::Button, side: usize, n: usize) {
        const HELD: Duration = Duration::from_millis(700);
        let over = gtk::DropControllerMotion::new();
        let (app, held) = (self.clone(), Rc::new(Cell::new(0u32)));
        let times = held.clone();
        over.connect_enter(move |over, _, _| {
            let time = times.get() + 1;
            times.set(time);
            let (app, times, over) = (app.clone(), times.clone(), over.downgrade());
            glib::timeout_add_local_once(HELD, move || {
                if times.get() == time && over.upgrade().is_some_and(|o| o.contains_pointer()) {
                    app.go_to_tab(side, n);
                }
            });
        });
        over.connect_leave(move |_| held.set(held.get() + 1));
        tab.add_controller(over);
    }

    /// Puts a selection away for the tab and gives back the one before.
    pub fn exchange_selection(&self, side: usize, fresh: Option<Selection>) -> Option<Selection> {
        let mut s = self.panel(side).state.borrow_mut();
        let n = s.tab;
        std::mem::replace(&mut s.tabs[n].kept, fresh)
    }

    fn go_to_tab(self: &Rc<Self>, side: usize, n: usize) {
        self.panel(side).state.borrow_mut().tab = n;
        self.activate(side, true);
        // Also when both tabs have the same folder, and the list stays as it is
        self.show_head(side);
        self.reload(side);
    }

    /// Shows a folder that came from outside: in the tab that already has it, or in a new one.
    pub fn show_in_tab(self: &Rc<Self>, side: usize, path: &Path) {
        let open = self.panel(side).state.borrow().tabs.iter().position(|t| t.path == path);
        match open {
            Some(n) => self.go_to_tab(side, n),
            None => self.add_tab(side, Some(path.to_path_buf())),
        }
    }

    pub fn add_tab(self: &Rc<Self>, side: usize, path: Option<PathBuf>) {
        let path = path.unwrap_or_else(|| self.panel(side).path());
        let n = {
            let mut s = self.panel(side).state.borrow_mut();
            let n = s.tab + 1;
            s.tabs.insert(n, Tab::new(path));
            n
        };
        self.go_to_tab(side, n);
    }

    pub fn close_tab(self: &Rc<Self>, side: usize, n: Option<usize>) {
        {
            let mut s = self.panel(side).state.borrow_mut();
            if s.tabs.len() < 2 {
                return;
            }
            let n = n.unwrap_or(s.tab);
            let closed = s.tabs.remove(n);
            s.closed_tabs.push((n, closed));
            if s.tab > n || s.tab == s.tabs.len() {
                s.tab -= 1;
            }
        }
        self.reload(side);
        self.show_head(side);
    }

    pub fn close_other_tabs(self: &Rc<Self>, side: usize, n: Option<usize>) {
        {
            let mut s = self.panel(side).state.borrow_mut();
            let n = n.unwrap_or(s.tab);
            let kept = s.tabs.remove(n);
            let others = std::mem::replace(&mut s.tabs, vec![kept]);
            s.closed_tabs.extend(others.into_iter().enumerate());
            s.tab = 0;
        }
        self.reload(side);
        self.show_head(side);
    }

    pub fn reopen_tab(self: &Rc<Self>, side: usize) {
        let n = {
            let mut s = self.panel(side).state.borrow_mut();
            let Some((n, tab)) = s.closed_tabs.pop() else { return };
            let n = n.min(s.tabs.len());
            s.tabs.insert(n, tab);
            n
        };
        self.go_to_tab(side, n);
    }

    pub fn step_tab(self: &Rc<Self>, forward: bool) {
        let side = self.active();
        let (n, count) = {
            let s = self.panel(side).state.borrow();
            (s.tab, s.tabs.len())
        };
        if count > 1 {
            self.go_to_tab(side, (n + if forward { 1 } else { count - 1 }) % count);
        }
    }

    pub fn swap_panels(self: &Rc<Self>) {
        self.hide_hint();
        {
            let (mut a, mut b) = (self.panel(0).state.borrow_mut(), self.panel(1).state.borrow_mut());
            let (a, b) = (&mut *a, &mut *b);
            std::mem::swap(&mut a.tabs, &mut b.tabs);
            std::mem::swap(&mut a.tab, &mut b.tab);
        }
        self.reload(0);
        self.reload(1);
        // The cursor stays with the folder it was in, unless that one has gone into the strip
        self.activate(if self.fold.side().is_some() { self.active() } else { 1 - self.active() }, true);
    }

    // ── Path and filter ──

    pub fn edit_path(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        panel.show_way(false);
        panel.path_field.set_visible(true);
        let path = panel.path();
        panel.path_field.set_text(&archives::plain_path(&path).unwrap_or(path).to_string_lossy());
        panel.path_field.grab_focus();
    }

    fn hide_path_field(&self, side: usize) {
        self.panel(side).path_field.set_visible(false);
        self.panel(side).show_way(true);
    }

    fn end_path_edit(&self, side: usize) {
        self.panel(side).list.grab_focus();
        self.hide_path_field(side);
    }

    /// The path may lead into an archive, which only the disk knows.
    pub fn go_to_typed(self: &Rc<Self>, side: usize, path: PathBuf) {
        let app = self.clone();
        spawn(async move {
            let own = path.clone();
            let look = move || (disks::is_near(&own) || own.iter().any(is_archive_name)).then(|| archives::from_plain_path(&own)).flatten();
            let inside = if path.is_absolute() && app.reach(&path, false).await.is_ok() { background(look).await } else { None };
            app.navigate(side, &inside.unwrap_or(path));
        });
    }

    /// "~/Music", "../x" and "file:///…" as full paths.
    pub fn full_path(&self, side: usize, typed: &str) -> PathBuf {
        let typed = typed.trim();
        let path = match typed {
            _ if typed.starts_with("file://") => gio::File::for_uri(typed).path().unwrap_or_default(),
            "" | "~" => glib::home_dir(),
            _ if place::of(Path::new(typed)).is_some() => typed.into(),
            _ => typed.strip_prefix("~/").map_or_else(|| self.panel(side).path().join(typed), |rest| glib::home_dir().join(rest)),
        };
        let mut clean = PathBuf::new();
        for part in path.components() {
            match part {
                std::path::Component::ParentDir => drop(clean.pop()),
                std::path::Component::CurDir => {}
                part => clean.push(part),
            }
        }
        clean
    }

    /// `letter` is the one that was typed on the list.
    pub fn open_filter(self: &Rc<Self>, side: usize, letter: &str) {
        let field = &self.panel(side).filter;
        field.set_visible(true);
        field.grab_focus();
        if letter.is_empty() {
            field.select_region(0, -1);
        } else {
            field.set_text(letter);
            field.set_position(-1);
        }
    }

    pub fn close_filter(self: &Rc<Self>, side: usize) {
        let panel = self.panel(side);
        let typing = panel.is_filtering_now();
        panel.filter.set_visible(false);
        panel.filter.set_text("");
        panel.chips.iter().for_each(|c| c.set_active(false));
        if typing {
            panel.list.grab_focus();
        }
    }

    // ── Lists from many folders, comparing ──

    /// Everything in subfolders as one list; the second time the ordinary folder returns.
    pub fn toggle_flat(self: &Rc<Self>) {
        self.panel(self.active()).state.borrow_mut().flat ^= true;
        self.reload(self.active());
    }

    pub fn compare_panels(self: &Rc<Self>) {
        self.fold_panel(None, false);
        self.comparing.set(!self.comparing.get());
        let folders = [0, 1].map(|side| self.panel(side).state.borrow().folder.clone());
        if !self.comparing.get() {
            self.contents.borrow().cancel();
            folders.iter().for_each(|f| clear_compared(f));
            self.toast(t("Comparison off."));
        } else if folders[0].path == folders[1].path {
            self.comparing.set(false);
            self.toast(t("Both panels show the same folder."));
        } else {
            self.compare_now(true);
        }
        (0..2).for_each(|side| self.panel(side).list.refresh());
    }

    /// Dates and sizes at once, and contents in the background where a version of the past has no dates of its own.
    fn compare_now(self: &Rc<Self>, tells: bool) {
        self.contents.borrow().cancel();
        let folders = [0, 1].map(|side| self.panel(side).state.borrow().folder.clone());
        let mut found = compare(&folders[0], &folders[1]);
        (0..2).for_each(|side| self.panel(side).list.refresh());
        if found.open.is_empty() {
            if tells {
                self.tell_differences(&found, 0);
            }
            return;
        }
        let cancel = Cancel::default();
        self.contents.replace(cancel.clone());
        let (app, open) = (self.clone(), std::mem::take(&mut found.open));
        spawn(async move {
            let (own, pairs, stop) = (folders.clone(), open.clone(), cancel.clone());
            let likeness = background(move || compare_contents(&own[0], &own[1], &pairs, &stop)).await;
            if cancel.is_set() {
                return;
            }
            let mut line_ends = 0;
            for ((a, b), like) in open.into_iter().zip(likeness) {
                let state = match like {
                    Likeness::Same => continue,
                    Likeness::LineEnds => Compared::LineEnds,
                    Likeness::Different => Compared::Different,
                };
                found.different += usize::from(like == Likeness::Different);
                line_ends += usize::from(like == Likeness::LineEnds);
                folders[0].items[a as usize].set_compared(state);
                folders[1].items[b as usize].set_compared(state);
            }
            (0..2).for_each(|side| app.panel(side).list.refresh());
            if tells {
                app.tell_differences(&found, line_ends);
            }
        });
    }

    fn tell_differences(self: &Rc<Self>, d: &Differences, line_ends: usize) {
        let mut text = match d.folders {
            0 if d.is_none() => t("Both panels hold the same files.").to_string(),
            _ if d.is_none() => t("In what was checked there are no differences.").to_string(),
            _ => tf("Only left: {0} · only right: {1} (green) · different: {2} (blue is newer)", &[&d.only_left, &d.only_right, &d.different]),
        };
        if d.folders > 0 {
            text += &format!("\n{}", tf("The contents of common folders ({0}) were not compared. Synchronizing does that.", &[&d.folders]));
        }
        if d.by_time {
            text += &format!("\n{}", t("Only sizes and times were compared, not the contents."));
        }
        if line_ends > 0 {
            text += &format!("\n{}", tf("Same text with other line ends: {0}", &[&line_ends]));
        }
        self.toast(&text);
    }

    // ── Bookmarks and disks ──

    fn show_bookmarks(self: &Rc<Self>, side: usize) {
        let path = self.panel(side).path();
        let marked = store::is_bookmark(&path);
        let app = self.clone();
        let own = path.clone();
        let toggle = Choice::new(
            t(if marked { "Remove This Folder from Bookmarks" } else { "Bookmark This Folder" }),
            || false,
            move || {
                store::toggle_bookmark(&own);
                app.build_sidebar();
                (0..2).for_each(|side| app.show_head(side));
            },
        );
        let mut entries = vec![Entry::Choice(Choice { symbol: if marked { "minus" } else { "plus" }, ..toggle })];
        entries.extend(marked.then(|| self.rename_bookmark_entry(&path)));
        entries.push(Entry::Line);
        let labels = places::labels();
        for bookmark in store::bookmarks() {
            let app = self.clone();
            let title = bookmark_name(&labels, &bookmark);
            let note = places::letter_of(&labels, &bookmark).map(|l| gtk::Label::new(Some(&l.to_string())));
            entries.push(Entry::Choice(Choice { symbol: "bookmark", note, ..Choice::new(title, || false, move || app.visit(side, &bookmark)) }));
        }
        menu::popup(self, &self.panel(side).star, None, entries);
    }

    pub fn show_disks(self: &Rc<Self>, side: usize) {
        self.activate(side, true);
        let entries = self.sidebar.disk_choices(self, side);
        menu::popup(self, &self.panel(side).drive, None, entries);
    }
}
