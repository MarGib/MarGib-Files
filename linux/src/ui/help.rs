//! The window with the manual: topics on the left, the chosen one on the right.

use super::commands::{self, Command, MENUS, show_keys};
use super::menu::Entry;
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::manual::{self, Line, Piece, Topic, pieces};
use margib_core::text::{manual, plain, t};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

pub struct Help {
    app: Rc<App>,
    window: gtk::Window,
    search: gtk::Entry,
    contents: gtk::Box,
    page: gtk::Box,
    scroll: gtk::ScrolledWindow,
    topics: Vec<Topic>,
    /// The topics on the left now, by their numbers
    rows: RefCell<Vec<(usize, gtk::Button)>>,
    shown: Cell<usize>,
}

const SIDE: i32 = 250;
const NAMES: i32 = 250;

/// Opens the manual, at a topic when one is given.
pub fn show(app: &Rc<App>, topic: Option<&str>) {
    let open = app.help.borrow().clone();
    let help = open.unwrap_or_else(|| Help::open(app));
    if let Some(n) = topic.and_then(|id| help.topics.iter().position(|t| t.id == id)) {
        help.search.set_text("");
        help.turn_to(n);
    }
    help.window.present();
}

/// The same place again after the language has changed.
pub fn reopen(app: &Rc<App>) {
    let old = app.help.borrow().clone();
    if let Some(old) = old {
        let id = old.topics[old.shown.get()].id;
        old.window.close();
        show(app, Some(id));
    }
}

fn column(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Vertical, spacing)
}

/// Whether this version has anything of what the topic is about.
fn is_there(topic: &Topic) -> bool {
    let mut commands = topic.lines.iter().filter_map(|l| if let Line::Command(id, _) = l { Some(id) } else { None }).peekable();
    commands.peek().is_none() || commands.any(|id| commands::find(id).is_some())
}

impl Help {
    fn open(app: &Rc<App>) -> Rc<Help> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, t("MarGib Files Help"), 1000.min(screen.width() - 60));
        window.set_default_height(720.min(screen.height() - 90));
        window.set_resizable(true);
        window.set_size_request(640, 320);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        body.set_spacing(0);
        body.set_orientation(gtk::Orientation::Horizontal);
        body.add_css_class("manual");

        let side = column(8);
        side.add_css_class("topics");
        side.set_size_request(SIDE, -1);
        let search = gtk::Entry::builder().placeholder_text(plain("Search")).css_classes(["field"]).build();
        let contents = column(0);
        side.append(&search);
        side.append(&gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).child(&contents).build());
        body.append(&side);
        let page = column(0);
        page.add_css_class("page-of-manual");
        let scroll = gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).hexpand(true).vexpand(true).child(&page).build();
        body.append(&scroll);

        let topics = manual::topics(manual()).into_iter().filter(is_there).collect();
        let help = Rc::new(Help { app: app.clone(), window, search, contents, page, scroll, topics, rows: Default::default(), shown: Cell::new(0) });
        help.list_topics();
        help.watch();
        *app.help.borrow_mut() = Some(help.clone());
        help.search.grab_focus();
        help
    }

    fn watch(self: &Rc<Self>) {
        let own = Rc::downgrade(self);
        self.search.connect_changed(move |_| {
            if let Some(help) = own.upgrade() {
                help.list_topics();
            }
        });
        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, code, mods| {
            let Some(help) = own.upgrade() else { return glib::Propagation::Proceed };
            let by_page = |down: bool| {
                let place = help.scroll.vadjustment();
                place.set_value(place.value() + (place.page_size() - 40.0) * if down { 1.0 } else { -1.0 });
            };
            match commands::plain_key(key, code) {
                gdk::Key::Up => help.step(-1),
                gdk::Key::Down => help.step(1),
                gdk::Key::Page_Up => by_page(false),
                gdk::Key::Page_Down => by_page(true),
                gdk::Key::f if mods.contains(gdk::ModifierType::CONTROL_MASK) => drop(help.search.grab_focus()),
                gdk::Key::w if mods.contains(gdk::ModifierType::CONTROL_MASK) => help.window.close(),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.window.add_controller(keys);
        let app = self.app.clone();
        self.window.connect_close_request(move |_| {
            app.help.take();
            glib::Propagation::Proceed
        });
    }

    fn step(self: &Rc<Self>, by: isize) {
        let next = {
            let rows = self.rows.borrow();
            let now = rows.iter().position(|r| r.0 == self.shown.get()).unwrap_or(0);
            rows.get(now.saturating_add_signed(by).min(rows.len().saturating_sub(1))).map(|r| r.0)
        };
        if let Some(n) = next {
            self.turn_to(n);
        }
    }

    // ── Contents ──

    /// Topics with all the words that were typed.
    fn list_topics(self: &Rc<Self>) {
        while let Some(child) = self.contents.first_child() {
            self.contents.remove(&child);
        }
        self.rows.borrow_mut().clear();
        let typed = self.search.text().to_lowercase();
        let words: Vec<_> = typed.split_whitespace().collect();
        let mut group = "";
        for (n, topic) in self.topics.iter().enumerate() {
            if !words.is_empty() {
                let text = self.plain_text(topic).to_lowercase();
                if !words.iter().all(|w| text.contains(w)) {
                    continue;
                }
            }
            if topic.group != group {
                group = topic.group;
                self.contents.append(&label(group, "heading"));
            }
            let row = gtk::Button::builder().child(&label(topic.title, "name")).css_classes(["place"]).focusable(false).build();
            let own = Rc::downgrade(self);
            row.connect_clicked(move |_| {
                if let Some(help) = own.upgrade() {
                    help.turn_to(n);
                }
            });
            self.contents.append(&row);
            self.rows.borrow_mut().push((n, row));
        }
        let first = {
            let rows = self.rows.borrow();
            rows.iter().find(|r| r.0 == self.shown.get()).or(rows.first()).map(|r| r.0)
        };
        match first {
            Some(n) => self.turn_to(n),
            None => self.contents.append(&label(t("Nothing found"), "note")),
        }
    }

    /// Everything that can be found in a topic.
    fn plain_text(&self, topic: &Topic) -> String {
        let mut text = topic.title.to_string();
        let mut add = |line: &'static str| {
            text.push(' ');
            for piece in pieces(line) {
                text += &match piece {
                    Piece::Text(text) | Piece::Bold(text) => text.to_string(),
                    Piece::Keys(keys) => show_keys(keys),
                    Piece::Label(key) => plain(key).to_string(),
                    Piece::KeysOf(id) => keys_of(id),
                };
            }
        };
        let mut names = Vec::new();
        for line in &topic.lines {
            match line {
                Line::Text(line) | Line::Tip(line) | Line::Item(_, line) => add(line),
                Line::Row(left, right) => [left, right].into_iter().for_each(|l| add(l)),
                Line::Command(id, meaning) => {
                    add(meaning);
                    names.extend(commands::find(id));
                }
                Line::AllKeys => names.extend(self.all_keys().into_iter().flat_map(|m| m.1)),
                Line::About => {}
            }
        }
        for command in names {
            text += &format!(" {} {}", command.title(&self.app), all_keys_of(command).join(" "));
        }
        text
    }

    // ── A topic ──

    fn turn_to(self: &Rc<Self>, n: usize) {
        self.shown.set(n);
        for (of, row) in self.rows.borrow().iter() {
            row.set_css_classes(if *of == n { &["place", "current"] } else { &["place"] });
            if *of == n {
                self.bring_into_view(row);
            }
        }
        while let Some(child) = self.page.first_child() {
            self.page.remove(&child);
        }
        let topic = &self.topics[n];
        self.page.append(&line_label(&glib::markup_escape_text(topic.title), "topic"));
        let mut table: Option<gtk::Grid> = None;
        for line in &topic.lines {
            match line {
                Line::Row(left, right) => self.add_row(&mut table, &markup(left), &markup(right)),
                Line::Command(id, meaning) => {
                    // A command that this version does not have is left out
                    let Some(command) = commands::find(id) else { continue };
                    let mut name = bold(command.title(&self.app).trim_end_matches('…'));
                    if !command.keys.is_empty() {
                        name += &format!("   {}", cap(&show_keys(command.first_key())));
                    }
                    self.add_row(&mut table, &name, &markup(meaning));
                }
                Line::Text(text) => {
                    table = None;
                    self.page.append(&line_label(&markup(text), "said"));
                }
                Line::Tip(text) => {
                    table = None;
                    self.page.append(&line_label(&markup(text), "tip"));
                }
                Line::Item(mark, text) => {
                    table = None;
                    let item = gtk::Box::builder().css_classes(["item"]).build();
                    item.append(&gtk::Label::builder().label(*mark).css_classes(["mark"]).width_request(24).xalign(0.0).valign(gtk::Align::Start).build());
                    item.append(&line_label(&markup(text), ""));
                    self.page.append(&item);
                }
                Line::AllKeys => {
                    self.page.append(&label(t("In the list of files"), "group"));
                    let mut table = None;
                    for (title, keys) in LIST_KEYS {
                        let keys: Vec<_> = keys.split(' ').map(|k| cap(&show_keys(k))).collect();
                        self.add_row(&mut table, &bold(t(title).trim_end_matches('…')), &keys.join("   "));
                    }
                    for (menu, commands) in self.all_keys() {
                        self.page.append(&label(plain(menu), "group"));
                        let mut table = None;
                        for command in commands {
                            let keys: Vec<_> = all_keys_of(command).iter().map(|k| cap(k)).collect();
                            self.add_row(&mut table, &bold(command.title(&self.app).trim_end_matches('…')), &keys.join("   "));
                        }
                    }
                }
                Line::About => self.page.append(&dialogs::author(&self.app)),
            }
        }
        self.scroll.vadjustment().set_value(0.0);
    }

    fn add_row(&self, table: &mut Option<gtk::Grid>, left: &str, right: &str) {
        let table = table.get_or_insert_with(|| {
            let grid = gtk::Grid::builder().css_classes(["facts"]).build();
            self.page.append(&grid);
            grid
        });
        let mut row = 0;
        while table.child_at(0, row).is_some() {
            row += 1;
        }
        let name = line_label(left, "fact");
        name.set_hexpand(false);
        name.set_size_request(NAMES, -1);
        name.set_max_width_chars(1);
        name.set_valign(gtk::Align::Fill);
        name.set_yalign(0.0);
        let meaning = line_label(right, "fact");
        meaning.set_yalign(0.0);
        meaning.add_css_class("meaning");
        table.attach(&name, 0, row, 1, 1);
        table.attach(&meaning, 1, row, 1, 1);
    }

    /// The list on the left follows the arrow keys.
    fn bring_into_view(&self, row: &gtk::Button) {
        let Some(scroll) = self.contents.ancestor(gtk::ScrolledWindow::static_type()).and_downcast::<gtk::ScrolledWindow>() else { return };
        let Some(bounds) = row.compute_bounds(&self.contents) else { return };
        let (top, bottom) = (f64::from(bounds.y()), f64::from(bounds.y() + bounds.height()));
        scroll.vadjustment().clamp_page(top - 30.0, bottom + 8.0);
    }

    /// Every command that has keys, in the order of the menus.
    fn all_keys(&self) -> Vec<(&'static str, Vec<&'static Command>)> {
        fn collect(entries: Vec<Entry>, found: &mut Vec<&'static Command>) {
            for entry in entries {
                match entry {
                    Entry::Command(command) if !command.keys.is_empty() => found.push(command),
                    Entry::Group(_, _, inside) => collect(inside, found),
                    _ => {}
                }
            }
        }
        let menus = MENUS.map(|menu| {
            let mut found = Vec::new();
            collect(commands::menu(&self.app, menu), &mut found);
            (menu, found)
        });
        menus.into_iter().filter(|m| !m.1.is_empty()).collect()
    }
}

// ── Texts ──

/// Keys that work only in the list and are in no menu.
const LIST_KEYS: [(&str, &str); 4] = [("Mark and go down", "Insert Shift+Space"), ("Select by Pattern…", "+"), ("Deselect by Pattern…", "−"), ("Invert Selection", "*")];

fn all_keys_of(command: &Command) -> Vec<String> {
    command.keys.split(' ').filter(|k| !k.is_empty()).map(show_keys).collect()
}

fn keys_of(id: &str) -> String {
    if id == "mark" {
        // Many laptops have no key Insert
        return format!("Insert, {}", show_keys("Shift+Space"));
    }
    show_keys(match id {
        "space" => "Space",
        id => commands::find(id).map_or("", Command::first_key),
    })
}

fn line_label(markup: &str, class: &str) -> gtk::Label {
    let line = gtk::Label::builder().wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).xalign(0.0).hexpand(true).max_width_chars(20).build();
    line.set_markup(markup);
    if !class.is_empty() {
        line.add_css_class(class);
    }
    line
}

fn bold(text: &str) -> String {
    format!("<span weight=\"600\">{}</span>", glib::markup_escape_text(text))
}

/// Keys look like keys. The gray lets the color of any theme through.
fn cap(keys: &str) -> String {
    format!("<span background=\"#808080\" background_alpha=\"24%\" size=\"92%\" allow_breaks=\"false\">\u{2009}\u{2009}{}\u{2009}\u{2009}</span>", glib::markup_escape_text(keys))
}

fn markup(line: &'static str) -> String {
    let one = |piece| match piece {
        Piece::Text(text) => glib::markup_escape_text(text).into(),
        Piece::Bold(text) => bold(text),
        Piece::Keys(keys) => cap(&show_keys(keys)),
        Piece::Label(key) => bold(plain(key)),
        Piece::KeysOf(id) => cap(&keys_of(id)),
    };
    pieces(line).into_iter().map(one).collect()
}
