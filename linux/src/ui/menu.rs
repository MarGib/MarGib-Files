//! Menus with symbols, check marks and submenus. They are made anew each time they open, so names and marks fit the moment.

use super::App;
use super::commands::{self, Command};
use super::icons::{Icon, dot};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::text::t;
use std::cell::RefCell;
use std::rc::Rc;

pub enum Entry {
    Line,
    Command(&'static Command),
    /// A command under another name
    Renamed(&'static Command, &'static str),
    Choice(Choice),
    /// Symbol, title and what is inside
    Group(&'static str, String, Vec<Entry>),
}

pub struct Choice {
    pub title: String,
    pub symbol: &'static str,
    pub dot: Vec<gdk::RGBA>,
    pub is_on: Rc<dyn Fn() -> bool>,
    pub run: Rc<dyn Fn()>,
    /// The menu stays open, for choosing several things
    pub stays: bool,
}

impl Choice {
    pub fn new(title: impl Into<String>, is_on: impl Fn() -> bool + 'static, run: impl Fn() + 'static) -> Self {
        Choice { title: title.into(), symbol: "", dot: Vec::new(), is_on: Rc::new(is_on), run: Rc::new(run), stays: false }
    }
}

/// Commands by name, "-" for a line. Unknown names are left out.
pub fn entries(ids: &[&str]) -> Vec<Entry> {
    ids.iter().filter_map(|id| if *id == "-" { Some(Entry::Line) } else { commands::find(id).map(Entry::Command) }).collect()
}

/// What a row of a menu shows.
struct Row {
    button: gtk::Button,
    mark: Icon,
}

fn row(symbol: gtk::Widget, title: &str, keys: &str, arrow: bool) -> Row {
    let mark = Icon::new("check", 13);
    mark.set_opacity(0.0);
    let line = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    line.append(&mark);
    symbol.set_size_request(18, -1);
    symbol.add_css_class("symbol");
    line.append(&symbol);
    line.append(&gtk::Label::builder().label(title).xalign(0.0).hexpand(true).build());
    if !keys.is_empty() {
        line.append(&gtk::Label::builder().label(keys).css_classes(["keys"]).build());
    }
    if arrow {
        line.append(&Icon::new("forward", 14));
    }
    let button = gtk::Button::builder().child(&line).css_classes(["menurow"]).build();
    button.update_property(&[gtk::accessible::Property::Label(title)]);
    // The row under the pointer is the one that Enter would choose
    let motion = gtk::EventControllerMotion::new();
    motion.connect_motion(|motion, _, _| {
        if let Some(row) = motion.widget().filter(|w| !w.has_focus()) {
            row.grab_focus();
        }
    });
    button.add_controller(motion);
    Row { button, mark }
}

/// The popover of a menu. `close` ends the whole chain of menus.
fn fill(app: &Rc<App>, popover: &gtk::Popover, entries: Vec<Entry>, close: Rc<dyn Fn()>) {
    let list = gtk::Box::new(gtk::Orientation::Vertical, 0);
    let open: Rc<RefCell<Option<gtk::Popover>>> = Rc::default();
    let mut line_waits = false;
    for entry in entries {
        if matches!(entry, Entry::Line) {
            line_waits = list.first_child().is_some();
            continue;
        }
        if std::mem::take(&mut line_waits) {
            list.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        }
        let none = Icon::new("", 15).upcast::<gtk::Widget>();
        let is_group = matches!(entry, Entry::Group(..));
        let row = match entry {
            Entry::Line => continue,
            Entry::Command(command) | Entry::Renamed(command, _) => {
                let title = if let Entry::Renamed(_, title) = entry { t(title) } else { command.title(app) };
                let row = row(Icon::new(command.symbol(), 15).upcast(), title, &commands::show_keys(command.first_key()), false);
                row.mark.set_opacity(if command.is_on(app) { 1.0 } else { 0.0 });
                let (app, close) = (app.clone(), close.clone());
                row.button.connect_clicked(move |_| {
                    close();
                    command.run(&app);
                });
                row
            }
            Entry::Choice(choice) => {
                let symbol = match &choice.dot[..] {
                    [] if choice.symbol.is_empty() => none,
                    [] => Icon::new(choice.symbol, 15).upcast(),
                    colors => dot(colors, 13).upcast(),
                };
                let row = row(symbol, &choice.title, "", false);
                row.mark.set_opacity(if (choice.is_on)() { 1.0 } else { 0.0 });
                let (close, mark) = (close.clone(), row.mark.clone());
                row.button.connect_clicked(move |_| {
                    if !choice.stays {
                        close();
                    }
                    (choice.run)();
                    mark.set_opacity(if (choice.is_on)() { 1.0 } else { 0.0 });
                });
                row
            }
            Entry::Group(symbol, title, inside) => {
                let row = row(Icon::new(symbol, 15).upcast(), &title, "", true);
                let sub = gtk::Popover::builder().has_arrow(false).position(gtk::PositionType::Right).valign(gtk::Align::Start).css_classes(["menu"]).build();
                fill(app, &sub, inside, close.clone());
                sub.set_parent(&row.button);
                let show = {
                    let (sub, open) = (sub.clone(), open.clone());
                    move || {
                        let before = open.replace(Some(sub.clone()));
                        if before.as_ref() != Some(&sub) {
                            if let Some(before) = before {
                                before.popdown();
                            }
                            sub.popup();
                        }
                    }
                };
                let hover = gtk::EventControllerMotion::new();
                hover.connect_enter({
                    let show = show.clone();
                    move |_, _, _| show()
                });
                row.button.add_controller(hover);
                row.button.connect_clicked(move |_| show());
                let open = open.clone();
                sub.connect_closed(move |sub| {
                    if open.borrow().as_ref() == Some(sub) {
                        open.take();
                    }
                });
                row.button.connect_destroy(move |_| sub.unparent());
                row
            }
        };
        if !is_group {
            // Any other row closes a submenu that is still open
            let hover = gtk::EventControllerMotion::new();
            let open = open.clone();
            hover.connect_enter(move |_, _, _| {
                let before = open.take();
                if let Some(before) = before {
                    before.popdown();
                }
            });
            row.button.add_controller(hover);
        }
        list.append(&row.button);
    }
    let scroll = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .propagate_natural_width(true)
        .max_content_height(app.screen_height() - 70)
        .child(&list)
        .build();
    popover.set_child(Some(&scroll));
    popover.add_controller(arrows(&list));
}

/// Up and down go through the rows and start again at the other end; right opens a submenu, left closes it.
fn arrows(list: &gtk::Box) -> gtk::EventControllerKey {
    let keys = gtk::EventControllerKey::new();
    let list = list.downgrade();
    keys.connect_key_pressed(move |keys, key, _, _| {
        let Some(list) = list.upgrade() else { return glib::Propagation::Proceed };
        let rows: Vec<gtk::Widget> = std::iter::successors(list.first_child(), |w| w.next_sibling()).filter(|w| w.is::<gtk::Button>()).collect();
        let at = rows.iter().position(|r| r.has_focus());
        let target = match key {
            gdk::Key::Down => at.map_or(0, |a| (a + 1) % rows.len()),
            gdk::Key::Up => at.map_or(rows.len() - 1, |a| (a + rows.len() - 1) % rows.len()),
            gdk::Key::Home => 0,
            gdk::Key::End => rows.len() - 1,
            gdk::Key::Right => {
                let sub = at.and_then(|a| rows[a].last_child()).and_downcast::<gtk::Popover>();
                if sub.is_some()
                    && let Some(row) = at.and_then(|a| rows[a].downcast_ref::<gtk::Button>())
                {
                    row.emit_clicked();
                    return glib::Propagation::Stop;
                }
                return glib::Propagation::Proceed;
            }
            gdk::Key::Left => {
                let popover = keys.widget().and_downcast::<gtk::Popover>();
                if let Some(popover) = popover.filter(|p| p.parent().is_some_and(|p| p.has_css_class("menurow"))) {
                    popover.popdown();
                    return glib::Propagation::Stop;
                }
                return glib::Propagation::Proceed;
            }
            _ => return glib::Propagation::Proceed,
        };
        if let Some(row) = rows.get(target) {
            row.grab_focus();
        }
        glib::Propagation::Stop
    });
    keys
}

/// Opens a menu at a widget. It is gone again when it closes.
pub fn popup(app: &Rc<App>, parent: &impl IsA<gtk::Widget>, at: Option<(f64, f64)>, entries: Vec<Entry>) -> gtk::Popover {
    let popover = gtk::Popover::builder().has_arrow(false).position(gtk::PositionType::Bottom).halign(gtk::Align::Start).css_classes(["menu"]).build();
    let whole = popover.downgrade();
    fill(
        app,
        &popover,
        entries,
        Rc::new(move || {
            if let Some(p) = whole.upgrade() {
                p.popdown()
            }
        }),
    );
    popover.set_parent(parent);
    if let Some((x, y)) = at {
        popover.set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    }
    popover.connect_closed(|popover| {
        // The row that was clicked still has to do its work
        let popover = popover.clone();
        glib::idle_add_local_once(move || popover.unparent());
    });
    popover.popup();
    popover
}

/// The bar with the names of the menus.
pub struct Bar {
    pub widget: gtk::Box,
    buttons: RefCell<Vec<gtk::Button>>,
    open: Rc<RefCell<Option<(usize, gtk::Popover)>>>,
}

impl Default for Bar {
    fn default() -> Self {
        let widget = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        widget.add_css_class("menubar");
        Bar { widget, buttons: Default::default(), open: Default::default() }
    }
}

impl Bar {
    /// Again after the language has changed.
    pub fn build(&self, app: &Rc<App>) {
        while let Some(child) = self.widget.first_child() {
            self.widget.remove(&child);
        }
        let buttons: Vec<_> = commands::MENUS.iter().map(|title| gtk::Button::builder().label(t(title)).focusable(false).build()).collect();
        for (n, button) in buttons.iter().enumerate() {
            self.widget.append(button);
            let app = app.clone();
            button.connect_clicked(move |_| app.menus.open(&app, n));
        }
        // While one menu is open, pointing at another name opens that one
        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion({
            let app = app.clone();
            move |_, x, _| {
                let bar = &app.menus;
                let at = bar.buttons.borrow().iter().position(|b| b.compute_bounds(&bar.widget).is_some_and(|r| (x as f32) >= r.x() && (x as f32) < r.x() + r.width()));
                let now = bar.open.borrow().as_ref().map(|o| o.0);
                if let (Some(at), Some(now)) = (at, now)
                    && at != now
                {
                    bar.open(&app, at);
                }
            }
        });
        self.widget.add_controller(motion);
        *self.buttons.borrow_mut() = buttons;
    }

    pub fn open(&self, app: &Rc<App>, n: usize) {
        let before = self.open.take();
        let again = before.as_ref().is_some_and(|b| b.0 == n);
        if let Some((_, popover)) = before {
            popover.popdown();
        }
        if again {
            return;
        }
        let Some(button) = self.buttons.borrow().get(n).cloned() else { return };
        let popover = popup(app, &button, None, commands::menu(app, commands::MENUS[n]));
        button.add_css_class("open");
        let open = self.open.clone();
        popover.connect_closed(move |popover| {
            button.remove_css_class("open");
            if open.borrow().as_ref().is_some_and(|o| o.1 == *popover) {
                open.take();
            }
        });
        // Left and right go to the menu next to this one
        let keys = gtk::EventControllerKey::new();
        let next = app.clone();
        keys.connect_key_pressed(move |_, key, _, _| {
            let count = commands::MENUS.len();
            let target = match key {
                gdk::Key::Left => (n + count - 1) % count,
                gdk::Key::Right => (n + 1) % count,
                _ => return glib::Propagation::Proceed,
            };
            next.menus.open(&next, target);
            glib::Propagation::Stop
        });
        popover.add_controller(keys);
        *self.open.borrow_mut() = Some((n, popover));
    }
}
