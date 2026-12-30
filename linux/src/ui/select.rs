//! Selecting by a pattern or by the kind of a file, and the way back to what was selected before.

use super::App;
use super::menu::{self, Choice, Entry};
use super::style::background;
use super::{dialogs, icon_button, label, set_tip};
use gtk::prelude::*;
use margib_core::names::{folded, split_name};
use margib_core::patterns::Patterns;
use margib_core::store::{read_lines, write_lines};
use margib_core::text::{t, tf};
use std::collections::HashSet;
use std::rc::Rc;

/// Patterns that were used, the last one first
const RECENT: &str = "patterns.ini";
const KEPT: usize = 10;

/// A field for a pattern, with the last ones behind a button.
pub fn pattern_field(app: &Rc<App>, text: &str, title: &str) -> (gtk::Box, gtk::Entry) {
    let line = gtk::Box::new(gtk::Orientation::Horizontal, 6);
    let field = gtk::Entry::builder().text(text).hexpand(true).css_classes(["field"]).build();
    field.update_property(&[gtk::accessible::Property::Label(title)]);
    let more = icon_button("down", 15, "small");
    set_tip(&more, t("Recent patterns"));
    let recent = read_lines(RECENT);
    more.set_sensitive(!recent.is_empty());
    line.append(&field);
    line.append(&more);
    let (app, own) = (app.clone(), field.downgrade());
    more.connect_clicked(move |more| {
        let choice = |pattern: &String| {
            let (own, text) = (own.clone(), pattern.clone());
            let choose = move || {
                if let Some(field) = own.upgrade() {
                    field.set_text(&text);
                    field.grab_focus();
                    field.set_position(-1);
                }
            };
            Entry::Choice(Choice::new(pattern, || false, choose))
        };
        menu::popup(&app, more, None, recent.iter().map(choice).collect());
    });
    (line, field)
}

pub async fn remember_pattern(text: &str) {
    let text = text.trim().to_string();
    if !text.is_empty() && text != "*.*" {
        background(move || {
            let others = read_lines(RECENT).into_iter().filter(|l| *l != text);
            write_lines(RECENT, [text.clone()].into_iter().chain(others).take(KEPT).collect::<Vec<_>>());
        })
        .await;
    }
}

pub fn not_understood(piece: &str) -> String {
    tf("I do not understand: {0}", &[&piece])
}

impl App {
    /// Asks for a pattern and tells while it is typed how many files fit.
    pub fn select_by_pattern(self: &Rc<Self>, on: bool) {
        let title = t(if on { "Select by pattern" } else { "Deselect by pattern" });
        let (window, content) = dialogs::frame(&self.window, title, 460);
        window.set_modal(true);
        let (line, field) = pattern_field(self, "*.*", title);
        content.append(&line);
        content.append(&label("*.jpg; *.png    !copy*    >10MB    <7d", "small"));
        let note = label("", "small");
        content.append(&note);
        let (folder, rows) = (self.list().folder(), self.list().rows());
        let tell = move |field: &gtk::Entry| {
            let items = || rows.iter().map(|i| &folder.items[*i as usize]).filter(|i| !i.is_parent);
            let patterns = Patterns::new(&field.text(), margib_core::names::now());
            note.remove_css_class("problem");
            note.set_text(&patterns.map_or(String::new(), |p| tf("{0} of {1} fit", &[&items().filter(|i| p.fit(&folder.name(i), i)).count(), &items().count()])));
            note.clone()
        };
        let tell = Rc::new(tell);
        tell(&field);
        let own = tell.clone();
        field.connect_changed(move |field| drop(own(field)));
        let (answer, _) = dialogs::Answer::<()>::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None)]);
        let accept = gtk::Button::builder().label(t(if on { "Select" } else { "Deselect" })).css_classes(["primary"]).build();
        if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
            line.append(&accept);
        }
        let (app, own) = (self.clone(), field.clone());
        accept.connect_clicked(move |_| {
            let text = own.text();
            let patterns = match Patterns::new(&text, margib_core::names::now()) {
                Ok(patterns) => patterns,
                Err(piece) => {
                    let note = tell(&own);
                    note.add_css_class("problem");
                    return note.set_text(&not_understood(&piece));
                }
            };
            app.keep_selection(app.active());
            app.list().select_where(|folder, item, was| if patterns.fit(&folder.name(item), item) { on } else { was });
            answer.close();
            app.list().grab_focus();
            super::style::spawn(async move { remember_pattern(&text).await });
        });
        field.set_activates_default(true);
        window.set_default_widget(Some(&accept));
        window.present();
        field.grab_focus();
    }

    /// All files with the ending of the one under the cursor; for a folder all folders.
    pub fn select_type(self: &Rc<Self>, on: bool) {
        let folder = self.list().folder();
        let Some(item) = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent) else { return };
        let ending = |name: &str| folded(split_name(name).1);
        let (is_folder, wanted) = (item.is_folder, ending(&folder.name(item)));
        self.keep_selection(self.active());
        self.list().select_where(|folder, item, was| {
            let is_same = item.is_folder == is_folder && (is_folder || ending(&folder.name(item)) == wanted);
            if is_same { on } else { was }
        });
    }

    /// Before the whole selection changes or something is done with it.
    pub fn keep_selection(&self, side: usize) {
        let list = &self.panel(side).list;
        self.exchange_selection(side, Some((list.folder(), list.selected())));
    }

    /// Selects what was selected before; the second time the other way round.
    pub fn restore_selection(self: &Rc<Self>) {
        let list = self.list();
        let Some((old, items)) = self.exchange_selection(self.active(), None) else { return };
        self.keep_selection(self.active());
        let wanted: HashSet<_> = items.iter().map(|i| old.path_of(&old.items[*i as usize])).collect();
        list.select_where(|folder, item, _| wanted.contains(&folder.path_of(item)));
        let folder = list.folder();
        let found = folder.items.iter().filter(|i| !i.is_parent && wanted.contains(&folder.path_of(i))).count();
        if found < wanted.len() {
            self.toast(&tf("Selected: {0}. No longer there: {1}", &[&found, &(wanted.len() - found)]));
        }
    }
}
