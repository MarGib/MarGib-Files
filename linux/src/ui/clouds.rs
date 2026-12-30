//! What the user can say about clouds: a folder that was not found, and which ones the sidebar shows.

use super::menu::{Choice, Entry};
use super::style::spawn;
use super::{App, dialogs, label, tools};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::clouds::{Choices, Cloud, SERVICES};
use margib_core::names::{display_name, readable};
use margib_core::text::t;
use std::path::{Path, PathBuf};
use std::rc::Rc;

impl App {
    pub(super) fn cloud_choices<T>(&self, read: impl FnOnce(&mut Choices) -> T) -> T {
        read(self.sidebar.cloud_choices.borrow_mut().get_or_insert_with(Choices::load))
    }

    /// Remembers it, and shows the sidebar anew.
    async fn change_clouds(self: &Rc<Self>, change: impl FnOnce(&mut Choices)) {
        self.cloud_choices(|choices| {
            change(choices);
            choices.save();
        });
        self.look_at_disks().await;
    }

    pub(super) fn add_cloud_entry(self: &Rc<Self>) -> Entry {
        let app = self.clone();
        let run = move || {
            let app = app.clone();
            spawn(async move { app.add_cloud(None).await });
        };
        Entry::Choice(Choice { symbol: "newFolder", ..Choice::new(t("Add a Cloud Folder…"), || false, run) })
    }

    pub(super) fn copy_here_entry(self: &Rc<Self>, cloud: &Cloud) -> Option<Entry> {
        let path = cloud.path.clone().filter(|p| !App::refuses_backups(p))?;
        let app = self.clone();
        Some(Entry::Choice(Choice { symbol: "backup", ..Choice::new(t("Copy a Folder Here Regularly…"), || false, move || app.new_backup(Some(&path))) }))
    }

    /// A folder of the user goes away from the list, one that was found is only hidden.
    pub(super) fn hide_cloud_entry(self: &Rc<Self>, cloud: &Cloud) -> Entry {
        let (app, cloud) = (self.clone(), cloud.clone());
        let title = t(if cloud.is_own { "Remove from the Sidebar" } else { "Hide in the Sidebar" });
        let run = move || {
            let (app, cloud) = (app.clone(), cloud.clone());
            spawn(async move {
                app.change_clouds(|c| c.leave_out(&cloud)).await;
                if !cloud.is_own {
                    app.toast(t("Hidden clouds come back in Settings."));
                }
            });
        };
        Entry::Choice(Choice { symbol: "minus", ..Choice::new(title, || false, run) })
    }

    pub(super) async fn add_cloud(self: &Rc<Self>, wanted: Option<&str>) {
        let dialog = gtk::FileDialog::builder().title(t("Add a Cloud Folder…").trim_end_matches('…')).initial_folder(&gio::File::for_path(glib::home_dir())).build();
        let parent = dialogs::front(&self.window);
        let Some(folder) = dialog.select_folder_future(Some(&parent)).await.ok().and_then(|f| f.path()) else { return };
        let Some(service) = ask_service(&parent, &folder, wanted).await else { return };
        self.change_clouds(|c| {
            c.own.retain(|own| own.1 != folder);
            c.own.push((service, folder));
        })
        .await;
    }
}

/// Which service looks after the folder. Its name often says it, or the row that was clicked.
async fn ask_service(parent: &gtk::Window, folder: &Path, wanted: Option<&str>) -> Option<String> {
    let name = display_name(folder);
    let mut services: Vec<&str> = SERVICES.to_vec();
    let is_likely = |s: &&str| wanted.map_or_else(|| name.to_lowercase().starts_with(&s.to_lowercase()), |w| w == *s);
    let guess = services.iter().position(is_likely);
    // Another service is called like its folder
    services.push(&name);
    let (window, content) = dialogs::frame(parent, t("Add a Cloud Folder…").trim_end_matches('…'), 420);
    content.append(&dialogs::text(&readable(&folder)));
    let line = gtk::Box::new(gtk::Orientation::Horizontal, 12);
    let title = label(t("Service:"), "name");
    line.append(&title);
    let list = gtk::DropDown::from_strings(&services);
    list.set_selected(guess.unwrap_or(services.len() - 1) as u32);
    list.set_hexpand(true);
    super::set_name(&list, &title.text());
    line.append(&list);
    content.append(&line);
    let (answer, receiver) = dialogs::Answer::new(&window);
    let buttons = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Add"), "primary", Some(()))]);
    if guess.is_some() {
        buttons[1].grab_focus();
    }
    window.present();
    receiver.await.ok()?;
    services.get(list.selected() as usize).map(|s| s.to_string())
}

/// The lines of the settings: every cloud with a switch, and a way to add one. `again` makes them anew.
pub fn settings_rows(app: &Rc<App>, again: impl Fn() + Clone + 'static) -> Vec<gtk::Widget> {
    let line = |name: &str, tip: Option<PathBuf>, control: &gtk::Widget| {
        let line = gtk::Box::builder().spacing(16).css_classes(["settingsrow"]).build();
        let name = label(name, "name");
        name.set_hexpand(true);
        name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        name.set_tooltip_text(tip.map(|p| readable(&p)).as_deref());
        line.append(&name);
        control.set_valign(gtk::Align::Center);
        line.append(control);
        line.upcast::<gtk::Widget>()
    };
    let mut rows = Vec::new();
    for row in app.sidebar.clouds.borrow().iter() {
        let (own, cloud) = (app.clone(), row.cloud.clone());
        let control: gtk::Widget = if cloud.is_own {
            let again = again.clone();
            let remove = move || {
                let (app, cloud, again) = (own.clone(), cloud.clone(), again.clone());
                spawn(async move {
                    app.change_clouds(|c| c.leave_out(&cloud)).await;
                    again();
                });
            };
            tools::button(t("Remove"), "button", remove).upcast()
        } else {
            let shown = gtk::Switch::builder().active(!app.cloud_choices(|c| c.hides(&cloud))).build();
            shown.connect_active_notify(move |shown| {
                let (app, cloud, is_hidden) = (own.clone(), cloud.clone(), !shown.is_active());
                spawn(async move { app.change_clouds(|c| c.set_hidden(&cloud, is_hidden)).await });
            });
            shown.upcast()
        };
        super::set_name(&control, &row.disk.name);
        rows.push(line(&row.disk.name, row.cloud.path.clone(), &control));
    }
    let own = app.clone();
    let add = tools::button(t("Add"), "button", move || {
        let (app, again) = (own.clone(), again.clone());
        spawn(async move {
            app.add_cloud(None).await;
            again();
        });
    });
    rows.push(line(t("A folder that was not found"), None, add.upcast_ref()));
    rows
}
