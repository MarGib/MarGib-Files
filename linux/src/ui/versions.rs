//! The window that compares two versions of files: commits, branches, tags, or the files as they are now. There is one
//! for the whole program, whatever it was opened from.

use super::code::{CodeView, Row, Span};
use super::files::{File, Files};
use super::git::{Desk, Repo};
use super::githistory::short;
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::split::Split;
use super::style::{lens, rgba, spawn, theme};
use super::tools::button;
use super::{App, dialogs, icon_button, label, pictures, set_tip};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::folder::kind_of;
use margib_core::git::Repository;
use margib_core::git::branches::Refs;
use margib_core::git::changes::Kind;
use margib_core::git::compare::{Comparison, Content, LARGEST, Piece, Version};
use margib_core::git::history::{Commit, Filter};
use margib_core::git::status::{Change, Sign};
use margib_core::names::size_text;
use margib_core::syntax;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::ops::Range;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::{LazyLock, mpsc};

/// From this width of the window two versions fit next to each other
const WIDE: i32 = 1000;
/// Pictures are never drawn larger
const PICTURE: i32 = 1600;
/// A larger picture is only named with its size
const LARGEST_PICTURE: u64 = 40 << 20;
/// Names of one kind in a menu; the others are found by typing them
const MOST_NAMES: usize = 30;
const RECENT: usize = 20;

/// One end of the comparison, with the name that the user knows it by.
#[derive(Clone, PartialEq)]
pub struct End {
    pub version: Version,
    symbol: &'static str,
    name: String,
}

impl End {
    pub fn disk() -> Self {
        End { version: Version::Disk, symbol: "computer", name: t("Files on Disk, Now").into() }
    }

    pub fn last() -> Self {
        End { version: Version::Last, symbol: "gitHistory", name: t("Last Commit").into() }
    }

    pub fn commit(commit: &Commit) -> Self {
        End { version: Version::Commit(commit.id.clone()), symbol: "gitHistory", name: format!("{} • {}", short(&commit.id), commit.subject) }
    }

    /// What was there before a commit.
    pub fn before(commit: &Commit) -> Self {
        match commit.parents.first() {
            Some(id) => End { version: Version::Commit(id.clone()), symbol: "gitHistory", name: tf("Before {0}", &[&short(&commit.id)]) },
            None => End { version: Version::Nothing, symbol: "gitHistory", name: t("Before the first commit").into() },
        }
    }

    /// A branch or a tag stays the same commit while the window is open.
    pub fn named(id: &str, symbol: &'static str, name: impl Into<String>) -> Self {
        End { version: Version::Commit(id.into()), symbol, name: name.into() }
    }
}

/// What the window opens with.
pub struct Asked {
    pub before: End,
    pub after: End,
    /// Only below these; none of them means everywhere
    pub paths: Vec<PathBuf>,
    /// The file to begin with
    pub file: Option<PathBuf>,
    /// Something to know about the two versions
    pub note: String,
}

/// Where to go in the next file that is shown.
#[derive(Clone, Copy, PartialEq)]
enum Land {
    First,
    Last,
}

/// What was read about a file.
enum Read {
    Text(Comparison),
    Pictures([Option<(gdk::Texture, i32, i32)>; 2], [Content; 2]),
    Other([Content; 2]),
}

pub struct Versions {
    app: Rc<App>,
    pub window: gtk::Window,
    repo: RefCell<Rc<Repo>>,
    ends: RefCell<[End; 2]>,
    paths: RefCell<Vec<PathBuf>>,
    end_buttons: [gtk::Button; 2],
    swap: gtk::Button,
    /// Next to each other, and in one column
    ways: [gtk::ToggleButton; 2],
    /// What the user has chosen; otherwise the width decides
    way: Cell<Option<bool>>,
    list: gtk::Box,
    count: gtk::Label,
    files: Rc<Files>,
    name: gtk::Label,
    added: gtk::Label,
    removed: gtk::Label,
    skip: gtk::CheckButton,
    moves: [gtk::Button; 2],
    place: gtk::Label,
    edit: gtk::Button,
    search_line: gtk::Box,
    search: gtk::Entry,
    found_label: gtk::Label,
    pages: gtk::Stack,
    sides: [CodeView; 2],
    side_scrolls: [gtk::ScrolledWindow; 2],
    one: CodeView,
    one_scroll: gtk::ScrolledWindow,
    pictures: [gtk::Picture; 2],
    picture_notes: [gtk::Label; 2],
    message: gtk::Label,
    /// Where the differences are in the whole text
    strip: gtk::DrawingArea,
    foot: gtk::Label,
    note: RefCell<String>,

    shown: RefCell<Option<Change>>,
    comparison: RefCell<Rc<Comparison>>,
    pieces: RefCell<Vec<Piece>>,
    /// The rows of each difference as they are on the screen, and how many rows there are
    blocks: RefCell<Vec<Range<usize>>>,
    rows: Cell<usize>,
    /// Folds that were opened, by their first lines
    opened: RefCell<HashSet<usize>>,
    all_open: Cell<bool>,
    current: Cell<usize>,
    land: Cell<Land>,
    recent: RefCell<Vec<Commit>>,
    /// Hits: the version, the place and the row
    found: RefCell<Vec<(usize, Span, usize)>>,
    found_at: Cell<usize>,
    /// Late answers are recognized by these
    list_number: Cell<u32>,
    file_number: Cell<u32>,
}

impl App {
    /// Compares two versions, in the window that is already there or in a new one.
    pub fn compare_versions(self: &Rc<Self>, repo: &Rc<Repo>, asked: Asked) {
        let open = self.versions.borrow().clone();
        let own = open.unwrap_or_else(|| {
            let own = Versions::build(self, repo);
            self.versions.replace(Some(own.clone()));
            own
        });
        own.show(repo, asked);
        own.window.present();
        // Not a button, so that Enter goes to the next difference
        own.files.view.grab_focus();
        self.watch_repos();
    }
}

impl Versions {
    fn build(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, t("Compare Versions"), 1240.min(screen.width() - 40));
        window.set_default_height(760.min(screen.height() - 70));
        window.set_resizable(true);
        window.set_size_request(820, 480);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        window.add_css_class("git");
        body.set_spacing(8);
        let small = |class: &str| label("", class);
        let scrolled = |view: &CodeView| gtk::ScrolledWindow::builder().child(view).vexpand(true).hexpand(true).build();
        let view = || {
            let view = CodeView::default();
            view.set_editable(false);
            view.set_look(&app.options().code);
            view.set_wrap_mode(gtk::WrapMode::None);
            view.set_tab(4);
            view
        };
        let sides = [view(), view()];
        let one = view();
        let segment = |title: &str| gtk::ToggleButton::builder().label(title).css_classes(["segment"]).build();
        let ways = [segment(t("Side by Side")), segment(t("One Column"))];
        ways[1].set_group(Some(&ways[0]));
        let wrapped = |class: &str| gtk::Label::builder().wrap(true).justify(gtk::Justification::Center).css_classes([class]).build();
        let picture = || gtk::Picture::builder().content_fit(gtk::ContentFit::ScaleDown).can_shrink(true).vexpand(true).hexpand(true).build();
        let own = Rc::new(Versions {
            app: app.clone(),
            window,
            repo: RefCell::new(repo.clone()),
            ends: RefCell::new([End::last(), End::disk()]),
            paths: Default::default(),
            end_buttons: [0, 1].map(|_| gtk::Button::builder().css_classes(["button", "chooser"]).build()),
            swap: gtk::Button::builder().child(&Icon::new("swapPanels", 15)).css_classes(["button", "chooser"]).build(),
            ways,
            way: Cell::new(match app.settings.borrow().text("diffView") {
                Some("side") => Some(true),
                Some("one") => Some(false),
                _ => None,
            }),
            list: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "changes"]).overflow(gtk::Overflow::Hidden).width_request(190).build(),
            count: small("dim"),
            files: Files::new(t("Changed Files"), false),
            name: small("diffname"),
            added: small("added"),
            removed: small("removed"),
            skip: gtk::CheckButton::builder().label(t("Skip Spaces")).css_classes(["check"]).build(),
            moves: ["up", "down"].map(|symbol| icon_button(symbol, 14, "small")),
            place: small("dim"),
            edit: button(&format!("{} F4", t("Edit")), "button", || ()),
            search_line: gtk::Box::builder().spacing(8).css_classes(["diffhead"]).visible(false).build(),
            search: gtk::Entry::builder().placeholder_text(t("Search")).css_classes(["field", "searched"]).build(),
            found_label: small("dim"),
            pages: gtk::Stack::builder().vexpand(true).hexpand(true).build(),
            side_scrolls: sides.each_ref().map(scrolled),
            sides,
            one_scroll: scrolled(&one),
            one,
            pictures: [picture(), picture()],
            picture_notes: [wrapped("dim"), wrapped("dim")],
            message: wrapped("note"),
            strip: gtk::DrawingArea::builder().content_width(12).build(),
            foot: small("dim"),
            note: Default::default(),
            shown: Default::default(),
            comparison: Default::default(),
            pieces: Default::default(),
            blocks: Default::default(),
            rows: Default::default(),
            opened: Default::default(),
            all_open: Default::default(),
            current: Default::default(),
            land: Cell::new(Land::First),
            recent: Default::default(),
            found: Default::default(),
            found_at: Default::default(),
            list_number: Default::default(),
            file_number: Default::default(),
        });
        own.lay_out(&body);
        own.connect();
        own
    }

    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let head = gtk::Box::builder().spacing(8).build();
        for (n, title) in [t("Before|version"), t("After|version")].into_iter().enumerate() {
            head.append(&label(title, "dim"));
            self.end_buttons[n].update_property(&[gtk::accessible::Property::Label(title)]);
            head.append(&self.end_buttons[n]);
            if n == 0 {
                set_tip(&self.swap, t("Swap the versions"));
                head.append(&self.swap);
            }
        }
        head.append(&gtk::Box::builder().hexpand(true).build());
        let ways = gtk::Box::builder().css_classes(["segments"]).valign(gtk::Align::Center).build();
        self.ways.iter().for_each(|w| ways.append(w));
        head.append(&ways);
        body.append(&head);

        self.count.set_margin_top(9);
        self.count.set_margin_bottom(5);
        self.count.set_margin_start(12);
        self.list.append(&self.count);
        self.list.append(&self.files.root);

        let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).hexpand(true).overflow(gtk::Overflow::Hidden).build();
        let line = gtk::Box::builder().spacing(10).css_classes(["diffhead"]).build();
        self.name.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        self.name.set_width_chars(8);
        for part in [&self.name, &self.added, &self.removed] {
            line.append(part);
        }
        line.append(&gtk::Box::builder().hexpand(true).build());
        line.append(&self.skip);
        line.append(&self.moves[0]);
        line.append(&self.place);
        line.append(&self.moves[1]);
        line.append(&self.edit);
        set_tip(&self.moves[0], &format!("{}   Shift+Enter", t("Previous difference")));
        set_tip(&self.moves[1], &format!("{}   Enter", t("Next difference")));
        content.append(&line);
        let field = gtk::Overlay::builder().child(&self.search).hexpand(true).build();
        field.add_overlay(&lens());
        self.search_line.append(&field);
        self.search_line.append(&self.found_label);
        content.append(&self.search_line);

        // One bar for both, because they move together
        self.side_scrolls[0].set_vscrollbar_policy(gtk::PolicyType::External);
        let both = Split::new(self.side_scrolls.each_ref().map(|s| s.clone().upcast()), super::split::HALF);
        both.add_css_class("pair");
        let pictures = gtk::Box::builder().spacing(12).homogeneous(true).css_classes(["pictures"]).build();
        for (picture, note) in self.pictures.iter().zip(&self.picture_notes) {
            let part = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).build();
            part.append(picture);
            part.append(note);
            pictures.append(&part);
        }
        self.pages.add_named(&both, Some("side"));
        self.pages.add_named(&self.one_scroll, Some("one"));
        self.pages.add_named(&pictures, Some("pictures"));
        self.pages.add_named(&self.message, Some("message"));
        let middle = gtk::Box::builder().build();
        middle.append(&self.pages);
        middle.append(&self.strip);
        content.append(&middle);

        let part = self.app.settings.borrow().number("diffWidth", 0.21, 0.0, 1.0);
        let parts = Split::new([self.list.clone().upcast(), content.upcast()], part);
        parts.set_vexpand(true);
        let app = Rc::downgrade(&self.app);
        parts.connect_moved(move |part| {
            if let Some(app) = app.upgrade() {
                app.settings.borrow_mut().set("diffWidth", format!("{part:.4}"));
                app.save_soon();
            }
        });
        body.append(&parts);
        let foot = gtk::Box::builder().spacing(12).build();
        self.foot.set_hexpand(true);
        foot.append(&self.foot);
        foot.append(&label(&tf("{0} next difference • {1} close", &[&"Enter", &"Esc"]), "dim"));
        body.append(&foot);
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<Versions>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        for (n, button) in self.end_buttons.iter().enumerate() {
            let own = Rc::downgrade(self);
            button.connect_clicked(move |button| {
                if let Some(own) = own.upgrade() {
                    menu::popup(&own.app, button, Some((0.0, f64::from(button.height()))), own.end_menu(n));
                }
            });
        }
        let swap = on(|w| {
            w.ends.borrow_mut().reverse();
            w.note.take();
            w.show_ends();
            w.read_list(None);
        });
        self.swap.connect_clicked(move |_| swap());
        for (n, way) in self.ways.iter().enumerate() {
            let own = Rc::downgrade(self);
            way.connect_clicked(move |_| {
                let Some(own) = own.upgrade() else { return };
                own.way.set(Some(n == 0));
                own.app.settings.borrow_mut().set("diffView", if n == 0 { "side" } else { "one" });
                own.app.save_soon();
                own.fill(None);
            });
        }
        self.files.on_select(on(|w| w.read_file(false)));
        let skip = on(|w| w.read_file(false));
        self.skip.connect_toggled(move |_| skip());
        let (previous, next) = (on(|w| w.step(true)), on(|w| w.step(false)));
        self.moves[0].connect_clicked(move |_| previous());
        self.moves[1].connect_clicked(move |_| next());
        let edit = on(|w| w.edit_file());
        self.edit.connect_clicked(move |_| edit());
        let find = on(|w| w.find());
        self.search.connect_changed(move |_| find());

        // Both versions scroll together
        for n in 0..2 {
            for (from, to) in
                [(self.side_scrolls[n].vadjustment(), self.side_scrolls[1 - n].vadjustment()), (self.side_scrolls[n].hadjustment(), self.side_scrolls[1 - n].hadjustment())]
            {
                from.connect_value_changed(glib::clone!(
                    #[weak]
                    to,
                    move |from| {
                        let value = from.value().min(to.upper() - to.page_size()).max(0.0);
                        if (to.value() - value).abs() >= 1.0 {
                            to.set_value(value);
                        }
                    }
                ));
            }
        }
        for adjustment in [self.side_scrolls[1].vadjustment(), self.one_scroll.vadjustment()] {
            let strip = self.strip.downgrade();
            adjustment.connect_value_changed(move |_| {
                if let Some(strip) = strip.upgrade() {
                    strip.queue_draw();
                }
            });
        }
        for view in self.sides.iter().chain([&self.one]) {
            let click = gtk::GestureClick::new();
            let own = Rc::downgrade(self);
            click.connect_released(move |click, _, _, y| {
                if let (Some(own), Some(view)) = (own.upgrade(), click.widget().and_downcast::<CodeView>()) {
                    own.open_fold(view.line_at(y));
                }
            });
            view.add_controller(click);
        }
        let own = Rc::downgrade(self);
        self.strip.set_draw_func(move |_, cr, width, height| {
            if let Some(own) = own.upgrade() {
                own.draw_strip(cr, f64::from(width), f64::from(height));
            }
        });
        let click = gtk::GestureClick::new();
        let own = Rc::downgrade(self);
        click.connect_pressed(move |_, _, _, y| {
            let Some(own) = own.upgrade() else { return };
            let row = (y / own.strip_height() * own.rows.get() as f64) as usize;
            if let Some(block) = own.block_near(row) {
                own.go_to(block);
            }
        });
        self.strip.add_controller(click);

        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, code, state| {
            let used = own.upgrade().is_some_and(|w| w.key(super::commands::plain_key(key, code), state));
            if used { glib::Propagation::Stop } else { glib::Propagation::Proceed }
        });
        self.window.add_controller(keys);
        let wide = on(|w| {
            if w.way.get().is_none() && w.is_side_by_side() != w.ways[0].is_active() {
                w.fill(None);
            }
        });
        self.window.connect_default_width_notify(move |_| wide());
        let own = Rc::downgrade(self);
        self.window.connect_is_active_notify(move |window| {
            if let Some(own) = own.upgrade().filter(|_| window.is_active()) {
                own.app.refresh_repo(&own.repo());
            }
        });
        // The program holds the window as long as it is open
        let own = self.clone();
        self.window.connect_close_request(move |_| {
            own.file_number.set(own.file_number.get() + 1);
            own.list_number.set(own.list_number.get() + 1);
            own.app.versions.take();
            own.app.watch_repos();
            glib::Propagation::Proceed
        });
    }

    fn key(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) -> bool {
        let ctrl = state.contains(gdk::ModifierType::CONTROL_MASK);
        let shift = state.contains(gdk::ModifierType::SHIFT_MASK);
        let focus = gtk::prelude::GtkWindowExt::focus(&self.window);
        let is_button = focus.as_ref().is_some_and(|f| f.is::<gtk::Button>() || f.is::<gtk::CheckButton>());
        let is_searching = focus.as_ref().is_some_and(|f| f.is_ancestor(&self.search));
        match key {
            gdk::Key::Return | gdk::Key::KP_Enter if is_searching => self.next_hit(shift),
            gdk::Key::Return | gdk::Key::KP_Enter if !is_button => self.step(shift),
            gdk::Key::f if ctrl => {
                self.search_line.set_visible(true);
                self.search.grab_focus();
            }
            gdk::Key::w if ctrl => self.window.close(),
            gdk::Key::Escape if self.search_line.is_visible() => {
                self.search.set_text("");
                self.search_line.set_visible(false);
                self.all_open.set(false);
                self.fill(None);
                self.focus_text();
            }
            gdk::Key::Escape => self.window.close(),
            gdk::Key::F4 => self.edit_file(),
            gdk::Key::F5 => self.app.read_whole_repo(&self.repo()),
            gdk::Key::F6 if self.list.is_visible() && !self.files.view.has_focus() && self.files.view.focus_child().is_none() => {
                self.files.view.grab_focus();
            }
            gdk::Key::F6 => self.focus_text(),
            gdk::Key::space => match focus.and_downcast::<CodeView>() {
                Some(view) => {
                    let line = view.buffer().iter_at_mark(&view.buffer().get_insert()).line();
                    self.open_fold(line as usize);
                }
                None => return false,
            },
            _ => return false,
        }
        true
    }

    fn focus_text(&self) {
        if self.ways[0].is_active() {
            self.sides[1].grab_focus()
        } else {
            self.one.grab_focus()
        };
    }

    pub fn repo(&self) -> Rc<Repo> {
        self.repo.borrow().clone()
    }

    fn desk(self: &Rc<Self>) -> Desk {
        Desk::Versions(self.clone())
    }

    pub fn say(&self, text: &str) {
        self.foot.set_text(text);
    }

    // ── The two versions ──

    fn show(self: &Rc<Self>, repo: &Rc<Repo>, asked: Asked) {
        self.repo.replace(repo.clone());
        self.ends.replace([asked.before, asked.after]);
        self.paths.replace(asked.paths);
        self.note.replace(asked.note);
        self.land.set(Land::First);
        super::viewer::set_title(&self.window, &format!("{} — {}", t("Compare Versions"), repo.name()));
        self.show_ends();
        self.ways[usize::from(!self.is_side_by_side())].set_active(true);
        self.read_list(asked.file);
        self.recent.take();
        let own = self.clone();
        let Some(repository) = self.app.repository(repo) else { return };
        spawn(async move {
            let read = move || repository.log(&Filter::default()).and_then(|mut log| log.next(RECENT));
            if let Ok(Ok(list)) = gio::spawn_blocking(read).await {
                own.recent.replace(list.into_iter().map(|c| c.0).collect());
            }
        });
    }

    fn show_ends(&self) {
        let ends = self.ends.borrow();
        for (button, end) in self.end_buttons.iter().zip(ends.iter()) {
            let line = gtk::Box::builder().spacing(8).build();
            line.append(&Icon::new(end.symbol, 15));
            line.append(&gtk::Label::builder().label(&end.name).ellipsize(gtk::pango::EllipsizeMode::End).max_width_chars(34).build());
            line.append(&Icon::new("down", 12));
            button.set_child(Some(&line));
            button.set_tooltip_text(Some(&end.name));
        }
        let note = self.note.borrow();
        self.foot.set_text(&if note.is_empty() { tf("On the left {0}, on the right {1}", &[&ends[0].name, &ends[1].name]) } else { note.clone() });
    }

    fn end_menu(self: &Rc<Self>, n: usize) -> Vec<Entry> {
        let entry = |end: End| {
            let (one, two, own) = (self.clone(), self.clone(), end.clone());
            Entry::Choice(Choice { symbol: end.symbol, ..Choice::new(end.name.clone(), move || one.ends.borrow()[n] == own, move || two.set_end(n, end.clone())) })
        };
        let refs: Rc<Refs> = self.repo().refs.borrow().clone();
        let mut list = vec![entry(End::disk()), entry(End::last()), Entry::Line];
        let mut group = |symbol: &'static str, title: &str, ends: Vec<End>| {
            if !ends.is_empty() {
                list.push(Entry::Group(symbol, title.into(), ends.into_iter().take(MOST_NAMES).map(entry).collect()));
            }
        };
        group("gitWindow", t("Branches"), refs.here.iter().map(|b| End::named(&b.last.id, "gitWindow", &b.name)).collect());
        let on_server = |b: &margib_core::git::branches::Branch| End::named(&b.last.id, "cloud", format!("{}/{}", b.remote.as_deref().unwrap_or_default(), b.name));
        group("cloud", t("On the Server"), refs.server.iter().map(on_server).collect());
        group("tags", t("Tags|git"), refs.tags.iter().map(|tag| End::named(&tag.last.id, "tags", &tag.name)).collect());
        group("gitHistory", t("Latest Commits"), self.recent.borrow().iter().map(End::commit).collect());
        list.push(Entry::Line);
        let own = self.clone();
        list.push(Entry::Choice(Choice { symbol: "checksums", ..Choice::new(t("Identifier or Name…"), || false, move || own.ask_end(n)) }));
        list
    }

    fn set_end(self: &Rc<Self>, n: usize, end: End) {
        let mut ends = self.ends.borrow_mut();
        // The disk is there only once
        if end.version == Version::Disk && ends[1 - n].version == Version::Disk {
            ends[1 - n] = End::last();
        }
        ends[n] = end;
        drop(ends);
        self.note.take();
        self.show_ends();
        self.read_list(None);
    }

    fn ask_end(self: &Rc<Self>, n: usize) {
        let own = self.clone();
        spawn(async move {
            let title = t("Compare Versions");
            let mut typed = String::new();
            loop {
                let empty = |name: &str| name.is_empty().then(|| t("Enter a name.").to_string());
                let Some(name) = dialogs::ask(&own.window, title, t("The identifier of a commit, or the name of a branch or a tag:"), &typed, t("Choose"), -1, empty).await else {
                    return;
                };
                let asked = name.clone();
                let Some(found) = own.app.run_git(&own.desk(), &own.repo(), title, None, move |r, _| r.find_commit(&asked)).await else { return };
                if let Some(id) = found {
                    let name = if id.starts_with(&name) { short(&id).to_string() } else { name };
                    return own.set_end(n, End::named(&id, "gitHistory", name));
                }
                dialogs::info(&own.window, title, &tf("There is no {0} in this repository.", &[&name]));
                typed = name;
            }
        });
    }

    // ── Files ──

    /// The repository was read again; what is recorded for good does not change.
    pub fn refresh(self: &Rc<Self>) {
        if self.ends.borrow().iter().any(|e| matches!(e.version, Version::Disk | Version::Last)) {
            self.read_list(None);
        }
    }

    fn versions(&self) -> [Version; 2] {
        self.ends.borrow().each_ref().map(|e| e.version.clone())
    }

    fn read_list(self: &Rc<Self>, wanted: Option<PathBuf>) {
        self.list_number.set(self.list_number.get() + 1);
        let (own, number) = (self.clone(), self.list_number.get());
        let ([before, after], paths) = (self.versions(), self.paths.borrow().clone());
        spawn(async move {
            let read = move |r: &Repository, _: &margib_core::Cancel| r.compare_files(&before, &after, &paths);
            let Some(files) = own.app.run_git(&own.desk(), &own.repo(), t("Compare Versions"), None, read).await else { return };
            if own.list_number.get() != number {
                return;
            }
            own.count.set_text(&tf("Changed files: {0}", &[&files.len()]));
            own.list.set_visible(files.len() > 1);
            if files.len() < 2 {
                own.focus_text();
            }
            let is_same = own.files.list.borrow().len() == files.len() && own.files.list.borrow().iter().zip(&files).all(|(a, b)| a.change == b.0 && a.counts == b.1);
            if is_same && wanted.is_none() && !files.is_empty() {
                return own.read_file(true);
            }
            own.files.set(
                files.into_iter().map(|(change, counts)| File { change, checked: Cell::new(false), is_part: Cell::new(false), doubt: String::new(), counts }).collect(),
                wanted.as_deref(),
            );
        });
    }

    /// With `again` it is the same file, which may have changed meanwhile.
    fn read_file(self: &Rc<Self>, again: bool) {
        self.file_number.set(self.file_number.get() + 1);
        let Some(change) = self.files.current() else {
            self.shown.take();
            self.clear();
            self.name.set_text("");
            self.skip.set_visible(false);
            self.edit.set_visible(false);
            return self.say_instead(t("There are no differences."));
        };
        let Some(repository) = self.app.repository(&self.repo()) else { return };
        let (own, number, versions, skip) = (self.clone(), self.file_number.get(), self.versions(), self.skip.is_active());
        spawn(async move {
            let asked = change.clone();
            let result = beside(move || read(&repository, &versions, &asked, skip)).await;
            if own.file_number.get() != number {
                return;
            }
            let was = own.shown.replace(Some(change.clone()));
            let is_same = again || was.is_some_and(|c| c.path == change.path);
            own.name.set_text(&change.path.to_string_lossy());
            match result {
                Some(Ok(read)) => own.show_file(&change, read, is_same),
                _ => {
                    own.clear();
                    own.say_instead(t("Git could not do it."));
                }
            }
        });
    }

    fn can_edit(&self, change: &Change) -> bool {
        let gone = if self.ends.borrow()[0].version == Version::Disk { Sign::New } else { Sign::Deleted };
        self.versions().contains(&Version::Disk) && change.sign != gone && !change.is_folder
    }

    fn edit_file(self: &Rc<Self>) {
        if let Some(change) = self.files.current().filter(|c| self.edit.is_visible() && self.can_edit(c)) {
            self.app.view_file(&self.repo().place.root.join(&change.path), true);
        }
    }

    fn clear(&self) {
        self.comparison.take();
        self.pieces.borrow_mut().clear();
        self.blocks.borrow_mut().clear();
        self.rows.set(0);
        self.added.set_text("");
        self.removed.set_text("");
        self.show_place();
    }

    fn say_instead(&self, text: &str) {
        self.message.set_text(text);
        self.pages.set_visible_child_name("message");
        self.strip.set_visible(false);
    }

    fn show_file(self: &Rc<Self>, change: &Change, read: Read, is_same: bool) {
        let sizes = |contents: &[Content; 2]| contents.each_ref().map(|c| if c.is_missing { t("There is no such file").to_string() } else { size_text(c.size as i64) });
        let is_text = matches!(read, Read::Text(_));
        self.skip.set_visible(is_text);
        self.edit.set_visible(is_text && self.can_edit(change));
        match read {
            Read::Text(comparison) => {
                let (added, removed) = comparison.counts;
                let is_empty = comparison.blocks.is_empty();
                let has_moved = self.comparison.borrow().blocks.len() != comparison.blocks.len();
                self.comparison.replace(Rc::new(comparison));
                self.added.set_text(&if added > 0 { format!("+{added}") } else { String::new() });
                self.removed.set_text(&if removed > 0 { format!("−{removed}") } else { String::new() });
                if is_empty {
                    self.clear();
                    return self.say_instead(t(match change.sign {
                        _ if change.is_folder => "This folder is a repository of its own.",
                        _ if self.skip.is_active() => "Only spaces differ.",
                        Sign::Renamed => "Only the name has changed.",
                        Sign::New | Sign::Deleted => "The file is empty.",
                        _ => "The contents are the same. Only the permissions or the ends of lines have changed.",
                    }));
                }
                if !is_same {
                    self.opened.borrow_mut().clear();
                    self.all_open.set(!self.search.text().is_empty());
                }
                let place = (is_same && !has_moved).then(|| self.scroll().vadjustment().value());
                self.fill(place);
                if place.is_none() {
                    let last = self.blocks.borrow().len().saturating_sub(1);
                    self.go_to(if self.land.replace(Land::First) == Land::Last { last } else { 0 });
                }
            }
            Read::Pictures(textures, contents) => {
                self.clear();
                for ((picture, note), (texture, size)) in self.pictures.iter().zip(&self.picture_notes).zip(textures.into_iter().zip(sizes(&contents))) {
                    note.set_text(&texture.as_ref().map_or(size.clone(), |(_, w, h)| format!("{w} × {h} • {size}")));
                    picture.set_paintable(texture.map(|t| t.0).as_ref());
                }
                self.pages.set_visible_child_name("pictures");
                self.strip.set_visible(false);
            }
            Read::Other(contents) => {
                self.clear();
                let [before, after] = sizes(&contents);
                self.say_instead(&if contents.iter().any(|c| c.size > LARGEST) {
                    tf("The file is too large to be compared here. Before: {0}, after: {1}.", &[&before, &after])
                } else {
                    tf("This is not a text file. Size before: {0}, now: {1}.", &[&before, &after])
                });
            }
        }
    }

    // ── The text ──

    fn is_side_by_side(&self) -> bool {
        self.way.get().unwrap_or(self.window.default_width() >= WIDE)
    }

    fn scroll(&self) -> &gtk::ScrolledWindow {
        if self.ways[0].is_active() { &self.side_scrolls[1] } else { &self.one_scroll }
    }

    /// Puts the comparison on the screen. Without a place the present difference is shown again.
    fn fill(self: &Rc<Self>, place: Option<f64>) {
        let is_side = self.is_side_by_side();
        self.ways[usize::from(!is_side)].set_active(true);
        let comparison = self.comparison.borrow().clone();
        if comparison.lines.is_empty() {
            return;
        }
        let opened = self.opened.borrow().clone();
        let pieces = comparison.pieces(|start| self.all_open.get() || opened.contains(&start));
        let fold = |range: &Range<usize>| tf("Show {0} equal lines", &[&range.len()]);
        let gap = || Row { kind: Kind::Gap, old: None, new: None, words: Vec::new(), before: Some(Default::default()) };
        let row = |line: usize, n: usize| {
            let side = &comparison.lines[line][n];
            let (old, new) = if n == 0 { (side.number, None) } else { (None, side.number) };
            Row { kind: side.kind, old, new, words: side.words.clone(), before: Some(side.before.clone()) }
        };
        let mut blocks: Vec<Range<usize>> = Vec::new();
        if is_side {
            for (n, view) in self.sides.iter().enumerate() {
                let texts: Vec<_> = pieces.iter().map(|p| if let Piece::Line(line) = p { comparison.lines[*line][n].text.clone() } else { String::new() }).collect();
                let texts = texts.into_iter().zip(&pieces).map(|(text, p)| if let Piece::Fold(range) = p { fold(range) } else { text });
                let rows = pieces.iter().map(|p| if let Piece::Line(line) = p { row(*line, n) } else { gap() }).collect();
                put(view, &comparison, &texts.collect::<Vec<_>>());
                view.set_side(rows);
            }
            let mut at = 0;
            for block in &comparison.blocks {
                at += pieces[at..].iter().position(|p| *p == Piece::Line(block.start)).unwrap_or(0);
                blocks.push(at..at + block.len());
            }
            self.rows.set(pieces.len());
        } else {
            let (mut texts, mut rows) = (Vec::new(), Vec::new());
            let mut waiting = comparison.blocks.iter().peekable();
            for piece in &pieces {
                match piece {
                    Piece::Fold(range) => {
                        texts.push(fold(range));
                        rows.push(gap());
                    }
                    Piece::Line(line) if comparison.lines[*line][0].kind == Kind::Same => {
                        texts.push(comparison.lines[*line][1].text.clone());
                        rows.push(Row { old: comparison.lines[*line][0].number, ..row(*line, 1) });
                    }
                    // All that was removed stands before what came in its place
                    Piece::Line(line) => {
                        let Some(block) = waiting.next_if(|b| b.start == *line) else { continue };
                        let start = rows.len();
                        for n in 0..2 {
                            for line in block.clone().filter(|l| comparison.lines[*l][n].kind != Kind::Missing) {
                                texts.push(comparison.lines[line][n].text.clone());
                                rows.push(row(line, n));
                            }
                        }
                        blocks.push(start..rows.len());
                    }
                }
            }
            put(&self.one, &comparison, &texts);
            self.rows.set(rows.len());
            self.one.set_rows(rows);
        }
        self.pieces.replace(pieces);
        self.blocks.replace(blocks);
        self.pages.set_visible_child_name(if is_side { "side" } else { "one" });
        self.strip.set_visible(true);
        self.strip.queue_draw();
        self.find();
        match place {
            Some(place) => {
                self.show_place();
                let adjustment = self.scroll().vadjustment();
                glib::idle_add_local_once(move || adjustment.set_value(place));
            }
            None => self.go_to(self.current.get()),
        }
    }

    /// Opens the fold at a row of the screen.
    fn open_fold(self: &Rc<Self>, row: usize) {
        // In one column the rows are not the pieces, but folds follow each other in the same order
        let start = {
            let is_fold = |p: &&Piece| matches!(p, Piece::Fold(_));
            let pieces = self.pieces.borrow();
            if self.ways[0].is_active() {
                pieces.get(row).filter(is_fold).cloned()
            } else {
                let buffer = self.one.buffer();
                let blocks = self.blocks.borrow();
                // Rows before this one that belong to differences, against the pieces that they stand for
                let shift: isize =
                    blocks.iter().zip(&self.comparison.borrow().blocks).filter(|(b, _)| b.end <= row).map(|(b, lines)| lines.len() as isize - b.len() as isize).sum();
                let is_there = (row as i32) < buffer.line_count();
                usize::try_from(row as isize + shift).ok().filter(|_| is_there).and_then(|at| pieces.get(at)).filter(is_fold).cloned()
            }
        };
        if let Some(Piece::Fold(range)) = start {
            self.opened.borrow_mut().insert(range.start);
            self.fill(Some(self.scroll().vadjustment().value()));
        }
    }

    // ── From one difference to the next ──

    fn go_to(&self, block: usize) {
        let Some(range) = self.blocks.borrow().get(block).cloned() else { return self.show_place() };
        self.current.set(block);
        self.show_place();
        if self.ways[0].is_active() {
            self.sides[1].show_line(range.start);
        } else {
            self.one.show_line(range.start);
        }
    }

    fn block_near(&self, row: usize) -> Option<usize> {
        let far = |b: &Range<usize>| if b.contains(&row) { 0 } else { b.start.abs_diff(row).min(b.end.abs_diff(row)) + 1 };
        self.blocks.borrow().iter().enumerate().min_by_key(|(_, b)| far(b)).map(|b| b.0)
    }

    /// The next difference, also in the next file.
    fn step(self: &Rc<Self>, back: bool) {
        let (now, count) = (self.current.get(), self.blocks.borrow().len());
        match (back, now) {
            (false, now) if now + 1 < count => self.go_to(now + 1),
            (true, now) if now > 0 && count > 0 => self.go_to(now - 1),
            _ => {
                self.land.set(if back { Land::Last } else { Land::First });
                if !self.files.step(back) {
                    self.land.set(Land::First);
                }
            }
        }
    }

    fn show_place(&self) {
        let blocks = self.blocks.borrow();
        let now = self.current.get().min(blocks.len().saturating_sub(1));
        self.current.set(now);
        let (short, whole) =
            if blocks.is_empty() { Default::default() } else { (format!("{} / {}", now + 1, blocks.len()), tf("Difference {0} of {1}", &[&(now + 1), &blocks.len()])) };
        self.place.set_text(&short);
        self.place.set_tooltip_text(Some(&whole).filter(|w| !w.is_empty()).map(String::as_str));
        self.place.update_property(&[gtk::accessible::Property::Label(&whole)]);
        let current = blocks.get(now).cloned().unwrap_or(0..0);
        self.sides.iter().chain([&self.one]).for_each(|v| v.set_current(current.clone()));
        self.moves.iter().for_each(|m| m.set_visible(self.files.current().is_some()));
        let (list, at) = (self.files.list.borrow().len(), self.files.position());
        self.moves[0].set_sensitive(now > 0 || at > 0);
        self.moves[1].set_sensitive(now + 1 < blocks.len() || at + 1 < list);
        self.strip.queue_draw();
    }

    /// The part of the strip that stands for the whole text. In a short text the marks are beside their lines.
    fn strip_height(&self) -> f64 {
        let view = if self.ways[0].is_active() { &self.sides[1] } else { &self.one };
        let end = view.iter_location(&view.buffer().end_iter());
        f64::from(self.strip.height().min(end.y() + end.height() + view.top_margin()).max(1))
    }

    fn draw_strip(&self, cr: &gtk::cairo::Context, width: f64, height: f64) {
        let theme = theme();
        let c = &theme.color;
        let rows = self.rows.get().max(1) as f64;
        let adjustment = self.scroll().vadjustment();
        if adjustment.upper() > adjustment.page_size() {
            let y = adjustment.value() / adjustment.upper() * height;
            cr.set_source_color(&rgba(c.stripe));
            cr.rectangle(0.0, y, width, adjustment.page_size() / adjustment.upper() * height);
            let _ = cr.fill();
        }
        let whole = self.strip_height();
        for (n, block) in self.blocks.borrow().iter().enumerate() {
            let (from, to) = (block.start as f64 / rows * whole, block.end as f64 / rows * whole);
            cr.set_source_color(&rgba(if n == self.current.get() { c.accent } else { c.warn }));
            cr.rectangle(3.0, from, width - 6.0, (to - from).max(4.0));
            let _ = cr.fill();
        }
    }

    // ── Searching ──

    fn find(self: &Rc<Self>) {
        let wanted = self.search.text().to_lowercase();
        let has_text = !wanted.is_empty();
        // What is hidden is searched as well
        if has_text && !self.all_open.replace(true) && self.pieces.borrow().iter().any(|p| matches!(p, Piece::Fold(_))) {
            return self.fill(Some(self.scroll().vadjustment().value()));
        }
        let views: Vec<&CodeView> = if self.ways[0].is_active() { self.sides.iter().collect() } else { vec![&self.one] };
        let mut all = Vec::new();
        for (n, view) in views.iter().enumerate() {
            let mut found: Vec<Span> = Vec::new();
            let mut start = 0;
            for (row, line) in view.text().split('\n').enumerate() {
                if has_text {
                    for at in hits(line, &wanted) {
                        let span = start + at.start..start + at.end;
                        all.push((n, span.clone(), row));
                        found.push(span);
                    }
                }
                start += line.chars().count() as i32 + 1;
            }
            view.set_found(found);
        }
        all.sort_by_key(|(n, span, row)| (*row, *n, span.start));
        self.found.replace(all);
        self.found_at.set(usize::MAX);
        self.show_found();
    }

    fn show_found(&self) {
        let (count, at) = (self.found.borrow().len(), self.found_at.get());
        self.found_label.set_text(&match (count, at) {
            _ if self.search.text().is_empty() => String::new(),
            (0, _) => t("Nothing found").into(),
            (_, usize::MAX) => count.to_string(),
            _ => tf("{0} of {1}", &[&(at + 1), &count]),
        });
    }

    fn next_hit(&self, back: bool) {
        let found = self.found.borrow();
        if found.is_empty() {
            return;
        }
        let at = match (self.found_at.get(), back) {
            (usize::MAX, _) => 0,
            (0, true) => found.len() - 1,
            (at, true) => at - 1,
            (at, false) => (at + 1) % found.len(),
        };
        self.found_at.set(at);
        let (n, span, row) = &found[at];
        // When the search ends, the window stays near this place
        self.current.set(self.block_near(*row).unwrap_or(0));
        self.show_place();
        // Only one hit is the present one
        self.sides.iter().for_each(|v| v.select(&(0..0)));
        if self.ways[0].is_active() { &self.sides[*n] } else { &self.one }.show_place(span);
        self.show_found();
    }
}

/// Places of a text in a line, counted in characters, whatever the size of the letters.
fn hits(line: &str, wanted: &str) -> Vec<Range<i32>> {
    // A letter can become two when it gets smaller, so each keeps the place that it came from
    let small: Vec<(char, i32)> = line.chars().enumerate().flat_map(|(n, c)| c.to_lowercase().map(move |c| (c, n as i32))).collect();
    let wanted: Vec<char> = wanted.chars().collect();
    let mut found = Vec::new();
    let mut at = 0;
    while at + wanted.len() <= small.len() {
        if small[at..].iter().zip(&wanted).all(|(a, b)| a.0 == *b) {
            found.push(small[at].1..small[at + wanted.len() - 1].1 + 1);
            at += wanted.len();
        } else {
            at += 1;
        }
    }
    found
}

fn put(view: &CodeView, comparison: &Comparison, texts: &[String]) {
    view.set_language(None);
    view.buffer().set_text(&texts.join("\n"));
    view.set_language(comparison.language.and_then(syntax::language));
}

type Job = Box<dyn FnOnce() + Send>;

/// Runs something in the one thread that compares versions. It keeps its own table of languages, which every thread of
/// the pool would have to read again.
async fn beside<T: Send + 'static>(run: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    static JOBS: LazyLock<mpsc::Sender<Job>> = LazyLock::new(|| {
        let (jobs, waiting) = mpsc::channel::<Job>();
        std::thread::spawn(move || waiting.into_iter().for_each(|job| job()));
        jobs
    });
    let (answer, result) = futures_channel::oneshot::channel();
    let job = move || {
        let _ = answer.send(run());
    };
    JOBS.send(Box::new(job)).ok()?;
    result.await.ok()
}

/// Reads both versions of a file. The name can be another one in the older of them.
fn read(repository: &Repository, versions: &[Version; 2], change: &Change, skip_spaces: bool) -> margib_core::git::Result<Read> {
    let is_picture = kind_of(&change.path) == margib_core::theme::Kind::Img;
    let most = if is_picture { LARGEST_PICTURE } else { LARGEST } + 1;
    let content = |n: usize| {
        let path = change.from.as_deref().filter(|_| n == 0).unwrap_or(&change.path);
        let is_absent = change.is_folder || matches!((change.sign, n), (Sign::New, 0) | (Sign::Deleted, 1));
        if is_absent { Ok(Content { is_missing: true, ..Content::default() }) } else { repository.content(&versions[n], path, most) }
    };
    let contents = [content(0)?, content(1)?];
    if is_picture {
        let pictures = contents.each_ref().map(|c| if c.is_missing || c.size > LARGEST_PICTURE { None } else { pictures::load_bytes(&c.bytes, PICTURE) });
        if pictures.iter().any(Option::is_some) {
            return Ok(Read::Pictures(pictures, contents));
        }
    }
    if !contents.iter().all(Content::is_text) {
        return Ok(Read::Other(contents));
    }
    let name = change.path.file_name().unwrap_or_default().to_string_lossy();
    Ok(Read::Text(Comparison::new(contents, &name, skip_spaces)))
}
