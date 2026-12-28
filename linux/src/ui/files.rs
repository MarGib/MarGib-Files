//! A list of files with the signs of Git, for the changes and for the files of a commit.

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
    /// Why it is better not to choose it without a thought
    pub doubt: &'static str,
    /// Lines that were added and removed
    pub counts: Counts,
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
        Sign::Changed | Sign::Inside => "changed",
        Sign::New => "new|file",
        Sign::Renamed => "renamed",
        Sign::Deleted => "deleted",
        Sign::Conflict => "conflict",
    })
}

type Handler = RefCell<Option<Rc<dyn Fn()>>>;

pub struct Files {
    pub root: gtk::ScrolledWindow,
    pub view: gtk::ListView,
    rows: gio::ListStore,
    selection: gtk::SingleSelection,
    pub list: RefCell<Rc<Vec<File>>>,
    selected: Handler,
    checked: Handler,
    is_filling: Cell<bool>,
}

fn call(handler: &Handler) {
    let run = handler.borrow().clone();
    if let Some(run) = run {
        run();
    }
}

impl Files {
    pub fn new(has_checks: bool) -> Rc<Self> {
        let rows = gio::ListStore::new::<gtk::StringObject>();
        let selection = gtk::SingleSelection::new(Some(rows.clone()));
        let view = gtk::ListView::builder().model(&selection).css_classes(["files"]).vexpand(true).build();
        let root = gtk::ScrolledWindow::builder().child(&view).hscrollbar_policy(gtk::PolicyType::Never).build();
        let files =
            Rc::new(Files { root, view, rows, selection, list: Default::default(), selected: Default::default(), checked: Default::default(), is_filling: Default::default() });
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(&files);
        factory.connect_setup(move |_, item| {
            let (Some(item), Some(files)) = (item.downcast_ref::<gtk::ListItem>(), own.upgrade()) else { return };
            item.set_child(Some(&files.make_row(item, has_checks)));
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
        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(&files);
        keys.connect_key_pressed(move |_, key, _, _| match own.upgrade().filter(|_| has_checks && key == gdk::Key::space) {
            Some(files) => {
                files.toggle(files.selection.selected() as usize);
                glib::Propagation::Stop
            }
            None => glib::Propagation::Proceed,
        });
        files.view.add_controller(keys);
        files
    }

    fn make_row(self: &Rc<Self>, item: &gtk::ListItem, has_checks: bool) -> gtk::Box {
        let line = gtk::Box::builder().spacing(8).build();
        if has_checks {
            let check = gtk::CheckButton::builder().focusable(false).build();
            let (own, item) = (Rc::downgrade(self), item.downgrade());
            check.connect_toggled(move |check| {
                let (Some(files), Some(item)) = (own.upgrade(), item.upgrade()) else { return };
                let list = files.list.borrow().clone();
                if let Some(file) = list.get(item.position() as usize)
                    && file.checked.replace(check.is_active()) != check.is_active()
                {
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
        if !has_checks {
            line.append(&make("added"));
            line.append(&make("removed"));
        }
        line
    }

    fn fill_row(&self, item: &gtk::ListItem) {
        let list = self.list.borrow().clone();
        let (Some(file), Some(line)) = (list.get(item.position() as usize), item.child()) else { return };
        let mut parts = std::iter::successors(line.first_child(), |w| w.next_sibling());
        let mut next = parts.next();
        if let Some(check) = next.as_ref().and_then(|w| w.downcast_ref::<gtk::CheckButton>()) {
            check.set_active(file.checked.get());
            next = parts.next();
        }
        let change = &file.change;
        let path = change.path.to_string_lossy();
        let name = change.path.file_name().map_or(path.clone(), |n| n.to_string_lossy());
        let folder = change.path.parent().map(|p| p.to_string_lossy()).unwrap_or_default();
        let more = match (&change.from, file.doubt) {
            (Some(from), "") => format!("← {}", from.display()),
            (_, "") => folder.into_owned(),
            (_, doubt) => t(doubt).to_string(),
        };
        if let Some(sign) = next.and_downcast::<gtk::Label>() {
            sign.set_text(change.sign.letter());
            sign.set_css_classes(&["sign", sign_class(change.sign)]);
        }
        let count = |sign: char, n: u32| if n > 0 { format!("{sign}{n}") } else { String::new() };
        let (added, removed) = file.counts.unwrap_or_default();
        for text in [if change.is_folder { format!("{name}/") } else { name.into_owned() }, more, count('+', added), count('−', removed)] {
            if let Some(label) = parts.next().and_downcast::<gtk::Label>() {
                label.set_text(&text);
            }
        }
        line.set_tooltip_text(Some(&format!("{path}\n{}", sign_word(change.sign))));
        item.set_accessible_label(&format!("{}, {path}", sign_word(change.sign)));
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

    pub fn chosen(&self) -> Vec<Change> {
        self.list.borrow().iter().filter(|f| f.checked.get()).map(|f| f.change.clone()).collect()
    }

    fn toggle(&self, row: usize) {
        if let Some(file) = self.list.borrow().get(row) {
            file.checked.set(!file.checked.get());
        }
        self.show_checks();
        call(&self.checked);
    }

    pub fn check_all(&self, on: bool) {
        self.list.borrow().iter().for_each(|f| f.checked.set(on));
        self.show_checks();
        call(&self.checked);
    }

    /// Rows on the screen follow the list.
    fn show_checks(&self) {
        let at = self.selection.selected();
        self.is_filling.set(true);
        let count = self.rows.n_items();
        let rows: Vec<_> = (0..count).filter_map(|n| self.rows.item(n)).collect();
        self.rows.splice(0, count, &rows);
        self.selection.set_selected(at);
        self.is_filling.set(false);
    }

    pub fn on_select(&self, run: impl Fn() + 'static) {
        self.selected.replace(Some(Rc::new(run)));
    }

    pub fn on_check(&self, run: impl Fn() + 'static) {
        self.checked.replace(Some(Rc::new(run)));
    }
}
