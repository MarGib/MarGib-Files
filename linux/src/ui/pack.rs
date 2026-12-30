//! The window that makes an archive.

use super::dialogs::{self, Answer};
use super::panel::Cursor;
use super::style::{background, spawn};
use super::tools::{field, list_of_problems};
use super::{App, label};
use gtk::prelude::*;
use margib_core::archives::{self, Format, Options, Strength, common_folder};
use margib_core::history::{self, Step};
use margib_core::log::{Area, Noted};
use margib_core::names::{display_name, free_path, name_problem, size_text};
use margib_core::text::{t, tf};
use margib_core::{Cancel, sizes};
use std::cell::Cell;
use std::path::PathBuf;
use std::rc::Rc;

/// So many names stand under the title
const NAMED: usize = 3;

fn about(format: Format) -> &'static str {
    match format {
        Format::Zip => t("Opens on every computer."),
        Format::Seven => t("Usually the smallest file."),
        Format::TarGz => t("For Linux and servers."),
        Format::TarXz => t("Smaller than TAR.GZ, but slower."),
        Format::TarZst => t("Very fast, but needs newer programs."),
    }
}

/// One of several, side by side.
pub fn segments(title: &str, names: &[&str], chosen: usize) -> (gtk::Box, Vec<gtk::ToggleButton>) {
    let line = gtk::Box::builder().css_classes(["segments"]).homogeneous(true).hexpand(true).accessible_role(gtk::AccessibleRole::Group).build();
    line.update_property(&[gtk::accessible::Property::Label(title)]);
    let buttons: Vec<_> = names.iter().map(|name| gtk::ToggleButton::builder().label(*name).css_classes(["segment"]).build()).collect();
    for (n, button) in buttons.iter().enumerate() {
        button.set_group(buttons.first().filter(|_| n > 0));
        button.set_active(n == chosen);
        line.append(button);
    }
    (line, buttons)
}

/// A name in front of what it belongs to.
fn row(title: &str, child: &impl IsA<gtk::Widget>) -> gtk::Box {
    let row = gtk::Box::builder().spacing(12).build();
    row.append(&gtk::Label::builder().label(title).xalign(0.0).width_chars(12).build());
    row.append(child);
    row
}

fn takes_password(format: Format) -> bool {
    matches!(format, Format::Zip | Format::Seven)
}

fn password_field(title: &str) -> gtk::PasswordEntry {
    let field = gtk::PasswordEntry::builder().show_peek_icon(true).activates_default(true).hexpand(true).css_classes(["field"]).build();
    field.update_property(&[gtk::accessible::Property::Label(title)]);
    field
}

/// Asks for the name, the format and what belongs to it.
async fn ask(app: &App, paths: &[PathBuf], stem: &str) -> Option<(String, Options)> {
    let (window, content) = dialogs::frame(&app.window, t("Pack"), 500);
    window.set_modal(true);
    let (answer, receiver) = Answer::new(&window);

    let mut names = paths.iter().take(NAMED).map(|p| display_name(p)).collect::<Vec<_>>().join(", ");
    if paths.len() > NAMED {
        names += &format!(" {}", tf("+ {0} more", &[&(paths.len() - NAMED)]));
    }
    let what = gtk::Label::builder().label(&names).xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::Middle).css_classes(["note"]).build();
    content.append(&what);
    let stop = Cancel::default();
    let (all, own) = (paths.to_vec(), stop.clone());
    let line = what.downgrade();
    spawn(async move {
        let one = move |path: &PathBuf| sizes::of_tree(path, &own).ok().filter(|_| path.is_dir()).or_else(|| path.metadata().ok().map(|m| m.len() as i64));
        let size = background(move || all.iter().map(one).sum::<Option<i64>>()).await;
        if let (Some(line), Some(size)) = (line.upgrade(), size) {
            line.set_label(&format!("{names} • {}", size_text(size)));
        }
    });

    let last = app.settings.borrow().text("packFormat").and_then(|e| Format::ALL.into_iter().find(|f| f.ending() == e)).unwrap_or_default();
    let format = Rc::new(Cell::new(last));
    let name = gtk::Entry::builder().text(format!("{stem}.{}", last.ending())).activates_default(true).build();
    content.append(&field(t("Name"), &name));

    let titles = Format::ALL.map(|f| f.ending().to_uppercase());
    let (line, formats) = segments(t("Format"), &titles.each_ref().map(String::as_str), last as usize);
    let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
    column.append(&label(t("Format"), "small"));
    column.append(&line);
    let sentence = label(about(last), "note");
    column.append(&sentence);
    content.append(&column);

    let more = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).margin_top(8).build();
    let secret = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).build();
    let (password, again) = (password_field(t("Password")), password_field(t("Repeat the password")));
    password.set_placeholder_text(Some(t("no password")));
    secret.append(&row(t("Password"), &password));
    let repeat = row(t("Again|password"), &again);
    secret.append(&repeat);
    let warning = gtk::Label::builder().wrap(true).xalign(0.0).css_classes(["note"]).build();
    secret.append(&warning);
    more.append(&secret);
    let (line, strengths) = segments(t("Packing|speed"), &[t("Fast|packing"), t("Normal|packing"), t("Strong|packing")], 1);
    more.append(&row(t("Packing|speed"), &line));
    let expander = gtk::Expander::builder().label(t("Password and speed")).child(&more).build();
    content.append(&expander);
    let problem = gtk::Label::builder().wrap(true).xalign(0.0).visible(false).css_classes(["problem"]).build();
    content.append(&problem);

    // Typing it once is enough for someone who sees it
    let show = {
        let (password, format, secret, repeat, warning) = (password.clone(), format.clone(), secret.clone(), repeat.clone(), warning.clone());
        move || {
            let is_seen = password.first_child().and_downcast::<gtk::Text>().is_some_and(|text| text.is_visible());
            let has_any = !password.text().is_empty();
            secret.set_visible(takes_password(format.get()));
            repeat.set_visible(has_any && !is_seen);
            warning.set_text(t(if format.get() == Format::Seven {
                "The names of the files are hidden as well. A lost password cannot be recovered."
            } else {
                "The names of the files stay visible. The other person may need another program to open it. A lost password cannot be recovered."
            }));
            warning.set_visible(has_any);
        }
    };
    let show = Rc::new(show);
    show();
    let (own, hidden) = (show.clone(), problem.clone());
    password.connect_changed(move |_| {
        hidden.set_visible(false);
        own();
    });
    if let Some(text) = password.first_child().and_downcast::<gtk::Text>() {
        let (own, hidden) = (show.clone(), problem.clone());
        text.connect_visibility_notify(move |_| {
            hidden.set_visible(false);
            own();
        });
    }
    let hidden = problem.clone();
    again.connect_changed(move |_| hidden.set_visible(false));

    // The format changes the ending of the name, and a typed ending changes the format
    for (button, new) in formats.iter().zip(Format::ALL) {
        let (format, name, sentence, show) = (format.clone(), name.clone(), sentence.clone(), show.clone());
        button.connect_toggled(move |button| {
            if !button.is_active() {
                return;
            }
            let old = format.replace(new);
            sentence.set_text(about(new));
            show();
            let text = name.text();
            if Format::of(&text) != Some(new) {
                let length = text.len() - old.ending().len();
                let stem = if text.to_ascii_lowercase().ends_with(&format!(".{}", old.ending())) { &text[..length - 1] } else { text.trim_end_matches('.') };
                name.set_text(&format!("{stem}.{}", new.ending()));
                name.set_position(stem.chars().count() as i32);
            }
        });
    }
    let hidden = problem.clone();
    name.connect_changed(move |name| {
        hidden.set_visible(false);
        if let Some(typed) = Format::of(&name.text()) {
            formats[typed as usize].set_active(true);
        }
    });

    let cancel = gtk::Button::builder().label(t("Cancel")).css_classes(["button"]).build();
    let own = window.downgrade();
    cancel.connect_clicked(move |_| own.upgrade().iter().for_each(|w| w.close()));
    let accept = gtk::Button::builder().label(t("Pack")).css_classes(["primary"]).build();
    let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).margin_top(4).build();
    line.append(&cancel);
    line.append(&accept);
    content.append(&line);
    window.set_default_widget(Some(&accept));
    let own = name.clone();
    accept.connect_clicked(move |_| {
        let refuse = |why: &str, place: &gtk::Widget| {
            problem.set_text(why);
            problem.set_visible(true);
            place.grab_focus();
        };
        let format = format.get();
        let mut full = own.text().trim().to_string();
        if let Some(why) = name_problem(&full) {
            return refuse(why, own.upcast_ref());
        }
        if Format::of(&full) != Some(format) {
            full = format!("{}.{}", full.trim_end_matches('.'), format.ending());
        }
        let secret = Some(password.text().to_string()).filter(|p| !p.is_empty() && takes_password(format));
        if secret.is_some() && repeat.is_visible() && again.text() != password.text() {
            return refuse(t("The passwords differ."), again.upcast_ref());
        }
        let strength = [Strength::Fast, Strength::Normal, Strength::Strong].into_iter().zip(&strengths).find(|s| s.1.is_active()).map_or(Strength::Normal, |s| s.0);
        answer.give((full, Options { format, strength, password: secret }));
    });
    window.present();
    name.grab_focus();
    name.select_region(0, stem.chars().count() as i32);
    let given = receiver.await.ok();
    stop.cancel();
    given
}

impl App {
    pub fn pack(self: &Rc<Self>) {
        let paths = self.selected_paths();
        let Some(first) = paths.first() else { return };
        let app = self.clone();
        let side = self.active();
        let folder = self.list().folder();
        let is_file = self.list().selected().first().is_some_and(|i| !folder.items[*i as usize].is_folder);
        let stem = match &paths[..] {
            [_] if is_file => archives::stem(first),
            [_] => display_name(first),
            _ => display_name(&self.panel(side).path()).replace('/', "ZIP"),
        };
        let folder = common_folder(&paths);
        spawn(async move {
            let title = t("Pack");
            let Some((name, options)) = ask(&app, &paths, &stem).await else { return };
            app.settings.borrow_mut().set("packFormat", options.format.ending());
            let place = folder.join(name);
            let target = background(move || free_path(place)).await;
            let place = target.clone();
            let Some(skipped) = app.work(title, t("Packing…"), move |cancel| archives::pack(&paths, &place, &options, cancel).noted(Area::Archive, &place)).await else { return };
            history::record(format!("{title}: {}", display_name(&target)), vec![Step::Made { to: target.clone(), bin: None }]);
            let name = target.file_name().map(|n| n.to_os_string());
            let is_here = target.parent() == Some(&app.panel(side).path());
            app.refresh_both(side, Cursor { name: name.filter(|_| is_here), row: None }).await;
            let own = target.clone();
            let size = background(move || own.metadata().map_or(0, |m| m.len() as i64)).await;
            app.toast(&tf("Packed: {0} ({1})", &[&display_name(&target), &size_text(size)]));
            if !skipped.is_empty() {
                dialogs::info(&app.window, title, &list_of_problems(&skipped));
            }
        });
    }
}
