//! One panel folded to a strip in its place. It keeps its folder, tabs and cursor, and stays the target of F5 and F6, so
//! the strip always says which folder that is.

use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::panel::place_name;
use super::split::{GAP, STRIP, Split};
use super::{App, label};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{glib, graphene, pango};
use margib_core::names::readable;
use margib_core::text::{t, tf};
use std::cell::{Cell, OnceCell, RefCell};
use std::path::Path;
use std::rc::Rc;
use std::time::Duration;

/// How often the strip explains itself
const HINTS: f64 = 3.0;
const HINT_TIME: Duration = Duration::from_secs(8);
const HINT_WIDTH: i32 = 400;
const SIDES: [&str; 2] = ["left", "right"];

mod imp {
    use super::*;

    /// One line of text from the bottom to the top. Its end is at the top.
    #[derive(Default)]
    pub struct Upright {
        pub text: OnceCell<pango::Layout>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Upright {
        const NAME: &'static str = "MarGibUpright";
        type Type = super::Upright;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("upright");
        }
    }

    impl ObjectImpl for Upright {}

    impl WidgetImpl for Upright {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let own = self.obj();
            let text = own.layout();
            text.set_width(-1);
            let (wide, high) = text.pixel_size();
            if orientation == gtk::Orientation::Horizontal { (high, high, -1, -1) } else { (0, wide, -1, -1) }
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let own = self.obj();
            let text = own.layout();
            text.set_width(own.height() * pango::SCALE);
            let (wide, high) = text.pixel_size();
            snapshot.translate(&graphene::Point::new((own.width() - high) as f32 / 2.0, wide as f32));
            snapshot.rotate(-90.0);
            snapshot.append_layout(text, &own.color());
        }
    }
}

glib::wrapper! {
    pub struct Upright(ObjectSubclass<imp::Upright>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Upright {
    fn layout(&self) -> &pango::Layout {
        self.imp().text.get_or_init(|| {
            let text = self.create_pango_layout(None);
            text.set_ellipsize(pango::EllipsizeMode::Middle);
            text.set_single_paragraph_mode(true);
            text
        })
    }

    /// The first part is bold, the rest pale.
    fn set(&self, name: &str, rest: &str) {
        let layout = self.layout();
        layout.set_text(&format!("{name}{rest}"));
        let marks = pango::AttrList::new();
        let mut bold = pango::AttrInt::new_weight(pango::Weight::Semibold);
        bold.set_end_index(name.len() as u32);
        marks.insert(bold);
        let mut pale = pango::AttrInt::new_foreground_alpha(u16::MAX / 5 * 3);
        pale.set_start_index(name.len() as u32);
        marks.insert(pale);
        layout.set_attributes(Some(&marks));
        self.queue_resize();
    }
}

pub struct Fold {
    split: OnceCell<Split>,
    strip: gtk::Button,
    way: Icon,
    place: Icon,
    text: Upright,
    hint: gtk::Box,
    hint_number: Cell<u32>,
    /// Behind "Copy" and "Move" in the row of function keys
    targets: RefCell<Vec<gtk::Label>>,
}

impl Default for Fold {
    fn default() -> Self {
        let text: Upright = glib::Object::new();
        let (way, place) = (Icon::new("back", 17), Icon::new("disk", 17));
        let line = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(12).halign(gtk::Align::Center).build();
        line.append(&way);
        line.append(&place);
        line.append(&text);
        Fold {
            split: OnceCell::new(),
            strip: gtk::Button::builder().child(&line).css_classes(["card", "strip"]).focusable(false).build(),
            way,
            place,
            text,
            hint: gtk::Box::builder().css_classes(["card", "foldhint"]).spacing(12).halign(gtk::Align::Start).valign(gtk::Align::Start).visible(false).build(),
            hint_number: Cell::default(),
            targets: RefCell::default(),
        }
    }
}

impl Fold {
    pub fn side(&self) -> Option<usize> {
        self.split.get().and_then(Split::folded)
    }
}

impl App {
    pub fn let_panels_fold(self: &Rc<Self>, split: &Split, overlay: &gtk::Overlay) {
        let fold = &self.fold;
        let app = Rc::downgrade(self);
        split.let_fold(&fold.strip, move |side| {
            if let Some(app) = app.upgrade() {
                app.fold_panel(side, true);
            }
        });
        let _ = fold.split.set(split.clone());
        overlay.add_overlay(&fold.hint);
        let app = self.clone();
        fold.strip.connect_clicked(move |_| {
            if let Some(side) = app.fold.side() {
                app.activate(side, true);
            }
        });

        let menu = gtk::GestureClick::builder().button(gtk::gdk::BUTTON_SECONDARY).build();
        let app = self.clone();
        menu.connect_pressed(move |_, _, x, y| {
            let Some(side) = app.fold.side() else { return };
            let entry = |symbol, title, act: fn(&Rc<App>, usize)| {
                let app = app.clone();
                Entry::Choice(Choice { symbol, ..Choice::new(t(title), || false, move || act(&app, side)) })
            };
            let entries = vec![
                entry("foldPanel", "Expand Panel", |a, side| a.activate(side, true)),
                entry("swapPanels", "Swap Panels", |a, _| a.swap_panels()),
                entry("copyPath", "Copy Path", |a, side| {
                    a.window.clipboard().set_text(&a.panel(side).path().to_string_lossy());
                    a.toast(t("Path copied."));
                }),
            ];
            menu::popup(&app, &app.fold.strip, Some((x, y)), entries);
        });
        fold.strip.add_controller(menu);

        let app = self.clone();
        self.accept_files(&fold.strip, move |_, _| app.fold.side().map(|side| app.panel(side).path()));
        let over = gtk::DropControllerMotion::new();
        let note = Rc::new(Cell::new(0));
        let (app, shown) = (self.clone(), note.clone());
        over.connect_enter(move |_, _, _| {
            if let Some(side) = app.fold.side() {
                shown.set(app.show_note(&tf("Copy to: {0}", &[&place_name(&app.panel(side).path())])));
            }
        });
        let app = self.clone();
        over.connect_leave(move |_| app.hide_note(note.get()));
        fold.strip.add_controller(over);

        let saved = self.settings.borrow().text("foldedPanel").and_then(|s| SIDES.iter().position(|side| *side == s));
        if let Some(side) = saved.filter(|s| *s != self.active()) {
            split.fold(Some(side));
        }
    }

    pub fn is_folded(&self) -> bool {
        self.fold.side().is_some()
    }

    /// The panel without the cursor folds, or the folded one comes back. The cursor stays on its file.
    pub fn toggle_fold(self: &Rc<Self>) {
        self.fold_panel(if self.fold.side().is_some() { None } else { Some(1 - self.active()) }, false);
    }

    pub fn fold_panel(self: &Rc<Self>, side: Option<usize>, is_dragged: bool) {
        let Some(split) = self.fold.split.get() else { return };
        let before = split.folded();
        if before == side {
            return;
        }
        // The cursor is never in a panel that cannot be seen
        if side == Some(self.active()) {
            self.activate(1 - self.active(), true);
        }
        split.fold(side);
        self.settings.borrow_mut().set("foldedPanel", side.map_or("", |s| SIDES[s]));
        self.save_soon();
        self.hide_hint();
        self.show_strip();
        self.build_key_bar();
        match side {
            Some(side) => {
                self.panel(side).stop_counting();
                self.show_hint(side, is_dragged);
            }
            None => before.into_iter().for_each(|side| self.count_again(side)),
        }
        // The picture gets another size
        if self.options().preview {
            let app = self.clone();
            glib::timeout_add_local_once(Duration::from_millis(200), move || app.show_preview());
        }
    }

    /// Everything that names the folder of the folded panel.
    pub fn show_strip(self: &Rc<Self>) {
        let (fold, side) = (&self.fold, self.fold.side());
        (0..2).for_each(|n| self.panel(n).show_fold(side.is_none()));
        let Some(side) = side else { return };
        let panel = self.panel(side);
        let path = panel.path();
        let name = place_name(&path);
        let (symbol, disk) = self.sidebar.place_of(&path);
        let tabs = panel.tab_count();
        let mut rest = if disk.is_empty() || disk == name { String::new() } else { format!("   {disk}") };
        if tabs > 1 {
            rest += &format!("   {}", tf("Tabs: {0}", &[&tabs]));
        }
        fold.text.set(&name, &rest);
        fold.way.set_symbol(if side == 0 { "forward" } else { "back" });
        fold.place.set_symbol(symbol);
        fold.strip.set_tooltip_text(Some(&format!("{}\nShift+F9", readable(&path))));
        fold.strip.update_property(&[gtk::accessible::Property::Label(&tf("Expand Panel {0}", &[&name]))]);
        fold.targets.borrow().iter().for_each(|l| l.set_text(&format!("→ {name}")));
    }

    /// For a button of the row of function keys that copies or moves.
    pub fn target_label(&self) -> gtk::Label {
        let target = label("", "target");
        target.set_max_width_chars(20);
        target.set_margin_start(7);
        target.set_ellipsize(pango::EllipsizeMode::Middle);
        self.fold.targets.borrow_mut().push(target.clone());
        target
    }

    pub fn forget_targets(&self) {
        self.fold.targets.borrow_mut().clear();
    }

    /// Files have come to the folded panel.
    pub fn tell_arrived(self: &Rc<Self>, target: &Path, count: usize, moves: bool) {
        let Some(side) = self.fold.side() else { return };
        if self.panel(side).path() != target {
            return;
        }
        self.toast(&tf(if moves { "Moved to {0}: {1}" } else { "Copied to {0}: {1}" }, &[&place_name(target), &count]));
        let strip = self.fold.strip.clone();
        strip.add_css_class("flash");
        glib::timeout_add_local_once(Duration::from_millis(500), move || strip.remove_css_class("flash"));
    }

    // ── The explanation next to the strip ──

    pub fn hide_hint(&self) {
        self.fold.hint.set_visible(false);
        self.fold.hint_number.set(self.fold.hint_number.get() + 1);
    }

    fn show_hint(self: &Rc<Self>, side: usize, is_dragged: bool) {
        let seen = self.settings.borrow().number("foldHints", 0.0, 0.0, HINTS);
        if seen >= HINTS && !is_dragged {
            return;
        }
        self.settings.borrow_mut().set("foldHints", (seen + 1.0).min(HINTS).to_string());
        let hint = &self.fold.hint;
        while let Some(child) = hint.first_child() {
            hint.remove(&child);
        }
        let name = place_name(&self.panel(side).path());
        let texts = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).build();
        for (text, class) in [(tf("The panel “{0}” is folded to this strip.", &[&name]), "strong"), (t("Click the strip or press Shift+F9 to bring it back.").to_string(), "note")]
        {
            texts.append(&gtk::Label::builder().label(text).css_classes([class]).xalign(0.0).wrap(true).max_width_chars(48).build());
        }
        hint.append(&texts);
        if is_dragged {
            let undo = gtk::Button::builder().label(t("Undo")).css_classes(["button"]).valign(gtk::Align::Center).focusable(false).build();
            let app = self.clone();
            undo.connect_clicked(move |_| app.fold_panel(None, false));
            hint.append(&undo);
        }
        let number = self.fold.hint_number.get();
        let app = self.clone();
        // When the strip has come to its place
        glib::timeout_add_local_once(Duration::from_millis(220), move || {
            let (hint, strip) = (&app.fold.hint, &app.fold.strip);
            let Some(place) = hint.parent().and_then(|p| strip.compute_bounds(&p)).filter(|_| app.fold.hint_number.get() == number) else { return };
            let (x, all) = (place.x() as i32, hint.parent().map_or(0, |p| p.width()));
            let is_right = x + STRIP + GAP + HINT_WIDTH < all;
            hint.set_halign(if is_right { gtk::Align::Start } else { gtk::Align::End });
            hint.set_margin_start(if is_right { x + STRIP + GAP + 4 } else { 0 });
            hint.set_margin_end(if is_right { 0 } else { all - x + 4 });
            hint.set_margin_top(place.y() as i32 + 8);
            hint.set_visible(true);
            let app = app.clone();
            glib::timeout_add_local_once(HINT_TIME, move || {
                if app.fold.hint_number.get() == number {
                    app.hide_hint();
                }
            });
        });
    }
}
