//! A list of files with the signs of Git, for the changes, for the files of a commit and for those of a website.

use super::icons::Icon;
use super::style::spawn;
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::git::history::Counts;
use margib_core::git::status::{Change, Sign};
use margib_core::text::t;
use std::cell::{Cell, RefCell};
use std::rc::Rc;

/// A change with everything that its row shows.
pub struct File {
    pub change: Change,
    pub checked: Cell<bool>,
    /// Only some parts of it are chosen
    pub is_part: Cell<bool>,
    /// Why it is better not to choose it without a thought
    pub doubt: String,
    /// Lines that were added and removed
    pub counts: Counts,
    /// Stands above the row, where another group begins
    pub heading: String,
    /// At the end of the row
    pub note: String,
    /// Where "Ignore" is no answer to the doubt
    pub is_told: bool,
    /// One word with its color for each cloud, in place of the sign
    pub each: Vec<(String, &'static str)>,
}

impl File {
    pub fn new(change: Change) -> File {
        File {
            change,
            checked: Cell::default(),
            is_part: Cell::default(),
            doubt: String::new(),
            counts: None,
            heading: String::new(),
            note: String::new(),
            is_told: false,
            each: Vec::new(),
        }
    }
}

pub fn sign_class(sign: Sign) -> &'static str {
    match sign {
        Sign::Changed | Sign::Inside => "warn",
        Sign::New => "good",
        Sign::Renamed => "info",
        Sign::Deleted | Sign::Conflict => "bad",
    }
}

pub fn sign_word(sign: Sign) -> &'static str {
    t(match sign {
        Sign::Inside => return "",
        Sign::Changed => "changed",
        Sign::New => "new|file",
        Sign::Renamed => "renamed",
        Sign::Deleted => "deleted",
        Sign::Conflict => "conflict",
    })
}

/// The row that was asked and the place in it
type MenuHandler = RefCell<Option<Rc<dyn Fn(&gtk::Widget, (f64, f64))>>>;
type Handler = RefCell<Option<Rc<dyn Fn()>>>;

pub struct Files {
    pub root: gtk::ScrolledWindow,
    pub view: gtk::ListView,
    rows: gio::ListStore,
    /// Rows that were made for the screen
    items: RefCell<Vec<glib::WeakRef<gtk::ListItem>>>,
    selection: gtk::SingleSelection,
    pub list: RefCell<Rc<Vec<File>>>,
    selected: Handler,
    checked: Handler,
    menu: MenuHandler,
    ignore: Handler,
    is_filling: Cell<bool>,
    /// There is nothing to choose in this list now
    pub is_plain: Cell<bool>,
    pub hides_signs: Cell<bool>,
    /// How wide a column of `each` is
    pub each_width: Cell<i32>,
}

fn call(handler: &Handler) {
    let run = handler.borrow().clone();
    if let Some(run) = run {
        run();
    }
}

impl Files {
    pub fn new(name: &str, has_checks: bool) -> Rc<Self> {
        let rows = gio::ListStore::new::<gtk::StringObject>();
        let selection = gtk::SingleSelection::new(Some(rows.clone()));
        let view = gtk::ListView::builder().model(&selection).css_classes(["files"]).vexpand(true).tab_behavior(gtk::ListTabBehavior::Item).build();
        super::set_name(&view, name);
        let root = gtk::ScrolledWindow::builder().child(&view).hscrollbar_policy(gtk::PolicyType::Never).build();
        let files = Rc::new(Files {
            root,
            view,
            rows,
            items: Default::default(),
            selection,
            list: Default::default(),
            selected: Default::default(),
            checked: Default::default(),
            menu: Default::default(),
            ignore: Default::default(),
            is_filling: Default::default(),
            is_plain: Default::default(),
            hides_signs: Default::default(),
            each_width: Default::default(),
        });
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(&files);
        factory.connect_setup(move |_, item| {
            let (Some(item), Some(files)) = (item.downcast_ref::<gtk::ListItem>(), own.upgrade()) else { return };
            item.set_child(Some(&files.make_row(item, has_checks)));
            files.items.borrow_mut().push(item.downgrade());
        });
        let own = Rc::downgrade(&files);
        factory.connect_bind(move |_, item| {
            let (Some(item), Some(files)) = (item.downcast_ref::<gtk::ListItem>(), own.upgrade()) else { return };
            files.fill_row(item);
        });
        files.view.set_factory(Some(&factory));
        let own = Rc::downgrade(&files);
        files.selection.connect_selected_notify(move |_| {
            if let Some(files) = own.upgrade().filter(|f| !f.is_filling.get()) {
                call(&files.selected);
            }
        });
        let own = Rc::downgrade(&files);
        let keys = super::keys::first(move |key, _, state| {
            let Some(files) = own.upgrade() else { return glib::Propagation::Proceed };
            match key {
                gdk::Key::space if has_checks => files.toggle(files.selection.selected() as usize),
                gdk::Key::Tab if state.is_empty() && files.leave() => {}
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        files.view.add_controller(keys);
        let keys = gtk::EventControllerKey::new();
        let own = Rc::downgrade(&files);
        keys.connect_key_pressed(move |_, key, _, state| {
            let is_menu = key == gdk::Key::Menu || key == gdk::Key::F10 && state.contains(gdk::ModifierType::SHIFT_MASK);
            let Some(files) = own.upgrade().filter(|_| is_menu) else { return glib::Propagation::Proceed };
            let widget = files.view.focus_child().unwrap_or_else(|| files.view.clone().upcast());
            files.show_menu(&widget, (40.0, f64::from(widget.height())));
            glib::Propagation::Stop
        });
        files.view.add_controller(keys);
        files
    }

    /// Tab goes on behind the list. The rows belong to the arrows.
    fn leave(&self) -> bool {
        let mut at: Option<gtk::Widget> = Some(self.root.clone().upcast());
        while let Some(widget) = at {
            if std::iter::successors(widget.next_sibling(), |w| w.next_sibling()).any(|w| w.child_focus(gtk::DirectionType::TabForward)) {
                return true;
            }
            at = widget.parent();
        }
        false
    }

    fn make_row(self: &Rc<Self>, item: &gtk::ListItem, has_checks: bool) -> gtk::Box {
        let row = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let line = gtk::Box::builder().spacing(8).build();
        let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
        let (own, item_of) = (Rc::downgrade(self), item.downgrade());
        click.connect_released(move |click, _, x, y| {
            if let (Some(files), Some(item), Some(row)) = (own.upgrade(), item_of.upgrade(), click.widget()) {
                files.selection.set_selected(item.position());
                files.show_menu(&row, (x, y));
            }
        });
        row.add_controller(click);
        row.append(&gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["filegroup"]).visible(false).build());
        row.append(&line);
        if has_checks {
            let check = gtk::CheckButton::builder().focusable(false).build();
            let (own, item) = (Rc::downgrade(self), item.downgrade());
            check.connect_toggled(move |check| {
                let (Some(files), Some(item)) = (own.upgrade(), item.upgrade()) else { return };
                let list = files.list.borrow().clone();
                if let Some(file) = list.get(item.position() as usize)
                    && file.checked.replace(check.is_active()) != check.is_active()
                {
                    file.is_part.set(false);
                    check.set_inconsistent(false);
                    call(&files.checked);
                }
            });
            line.append(&check);
        }
        let make = |class: &str| gtk::Label::builder().xalign(0.0).css_classes([class]).build();
        let sign = make("sign");
        sign.set_width_chars(1);
        line.append(&sign);
        let name = make("name");
        name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        line.append(&name);
        let folder = make("dim");
        folder.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        folder.set_hexpand(true);
        line.append(&folder);
        line.append(&make("dim"));
        if !has_checks {
            line.append(&make("added"));
            line.append(&make("removed"));
            return row;
        }
        line.append(&gtk::Box::new(gtk::Orientation::Horizontal, 0));
        let warning = gtk::Box::builder().spacing(6).css_classes(["doubt"]).visible(false).build();
        warning.append(&Icon::new("warning", 14));
        let text = gtk::Label::builder().xalign(0.0).hexpand(true).ellipsize(gtk::pango::EllipsizeMode::End).build();
        warning.append(&text);
        let ignore = gtk::Button::builder().label(t("Ignore")).css_classes(["link"]).focusable(false).build();
        let (own, item) = (Rc::downgrade(self), item.downgrade());
        ignore.connect_clicked(move |_| {
            if let (Some(files), Some(item)) = (own.upgrade(), item.upgrade()) {
                files.selection.set_selected(item.position());
                call(&files.ignore);
            }
        });
        warning.append(&ignore);
        row.append(&warning);
        row
    }

    fn fill_row(&self, item: &gtk::ListItem) {
        let list = self.list.borrow().clone();
        let (Some(file), Some(row)) = (list.get(item.position() as usize), item.child()) else { return };
        let Some(heading) = row.first_child().and_downcast::<gtk::Label>() else { return };
        heading.set_text(&file.heading);
        heading.set_visible(!file.heading.is_empty());
        let Some(line) = heading.next_sibling() else { return };
        let mut parts = std::iter::successors(line.first_child(), |w| w.next_sibling());
        let mut next = parts.next();
        if let Some(check) = next.as_ref().and_then(|w| w.downcast_ref::<gtk::CheckButton>()) {
            check.set_visible(!self.is_plain.get());
            check.set_active(file.checked.get());
            check.set_inconsistent(file.is_part.get());
            check.update_property(&[gtk::accessible::Property::Label(&file.change.path.to_string_lossy())]);
            next = parts.next();
        }
        let change = &file.change;
        let path = change.path.to_string_lossy();
        let name = change.path.file_name().map_or(path.clone(), |n| n.to_string_lossy());
        let folder = change.path.parent().map(|p| p.to_string_lossy()).unwrap_or_default();
        let more = change.from.as_ref().map_or(folder.into_owned(), |from| format!("← {}", from.display()));
        if let Some(warning) = line.next_sibling() {
            warning.set_visible(!file.doubt.is_empty());
            if let Some(text) = warning.first_child().and_then(|w| w.next_sibling()).and_downcast::<gtk::Label>() {
                text.set_text(&file.doubt);
                text.set_tooltip_text(Some(&file.doubt));
                text.next_sibling().iter().for_each(|ignore| ignore.set_visible(!file.is_told));
            }
        }
        if let Some(sign) = next.and_downcast::<gtk::Label>() {
            sign.set_text(change.sign.letter());
            sign.set_css_classes(&["sign", sign_class(change.sign)]);
            sign.set_visible(file.each.is_empty() && !self.hides_signs.get());
        }
        let count = |sign: char, n: u32| if n > 0 { format!("{sign}{n}") } else { String::new() };
        let (added, removed) = file.counts.unwrap_or_default();
        for text in [if change.is_folder { format!("{name}/") } else { name.into_owned() }, more, file.note.clone(), count('+', added), count('−', removed)] {
            if let Some(label) = parts.next().and_downcast::<gtk::Label>() {
                label.set_text(&text);
            }
        }
        let words: Vec<&str> = file.each.iter().map(|e| e.0.as_str()).collect();
        let state = if words.is_empty() { sign_word(change.sign).to_string() } else { words.join(", ") };
        let (below, before) = if state.is_empty() { Default::default() } else { (format!("\n{state}"), format!("{state}, ")) };
        row.set_tooltip_text(Some(&format!("{path}{below}")));
        item.set_accessible_label(&format!("{} {before}{path}. {} {}", file.heading, file.note, file.doubt));
        if let Some(each) = line.last_child().and_downcast::<gtk::Box>() {
            self.fill_each(&each, &file.each);
        }
    }

    fn fill_each(&self, line: &gtk::Box, each: &[(String, &'static str)]) {
        while line.observe_children().n_items() as usize > each.len() {
            line.last_child().iter().for_each(|l| line.remove(l));
        }
        let mut next = line.first_child();
        for (text, class) in each {
            let label = next.and_downcast::<gtk::Label>().unwrap_or_else(|| {
                let label = gtk::Label::builder().xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::End).max_width_chars(1).build();
                line.append(&label);
                label
            });
            let width = self.each_width.get();
            // Without room for words the sign in front of them is enough
            label.set_text(if width < 60 { text.split(' ').next().unwrap_or_default() } else { text });
            label.set_width_request(width);
            label.set_css_classes(&[class]);
            next = label.next_sibling();
        }
    }

    /// Another list; the same file stays selected when it is still there.
    pub fn set(self: &Rc<Self>, files: Vec<File>, wanted: Option<&std::path::Path>) {
        let was = self.current().map(|c| c.path);
        let at = wanted.or(was.as_deref()).and_then(|path| {
            files.iter().position(|f| f.change.path == path || path.starts_with(&f.change.path)).or_else(|| files.iter().position(|f| f.change.path.starts_with(path)))
        });
        self.is_filling.set(true);
        self.list.replace(Rc::new(files));
        let rows: Vec<_> = self.list.borrow().iter().map(|f| gtk::StringObject::new(&f.change.path.to_string_lossy())).collect();
        self.rows.splice(0, self.rows.n_items(), &rows);
        let at = at.unwrap_or(0);
        self.selection.set_selected(at as u32);
        self.is_filling.set(false);
        if at > 0 {
            // Once the rows have their places
            let own = self.clone();
            spawn(async move {
                glib::timeout_future(std::time::Duration::from_millis(60)).await;
                if (at as u32) < own.rows.n_items() {
                    own.view.scroll_to(at as u32, gtk::ListScrollFlags::NONE, None);
                }
            });
        }
        call(&self.selected);
    }

    pub fn current(&self) -> Option<Change> {
        self.list.borrow().get(self.selection.selected() as usize).map(|f| f.change.clone())
    }

    pub fn position(&self) -> usize {
        self.selection.selected() as usize
    }

    /// Goes to the next file or to the one before. False at the end.
    pub fn step(&self, back: bool) -> bool {
        let at = self.selection.selected();
        let next = if back { at.checked_sub(1) } else { Some(at + 1).filter(|n| *n < self.rows.n_items()) };
        if let Some(next) = next {
            self.selection.set_selected(next);
            self.view.scroll_to(next, gtk::ListScrollFlags::NONE, None);
        }
        next.is_some()
    }

    pub fn chosen(&self) -> Vec<Change> {
        self.list.borrow().iter().filter(|f| f.checked.get()).map(|f| f.change.clone()).collect()
    }

    fn toggle(&self, row: usize) {
        if let Some(file) = self.list.borrow().get(row) {
            file.checked.set(!file.checked.get());
            file.is_part.set(false);
        }
        self.show_checks();
        call(&self.checked);
    }

    pub fn check_all(&self, on: bool) {
        self.list.borrow().iter().for_each(|f| {
            f.checked.set(on);
            f.is_part.set(false);
        });
        self.show_checks();
        call(&self.checked);
    }

    /// Rows on the screen follow the list.
    pub fn show_checks(&self) {
        self.items.borrow().iter().filter_map(glib::WeakRef::upgrade).for_each(|item| self.fill_row(&item));
    }

    fn show_menu(&self, widget: &gtk::Widget, at: (f64, f64)) {
        let run = self.menu.borrow().clone();
        if let Some(run) = run.filter(|_| self.current().is_some()) {
            run(widget, at);
        }
    }

    /// Shows a menu for the current file.
    pub fn on_menu(&self, run: impl Fn(&gtk::Widget, (f64, f64)) + 'static) {
        self.menu.replace(Some(Rc::new(run)));
    }

    /// Called for the current file, when its warning is answered in this way.
    pub fn on_ignore(&self, run: impl Fn() + 'static) {
        self.ignore.replace(Some(Rc::new(run)));
    }

    pub fn on_select(&self, run: impl Fn() + 'static) {
        self.selected.replace(Some(Rc::new(run)));
    }

    pub fn on_check(&self, run: impl Fn() + 'static) {
        self.checked.replace(Some(Rc::new(run)));
    }
}
