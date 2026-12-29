//! Shows a file large without opening its program: pictures, PDF, text, and what fills a folder.

use super::editor::{Editor, LARGEST};
use super::menu::{self, Choice, Entry};
use super::phone::look::is_fetched;
use super::pictures::{self, Pdf};
use super::player::Player;
use super::style::{background, spawn};
use super::table::{Column, Table};
use super::{App, dialogs, icons, label, memory};
use gtk::prelude::*;
use gtk::{gdk, gio, glib, graphene};
use margib_core::Cancel;
use margib_core::documents::{self, Align, Look, Rtf};
use margib_core::folder::kind_of;
use margib_core::names::{date_text, date_text_long, display_name, grouped, size_text};
use margib_core::text::{t, tf};
use margib_core::textfile;
use margib_core::theme::Kind;
use std::cell::{Cell, OnceCell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::time::Duration;

pub struct Viewer {
    app: Rc<App>,
    pub window: gtk::Window,
    content: gtk::Box,
    path: PathBuf,
    /// The folder of the panel that it was opened from. The next file comes from there.
    from: Option<PathBuf>,
    /// Which arrows are free for the next file
    arrows: Cell<Arrows>,
    /// How many times the next file was asked for
    turned: Cell<u32>,
    keys: gtk::EventControllerKey,
    closing: RefCell<Option<glib::SignalHandlerId>>,
    body: gtk::Box,
    info: gtk::Label,
    /// How many times it was asked what the file is; only the last answer counts
    described: Cell<u32>,
    /// What the line below said before a short message took its place
    before: RefCell<Option<glib::GString>>,
    is_picture: Cell<bool>,
    editor: OnceCell<Rc<Editor>>,
    player: OnceCell<Rc<Player>>,
    bar: gtk::Box,
    closed: Cancel,
    may_close: Cell<bool>,
    /// Where to go in the text when it is there: the line, the signs before the place, its length
    place: Cell<Option<(u32, usize, usize)>>,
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
        self.view_from(path, edit, None);
    }

    fn view_from(self: &Rc<Self>, path: &Path, edit: bool, from: Option<PathBuf>) {
        let open = self.viewers.borrow().iter().find(|v| v.path == path).cloned();
        if let Some(viewer) = open {
            if edit && let Some(editor) = viewer.editor.get().filter(|e| !e.is_editing()) {
                editor.set_editing(true);
            }
            return viewer.window.present();
        }
        let old: Vec<_> = self.viewers.borrow().iter().filter(|v| !v.editor.get().is_some_and(|e| e.is_editing())).cloned().collect();
        old.iter().for_each(|v| v.window.close());
        Viewer::open(self, path, edit, from);
    }

    /// Shows a text at a line, with a place in it marked: the line, how many signs are before the place, its length.
    pub fn view_at(self: &Rc<Self>, path: &Path, place: Option<(u32, usize, usize)>) {
        self.view_file(path, false);
        if let Some(viewer) = self.viewers.borrow().iter().find(|v| v.path == path) {
            viewer.place.set(place);
            viewer.go_to_place();
        }
    }

    /// Space, F3 and F4 on the list.
    pub fn view_selected(self: &Rc<Self>, edit: bool) {
        let folder = self.list().folder();
        let n = self.list().current().filter(|i| !folder.items[*i as usize].is_parent);
        let Some(n) = n.filter(|i| !(edit && folder.items[*i as usize].is_folder)) else { return self.toast(t("Select a file or folder first.")) };
        let path = folder.path_of(&folder.items[n as usize]);
        if path.is_absolute() {
            return self.view_from(&path, edit, Some(folder.path.clone()));
        }
        if folder.items[n as usize].is_folder {
            return self.count_sizes();
        }
        let app = self.clone();
        spawn(async move {
            if let Some(path) = app.local_file(&folder, n, true).await {
                app.view_from(&path, false, Some(folder.path.clone()));
            }
        });
    }
}

impl Arrows {
    fn has(self, key: gdk::Key) -> bool {
        self == Arrows::All || self == Arrows::Sides && matches!(key, gdk::Key::Left | gdk::Key::Right)
    }
}

type Act = fn(&Rc<Viewer>);

impl Viewer {
    fn open(app: &Rc<App>, path: &Path, edit: bool, from: Option<PathBuf>) {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, &display_name(path), 980.min(screen.width() - 60));
        window.set_default_height(700.min(screen.height() - 90));
        window.set_resizable(true);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        window.set_size_request(480, 260);
        window.add_css_class("viewer");
        body.set_spacing(0);
        Viewer::fill(app, window.clone(), body, path, edit, from);
        window.present();
    }

    /// Shows a file in a window that is new, or that has shown another file until now.
    fn fill(app: &Rc<App>, window: gtk::Window, content: gtk::Box, path: &Path, edit: bool, from: Option<PathBuf>) {
        let viewer = Rc::new(Viewer {
            app: app.clone(),
            window,
            content,
            path: path.to_path_buf(),
            from,
            arrows: Cell::default(),
            turned: Cell::default(),
            keys: gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build(),
            closing: RefCell::default(),
            body: gtk::Box::builder().orientation(gtk::Orientation::Vertical).vexpand(true).build(),
            info: label("", "status"),
            described: Cell::new(0),
            before: RefCell::default(),
            is_picture: Cell::default(),
            editor: OnceCell::new(),
            player: OnceCell::new(),
            bar: gtk::Box::builder().css_classes(["viewbar"]).spacing(8).build(),
            closed: Cancel::default(),
            may_close: Cell::new(false),
            place: Cell::default(),
        });
        viewer.content.append(&viewer.body);
        viewer.fill_bar();
        viewer.content.append(&viewer.bar);
        viewer.describe("");
        viewer.watch();
        app.viewers.borrow_mut().push(viewer.clone());
        let own = viewer.clone();
        glib::timeout_add_local_once(Duration::from_millis(400), move || own.show_waiting());
        let own = viewer.clone();
        spawn(async move {
            let path = own.path.clone();
            let (is_folder, length) = background(move || path.metadata().map_or((false, 0), |m| (m.is_dir(), m.len()))).await;
            if own.closed.is_set() {
                return;
            }
            if is_folder {
                own.show_folder().await;
            } else {
                if length > 16 << 20 {
                    own.show_waiting();
                }
                own.show_file(edit).await;
            }
        });
    }

    /// The file after or before this one in the panel, in the same window. Only the cursor of the panel moves with a
    /// key that is held; the file opens when it rests.
    fn turn(self: &Rc<Self>, forward: bool) {
        let list = self.app.list();
        let folder = list.folder();
        if self.from.as_ref() != Some(&folder.path) || self.is_changed() {
            return;
        }
        let Some(n) = list.step(forward) else { return };
        let path = folder.path_of(&folder.items[n as usize]);
        set_title(&self.window, &display_name(&path));
        let turn = self.turned.get() + 1;
        self.turned.set(turn);
        let rest = if matches!(kind_of(&path), Kind::Video | Kind::Audio) { 250 } else { 80 };
        let own = self.clone();
        spawn(async move {
            glib::timeout_future(Duration::from_millis(rest)).await;
            let is_last = |own: &Viewer| own.turned.get() == turn && !own.closed.is_set();
            if !is_last(&own) {
                return;
            }
            let Some(path) = own.app.local_file(&folder, n, true).await.filter(|_| is_last(&own)) else { return };
            own.leave();
            own.window.remove_controller(&own.keys);
            if let Some(closing) = own.closing.take() {
                own.window.disconnect(closing);
            }
            while let Some(child) = own.content.first_child() {
                own.content.remove(&child);
            }
            if own.window.is_fullscreen() && kind_of(&path) != Kind::Video {
                own.window.unfullscreen();
            }
            Viewer::fill(&own.app, own.window.clone(), own.content.clone(), &path, false, own.from.clone());
        });
    }

    /// What it works on ends, and its place in the list of open windows.
    fn leave(self: &Rc<Self>) {
        self.closed.cancel();
        if let Some(player) = self.player.get() {
            player.close();
        }
        self.app.viewers.borrow_mut().retain(|v| !Rc::ptr_eq(v, self));
        memory::tidy_soon();
    }

    fn show_waiting(&self) {
        if self.body.first_child().is_none() {
            self.body.append(&gtk::Label::builder().label(t("Opening…")).css_classes(["note"]).vexpand(true).build());
        }
    }

    fn fill_bar(self: &Rc<Self>) {
        self.info.set_hexpand(true);
        self.bar.append(&self.info);
        let edit: Act = |v| {
            if v.editor.get().is_none() {
                let own = v.clone();
                spawn(async move { own.show_file(true).await });
            }
        };
        let acts: [(_, Act); 3] = [("Edit Text", edit), ("Show in Files", |v| v.app.reveal_path(&v.path)), ("Open", |v| v.app.open_file(&v.path))];
        for (title, act) in acts.into_iter().skip(if is_fetched(&self.path) { 2 } else { usize::from(!has_look(&self.path)) }) {
            // Space closes the window, so buttons do not take the keyboard
            let button = gtk::Button::builder().label(t(title)).css_classes(["button"]).focusable(false).build();
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(viewer) = own.upgrade() {
                    act(&viewer);
                }
            });
            self.bar.append(&button);
        }
    }

    /// Size and time below the file; again after it was saved.
    pub fn describe(self: &Rc<Self>, more: &str) {
        if more.is_empty() && !self.info.text().is_empty() && self.editor.get().is_none() {
            return;
        }
        let number = self.described.get() + 1;
        self.described.set(number);
        let (own, path, more) = (self.clone(), self.path.clone(), more.to_string());
        spawn(async move {
            let Ok(file) = background(move || path.metadata()).await else { return };
            if own.described.get() != number {
                return;
            }
            use std::os::unix::fs::MetadataExt;
            let size = if file.is_dir() { String::new() } else { size_text(file.len() as i64) };
            let parts = [size, more, date_text_long(file.mtime())];
            own.before.take();
            own.info.set_text(&parts.into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join("   •   "));
        });
    }

    /// A short message in the line below the picture.
    fn say(self: &Rc<Self>, text: &str) {
        self.before.borrow_mut().get_or_insert_with(|| self.info.text());
        self.info.set_text(text);
        let (own, text) = (Rc::downgrade(self), text.to_string());
        glib::timeout_add_local_once(Duration::from_secs(3), move || {
            if let Some(own) = own.upgrade().filter(|v| v.info.text() == text)
                && let Some(before) = own.before.take()
            {
                own.info.set_text(&before);
            }
        });
    }

    fn copy_image(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move { own.say(&own.app.put_image(&own.path).await) });
    }

    /// The file itself. One that was fetched from a phone or from the past lies here only for a moment, so there it is the picture.
    fn copy(self: &Rc<Self>) {
        if is_fetched(&self.path) {
            return self.copy_image();
        }
        self.say(&self.app.put_file(&self.path));
    }

    fn show_menu(self: &Rc<Self>, picture: &gtk::Picture, at: (f64, f64)) {
        let entry = |title: &'static str, keys, act: Act| {
            let own = self.clone();
            Entry::Choice(Choice { symbol: "copy", keys, ..Choice::new(t(title), || false, move || act(&own)) })
        };
        let image = entry("Copy Image", "", Viewer::copy_image);
        let list = if is_fetched(&self.path) { vec![image] } else { vec![entry("Copy", "Ctrl+C", Viewer::copy), image] };
        menu::popup(&self.app, picture, Some(at), list);
    }

    fn watch(self: &Rc<Self>) {
        let own = Rc::downgrade(self);
        super::keys::listen(&self.keys, move |key, code, state| {
            let Some(viewer) = own.upgrade() else { return glib::Propagation::Proceed };
            let key = super::commands::plain_key(key, code);
            let editor = viewer.editor.get();
            if editor.is_some_and(|e| e.key(key, state)) || viewer.player.get().is_some_and(|p| p.key(key, state)) {
                return glib::Propagation::Stop;
            }
            let plain = !state.intersects(gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::ALT_MASK);
            if key == gdk::Key::F4 && plain && has_look(&viewer.path) && !is_fetched(&viewer.path) && editor.is_none() {
                spawn(async move { viewer.show_file(true).await });
                return glib::Propagation::Stop;
            }
            let is_copy = key == gdk::Key::c && state.contains(gdk::ModifierType::CONTROL_MASK) && !state.intersects(gdk::ModifierType::ALT_MASK | gdk::ModifierType::SHIFT_MASK);
            if is_copy && viewer.is_picture.get() {
                viewer.copy();
                return glib::Propagation::Stop;
            }
            if let Some(forward) = viewer.turn_of(key, state) {
                viewer.turn(forward);
                return glib::Propagation::Stop;
            }
            let close = match key {
                gdk::Key::Escape | gdk::Key::F3 => true,
                gdk::Key::w => state.contains(gdk::ModifierType::CONTROL_MASK),
                gdk::Key::space => plain && !editor.is_some_and(|e| e.is_typing()),
                _ => false,
            };
            if close {
                viewer.window.close();
                return glib::Propagation::Stop;
            }
            glib::Propagation::Proceed
        });
        self.window.add_controller(self.keys.clone());
        let own = Rc::downgrade(self);
        let closing = self.window.connect_close_request(move |_| own.upgrade().map_or(glib::Propagation::Proceed, |viewer| viewer.close()));
        self.closing.replace(Some(closing));
    }

    /// Whether the key asks for the next (true) or the previous file.
    fn turn_of(&self, key: gdk::Key, state: gdk::ModifierType) -> Option<bool> {
        use gdk::{Key, ModifierType as Mods};
        let editor = self.editor.get();
        if self.from.is_none() || editor.is_some_and(|e| e.is_typing()) {
            return None;
        }
        let mods = state & (Mods::CONTROL_MASK | Mods::SHIFT_MASK | Mods::ALT_MASK | Mods::SUPER_MASK);
        let is_media = self.player.get().is_some();
        match key {
            Key::n if mods.is_empty() => Some(true),
            Key::b if mods.is_empty() => Some(false),
            Key::Right if mods == Mods::CONTROL_MASK => Some(true),
            Key::Left if mods == Mods::CONTROL_MASK => Some(false),
            Key::Right | Key::Down if mods.is_empty() && self.arrows.get().has(key) => Some(true),
            Key::Left | Key::Up if mods.is_empty() && self.arrows.get().has(key) => Some(false),
            Key::Page_Down if mods.is_empty() && (is_media || self.arrows.get() == Arrows::All) => Some(true),
            Key::Page_Up if mods.is_empty() && (is_media || self.arrows.get() == Arrows::All) => Some(false),
            _ => None,
        }
    }

    fn close(self: &Rc<Self>) -> glib::Propagation {
        if let Some(editor) = self.editor.get().filter(|e| e.is_changed() && !self.may_close.get()) {
            let (own, editor) = (self.clone(), editor.clone());
            spawn(async move {
                if editor.may_close().await {
                    own.may_close.set(true);
                    own.window.close();
                }
            });
            return glib::Propagation::Stop;
        }
        self.leave();
        self.app.window.present();
        glib::Propagation::Proceed
    }

    pub fn is_changed(&self) -> bool {
        self.editor.get().is_some_and(|e| e.is_changed())
    }

    pub fn set_look(&self) {
        if let Some(editor) = self.editor.get() {
            editor.set_look();
        }
    }

    fn set_body(&self, content: &impl IsA<gtk::Widget>) {
        while let Some(child) = self.body.first_child() {
            self.body.remove(&child);
        }
        content.set_vexpand(true);
        self.body.append(content);
    }

    async fn show_file(self: &Rc<Self>, edit: bool) {
        self.is_picture.set(false);
        let kind = kind_of(&self.path);
        if kind == Kind::Img && !edit {
            let (path, largest) = (self.path.clone(), self.app.screen().width() * self.window.scale_factor());
            let picture = gio::spawn_blocking(move || pictures::load(&path, largest)).await.ok().flatten();
            if let Some((texture, width, height)) = picture {
                self.describe(&format!("{width} × {height}"));
                self.arrows.set(Arrows::All);
                let picture = gtk::Picture::builder().paintable(&texture).content_fit(gtk::ContentFit::ScaleDown).css_classes(["picture"]).build();
                self.is_picture.set(true);
                let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
                let (own, shown) = (Rc::downgrade(self), picture.downgrade());
                click.connect_pressed(move |_, _, x, y| {
                    if let (Some(viewer), Some(picture)) = (own.upgrade(), shown.upgrade()) {
                        viewer.show_menu(&picture, (x, y));
                    }
                });
                picture.add_controller(click);
                return self.set_body(&picture);
            }
        }
        if kind == Kind::Pdf
            && let Some(pdf) = Pdf::open(self.path.clone()).await
        {
            self.describe(&tf("Pages: {0}", &[&pdf.pages]));
            let pages = pdf_view(pdf);
            self.arrows.set(Arrows::Sides);
            self.set_body(&pages);
            pages.grab_focus();
            return;
        }
        if matches!(kind, Kind::Video | Kind::Audio) && !edit {
            let player = Player::new(&self.app, &self.window, &self.path, kind == Kind::Audio, &self.bar);
            self.set_body(&player.root);
            player.show_full(self.window.is_fullscreen());
            let _ = self.player.set(player);
            return;
        }
        if has_look(&self.path) && !edit && self.show_document().await {
            return;
        }
        let path = self.path.clone();
        let Ok(read) = gio::spawn_blocking(move || textfile::read(&path, LARGEST, None)).await else { return };
        if self.closed.is_set() {
            return;
        }
        match read {
            Ok(file) if kind != Kind::Pdf => {
                if file.is_cut {
                    self.describe(&tf("The first {0} are shown.", &[&size_text(LARGEST as i64)]));
                }
                let editor = Editor::new(&self.app, &self.window, &self.path, file);
                self.set_body(&editor.root);
                editor.focus();
                if edit {
                    editor.set_editing(true);
                }
                let _ = self.editor.set(editor);
                self.go_to_place();
                // The editor has a button for that of its own
                if has_look(&self.path)
                    && let Some(button) = self.info.next_sibling()
                {
                    button.set_visible(false);
                }
            }
            Err(e) if !matches!(e, margib_core::Error::Text(_)) => self.show_nothing(&e.to_string()),
            _ if edit => self.show_nothing(t("This is not a text file.")),
            _ => self.show_nothing(t("There is no preview for this kind of file.")),
        }
    }

    /// As soon as the text is there.
    fn go_to_place(&self) {
        if let Some(editor) = self.editor.get()
            && let Some((line, column, length)) = self.place.take()
        {
            editor.show_found(line, column, length);
        }
    }

    /// A table of values as a table, and RTF with its look. Editing shows what is really in the file.
    async fn show_document(self: &Rc<Self>) -> bool {
        const LARGEST: u64 = 10 << 20;
        let (path, is_rtf) = (self.path.clone(), ending(&self.path) == "rtf");
        if is_rtf {
            let read = move || std::fs::read(&path).ok().and_then(|bytes| Rtf::read(&bytes));
            let Some(document) = gio::spawn_blocking(read).await.ok().flatten() else { return false };
            let page = paper(&document);
            super::set_name(&page, &display_name(&self.path));
            self.set_body(&gtk::ScrolledWindow::builder().child(&page).build());
            page.grab_focus();
            return true;
        }
        let read = move || textfile::read(&path, LARGEST, None).ok().map(|f| (documents::table(&f.text), f.is_cut));
        let Some((mut rows, is_cut)) = gio::spawn_blocking(read).await.ok().flatten().filter(|t| t.0.len() > 1) else { return false };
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
        let table = Table::new(&display_name(&self.path), &columns, false);
        table.set(rows);
        self.set_body(&table.root);
        table.focus();
        true
    }

    fn show_nothing(&self, why: &str) {
        let about = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).valign(gtk::Align::Center).halign(gtk::Align::Center).build();
        about.append(&file_picture(&self.path, 96));
        about.append(&label(&display_name(&self.path), "big"));
        about.append(&gtk::Label::builder().label(why).css_classes(["note"]).wrap(true).max_width_chars(60).build());
        self.arrows.set(Arrows::All);
        self.set_body(&about);
    }

    /// Counts everything inside and lists the largest files; the numbers grow while the disk is being read.
    async fn show_folder(self: &Rc<Self>) {
        self.arrows.set(Arrows::Sides);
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
        super::set_name(&text, &display_name(&self.path));
        self.set_body(&gtk::ScrolledWindow::builder().child(&text).build());
        let count = Arc::new(Mutex::new(Contents::default()));
        let (path, own, stop) = (self.path.clone(), count.clone(), self.closed.clone());
        let work = gio::spawn_blocking(move || Contents::count(&own, &path, &stop));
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
        let (again, over, closed) = (show.clone(), done.clone(), self.closed.clone());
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

/// A document with its fonts and colors, on white paper as in a word processor.
fn paper(document: &Rtf) -> gtk::TextView {
    let page = gtk::TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .wrap_mode(gtk::WrapMode::WordChar)
        .left_margin(28)
        .right_margin(28)
        .top_margin(22)
        .bottom_margin(22)
        .css_classes(["paper"])
        .build();
    let buffer = page.buffer();
    buffer.set_text(&document.text);
    let ends = document.looks.iter().skip(1).map(|l| l.0 as i32).chain([buffer.char_count()]);
    let mut tags: Vec<(Look, gtk::TextTag)> = Vec::new();
    for ((start, look), end) in document.looks.iter().zip(ends) {
        let tag = match tags.iter().find(|t| t.0 == *look) {
            Some((_, tag)) => tag.clone(),
            None => {
                let points = if look.size > 0 { f64::from(look.size) / 2.0 } else { 12.0 };
                let tag = gtk::TextTag::builder()
                    .size_points(points)
                    .weight(if look.bold { 700 } else { 400 })
                    .style(if look.italic { gtk::pango::Style::Italic } else { gtk::pango::Style::Normal })
                    .underline(if look.underline { gtk::pango::Underline::Single } else { gtk::pango::Underline::None })
                    .strikethrough(look.strike)
                    .justification(match look.align {
                        Align::Left => gtk::Justification::Left,
                        Align::Middle => gtk::Justification::Center,
                        Align::Right => gtk::Justification::Right,
                    })
                    .build();
                if let Some(font) = document.fonts.get(&look.font) {
                    tag.set_family(Some(font));
                }
                if let Some([r, g, b]) = document.colors.get(look.color).copied().flatten() {
                    tag.set_foreground(Some(&format!("#{r:02x}{g:02x}{b:02x}")));
                }
                buffer.tag_table().add(&tag);
                tags.push((*look, tag.clone()));
                tag
            }
        };
        buffer.apply_tag(&tag, &buffer.iter_at_offset(*start as i32), &buffer.iter_at_offset(end));
    }
    page
}

const MOST_COLUMNS: usize = 60;

fn ending(path: &Path) -> String {
    path.extension().unwrap_or_default().to_string_lossy().to_lowercase()
}

/// Files of text that are shown in another way until they are edited.
fn has_look(path: &Path) -> bool {
    matches!(ending(path).as_str(), "svg" | "rtf" | "csv" | "tsv")
}

/// The icon of a file as a picture.
pub fn file_picture(path: &Path, size: i32) -> gtk::Image {
    let kind = kind_of(path);
    let snapshot = gtk::Snapshot::new();
    icons::draw_file(&snapshot, kind, 0.0, 0.0, size as f32, false);
    let picture = snapshot.to_paintable(Some(&graphene::Size::new(size as f32, size as f32)));
    gtk::Image::builder().paintable(&picture.expect("An icon has a size")).pixel_size(size).halign(gtk::Align::Center).build()
}

/// What fills a folder.
#[derive(Default)]
struct Contents {
    files: i64,
    folders: i64,
    bytes: i64,
    largest: Vec<(i64, i64, String)>,
}

impl Contents {
    const SHOWN: usize = 40;

    fn count(all: &Mutex<Contents>, top: &Path, stop: &Cancel) {
        let mut waiting = vec![top.to_path_buf()];
        while let Some(folder) = waiting.pop().filter(|_| !stop.is_set()) {
            let Ok(entries) = std::fs::read_dir(&folder) else { continue };
            let (mut files, mut folders) = (Vec::new(), 0);
            for entry in entries.flatten() {
                use std::os::unix::fs::MetadataExt;
                match entry.metadata() {
                    Ok(info) if info.is_dir() => {
                        folders += 1;
                        waiting.push(entry.path());
                    }
                    Ok(info) => files.push((info.len() as i64, info.mtime(), entry.path())),
                    Err(_) => {}
                }
            }
            let Ok(mut all) = all.lock() else { return };
            all.folders += folders;
            for (size, time, path) in files {
                all.files += 1;
                all.bytes += size;
                if all.largest.len() == Self::SHOWN && all.largest.last().is_some_and(|l| l.0 >= size) {
                    continue;
                }
                let at = all.largest.partition_point(|l| l.0 >= size);
                all.largest.insert(at, (size, time, path.strip_prefix(top).unwrap_or(&path).to_string_lossy().into_owned()));
                all.largest.truncate(Self::SHOWN);
            }
        }
    }

    fn report(&self) -> String {
        let mut text = tf("Files: {0}, folders: {1}, together {2}", &[&grouped(self.files), &grouped(self.folders), &size_text(self.bytes)]);
        text += &format!("\n\n{}\n", t("The largest files:"));
        for (size, time, name) in &self.largest {
            text += &format!("{:>12}   {}   {name}\n", size_text(*size), date_text(*time));
        }
        text
    }
}

/// Pages one under another. Only those near the screen are drawn and kept in memory.
fn pdf_view(pdf: Pdf) -> gtk::ScrolledWindow {
    const GAP: i32 = 12;
    let pages = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(GAP).margin_top(GAP).margin_bottom(GAP).halign(gtk::Align::Center).build();
    let scroll = gtk::ScrolledWindow::builder().child(&pages).css_classes(["pages"]).focusable(true).build();
    // Height to width, known after the first page
    let shape = Rc::new(Cell::new(1.414));
    let width = Rc::new(Cell::new(0));
    let all: Vec<gtk::Picture> = (0..pdf.pages).map(|_| gtk::Picture::builder().css_classes(["page"]).content_fit(gtk::ContentFit::Fill).build()).collect();
    all.iter().for_each(|p| pages.append(p));
    let busy = Rc::new(RefCell::new(vec![false; all.len()]));
    let pdf = Rc::new(pdf);
    let show = {
        let (all, scroll) = (Rc::new(all), scroll.downgrade());
        move || {
            let Some(scroll) = scroll.upgrade() else { return };
            let wanted = (scroll.width() - 40).clamp(200, 900);
            if width.replace(wanted) != wanted {
                all.iter().for_each(|page| {
                    let own = page.paintable().map_or(shape.get(), |p| p.intrinsic_height() as f64 / p.intrinsic_width().max(1) as f64);
                    page.set_size_request(wanted, (wanted as f64 * own) as i32);
                });
            }
            let (top, height) = (scroll.vadjustment().value(), scroll.height() as f64);
            let mut y = GAP as f64;
            for (n, page) in all.iter().enumerate() {
                let own = page.size_request().1 as f64;
                let near = y < top + 2.0 * height && y + own > top - height;
                y += own + GAP as f64;
                if !near {
                    page.set_paintable(None::<&gdk::Paintable>);
                    continue;
                }
                if page.paintable().is_some() || std::mem::replace(&mut busy.borrow_mut()[n], true) {
                    continue;
                }
                let (pdf, page, busy, shape, all) = (pdf.clone(), page.clone(), busy.clone(), shape.clone(), all.clone());
                spawn(async move {
                    let picture = pdf.draw(n as i32, wanted * page.scale_factor()).await;
                    busy.borrow_mut()[n] = false;
                    let Some(picture) = picture else { return };
                    let own = picture.height() as f64 / picture.width() as f64;
                    page.set_size_request(wanted, (wanted as f64 * own) as i32);
                    page.set_paintable(Some(&picture));
                    if n == 0 && (own - shape.replace(own)).abs() > 0.01 {
                        all.iter().filter(|p| p.paintable().is_none()).for_each(|p| p.set_size_request(wanted, (wanted as f64 * own) as i32));
                    }
                });
            }
        }
    };
    let adjustment = scroll.vadjustment();
    adjustment.connect_value_changed({
        let show = show.clone();
        move |_| show()
    });
    // Also when the window gets another size
    adjustment.connect_changed(move |_| {
        let show = show.clone();
        glib::idle_add_local_once(show);
    });
    scroll
}
