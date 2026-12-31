//! "Your photo is ready to paste": a small window that stays while the user is on a page. The picture in it can be
//! dragged to where pasting does not work. It is an ordinary window, because on Wayland no program may put its windows
//! above others.

use super::super::actions::file_content;
use super::super::icons::Icon;
use super::super::style::{background, spawn};
use super::super::{App, dialogs, label, pictures};
use super::send::has_film;
use super::{Share, small_picture};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::Cancel;
use margib_core::folder::kind_of;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

const SIZE: (i32, i32) = (296, 166);
const STAYS: Duration = Duration::from_secs(5 * 60);

thread_local! {
    /// There is never more than one
    static LAST: RefCell<Option<Rc<Card>>> = const { RefCell::new(None) };
}

pub struct Card {
    window: gtk::Window,
    content: gtk::Box,
    stop: RefCell<Option<Box<dyn FnOnce()>>>,
    is_ready: Cell<bool>,
    is_closed: Cell<bool>,
}

impl Card {
    pub fn close_last() {
        if let Some(card) = LAST.take() {
            card.close();
        }
    }

    pub fn new(app: &Rc<App>) -> Rc<Card> {
        let (window, content) = dialogs::frame(&app.window, t("Share"), SIZE.0 + 28);
        // It stays in sight when another window of the program comes to the front
        dialogs::stand_alone(&window);
        window.add_css_class("sharecard");
        content.set_spacing(8);
        let card = Rc::new(Card { window, content, stop: RefCell::default(), is_ready: Cell::default(), is_closed: Cell::default() });
        let own = Rc::downgrade(&card);
        card.window.connect_close_request(move |_| {
            if let Some(card) = own.upgrade() {
                card.is_closed.set(true);
                if let Some(stop) = card.stop.take() {
                    stop();
                }
            }
            LAST.with_borrow_mut(|last| last.take_if(|l| own.upgrade().is_some_and(|c| Rc::ptr_eq(l, &c))));
            glib::Propagation::Proceed
        });
        LAST.replace(Some(card.clone()));
        card
    }

    pub fn close(&self) {
        self.is_closed.set(true);
        self.window.destroy();
    }

    /// When the user closes the card before the copies are ready.
    pub fn when_cancelled(&self, stop: impl FnOnce() + 'static) {
        self.stop.replace(Some(Box::new(stop)));
    }

    /// Shows how far it is, unless it is ready before. Until the answer is set to false.
    pub fn wait_from(self: &Rc<Self>, soon: Duration, share: &Rc<Share>, cancel: &Cancel) -> Rc<Cell<bool>> {
        let waits = Rc::new(Cell::new(true));
        let (card, share, cancel, own) = (self.clone(), share.clone(), cancel.clone(), waits.clone());
        spawn(async move {
            loop {
                glib::timeout_future(soon).await;
                if !own.get() || card.is_closed.get() {
                    return;
                }
                if !share.is_asking.get() {
                    break;
                }
            }
            let text = label(t("Preparing the copy…"), "");
            let bar = gtk::ProgressBar::new();
            let button = gtk::Button::builder().label(t("Cancel")).css_classes(["button"]).halign(gtk::Align::End).build();
            card.content.append(&text);
            card.content.append(&bar);
            card.content.append(&button);
            let weak = card.window.downgrade();
            button.connect_clicked(move |_| weak.upgrade().into_iter().for_each(|w| w.close()));
            card.window.present();
            while own.get() && !card.is_closed.get() {
                card.window.set_visible(!share.is_asking.get());
                let of = share.paths.len();
                let done = share.work.borrow().as_ref().filter(|w| !w.is_done()).map(|w| w.done());
                match (done, cancel.percent()) {
                    (Some(done), _) => {
                        bar.set_fraction(done as f64 / of as f64);
                        if of > 1 {
                            text.set_text(&format!("{} {}", t("Preparing the copy…"), tf("{0} of {1}", &[&done, &of])));
                        }
                    }
                    (None, Some(percent)) => bar.set_fraction(percent as f64 / 100.0),
                    _ => bar.pulse(),
                }
                glib::timeout_future(Duration::from_millis(100)).await;
            }
        });
        waits
    }

    /// The copy is on the clipboard.
    pub fn show(self: &Rc<Self>, share: &Rc<Share>, files: Vec<PathBuf>, name: &str, is_page: bool, is_clean: bool, has_place: bool) {
        self.is_ready.set(true);
        self.stop.take();
        while let Some(child) = self.content.first_child() {
            self.content.remove(&child);
        }
        let is_one_photo = files.len() == 1 && share.photos == 1 && !share.is_packed;
        let title = if is_one_photo { t("Your photo is ready to paste").into() } else { tf("Ready to paste: {0}", &[&name]) };
        self.window.set_title(Some(&title));

        let place = gtk::Box::builder().width_request(SIZE.0).height_request(SIZE.1).css_classes(["mini"]).build();
        let icon = Icon::new("", 72);
        icon.set_hexpand(true);
        icon.set_file(kind_of(&files[0]), false);
        place.append(&icon);
        place.set_cursor_from_name(Some("grab"));
        self.content.append(&place);
        let first = share.paths[0].clone();
        let source = gtk::DragSource::builder().actions(gdk::DragAction::COPY).build();
        let own = place.clone();
        let is_packed = share.is_packed;
        let handle = source.clone();
        spawn(async move {
            if is_packed {
                return;
            }
            let Some(picture) = background(move || small_picture(&first, SIZE.0 * 2)).await else { return };
            let Some(large) = pictures::fill(&picture, SIZE.0, SIZE.1, 6.0) else { return };
            own.remove(&icon);
            own.append(&gtk::Picture::for_paintable(&large));
            handle.set_icon(pictures::fill(&picture, 96, 64, 6.0).as_ref(), 48, 32);
        });
        let is_dropped = Rc::new(Cell::new(true));
        source.set_content(Some(&file_content(&files, false)));
        let own = is_dropped.clone();
        source.connect_drag_begin(move |_, _| own.set(true));
        let own = is_dropped.clone();
        source.connect_drag_cancel(move |_, _, _| {
            own.set(false);
            false
        });
        let card = Rc::downgrade(self);
        source.connect_drag_end(move |_, _, _| {
            if let Some(card) = card.upgrade().filter(|_| is_dropped.get()) {
                card.close();
            }
        });
        place.add_controller(source);

        let note = |text: &str, class: &str| self.content.append(&gtk::Label::builder().label(text).xalign(0.0).wrap(true).max_width_chars(38).css_classes([class]).build());
        if has_film(&files) {
            note(&tf("Paste it ({0}) or drag the video to the page.", &[&"Ctrl+V"]), "");
        } else {
            note(&if is_page { tf("Paste it on the page: {0}", &[&"Ctrl+V"]) } else { tf("Paste it in the program: {0}", &[&"Ctrl+V"]) }, "");
            note(t("Does not work? Drag it from here."), "");
        }
        if is_clean || has_place {
            let line = gtk::Box::builder().spacing(6).css_classes([if is_clean { "good" } else { "warned" }]).build();
            line.append(&Icon::new(if is_clean { "check" } else { "placeMark" }, 14));
            let text = if is_clean { t("Copy without place and camera data") } else { t("The copy contains the place where it was taken") };
            line.append(&gtk::Label::builder().label(text).xalign(0.0).wrap(true).css_classes(["tiny"]).build());
            self.content.append(&line);
        }
        self.window.present();
        let card = Rc::downgrade(self);
        glib::timeout_add_local_once(STAYS, move || {
            if let Some(card) = card.upgrade().filter(|c| !c.is_closed.get()) {
                card.close();
            }
        });
    }
}
