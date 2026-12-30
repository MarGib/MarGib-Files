//! Tab completes a path in a field: as far as all folders agree, then one after another from a list below.

use super::menu::new_popover;
use super::style::{blocking, spawn};
use super::{add_row, label};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::text::t;
use margib_core::{Cancel, places};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

const SHOWN: i32 = 9;
/// A disk that answers sooner needs no words
const PATIENCE: Duration = Duration::from_millis(150);

struct Completer {
    field: glib::WeakRef<gtk::Entry>,
    popover: gtk::Popover,
    list: gtk::ListBox,
    scroll: gtk::ScrolledWindow,
    /// The path up to the last slash, and the folders in it that fit
    above: RefCell<String>,
    names: RefCell<Vec<String>>,
    reading: RefCell<Cancel>,
    is_filling: Cell<bool>,
    /// The text for which there is nothing more to complete
    done: RefCell<String>,
    resolve: Box<dyn Fn(&str) -> PathBuf>,
}

/// Lets Tab complete paths in the field. `resolve` gives the path of a text.
/// With `any` everything that is typed is a path, otherwise only what looks like one.
pub fn attach(field: &gtk::Entry, any: bool, resolve: impl Fn(&str) -> PathBuf + 'static) {
    let list = gtk::ListBox::builder().selection_mode(gtk::SelectionMode::Browse).css_classes(["files"]).build();
    let scroll = gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).propagate_natural_width(true).child(&list).build();
    let popover = new_popover(gtk::PositionType::Bottom);
    // The keyboard stays in the field
    popover.set_autohide(false);
    popover.set_can_focus(false);
    popover.set_halign(gtk::Align::Start);
    popover.set_child(Some(&scroll));
    popover.set_parent(field);
    let own = Rc::new(Completer {
        field: field.downgrade(),
        popover,
        list,
        scroll,
        above: Default::default(),
        names: Default::default(),
        reading: Default::default(),
        is_filling: Default::default(),
        done: RefCell::new(field.text().into()),
        resolve: Box::new(resolve),
    });
    let keys = super::keys::first({
        let own = Rc::downgrade(&own);
        move |key, _, mods| match own.upgrade() {
            Some(own) if own.key(key, mods, any) => glib::Propagation::Stop,
            _ => glib::Propagation::Proceed,
        }
    });
    field.add_controller(keys);
    let weak = Rc::downgrade(&own);
    field.connect_changed(move |_| {
        if let Some(own) = weak.upgrade().filter(|o| !o.is_filling.get()) {
            own.stop();
        }
    });
    let leave = gtk::EventControllerFocus::new();
    let weak = Rc::downgrade(&own);
    leave.connect_leave(move |_| weak.upgrade().into_iter().for_each(|o| o.stop()));
    field.add_controller(leave);
    let weak = Rc::downgrade(&own);
    own.list.connect_row_activated(move |_, row| {
        if let Some(own) = weak.upgrade() {
            own.take(row.index());
            own.stop();
            if let Some(field) = own.field.upgrade() {
                field.grab_focus_without_selecting();
            }
        }
    });
    // It lives as long as the field
    let own = RefCell::new(Some(own));
    field.connect_destroy(move |_| {
        if let Some(own) = own.take() {
            own.popover.unparent();
        }
    });
}

impl Completer {
    fn stop(&self) {
        self.reading.borrow().cancel();
        self.popover.popdown();
        self.names.take();
    }

    fn write(&self, text: &str) {
        let Some(field) = self.field.upgrade() else { return };
        self.is_filling.set(true);
        field.set_text(text);
        field.set_position(-1);
        self.is_filling.set(false);
    }

    fn take(&self, n: i32) {
        let name = self.names.borrow().get(n as usize).cloned();
        if let Some(name) = name {
            self.write(&format!("{}{name}/", self.above.borrow()));
        }
    }

    fn key(self: &Rc<Self>, key: gdk::Key, mods: gdk::ModifierType, any: bool) -> bool {
        use gdk::ModifierType as Mods;
        if mods.intersects(Mods::CONTROL_MASK | Mods::ALT_MASK) {
            return false;
        }
        let count = self.names.borrow().len() as i32;
        let is_open = self.popover.is_visible() && count > 0;
        let now = self.list.selected_row().map(|r| r.index());
        let step = match key {
            gdk::Key::Down => 1,
            gdk::Key::Up | gdk::Key::ISO_Left_Tab => -1,
            gdk::Key::Tab => 1 - 2 * i32::from(mods.contains(Mods::SHIFT_MASK)),
            gdk::Key::Escape if self.popover.is_visible() => {
                self.stop();
                self.done.replace(self.field.upgrade().map(|f| f.text().into()).unwrap_or_default());
                return true;
            }
            _ => return false,
        };
        if is_open {
            let next = now.map_or(if step > 0 { 0 } else { count - 1 }, |n| (n + step + count) % count);
            let row = self.list.row_at_index(next);
            self.list.select_row(row.as_ref());
            if let Some(row) = row {
                let (bar, height) = (self.scroll.vadjustment(), f64::from(row.height()));
                bar.clamp_page(f64::from(next) * height, f64::from(next + 1) * height);
            }
            self.take(next);
            return true;
        }
        let Some(text) = self.field.upgrade().map(|f| f.text()) else { return false };
        // Otherwise the keyboard could never leave the field
        if step < 0 || key == gdk::Key::Down || text.is_empty() || !any && !places::is_path(&text) || *self.done.borrow() == text {
            return false;
        }
        self.complete(text.into(), any);
        true
    }

    fn complete(self: &Rc<Self>, text: String, leaves: bool) {
        self.reading.borrow().cancel();
        let cancel = Cancel::default();
        self.reading.replace(cancel.clone());
        let own = self.clone();
        glib::timeout_add_local_once(PATIENCE, {
            let (own, cancel) = (Rc::downgrade(self), cancel.clone());
            move || {
                if let Some(own) = own.upgrade().filter(|_| !cancel.is_set()) {
                    own.show(&[t("Reading…").to_string()]);
                }
            }
        });
        spawn(async move {
            let (typed, folder, asked) = (text.clone(), (own.resolve)(places::folder_part(&text)), cancel.clone());
            let found = blocking(move || places::complete(&typed, &folder, &asked)).await;
            if cancel.is_set() {
                return;
            }
            cancel.cancel();
            own.popover.popdown();
            // A folder that is not there yet has nothing to add, and Tab goes on
            let Ok(found) = found else { return };
            let (fresh, names) = found.unwrap_or_else(|_| (text.clone(), Vec::new()));
            if fresh == text && names.len() < 2 {
                let is_whole = leaves && (text.ends_with('/') || names.is_empty());
                own.done.replace(text);
                if let Some(root) = own.field.upgrade().and_then(|f| f.root()).filter(|_| is_whole) {
                    root.child_focus(gtk::DirectionType::TabForward);
                }
                return;
            }
            own.write(&fresh);
            if names.len() > 1 {
                own.above.replace(fresh[..fresh.rfind('/').map_or(0, |at| at + 1)].into());
                own.show(&names);
                own.names.replace(names);
            }
        });
    }

    fn show(&self, names: &[String]) {
        while let Some(row) = self.list.first_child() {
            self.list.remove(&row);
        }
        for name in names {
            add_row(&self.list, &label(name, "name"), name);
        }
        self.list.unselect_all();
        let row = self.list.measure(gtk::Orientation::Vertical, -1).1 / names.len().max(1) as i32;
        self.scroll.set_max_content_height(row * SHOWN + row / 2);
        self.scroll.vadjustment().set_value(0.0);
        // Below the last letters
        self.popover.popup();
    }
}
