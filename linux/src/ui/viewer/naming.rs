//! The field for a new name, in the place of the name below the preview.

use super::super::label;
use gtk::prelude::*;
use margib_core::text::t;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;

/// A button with the key that does the same.
fn button(title: &str, key: &str, class: &str) -> (gtk::Button, gtk::Label) {
    let line = gtk::Box::builder().spacing(7).build();
    line.append(&gtk::Label::new(Some(title)));
    let key = label(key, "keyhint");
    line.append(&key);
    (gtk::Button::builder().child(&line).css_classes([class]).focus_on_click(false).valign(gtk::Align::Center).build(), key)
}

pub struct Field {
    pub root: gtk::Box,
    pub count: gtk::Label,
    pub entry: gtk::Entry,
    ending: gtk::Label,
    pub save: gtk::Button,
    pub save_next: gtk::Button,
    pub cancel: gtk::Button,
    hints: [gtk::Label; 3],
    pub together: gtk::CheckButton,
    pub ideas: gtk::Box,
    problem: gtk::Box,
    why: gtk::Label,
    /// Offers a free name instead of a taken one
    pub free: gtk::Button,
    pub offer: RefCell<String>,
    pub companions: RefCell<Vec<PathBuf>>,
    /// The name as it was, without the ending
    pub old: RefCell<String>,
    is_open: Cell<bool>,
}

impl Field {
    pub fn new() -> Field {
        let (save, a) = button(t("Save"), "Enter", "primary");
        let (save_next, b) = button(t("Save and Next"), "Tab", "button");
        let (cancel, c) = button(t("Cancel"), "Esc", "button");
        let field = Field {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(7).visible(false).build(),
            count: label("", "status"),
            entry: gtk::Entry::builder().hexpand(true).build(),
            ending: label("", "ending"),
            save,
            save_next,
            cancel,
            hints: [a, b, c],
            together: gtk::CheckButton::builder().active(true).focus_on_click(false).build(),
            ideas: gtk::Box::builder().spacing(7).build(),
            problem: gtk::Box::builder().spacing(8).build(),
            why: gtk::Label::builder().css_classes(["problem"]).xalign(0.0).wrap(true).build(),
            free: gtk::Button::builder().css_classes(["button"]).focus_on_click(false).valign(gtk::Align::Center).build(),
            offer: RefCell::default(),
            companions: RefCell::default(),
            old: RefCell::default(),
            is_open: Cell::default(),
        };
        field.entry.update_property(&[gtk::accessible::Property::Label(t("New name"))]);
        let line = gtk::Box::builder().spacing(8).build();
        let frame = gtk::Box::builder().css_classes(["namefield"]).hexpand(true).build();
        frame.append(&field.entry);
        frame.append(&field.ending);
        for part in [field.count.upcast_ref::<gtk::Widget>(), frame.upcast_ref(), field.save.upcast_ref(), field.save_next.upcast_ref(), field.cancel.upcast_ref()] {
            line.append(part);
        }
        field.problem.append(&field.why);
        field.problem.append(&field.free);
        for part in [line.upcast_ref::<gtk::Widget>(), field.problem.upcast_ref(), field.together.upcast_ref(), field.ideas.upcast_ref()] {
            field.root.append(part);
        }
        field
    }

    pub fn is_open(&self) -> bool {
        self.is_open.get()
    }

    pub fn open(&self, stem: &str, ending: &str, count: &str, has_next: bool) {
        self.is_open.set(true);
        self.old.replace(stem.to_string());
        self.ending.set_text(ending);
        self.ending.set_visible(!ending.is_empty());
        self.count.set_text(count);
        self.count.set_visible(!count.is_empty());
        self.save_next.set_visible(has_next);
        self.companions.take();
        self.together.set_visible(false);
        self.together.set_active(true);
        self.show_ideas(&[]);
        self.entry.set_text(stem);
        self.show_problem("", "", "");
        self.root.set_visible(true);
        self.entry.grab_focus();
        self.entry.select_region(0, -1);
    }

    pub fn close(&self) {
        self.is_open.set(false);
        self.root.set_visible(false);
    }

    /// Without the ending that stands beside it.
    pub fn stem(&self) -> String {
        margib_core::naming::clean(&self.entry.text(), &self.ending.text())
    }

    pub fn show_ideas(&self, ideas: &[String]) {
        while let Some(child) = self.ideas.first_child() {
            self.ideas.remove(&child);
        }
        self.ideas.set_visible(!ideas.is_empty());
        if ideas.is_empty() {
            return;
        }
        self.ideas.append(&label(t("Ideas:"), "status"));
        for idea in ideas {
            let text = gtk::Label::builder().label(idea).ellipsize(gtk::pango::EllipsizeMode::End).max_width_chars(40).build();
            let button = gtk::Button::builder().child(&text).css_classes(["chip", "idea"]).focus_on_click(false).build();
            let (entry, idea) = (self.entry.clone(), idea.clone());
            button.connect_clicked(move |_| {
                entry.set_text(&idea);
                entry.grab_focus();
                entry.set_position(-1);
            });
            self.ideas.append(&button);
        }
    }

    /// `offer` is a free name, `title` the text of its button.
    pub fn show_problem(&self, why: &str, title: &str, offer: &str) {
        self.why.set_text(why);
        self.problem.set_visible(!why.is_empty());
        self.free.set_label(title);
        self.free.set_visible(!offer.is_empty());
        self.offer.replace(offer.to_string());
    }

    /// In a narrow window the names of the keys go first.
    pub fn set_narrow(&self, narrow: bool) {
        self.hints.iter().for_each(|h| h.set_visible(!narrow));
    }
}
