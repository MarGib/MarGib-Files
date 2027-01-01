//! The settings, in the same groups as on macOS. The window stays open while the work goes on, and every change applies at once.

use super::commands::icon_dot;
use super::icons::dot;
use super::options::Options;
use super::style::{ICON_STYLES, rgba, spawn};
use super::update::{NOWHERE, newest_in};
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::names::decimal;
use margib_core::places;
use margib_core::text::{LANGUAGES, language, plain, t, tf};
use margib_core::theme::{self, Theme};
use margib_core::update::{self, Source};
use std::rc::Rc;

pub fn show(app: &Rc<App>) {
    if let Some(window) = app.settings_window.borrow().as_ref() {
        return window.present();
    }
    let (window, content) = dialogs::frame(&app.window, plain("MarGib Files Settings"), 820);
    let scroll =
        gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height((app.screen_height() - 130).min(860)).build();
    content.append(&scroll);
    content.set_spacing(0);
    content.add_css_class("settings");
    fill(app, &scroll);
    let own = app.clone();
    window.connect_close_request(move |_| {
        own.settings_window.take();
        glib::Propagation::Proceed
    });
    // The same settings can be changed from the menus and with keys
    let own = app.clone();
    let shown = std::cell::RefCell::new(app.options().clone());
    window.connect_is_active_notify(move |window| {
        if window.is_active() && *shown.borrow() != *own.options() {
            shown.replace(own.options().clone());
            fill(&own, &scroll);
        }
    });
    *app.settings_window.borrow_mut() = Some(window.clone());
    window.present();
}

fn fill(app: &Rc<App>, scroll: &gtk::ScrolledWindow) {
    let place = scroll.vadjustment().value();
    let now = app.options().clone();
    let cards = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["cards"]).build();
    let choices = |items: Vec<(String, String)>, selected: &str, set: fn(&mut Options, &str)| choice(app, items, selected, set);

    let icons = ICON_STYLES.iter().map(|(title, id, _)| (id.to_string(), t(title).to_string())).collect();
    let languages = LANGUAGES.iter().map(|(code, name)| (code.to_string(), name.to_string())).collect();
    let language_box = {
        let scroll = scroll.clone();
        let items: Vec<(String, String)> = languages;
        let own = app.clone();
        let list = drop_down(&items, language(), None);
        list.connect_selected_notify(move |list| {
            let code = items[list.selected() as usize].0.clone();
            own.change(|o| o.language = code);
            // The window itself speaks the new language as well
            if let Some(window) = scroll.root().and_downcast::<gtk::Window>() {
                let (own, scroll) = (own.clone(), scroll.clone());
                window.set_title(Some(plain("MarGib Files Settings")));
                glib::idle_add_local_once(move || fill(&own, &scroll));
            }
        });
        list
    };
    cards.append(&card(
        "Appearance",
        &[
            themes(app, &now.theme).upcast(),
            row("Toolbar icons:", &choices(icons, &now.icons, |o, v| o.icons = v.into())),
            row("Language:", &language_box),
            row("Text size:", &text_size(app, now.font_size)),
        ],
    ));
    let sorts = [("date_desc", "Date, newest first"), ("date_asc", "Date, oldest first"), ("name_asc", "Name"), ("ext_asc", "Ext"), ("size_desc", "Size")];
    let clear = super::tools::button(t("Clear"), "button", places::forget_all);
    cards.append(&card(
        "File list",
        &[
            row(
                "Sort new folders by:",
                &choices(sorts.iter().map(|(id, title)| (id.to_string(), t(title).to_string())).collect(), &now.default_sort, |o, v| o.default_sort = v.into()),
            ),
            switch(app, "Folders before files", now.folders_first, |o, on| o.folders_first = on),
            switch(app, "Show hidden files", now.hidden, |o, on| o.hidden = on),
            switch(app, "Column with attributes", now.attributes, |o, on| o.attributes = on),
            switch(app, "Calculate folder sizes automatically", now.auto_sizes, |o, on| o.auto_sizes = on),
            switch(app, "Typing filters the list", now.typing_filters, |o, on| o.typing_filters = on),
            row(
                "Keyboard Shortcuts",
                &choices(vec![("0".into(), "MarGib Files".into()), ("1".into(), t("As in Total Commander").into())], if now.commander_keys { "1" } else { "0" }, |o, id| {
                    o.commander_keys = id == "1"
                }),
            ),
            switch(app, "Remember recent folders", now.remember_folders, |o, on| {
                o.remember_folders = on;
                if !on {
                    places::forget_all();
                }
            }),
            row("Recent folders", &clear),
            switch(app, "Remember the place in books", now.remember_books, |o, on| o.remember_books = on),
            row("Places and bookmarks in books", &super::tools::button(t("Clear"), "button", margib_core::book::places::clear)),
        ],
    ));
    let limits = [0, 1, 5, 10, 25, 50, 100, 200].map(|n| (n.to_string(), if n == 0 { t("No limit").to_string() } else { format!("{n} MB/s") }));
    let mut delays = vec![200, 400, 800, 1500];
    // One chosen in an older version stays
    if !delays.contains(&now.tip_delay) {
        delays.push(now.tip_delay);
        delays.sort_unstable();
    }
    let delays: Vec<_> = delays.into_iter().map(|n| (n.to_string(), decimal(format!("{:.1} s", n as f64 / 1000.0)))).collect();
    cards.append(&card(
        "Operations",
        &[
            switch(app, "Ask before moving to Trash", now.confirm_delete, |o, on| o.confirm_delete = on),
            row("Copying speed limit:", &choices(limits.to_vec(), &now.speed_limit.to_string(), |o, v| o.speed_limit = v.parse().unwrap_or(0.0))),
            switch(app, "Look for new versions by itself", now.check_updates, |o, on| o.check_updates = on),
            update_places(app),
            row("Tooltip delay:", &choices(delays, &now.tip_delay.to_string(), |o, v| o.tip_delay = v.parse().unwrap_or(400))),
        ],
    ));
    let (own, place_of_rows) = (app.clone(), scroll.clone());
    let again = move || fill(&own, &place_of_rows);
    cards.append(&card("Clouds in the sidebar", &super::clouds::settings_rows(app, again)));
    let mut git =
        vec![switch(app, "Show Git in folders", now.git, |o, on| o.git = on), switch(app, "Files that Git ignores are pale", now.git_ignored, |o, on| o.git_ignored = on)];
    git.extend(app.git.trusted.folders().into_iter().map(|folder| trusted_row(app, folder, scroll)));
    cards.append(&card("Git", &git));
    scroll.set_child(Some(&cards));
    let scroll = scroll.clone();
    glib::idle_add_local_once(move || scroll.vadjustment().set_value(place));
}

// ── Parts ──

fn card(title: &'static str, rows: &[gtk::Widget]) -> gtk::Box {
    let lines = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["settingscard"]).build();
    for (n, row) in rows.iter().enumerate() {
        if n > 0 {
            lines.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        }
        lines.append(row);
    }
    let card = gtk::Box::new(gtk::Orientation::Vertical, 6);
    card.append(&label(t(title), "cardtitle"));
    card.append(&lines);
    card
}

fn row(title: &'static str, control: &(impl IsA<gtk::Widget> + IsA<gtk::Accessible>)) -> gtk::Widget {
    let line = gtk::Box::builder().spacing(16).css_classes(["settingsrow"]).build();
    let name = label(plain(title), "name");
    name.set_hexpand(true);
    line.append(&name);
    control.set_valign(gtk::Align::Center);
    control.update_property(&[gtk::accessible::Property::Label(plain(title))]);
    line.append(control);
    line.upcast()
}

/// A repository whose programs Git may run, until this is taken back.
fn trusted_row(app: &Rc<App>, folder: String, scroll: &gtk::ScrolledWindow) -> gtk::Widget {
    let line = gtk::Box::builder().spacing(16).css_classes(["settingsrow"]).build();
    let name = label(&tf("Trusted: {0}", &[&folder]), "name");
    name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
    name.set_tooltip_text(Some(&folder));
    name.set_hexpand(true);
    line.append(&name);
    let (app, scroll) = (app.clone(), scroll.clone());
    line.append(&super::tools::button(t("Remove"), "button", move || {
        app.git.trusted.remove(&folder);
        app.refresh_repos();
        let (app, scroll) = (app.clone(), scroll.clone());
        glib::idle_add_local_once(move || fill(&app, &scroll));
    }));
    line.upcast()
}

fn switch(app: &Rc<App>, title: &'static str, on: bool, set: fn(&mut Options, bool)) -> gtk::Widget {
    let control = gtk::Switch::builder().active(on).build();
    let app = app.clone();
    control.connect_active_notify(move |s| app.change(|o| set(o, s.is_active())));
    let row = row(title, &control);
    // The whole row is easier to hit than the switch
    let click = gtk::GestureClick::new();
    click.connect_released(move |_, _, x, _| {
        if control.compute_bounds(&control.parent().expect("The switch is in a row")).is_none_or(|b| (x as f32) < b.x()) {
            control.set_active(!control.is_active());
        }
    });
    row.add_controller(click);
    row
}

/// Where the program looks for new versions, with a line that says so when that is nowhere.
fn update_places(app: &Rc<App>) -> gtk::Widget {
    let now = app.options().clone();
    let note = |text: &str| {
        let note = label(text, "dim");
        note.set_wrap(true);
        note.add_css_class("settingsrow");
        note
    };
    let nowhere = note(t(NOWHERE));
    nowhere.set_visible(!now.update_from_server && !now.update_from_github && !now.update_from_own);
    let check = |name: &str, on: bool, set: fn(&mut Options, bool)| {
        let check = gtk::CheckButton::builder().label(name).active(on).build();
        let (app, nowhere) = (app.clone(), nowhere.clone());
        check.connect_toggled(move |check| {
            app.change(|o| set(o, check.is_active()));
            let now = app.options();
            nowhere.set_visible(!now.update_from_server && !now.update_from_github && !now.update_from_own);
        });
        check
    };
    let boxes = gtk::Box::new(gtk::Orientation::Horizontal, 14);
    boxes.append(&check(t("Author’s server"), now.update_from_server, |o, on| o.update_from_server = on));
    boxes.append(&check("GitHub", now.update_from_github, |o, on| o.update_from_github = on));

    let own = check(t("Own server"), now.update_from_own, |o, on| o.update_from_own = on);
    let field = gtk::Entry::builder().text(&now.update_own).placeholder_text("https://…").hexpand(true).valign(gtk::Align::Center).css_classes(["field"]).build();
    field.update_property(&[gtk::accessible::Property::Label(t("Own server"))]);
    let said = note("");
    said.set_visible(false);
    // It stands below the field, which can be the last thing that is seen of a small window
    said.connect_label_notify(|said| {
        let said = said.clone();
        glib::idle_add_local_once(move || {
            if let Some(view) = said.ancestor(gtk::Viewport::static_type()).and_downcast::<gtk::Viewport>().filter(|_| said.is_visible()) {
                view.scroll_to(&said, None);
            }
        });
    });
    let keep = {
        let (app, field) = (app.clone(), field.clone());
        move || app.change(|o| o.update_own = field.text().trim().into())
    };
    let look = {
        let (field, said, keep) = (field.clone(), said.clone(), keep.clone());
        Rc::new(move || {
            keep();
            said.set_visible(true);
            let Some(place) = update::own_place(&field.text()) else {
                return said.set_text(t("Enter an address that begins with https://, or a folder. In a local network http:// works too."));
            };
            said.set_text(t("Checking…"));
            let (field, said, typed) = (field.clone(), said.clone(), field.text());
            spawn(async move {
                let found = newest_in(&Source::Own(place)).await;
                if field.text() == typed {
                    said.set_text(&match found {
                        Some(Some(version)) => tf("Newest version there: {0}", &[&version]),
                        Some(None) => t("There is no version for this system at this address.").into(),
                        None => t("No list of versions can be read at this address.").into(),
                    });
                }
            });
        })
    };
    let (again, own_look) = (said.clone(), look.clone());
    field.connect_changed(move |_| again.set_visible(false));
    field.connect_activate(move |_| own_look());
    // Not with every letter. A window that closes takes the field away before the focus leaves it.
    let leave = gtk::EventControllerFocus::new();
    let kept = keep.clone();
    leave.connect_leave(move |_| kept());
    field.add_controller(leave);
    field.connect_unmap(move |_| keep());
    let button = super::tools::button(t("Check|server"), "button", move || look());
    button.set_valign(gtk::Align::Center);
    let line = gtk::Box::builder().spacing(10).css_classes(["settingsrow"]).build();
    line.append(&own);
    line.append(&field);
    line.append(&button);
    for part in [field.upcast_ref::<gtk::Widget>(), button.upcast_ref()] {
        own.bind_property("active", part, "sensitive").sync_create().build();
    }

    let all = gtk::Box::new(gtk::Orientation::Vertical, 0);
    all.append(&row("Look for new versions on:", &boxes));
    all.append(&line);
    all.append(&said);
    all.append(&nowhere);
    all.upcast()
}

fn drop_down(items: &[(String, String)], selected: &str, dots: Option<fn(&str) -> Vec<gdk::RGBA>>) -> gtk::DropDown {
    let titles: Vec<&str> = items.iter().map(|i| i.1.as_str()).collect();
    let list = gtk::DropDown::from_strings(&titles);
    list.set_selected(items.iter().position(|i| i.0 == selected).unwrap_or(0) as u32);
    list.set_size_request(170, -1);
    if let Some(dots) = dots {
        let ids: Vec<String> = items.iter().map(|i| i.0.clone()).collect();
        let factory = gtk::SignalListItemFactory::new();
        factory.connect_bind(move |_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            let text = item.item().and_downcast::<gtk::StringObject>().map(|s| s.string()).unwrap_or_default();
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            line.append(&dot(&dots(ids.get(item.position() as usize).map_or("", |s| s)), 13));
            line.append(&label(&text, "name"));
            item.set_child(Some(&line));
        });
        list.set_factory(Some(&factory));
    }
    list
}

fn choice(app: &Rc<App>, items: Vec<(String, String)>, selected: &str, set: fn(&mut Options, &str)) -> gtk::DropDown {
    let is_icons = items.iter().any(|i| i.0 == "mono");
    let list = drop_down(&items, selected, is_icons.then_some(icon_dot as fn(&str) -> Vec<gdk::RGBA>));
    let app = app.clone();
    list.connect_selected_notify(move |list| {
        if let Some((id, _)) = items.get(list.selected() as usize) {
            app.change(|o| set(o, id));
        }
    });
    list
}

fn text_size(app: &Rc<App>, size: f64) -> gtk::Box {
    let line = gtk::Box::new(gtk::Orientation::Horizontal, 6);
    let value = label(&size.to_string(), "name");
    value.set_margin_end(6);
    line.append(&value);
    for (sign, step) in [("−", -1.0), ("+", 1.0)] {
        let button = gtk::Button::builder().label(sign).css_classes(["step"]).build();
        let (app, value) = (app.clone(), value.clone());
        button.connect_clicked(move |_| {
            app.change(|o| o.font_size = (o.font_size + step).clamp(10.0, 20.0));
            value.set_text(&app.options().font_size.to_string());
        });
        line.append(&button);
    }
    line
}

/// Light themes in one row, dark ones and the one in between in the next, each with its name.
fn themes(app: &Rc<App>, selected: &str) -> gtk::Box {
    let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["themes"]).build();
    all.append(&label(plain("Theme:"), "name"));
    let mut first: Option<gtk::ToggleButton> = None;
    let [system, light, dark, between] = theme::GROUPS;
    for ids in [[system, light].concat(), [dark, between].concat()] {
        let row = gtk::Box::builder().homogeneous(true).build();
        for id in ids {
            let tile = gtk::Box::new(gtk::Orientation::Vertical, 4);
            tile.append(&sample(id));
            let name = gtk::Label::builder().label(theme::title(id)).css_classes(["themename"]).ellipsize(gtk::pango::EllipsizeMode::End).build();
            tile.append(&name);
            let button = gtk::ToggleButton::builder().child(&tile).active(id == selected).css_classes(["theme"]).tooltip_text(theme::title(id)).build();
            button.set_group(first.as_ref());
            first.get_or_insert_with(|| button.clone());
            if id == selected {
                button.connect_map(|b| {
                    b.grab_focus();
                });
            }
            let app = app.clone();
            button.connect_toggled(move |button| {
                if button.is_active() {
                    app.change(|o| o.theme = id.into());
                }
            });
            row.append(&button);
        }
        all.append(&row);
    }
    all
}

/// A tiny window in the colors of a theme. The one that follows the system is half light, half dark.
fn sample(id: &'static str) -> gtk::Widget {
    let (w, h) = (56.0f32, 38.0f32);
    let snapshot = gtk::Snapshot::new();
    snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(graphene::Rect::new(0.0, 0.0, w, h), 6.0));
    let draw = |id: &str| {
        const SIDE: f32 = 14.0;
        let c = Theme::build(id).color;
        snapshot.append_color(&rgba(c.bg), &graphene::Rect::new(0.0, 0.0, w, h));
        snapshot.append_color(&rgba(c.chrome), &graphene::Rect::new(0.0, 0.0, SIDE, h));
        for i in 0..4 {
            let color = if i == 1 { rgba(c.accent) } else { rgba(c.text).with_alpha(0.55) };
            let y = 7.0 + i as f32 * 7.0;
            let bar = |x, y, w, h, r| {
                let area = graphene::Rect::new(x, y, w, h);
                snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, r));
                snapshot.append_color(&color, &area);
                snapshot.pop();
            };
            bar(SIDE + 5.0, y, if i == 1 { 28.0 } else { 24.0 - i as f32 * 4.0 }, 3.5, 1.75);
            if i < 3 {
                bar(5.0, y, 4.0, 4.0, 2.0);
            }
        }
    };
    if id == "system" {
        draw("light");
        snapshot.push_clip(&graphene::Rect::new(w / 2.0, 0.0, w / 2.0, h));
        draw("dark");
        snapshot.pop();
    } else {
        draw(id);
    }
    snapshot.pop();
    let picture = snapshot.to_paintable(Some(&graphene::Size::new(w, h)));
    gtk::Picture::builder().paintable(&picture.expect("The sample has a size")).can_shrink(false).halign(gtk::Align::Center).css_classes(["sample"]).build().upcast()
}
