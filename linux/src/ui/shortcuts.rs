//! All keyboard shortcuts in one table with a search. The rows come from the menus, so nothing can be missing.

use super::App;
use super::commands::{self, Command, MENUS, show_keys};
use super::menu::Entry;
use super::table::{Table, column};
use super::tools::{bottom, close_button, wide_frame};
use super::{dialogs, label};
use gtk::prelude::*;
use margib_core::names::strip_diacritics;
use margib_core::text::{plain, t};
use std::rc::Rc;

/// Keys that work only in the list and are in no menu.
pub const LIST_KEYS: [(&str, &str); 5] =
    [("Open", "Enter"), ("Mark and go down", "Insert Shift+Space"), ("Select by Pattern…", "+"), ("Deselect by Pattern…", "−"), ("Invert Selection", "*")];

pub fn all_keys_of(command: &Command) -> Vec<String> {
    command.keys().split(' ').take_while(|k| !k.is_empty()).map(show_keys).collect()
}

/// Every command that has keys, in the order of the menus.
pub fn all_keys(app: &Rc<App>) -> Vec<(&'static str, Vec<&'static Command>)> {
    fn collect(entries: Vec<Entry>, found: &mut Vec<&'static Command>) {
        for entry in entries {
            match entry {
                Entry::Command(command) if !command.first_key().is_empty() => found.push(command),
                Entry::Group(_, _, inside) => collect(inside, found),
                _ => {}
            }
        }
    }
    let menus = MENUS.map(|menu| {
        let mut found = Vec::new();
        collect(commands::menu(app, menu), &mut found);
        (menu, found)
    });
    menus.into_iter().filter(|m| !m.1.is_empty()).collect()
}

pub fn show(app: &Rc<App>) {
    let (window, content) = wide_frame(app, t("Keyboard Shortcuts"), 600, 560);
    let mut rows: Vec<Vec<String>> = LIST_KEYS.iter().map(|(title, keys)| vec![plain(title).into(), keys.split(' ').map(show_keys).collect::<Vec<_>>().join("   ")]).collect();
    if commands::is_like_commander() {
        rows.push(vec![t("Mark and stay").into(), show_keys("Space")]);
    }
    rows.push(vec![t(if app.options().typing_filters { "Filter the list" } else { "Jump to a name" }).into(), t("letters").into()]);
    let commands = all_keys(app).into_iter().flat_map(|menu| menu.1);
    rows.extend(commands.map(|c| vec![c.whole_title(app), all_keys_of(c).join("   ")]));

    let search = gtk::Entry::builder().placeholder_text(plain("Search")).css_classes(["field"]).build();
    search.update_property(&[gtk::accessible::Property::Label(plain("Search"))]);
    let table = Table::new(t("Keyboard Shortcuts"), &[column(t("Command"), 0), column(t("Keys"), 220)], false);
    let nothing = dialogs::text(t("Nothing found"));
    nothing.set_visible(false);
    table.set(rows.iter().cloned());
    for part in [search.upcast_ref::<gtk::Widget>(), table.root.upcast_ref(), nothing.upcast_ref()] {
        content.append(part);
    }
    content.append(&bottom(&label(t("Dragging copies; hold Shift to move."), "small"), &[&close_button(&window)]));
    let small = |text: &str| strip_diacritics(&text.to_lowercase());
    search.connect_changed(move |search| {
        let typed = small(search.text().trim());
        // "ctrl f" finds Ctrl+F too
        let words: Vec<&str> = typed.split_whitespace().collect();
        let mut found: Vec<_> = rows.iter().filter(|row| words.iter().all(|w| row.iter().any(|cell| small(cell).contains(w)))).cloned().collect();
        // The one with exactly these keys first
        let keys = words.join("+");
        found.sort_by_key(|row| !row[1].split("   ").any(|own| small(own) == keys));
        nothing.set_visible(found.is_empty());
        table.set(found);
    });
    window.present();
    search.grab_focus();
}
