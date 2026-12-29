//! Menus with symbols, check marks and submenus. They are made anew each time they open, so names and marks fit the moment.

use super::App;
use super::commands::{self, Command};
use super::icons::{Icon, dot};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::text::t;
use std::cell::{Cell, RefCell};
use std::rc::Rc;

pub enum Entry {
    Line,
    /// Something of another form above the rows
    Head(gtk::Widget),
    Command(&'static Command),
    /// A command under another name
    Renamed(&'static Command, &'static str),
    Choice(Choice),
    /// Symbol, title and what is inside
    Group(&'static str, String, Vec<Entry>),
    /// The same for what takes time to find: symbol, title, what stands there until then, and the search
    Late(&'static str, String, &'static str, Finding),
}

pub type Finding = Box<dyn FnOnce() -> std::pin::Pin<Box<dyn Future<Output = Vec<Entry>>>>>;

pub struct Choice {
    pub title: String,
    pub symbol: &'static str,
    pub dot: Vec<gdk::RGBA>,
    /// Of another program
    pub icon: Option<gtk::gio::Icon>,
    pub is_on: Rc<dyn Fn() -> bool>,
    pub run: Rc<dyn Fn()>,
    /// The menu stays open, for choosing several things
    pub stays: bool,
    pub can: bool,
    pub keys: &'static str,
    /// Stands at the right end of the row. It can get another text while the menu is open.
    pub note: Option<gtk::Label>,
}

impl Choice {
    pub fn new(title: impl Into<String>, is_on: impl Fn() -> bool + 'static, run: impl Fn() + 'static) -> Self {
        Choice { title: title.into(), symbol: "", dot: Vec::new(), icon: None, is_on: Rc::new(is_on), run: Rc::new(run), stays: false, can: true, keys: "", note: None }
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

fn picture(icon: Option<&gtk::gio::Icon>) -> gtk::Widget {
    let picture = gtk::Image::new();
    if let Some(icon) = icon {
        picture.set_from_gicon(icon);
    }
    picture.set_pixel_size(16);
    picture.upcast()
}

/// The submenu that is open now.
type Open = Rc<RefCell<Option<gtk::Popover>>>;

/// Goes to the menu before (false) or after (true) this one.
type Beside = Rc<dyn Fn(bool)>;

/// Submenus close before the menu they belong to: Wayland ends programs that do it the other way round.
fn close_sub(open: &Open) -> bool {
    let sub = open.take();
    if let Some(sub) = &sub {
        if let Some(row) = sub.parent().filter(|_| sub.focus_child().is_some()) {
            row.grab_focus();
        }
        sub.popdown();
    }
    sub.is_some()
}

/// The popover of a menu. `close` ends the whole chain of menus.
fn fill(app: &Rc<App>, popover: &gtk::Popover, entries: Vec<Entry>, open: Open, close: Rc<dyn Fn()>, beside: Option<Beside>) {
    let list = gtk::Box::new(gtk::Orientation::Vertical, 0);
    let mut line_waits = false;
    for entry in entries {
        if matches!(entry, Entry::Line) {
            line_waits = list.first_child().is_some();
            continue;
        }
        if let Entry::Head(head) = &entry {
            list.append(head);
            continue;
        }
        if std::mem::take(&mut line_waits) {
            list.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        }
        let none = Icon::new("", 15).upcast::<gtk::Widget>();
        let is_group = matches!(entry, Entry::Group(..) | Entry::Late(..));
        let row = match entry {
            Entry::Line | Entry::Head(_) => continue,
            Entry::Command(command) | Entry::Renamed(command, _) => {
                let title = if let Entry::Renamed(_, title) = entry { t(title) } else { command.title(app) };
                let row = row(Icon::new(command.symbol(), 15).upcast(), title, &commands::show_keys(command.first_key()), false);
                row.mark.set_opacity(if command.is_on(app) { 1.0 } else { 0.0 });
                row.button.set_sensitive(command.can_run(app));
                if let Some(why) = command.refusal(app) {
                    row.button.set_sensitive(false);
                    row.button.set_tooltip_text(Some(why));
                }
                let (app, close) = (app.clone(), close.clone());
                row.button.connect_clicked(move |_| {
                    close();
                    command.run(&app);
                });
                row
            }
            Entry::Choice(choice) => {
                let symbol = match &choice.dot[..] {
                    _ if choice.icon.is_some() => picture(choice.icon.as_ref()),
                    [] if choice.symbol.is_empty() => none,
                    [] => Icon::new(choice.symbol, 15).upcast(),
                    colors => dot(colors, 13).upcast(),
                };
                let row = row(symbol, &choice.title, &commands::show_keys(choice.keys), false);
                row.mark.set_opacity(if (choice.is_on)() { 1.0 } else { 0.0 });
                row.button.set_sensitive(choice.can);
                if let (Some(note), Some(line)) = (&choice.note, row.button.child().and_downcast::<gtk::Box>()) {
                    note.add_css_class("keys");
                    line.append(note);
                }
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
            entry @ (Entry::Group(..) | Entry::Late(..)) => {
                let (symbol, title, inside, late) = match entry {
                    Entry::Late(symbol, title, wait, find) => (symbol, title, vec![Entry::Choice(Choice { can: false, ..Choice::new(wait, || false, || {}) })], Some(find)),
                    Entry::Group(symbol, title, inside) => (symbol, title, inside, None),
                    _ => continue,
                };
                let late = Rc::new(RefCell::new(late));
                let row = row(Icon::new(symbol, 15).upcast(), &title, "", true);
                // Only the first menu holds the pointer and the keyboard. Were each submenu to do it too,
                // closing one with Escape would leave the window without both.
                let sub = new_popover(gtk::PositionType::Right);
                sub.set_autohide(false);
                sub.set_valign(gtk::Align::Start);
                fill(app, &sub, inside, Rc::default(), close.clone(), None);
                sub.set_parent(&row.button);
                let show = {
                    let (app, sub, open, close) = (app.clone(), sub.clone(), open.clone(), close.clone());
                    move || {
                        if open.borrow().as_ref() != Some(&sub) {
                            close_sub(&open);
                            sub.popup();
                            if let Some(row) = sub.parent() {
                                row.add_css_class("open");
                            }
                            open.replace(Some(sub.clone()));
                            if let Some(find) = late.take() {
                                let (app, sub, close) = (app.clone(), sub.downgrade(), close.clone());
                                glib::spawn_future_local(async move {
                                    let found = find().await;
                                    let Some(sub) = sub.upgrade() else { return };
                                    fill(&app, &sub, found, Rc::default(), close, None);
                                    // The keyboard was already here, but found nothing to stand on
                                    if sub.has_css_class("entered") {
                                        sub.child_focus(gtk::DirectionType::TabForward);
                                    }
                                });
                            }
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
                    if let Some(row) = sub.parent() {
                        row.remove_css_class("open");
                    }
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
                close_sub(&open);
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
    scroll.add_controller(arrows(&list, open, beside));
    popover.set_child(Some(&scroll));
}

/// Up and down go through the rows and start again at the other end; right opens a submenu, left and Escape close it.
fn arrows(list: &gtk::Box, open: Open, beside: Option<Beside>) -> gtk::EventControllerKey {
    let keys = gtk::EventControllerKey::new();
    let list = list.downgrade();
    keys.connect_key_pressed(move |_, key, _, _| {
        let Some(list) = list.upgrade() else { return glib::Propagation::Proceed };
        let rows: Vec<gtk::Widget> = std::iter::successors(list.first_child(), |w| w.next_sibling()).filter(|w| w.is::<gtk::Button>()).collect();
        let at = rows.iter().position(|r| r.has_focus());
        let target = match key {
            gdk::Key::Down => at.map_or(0, |a| (a + 1) % rows.len()),
            gdk::Key::Up => at.map_or(rows.len() - 1, |a| (a + rows.len() - 1) % rows.len()),
            gdk::Key::Home => 0,
            gdk::Key::End => rows.len() - 1,
            gdk::Key::Right => {
                let row = at.and_then(|a| rows[a].downcast_ref::<gtk::Button>());
                if let Some((row, sub)) = row.and_then(|r| Some((r, r.last_child().and_downcast::<gtk::Popover>()?))) {
                    row.emit_clicked();
                    sub.add_css_class("entered");
                    sub.child_focus(gtk::DirectionType::TabForward);
                } else if let Some(beside) = &beside {
                    beside(true);
                } else {
                    return glib::Propagation::Proceed;
                }
                return glib::Propagation::Stop;
            }
            gdk::Key::Left | gdk::Key::Escape if close_sub(&open) => return glib::Propagation::Stop,
            gdk::Key::Left => {
                let Some(beside) = &beside else { return glib::Propagation::Proceed };
                beside(false);
                return glib::Propagation::Stop;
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

/// GTK 4.14 forgets the pointer when a popover is hidden, but a late motion event makes it remember the popover again.
/// Without its surface that would be a crash at the next layout, so it has to forget once more before the surface goes.
pub(super) fn new_popover(position: gtk::PositionType) -> gtk::Popover {
    let popover = gtk::Popover::builder().has_arrow(false).position(position).css_classes(["menu"]).build();
    popover.connect_unrealize(|popover| {
        popover.set_sensitive(false);
        popover.set_sensitive(true);
    });
    popover
}

/// On Wayland the system lets a popover open only as the answer to the latest key. When another one comes while the popover
/// is still being made, GTK 4.14 shows neither this popover nor any other until the program ends. So everything slow
/// comes first, and then the program asks which key was the latest.
pub(super) fn open(popover: &gtk::Popover) {
    WidgetExt::realize(popover);
    popover.measure(gtk::Orientation::Vertical, -1);
    popover.display().sync();
    popover.popup();
}

/// Opens a menu at a widget. It is gone again when it closes.
pub fn popup(app: &Rc<App>, parent: &impl IsA<gtk::Widget>, at: Option<(f64, f64)>, entries: Vec<Entry>) -> gtk::Popover {
    let popover = new_popover(gtk::PositionType::Bottom);
    popover.set_halign(gtk::Align::Start);
    show(app, &popover, entries, Rc::default(), None);
    popover.set_parent(parent);
    if let Some((x, y)) = at {
        let y = y - rise(app, parent.upcast_ref(), &popover, y);
        popover.set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    }
    // The explanation of the widget would cover the menu
    let explains = parent.has_tooltip();
    parent.set_has_tooltip(false);
    let (app, parent) = (app.clone(), parent.clone());
    popover.connect_closed(move |popover| {
        parent.set_has_tooltip(explains);
        // The row that was clicked still has to do its work
        let (app, popover) = (app.clone(), popover.clone());
        glib::idle_add_local_once(move || {
            // Otherwise the keyboard would go from the chosen row to any field of the window
            if gtk::prelude::GtkWindowExt::focus(&app.window).is_some_and(|f| f.is_ancestor(&popover)) {
                app.panel(app.active()).list.grab_focus();
            }
            popover.unparent();
        });
    });
    open(&popover);
    popover
}

/// How much higher the menu has to begin to be seen whole, and not cut by the bottom of the screen.
/// The place of the window on the screen is not known, so this works for windows that fill it.
fn rise(app: &App, parent: &gtk::Widget, popover: &gtk::Popover, y: f64) -> f64 {
    let Some(window) = parent.root() else { return 0.0 };
    let (height, screen) = (window.height(), app.screen_height());
    if height < screen * 4 / 5 {
        return 0.0;
    }
    let from = parent.compute_point(&window, &gtk::graphene::Point::new(0.0, y as f32)).map_or(0.0, |p| f64::from(p.y()));
    // Itself it has no size before it is shown; its edges need a little more
    let whole = popover.child().map_or(0.0, |c| f64::from(c.measure(gtk::Orientation::Vertical, -1).1 + 14));
    (from + whole - f64::from(height)).clamp(0.0, from.max(0.0))
}

/// Puts the entries into a menu that opens by itself, not into a submenu.
fn show(app: &Rc<App>, popover: &gtk::Popover, entries: Vec<Entry>, open: Open, beside: Option<Beside>) {
    let (whole, sub) = (popover.downgrade(), open.clone());
    let close = move || {
        close_sub(&sub);
        if let Some(popover) = whole.upgrade() {
            popover.popdown();
        }
    };
    fill(app, popover, entries, open, Rc::new(close), beside);
}

/// The bar with the names of the menus.
pub struct Bar {
    pub widget: gtk::Box,
    /// Names of the menus that have something inside, with their buttons
    buttons: RefCell<Vec<(&'static str, gtk::Button)>>,
    /// All menus of the bar use this one. Closing one and opening the next at once would lose the keyboard on Wayland.
    popover: gtk::Popover,
    /// The number of the open menu
    now: Cell<Option<usize>>,
    sub: Open,
}

impl Default for Bar {
    fn default() -> Self {
        let widget = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        widget.add_css_class("menubar");
        let popover = new_popover(gtk::PositionType::Bottom);
        popover.set_halign(gtk::Align::Start);
        popover.set_parent(&widget);
        Bar { widget, buttons: Default::default(), popover, now: Default::default(), sub: Default::default() }
    }
}

impl Bar {
    pub fn build(&self, app: &Rc<App>) {
        self.show_names(app);
        let own = app.clone();
        self.popover.connect_closed(move |_| {
            close_sub(&own.menus.sub);
            own.menus.mark(None);
            // The keyboard goes back to the files, unless the command opened a field to type in
            let own = own.clone();
            glib::idle_add_local_once(move || {
                let is_typing = gtk::prelude::RootExt::focus(&own.window).is_some_and(|w| w.is::<gtk::Text>());
                if own.menus.now.get().is_none() && !is_typing {
                    own.list().grab_focus();
                }
            });
        });
    }

    /// Again after the language has changed.
    pub fn show_names(&self, app: &Rc<App>) {
        self.buttons.take().iter().for_each(|(_, button)| self.widget.remove(button));
        let shown = commands::MENUS.into_iter().filter(|name| commands::menu(app, name).iter().any(|e| !matches!(e, Entry::Line)));
        let buttons: Vec<_> = shown.map(|name| (name, gtk::Button::builder().label(t(name)).focusable(false).build())).collect();
        for (n, (_, button)) in buttons.iter().enumerate() {
            self.widget.append(button);
            let own = app.clone();
            button.connect_clicked(move |_| own.menus.open(&own, n));
            // While one menu is open, pointing at another name opens that one. An open menu takes the motion events,
            // so the look of the button is what tells about the pointer.
            let own = app.clone();
            button.connect_state_flags_changed(move |button, _| {
                if button.state_flags().contains(gtk::StateFlags::PRELIGHT) && own.menus.now.get().is_some_and(|now| now != n) {
                    let own = own.clone();
                    glib::idle_add_local_once(move || {
                        if own.menus.now.get().is_some_and(|now| now != n) {
                            own.menus.open(&own, n);
                        }
                    });
                }
            });
        }
        *self.buttons.borrow_mut() = buttons;
        app.show_git_tools();
    }

    /// Shows or hides the name of a menu.
    pub fn show(&self, name: &str, on: bool) {
        self.buttons.borrow().iter().filter(|(own, _)| *own == name).for_each(|(_, button)| button.set_visible(on));
    }

    pub fn open(&self, app: &Rc<App>, n: usize) {
        close_sub(&self.sub);
        if self.now.get() == Some(n) {
            return self.popover.popdown();
        }
        let Some((name, button)) = self.buttons.borrow().get(n).cloned() else { return };
        let next = app.clone();
        let beside = move |forward| {
            let shown: Vec<_> = next.menus.buttons.borrow().iter().map(|(_, button)| button.get_visible()).collect();
            let step = if forward { 1 } else { shown.len() - 1 };
            let nearest = (1..=shown.len()).map(|by| (n + by * step) % shown.len()).find(|n| shown[*n]);
            next.menus.open(&next, nearest.unwrap_or(n));
        };
        show(app, &self.popover, commands::menu(app, name), self.sub.clone(), Some(Rc::new(beside)));
        if let Some(place) = button.compute_bounds(&self.widget) {
            self.popover.set_pointing_to(Some(&gdk::Rectangle::new(place.x() as i32, place.y() as i32, place.width() as i32, place.height() as i32)));
        }
        self.mark(Some(n));
        open(&self.popover);
        // It takes the first row by itself when it appears, but not when it only gets other rows
        if self.popover.focus_child().is_none() {
            self.popover.child_focus(gtk::DirectionType::TabForward);
        }
    }

    fn mark(&self, now: Option<usize>) {
        self.now.set(now);
        for (n, (_, button)) in self.buttons.borrow().iter().enumerate() {
            if now == Some(n) { button.add_css_class("open") } else { button.remove_css_class("open") }
        }
    }
}
