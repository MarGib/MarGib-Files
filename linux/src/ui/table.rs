//! A table of texts for the windows of tools. Only rows on the screen have widgets, so it may be long.

use super::icons::Icon;
use gtk::prelude::*;
use gtk::{Widget, gdk, gio, glib};
use margib_core::theme::Kind;
use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

pub struct Column {
    pub title: String,
    /// 0 takes the room that is left
    pub width: i32,
    pub is_number: bool,
}

pub fn column(title: &str, width: i32) -> Column {
    Column { title: title.into(), width, is_number: false }
}

pub fn number(title: &str, width: i32) -> Column {
    Column { title: title.into(), width, is_number: true }
}

pub type Row = Vec<String>;

#[derive(Clone)]
pub struct Table {
    pub root: gtk::ScrolledWindow,
    view: gtk::ColumnView,
    rows: gio::ListStore,
    selection: gtk::SelectionModel,
    /// Which color each row has, when not all of them are alike
    kinds: Rc<RefCell<Vec<&'static str>>>,
    checked: Rc<RefCell<Vec<bool>>>,
    columns: Rc<Vec<gtk::ColumnViewColumn>>,
}

/// A column in which every row has a button with a choice.
#[derive(Clone)]
pub struct Choices {
    column: gtk::ColumnViewColumn,
    /// Those on the screen, by their rows
    buttons: Rc<RefCell<HashMap<usize, gtk::Button>>>,
    text: Rc<dyn Fn(usize) -> &'static str>,
}

impl Choices {
    pub fn show(&self, on: bool) {
        self.column.set_visible(on);
    }

    pub fn is_shown(&self) -> bool {
        self.column.is_visible()
    }

    /// Something else has been chosen.
    pub fn update(&self) {
        self.buttons.borrow().iter().for_each(|(row, button)| button.set_label((self.text)(*row)));
    }
}

/// Gives a whole row its color; without one every second row is a little darker. Only for cells on the screen: a row that is still being made belongs to nobody,
/// and asking for it here would free it.
fn paint(cell: &gtk::Label, item: &gtk::ListItem, kinds: &RefCell<Vec<&'static str>>) {
    if let Some(row) = cell.parent().and_then(|c| c.parent()) {
        let place = item.position() as usize;
        let class = kinds.borrow().get(place).copied().filter(|k| !k.is_empty()).unwrap_or(if place % 2 == 1 { "odd" } else { "even" });
        row.set_css_classes(&class.split(' ').collect::<Vec<_>>());
    }
}

impl Table {
    pub fn new(name: &str, columns: &[Column], many: bool) -> Self {
        let rows = gio::ListStore::new::<glib::BoxedAnyObject>();
        let selection: gtk::SelectionModel = if many { gtk::MultiSelection::new(Some(rows.clone())).upcast() } else { gtk::SingleSelection::new(Some(rows.clone())).upcast() };
        let view = gtk::ColumnView::builder().model(&selection).hexpand(true).vexpand(true).build();
        super::set_name(&view, name);
        // The rows are in a list of their own inside of it
        if let Some(list) = view.last_child() {
            super::set_name(&list, name);
        }
        let kinds: Rc<RefCell<Vec<&'static str>>> = Rc::default();
        let mut all = Vec::with_capacity(columns.len());
        for (n, column) in columns.iter().enumerate() {
            let factory = gtk::SignalListItemFactory::new();
            let is_number = column.is_number;
            let of_rows = kinds.clone();
            factory.connect_setup(move |_, item| {
                let cell = gtk::Label::builder().xalign(if is_number { 1.0 } else { 0.0 }).ellipsize(gtk::pango::EllipsizeMode::Middle).build();
                let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
                if n == 0 {
                    let (kinds, item) = (of_rows.clone(), item.downgrade());
                    cell.connect_map(move |cell| {
                        if let Some(item) = item.upgrade() {
                            paint(cell, &item, &kinds);
                        }
                    });
                }
                item.set_child(Some(&cell));
            });
            let own = kinds.clone();
            factory.connect_bind(move |_, item| {
                let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
                if let (Some(row), Some(cell)) = (item.item().and_downcast::<glib::BoxedAnyObject>(), item.child().and_downcast::<gtk::Label>()) {
                    cell.set_text(row.borrow::<Row>().get(n).map_or("", String::as_str));
                    if n == 0 && cell.is_mapped() {
                        paint(&cell, item, &own);
                    }
                }
            });
            let made = gtk::ColumnViewColumn::builder().title(&column.title).factory(&factory).resizable(true).build();
            if column.width == 0 {
                made.set_expand(true);
            } else {
                made.set_fixed_width(column.width);
            }
            view.append_column(&made);
            all.push(made);
        }
        let root = gtk::ScrolledWindow::builder().child(&view).vexpand(true).css_classes(["box", "rows"]).overflow(gtk::Overflow::Hidden).build();
        Table { root, view, rows, selection, kinds, checked: Rc::default(), columns: Rc::new(all) }
    }

    /// Puts the icon of its file in front of each row, before the boxes are added.
    pub fn add_icons(&self, kind: impl Fn(usize) -> Option<Kind> + 'static) {
        let factory = gtk::SignalListItemFactory::new();
        factory.connect_setup(|_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            let icon = Icon::new("", 18);
            let own = icon.downgrade();
            item.connect_selected_notify(move |item| {
                if let Some((icon, (kind, _))) = own.upgrade().and_then(|i| Some((i.clone(), i.file()?))) {
                    icon.set_file(kind, item.is_selected());
                }
            });
            item.set_child(Some(&icon));
        });
        factory.connect_bind(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            if let (Some(icon), Some(kind)) = (item.child().and_downcast::<Icon>(), kind(item.position() as usize)) {
                icon.set_file(kind, item.is_selected());
            }
        });
        self.view.insert_column(0, &gtk::ColumnViewColumn::builder().factory(&factory).fixed_width(34).build());
    }

    /// Puts a box to check in front of each row that can have one; Space changes the ones of the selected rows.
    pub fn add_checks(&self, checked: Vec<bool>, has_box: impl Fn(usize) -> bool + 'static, changed: impl Fn(&[bool]) + 'static) {
        self.checked.replace(checked);
        let has_box = Rc::new(has_box);
        let changed = Rc::new(changed);
        let factory = gtk::SignalListItemFactory::new();
        let (state, tell) = (self.checked.clone(), changed.clone());
        factory.connect_setup(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            let check = gtk::CheckButton::builder().focusable(false).build();
            let (own, state, tell) = (item.downgrade(), state.clone(), tell.clone());
            check.connect_toggled(move |check| {
                let Some(row) = own.upgrade().map(|i| i.position() as usize) else { return };
                let is_new = state.borrow().get(row).is_some_and(|was| *was != check.is_active());
                if is_new {
                    state.borrow_mut()[row] = check.is_active();
                    tell(&state.borrow());
                }
            });
            item.set_child(Some(&check));
        });
        // The boxes that are on the screen now, by their rows
        let boxes: Rc<RefCell<HashMap<usize, gtk::CheckButton>>> = Rc::default();
        let (state, shown, has) = (self.checked.clone(), boxes.clone(), has_box.clone());
        factory.connect_bind(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            let row = item.position() as usize;
            let is_on = state.borrow().get(row) == Some(&true);
            if let Some(check) = item.child().and_downcast::<gtk::CheckButton>() {
                check.set_active(is_on);
                check.set_visible(has(row));
                if let Some(texts) = item.item().and_downcast::<glib::BoxedAnyObject>() {
                    let texts = texts.borrow::<Row>();
                    check.update_property(&[gtk::accessible::Property::Label(&texts.join(" "))]);
                }
                shown.borrow_mut().insert(row, check);
            }
        });
        let shown = boxes.clone();
        factory.connect_unbind(move |_, item| {
            if let Some(item) = item.downcast_ref::<gtk::ListItem>() {
                shown.borrow_mut().remove(&(item.position() as usize));
            }
        });
        self.view.insert_column(0, &gtk::ColumnViewColumn::builder().factory(&factory).fixed_width(34).build());
        let own = self.clone();
        self.on_space(move |_| {
            let mut rows = own.selected();
            rows.retain(|row| has_box(*row));
            let Some(first) = rows.first() else { return };
            let on = !own.checked.borrow()[*first];
            rows.iter().for_each(|row| own.checked.borrow_mut()[*row] = on);
            let visible: Vec<_> = rows.iter().filter_map(|row| boxes.borrow().get(row).cloned()).collect();
            visible.iter().for_each(|check| check.set_active(on));
            changed(&own.checked.borrow());
        });
    }

    /// `text` is what is chosen in a row, and `pick` opens the choice at its button.
    pub fn add_choices(&self, title: &str, width: i32, text: impl Fn(usize) -> &'static str + 'static, pick: impl Fn(usize, &gtk::Button, &Choices) + 'static) -> Choices {
        let factory = gtk::SignalListItemFactory::new();
        let column = gtk::ColumnViewColumn::builder().title(title).factory(&factory).fixed_width(width).build();
        let choices = Choices { column, buttons: Rc::default(), text: Rc::new(text) };
        let (own, pick) = (choices.clone(), Rc::new(pick));
        factory.connect_setup(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            let button = gtk::Button::builder().css_classes(["choice"]).focusable(false).halign(gtk::Align::Start).build();
            let (row, buttons, text, column, pick) = (item.downgrade(), Rc::downgrade(&own.buttons), own.text.clone(), own.column.downgrade(), pick.clone());
            button.connect_clicked(move |button| {
                if let (Some(row), Some(buttons), Some(column)) = (row.upgrade(), buttons.upgrade(), column.upgrade()) {
                    pick(row.position() as usize, button, &Choices { column, buttons, text: text.clone() });
                }
            });
            item.set_child(Some(&button));
        });
        let own = choices.clone();
        factory.connect_bind(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            if let Some(button) = item.child().and_downcast::<gtk::Button>() {
                let row = item.position() as usize;
                button.set_label((own.text)(row));
                own.buttons.borrow_mut().insert(row, button);
            }
        });
        let buttons = choices.buttons.clone();
        factory.connect_unbind(move |_, item| {
            if let Some(item) = item.downcast_ref::<gtk::ListItem>() {
                buttons.borrow_mut().remove(&(item.position() as usize));
            }
        });
        self.view.append_column(&choices.column);
        choices
    }

    /// The boxes of the next rows.
    pub fn set_checked(&self, checked: Vec<bool>) {
        self.checked.replace(checked);
    }

    /// A click on a title asks for another order. `run` gets the column and whether the largest come first, and gives the rows anew.
    pub fn on_sort(&self, first: usize, falling: bool, run: impl Fn(usize, bool) + 'static) {
        for column in &*self.columns {
            // The table has only texts, so it does not sort them itself
            column.set_sorter(Some(&gtk::CustomSorter::new(|_, _| gtk::Ordering::Equal)));
        }
        self.view.sort_by_column(self.columns.get(first), if falling { gtk::SortType::Descending } else { gtk::SortType::Ascending });
        let columns = self.columns.clone();
        if let Some(sorter) = self.view.sorter().and_downcast::<gtk::ColumnViewSorter>() {
            sorter.connect_changed(move |sorter, _| {
                if let Some(n) = sorter.primary_sort_column().and_then(|c| columns.iter().position(|own| *own == c)) {
                    run(n, sorter.primary_sort_order() == gtk::SortType::Descending);
                }
            });
        }
    }

    pub fn checked(&self) -> Vec<usize> {
        self.checked.borrow().iter().enumerate().filter(|(_, on)| **on).map(|(row, _)| row).collect()
    }

    /// The rows get CSS classes, to be given before the rows themselves.
    pub fn set_kinds(&self, kinds: Vec<&'static str>) {
        self.kinds.replace(kinds);
    }

    /// Selects a row and brings it into view.
    pub fn show_row(&self, row: usize) {
        self.view.scroll_to(row as u32, None, gtk::ListScrollFlags::SELECT, None);
    }

    pub fn add(&self, rows: impl IntoIterator<Item = Row>) {
        self.splice(self.rows.n_items(), 0, rows);
    }

    pub fn set(&self, rows: impl IntoIterator<Item = Row>) {
        self.splice(0, self.rows.n_items(), rows);
    }

    fn splice(&self, at: u32, removed: u32, rows: impl IntoIterator<Item = Row>) {
        let new: Vec<_> = rows.into_iter().map(glib::BoxedAnyObject::new).collect();
        self.rows.splice(at, removed, &new);
    }

    pub fn selected(&self) -> Vec<usize> {
        let set = self.selection.selection();
        (0..set.size()).map(|n| set.nth(n as u32) as usize).collect()
    }

    /// Enter or a double click on a row.
    pub fn on_open(&self, run: impl Fn(usize) + 'static) {
        let run = Rc::new(run);
        let own = run.clone();
        self.view.connect_activate(move |_, row| own(row as usize));
        // The first click brings a half hidden row into view. The row has moved then, and by itself it would not take
        // the second click for a double one.
        let clicks = gtk::GestureClick::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let selection = self.selection.downgrade();
        clicks.connect_pressed(move |clicks, count, x, y| {
            let mut above = std::iter::successors(clicks.widget().and_then(|v| v.pick(x, y, gtk::PickFlags::DEFAULT)), Widget::parent);
            let is_on_row = above.find(|w| w.css_name() == "row" || w.is::<gtk::CheckButton>()).is_some_and(|w| !w.is::<gtk::CheckButton>());
            if count == 2
                && is_on_row
                && let Some(chosen) = selection.upgrade().map(|s| s.selection()).filter(|s| s.size() == 1)
            {
                clicks.set_state(gtk::EventSequenceState::Claimed);
                run(chosen.nth(0) as usize);
            }
        });
        self.view.add_controller(clicks);
    }

    /// Space on a row; the table would only select it.
    pub fn on_space(&self, run: impl Fn(usize) + 'static) {
        let selection = self.selection.downgrade();
        let keys = super::keys::first(move |key, _, state| {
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
