//! Passwords of backups in the keyring of the system, only when the user wants it.

use super::servers::{Bus, call};
use gtk::prelude::*;
use gtk::{gio, glib};
use std::collections::HashMap;

const SERVICE: &str = "/org/freedesktop/secrets";
const SCHEMA: &str = "io.github.margib.MarGibFiles.Backup";

fn bus() -> Option<gio::DBusConnection> {
    gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok()
}

fn words(id: &str) -> HashMap<String, String> {
    [("xdg:schema", SCHEMA), ("backup", id)].map(|(k, v)| (k.to_string(), v.to_string())).into()
}

fn items(bus: Bus, id: &str) -> Vec<String> {
    let found = call(bus, SERVICE, "Service", "SearchItems", Some(&(words(id),).to_variant()));
    found.iter().flat_map(|f| f.iter()).flat_map(|list| list.iter().collect::<Vec<_>>()).filter_map(|item| item.str().map(String::from)).collect()
}

fn session(bus: Bus) -> Option<glib::Variant> {
    Some(call(bus, SERVICE, "Service", "OpenSession", Some(&("plain", "".to_variant().to_variant()).to_variant()))?.child_value(1))
}

/// Without a question: a locked keyring stays locked.
pub fn read(id: &str) -> Option<String> {
    let bus = bus()?;
    let first = items(&bus, id).into_iter().next()?;
    let session = session(&bus)?;
    let secret = call(&bus, &first, "Item", "GetSecret", Some(&glib::Variant::tuple_from_iter([&session])));
    call(&bus, session.str()?, "Session", "Close", None);
    String::from_utf8(secret?.child_value(0).child_value(2).fixed_array::<u8>().ok()?.to_vec()).ok()
}

/// Whether the keyring has taken it.
pub fn write(id: &str, title: &str, password: &str) -> bool {
    let write = || {
        let bus = bus()?;
        let place = call(&bus, SERVICE, "Service", "ReadAlias", Some(&("default",).to_variant()))?.child_value(0);
        let place = place.str().filter(|p| *p != "/")?.to_string();
        let session = session(&bus)?;
        let about =
            HashMap::from([("org.freedesktop.Secret.Item.Label".to_string(), title.to_variant()), ("org.freedesktop.Secret.Item.Attributes".to_string(), words(id).to_variant())]);
        let secret = glib::Variant::tuple_from_iter([session.clone(), Vec::<u8>::new().to_variant(), password.as_bytes().to_vec().to_variant(), "text/plain".to_variant()]);
        let made = call(&bus, &place, "Collection", "CreateItem", Some(&glib::Variant::tuple_from_iter([about.to_variant(), secret, true.to_variant()])));
        call(&bus, session.str()?, "Session", "Close", None);
        // A locked keyring would want to ask first
        made.filter(|m| m.child_value(0).str().is_some_and(|item| item != "/"))
    };
    write().is_some()
}

pub fn forget(id: &str) {
    if let Some(bus) = bus() {
        for item in items(&bus, id) {
            call(&bus, &item, "Item", "Delete", None);
        }
    }
}
