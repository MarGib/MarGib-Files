//! "More places": all of them, which ones are seen at once and in what order, and those that the user adds.

use super::super::dialogs::{Answer, frame};
use super::super::icons::Icon;
use super::super::style::spawn;
use super::super::tools::{bottom, button, cancel_button, field, wide_frame};
use super::super::{App, icon_button, keys, label, set_tip};
use super::send::{MAIL_PAGES, Way, can_open, word_for};
use super::{Share, name_of, symbol_of};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::share::places::{Group, Place, Places};
use margib_core::text::t;
use std::cell::{Cell, RefCell};
use std::rc::Rc;

struct List {
    share: Rc<Share>,
    window: gtk::Window,
    places: RefCell<Places>,
    own: gtk::Box,
    others: gtk::Box,
    note: gtk::Label,
    is_used: Cell<bool>,
}

pub fn show(share: &Rc<Share>) {
    let (window, content) = wide_frame(&share.app, t("Places for sharing"), 740, 560);
    window.set_transient_for(Some(&share.window));
    window.set_modal(true);
    let column = || gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(1).css_classes(["placelist"]).hexpand(true).build();
    let list = Rc::new(List {
        share: share.clone(),
        window: window.clone(),
        places: RefCell::new(Places::load()),
        own: column(),
        others: column(),
        note: label("", "small"),
        is_used: Cell::default(),
    });
    let columns = gtk::Box::builder().homogeneous(true).spacing(12).build();
    columns.append(&list.own);
    columns.append(&list.others);
    let scroll = gtk::ScrolledWindow::builder().child(&columns).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).css_classes(["box"]).build();
    content.append(&scroll);
    let own = list.clone();
    let add = button(t("Add Your Own…"), "button", move || {
        let own = own.clone();
        spawn(async move { own.add().await });
    });
    let own = list.clone();
    let mail = button(t("E-mail…"), "button", move || {
        let own = own.clone();
        spawn(async move { _ = ask_mail(&own.share.app, &own.window).await });
    });
    let weak = window.downgrade();
    let done = button(t("Done"), "primary", move || weak.upgrade().into_iter().for_each(|w| w.close()));
    let line = bottom(&list.note, &[&done]);
    line.prepend(&mail);
    line.prepend(&add);
    content.append(&line);
    list.fill("");
    let own = Rc::downgrade(&list);
    window.connect_close_request(move |_| {
        if let Some(list) = own.upgrade().filter(|l| !l.is_used.get()) {
            list.share.stop();
        }
        glib::Propagation::Proceed
    });
    // The window keeps the list, and the buttons in it keep the window: gone when it closes
    window.connect_destroy(move |_| list.empty());
    window.present();
}

impl List {
    fn empty(&self) {
        for column in [&self.own, &self.others] {
            while let Some(child) = column.first_child() {
                column.remove(&child);
            }
        }
    }

    /// Makes the rows again; the keyboard goes to the place with this id.
    fn fill(self: &Rc<Self>, focus: &str) {
        self.empty();
        let places = self.places.borrow().clone();
        self.own.append(&label(t("My places, in this order"), "heading"));
        for (n, place) in places.chosen.iter().filter_map(|id| places.find(id)).enumerate() {
            let row = self.row(place, Some(n));
            self.own.append(&row);
            if place.id == focus {
                row.child_focus(gtk::DirectionType::TabForward);
            }
        }
        for text in [t("Drag to change the order, or use Alt+↑ and Alt+↓."), t("The star adds a place or takes it away, up to six.")] {
            self.own.append(&gtk::Label::builder().label(text).xalign(0.0).wrap(true).css_classes(["small"]).margin_start(10).margin_top(6).build());
        }
        for (group, title) in
            [(Group::Messenger, t("Messengers")), (Group::Public, t("Public, everyone can see")), (Group::Notes, t("Notes and photos")), (Group::Own, t("Your own"))]
        {
            let rest: Vec<_> = places.all.iter().filter(|p| p.group == group && !places.is_chosen(&p.id)).collect();
            if rest.is_empty() {
                continue;
            }
            self.others.append(&label(title, "heading"));
            rest.into_iter().for_each(|place| self.others.append(&self.row(place, None)));
        }
    }

    fn change(self: &Rc<Self>, id: &str, change: impl FnOnce(&mut Places) -> bool) {
        let is_right = change(&mut self.places.borrow_mut());
        self.note.set_text(if is_right { "" } else { t("There are six already. Take one away first.") });
        if is_right {
            self.places.borrow().save();
            // Not while the button that was clicked is still at work
            let (own, id) = (self.clone(), id.to_string());
            glib::idle_add_local_once(move || own.fill(&id));
        }
    }

    fn row(self: &Rc<Self>, place: &Place, at: Option<usize>) -> gtk::Box {
        let row = gtk::Box::builder().spacing(4).css_classes(["placerow"]).build();
        let inside = gtk::Box::builder().spacing(10).build();
        if at.is_some() {
            inside.append(&Icon::new("grip", 14));
        }
        inside.append(&Icon::new(symbol_of(place.group), 17));
        inside.append(&gtk::Label::builder().label(name_of(place)).xalign(0.0).hexpand(true).ellipsize(gtk::pango::EllipsizeMode::End).build());
        inside.append(&label(word_for(place), "small"));
        let open = gtk::Button::builder().child(&inside).css_classes(["place"]).hexpand(true).sensitive(can_open(place)).build();
        if place.group == Group::Own {
            open.set_tooltip_text(Some(&place.page));
        }
        let (own, chosen) = (self.clone(), place.clone());
        open.connect_clicked(move |_| {
            own.is_used.set(true);
            own.window.close();
            own.share.go(Way::Place(chosen.clone()));
        });
        row.append(&open);
        if place.group == Group::Own {
            let remove = icon_button("close", 13, "small");
            set_tip(&remove, t("Remove"));
            let (own, id) = (self.clone(), place.id.clone());
            remove.connect_clicked(move |_| {
                own.change("", |p| {
                    p.remove(&id);
                    true
                });
            });
            row.append(&remove);
        }
        let star = icon_button("bookmark", 16, "small");
        if let Some(icon) = star.child().and_downcast::<Icon>() {
            icon.set_filled(at.is_some());
        }
        set_tip(&star, if at.is_some() { t("Take away from my places") } else { t("Add to my places") });
        let (own, id) = (self.clone(), place.id.clone());
        star.connect_clicked(move |_| own.change(&id, |p| p.toggle(&id)));
        row.append(&star);
        if let Some(at) = at {
            self.let_move(&row, &place.id, at);
        }
        row
    }

    fn let_move(self: &Rc<Self>, row: &gtk::Box, id: &str, at: usize) {
        let (own, moved) = (self.clone(), id.to_string());
        row.add_controller(keys::first(move |key, _, state| {
            let to = match key {
                gdk::Key::Up if at > 0 => at - 1,
                gdk::Key::Down if at + 1 < own.places.borrow().chosen.len() => at + 1,
                _ => return glib::Propagation::Proceed,
            };
            if !state.contains(gdk::ModifierType::ALT_MASK) {
                return glib::Propagation::Proceed;
            }
            own.change(&moved, |p| {
                p.put(&moved, to);
                true
            });
            glib::Propagation::Stop
        }));
        let source = gtk::DragSource::builder().actions(gdk::DragAction::MOVE).build();
        source.set_content(Some(&gdk::ContentProvider::for_value(&id.to_value())));
        let shown = row.downgrade();
        source.connect_drag_begin(move |source, _| {
            if let Some(row) = shown.upgrade() {
                source.set_icon(Some(&gtk::WidgetPaintable::new(Some(&row))), 12, 12);
            }
        });
        row.add_controller(source);
        let target = gtk::DropTarget::new(String::static_type(), gdk::DragAction::MOVE);
        let own = self.clone();
        target.connect_drop(move |_, value, _, _| {
            let Some(id) = value.get::<String>().ok().filter(|id| own.places.borrow().is_chosen(id)) else { return false };
            own.change(&id, |p| {
                p.put(&id, at);
                true
            });
            true
        });
        row.add_controller(target);
    }

    async fn add(self: &Rc<Self>) {
        let (window, content) = frame(&self.window, t("Add Your Own"), 460);
        window.set_modal(true);
        let (name, address) = (gtk::Entry::new(), gtk::Entry::builder().placeholder_text("https://").build());
        content.append(&field(t("Name"), &name));
        let program = gtk::Button::builder().label(t("Program…")).css_classes(["button", "beside"]).valign(gtk::Align::End).build();
        let line = gtk::Box::builder().spacing(8).build();
        line.append(&field(t("Address of the page, or a program"), &address));
        line.append(&program);
        content.append(&line);
        let problem = label("", "problem");
        problem.set_visible(false);
        content.append(&problem);
        let (parent, entry, title) = (window.clone(), address.clone(), name.clone());
        program.connect_clicked(move |_| {
            let (parent, entry, title) = (parent.clone(), entry.clone(), title.clone());
            spawn(async move {
                let ask = gtk::FileDialog::builder().title(t("Program…")).initial_folder(&gio::File::for_path("/usr/bin")).build();
                let Some(path) = ask.open_future(Some(&parent)).await.ok().and_then(|f| f.path()) else { return };
                entry.set_text(&path.to_string_lossy());
                if title.text().is_empty() {
                    title.set_text(&path.file_name().unwrap_or_default().to_string_lossy());
                }
            });
        });
        let own = self.clone();
        let (weak, note) = (window.downgrade(), problem.clone());
        let (from_name, from_address) = (name.clone(), address.clone());
        let save = Rc::new(move || {
            if own.places.borrow_mut().add(&from_name.text(), &from_address.text()) {
                own.places.borrow().save();
                own.fill("");
                weak.upgrade().into_iter().for_each(|w| w.close());
            } else {
                note.set_text(t("It needs a name, and an address that begins with https:// or a program from this computer."));
                note.set_visible(true);
            }
        });
        for entry in [&name, &address] {
            let save = save.clone();
            entry.connect_activate(move |_| save());
        }
        let line = bottom(&label("", "small"), &[&cancel_button(&window), &button(t("Add"), "primary", move || save())]);
        content.append(&line);
        window.present();
        name.grab_focus();
    }
}

/// Which program or page is used for messages. None when the user does not say.
pub async fn ask_mail(app: &Rc<App>, parent: &gtk::Window) -> Option<()> {
    let (window, content) = frame(parent, t("What do you use for e-mail?"), 440);
    window.set_modal(true);
    // Without a program the first page is the likely answer
    let usual = if gtk::gio::AppInfo::default_for_uri_scheme("mailto").is_some() { "program" } else { MAIL_PAGES[0].0 };
    let now = app.settings.borrow().text("mail").unwrap_or(usual).to_string();
    let address = gtk::Entry::builder().placeholder_text("https://").css_classes(["field"]).margin_start(24).build();
    let titles = [MAIL_PAGES[0].1, MAIL_PAGES[1].1, t("Another page"), t("A program on this computer")];
    let ways: Vec<gtk::CheckButton> = titles.iter().map(|title| gtk::CheckButton::builder().label(*title).build()).collect();
    let is_page = now.starts_with("https://");
    if is_page {
        address.set_text(&now);
    }
    let chosen = MAIL_PAGES.iter().position(|p| p.0 == now).unwrap_or(if is_page { 2 } else { 3 });
    for (n, way) in ways.iter().enumerate() {
        way.set_group(ways.first().filter(|_| n > 0));
        content.append(way);
        if n == 2 {
            content.append(&address);
        }
    }
    ways[2].bind_property("active", &address, "sensitive").sync_create().build();
    ways[chosen].set_active(true);
    let (answer, receiver) = Answer::new(&window);
    let field = address.clone();
    let own = ways.clone();
    let give = Rc::new(move || {
        let text = field.text().trim().to_string();
        let choice = match own.iter().position(|w| w.is_active()) {
            Some(n @ (0 | 1)) => MAIL_PAGES[n].0.to_string(),
            Some(2) if text.len() > 8 && text.starts_with("https://") && !text.contains(' ') => text,
            Some(2) => {
                field.grab_focus();
                return;
            }
            _ => "program".into(),
        };
        answer.give(choice);
    });
    let own = give.clone();
    // On a round button Enter would only choose it once more
    window.add_controller(keys::first(move |key, _, _| {
        let is_enter = matches!(key, gdk::Key::Return | gdk::Key::KP_Enter);
        if is_enter {
            own();
        }
        if is_enter { glib::Propagation::Stop } else { glib::Propagation::Proceed }
    }));
    let save = button(t("Save"), "primary", move || give());
    content.append(&bottom(&label("", "small"), &[&cancel_button(&window), &save]));
    window.present();
    let choice = receiver.await.ok()?;
    app.settings.borrow_mut().set("mail", choice);
    app.save_soon();
    Some(())
}
