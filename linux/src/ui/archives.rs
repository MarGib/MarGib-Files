//! Archives in a panel: going inside, asking for passwords, the menu of the badge, and unpacking.

use super::badge::Badge;
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{background, spawn};
use super::tools::list_of_problems;
use super::{App, dialogs, label};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::archives::place::{self as archives, About, ArchivePlace};
use margib_core::archives::{is_archive, is_archive_name, opens_as_folder, stem};
use margib_core::disks::is_near;
use margib_core::folder::SharedFolder;
use margib_core::names::{display_name, exists, free_path, readable, size_text};
use margib_core::place;
use margib_core::text::{LANGUAGES, t, tf};
use margib_core::transfer::{Job, Source};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::{Arc, mpsc};

/// An archive in an archive is copied out before it is opened, and a larger one only after a question
const LARGE: i64 = 500 << 20;

/// Asks for a password from the thread that reads the archive, which waits for the answer.
pub fn start() {
    archives::set_asker(|name, was_wrong| {
        let (sender, receiver) = mpsc::channel();
        let name = name.to_string();
        glib::MainContext::default().invoke(move || {
            spawn(async move {
                let Some(app) = App::running() else { return };
                let _ = sender.send(app.ask_archive_password(&name, was_wrong).await);
            });
        });
        receiver.recv().ok().flatten()
    });
}

impl App {
    async fn ask_archive_password(self: &Rc<Self>, name: &str, was_wrong: bool) -> Option<String> {
        let parent = self.window.application().and_then(|a| a.active_window()).unwrap_or_else(|| self.window.clone().upcast());
        let name = name.rsplit('/').next().unwrap_or(name);
        let problem = if was_wrong { t("This password does not fit. Try again.") } else { "" };
        let title = tf("“{0}” is protected with a password", &[&name]);
        dialogs::password(&parent, &title, t("The program remembers it only while the archive is open."), t("Open"), false, problem).await
    }

    /// The archive that a panel shows.
    pub fn archive_of(&self, side: usize) -> Option<Arc<ArchivePlace>> {
        archives::of(&self.panel(side).path())
    }

    /// Goes into the archive in this row. False when it is something else. Documents and programs that are archives
    /// inside are opened only when `any` is set.
    pub async fn enter_archive(self: &Rc<Self>, side: usize, folder: &SharedFolder, n: u32, any: bool) -> bool {
        let (path, size) = (folder.path_of(&folder.items[n as usize]), folder.items[n as usize].size());
        let name = path.file_name().unwrap_or_default().to_os_string();
        let before = self.panel(side).path();
        if place::of(&path).is_some() {
            // A phone gives its files in another way
            if self.phones.place(&path).is_some() || !(any || is_archive_name(&name)) {
                return false;
            }
            if let Err(e) = archives::check_depth(&path) {
                dialogs::info(&self.window, &display_name(&path), &e.to_string());
                return true;
            }
            if size > LARGE {
                let question = tf("This archive has {0} and is copied to a temporary place before it opens.", &[&size_text(size)]);
                if !dialogs::confirm(&self.window, &display_name(&path), &question, t("Open"), false).await {
                    return true;
                }
            }
        } else {
            if self.reach(&path, false).await.is_err() {
                return false;
            }
            let own = path.clone();
            // A server is asked only about what looks like an archive
            let look = move || if any { opens_as_folder(&own) || is_archive(&own) } else { (is_near(&own) || is_archive_name(&name)) && opens_as_folder(&own) };
            if !background(look).await {
                return false;
            }
        }
        if self.panel(side).path() == before {
            self.navigate(side, &archives::path_into(&path));
        }
        true
    }

    /// Also for documents and programs that are archives inside.
    pub fn open_archive(self: &Rc<Self>) {
        let (app, side, folder) = (self.clone(), self.active(), self.list().folder());
        let Some(n) = self.list().current().filter(|i| !folder.items[*i as usize].is_folder) else { return self.toast(t("Select one file.")) };
        spawn(async move {
            if !app.enter_archive(side, &folder, n, true).await {
                app.toast(t("This is not an archive that can be opened here."));
            }
        });
    }

    /// For what does not open here, or not as wanted.
    pub fn open_outside(self: &Rc<Self>) {
        let folder = self.list().folder();
        let Some(n) = self.list().current().filter(|i| !folder.items[*i as usize].is_folder) else { return self.toast(t("Select one file.")) };
        let app = self.clone();
        spawn(async move {
            if let Some(path) = app.local_file(&folder, n, true).await {
                app.open_file(&path);
            }
        });
    }

    /// Lists, passwords and copies go when no tab shows the archive any more.
    pub fn forget_archives(&self) {
        if self.queue.is_working() || self.has_works() {
            return;
        }
        let shown: Vec<PathBuf> = [0, 1].into_iter().flat_map(|side| self.panel(side).tab_paths()).collect();
        archives::forget_unused(&shown).iter().for_each(|key| self.known.borrow_mut().forget(Path::new(key)));
    }

    // ── The badge and its menu ──

    pub fn archive_badge(&self, side: usize) -> Option<Badge> {
        let about = self.archive_of(side)?.about()?;
        Some(Badge { branch: about.format, archive: Some((about.files, about.is_encrypted)), ..Badge::default() })
    }

    pub fn show_archive_menu(self: &Rc<Self>, side: usize, at: gdk::Rectangle) {
        let Some((archive, about)) = self.archive_of(side).and_then(|a| Some((a.clone(), a.about()?))) else { return };
        let beside = self.panel(1 - side).path();
        let beside = beside.is_absolute().then_some(beside);
        let mut list = vec![Entry::Head(self.archive_head(&archive, &about, beside))];
        let choice = |symbol, title: &str, run: Box<dyn Fn(&Rc<App>, &Arc<ArchivePlace>)>| {
            let (app, archive) = (self.clone(), archive.clone());
            Entry::Choice(Choice { symbol, ..Choice::new(title, || false, move || run(&app, &archive)) })
        };
        if let Some(folder) = archive.path.parent().filter(|f| f.is_absolute()).map(Path::to_path_buf) {
            list.push(choice("newFolder", t("Unpack to a New Folder Here"), Box::new(move |app, a| app.unpack_whole(a, folder.clone()))));
        }
        list.push(choice("openSelected", t("Unpack to…"), Box::new(|app, a| app.unpack_elsewhere(a))));
        list.push(Entry::Line);
        list.push(choice("shield", t("Check Whether the Archive Is Whole"), Box::new(|app, a| app.test_archive(a))));
        list.extend(super::commands::find("comparePanels").map(|c| Entry::Renamed(c, "Compare with the Other Panel")));
        if about.has_old_names {
            let one = |(code, name): (&'static str, &'static str)| {
                let (app, archive, language) = (self.clone(), archive.clone(), about.language);
                Entry::Choice(Choice::new(name, move || language == Some(code), move || app.read_archive_names_as(side, &archive, code)))
            };
            list.push(Entry::Group("language", t("Letters in Names").into(), LANGUAGES.iter().copied().map(one).collect()));
        }
        list.push(Entry::Line);
        let outside = |app: &Rc<App>, a: &Arc<ArchivePlace>| {
            let (app, path) = (app.clone(), a.path.clone());
            spawn(async move {
                if let Some(path) = app.one_local_file(&path).await {
                    app.open_file(&path);
                }
            });
        };
        list.push(choice("share", t("Open in Another Program"), Box::new(outside)));
        menu::popup(self, &self.panel(side).path_bar, Some((f64::from(at.x()), f64::from(at.y() + at.height()))), list);
    }

    fn archive_head(self: &Rc<Self>, archive: &Arc<ArchivePlace>, about: &About, beside: Option<PathBuf>) -> gtk::Widget {
        let head = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["repohead"]).build();
        let title = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        title.append(&Icon::new("pack", 16));
        let name = label(&display_name(&archive.path), "repotitle");
        name.set_max_width_chars(34);
        name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        title.append(&name);
        title.append(&label(&size_text(about.packed), "small"));
        head.append(&title);
        let counts = [tf("files: {0}", &[&about.files]), tf("folders: {0}", &[&about.folders]), tf("{0} after unpacking", &[&size_text(about.unpacked)])];
        head.append(&label(&counts.join(" • "), "small"));
        let limits = [about.is_encrypted.then(|| t("Protected with a password")), Some(t("Read only"))];
        head.append(&label(&limits.into_iter().flatten().collect::<Vec<_>>().join(" • "), "small"));
        if let Some(target) = beside {
            let words = target.components().rev().take(2).filter(|c| matches!(c, std::path::Component::Normal(_))).map(|c| c.as_os_str().to_string_lossy()).collect::<Vec<_>>();
            let words = if words.is_empty() { "/".into() } else { words.into_iter().rev().collect::<Vec<_>>().join(" › ") };
            let line = gtk::Box::builder().spacing(8).halign(gtk::Align::Center).build();
            line.append(&Icon::new("unpack", 15));
            let text = gtk::Label::builder().label(tf("Unpack to {0}", &[&words])).ellipsize(gtk::pango::EllipsizeMode::Middle).max_width_chars(44).build();
            line.append(&text);
            let main = gtk::Button::builder().child(&line).css_classes(["primary"]).margin_top(6).build();
            super::set_name(&main, &text.text());
            let (app, archive) = (self.clone(), archive.clone());
            main.connect_clicked(move |b| {
                if let Some(menu) = b.ancestor(gtk::Popover::static_type()).and_downcast::<gtk::Popover>() {
                    menu.popdown();
                }
                app.unpack_whole(&archive, target.clone());
            });
            head.append(&main);
        }
        head.upcast()
    }

    fn read_archive_names_as(self: &Rc<Self>, side: usize, archive: &Arc<ArchivePlace>, language: &'static str) {
        archive.read_names_as(language);
        // Folders have other names now
        let top = archives::path_into(&archive.path);
        self.known.borrow_mut().forget(&top);
        if self.panel(side).path() == top { self.reload(side) } else { self.navigate(side, &top) }
    }

    fn test_archive(self: &Rc<Self>, archive: &Arc<ArchivePlace>) {
        let (app, archive) = (self.clone(), archive.clone());
        spawn(async move {
            let name = display_name(&archive.path);
            let look = move |cancel: &margib_core::Cancel| Ok((archive.test(cancel)?, archive.open(cancel)?));
            let Some((damaged, about)) = app.work(&name, t("Checking…"), look).await else { return };
            let text = match damaged.len() {
                0 if about.has_sums => tf("The archive is whole. Files: {0}", &[&about.files]),
                0 => tf("Everything can be read, but the archive has no sums that would prove its contents. Files: {0}", &[&about.files]),
                count => format!("{}\n\n{}", tf("Damaged files: {0}", &[&count]), list_of_problems(&damaged)),
            };
            dialogs::info(&app.window, &name, &text);
        });
    }

    // ── Unpacking ──

    /// The archives that are selected, or the one that the panel shows.
    pub fn unpack(self: &Rc<Self>) {
        let (own, beside) = (self.panel(self.active()).path(), self.panel(1 - self.active()).path());
        let folder = self.list().folder();
        let files = self.list().selected().into_iter().map(|i| &folder.items[i as usize]).filter(|i| !i.is_folder).map(|i| folder.path_of(i));
        let mut wanted: Vec<PathBuf> = files.filter(|p| own.is_absolute() || is_archive_name(p.file_name().unwrap_or_default())).collect();
        if wanted.is_empty() {
            wanted.extend(self.archive_of(self.active()).map(|a| a.path.clone()));
        }
        if wanted.is_empty() {
            return self.toast(t("Select one file."));
        }
        // The other panel may show something that cannot be written to
        let target = [beside, own, archives::on_disk(&wanted[0]).parent().unwrap_or(Path::new("/")).into()].into_iter().find(|p| p.is_absolute());
        let (Some(target), app) = (target, self.clone()) else { return };
        spawn(async move {
            for path in wanted {
                let own = path.clone();
                if path.is_absolute() && !background(move || is_archive(&own) || opens_as_folder(&own)).await {
                    dialogs::info(&app.window, &display_name(&path), t("This is not an archive that can be opened here."));
                    continue;
                }
                match archives::of(&archives::path_into(&path)) {
                    Some(archive) => app.unpack_to(&archive, target.clone()).await,
                    None => app.toast(&archives::check_depth(&path).err().map(|e| e.to_string()).unwrap_or_default()),
                }
            }
            app.forget_archives();
        });
    }

    fn unpack_whole(self: &Rc<Self>, archive: &Arc<ArchivePlace>, target: PathBuf) {
        let (app, archive) = (self.clone(), archive.clone());
        spawn(async move { app.unpack_to(&archive, target).await });
    }

    fn unpack_elsewhere(self: &Rc<Self>, archive: &Arc<ArchivePlace>) {
        let (app, archive) = (self.clone(), archive.clone());
        spawn(async move {
            let dialog = gtk::FileDialog::builder().title(t("Unpack to…").trim_end_matches('…')).build();
            let near = archives::on_disk(&archive.path).parent().map(gio::File::for_path);
            dialog.set_initial_folder(near.as_ref());
            if let Some(target) = dialog.select_folder_future(Some(&app.window)).await.ok().and_then(|f| f.path()) {
                app.unpack_to(&archive, target).await;
            }
        });
    }

    /// Everything goes to a folder of its own: the one in the archive, or a new one with the name of the archive.
    async fn unpack_to(self: &Rc<Self>, archive: &Arc<ArchivePlace>, target: PathBuf) {
        let name = display_name(&archive.path);
        let about = match archive.about() {
            Some(about) => about,
            None => {
                let own = archive.clone();
                let Some(about) = self.work(&name, t("Reading…"), move |cancel| own.open(cancel)).await else { return };
                about
            }
        };
        let top = archives::path_into(&archive.path);
        let (from, folder) = match &about.single_folder {
            Some(only) => (top.join(only), target.join(only)),
            None => (top, target.join(stem(&archive.path))),
        };
        if !self.is_wanted(archive, vec![from.clone()]).await {
            return;
        }
        let to = background(move || free_path(folder)).await;
        let (source, place) = (Source { from, to: to.clone() }, archive.clone());
        self.carry(self.window.upcast_ref(), false, move |ask| Job::from_place(place, vec![source], &target, Some(ask))).await;
        if background({
            let to = to.clone();
            move || exists(&to)
        })
        .await
        {
            self.toast(&tf("Unpacked to: {0}", &[&readable(&to)]));
        }
    }

    /// Asks before a small archive fills the disk.
    pub async fn is_wanted(self: &Rc<Self>, archive: &Arc<ArchivePlace>, paths: Vec<PathBuf>) -> bool {
        let own = archive.clone();
        if !background(move || own.is_suspicious(&paths, &margib_core::Cancel::default())).await {
            return true;
        }
        let Some(about) = archive.about() else { return true };
        let text = tf(
            "{0} would become {1}. Such an archive can be made to fill the disk. Unpack it only if you know where it comes from.",
            &[&size_text(about.packed), &size_text(about.unpacked)],
        );
        dialogs::confirm_unlikely(&self.window, &display_name(&archive.path), &text, t("Unpack")).await
    }
}
