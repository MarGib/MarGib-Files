//! A table of texts for the windows of tools. Only rows on the screen have widgets, so it may be long.

use gtk::prelude::*;
use gtk::{gdk, gio, glib};

pub struct Column {
    pub title: &'static str,
    /// 0 takes the room that is left
    pub width: i32,
    pub is_number: bool,
}

pub const fn column(title: &'static str, width: i32) -> Column {
    Column { title, width, is_number: false }
}

pub const fn number(title: &'static str, width: i32) -> Column {
    Column { title, width, is_number: true }
}

pub type Row = Vec<String>;

#[derive(Clone)]
pub struct Table {
    pub root: gtk::ScrolledWindow,
    view: gtk::ColumnView,
    rows: gio::ListStore,
    selection: gtk::SelectionModel,
}

impl Table {
    pub fn new(columns: &[Column], many: bool) -> Self {
        let rows = gio::ListStore::new::<glib::BoxedAnyObject>();
        let selection: gtk::SelectionModel = if many { gtk::MultiSelection::new(Some(rows.clone())).upcast() } else { gtk::SingleSelection::new(Some(rows.clone())).upcast() };
        let view = gtk::ColumnView::builder().model(&selection).hexpand(true).vexpand(true).build();
        for (n, column) in columns.iter().enumerate() {
            let factory = gtk::SignalListItemFactory::new();
            let is_number = column.is_number;
            factory.connect_setup(move |_, item| {
                let cell = gtk::Label::builder().xalign(if is_number { 1.0 } else { 0.0 }).ellipsize(gtk::pango::EllipsizeMode::Middle).build();
                if let Some(item) = item.downcast_ref::<gtk::ListItem>() {
                    item.set_child(Some(&cell));
                }
            });
            factory.connect_bind(move |_, item| {
                let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
                if let (Some(row), Some(cell)) = (item.item().and_downcast::<glib::BoxedAnyObject>(), item.child().and_downcast::<gtk::Label>()) {
                    cell.set_text(row.borrow::<Row>().get(n).map_or("", String::as_str));
                }
            });
            let made = gtk::ColumnViewColumn::builder().title(column.title).factory(&factory).resizable(true).build();
            if column.width == 0 {
                made.set_expand(true);
            } else {
                made.set_fixed_width(column.width);
            }
            view.append_column(&made);
        }
        let root = gtk::ScrolledWindow::builder().child(&view).vexpand(true).css_classes(["box", "rows"]).overflow(gtk::Overflow::Hidden).build();
        Table { root, view, rows, selection }
    }

    pub fn add(&self, rows: impl IntoIterator<Item = Row>) {
        let new: Vec<_> = rows.into_iter().map(glib::BoxedAnyObject::new).collect();
        self.rows.splice(self.rows.n_items(), 0, &new);
    }

    pub fn set(&self, rows: impl IntoIterator<Item = Row>) {
        let new: Vec<_> = rows.into_iter().map(glib::BoxedAnyObject::new).collect();
        self.rows.splice(0, self.rows.n_items(), &new);
    }

    pub fn selected(&self) -> Vec<usize> {
        let set = self.selection.selection();
        (0..set.size()).map(|n| set.nth(n as u32) as usize).collect()
    }

    /// Enter or a double click on a row.
    pub fn on_open(&self, run: impl Fn(usize) + 'static) {
        self.view.connect_activate(move |_, row| run(row as usize));
    }

    /// Space on a row; the table would only select it.
    pub fn on_space(&self, run: impl Fn(usize) + 'static) {
        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let selection = self.selection.downgrade();
        keys.connect_key_pressed(move |_, key, _, state| {
            if key != gdk::Key::space || state.intersects(gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::SHIFT_MASK) {
                return glib::Propagation::Proceed;
            }
            if let Some(set) = selection.upgrade().map(|s| s.selection()).filter(|s| !s.is_empty()) {
                run(set.nth(0) as usize);
            }
            glib::Propagation::Stop
        });
        self.view.add_controller(keys);
    }

    pub fn focus(&self) {
        self.view.grab_focus();
    }
}
