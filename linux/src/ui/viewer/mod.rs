//! Shows a file large without opening its program, and goes on to the next one: photos, films and music one after
//! another, with their names, details and a list beside them. Also PDF, text, and what fills a folder.

mod acts;
mod bar;
mod details;
mod load;
mod mpris;
mod naming;
mod pages;
mod shelf;
mod thumbs;
mod zoom;

use super::editor::Editor;
use super::phone::look::is_fetched;
use super::player::Player;
use super::reader::{self, Reader};
use super::style::{background, blocking, spawn};
use super::{App, dialogs, label, memory};
use acts::Deed;
use bar::Bar;
pub use bar::turn_title;
use details::Facts;
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::album::{Album, is_media};
use margib_core::disks::is_near;
use margib_core::folder::{SharedFolder, kind_of};
use margib_core::names::{date_text_long, display_name, size_text};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use margib_core::{Cancel, place};
use mpris::Mpris;
use naming::Field;
pub use pages::file_picture;
use pages::has_look;
use shelf::Shelf;
use std::cell::{Cell, OnceCell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};
use thumbs::Thumbs;
use zoom::Zoom;

const COLUMN: i32 = 252;
/// A narrower window has no room for the column
const NARROW: i32 = 760;
const REST: Duration = Duration::from_millis(2500);

pub struct Viewer {
    app: Rc<App>,
    pub window: gtk::Window,
    content: gtk::Box,
    stage: gtk::Overlay,
    body: gtk::Box,
    /// The buttons of the player
    deck: gtk::Box,
    side: gtk::Box,
    tabs: [gtk::ToggleButton; 2],
    /// Above the list when it has only the selected files
    part: gtk::Box,
    part_text: gtk::Label,
    pages: gtk::Stack,
    details: gtk::ScrolledWindow,
    shelf: Rc<Shelf>,
    bar: Bar,
    field: Field,
    pub album: RefCell<Option<Album>>,
    /// The panel that it was opened from
    panel: Cell<usize>,
    /// The folder of the panel that was looked at last
    seen: RefCell<Option<SharedFolder>>,
    shown: RefCell<Rc<Shown>>,
    /// How many times the next file was asked for
    turned: Cell<u32>,
    /// The number of the last message
    said: Cell<u32>,
    /// Large pictures that are ready: this one and those beside it
    ready: RefCell<Vec<(u32, Ready)>>,
    /// What was done here, by its number in the history
    deeds: RefCell<Vec<(u64, Deed)>>,
    wants_list: Cell<bool>,
    wants_details: Cell<bool>,
    is_narrow: Cell<bool>,
    /// The mouse, or what counts as such, for the bar in full screen
    moved: Cell<Instant>,
    keys_of_media: RefCell<Option<Mpris>>,
    may_close: Cell<bool>,
}

/// What belongs to one file. Work that began for it ends when the next one comes.
pub struct Shown {
    path: RefCell<PathBuf>,
    kind: Option<Kind>,
    /// Which arrows are free for the next file
    arrows: Cell<Arrows>,
    /// How many times it was asked what the file is; only the last answer counts
    described: Cell<u32>,
    line: RefCell<String>,
    facts: RefCell<Option<Facts>>,
    picture: OnceCell<Zoom>,
    editor: OnceCell<Rc<Editor>>,
    player: OnceCell<Rc<Player>>,
    reader: OnceCell<Rc<Reader>>,
    /// The pages are on the screen and take keys
    is_read: Cell<bool>,
    early: RefCell<Vec<(gdk::Key, gdk::ModifierType)>>,
    /// Something is on the screen
    is_filled: Cell<bool>,
    /// The file was not there when it was opened
    is_missing: Cell<bool>,
    closed: Cancel,
    /// Where to go in the text when it is there: the line, the signs before the place, its length
    place: Cell<Option<(u32, usize, usize)>>,
}

#[derive(Clone)]
struct Ready {
    picture: gdk::Texture,
    size: (i32, i32),
}

#[derive(Clone, Copy, PartialEq, Default)]
enum Arrows {
    #[default]
    None,
    /// Up and down move the page
    Sides,
    All,
}

/// The bar of the window has a title of its own.
pub fn set_title(window: &gtk::Window, title: &str) {
    window.set_title(Some(title));
    let bar = window.titlebar().and_then(|h| h.first_child()).and_downcast::<gtk::CenterBox>();
    if let Some(label) = bar.and_then(|b| b.center_widget()).and_downcast::<gtk::Label>() {
        label.set_text(title);
    }
}

impl App {
    /// Opens the file for reading or, when asked, for editing. The window that only shows a file is used for one at a time.
    pub fn view_file(self: &Rc<Self>, path: &Path, edit: bool) {
        self.view_in(path, edit, None);
    }

    /// `album` are the files to go through.
    pub fn view_in(self: &Rc<Self>, path: &Path, edit: bool, album: Option<Album>) {
        // A question holds back all the windows that were open before it
        let is_held = dialogs::asking().is_some_and(|q| !self.viewers.borrow().iter().any(|v| v.window == q));
        if is_held {
            return Viewer::open(self, path, edit, album);
        }
        let open = self.viewers.borrow().iter().find(|v| *v.shown().path.borrow() == path).cloned();
        if let Some(viewer) = open {
            if edit && let Some(editor) = viewer.shown().editor.get().filter(|e| !e.is_editing()) {
                editor.set_editing(true);
            }
            return viewer.come();
        }
        let free = self.viewers.borrow().iter().find(|v| !v.shown().editor.get().is_some_and(|e| e.is_editing())).cloned();
        let Some(viewer) = free else { return Viewer::open(self, path, edit, album) };
        let path = path.to_path_buf();
        viewer.come();
        viewer.when_named(move |v| {
            v.set_album(album);
            v.start(&path, edit, Duration::ZERO, true);
        });
    }

    /// Shows a text at a line, with a place in it marked: the line, how many signs are before the place, its length.
    pub fn view_at(self: &Rc<Self>, path: &Path, place: Option<(u32, usize, usize)>, album: Option<Album>) {
        self.view_in(path, false, album);
        if let Some(viewer) = self.viewers.borrow().iter().find(|v| *v.shown().path.borrow() == path) {
            let shown = viewer.shown();
            shown.place.set(place);
            shown.go_to_place();
        }
    }

    /// Space, F3 and F4 on the list.
    pub fn view_selected(self: &Rc<Self>, edit: bool) {
        let list = self.list();
        let folder = list.folder();
        let n = list.current().filter(|i| !folder.items[*i as usize].is_parent);
        let Some(n) = n.filter(|i| !(edit && folder.items[*i as usize].is_folder)) else { return self.toast(t("Select a file or folder first.")) };
        let item = &folder.items[n as usize];
        let path = folder.path_of(item);
        let album = (!item.is_folder).then(|| Album::new(folder.clone(), &list.rows(), &list.selected(), n));
        if let Some(here) = self.same_here(&path).filter(|_| edit) {
            return self.view_file(&here, true);
        }
        if path.is_absolute() {
            return self.view_in(&path, edit, album);
        }
        if item.is_folder {
            return self.count_sizes();
        }
        let app = self.clone();
        spawn(async move {
            if let Some(path) = app.local_file(&folder, n, true).await {
                app.view_in(&path, edit, album);
            }
        });
    }

    /// A panel shows other files: the previews that were opened from it learn about it.
    pub fn tell_viewers(self: &Rc<Self>, side: usize) {
        let viewers = self.viewers.borrow().clone();
        for viewer in viewers.iter().filter(|v| v.panel.get() == side) {
            viewer.follow_panel();
        }
    }
}

impl Arrows {
    fn has(self, key: gdk::Key) -> bool {
        self == Arrows::All || self == Arrows::Sides && matches!(key, gdk::Key::Left | gdk::Key::Right)
    }
}

impl Shown {
    fn new(path: &Path, kind: Option<Kind>) -> Rc<Shown> {
        Rc::new(Shown {
            path: RefCell::new(path.to_path_buf()),
            kind,
            arrows: Cell::default(),
            described: Cell::default(),
            line: RefCell::default(),
            facts: RefCell::default(),
            picture: OnceCell::new(),
            editor: OnceCell::new(),
            player: OnceCell::new(),
            reader: OnceCell::new(),
            is_read: Cell::default(),
            early: RefCell::default(),
            is_filled: Cell::default(),
            is_missing: Cell::default(),
            closed: Cancel::default(),
            place: Cell::default(),
        })
    }

    fn path(&self) -> PathBuf {
        self.path.borrow().clone()
    }

    /// As soon as the text is there.
    fn go_to_place(&self) {
        if let Some(editor) = self.editor.get()
            && let Some((line, column, length)) = self.place.take()
        {
            editor.show_found(line, column, length);
        }
    }

    fn leave(&self) {
        self.closed.cancel();
        if let Some(player) = self.player.get() {
            player.close();
        }
        if let Some(reader) = self.reader.get() {
            reader.leave();
        }
        memory::tidy_soon();
    }
}

impl Viewer {
    fn open(app: &Rc<App>, path: &Path, edit: bool, album: Option<Album>) {
        let screen = app.screen();
        let is_music = !edit && kind_of(path) == Kind::Audio;
        let (wide, high) = if is_music { (900, 460) } else { (980, 700) };
        let (window, content) = dialogs::frame(&app.window, &display_name(path), wide.min(screen.width() - 60));
        window.set_default_height(high.min(screen.height() - 90));
        window.set_resizable(true);
        dialogs::stand_alone(&window);
        window.set_application(app.window.application().as_ref());
        window.set_size_request(480, 260);
        window.add_css_class("viewer");
        content.set_spacing(0);
        let tab = |title: &str| gtk::ToggleButton::builder().label(title).css_classes(["segment"]).hexpand(true).focus_on_click(false).build();
        let viewer = Rc::new_cyclic(|own: &Weak<Viewer>| Viewer {
            app: app.clone(),
            window,
            content,
            stage: gtk::Overlay::builder().hexpand(true).vexpand(true).build(),
            body: gtk::Box::builder().orientation(gtk::Orientation::Vertical).vexpand(true).build(),
            deck: gtk::Box::builder().orientation(gtk::Orientation::Vertical).build(),
            side: gtk::Box::builder().orientation(gtk::Orientation::Vertical).width_request(COLUMN).hexpand(false).hexpand_set(true).css_classes(["column"]).visible(false).build(),
            tabs: [tab(t("Files")), tab(t("Details"))],
            part: gtk::Box::builder().spacing(8).css_classes(["columnpart"]).visible(false).build(),
            part_text: label("", "status"),
            pages: gtk::Stack::builder().vexpand(true).build(),
            details: gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build(),
            shelf: Shelf::new(own.clone()),
            bar: Bar::new(),
            field: Field::new(),
            album: RefCell::default(),
            panel: Cell::new(app.active()),
            seen: RefCell::default(),
            shown: RefCell::new(Shown::new(Path::new(""), None)),
            turned: Cell::default(),
            said: Cell::default(),
            ready: RefCell::default(),
            deeds: RefCell::default(),
            wants_list: Cell::default(),
            wants_details: Cell::default(),
            is_narrow: Cell::default(),
            moved: Cell::new(Instant::now()),
            keys_of_media: RefCell::default(),
            may_close: Cell::default(),
        });
        viewer.build();
        viewer.set_album(album);
        viewer.start(path, edit, Duration::ZERO, true);
        app.viewers.borrow_mut().push(viewer.clone());
        viewer.come();
    }

    fn come(self: &Rc<Self>) {
        self.app.coming.replace(Some((Rc::downgrade(self), Instant::now())));
        self.window.present();
    }

    fn build(self: &Rc<Self>) {
        self.stage.set_child(Some(&self.body));
        let segments = gtk::Box::builder().css_classes(["segments"]).homogeneous(true).build();
        self.tabs[1].set_group(Some(&self.tabs[0]));
        self.tabs[0].set_active(true);
        self.tabs.iter().for_each(|tab| segments.append(tab));
        let all = gtk::Button::builder().label(t("Show All")).css_classes(["link"]).focus_on_click(false).build();
        self.part_text.set_hexpand(true);
        self.part.append(&self.part_text);
        self.part.append(&all);
        self.pages.add_named(&self.shelf.root, Some("files"));
        self.pages.add_named(&self.details, Some("details"));
        self.side.append(&segments);
        self.side.append(&self.part);
        self.side.append(&self.pages);
        let row = gtk::Box::builder().vexpand(true).build();
        row.append(&self.stage);
        row.append(&self.side);
        self.bar.root.append(&self.field.root);
        self.content.append(&row);
        self.content.append(&self.deck);
        self.content.append(&self.bar.root);

        self.on(&all, |v| v.show_all());
        self.on(&self.bar.previous, |v| v.turn(false));
        self.on(&self.bar.next, |v| v.turn(true));
        self.on(&self.bar.name, |v| v.start_naming());
        self.on(&self.bar.trash, |v| v.delete());
        self.on(&self.bar.to_panel, |v| v.transfer(true));
        self.on(&self.bar.undo, |v| v.undo(margib_core::history::Direction::Undo));
        self.on(&self.bar.share, |v| v.share());
        self.on(&self.bar.more, |v| v.show_more());
        self.on(&self.bar.open, |v| v.app.open_file(&v.shown().path()));
        self.on(&self.bar.reveal, |v| v.app.reveal_path(&v.shown().path()));
        self.on(&self.bar.edit, |v| v.edit_text());
        self.on(&self.field.save, |v| v.save_name(|_| {}));
        self.on(&self.field.save_next, |v| v.name_next(true));
        self.on(&self.field.cancel, |v| v.close_field());
        self.on(&self.field.free, |v| {
            v.field.entry.set_text(&v.field.offer.borrow().clone());
            v.save_name(|_| {});
        });
        let own = Rc::downgrade(self);
        self.bar.list.connect_clicked(move |_| {
            if let Some(viewer) = own.upgrade() {
                viewer.toggle_list();
            }
        });
        for (n, tab) in self.tabs.iter().enumerate() {
            let own = Rc::downgrade(self);
            tab.connect_clicked(move |_| {
                if let Some(viewer) = own.upgrade() {
                    viewer.wants_details.set(n == 1);
                    viewer.show_side();
                }
            });
        }
        self.watch();
    }

    fn on(self: &Rc<Self>, button: &gtk::Button, act: fn(&Rc<Self>)) {
        let own = Rc::downgrade(self);
        button.connect_clicked(move |_| {
            if let Some(viewer) = own.upgrade() {
                act(&viewer);
            }
        });
    }

    fn shown(&self) -> Rc<Shown> {
        self.shown.borrow().clone()
    }

    pub fn player(&self) -> Option<Rc<Player>> {
        self.shown().player.get().cloned()
    }

    /// The kind of the files that are gone through.
    fn kind(&self) -> Option<Kind> {
        self.album.borrow().as_ref().and_then(|a| a.kind)
    }

    pub fn is_changed(&self) -> bool {
        self.shown().editor.get().is_some_and(|e| e.is_changed())
    }

    pub fn set_look(&self) {
        if let Some(editor) = self.shown().editor.get() {
            editor.set_look();
        }
    }

    // ── From file to file ──

    fn set_album(self: &Rc<Self>, album: Option<Album>) {
        self.panel.set(self.app.active());
        self.seen.replace(album.as_ref().map(|a| a.folder.clone()));
        let is_quick = album.as_ref().is_some_and(|a| a.folder.place.is_none() && is_near(&a.folder.path));
        let own = Rc::downgrade(self);
        let ready = move |id| {
            if let Some(viewer) = own.upgrade() {
                viewer.shelf.refresh_one(id);
            }
        };
        self.shelf.thumbs.replace(Thumbs::new(is_quick, ready));
        self.ready.take();
        self.wants_list.set(album.as_ref().and_then(|a| a.kind).is_some_and(|k| self.app.settings.borrow().flag(list_key(k), true)));
        let place = album.as_ref().map_or((0, 0), |a| if a.kind.is_some() { (a.len(), a.now()) } else { (0, 0) });
        self.album.replace(album);
        self.shelf.set(place.0, place.1);
        self.show_side();
    }

    pub fn can_turn(&self, forward: bool) -> bool {
        self.album.borrow().as_ref().is_some_and(|a| a.beside(forward).is_some())
    }

    /// The file after or before this one. There is nothing after the end.
    pub fn turn(self: &Rc<Self>, forward: bool) {
        let next = self.album.borrow().as_ref().and_then(|a| a.beside(forward));
        if let Some(next) = next {
            self.go(next);
        }
    }

    /// Only the names change with a key that is held; the file opens when it rests.
    pub fn go(self: &Rc<Self>, n: usize) {
        if self.is_changed() {
            return;
        }
        self.when_named(move |own| {
            if own.album.borrow_mut().as_mut().map(|a| a.go(n)).is_some() {
                own.show_current();
            }
        });
    }

    /// Opens the file on which the album stands.
    fn show_current(self: &Rc<Self>) {
        let Some((path, id, is_gone)) = self.album.borrow().as_ref().and_then(|a| a.current()).map(|e| (e.path.clone(), e.id, e.is_gone)) else { return };
        let is_ready = self.ready.borrow().iter().any(|r| r.0 == id);
        let rest = match kind_of(&path) {
            _ if is_ready || is_gone => 0,
            Kind::Video | Kind::Audio => 250,
            _ => 80,
        };
        self.start(&path, false, Duration::from_millis(rest), false);
        self.point_panel();
    }

    /// Shows a file after a while, unless another one comes first.
    fn start(self: &Rc<Self>, path: &Path, edit: bool, rest: Duration, is_asked: bool) {
        self.turned.set(self.turned.get() + 1);
        let kind = Some(kind_of(path)).filter(|k| is_media(*k) && !edit);
        let shown = Shown::new(path, kind);
        self.shown.replace(shown.clone()).leave();
        set_title(&self.window, &display_name(path));
        self.close_field();
        self.show_bar();
        self.set_line(&shown, "");
        self.show_facts(&shown);
        if !matches!(kind, Some(Kind::Video | Kind::Audio)) {
            self.clear_deck();
        }
        if self.window.is_fullscreen() && kind.is_none() {
            self.window.unfullscreen();
        }
        self.show_side();
        self.show_controls();
        self.show_thumb(&shown);
        let own = Rc::downgrade(self);
        let waits = shown.clone();
        glib::timeout_add_local_once(rest + Duration::from_millis(400), move || {
            if let Some(viewer) = own.upgrade().filter(|_| !waits.closed.is_set() && !waits.is_filled.get()) {
                viewer.set_body(&waits, &gtk::Label::builder().label(t("Opening…")).css_classes(["note"]).build());
                waits.is_filled.set(false);
            }
        });
        let own = self.clone();
        spawn(async move {
            if !rest.is_zero() {
                glib::timeout_future(rest).await;
            }
            if !shown.closed.is_set() {
                own.load(&shown, edit, is_asked).await;
            }
        });
    }

    /// The cursor of the panel follows, and the selection stays as it is.
    fn point_panel(&self) {
        let album = self.album.borrow();
        let Some((album, entry)) = album.as_ref().and_then(|a| Some((a, a.current()?))) else { return };
        let list = &self.app.panel(self.panel.get()).list;
        let folder = list.folder();
        if folder.path != album.folder.path || folder.is_list != album.folder.is_list {
            return;
        }
        match album.name_of(&entry.path).filter(|_| folder.place.is_none()) {
            Some(name) => list.point_to(|f, i| f.raw_name(i) == name),
            None => list.point_to(|f, i| f.path_of(i) == entry.path),
        }
    }

    fn follow_panel(self: &Rc<Self>) {
        let list = &self.app.panel(self.panel.get()).list;
        let folder = list.folder();
        if self.seen.borrow().as_ref().is_some_and(|s| std::sync::Arc::ptr_eq(s, &folder)) {
            return;
        }
        let is_gone = || self.album.borrow().as_ref().is_some_and(|a| a.current().is_some_and(|e| e.is_gone));
        let was_gone = is_gone();
        let is_new = self.album.borrow_mut().as_mut().is_some_and(|a| a.update(&folder, &list.rows()));
        self.seen.replace(Some(folder));
        if !is_new {
            return;
        }
        let (count, now) = self.album.borrow().as_ref().map_or((0, 0), |a| (a.len(), a.now()));
        if self.kind().is_some() {
            self.shelf.set(count, now);
        }
        self.show_side();
        self.show_place();
        if was_gone == is_gone() || self.shown().closed.is_set() {
            return;
        }
        // The list can be a moment old: what is on the screen stays when the file is there
        let (own, shown) = (self.clone(), self.shown());
        spawn(async move {
            let path = shown.path();
            let is_there = place::of(&path).is_none() && background(move || margib_core::names::exists(&path)).await;
            if !shown.closed.is_set() && is_there == shown.is_missing.get() {
                own.show_current();
            }
        });
    }

    fn show_all(self: &Rc<Self>) {
        let place = self.album.borrow_mut().as_mut().map(|a| {
            a.show_all();
            (a.len(), a.now())
        });
        if let Some((count, now)) = place {
            self.shelf.set(count, now);
            self.show_side();
            self.show_place();
        }
    }

    // ── The column ──

    fn show_side(self: &Rc<Self>) {
        let (count, part) = self.album.borrow().as_ref().filter(|a| a.kind.is_some()).map_or((0, false), |a| (a.len(), a.is_part()));
        let kind = self.shown().kind;
        let has_list = count > 1 || part;
        let is_on = kind.is_some() && !self.window.is_fullscreen() && !self.is_narrow.get() && (self.wants_details.get() || has_list && self.wants_list.get());
        let is_details = self.wants_details.get() || !has_list;
        self.tabs[usize::from(is_details)].set_active(true);
        self.tabs[0].set_sensitive(has_list);
        self.pages.set_visible_child_name(if is_details { "details" } else { "files" });
        self.part.set_visible(part && !is_details);
        self.part_text.set_text(&tf("Selected: {0}", &[&count]));
        self.bar.list.set_visible(kind.is_some() && has_list);
        self.bar.list.set_active(is_on && !is_details);
        let was = self.side.is_visible();
        self.side.set_visible(is_on);
        if is_on && !is_details && (!was || !self.shelf.view.is_mapped()) {
            let own = self.clone();
            glib::idle_add_local_once(move || {
                let now = own.album.borrow().as_ref().map(|a| a.now());
                now.into_iter().for_each(|n| own.shelf.show(n));
            });
        }
        if is_on && is_details {
            self.fill_details();
        }
    }

    fn make_room(&self) {
        if self.is_narrow.get() && !self.window.is_maximized() && !self.window.is_fullscreen() {
            let height = self.window.height();
            self.window.set_default_size(980.min(self.app.screen().width() - 60), height);
        }
    }

    /// In a narrow window the button gives its place to the name, and stands in the menu.
    fn show_share(&self) {
        self.bar.share.set_visible(!self.is_narrow.get() || self.shown().kind.is_none());
    }

    fn toggle_list(self: &Rc<Self>) {
        let Some(kind) = self.kind().filter(|_| self.shown().kind.is_some()) else { return self.show_side() };
        let is_on = self.side.is_visible() && !self.wants_details.get();
        self.wants_list.set(!is_on);
        self.wants_details.set(false);
        self.app.settings.borrow_mut().set_flag(list_key(kind), !is_on);
        self.app.save_soon();
        if !is_on {
            self.make_room();
        }
        self.show_side();
    }

    fn toggle_details(self: &Rc<Self>) {
        let is_on = self.side.is_visible() && self.wants_details.get();
        self.wants_details.set(!is_on);
        if !is_on {
            self.make_room();
        }
        self.show_side();
    }

    fn fill_details(&self) {
        let shown = self.shown();
        let facts = shown.facts.borrow();
        match &*facts {
            Some(facts) => self.details.set_child(Some(&details::column(&self.app, facts))),
            None => self.details.set_child(None::<&gtk::Widget>),
        }
    }

    // ── The bar ──

    fn show_bar(self: &Rc<Self>) {
        let shown = self.shown();
        let path = shown.path();
        let may_change = path.is_absolute() && !is_fetched(&path) && place::of(&path).is_none();
        self.bar.show_kind(shown.kind.is_some(), may_change, has_look(&path), is_fetched(&path));
        self.show_share();
        self.bar.show_name(&display_name(&path));
        self.show_target();
        self.show_place();
    }

    /// Where the file stands among the others, in the bar, the player and the list.
    fn show_place(self: &Rc<Self>) {
        let shown = self.shown();
        let (at, of) = self.album.borrow().as_ref().map_or((1, 1), |a| (a.now() + 1, a.len()));
        // The player has the same buttons
        let has_player = self.deck.first_child().is_some() && !shown.player.get().is_some_and(|p| p.is_failed());
        self.bar.show_place(shown.kind.filter(|_| self.kind().is_some()), at, of, !has_player);
        if let Some(player) = shown.player.get() {
            player.show_turns(self.can_turn(false), self.can_turn(true));
        }
        if self.kind().is_some() {
            self.shelf.show(at - 1);
        }
        if let Some(keys) = &*self.keys_of_media.borrow() {
            keys.tell(self);
        }
    }

    /// The line with sizes. A message in its place goes first.
    fn set_line(&self, shown: &Shown, line: &str) {
        shown.line.replace(line.to_string());
        if !self.bar.facts.has_css_class("told") {
            self.bar.facts.set_text(line);
        }
    }

    fn show_facts(self: &Rc<Self>, shown: &Rc<Shown>) {
        if let Some(facts) = &*shown.facts.borrow() {
            self.set_line(shown, &facts.line);
            self.show_ideas(shown);
        }
        if self.side.is_visible() && self.wants_details.get() {
            self.fill_details();
        }
    }

    /// Size and time below the file; again after it was saved.
    pub fn describe(self: &Rc<Self>, more: &str) {
        let shown = self.shown();
        let number = shown.described.get() + 1;
        if shown.kind.is_some() || more.is_empty() && number > 1 && shown.editor.get().is_none() {
            return;
        }
        shown.described.set(number);
        let (own, path, more) = (self.clone(), shown.path(), more.to_string());
        spawn(async move {
            let Ok(file) = background(move || path.metadata()).await else { return };
            if shown.described.get() != number || shown.closed.is_set() {
                return;
            }
            use std::os::unix::fs::MetadataExt;
            let size = if file.is_dir() { String::new() } else { size_text(file.len() as i64) };
            let parts = [size, more, date_text_long(file.mtime())];
            own.set_line(&shown, &parts.into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join("   •   "));
        });
    }

    /// A message in the place of the line with sizes.
    fn say(self: &Rc<Self>, text: &str) {
        self.say_done(text, false);
    }

    fn say_done(self: &Rc<Self>, text: &str, can_undo: bool) {
        let number = self.said.get() + 1;
        self.said.set(number);
        self.bar.facts.set_text(text);
        self.bar.facts.add_css_class("told");
        self.bar.undo.set_visible(can_undo);
        self.show_lower_bar();
        self.show_controls();
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(Duration::from_secs(6), move || {
            if let Some(viewer) = own.upgrade().filter(|v| v.said.get() == number) {
                viewer.bar.facts.remove_css_class("told");
                viewer.bar.undo.set_visible(false);
                viewer.bar.facts.set_text(&viewer.shown().line.borrow());
                viewer.show_lower_bar();
            }
        });
    }

    /// A reader has bars of its own. This one comes for a new name and for messages.
    fn show_lower_bar(&self) {
        let shown = self.shown();
        // While a book opens, too; the arrows are free only when it cannot be read
        let is_read = matches!(shown.kind, Some(Kind::Book | Kind::Pdf)) && shown.arrows.get() == Arrows::None;
        let is_covered = is_read && !self.field.is_open() && !self.bar.facts.has_css_class("told");
        let is_full = self.window.is_fullscreen() && self.player().is_some();
        self.bar.root.set_visible(!is_covered && !is_full);
    }

    /// An open book takes the whole window, until the list is asked for.
    pub fn make_way(self: &Rc<Self>, is_open_book: bool) {
        let wants = self.kind().is_some_and(|k| self.app.settings.borrow().flag(list_key(k), true));
        self.wants_list.set(wants && !is_open_book);
        self.show_side();
    }

    pub fn open_outside(&self) {
        self.app.open_file(&self.shown().path());
    }

    // ── Full screen ──

    fn set_full(&self, on: bool) {
        if on { self.window.fullscreen() } else { self.window.unfullscreen() }
    }

    fn show_full(self: &Rc<Self>) {
        let on = self.window.is_fullscreen();
        let is_on_picture = self.bar.root.parent().as_ref() == Some(self.stage.upcast_ref());
        let player = self.player();
        if on && player.is_none() && !is_on_picture {
            self.content.remove(&self.bar.root);
            self.bar.root.set_valign(gtk::Align::End);
            self.stage.add_overlay(&self.bar.root);
        } else if is_on_picture && (!on || player.is_some()) {
            self.stage.remove_overlay(&self.bar.root);
            self.bar.root.set_valign(gtk::Align::Fill);
            self.content.append(&self.bar.root);
        }
        self.show_lower_bar();
        self.deck.set_visible(!on);
        if let Some(player) = player {
            player.show_full(on);
        }
        if let Some(reader) = self.shown().reader.get() {
            reader.show_full(on);
        }
        self.show_side();
        self.show_controls();
    }

    /// On a photo that fills the screen the bar shows itself when the mouse moves, and leaves when it rests.
    fn show_controls(self: &Rc<Self>) {
        self.moved.set(Instant::now());
        if !self.window.is_fullscreen() || self.shown().player.get().is_some() {
            return;
        }
        if let Some(reader) = self.shown().reader.get() {
            return reader.wake();
        }
        self.bar.root.set_visible(true);
        self.stage.set_cursor(None);
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(REST + Duration::from_millis(50), move || {
            let Some(viewer) = own.upgrade() else { return };
            let is_used = viewer.field.is_open() || viewer.has_menu();
            if viewer.window.is_fullscreen() && viewer.player().is_none() && viewer.moved.get().elapsed() >= REST && !is_used {
                viewer.bar.root.set_visible(false);
                viewer.stage.set_cursor_from_name(Some("none"));
            }
        });
    }

    fn has_menu(&self) -> bool {
        gtk::prelude::GtkWindowExt::focus(&self.window).and_then(|f| f.ancestor(gtk::Popover::static_type())).is_some_and(|p| p.is_visible())
    }

    // ── Keys and the mouse ──

    fn watch(self: &Rc<Self>) {
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, code, state| {
            let Some(viewer) = own.upgrade() else { return glib::Propagation::Proceed };
            if viewer.key(super::commands::plain_key(key, code), state) { glib::Propagation::Stop } else { glib::Propagation::Proceed }
        });
        // The window hears of the end of a key wherever the keyboard is. In another window nobody does, so it ends there too.
        let let_go = |viewer: &Weak<Self>| viewer.upgrade().iter().filter_map(|v| v.shown().reader.get().cloned()).for_each(|r| r.let_go());
        let own = Rc::downgrade(self);
        keys.connect_key_released(move |_, _, _, _| let_go(&own));
        self.window.add_controller(keys);
        let own = Rc::downgrade(self);
        self.window.connect_is_active_notify(move |_| let_go(&own));
        let own = Rc::downgrade(self);
        self.window.connect_close_request(move |_| own.upgrade().map_or(glib::Propagation::Proceed, |viewer| viewer.close()));
        let own = Rc::downgrade(self);
        self.window.connect_fullscreened_notify(move |_| {
            if let Some(viewer) = own.upgrade() {
                viewer.show_full();
            }
        });
        let click = gtk::GestureClick::builder().button(0).propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(self);
        click.connect_pressed(move |click, _, _, _| {
            let Some(viewer) = own.upgrade() else { return };
            // The buttons "back" and "forward" on the side of a mouse
            match click.current_button() {
                8 => viewer.turn(false),
                9 => viewer.turn(true),
                _ => return,
            }
            click.set_state(gtk::EventSequenceState::Claimed);
        });
        self.content.add_controller(click);
        let motion = gtk::EventControllerMotion::new();
        let (own, last) = (Rc::downgrade(self), Cell::new((0.0, 0.0)));
        motion.connect_motion(move |_, x, y| {
            // A change of the layout is reported as a movement too
            if last.replace((x, y)) != (x, y)
                && let Some(viewer) = own.upgrade()
            {
                viewer.show_controls();
            }
        });
        self.stage.add_controller(motion);
        // Nothing else tells the width of the window
        let ruler = gtk::DrawingArea::builder().height_request(0).hexpand(true).can_target(false).build();
        let own = Rc::downgrade(self);
        ruler.connect_resize(move |_, width, _| {
            let own = own.clone();
            glib::idle_add_local_once(move || {
                if let Some(viewer) = own.upgrade().filter(|v| v.is_narrow.replace(width < NARROW) != (width < NARROW)) {
                    viewer.field.set_narrow(width < NARROW);
                    viewer.show_share();
                    viewer.show_side();
                }
            });
        });
        self.content.prepend(&ruler);
    }

    pub fn key(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) -> bool {
        use gdk::{Key, ModifierType as Mods};
        let mods = state & (Mods::CONTROL_MASK | Mods::SHIFT_MASK | Mods::ALT_MASK | Mods::SUPER_MASK);
        if self.field.is_open() {
            return self.key_of_field(key, mods);
        }
        let shown = self.shown();
        let editor = shown.editor.get();
        if editor.is_some_and(|e| e.key(key, state)) {
            return true;
        }
        let focus = gtk::prelude::GtkWindowExt::focus(&self.window);
        let is_in = |widget: &gtk::Widget| focus.as_ref().is_some_and(|f| f == widget || f.is_ancestor(widget));
        // The list goes from file to file with its own keys
        if mods.is_empty() && is_in(self.shelf.view.upcast_ref()) && matches!(key, Key::Up | Key::Down | Key::Page_Up | Key::Page_Down | Key::Home | Key::End) {
            return false;
        }
        if self.has_menu() {
            return false;
        }
        if shown.player.get().is_some_and(|p| p.key(key, state)) {
            return true;
        }
        // Keys pressed while the pages open wait for them, otherwise a correction of a page number could delete the file
        let is_there = if shown.reader.get().is_some() { shown.is_read.get() } else { shown.is_filled.get() };
        if matches!(shown.kind, Some(Kind::Book | Kind::Pdf)) && !is_there && key != Key::Escape {
            let mut early = shown.early.borrow_mut();
            if !early.is_empty() || !matches!(key, Key::space | Key::F3 | Key::n | Key::b | Key::w) {
                early.push((key, state));
                return true;
            }
        }
        if let Some(reader) = shown.reader.get() {
            if reader.is_typing() {
                if key == Key::Escape {
                    reader.focus();
                }
                return key == Key::Escape;
            }
            // The list goes up and down, so these arrows are free for the pages
            let is_beside = is_in(self.side.upcast_ref()) && !(mods.is_empty() && matches!(key, Key::Left | Key::Right));
            if !is_beside && reader.key(key, mods) {
                return true;
            }
            // Here it goes on reading, or presses a button
            if key == Key::space {
                return false;
            }
        }
        // A text of the details that is marked is copied by its own field
        let has_selection = focus.and_downcast_ref::<gtk::Label>().is_some_and(|l| l.selection_bounds().is_some());
        let plain = !state.intersects(Mods::CONTROL_MASK | Mods::ALT_MASK);
        if key == Key::Escape && self.window.is_fullscreen() {
            self.set_full(false);
            return true;
        }
        if let Some(forward) = self.turn_of(&shown, key, mods) {
            self.turn(forward);
            return true;
        }
        if shown.kind.is_some() && self.key_of_media(&shown, key, mods, focus.is_some_and(|f| f.is::<gtk::Button>())) {
            return true;
        }
        match key {
            Key::F4 if plain && has_look(&shown.path.borrow()) && !is_fetched(&shown.path.borrow()) && editor.is_none() => self.edit_text(),
            Key::c if mods == Mods::CONTROL_MASK && shown.kind.is_some() && !has_selection => self.copy(),
            Key::s if mods.is_empty() && !editor.is_some_and(|e| e.is_typing()) => self.share(),
            Key::s | Key::S if mods == Mods::CONTROL_MASK | Mods::SHIFT_MASK => self.share(),
            Key::Escape | Key::F3 => self.window.close(),
            Key::w if state.contains(Mods::CONTROL_MASK) => self.window.close(),
            Key::space if plain && !editor.is_some_and(|e| e.is_typing()) => self.window.close(),
            _ => return false,
        }
        true
    }

    /// Whether the key asks for the next (true) or the previous file.
    fn turn_of(&self, shown: &Shown, key: gdk::Key, mods: gdk::ModifierType) -> Option<bool> {
        use gdk::{Key, ModifierType as Mods};
        if self.album.borrow().is_none() || shown.editor.get().is_some_and(|e| e.is_typing()) {
            return None;
        }
        let (arrows, is_media) = (shown.arrows.get(), shown.kind.is_some());
        match key {
            Key::n if mods.is_empty() => Some(true),
            Key::b if mods.is_empty() => Some(false),
            Key::Right if mods == Mods::CONTROL_MASK => Some(true),
            Key::Left if mods == Mods::CONTROL_MASK => Some(false),
            Key::Right | Key::Down if mods.is_empty() && arrows.has(key) => Some(true),
            Key::Left | Key::Up if mods.is_empty() && arrows.has(key) => Some(false),
            Key::Page_Down if mods.is_empty() && (is_media || arrows == Arrows::All) => Some(true),
            Key::Page_Up if mods.is_empty() && (is_media || arrows == Arrows::All) => Some(false),
            _ => None,
        }
    }

    /// Keys of photos, films and music.
    fn key_of_media(self: &Rc<Self>, shown: &Shown, key: gdk::Key, mods: gdk::ModifierType, is_on_button: bool) -> bool {
        use gdk::{Key, ModifierType as Mods};
        use margib_core::history::Direction;
        let (control, shift) = (Mods::CONTROL_MASK, Mods::SHIFT_MASK);
        let is_photo = shown.kind == Some(Kind::Img);
        let fills_screen = is_photo || shown.reader.get().is_some();
        let picture = shown.picture.get();
        match (key, mods) {
            (Key::F2, m) if m.is_empty() => self.start_naming(),
            (Key::Return | Key::KP_Enter, m) if m.is_empty() && !is_on_button => self.start_naming(),
            (Key::l, m) if m.is_empty() => self.toggle_list(),
            (Key::i, m) if m == control => self.toggle_details(),
            (Key::z, m) if m == control => self.undo(Direction::Undo),
            (Key::z | Key::Z, m) if m == control | shift => self.undo(Direction::Redo),
            (Key::y, m) if m == control => self.undo(Direction::Redo),
            (Key::Delete | Key::F8, m) if m.is_empty() => self.delete(),
            (Key::F5, m) if m.is_empty() => self.transfer(false),
            (Key::F6, m) if m.is_empty() => self.transfer(true),
            (Key::Home | Key::End, m) if m.is_empty() && is_photo => {
                let last = self.album.borrow().as_ref().map_or(0, |a| a.len().saturating_sub(1));
                self.go(if key == Key::Home { 0 } else { last });
            }
            (Key::f, m) if m.is_empty() && fills_screen => self.set_full(!self.window.is_fullscreen()),
            (Key::r | Key::R, m) if (m - shift).is_empty() && is_photo => picture.into_iter().for_each(|p| p.turn(if m.is_empty() { 1 } else { -1 })),
            (Key::plus | Key::equal | Key::KP_Add, m) if (m - shift).is_empty() && is_photo => picture.into_iter().for_each(|p| p.larger()),
            (Key::minus | Key::KP_Subtract, m) if m.is_empty() && is_photo => picture.into_iter().for_each(|p| p.smaller()),
            (Key::_0 | Key::KP_0, m) if m.is_empty() && is_photo => picture.into_iter().for_each(|p| p.fit()),
            _ => return false,
        }
        true
    }

    fn close(self: &Rc<Self>) -> glib::Propagation {
        if self.may_close.get() {
            self.leave();
            return glib::Propagation::Proceed;
        }
        let own = self.clone();
        if let Some(editor) = self.shown().editor.get().filter(|e| e.is_changed()).cloned() {
            spawn(async move {
                if editor.may_close().await {
                    own.close_now();
                }
            });
            return glib::Propagation::Stop;
        }
        if self.field.is_open() && self.field.stem() != *self.field.old.borrow() {
            self.when_named(|own| own.close_now());
            return glib::Propagation::Stop;
        }
        self.leave();
        glib::Propagation::Proceed
    }

    fn close_now(&self) {
        self.may_close.set(true);
        self.window.close();
    }

    /// What it works on ends, and its place in the list of open windows.
    fn leave(self: &Rc<Self>) {
        self.shown().leave();
        self.keys_of_media.take();
        self.ready.take();
        self.app.viewers.borrow_mut().retain(|v| !Rc::ptr_eq(v, self));
        self.app.window.present();
    }

    fn set_body(&self, shown: &Shown, content: &impl IsA<gtk::Widget>) {
        while let Some(child) = self.body.first_child() {
            self.body.remove(&child);
        }
        // A book has the colors of its page around it, already while it opens
        if kind_of(&shown.path()) == Kind::Book {
            reader::set_room(&self.app);
            self.window.add_css_class("room");
        } else {
            self.window.remove_css_class("room");
        }
        content.set_vexpand(true);
        self.body.append(content);
        shown.is_filled.set(true);
        self.show_lower_bar();
    }

    fn clear_deck(&self) {
        while let Some(child) = self.deck.first_child() {
            self.deck.remove(&child);
        }
    }
}

/// Whether the list is shown is remembered for each kind.
fn list_key(kind: Kind) -> &'static str {
    match kind {
        Kind::Img => "photoList",
        Kind::Video => "filmList",
        Kind::Book | Kind::Pdf => "bookList",
        _ => "musicList",
    }
}
