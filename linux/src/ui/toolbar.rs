//! The buttons above the panels: which ones, and in what order.

use super::commands::{self, TOOLBAR};
use super::icons::Icon;
use super::options::Options;
use super::style::icon_color;
use super::tools::{bottom, button, close_button};
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::text::{plain, t};
use std::cell::Cell;
use std::rc::Rc;

/// The buttons as the user has put them. One that is new in this version comes after the one it follows at first.
fn order(chosen: &[String]) -> Vec<&'static str> {
    let mut order: Vec<&'static str> = Vec::new();
    for id in chosen {
        order.extend(TOOLBAR.iter().map(|b| b.0).find(|b| b == id && !order.contains(b)));
    }
    for (n, (id, ..)) in TOOLBAR.iter().enumerate() {
        if !order.contains(id) {
            let before = n.checked_sub(1).and_then(|n| order.iter().position(|o| *o == TOOLBAR[n].0));
            order.insert(before.map_or(0, |at| at + 1), id);
        }
    }
    order
}

/// The number of the group that a button belongs to at first.
fn group(id: &str) -> usize {
    TOOLBAR.iter().take_while(|b| b.0 != id).chain(TOOLBAR.iter().find(|b| b.0 == id)).filter(|b| b.2).count()
}

impl App {
    pub(super) fn arrange_toolbar(&self, o: &Options) {
        let tools = self.tools.borrow();
        let mut last: Option<(gtk::Button, usize)> = None;
        let mut before: Option<gtk::Button> = None;
        for id in order(&o.button_order) {
            let Some((_, button, icon)) = tools.iter().find(|t| t.0 == id) else { continue };
            button.insert_after(&self.toolbar, before.as_ref());
            before = Some(button.clone());
            let is_shown = !o.hidden_buttons.iter().any(|b| b == id);
            button.set_visible(is_shown);
            icon.set_color(icon_color(&o.icons, TOOLBAR.iter().find(|b| b.0 == id).map_or(0, |b| b.1)));
            if is_shown {
                // A gap where two groups meet, wherever their buttons are now
                let own = group(id);
                button.set_margin_start(if last.as_ref().is_some_and(|l| l.1 != own) { 18 } else { 2 });
                last = Some((button.clone(), own));
            }
        }
    }
}

const ROW: i32 = 30;

/// A list with a tick for each button. A row is dragged to its place, and every change is seen at once.
pub fn customize(app: &Rc<App>) {
    let (window, content) = dialogs::frame(&app.window, plain("Customize Toolbar…"), 400);
    let list = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["arranging"]).build();
    fill(app, &list);
    let room = (app.screen().height() - 260).clamp(5 * ROW, TOOLBAR.len() as i32 * ROW);
    content.append(&gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).min_content_height(room).child(&list).build());

    let drag = gtk::GestureDrag::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
    let held = Rc::new(Cell::new(0));
    drag.connect_drag_begin(glib::clone!(
        #[strong]
        held,
        move |_, _, y| held.set(y as i32 / ROW)
    ));
    drag.connect_drag_update(glib::clone!(
        #[weak]
        list,
        #[strong]
        app,
        move |drag, _, by| {
            if by.abs() > 6.0 {
                // From now on it is no click on the tick
                drag.set_state(gtk::EventSequenceState::Claimed);
            }
            let y = drag.start_point().map_or(0.0, |p| p.1) + by;
            let to = (y as i32 / ROW).clamp(0, TOOLBAR.len() as i32 - 1);
            if to != held.get() && by.abs() > 6.0 {
                put(&app, &list, held.replace(to) as usize, to as usize);
            }
        }
    ));
    list.add_controller(drag);

    // The same without the mouse
    let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
    keys.connect_key_pressed(glib::clone!(
        #[weak]
        list,
        #[strong]
        app,
        #[upgrade_or]
        glib::Propagation::Proceed,
        move |_, key, _, mods| {
            let up = match key {
                gdk::Key::Up => true,
                gdk::Key::Down => false,
                _ => return glib::Propagation::Proceed,
            };
            let focused = rows(&list).iter().position(|r| r.focus_child().is_some());
            let Some(from) = focused.filter(|_| mods.contains(gdk::ModifierType::CONTROL_MASK)) else { return glib::Propagation::Proceed };
            let to = if up { from.saturating_sub(1) } else { (from + 1).min(TOOLBAR.len() - 1) };
            put(&app, &list, from, to);
            glib::Propagation::Stop
        }
    ));
    list.add_controller(keys);

    let note = dialogs::text(t("Drag a button to its place, or press Ctrl+↑ and Ctrl+↓."));
    note.add_css_class("small");
    content.append(&note);
    let (own, all) = (app.clone(), list.downgrade());
    let first = button(t("Restore Defaults"), "button", move || {
        own.change(|o| (o.button_order, o.hidden_buttons) = Default::default());
        if let Some(list) = all.upgrade() {
            fill(&own, &list);
        }
    });
    content.append(&bottom(&label("", "small"), &[&first, &close_button(&window)]));
    window.set_transient_for(Some(&app.window));
    window.present();
}

fn rows(list: &gtk::Box) -> Vec<gtk::Widget> {
    std::iter::successors(list.first_child(), |w| w.next_sibling()).collect()
}

fn fill(app: &Rc<App>, list: &gtk::Box) {
    rows(list).iter().for_each(|r| list.remove(r));
    let o = app.options();
    for id in order(&o.button_order) {
        let Some(command) = commands::find(id) else { continue };
        let row = gtk::Box::builder().spacing(10).height_request(ROW).css_classes(["arranged"]).build();
        row.append(&label("⠿", "handle"));
        let icon = Icon::new(command.symbol(), 17);
        icon.set_color(icon_color(&o.icons, TOOLBAR.iter().find(|b| b.0 == id).map_or(0, |b| b.1)));
        let inside = gtk::Box::builder().spacing(10).margin_start(8).build();
        inside.append(&icon);
        inside.append(&label(command.title(app).trim_end_matches('…'), "name"));
        let check = gtk::CheckButton::builder().child(&inside).active(!o.hidden_buttons.iter().any(|b| b == id)).hexpand(true).build();
        let app = app.clone();
        check.connect_toggled(move |check| {
            app.change(|o| {
                o.hidden_buttons.retain(|b| b != id);
                if !check.is_active() {
                    o.hidden_buttons.push(id.into());
                }
            });
        });
        row.append(&check);
        list.append(&row);
    }
}

fn put(app: &Rc<App>, list: &gtk::Box, from: usize, to: usize) {
    if from == to {
        return;
    }
    app.change(|o| {
        let mut all: Vec<String> = order(&o.button_order).into_iter().map(str::to_string).collect();
        let moved = all.remove(from);
        all.insert(to, moved);
        o.button_order = all;
    });
    let all = rows(list);
    let before = if to > from { Some(&all[to]) } else { to.checked_sub(1).map(|n| &all[n]) };
    list.reorder_child_after(&all[from], before);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_buttons_find_their_place() {
        let first: Vec<_> = TOOLBAR.iter().map(|b| b.0).collect();
        assert_eq!(order(&[]), first);
        // The settings of a version without the second button, turned round, with one that is no more
        let mut old: Vec<String> = first.iter().rev().filter(|b| **b != first[1]).map(|b| b.to_string()).collect();
        old.push("gone".into());
        old.push(old[0].clone());
        let now = order(&old);
        assert_eq!(now.len(), first.len());
        assert_eq!(now[now.len() - 2..], first[..2]);
    }

    #[test]
    fn groups_are_as_they_were() {
        for (n, (id, _, begins)) in TOOLBAR.iter().enumerate().skip(1) {
            assert_eq!(group(id) != group(TOOLBAR[n - 1].0), *begins, "{id}");
        }
    }
}
