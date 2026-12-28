//! Keys that a window takes before what has the focus in it, but not while a character is being composed: then Enter,
//! Tab, Esc and the arrows belong to the list of characters, as in Japanese, Chinese and Korean.

use gtk::prelude::*;
use gtk::{gdk, glib};
use std::cell::{Cell, RefCell};

thread_local! {
    static COMPOSES: Cell<bool> = const { Cell::new(false) };
    /// The field that has the focus, with the signal that tells about composing
    static FIELD: RefCell<Option<(glib::WeakRef<gtk::Widget>, glib::SignalHandlerId)>> = const { RefCell::new(None) };
}

pub fn first(run: impl Fn(gdk::Key, u32, gdk::ModifierType) -> glib::Propagation + 'static) -> gtk::EventControllerKey {
    let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
    listen(&keys, run);
    keys
}

pub fn listen(keys: &gtk::EventControllerKey, run: impl Fn(gdk::Key, u32, gdk::ModifierType) -> glib::Propagation + 'static) {
    keys.connect_key_pressed(move |_, key, code, state| if COMPOSES.get() { glib::Propagation::Proceed } else { run(key, code, state) });
}

/// Follows the field that has the focus in a window.
pub fn watch(window: &impl IsA<gtk::Window>) {
    window.connect_focus_widget_notify(follow);
    window.connect_is_active_notify(follow);
}

fn follow(window: &impl IsA<gtk::Window>) {
    if !window.is_active() {
        return;
    }
    if let Some((field, signal)) = FIELD.take()
        && let Some(field) = field.upgrade()
    {
        field.disconnect(signal);
    }
    COMPOSES.set(false);
    let Some(field) = gtk::prelude::GtkWindowExt::focus(window) else { return };
    let changed = |text: &str| COMPOSES.set(!text.is_empty());
    let signal = if let Some(line) = field.downcast_ref::<gtk::Text>() {
        line.connect_preedit_changed(move |_, text| changed(text))
    } else if let Some(text) = field.downcast_ref::<gtk::TextView>() {
        text.connect_preedit_changed(move |_, text| changed(text))
    } else {
        return;
    };
    FIELD.set(Some((field.downgrade(), signal)));
}
