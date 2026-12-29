//! The window that gives new names to many files, with the names shown before anything happens.

use super::App;
use super::dialogs;
use super::label;
use super::panel::Cursor;
use super::style::spawn;
use super::table::{Table, column};
use super::tools::{bottom, button, cancel_button, field, list_of_problems, wide_frame};
use gtk::gio;
use gtk::prelude::*;
use margib_core::folder::kind_of;
use margib_core::names::display_name;
use margib_core::rename::{self, Rules};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use std::path::PathBuf;
use std::rc::Rc;

pub fn show(app: &Rc<App>) {
    let list = app.list();
    let folder = list.folder();
    let mut chosen = list.selected();
    // Without marked files it is about the whole folder
    if chosen.len() <= 1 && !list.is_marking() {
        chosen = folder.order(app.panel(app.active()).sort());
    }
    let files: Vec<(PathBuf, bool)> = chosen.into_iter().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent).map(|i| (folder.path_of(i), i.is_folder)).collect();
    if files.is_empty() {
        return app.toast(t("Select files or folders first."));
    }
    let side = app.active();
    let (window, content) = wide_frame(app, t("Rename many files"), 920, 600);
    window.set_modal(true);
    let [find, replace, prefix] = [(); 3].map(|()| gtk::Entry::new());
    prefix.set_tooltip_text(Some(t("for example: Trip_[C]_")));
    prefix.set_placeholder_text(Some(t("for example: Trip_[C]_")));
    let fields = gtk::Box::builder().spacing(10).homogeneous(true).build();
    fields.append(&field(t("Find:"), &find));
    fields.append(&field(t("Replace with:"), &replace));
    fields.append(&field(t("Prefix:"), &prefix));
    content.append(&fields);
    let plain = gtk::CheckButton::builder().label(t("Remove diacritics (ą → a)")).build();
    content.append(&plain);
    let table = Table::new(t("Rename many files"), &[column(t("Now"), 0), column(t("After"), 0)], false);
    content.append(&table.root);
    let note = label("", "small");

    let files = Rc::new(files);
    let own = files.clone();
    table.add_icons(move |row| own.get(row).map(|(path, is_folder)| if *is_folder { Kind::Dir } else { kind_of(path) }));
    let plan = {
        let (files, find, replace, prefix, plain) = (files.clone(), find.clone(), replace.clone(), prefix.clone(), plain.clone());
        Rc::new(move || {
            let rules = Rules { find: find.text().into(), replace: replace.text().into(), prefix: prefix.text().into(), plain_letters: plain.is_active() };
            rename::plan(&files, &rules)
        })
    };
    let apply = {
        let (app, plan, window) = (app.clone(), plan.clone(), window.downgrade());
        button(t("Rename|many"), "primary", move || {
            let Some(window) = window.upgrade() else { return };
            let (app, plan) = (app.clone(), plan());
            window.child().iter().for_each(|c| c.set_sensitive(false));
            spawn(async move {
                let done = gio::spawn_blocking(move || rename::run(&plan)).await;
                window.close();
                let Ok((count, errors)) = done else { return };
                app.refresh_both(side, Cursor::default()).await;
                app.toast(&tf("Renamed: {0}", &[&count]));
                if !errors.is_empty() {
                    dialogs::info(&app.window, t("Rename many files"), &list_of_problems(&errors));
                }
            });
        })
    };
    content.append(&bottom(&note, &[&cancel_button(&window), &apply]));
    let refresh = {
        let (table, note, apply) = (table.clone(), note.clone(), apply.downgrade());
        Rc::new(move || {
            let plan = plan();
            table.set(plan.iter().map(|r| vec![display_name(&r.from), r.name.clone()]));
            let count = plan.iter().filter(|r| r.is_change()).count();
            let problem = rename::problem(&plan);
            if let Some(apply) = apply.upgrade() {
                apply.set_sensitive(problem.is_none() && count > 0);
            }
            note.set_css_classes(&[if problem.is_some() { "problem" } else { "small" }]);
            note.set_text(&problem.unwrap_or_else(|| format!("{}. {}", tf("{0} of {1} names change", &[&count, &plan.len()]), t("Extensions stay as they are."))));
        })
    };
    refresh();
    for entry in [&find, &replace, &prefix] {
        let refresh = refresh.clone();
        entry.connect_changed(move |_| refresh());
        entry.set_activates_default(true);
    }
    plain.connect_toggled(move |_| refresh());
    window.set_default_widget(Some(&apply));
    window.present();
    find.grab_focus();
}
