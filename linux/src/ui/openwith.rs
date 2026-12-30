//! Opening files in a program of choice, and the window of the system that shows what they are.

use super::App;
use super::menu::{Choice, Entry};
use super::style::{background, spawn};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::archives::place as archives;
use margib_core::disks::is_near;
use margib_core::folder::SharedFolder;
use margib_core::place;
use margib_core::text::t;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// Files of more kinds than this are seldom meant for one program
const KINDS: usize = 5;
const PROGRAMS: usize = 10;

/// What the system takes the files for. Reads their beginnings, unless they are in an archive.
fn kinds_of(paths: &[PathBuf]) -> BTreeSet<String> {
    let mut kinds = BTreeSet::new();
    for path in paths {
        let asked = path.is_absolute().then(|| gio::File::for_path(path).query_info("standard::content-type", gio::FileQueryInfoFlags::NONE, gio::Cancellable::NONE).ok());
        let kind = asked.flatten().and_then(|i| i.content_type()).unwrap_or_else(|| gio::content_type_guess(Some(path), None::<&[u8]>).0);
        kinds.insert(kind.into());
        if kinds.len() > KINDS {
            break;
        }
    }
    kinds
}

/// Programs that open all of these kinds, and whether the first one is what the system would take.
fn programs_for(kinds: &BTreeSet<String>) -> (Vec<gio::AppInfo>, bool) {
    let own = format!("{}.desktop", crate::APP_ID);
    let mut lists = kinds.iter().map(|k| gio::AppInfo::recommended_for_type(k));
    let mut programs = lists.next().unwrap_or_default();
    programs.retain(|p| p.id().is_none_or(|id| id != own));
    for list in lists {
        programs.retain(|p| list.iter().any(|other| other.id() == p.id()));
    }
    let mut usual = kinds.iter().map(|k| gio::AppInfo::default_for_type(k, false).and_then(|p| p.id()));
    let first = usual.next().flatten().filter(|id| usual.all(|other| other.as_ref() == Some(id)));
    let at = programs.iter().position(|p| first.is_some() && p.id() == first);
    if let Some(at) = at {
        programs[..=at].rotate_right(1);
    }
    programs.truncate(PROGRAMS);
    (programs, at.is_some())
}

impl App {
    /// Whether other programs can get the files of this panel.
    pub fn can_open_with(&self) -> bool {
        let path = self.panel(self.active()).path();
        let is_there = if place::of(&path).is_some() { archives::of(&path).is_some() } else { is_near(&path) };
        is_there && !self.list().selected().is_empty()
    }

    pub fn open_with_menu(self: &Rc<Self>) -> Entry {
        let title = t("Open With");
        if !self.can_open_with() {
            return Entry::Choice(Choice { symbol: "openWith", can: false, ..Choice::new(title, || false, || {}) });
        }
        let app = self.clone();
        Entry::Late("openWith", title.into(), t("Looking for programs…"), Box::new(move || Box::pin(app.programs())))
    }

    async fn programs(self: Rc<Self>) -> Vec<Entry> {
        let (folder, chosen) = (self.list().folder(), self.list().selected());
        let paths: Vec<_> = chosen.iter().map(|i| folder.path_of(&folder.items[*i as usize])).collect();
        // The second time the system knows everything and answers at once
        let kinds = background(move || {
            let kinds = kinds_of(&paths);
            programs_for(&kinds);
            kinds
        })
        .await;
        let (programs, has_usual) = if kinds.len() > KINDS { Default::default() } else { programs_for(&kinds) };
        let mut list = Vec::new();
        for (n, program) in programs.into_iter().enumerate() {
            let name = program.display_name();
            let title = if n == 0 && has_usual { format!("{name} {}", t("(default)")) } else { name.into() };
            let (app, icon, folder, chosen) = (self.clone(), program.icon(), folder.clone(), chosen.clone());
            let run = move || app.open_in(Some(program.clone()), &folder, &chosen);
            list.push(Entry::Choice(Choice { icon, ..Choice::new(title, || false, run) }));
        }
        list.push(Entry::Line);
        let (app, can) = (self.clone(), chosen.len() == 1);
        list.push(Entry::Choice(Choice { can, ..Choice::new(t("Other Program…"), || false, move || app.open_in(None, &folder, &chosen)) }));
        list
    }

    /// Without a program the system asks for one.
    fn open_in(self: &Rc<Self>, program: Option<gio::AppInfo>, folder: &SharedFolder, chosen: &[u32]) {
        let (app, folder, chosen) = (self.clone(), folder.clone(), chosen.to_vec());
        spawn(async move {
            let mut files = Vec::new();
            for n in chosen {
                let Some(path) = app.local_file(&folder, n, true).await else { return };
                files.push(gio::File::for_path(path));
            }
            let done = match program {
                Some(program) => {
                    let addresses: Vec<_> = files.iter().map(|f| f.uri()).collect();
                    let addresses: Vec<&str> = addresses.iter().map(|a| a.as_str()).collect();
                    let context = gtk::prelude::WidgetExt::display(&app.window).app_launch_context();
                    program.launch_uris_future(&addresses, Some(&context)).await
                }
                None => {
                    let launcher = gtk::FileLauncher::new(files.first());
                    launcher.set_always_ask(true);
                    launcher.launch_future(Some(&app.window)).await
                }
            };
            if let Err(e) = done
                && !e.matches(gtk::DialogError::Dismissed)
                && !e.matches(gtk::DialogError::Cancelled)
            {
                app.toast(e.message());
            }
        });
    }

    /// The window of the system for the selected files, or for the folder when there are none.
    pub fn show_properties(self: &Rc<Self>) {
        let (folder, chosen) = (self.list().folder(), self.list().selected());
        let mut paths: Vec<_> = chosen.iter().map(|i| folder.path_of(&folder.items[*i as usize])).collect();
        if paths.is_empty() {
            paths.push(folder.path.clone());
        }
        let app = self.clone();
        spawn(async move {
            if !ask_files("ShowItemProperties", &paths).await {
                app.show_details(app.window.upcast_ref(), &paths[0]).await;
            }
        });
    }

    /// The file manager of the system, with the file marked in it.
    pub fn reveal(self: &Rc<Self>) {
        let folder = self.list().folder();
        let item = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_parent);
        self.reveal_path(&item.map_or_else(|| folder.path.clone(), |i| folder.path_of(i)));
    }

    pub fn reveal_path(self: &Rc<Self>, path: &Path) {
        let (app, path) = (self.clone(), path.to_path_buf());
        spawn(async move {
            if !ask_files("ShowItems", std::slice::from_ref(&path)).await {
                app.open_file(path.parent().unwrap_or(&path));
            }
        });
    }
}

/// Asks the file manager of the system to show something. False when it does not answer.
async fn ask_files(method: &str, paths: &[PathBuf]) -> bool {
    const NAME: &str = "org.freedesktop.FileManager1";
    let Ok(bus) = gio::bus_get_future(gio::BusType::Session).await else { return false };
    let what = (super::actions::addresses(paths), String::new()).to_variant();
    bus.call_future(Some(NAME), "/org/freedesktop/FileManager1", NAME, method, Some(&what), None::<&glib::VariantTy>, gio::DBusCallFlags::NONE, 5000).await.is_ok()
}
