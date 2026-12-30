//! The window with the newest version of every place, when the user has chosen more than one.

use super::style::spawn;
use super::update::{Said, UNKNOWN, what_stays};
use super::{App, dialogs};
use gtk::prelude::*;
use margib_core::text::{t, tf};
use margib_core::update::{self, Source, VERSION};
use std::cell::RefCell;
use std::rc::Rc;

pub fn name(place: &Source) -> &'static str {
    match place {
        Source::Own(_) => t("Own server"),
        Source::Server => t("Author’s server"),
        Source::GitHub => "GitHub",
    }
}

impl App {
    /// Opens at once, and the places fill it when they answer. The highest version is marked until the user marks another one.
    pub fn choose_update(self: &Rc<Self>) {
        let (window, content) = dialogs::frame(&self.window, "MarGib Files", 460);
        window.set_modal(true);
        let head = dialogs::text("");
        let rows = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).build();
        let stays = dialogs::text(&what_stays());
        stays.add_css_class("dim");
        content.append(&head);
        content.append(&rows);
        content.append(&stays);
        let (answer, receiver) = dialogs::Answer::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Update and Restart"), "primary", Some(()))]);
        let (cancel, go) = (made[0].clone(), made[1].clone());
        // The place that the user marked
        let marked: Rc<RefCell<Option<Source>>> = Rc::default();

        let (app, own) = (Rc::downgrade(self), marked.clone());
        let show = move || {
            let Some(app) = app.upgrade() else { return };
            let (said, newer) = (app.said_of_updates(), app.newer_versions());
            let first = update::choose(newer.clone()).and_then(|r| r.from.into_iter().next());
            let is_newer = |place: &Source| newer.iter().any(|n| n.0 == *place);
            let now = own.borrow().clone().filter(is_newer).or(first);
            let had_keyboard = rows.focus_child().is_some();
            while let Some(row) = rows.first_child() {
                rows.remove(&row);
            }
            let mut group: Option<gtk::CheckButton> = None;
            for (place, said) in &said {
                let name = name(place);
                let text = match said {
                    Said::Waiting => format!("{name}…"),
                    Said::Nothing => format!("{name}: {}", t("no answer")),
                    Said::Newest(None) => format!("{name}: –"),
                    Said::Newest(Some(version)) if is_newer(place) => format!("{version}  ·  {name}"),
                    Said::Newest(Some(version)) => format!("{version}  ·  {name}: {}", t("not newer than yours")),
                };
                let row = gtk::CheckButton::builder().label(text).sensitive(is_newer(place)).active(now.as_ref() == Some(place)).build();
                row.set_group(group.as_ref());
                rows.append(&row);
                if row.is_active() && had_keyboard {
                    row.grab_focus();
                }
                let (own, place) = (own.clone(), place.clone());
                row.connect_toggled(move |row| {
                    if row.is_active() {
                        own.replace(Some(place.clone()));
                    }
                });
                group.get_or_insert(row);
            }
            let is_waiting = said.iter().any(|s| s.1 == Said::Waiting);
            head.set_text(&match newer.is_empty() {
                false => t("Choose the version to install:").to_string(),
                true if is_waiting => t("Looking for a new version…").to_string(),
                true if said.iter().all(|s| s.1 == Said::Nothing) => t(UNKNOWN).to_string(),
                true => tf("You have the newest version, {0}.", &[&VERSION]),
            });
            stays.set_visible(!newer.is_empty());
            let can_go_on = is_waiting || !newer.is_empty();
            go.set_visible(can_go_on);
            go.set_sensitive(!newer.is_empty());
            cancel.set_label(t(if can_go_on { "Cancel" } else { "Close" }));
        };
        show();
        self.watch_updates(Some(Rc::new(show)));
        window.present();
        let app = self.clone();
        spawn(async move {
            let is_wanted = receiver.await.is_ok();
            app.watch_updates(None);
            let newer = app.newer_versions();
            let highest = update::choose(newer.clone());
            let marked = marked.borrow().clone().and_then(|place| newer.iter().position(|n| n.0 == place));
            let chosen = marked.map(|at| {
                // The marked place gives it, and the others only when that one fails
                let (place, version) = newer[at].clone();
                let others = newer.iter().filter(|n| n.1 == version && n.0 != place).map(|n| n.0.clone());
                update::Release { from: std::iter::once(place.clone()).chain(others).collect(), version }
            });
            if is_wanted {
                app.start_update(chosen.or(highest));
            }
        });
    }
}
