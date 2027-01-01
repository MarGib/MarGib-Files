//! Opens the file that the preview stands on, whatever it is.

use super::super::addons;
use super::super::editor::{Editor, LARGEST};
use super::super::menu;
use super::super::pictures;
use super::super::player::Player;
use super::super::reader::{self, Reader, doc::Problem};
use super::super::set_name;
use super::super::table::{Column, Table};
use super::pages::{Contents, MOST_COLUMNS, ending, paper};
use super::*;
use margib_core::documents::{self, Rtf};
use margib_core::log::{self, Area};
use margib_core::names::{grouped, readable};
use margib_core::textfile;
use std::cell::Cell;
use std::sync::{Arc, Mutex};

/// A photo on a server that is larger waits for a click
const FAR_PHOTO: i64 = 20 << 20;

impl Viewer {
    /// The small picture from the list, until the large one is there.
    pub(super) fn show_thumb(self: &Rc<Self>, shown: &Rc<Shown>) {
        let Some(id) = self.album.borrow().as_ref().and_then(|a| a.current()).map(|e| e.id).filter(|_| matches!(shown.kind, Some(Kind::Img | Kind::Video | Kind::Audio))) else {
            return;
        };
        let Some(small) = self.shelf.thumbs.borrow().get(id).and_then(|t| t.picture) else { return };
        if self.ready.borrow().iter().any(|r| r.0 == id) {
            return;
        }
        // As large as the window lets it be
        let by = 6000 / small.width().max(small.height()).max(1);
        let picture = Zoom::new();
        picture.set_can_target(false);
        picture.show(&small, (small.width() * by, small.height() * by));
        self.set_body(shown, &picture);
        if shown.kind == Some(Kind::Video) {
            picture.set_css_classes(&["film"]);
        }
    }

    pub(super) async fn load(self: &Rc<Self>, shown: &Rc<Shown>, edit: bool, is_asked: bool) {
        // A file from a phone is fetched first
        let far = {
            let album = self.album.borrow();
            let entry = album.as_ref().and_then(|a| Some((a, a.current()?)));
            entry.filter(|(_, e)| e.path == *shown.path.borrow()).map(|(a, e)| (a.folder.clone(), e.item, e.size, e.is_gone))
        };
        let mut path = shown.path();
        if let Some((folder, item, size, is_gone)) = far {
            if is_gone && place::of(&path).is_some() {
                return self.show_missing(shown);
            }
            if let Some(item) = item.filter(|_| place::of(&path).is_some()) {
                let Some(local) = self.app.local_file(&folder, item, true).await else {
                    return if shown.closed.is_set() {
                    } else {
                        self.show_nothing(shown, t("There is no preview for this kind of file."))
                    };
                };
                if shown.closed.is_set() {
                    return;
                }
                path = local;
                shown.path.replace(path.clone());
                self.show_bar();
            }
            let is_large = size > FAR_PHOTO || matches!(shown.kind, Some(Kind::Video | Kind::Audio | Kind::Book | Kind::Pdf));
            if !is_asked && is_large && !is_near(&path) {
                return self.show_far(shown, size);
            }
        }
        let own = path.clone();
        let info = background(move || own.metadata().map(|m| (m.is_dir(), m.len()))).await;
        if shown.closed.is_set() {
            return;
        }
        match info {
            Ok((true, _)) => {
                self.describe("");
                self.show_folder(shown).await;
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => self.show_missing(shown),
            _ => {
                self.describe("");
                self.show_file(shown, edit).await;
            }
        }
    }

    /// On a server, where going past a file must not read all of it.
    fn show_far(self: &Rc<Self>, shown: &Rc<Shown>, size: i64) {
        self.clear_deck();
        let about = self.about(shown, &size_text(size));
        let button = gtk::Button::builder().label(t("Open")).css_classes(["primary"]).halign(gtk::Align::Center).focus_on_click(false).build();
        let (own, waits) = (Rc::downgrade(self), shown.clone());
        button.connect_clicked(move |_| {
            if let Some(viewer) = own.upgrade() {
                let waits = waits.clone();
                spawn(async move { viewer.load(&waits, false, true).await });
            }
        });
        about.append(&button);
        self.set_body(shown, &about);
        self.show_place();
    }

    pub(super) fn edit_text(self: &Rc<Self>) {
        let shown = self.shown();
        if shown.editor.get().is_some() {
            return;
        }
        // It is a text from now on, also when it was shown as a picture
        self.start(&shown.path(), true, Duration::ZERO, true);
    }

    async fn show_photo(self: &Rc<Self>, shown: &Rc<Shown>) -> bool {
        let id = self.album.borrow().as_ref().and_then(|a| a.current()).map_or(0, |e| e.id);
        let known = self.ready.borrow().iter().find(|r| r.0 == id && id > 0).map(|r| r.1.clone());
        let ready = match known {
            Some(ready) => ready,
            None => {
                let (path, largest) = (shown.path(), self.largest());
                let Some((picture, width, height)) = blocking(move || pictures::load(&path, largest)).await.ok().flatten() else { return false };
                Ready { picture, size: (width, height) }
            }
        };
        if shown.closed.is_set() {
            return true;
        }
        self.keep(id, ready.clone());
        shown.arrows.set(Arrows::All);
        let picture = Zoom::new();
        picture.set_focusable(true);
        picture.show(&ready.picture, ready.size);
        picture.update_property(&[gtk::accessible::Property::Label(&display_name(&shown.path.borrow()))]);
        let is_whole = Cell::new(false);
        let (own, waits) = (Rc::downgrade(self), Rc::downgrade(shown));
        picture.connect_needs_more(move || {
            let (Some(viewer), Some(shown)) = (own.upgrade(), waits.upgrade()) else { return };
            if !is_whole.replace(true) {
                spawn(async move { viewer.sharpen(&shown).await });
            }
        });
        let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
        let own = Rc::downgrade(self);
        click.connect_pressed(move |click, _, x, y| {
            if let (Some(viewer), Some(picture)) = (own.upgrade(), click.widget()) {
                viewer.show_menu(&picture, (x, y));
            }
        });
        picture.add_controller(click);
        self.set_body(shown, &picture);
        // The list keeps the keyboard, and so does the field for the next name
        if !self.field.is_open() && (!self.side.is_visible() || !self.shelf.view.has_focus()) {
            picture.grab_focus();
        }
        let _ = shown.picture.set(picture);
        let path = shown.path();
        let facts = background(move || details::of_photo(&path, Some(ready.size))).await;
        if !shown.closed.is_set() {
            shown.facts.replace(Some(facts));
            self.show_facts(shown);
            self.prepare_others(shown).await;
        }
        true
    }

    fn largest(&self) -> i32 {
        self.app.screen().width() * self.window.scale_factor()
    }

    /// At most three large pictures stay in memory: this one and those beside it.
    fn keep(&self, id: u32, picture: Ready) {
        if id == 0 {
            return;
        }
        let near = self.album.borrow().as_ref().map(near_ids).unwrap_or_default();
        let mut ready = self.ready.borrow_mut();
        ready.retain(|r| r.0 != id && near.contains(&r.0));
        if near.contains(&id) {
            ready.push((id, picture));
        }
    }

    /// Reads the photos beside this one while it is looked at.
    async fn prepare_others(self: &Rc<Self>, shown: &Rc<Shown>) {
        glib::timeout_future(Duration::from_millis(250)).await;
        for forward in [true, false] {
            let next = {
                let album = self.album.borrow();
                let entry = album.as_ref().filter(|a| a.folder.place.is_none()).and_then(|a| a.get(a.beside(forward)?));
                entry.filter(|e| !e.is_gone && e.size < 100 << 20 && is_near(&e.path)).map(|e| (e.id, e.path.clone()))
            };
            let Some((id, path)) = next else { continue };
            if shown.closed.is_set() || self.ready.borrow().iter().any(|r| r.0 == id) {
                continue;
            }
            let largest = self.largest();
            let read = blocking(move || pictures::load_aside(&path, largest)).await.ok().flatten();
            if let Some((picture, width, height)) = read {
                self.keep(id, Ready { picture, size: (width, height) });
            }
        }
    }

    /// All points of the photo, for a closer look.
    async fn sharpen(self: &Rc<Self>, shown: &Rc<Shown>) {
        let path = shown.path();
        let whole = background(move || pictures::whole(&path)).await;
        if let (Some(whole), Some(picture), false) = (whole, shown.picture.get(), shown.closed.is_set()) {
            picture.sharpen(&whole);
        }
    }

    pub(super) fn show_menu(self: &Rc<Self>, picture: &gtk::Widget, at: (f64, f64)) {
        menu::popup(&self.app, picture, Some(at), self.entries(true));
    }

    fn play(self: &Rc<Self>, shown: &Rc<Shown>, is_audio: bool) {
        self.clear_deck();
        let player = Player::new(&self.app, self, &shown.path.borrow(), is_audio, &self.deck);
        self.set_body(shown, &player.root);
        let _ = shown.player.set(player.clone());
        self.show_full();
        self.show_place();
        if self.window.is_fullscreen()
            && let Some((at, of)) = self.album.borrow().as_ref().map(|a| (a.now() + 1, a.len())).filter(|p| p.1 > 1)
        {
            player.say(&format!("{}   {}", display_name(&shown.path.borrow()), tf("{0} of {1}", &[&at, &of])));
        }
        if self.keys_of_media.borrow().is_none() {
            let own = self.clone();
            spawn(async move {
                let keys = Mpris::start(Rc::downgrade(&own)).await;
                // The window may be closed already
                if own.app.viewers.borrow().iter().any(|v| Rc::ptr_eq(v, &own)) {
                    own.keys_of_media.replace(keys);
                }
            });
        }
    }

    /// The player knows what is in the file.
    pub fn media_is_open(self: &Rc<Self>, player: &Rc<Player>) {
        let shown = self.shown();
        let Some(about) = shown.player.get().filter(|p| Rc::ptr_eq(p, player)).and_then(|p| p.about()) else { return };
        let (own, path, is_audio) = (self.clone(), shown.path(), shown.kind == Some(Kind::Audio));
        spawn(async move {
            let facts = background(move || details::of_media(&path, &about, is_audio)).await;
            if !shown.closed.is_set() {
                shown.facts.replace(Some(facts));
                own.show_facts(&shown);
            }
        });
    }

    /// It plays, waits, or has failed.
    pub fn media_has_changed(self: &Rc<Self>) {
        self.show_place();
    }

    /// After a track the next one, for those who want it.
    pub fn media_has_ended(self: &Rc<Self>) {
        if self.shown().kind == Some(Kind::Audio) && self.plays_on() && !self.field.is_open() {
            self.turn(true);
        }
    }

    async fn show_file(self: &Rc<Self>, shown: &Rc<Shown>, edit: bool) {
        let path = shown.path();
        let kind = kind_of(&path);
        match kind {
            Kind::Img if !edit => {
                if self.show_photo(shown).await || shown.closed.is_set() {
                    return;
                }
            }
            Kind::Video | Kind::Audio if !edit => return self.play(shown, kind == Kind::Audio),
            Kind::Book | Kind::Pdf => return self.read(shown).await,
            _ => {}
        }
        if shown.kind == Some(Kind::Img) && !has_look(&path) {
            let facts = background(move || details::of_photo(&path, None)).await;
            if !shown.closed.is_set() {
                shown.facts.replace(Some(facts));
                self.show_facts(shown);
                self.show_no_photo(shown);
            }
            return;
        }
        if has_look(&path) && !edit && self.show_document(shown).await {
            return;
        }
        let own = path.clone();
        let Ok(read) = blocking(move || textfile::read(&own, LARGEST, None)).await else { return };
        if shown.closed.is_set() {
            return;
        }
        match read {
            Ok(file) => {
                if file.is_cut {
                    self.describe(&tf("The first {0} are shown.", &[&size_text(LARGEST as i64)]));
                }
                let editor = Editor::new(&self.app, &self.window, &path, file);
                self.set_body(shown, &editor.root);
                editor.focus();
                if edit {
                    editor.set_editing(true);
                }
                let _ = shown.editor.set(editor);
                shown.go_to_place();
                // The editor has a button for that of its own
                self.bar.edit.set_visible(false);
            }
            Err(e) if !matches!(e, margib_core::Error::Text(_)) => {
                log::problem(Area::Preview, Some(&path), None, &e);
                self.show_nothing(shown, &e.to_string());
            }
            _ if edit => self.show_nothing(shown, t("This is not a text file.")),
            _ => self.show_nothing(shown, t("There is no preview for this kind of file.")),
        }
    }

    /// A book or a PDF file, on pages.
    async fn read(self: &Rc<Self>, shown: &Rc<Shown>) {
        let path = shown.path();
        let opened = reader::open(&self.app, path.clone(), &shown.closed).await;
        if shown.closed.is_set() {
            return;
        }
        let (doc, info, plan) = match opened {
            Ok(opened) => opened,
            Err(problem) => {
                let why = match &problem {
                    Problem::Password => tf("“{0}” is protected with a password.", &[&display_name(&path)]),
                    Problem::Pdf => t("The file may be damaged, or it may need another program.").into(),
                    Problem::Book(e) => e.to_string(),
                };
                log::error(Area::Preview, "app", &[("path", &readable(&path)), ("format", &ending(&path))]);
                return self.show_nothing(shown, &why);
            }
        };
        let (own, title, authors, pages) = (path.clone(), info.title.clone(), info.authors.clone(), plan.sizes.len());
        let (is_locked, waits, viewer) = (info.is_locked, shown.clone(), self.clone());
        spawn(async move {
            let facts = background(move || details::of_book(&own, &title, &authors, if is_locked { 0 } else { pages })).await;
            if !waits.closed.is_set() {
                waits.facts.replace(Some(facts));
                viewer.show_facts(&waits);
            }
        });
        if info.is_locked {
            let own = self.clone();
            let about = reader::locked(doc, info, self.window.scale_factor(), move || own.open_outside()).await;
            if !shown.closed.is_set() {
                shown.arrows.set(Arrows::All);
                self.set_body(shown, &about);
            }
            return;
        }
        let reader = Reader::new(&self.app, self, &display_name(&path), (doc, info, plan));
        self.bar.list.bind_property("visible", reader.list_button(), "visible").sync_create().build();
        self.bar.list.bind_property("active", reader.list_button(), "active").sync_create().build();
        let own = Rc::downgrade(self);
        reader.list_button().connect_clicked(move |_| own.upgrade().iter().for_each(|v| v.toggle_list()));
        let _ = shown.reader.set(reader.clone());
        self.set_body(shown, &reader.root);
        self.show_full();
        if !self.side.is_visible() || !self.shelf.view.has_focus() {
            reader.focus();
        }
        // What the early keys open has its place only after the first picture
        let (own, shown, is_drawn) = (Rc::downgrade(self), shown.clone(), Cell::new(false));
        reader.root.add_tick_callback(move |_, _| {
            if !is_drawn.replace(true) {
                return glib::ControlFlow::Continue;
            }
            shown.is_read.set(true);
            if let Some(viewer) = own.upgrade().filter(|_| !shown.closed.is_set()) {
                shown.early.take().into_iter().for_each(|(key, state)| viewer.take_early(key, state));
            }
            glib::ControlFlow::Break
        });
    }

    /// A key that was pressed before the pages were there. What was typed goes into the field that an earlier key has opened.
    fn take_early(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) {
        let Some(field) = gtk::prelude::GtkWindowExt::focus(&self.window).and_downcast::<gtk::Text>() else {
            self.key(key, state);
            return;
        };
        let end = field.text_length() as i32;
        match key {
            gdk::Key::Return | gdk::Key::KP_Enter => field.emit_activate(),
            gdk::Key::BackSpace => field.delete_text((end - 1).max(0), end),
            _ => {
                let sign = key.to_unicode().filter(|s| !s.is_control() && !state.intersects(gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::ALT_MASK));
                if let Some(sign) = sign {
                    field.delete_selection();
                    field.insert_text(&sign.to_string(), &mut field.position());
                    field.set_position(-1);
                }
            }
        }
    }

    /// A table of values as a table, and RTF with its look. Editing shows what is really in the file.
    async fn show_document(self: &Rc<Self>, shown: &Rc<Shown>) -> bool {
        const LARGEST: u64 = 10 << 20;
        let path = shown.path();
        let is_rtf = ending(&path) == "rtf";
        if is_rtf {
            let read = move || std::fs::read(&path).ok().and_then(|bytes| Rtf::read(&bytes));
            let Some(document) = blocking(read).await.ok().flatten() else { return false };
            if shown.closed.is_set() {
                return true;
            }
            let page = paper(&document);
            set_name(&page, &display_name(&shown.path()));
            self.set_body(shown, &gtk::ScrolledWindow::builder().child(&page).build());
            page.grab_focus();
            return true;
        }
        let read = move || textfile::read(&path, LARGEST, None).ok().map(|f| (documents::table(&f.text), f.is_cut));
        let Some((mut rows, is_cut)) = blocking(read).await.ok().flatten().filter(|t| t.0.len() > 1) else { return false };
        if shown.closed.is_set() {
            return true;
        }
        let width = rows.iter().map(Vec::len).max().unwrap_or(0).min(MOST_COLUMNS);
        let head = rows.remove(0);
        let mut columns: Vec<_> = (0..width)
            .map(|n| {
                let title = head.get(n).map_or("", String::as_str);
                let some = || rows.iter().take(200).filter_map(|r| r.get(n)).filter(|v| !v.is_empty());
                let letters = some().map(|v| v.chars().count()).chain([title.chars().count()]).max().unwrap_or(0);
                let is_number = some().next().is_some() && some().all(|v| v.trim().replace([' ', '\u{a0}', ','], "").parse::<f64>().is_ok());
                Column { title: title.into(), width: (letters as i32 * 8 + 26).clamp(60, 340), is_number }
            })
            .collect();
        // The last one fills the window
        let total: i32 = columns.iter().map(|c| c.width).sum();
        if total < self.window.default_width()
            && let Some(last) = columns.last_mut()
        {
            last.width = 0;
        }
        self.describe(&if is_cut { tf("The first {0} are shown.", &[&size_text(LARGEST as i64)]) } else { format!("{} × {}", grouped(rows.len() as i64), width) });
        let table = Table::new(&display_name(&shown.path()), &columns, false);
        table.set(rows);
        self.set_body(shown, &table.root);
        table.focus();
        true
    }

    /// The icon of the file, its name, and why there is nothing else.
    fn about(&self, shown: &Shown, why: &str) -> gtk::Box {
        let path = shown.path.borrow();
        let about = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).valign(gtk::Align::Center).halign(gtk::Align::Center).build();
        about.append(&file_picture(&path, 96));
        about.append(&label(&display_name(&path), "big"));
        about.append(&gtk::Label::builder().label(why).visible(!why.is_empty()).css_classes(["note"]).wrap(true).justify(gtk::Justification::Center).max_width_chars(60).build());
        shown.arrows.set(Arrows::All);
        about
    }

    pub(super) fn show_nothing(self: &Rc<Self>, shown: &Shown, why: &str) {
        self.clear_deck();
        self.set_body(shown, &self.about(shown, why));
        self.show_place();
    }

    fn show_missing(self: &Rc<Self>, shown: &Shown) {
        shown.is_missing.set(true);
        self.show_nothing(shown, t("This file is no longer here."));
    }

    /// Photos from phones need two packages of the system.
    fn show_no_photo(self: &Rc<Self>, shown: &Shown) {
        let path = shown.path();
        let missing = addons::missing_for(&path, Kind::Img);
        if missing.is_empty() {
            log::error(Area::Preview, "app", &[("path", &readable(&path)), ("format", &ending(&path))]);
            return self.show_nothing(shown, t("There is no preview for this kind of file."));
        }
        self.clear_deck();
        let about = self.about(shown, "");
        let own = Rc::downgrade(self);
        about.append(&addons::offer(Kind::Img, missing, move || own.upgrade().iter().for_each(|v| v.open_again())));
        self.set_body(shown, &about);
        self.show_place();
    }

    /// After something was installed.
    pub fn open_again(self: &Rc<Self>) {
        self.start(&self.shown().path(), false, Duration::ZERO, true);
        self.shelf.look_again();
        self.app.show_preview();
    }

    /// Counts everything inside and lists the largest files; the numbers grow while the disk is being read.
    async fn show_folder(self: &Rc<Self>, shown: &Rc<Shown>) {
        shown.arrows.set(Arrows::Sides);
        let text = gtk::TextView::builder()
            .editable(false)
            .cursor_visible(false)
            .monospace(true)
            .left_margin(16)
            .right_margin(16)
            .top_margin(12)
            .bottom_margin(12)
            .css_classes(["code"])
            .build();
        set_name(&text, &display_name(&shown.path()));
        self.set_body(shown, &gtk::ScrolledWindow::builder().child(&text).build());
        let count = Arc::new(Mutex::new(Contents::default()));
        let (path, own, stop) = (shown.path(), count.clone(), shown.closed.clone());
        let work = blocking(move || Contents::count(&own, &path, &stop));
        let done = Rc::new(Cell::new(false));
        let show = {
            let (text, count, done) = (text.clone(), count.clone(), done.clone());
            move || {
                let mut report = count.lock().map(|c| c.report()).unwrap_or_default();
                if !done.get() {
                    report += &format!("\n{}", t("Calculating…"));
                }
                text.buffer().set_text(&report);
            }
        };
        show();
        let (again, over, closed) = (show.clone(), done.clone(), shown.closed.clone());
        glib::timeout_add_local(Duration::from_millis(300), move || {
            if over.get() || closed.is_set() {
                return glib::ControlFlow::Break;
            }
            again();
            glib::ControlFlow::Continue
        });
        let _ = work.await;
        done.set(true);
        show();
    }
}

fn near_ids(album: &Album) -> Vec<u32> {
    let places = [Some(album.now()), album.beside(true), album.beside(false)];
    places.into_iter().flatten().filter_map(|n| album.get(n)).map(|e| e.id).collect()
}
