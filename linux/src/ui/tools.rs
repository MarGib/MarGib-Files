//! Tools that work on the contents of files: ZIP archives and checksums.

use super::dialogs::{self, Answer};
use super::panel::Cursor;
use super::style::{background, spawn};
use super::table::{Table, column, number};
use super::{App, label};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::archive::{self, Archive, Unpacked};
use margib_core::history::{self, Step};
use margib_core::names::{display_name, exists, free_path, size_text};
use margib_core::text::{t, tf};
use margib_core::{Cancel, Error, Result, checksums};
use std::cell::RefCell;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

/// The most problems that are listed in a window
const SHOWN: usize = 12;

/// A name above a field, as in all windows of tools.
pub fn field(title: &str, entry: &gtk::Entry) -> gtk::Box {
    let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).hexpand(true).build();
    column.append(&label(title, "small"));
    entry.add_css_class("field");
    column.append(entry);
    entry.update_property(&[gtk::accessible::Property::Label(title)]);
    column
}

/// A note on the left and buttons on the right, at the bottom of a window.
pub fn bottom(note: &gtk::Label, buttons: &[&gtk::Button]) -> gtk::Box {
    let line = gtk::Box::builder().spacing(8).build();
    note.set_hexpand(true);
    note.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
    line.append(note);
    buttons.iter().for_each(|b| line.append(*b));
    line
}

pub fn button(title: &str, class: &str, run: impl Fn() + 'static) -> gtk::Button {
    let button = gtk::Button::builder().label(title).css_classes([class]).build();
    button.connect_clicked(move |_| run());
    button
}

pub fn close_button(window: &gtk::Window) -> gtk::Button {
    leave_button(window, "Close")
}

/// Where leaving means that nothing will be changed.
pub fn cancel_button(window: &gtk::Window) -> gtk::Button {
    leave_button(window, "Cancel")
}

fn leave_button(window: &gtk::Window, title: &'static str) -> gtk::Button {
    let own = window.downgrade();
    button(t(title), "button", move || {
        if let Some(window) = own.upgrade() {
            window.close();
        }
    })
}

/// A window for a table: it can be made larger and fits on a small screen.
pub fn wide_frame(app: &App, title: &str, width: i32, height: i32) -> (gtk::Window, gtk::Box) {
    let screen = app.screen();
    let (window, content) = dialogs::frame(&app.window, title, width.min(screen.width() - 60));
    window.set_default_height(height.min(screen.height() - 90));
    window.set_resizable(true);
    window.set_size_request(480, 320);
    window.set_destroy_with_parent(true);
    (window, content)
}

fn remember(archive: &str, made: HashSet<PathBuf>) {
    history::record(format!("{}: {archive}", t("Unpack")), made.into_iter().map(|to| Step::Made { to, bin: None }).collect());
}

pub fn list_of_problems(list: &[String]) -> String {
    let mut text = list.iter().take(SHOWN).cloned().collect::<Vec<_>>().join("\n");
    if list.len() > SHOWN {
        text += &format!("\n{}", tf("+ {0} more", &[&(list.len() - SHOWN)]));
    }
    text
}

impl App {
    /// Runs a longer operation in the background, with a note as long as it takes. Esc cancels it.
    pub async fn work<T: Send + 'static>(self: &Rc<Self>, title: &str, note: &str, run: impl FnOnce(&Cancel) -> Result<T> + Send + 'static) -> Option<T> {
        let cancel = Cancel::default();
        let number = self.show_note(&tf("{0}   Esc cancels", &[&note]));
        self.works.borrow_mut().push((number, cancel.clone()));
        let (app, plain, own) = (Rc::downgrade(self), note.trim_end_matches('…').to_string(), cancel.clone());
        glib::timeout_add_local(Duration::from_millis(250), move || {
            let Some(app) = app.upgrade().filter(|a| a.works.borrow().iter().any(|w| w.0 == number)) else { return glib::ControlFlow::Break };
            if let Some(percent) = own.percent() {
                app.change_note(number, &tf("{0}   Esc cancels", &[&format!("{plain}: {percent} %")]));
            }
            glib::ControlFlow::Continue
        });
        let result = gio::spawn_blocking(move || run(&cancel)).await;
        self.works.borrow_mut().retain(|w| w.0 != number);
        self.hide_note(number);
        match result {
            Ok(Ok(done)) => return Some(done),
            Ok(Err(Error::Cancelled)) => self.toast(t("Cancelled")),
            Ok(Err(e)) => dialogs::info(&self.window, title, &e.to_string()),
            Err(_) => dialogs::info(&self.window, title, "…"),
        }
        None
    }

    pub fn has_works(&self) -> bool {
        !self.works.borrow().is_empty()
    }

    pub fn cancel_works(&self) -> bool {
        let works = self.works.borrow();
        works.iter().for_each(|w| w.1.cancel());
        !works.is_empty()
    }

    /// The file under the cursor, when it is a file.
    pub fn one_file(self: &Rc<Self>) -> Option<PathBuf> {
        let folder = self.list().folder();
        let item = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_folder);
        if item.is_none() {
            self.toast(t("Select one file."));
        }
        item.map(|i| folder.path_of(i))
    }

    // ── ZIP ──

    pub fn pack(self: &Rc<Self>) {
        let paths = self.selected_paths();
        let Some(first) = paths.first() else { return };
        let app = self.clone();
        let side = self.active();
        let folder = self.list().folder();
        let is_file = self.list().selected().first().is_some_and(|i| !folder.items[*i as usize].is_folder);
        let stem = match &paths[..] {
            [_] if is_file => archive::stem(first).to_string_lossy().into_owned(),
            [_] => display_name(first),
            _ => display_name(&self.panel(side).path()).replace('/', "ZIP"),
        };
        let folder = archive::common_folder(&paths);
        spawn(async move {
            let title = t("Pack to ZIP");
            let check = |name: &str| margib_core::names::name_problem(name).map(str::to_string);
            let Some(mut name) = dialogs::ask(&app.window, title, t("Name:"), &format!("{stem}.zip"), t("Pack"), stem.chars().count() as i32, check).await else { return };
            if !name.to_lowercase().ends_with(".zip") {
                name += ".zip";
            }
            let place = folder.join(name);
            let target = background(move || free_path(place)).await;
            let place = target.clone();
            let Some(skipped) = app.work(title, t("Packing…"), move |cancel| archive::pack(&paths, &place, cancel)).await else { return };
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

    pub fn unpack(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let place = self.panel(1 - self.active()).path().join(archive::stem(&path));
        let app = self.clone();
        spawn(async move {
            let target = background(move || free_path(place)).await;
            let title = t("Unpack");
            let folder = target.clone();
            let name = display_name(&path);
            let done = app.work(title, t("Unpacking…"), move |cancel| Archive::open(&path)?.unpack(&folder, None, cancel)).await;
            app.refresh_both(app.active(), Cursor::default()).await;
            let Some(Unpacked { made, skipped }) = done else { return };
            remember(&name, made);
            app.toast(&tf("Unpacked to: {0}", &[&target.display()]));
            if !skipped.is_empty() {
                dialogs::info(&app.window, title, &list_of_problems(&skipped));
            }
        });
    }

    pub fn browse_archive(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let app = self.clone();
        let target = self.panel(1 - self.active()).path();
        spawn(async move {
            let from = path.clone();
            let Some(entries) = app.work(&display_name(&path), t("Reading…"), move |_| Ok(Archive::open(&from)?.entries())).await else { return };
            app.show_archive(&path, &target, entries.into_iter().filter(|e| !e.is_folder).collect());
        });
    }

    fn show_archive(self: &Rc<Self>, path: &Path, target: &Path, entries: Vec<archive::Entry>) {
        let (window, content) = wide_frame(self, &display_name(path), 780, 540);
        let table = Table::new(&display_name(path), &[column(t("Name"), 0), number(t("Size"), 100), number(t("Packed"), 110)], true);
        table.set(entries.iter().map(|e| vec![e.name.clone(), size_text(e.size), size_text(e.packed)]));
        content.append(&table.root);
        let note = label(&tf("Entries: {0}. Target: {1}", &[&entries.len(), &target.display()]), "small");
        let indexes: Vec<usize> = entries.iter().map(|e| e.index).collect();
        let cancel = Cancel::default();
        let unpack = {
            let (app, note, table, path, target, cancel) = (self.clone(), note.clone(), table.clone(), path.to_path_buf(), target.to_path_buf(), cancel.clone());
            let window = window.downgrade();
            Rc::new(move |all: bool| {
                let only: Option<HashSet<usize>> = (!all).then(|| table.selected().into_iter().map(|row| indexes[row]).collect());
                if only.as_ref().is_some_and(HashSet::is_empty) {
                    return note.set_text(t("Select a file or folder first."));
                }
                let target = target.clone();
                let name = display_name(&path);
                let (app, note, path, cancel, window) = (app.clone(), note.clone(), path.clone(), cancel.clone(), window.clone());
                let Some(window) = window.upgrade() else { return };
                note.set_text(t("Unpacking…"));
                window.child().iter().for_each(|c| c.set_sensitive(false));
                spawn(async move {
                    let folder = if all {
                        let place = target.join(archive::stem(&path));
                        background(move || free_path(place)).await
                    } else {
                        target
                    };
                    let place = folder.clone();
                    let done = gio::spawn_blocking(move || Archive::open(&path)?.unpack(&place, only.as_ref(), &cancel)).await;
                    window.child().iter().for_each(|c| c.set_sensitive(true));
                    match done {
                        Ok(Ok(Unpacked { made, skipped })) => {
                            remember(&name, made);
                            note.set_text(&tf("Unpacked to: {0}", &[&folder.display()]));
                            if !skipped.is_empty() {
                                dialogs::info(&window, t("Unpack"), &list_of_problems(&skipped));
                            }
                        }
                        Ok(Err(Error::Cancelled)) | Err(_) => {}
                        Ok(Err(e)) => {
                            note.set_text(t("Unpacking failed."));
                            dialogs::info(&window, t("Unpack"), &e.to_string());
                        }
                    }
                    app.refresh_both(app.active(), Cursor::default()).await;
                });
            })
        };
        let (some, all) = (unpack.clone(), unpack);
        let main = button(t("Unpack all"), "primary", move || all(true));
        content.append(&bottom(&note, &[&close_button(&window), &button(t("Unpack selected"), "button", move || some(false)), &main]));
        window.connect_close_request(move |_| {
            cancel.cancel();
            glib::Propagation::Proceed
        });
        window.present();
        table.focus();
    }

    // ── Checksums ──

    pub fn show_checksums(self: &Rc<Self>) {
        let folder = self.list().folder();
        let selected = self.list().selected();
        if selected.len() > 1 {
            let files: Vec<_> = selected.iter().map(|i| &folder.items[*i as usize]).filter(|i| !i.is_folder).map(|i| folder.path_of(i)).collect();
            return if files.is_empty() { self.toast(t("Select one file.")) } else { self.show_many_checksums(files) };
        }
        let Some(path) = self.one_file() else { return };
        let app = self.clone();
        spawn(async move {
            let file = path.clone();
            let Some((sha, md5)) = app.work(t("Checksums"), t("Calculating…"), move |cancel| checksums::both(&file, cancel)).await else { return };
            let (window, content) = dialogs::frame(&app.window, &format!("{} — {}", t("Checksums"), display_name(&path)), 660);
            for (title, sum) in [("SHA-256", &sha), ("MD5", &md5)] {
                let entry = gtk::Entry::builder().text(sum).editable(false).css_classes(["mono"]).build();
                content.append(&field(title, &entry));
            }
            let expected = gtk::Entry::builder().css_classes(["mono"]).build();
            content.append(&field(t("Paste a checksum to compare:"), &expected));
            let verdict = label("", "good");
            content.append(&verdict);
            let own = sha.clone();
            expected.connect_changed(move |entry| {
                let typed = entry.text().trim().to_ascii_lowercase();
                let same = typed == own || typed == md5;
                verdict.set_css_classes(&[if same { "good" } else { "problem" }]);
                verdict.set_text(if typed.is_empty() { "" } else { t(if same { "The checksums match." } else { "The checksums differ." }) });
            });
            let (answer, _) = Answer::<()>::new(&window);
            let made = dialogs::buttons(&content, &answer, &[(t("Close"), "primary", None)]);
            let clipboard = window.clipboard();
            let copy = button(&format!("{} SHA-256", t("Copy")), "button", move || clipboard.set_text(&sha));
            if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
                line.prepend(&copy);
            }
            window.present();
            expected.grab_focus();
        });
    }

    /// A row for each file. A pasted checksum finds the file that it belongs to.
    fn show_many_checksums(self: &Rc<Self>, files: Vec<PathBuf>) {
        let app = self.clone();
        spawn(async move {
            let names: Vec<_> = files.iter().map(|f| display_name(f)).collect();
            let Some(sums) = app.work(t("Checksums"), t("Calculating…"), move |cancel| checksums::of_files(&files, cancel)).await else { return };
            let (window, content) = wide_frame(&app, t("Checksums"), 1080, 480);
            let table = Table::new(t("Checksums"), &[column(t("Name"), 0), column("SHA-256", 520), column("MD5", 270)], true);
            table.root.add_css_class("sums");
            table.set(names.iter().zip(&sums).map(|(name, sums)| match sums {
                Ok((sha, md5)) => vec![name.clone(), sha.clone(), md5.clone()],
                Err(e) => vec![name.clone(), e.to_string()],
            }));
            content.append(&table.root);
            let expected = gtk::Entry::builder().css_classes(["mono"]).build();
            content.append(&field(t("Paste a checksum to compare:"), &expected));
            let verdict = label("", "good");
            let sums: Vec<_> = names.into_iter().zip(sums).filter_map(|(name, sums)| sums.ok().map(|s| (name, s))).collect();
            let list: String = sums.iter().map(|(name, (sha, _))| format!("{sha}  {name}\n")).collect();
            let (clipboard, own) = (window.clipboard(), verdict.clone());
            expected.connect_changed(move |entry| {
                let typed = entry.text().trim().to_ascii_lowercase();
                let found = sums.iter().position(|(_, (sha, md5))| typed == *sha || typed == *md5);
                own.set_css_classes(&[if found.is_some() { "good" } else { "problem" }]);
                own.set_text(&match found {
                    _ if typed.is_empty() => String::new(),
                    Some(n) => format!("{} {}", t("The checksums match."), sums[n].0),
                    None => t("The checksums differ.").into(),
                });
            });
            let copy = button(&format!("{} SHA-256", t("Copy")), "button", move || clipboard.set_text(&list));
            content.append(&bottom(&verdict, &[&copy, &close_button(&window)]));
            window.present();
            expected.grab_focus();
        });
    }

    pub fn create_sum_list(self: &Rc<Self>) {
        let app = self.clone();
        let side = self.active();
        let folder = self.panel(side).path();
        let list = folder.join("checksums.sha256");
        spawn(async move {
            let title = t("Checksums");
            let own = list.clone();
            if background(move || exists(&own)).await && !dialogs::confirm(&app.window, title, &tf("“{0}” already exists.", &[&display_name(&list)]), t("Replace"), false).await
            {
                return;
            }
            let file = list.clone();
            let Some(count) = app.work(title, t("Calculating…"), move |cancel| checksums::create_list(&folder, &file, cancel)).await else { return };
            app.refresh_both(side, Cursor { name: list.file_name().map(|n| n.to_os_string()), row: None }).await;
            app.toast(&tf("{0}: all files of this folder, {1}", &[&display_name(&list), &count]));
        });
    }

    pub fn verify_sum_list(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let app = self.clone();
        spawn(async move {
            let Some(v) = app.work(t("Checksums"), t("Checking…"), move |cancel| checksums::verify_list(&path, cancel)).await else { return };
            let is_good = v.changed.is_empty() && v.missing.is_empty();
            let mut text = tf("Correct: {0}\nChanged: {1}\nMissing: {2}", &[&v.correct, &v.changed.len(), &v.missing.len()]);
            if !is_good {
                let names: Vec<_> = v.changed.into_iter().chain(v.missing).collect();
                text += &format!("\n\n{}", list_of_problems(&names));
            }
            dialogs::info(&app.window, t(if is_good { "All files are intact." } else { "Some files differ." }), &text);
        });
    }
}

pub type Works = RefCell<Vec<(u32, Cancel)>>;
