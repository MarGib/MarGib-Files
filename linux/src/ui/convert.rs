//! Tools that make other files out of a file: encryption, parts, lists. Also what a file tells about itself.

use super::dialogs;
use super::panel::Cursor;
use super::style::{background, spawn};
use super::table::{Table, column};
use super::tools::{bottom, button, close_button, field, wide_frame};
use super::{App, label};
use gtk::prelude::*;
use margib_core::names::{display_name, exists, free_path, name_problem};
use margib_core::text::{t, tf};
use margib_core::{Cancel, Result, crypt, export, metadata, parts, store};
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::rc::Rc;

impl App {
    /// Makes one new file in the background, then shows it in the list and says so.
    async fn make(
        self: &Rc<Self>,
        title: &str,
        note: &str,
        target: PathBuf,
        run: impl FnOnce(&Path, &Cancel) -> Result<usize> + Send + 'static,
        done: impl Fn(&str, usize) -> String,
    ) {
        let place = target.clone();
        let Some(count) = self.work(title, note, move |cancel| run(&place, cancel)).await else { return };
        let side = self.active();
        let is_here = target.parent() == Some(&self.panel(side).path());
        self.refresh_both(side, Cursor { name: target.file_name().filter(|_| is_here).map(|n| n.to_os_string()), row: None }).await;
        self.toast(&done(&display_name(&target), count));
    }

    /// Where the results of splitting and joining go: the folder of the other panel.
    fn result_folder(&self) -> PathBuf {
        self.panel(1 - self.active()).path()
    }

    // ── Encryption ──

    pub fn encrypt(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let app = self.clone();
        spawn(async move {
            let title = t("Encrypt with AES-256");
            let Some(password) = dialogs::password(&app.window, title, t("Password. There is no way to recover it."), t("Encrypt"), true).await else { return };
            let mut name = path.file_name().unwrap_or_default().to_os_string();
            name.push(crypt::EXTENSION);
            let place = path.with_file_name(name);
            let target = background(move || free_path(place)).await;
            let run = move |to: &Path, cancel: &Cancel| crypt::encrypt(&path, to, &password, cancel).map(|()| 1);
            app.make(title, t("Encrypting…"), target, run, |name, _| tf("Encrypted: {0}. The original stays.", &[&name])).await;
        });
    }

    pub fn decrypt(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let name = display_name(&path);
        let Some(plain) = crypt::plain_name(&name) else { return self.toast(t("Select an .mgenc file.")) };
        let place = path.with_file_name(plain);
        let app = self.clone();
        spawn(async move {
            let target = background(move || free_path(place)).await;
            let title = t("Decrypt");
            let Some(password) = dialogs::password(&app.window, title, t("Password:"), title, false).await else { return };
            let run = move |to: &Path, cancel: &Cancel| crypt::decrypt(&path, to, &password, cancel).map(|()| 1);
            app.make(title, t("Decrypting…"), target, run, |name, _| tf("Decrypted: {0}", &[&name])).await;
        });
    }

    // ── Parts ──

    pub fn split_file(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let folder = self.result_folder();
        let app = self.clone();
        spawn(async move {
            let own = path.clone();
            let length = background(move || own.metadata().map_or(0, |m| m.len())).await;
            let title = t("Split file");
            let bytes = |text: &str| text.parse::<u64>().ok().filter(|mb| (1..=1 << 30).contains(mb)).map(|mb| mb << 20);
            let check = move |text: &str| match bytes(text) {
                None => Some(t("Enter a number of megabytes.").to_string()),
                Some(size) if length.div_ceil(size) > parts::MOST => Some(t("That would make more than 999 parts. Choose a larger size.").to_string()),
                Some(_) => None,
            };
            let Some(size) = dialogs::ask(&app.window, title, t("Size of one part in MB:"), "10", title, -1, check).await.as_deref().and_then(bytes) else { return };
            let Some(count) = app.work(title, t("Splitting…"), move |cancel| parts::split(&path, &folder, size, cancel)).await else { return };
            app.refresh_both(app.active(), Cursor::default()).await;
            app.toast(&tf("Parts created: {0}", &[&count]));
        });
    }

    pub fn join_parts(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let name = display_name(&path);
        let Some(whole) = parts::whole_name(&name) else { return self.toast(t("Select a part such as name.001.")) };
        let place = self.result_folder().join(whole);
        let app = self.clone();
        spawn(async move {
            let target = background(move || free_path(place)).await;
            let run = move |to: &Path, cancel: &Cancel| parts::join(&path, to, cancel);
            app.make(t("Join Parts (.001)"), t("Joining…"), target, run, |name, count| tf("Joined {0} parts: {1}", &[&count, &name])).await;
        });
    }

    // ── About files ──

    pub fn show_metadata(self: &Rc<Self>) {
        let Some(path) = self.one_file() else { return };
        let app = self.clone();
        spawn(async move {
            let title = t("Metadata and EXIF…").trim_end_matches('…');
            let name = display_name(&path);
            let Some(list) = app.work(title, t("Reading…"), move |_| metadata::read(&path)).await else { return };
            let (window, content) = dialogs::frame(&app.window, &format!("{title} — {name}"), 620);
            let grid = gtk::Grid::builder().column_spacing(22).row_spacing(9).build();
            for (row, (name, value)) in list.iter().enumerate() {
                let left = label(name, "small");
                left.set_valign(gtk::Align::Start);
                let right = dialogs::text(value);
                right.set_selectable(true);
                right.set_hexpand(true);
                // A width of its own, or the window takes the height that the narrowest text needs
                right.set_width_request(430);
                grid.attach(&left, 0, row as i32, 1, 1);
                grid.attach(&right, 1, row as i32, 1, 1);
            }
            content.append(&grid);
            let close = close_button(&window);
            close.set_css_classes(&["primary"]);
            content.append(&bottom(&label("", "small"), &[&close]));
            // Before the window appears, or the first text is selected
            close.grab_focus();
            window.present();
        });
    }

    /// The list of files as it is shown now, in the same order.
    pub fn export_list(self: &Rc<Self>) {
        let app = self.clone();
        let side = self.active();
        let folder = self.list().folder();
        let place = self.panel(side).path();
        let stem = tf("{0} - files", &[&display_name(&place).replace('/', "Ubuntu")]);
        spawn(async move {
            let title = t("Export File List…").trim_end_matches('…');
            let known = |name: &str| [".csv", ".md", ".txt"].iter().any(|e| name.to_lowercase().ends_with(e));
            let check = |name: &str| name_problem(name).map(str::to_string);
            let prompt = format!("{}   .csv   .md   .txt", t("Name:"));
            let Some(mut name) = dialogs::ask(&app.window, title, &prompt, &format!("{stem}.csv"), t("Save"), stem.chars().count() as i32, check).await else { return };
            if !known(&name) {
                name += ".csv";
            }
            let target = place.join(&name);
            let own = target.clone();
            if background(move || exists(&own)).await && !dialogs::confirm(&app.window, title, &tf("“{0}” already exists.", &[&name]), t("Replace"), false).await {
                return;
            }
            let order = folder.order(app.panel(side).sort());
            match export::write(&folder, &order, &target) {
                Ok(()) => {
                    app.refresh_both(side, Cursor { name: target.file_name().map(|n| n.to_os_string()), row: None }).await;
                    app.toast(&tf("Saved: {0}", &[&name]));
                }
                Err(e) => dialogs::info(&app.window, title, &e.to_string()),
            }
        });
    }

    // ── Own commands ──

    pub fn show_own_commands(self: &Rc<Self>) {
        let (window, content) = wide_frame(self, t("My commands"), 680, 440);
        window.set_modal(true);
        let list = Rc::new(RefCell::new(store::macros()));
        let is_empty = list.borrow().is_empty();
        let table = Table::new(t("My commands"), &[column(t("Name"), 200), column(t("Command"), 0)], false);
        let show = {
            let (list, table) = (list.clone(), table.clone());
            Rc::new(move || table.set(list.borrow().iter().map(|(name, command)| vec![name.clone(), command.clone()])))
        };
        show();
        content.append(&table.root);
        let [name, command] = [(); 2].map(|()| gtk::Entry::new());
        command.add_css_class("mono");
        content.append(&field(t("Name:"), &name));
        content.append(&field(t("Command; {dir} is the current folder"), &command));

        let run = {
            let (app, list, window) = (self.clone(), list.clone(), window.downgrade());
            Rc::new(move |row: usize| {
                let Some(text) = list.borrow().get(row).map(|c| c.1.clone()) else { return };
                if let Some(window) = window.upgrade() {
                    window.close();
                }
                app.run_own_command(&text);
            })
        };
        let add = {
            let (list, show, name, command, table) = (list.clone(), show.clone(), name.clone(), command.clone(), table.clone());
            Rc::new(move || {
                let text = command.text().trim().to_string();
                if text.is_empty() {
                    command.grab_focus();
                    return;
                }
                let title = name.text().trim().replace('|', "/");
                list.borrow_mut().push((if title.is_empty() { text.replace('|', "/") } else { title }, text));
                store::save_macros(&list.borrow());
                show();
                [&name, &command].iter().for_each(|e| e.set_text(""));
                table.show_row(list.borrow().len() - 1);
            })
        };
        let own = add.clone();
        command.connect_activate(move |_| own());
        let own = run.clone();
        table.on_open(move |row| own(row));
        let own = table.clone();
        let start = button(t("Run in Terminal"), "primary", move || own.selected().first().iter().for_each(|row| run(**row)));
        let own = table.clone();
        let remove = button(t("Remove"), "button", move || {
            let Some(row) = own.selected().first().copied() else { return };
            list.borrow_mut().remove(row);
            store::save_macros(&list.borrow());
            show();
        });
        content.append(&bottom(&label("", "small"), &[&remove, &button(t("Add"), "button", move || add()), &close_button(&window), &start]));
        window.present();
        if is_empty {
            name.grab_focus();
        } else {
            table.focus();
        }
    }

    /// The folder goes in as a variable, so its name can never be read as a part of the command.
    fn run_own_command(self: &Rc<Self>, command: &str) {
        let mut text = command.to_string();
        for form in ["\"{dir}\"", "'{dir}'", "{dir}"] {
            text = text.replace(form, "\"$MGFOLDER\"");
        }
        self.terminal(&format!("MGFOLDER=$PWD\n{text}"));
    }
}
