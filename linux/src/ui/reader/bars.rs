//! The bars above and below the pages.

use super::super::icons::Icon;
use super::super::set_tip;
use gtk::prelude::*;
use margib_core::text::t;

fn symbol(name: &str, title: &str) -> gtk::Button {
    let button = gtk::Button::builder().child(&Icon::new(name, 18)).css_classes(["barbutton"]).focus_on_click(false).valign(gtk::Align::Center).build();
    set_tip(&button, title);
    button
}

fn switch(name: &str, title: &str, tip: &str) -> gtk::ToggleButton {
    let line = gtk::Box::builder().spacing(7).build();
    line.append(&Icon::new(name, 17));
    line.append(&gtk::Label::builder().label(title).css_classes(["viewname"]).build());
    let button = gtk::ToggleButton::builder().child(&line).css_classes(["segment"]).focus_on_click(false).build();
    button.set_tooltip_text(Some(tip));
    gtk::prelude::AccessibleExtManual::update_property(&button, &[gtk::accessible::Property::Label(title)]);
    button
}

pub struct Head {
    pub root: gtk::Box,
    pub name: gtk::Label,
    pub about: gtk::Label,
    /// To where a link was followed from
    pub back: gtk::Button,
    pub views: gtk::Box,
    pub pages: gtk::ToggleButton,
    pub book: gtk::ToggleButton,
    pub contents: gtk::Button,
    pub search: gtk::Button,
    pub look: gtk::Button,
    pub color: gtk::Button,
    pub rotate: gtk::Button,
    pub mark: gtk::Button,
    pub mark_icon: Icon,
    pub list: gtk::ToggleButton,
    pub more: gtk::Button,
}

impl Head {
    pub fn new() -> Head {
        let label = |class: &str| gtk::Label::builder().xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::End).css_classes([class]).build();
        let back = gtk::Button::builder().label(t("Back")).css_classes(["link"]).focus_on_click(false).visible(false).valign(gtk::Align::Center).build();
        back.set_tooltip_text(Some(t("Back to where the link was (Alt+←)")));
        let look = gtk::Button::builder().label("Aa").css_classes(["barbutton", "letters"]).focus_on_click(false).valign(gtk::Align::Center).build();
        set_tip(&look, t("Look of the page (A)"));
        let sample = gtk::Box::builder().css_classes(["halves"]).halign(gtk::Align::Center).valign(gtk::Align::Center).build();
        let color = gtk::Button::builder().child(&sample).css_classes(["barbutton"]).focus_on_click(false).build();
        color.set_valign(gtk::Align::Center);
        set_tip(&color, t("Color of the page (C)"));
        let mark = symbol("bookmark", t("Bookmark (D)"));
        let list = gtk::ToggleButton::builder().child(&Icon::new("togglePreview", 18)).css_classes(["barbutton"]).focus_on_click(false).valign(gtk::Align::Center).build();
        set_tip(&list, t("List of files (L)"));
        let head = Head {
            root: gtk::Box::builder().spacing(4).css_classes(["readbar", "head"]).build(),
            name: label("filename"),
            about: label("aboutbook"),
            back,
            views: gtk::Box::builder().css_classes(["segments"]).valign(gtk::Align::Center).build(),
            pages: switch("viewPages", t("Pages|book"), t("Pages one under another (K)")),
            book: switch("viewBook", t("Book|view"), t("An open book with pages that turn (K)")),
            contents: symbol("contents", t("Contents and bookmarks (T)")),
            search: symbol("search", t("Find (Ctrl+F)")),
            look,
            color,
            rotate: symbol("rotate", t("Rotate (R, Shift+R)")),
            mark_icon: mark.child().and_downcast::<Icon>().unwrap_or_else(|| Icon::new("bookmark", 18)),
            mark,
            list,
            more: symbol("more", t("More")),
        };
        head.book.set_group(Some(&head.pages));
        head.views.append(&head.pages);
        head.views.append(&head.book);
        let names = gtk::Box::builder().spacing(7).hexpand(true).build();
        names.append(&head.name);
        names.append(&head.about);
        for part in [names.upcast_ref::<gtk::Widget>(), head.back.upcast_ref(), head.views.upcast_ref(), head.contents.upcast_ref(), head.search.upcast_ref()] {
            head.root.append(part);
        }
        head.views.set_margin_end(8);
        for part in [&head.look, &head.color, &head.rotate, &head.mark, head.list.upcast_ref(), &head.more] {
            head.root.append(part);
        }
        head
    }
}

pub struct Foot {
    pub root: gtk::Box,
    pub previous: gtk::Button,
    pub number: gtk::Entry,
    pub of: gtk::Label,
    pub next: gtk::Button,
    /// How much is left of the chapter, or a message
    pub note: gtk::Label,
    pub smaller: gtk::Button,
    pub zoom: gtk::Button,
    pub larger: gtk::Button,
    pub width: gtk::Button,
    pub page: gtk::Button,
    /// Where the reader is in the book
    pub slider: gtk::Scale,
    pub zooms: gtk::Box,
}

impl Foot {
    pub fn new() -> Foot {
        let note = gtk::Label::builder().xalign(0.0).hexpand(true).ellipsize(gtk::pango::EllipsizeMode::End).css_classes(["note", "leftover"]).build();
        let zoom = gtk::Button::builder().label("100%").css_classes(["button", "zoomshare"]).focus_on_click(false).valign(gtk::Align::Center).build();
        zoom.set_tooltip_text(Some(t("Size of the page")));
        let number =
            gtk::Entry::builder().css_classes(["field", "number"]).max_width_chars(5).width_chars(5).input_purpose(gtk::InputPurpose::Digits).valign(gtk::Align::Center).build();
        gtk::prelude::EntryExt::set_alignment(&number, 0.5);
        set_tip(&number, t("Page number (Ctrl+G)"));
        let slider = gtk::Scale::builder().draw_value(false).hexpand(true).focusable(false).valign(gtk::Align::Center).build();
        gtk::prelude::AccessibleExtManual::update_property(&slider, &[gtk::accessible::Property::Label(t("Place in the book"))]);
        let foot = Foot {
            root: gtk::Box::builder().spacing(4).css_classes(["readbar", "foot"]).build(),
            previous: symbol("back", t("Previous page (←)")),
            number,
            of: gtk::Label::builder().css_classes(["pagecount"]).build(),
            next: symbol("forward", t("Next page (→)")),
            note,
            smaller: symbol("minus", t("Smaller (Ctrl+−)")),
            zoom,
            larger: symbol("plus", t("Larger (Ctrl++)")),
            width: symbol("fitWidth", t("Width of the window (W)")),
            page: symbol("fitPage", t("Whole page (P)")),
            slider,
            zooms: gtk::Box::builder().spacing(4).build(),
        };
        for part in
            [foot.previous.upcast_ref::<gtk::Widget>(), foot.number.upcast_ref(), foot.of.upcast_ref(), foot.next.upcast_ref(), foot.note.upcast_ref(), foot.slider.upcast_ref()]
        {
            foot.root.append(part);
        }
        for part in [&foot.smaller, &foot.zoom, &foot.larger, &foot.width, &foot.page] {
            foot.zooms.append(part);
        }
        foot.root.append(&foot.zooms);
        foot
    }

    pub fn show_view(&self, is_open_book: bool) {
        self.slider.set_visible(is_open_book);
        self.zooms.set_visible(!is_open_book);
        // The slider takes the room that is left
        self.note.set_hexpand(!is_open_book);
    }
}
