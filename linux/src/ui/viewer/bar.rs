//! The bar below the preview: where the file stands, its name, what is known about it, and buttons.

use super::super::icons::Icon;
use super::super::{label, set_tip};
use gtk::prelude::*;
use margib_core::text::{t, tf};
use margib_core::theme::Kind;

fn button(symbol: &str) -> gtk::Button {
    gtk::Button::builder().child(&Icon::new(symbol, 17)).css_classes(["button"]).focus_on_click(false).valign(gtk::Align::Center).build()
}

fn words(title: &str) -> gtk::Button {
    // Space closes the window, so these buttons do not take the keyboard
    gtk::Button::builder().label(title).css_classes(["button"]).focusable(false).valign(gtk::Align::Center).build()
}

/// "Next photo" is another word in many languages for each kind.
pub fn turn_title(kind: Option<Kind>, forward: bool) -> &'static str {
    match (kind, forward) {
        (Some(Kind::Img), true) => t("Next photo (N)"),
        (Some(Kind::Img), false) => t("Previous photo (B)"),
        (Some(Kind::Video), true) => t("Next video (N)"),
        (Some(Kind::Video), false) => t("Previous video (B)"),
        (Some(Kind::Audio), true) => t("Next track (N)"),
        (Some(Kind::Audio), false) => t("Previous track (B)"),
        (Some(Kind::Book), true) => t("Next book (N)"),
        (Some(Kind::Book), false) => t("Previous book (B)"),
        (_, true) => t("Next file (N)"),
        (_, false) => t("Previous file (B)"),
    }
}

pub struct Bar {
    pub root: gtk::Box,
    /// The bar without the field for a name
    pub plain: gtk::Box,
    pub previous: gtk::Button,
    pub next: gtk::Button,
    pub count: gtk::Label,
    pub name: gtk::Button,
    name_text: gtk::Label,
    pencil: Icon,
    pub facts: gtk::Label,
    /// Beside a message: undoes what it tells about
    pub undo: gtk::Button,
    pub trash: gtk::Button,
    pub to_panel: gtk::Button,
    pub list: gtk::ToggleButton,
    pub share: gtk::Button,
    pub more: gtk::Button,
    pub edit: gtk::Button,
    pub reveal: gtk::Button,
    pub open: gtk::Button,
}

impl Bar {
    pub fn new() -> Bar {
        let name_text = gtk::Label::builder().ellipsize(gtk::pango::EllipsizeMode::Middle).xalign(0.0).css_classes(["filename"]).build();
        let pencil = Icon::new("edit", 14);
        let line = gtk::Box::builder().spacing(6).build();
        line.append(&name_text);
        line.append(&pencil);
        let bar = Bar {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["viewbar"]).build(),
            plain: gtk::Box::builder().spacing(8).build(),
            previous: button("back"),
            next: button("forward"),
            count: gtk::Label::builder().css_classes(["status", "count"]).build(),
            name: gtk::Button::builder().child(&line).css_classes(["filebutton"]).focus_on_click(false).halign(gtk::Align::Start).build(),
            name_text,
            pencil,
            facts: label("", "status"),
            undo: gtk::Button::builder().label(t("Undo")).css_classes(["link"]).focus_on_click(false).visible(false).build(),
            trash: button("moveToTrash"),
            to_panel: button("toPanel"),
            list: gtk::ToggleButton::builder().child(&Icon::new("list", 17)).css_classes(["button"]).focus_on_click(false).valign(gtk::Align::Center).build(),
            share: button("share"),
            more: button("more"),
            edit: words(t("Edit Text")),
            reveal: words(t("Show in Files")),
            open: words(t("Open")),
        };
        set_tip(&bar.more, t("More"));
        set_tip(&bar.share, t("Share (S)"));
        set_tip(&bar.list, t("List of files (L)"));
        bar.name.set_tooltip_text(Some(t("Rename (F2)")));
        let about = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).valign(gtk::Align::Center).build();
        about.append(&bar.name);
        let facts = gtk::Box::builder().spacing(8).build();
        facts.append(&bar.facts);
        facts.append(&bar.undo);
        about.append(&facts);
        for part in [bar.previous.upcast_ref::<gtk::Widget>(), bar.count.upcast_ref(), bar.next.upcast_ref(), about.upcast_ref()] {
            bar.plain.append(part);
        }
        for part in [&bar.trash, &bar.to_panel, bar.list.upcast_ref(), &bar.share, &bar.edit, &bar.reveal, &bar.open, &bar.more] {
            bar.plain.append(part);
        }
        bar.root.append(&bar.plain);
        bar
    }

    /// `is_media` has a name and symbols; the other files have one line and words.
    pub fn show_kind(&self, is_media: bool, may_change: bool, has_text: bool, is_fetched: bool) {
        self.name.set_visible(is_media);
        self.name.set_sensitive(may_change);
        self.pencil.set_visible(may_change);
        for button in [&self.trash, &self.to_panel] {
            button.set_visible(is_media && may_change);
        }
        self.more.set_visible(is_media);
        self.edit.set_visible(!is_media && has_text && !is_fetched);
        self.reveal.set_visible(!is_media && !is_fetched);
    }

    pub fn show_name(&self, name: &str) {
        self.name_text.set_text(name);
    }

    /// `at` counts from one. `has_buttons`: the player has none of its own.
    pub fn show_place(&self, kind: Option<Kind>, at: usize, of: usize, has_buttons: bool) {
        let is_shown = kind.is_some() && of > 1;
        self.count.set_visible(is_shown);
        self.count.set_text(&tf("{0} of {1}", &[&at, &of]));
        for (button, forward, can) in [(&self.previous, false, at > 1), (&self.next, true, at < of)] {
            button.set_visible(is_shown && has_buttons);
            button.set_sensitive(can);
            set_tip(button, turn_title(kind, forward));
        }
    }
}
