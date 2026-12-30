//! What the keys for files do inside of a website: files go there and back with everything that the program knows about
//! them, and nothing is replaced or deleted on the server without a trace.

use super::style::{blocking, spawn};
use super::tools::{bottom, button, cancel_button, list_of_problems};
use super::website::{Spot, Web, is_small};
use super::{App, dialogs, label};
use gtk::prelude::*;
use margib_core::disks::is_near;
use margib_core::text::{t, tf};
use margib_core::www::compare::{Row, State, Survey, check_contents};
use margib_core::www::kept::How;
use margib_core::www::pick;
use margib_core::www::server::{Kind, Problem};
use margib_core::www::work::Task;
use margib_core::{Cancel, Error};
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;

fn told(problem: Problem) -> Error {
    match problem {
        Problem::Cancelled => Error::Cancelled,
        e => Error::Text(e.to_string()),
    }
}

impl App {
    fn spot_of(&self, path: &Path) -> Option<Spot> {
        let (site, inside, is_there) = self.website_of(path)?;
        Some(Spot { web: self.web(&site.id)?, inside, is_there })
    }

    /// Files from one side of a website to the same folder on the other side go by its rules. False when these are no such files.
    pub fn transfer_in_web(self: &Rc<Self>, paths: &[PathBuf], target: &Path) -> bool {
        let Some(to) = self.spot_of(target) else { return false };
        let Some(from) = paths.first().and_then(|p| self.spot_of(p)) else { return false };
        if !Rc::ptr_eq(&to.web, &from.web) || to.is_there == from.is_there {
            return false;
        }
        let inside: Vec<PathBuf> = paths.iter().filter_map(|p| self.spot_of(p)).map(|s| s.inside).collect();
        if inside.len() != paths.len() || inside.iter().any(|p| p.parent() != Some(&to.inside)) {
            return false;
        }
        let (app, web) = (self.clone(), to.web);
        spawn(async move { if to.is_there { app.send_these(&web, inside).await } else { app.fetch_these(&web, inside).await } });
        true
    }

    /// Rows for the chosen files, where equal contents were found out as far as it is quick.
    async fn rows_of(self: &Rc<Self>, web: &Rc<Web>, title: &str, inside: Vec<PathBuf>, is_there: bool) -> Option<Vec<Row>> {
        let (site, books, line) = (web.site.borrow().clone(), web.books.clone(), web.line.clone());
        let work = move |cancel: &Cancel| {
            let server = line.to_look(true, cancel).map_err(told)?;
            let rows = pick::rows(&site, &books, &*server, &inside, is_there, cancel).map_err(told)?;
            let mut survey = Survey { rows, ..Default::default() };
            check_contents(&site.here, &site.there, &mut survey, &books.record, &*server, &|row| is_small(row), cancel).map_err(told)?;
            Ok(survey.rows)
        };
        self.work(title, t("Checking the server…"), work).await
    }

    async fn send_these(self: &Rc<Self>, web: &Rc<Web>, mut inside: Vec<PathBuf>) {
        let title = tf("Sending to {0}", &[&web.site.borrow().name]);
        // Rules hold for what is inside of the chosen folders, not for what the user has chosen
        inside.retain(|p| p.file_name().is_some());
        let secret: Vec<PathBuf> = inside.iter().filter(|p| margib_core::www::skip::holds_secrets(p)).cloned().collect();
        if !secret.is_empty() && !self.may_send_secrets(&secret).await {
            inside.retain(|p| !secret.contains(p));
        }
        if inside.is_empty() {
            return;
        }
        let Some(rows) = self.rows_of(web, &title, inside, false).await else { return };
        let (doubtful, mut rows): (Vec<Row>, Vec<Row>) = rows.into_iter().filter(|r| r.state != State::Same).partition(|r| r.there.is_some() && r.state != State::Changed);
        if !doubtful.is_empty() {
            let what = t("On the server they are not as this computer has sent them. Their versions from the server stay in the history here.");
            match self.ask_about(&title, &doubtful, what).await {
                Some(true) => rows.extend(doubtful),
                Some(false) => {}
                None => return,
            }
        }
        if rows.is_empty() {
            return self.toast(t("These files are on the server already."));
        }
        self.send_rows(web, rows).await;
    }

    async fn fetch_these(self: &Rc<Self>, web: &Rc<Web>, inside: Vec<PathBuf>) {
        let title = tf("Downloading from {0}", &[&web.site.borrow().name]);
        let Some(rows) = self.rows_of(web, &title, inside, true).await else { return };
        let is_safe = |r: &Row| r.here.is_none() || r.state == State::Newer;
        let (mut rows, doubtful): (Vec<Row>, Vec<Row>) = rows.into_iter().filter(|r| r.state != State::Same).partition(is_safe);
        if !doubtful.is_empty() {
            match self.ask_about(&title, &doubtful, t("They were changed here. The files from this computer go to the Trash.")).await {
                Some(true) => rows.extend(doubtful),
                Some(false) => {}
                None => return,
            }
        }
        if rows.is_empty() {
            return self.toast(t("These files are the same here."));
        }
        self.carry_web(web, title, How::ByHand, rows.into_iter().map(|r| (Task::Fetch, r)).collect()).await;
    }

    /// Whether to replace, to leave these out, or nothing at all.
    async fn ask_about(&self, title: &str, rows: &[Row], what: &str) -> Option<bool> {
        let names: Vec<String> = rows.iter().map(|r| r.path.display().to_string()).collect();
        let (window, content) = dialogs::frame(&self.window, title, 500);
        window.set_modal(true);
        content.append(&dialogs::text(&tf("Files that differ: {0}", &[&rows.len()])));
        content.append(&dialogs::text(&list_of_problems(&names)));
        content.append(&dialogs::text(what));
        let (answer, receiver) = dialogs::Answer::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Skip these"), "button", Some(false)), (t("Replace"), "danger", Some(true))]);
        window.set_default_widget(Some(&made[1]));
        window.present();
        made[1].grab_focus();
        receiver.await.ok()
    }

    async fn may_send_secrets(&self, paths: &[PathBuf]) -> bool {
        let names: Vec<String> = paths.iter().map(|p| p.display().to_string()).collect();
        let text = format!("{}\n\n{}", list_of_problems(&names), t("These files usually hold passwords. On the server everybody who knows the address could download them."));
        dialogs::confirm_unlikely(&self.window, t("Send files with passwords?"), &text, t("Send")).await
    }

    /// Before files go to the server of a website by an ordinary copy. False when the user does not want it.
    pub async fn may_leave_for_web(self: &Rc<Self>, paths: &[PathBuf], target: &Path) -> bool {
        if !self.website_of(target).is_some_and(|w| w.2) || !paths.iter().all(|p| p.is_absolute() && is_near(p)) {
            return true;
        }
        let own = paths.to_vec();
        let look = move || pick::secrets(Path::new("/"), &own, &Cancel::default()).unwrap_or_default();
        let secret = blocking(look).await.unwrap_or_default();
        secret.is_empty() || self.may_send_secrets(&secret).await
    }

    /// Deletes on the server of a website. False when the files are somewhere else.
    pub fn delete_in_web(self: &Rc<Self>, paths: &[PathBuf]) -> bool {
        let spots: Vec<Spot> = paths.iter().filter_map(|p| self.spot_of(p)).filter(|s| s.is_there && s.inside.file_name().is_some()).collect();
        let Some(web) = spots.first().map(|s| s.web.clone()).filter(|_| spots.len() == paths.len()) else { return false };
        let inside: Vec<PathBuf> = spots.into_iter().map(|s| s.inside).collect();
        let app = self.clone();
        spawn(async move { app.delete_these(&web, inside).await });
        true
    }

    async fn delete_these(self: &Rc<Self>, web: &Rc<Web>, inside: Vec<PathBuf>) {
        let title = t("Delete on the Server");
        let (site, line, chosen) = (web.site.borrow().clone(), web.line.clone(), inside.clone());
        let look = move |cancel: &Cancel| pick::found_there(&site, &*line.to_look(true, cancel).map_err(told)?, &chosen, None, cancel).map_err(told);
        let Some(found) = self.work(title, t("Checking the server…"), look).await else { return };
        let names: Vec<String> = inside.iter().map(|p| p.display().to_string()).collect();
        let count = tf("Files: {0}, folders: {1}", &[&(found.files.len() + found.others.len()), &found.folders.len()]);
        let text = format!("{}\n\n{count}\n\n{}", list_of_problems(&names), t("A server has no Trash. The last versions stay in the history on this computer for 30 days."));
        if !dialogs::confirm_unlikely(&self.window, title, &text, t("Delete")).await {
            return;
        }
        let rows = found.files.iter().map(|(path, entry)| {
            let name = margib_core::www::record::key(path);
            let there = Some(margib_core::www::record::There::of(entry));
            (Task::Delete, Row { path: name, here_path: path.clone(), there_path: path.clone(), here: None, there, state: State::DeletedHere })
        });
        let rows: Vec<_> = rows.collect();
        if !rows.is_empty() {
            let title = tf("Deleting on {0}", &[&web.site.borrow().name]);
            self.carry_web(web, title, How::ByHand, rows).await;
        }
        // Only links and folders are left. One with something in it refuses, and stays
        let (site, line) = (web.site.borrow().clone(), web.line.clone());
        let tidy = move |cancel: &Cancel| {
            let server = line.to_send(true, cancel).map_err(told)?;
            let mut failed = Vec::new();
            for path in &found.others {
                let whole = site.there.join(path);
                if server.look(&whole, cancel).map_err(told)?.is_some_and(|e| e.kind != Kind::Folder)
                    && let Err(e) = server.remove(&whole, cancel)
                {
                    failed.push(format!("{}: {e}", path.display()));
                }
            }
            for path in found.folders.iter().rev() {
                if let Err(e) = server.remove_folder(&site.there.join(path), cancel) {
                    failed.push(format!("{}: {e}", path.display()));
                }
            }
            Ok(failed)
        };
        if let Some(failed) = self.work(title, t("Deleting…"), tidy).await.filter(|f| !f.is_empty()) {
            dialogs::info(&self.window, title, &list_of_problems(&failed));
        }
        self.refresh_web(web);
        self.reload(self.active());
        self.reload(1 - self.active());
    }

    /// The file on this computer in place of the one on the server, when both are the same. Then work on it stays in one place.
    pub fn same_here(&self, path: &Path) -> Option<PathBuf> {
        let spot = self.spot_of(path).filter(|s| s.is_there)?;
        let name = margib_core::www::record::key(&spot.inside);
        let survey = spot.web.survey.borrow();
        let is_same = survey.at > 0 && !survey.rows.iter().any(|r| r.path == name) && spot.web.books.record().sent.contains_key(&name);
        let here = spot.web.site.borrow().here.join(&spot.inside);
        (is_same && here.is_file()).then_some(here)
    }

    // ── Rights ──

    /// Where rights can be changed: files on the server of a website.
    pub fn has_rights(&self) -> bool {
        self.spot(self.active()).is_some_and(|s| s.is_there) && !self.list().selected().is_empty()
    }

    pub fn show_rights(self: &Rc<Self>) {
        let Some(spot) = self.spot(self.active()).filter(|s| s.is_there) else { return };
        let folder = self.list().folder();
        let items: Vec<_> = self.list().selected().into_iter().map(|i| &folder.items[i as usize]).collect();
        let Some(first) = items.first() else { return };
        let paths: Vec<PathBuf> = items.iter().map(|i| spot.inside.join(folder.raw_name(i))).collect();
        let has_folder = items.iter().any(|i| i.is_folder);
        let names = if paths.len() == 1 { folder.name(first).to_string() } else { tf("files: {0}", &[&paths.len()]) };
        let theirs = spot.web.books.theirs().as_ref().and_then(|t| t.files.get(&margib_core::www::record::key(&paths[0])).and_then(|f| f.1.mode));
        let usual = if first.is_folder { 0o755 } else { 0o644 };
        let mode = theirs.unwrap_or(if first.mode & 0o777 != 0 { first.mode } else { usual }) & 0o777;

        let (window, body) = dialogs::frame(&self.window, &tf("Permissions: {0}", &[&names]), 460);
        window.set_modal(true);
        let grid = gtk::Grid::builder().column_spacing(22).row_spacing(8).build();
        let now = Rc::new(Cell::new(mode));
        let number = gtk::Entry::builder().text(format!("{mode:03o}")).max_length(3).width_chars(5).max_width_chars(5).css_classes(["field"]).activates_default(true).build();
        number.update_property(&[gtk::accessible::Property::Label(t("The same as a number"))]);
        let warning = gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["problem"]).visible(false).build();
        let mut checks = Vec::new();
        for (column, title) in ["Read", "Write", if has_folder { "Enter|folder" } else { "Run|file" }].into_iter().enumerate() {
            grid.attach(&label(t(title), "small"), column as i32 + 1, 0, 1, 1);
        }
        for (row, who) in ["Owner", "Group", "Everybody else"].into_iter().enumerate() {
            grid.attach(&label(t(who), ""), 0, row as i32 + 1, 1, 1);
            for (column, what) in ["Read", "Write", if has_folder { "Enter|folder" } else { "Run|file" }].into_iter().enumerate() {
                let bit = 0o400 >> (row * 3 + column);
                let check = gtk::CheckButton::builder().active(mode & bit != 0).halign(gtk::Align::Start).build();
                check.update_property(&[gtk::accessible::Property::Label(&format!("{}: {}", t(who), t(what)))]);
                grid.attach(&check, column as i32 + 1, row as i32 + 1, 1, 1);
                checks.push((bit, check));
            }
        }
        body.append(&grid);
        let line = gtk::Box::builder().spacing(10).build();
        line.append(&label(t("The same as a number"), "small"));
        line.append(&number);
        body.append(&line);
        let inside = gtk::CheckButton::builder().label(t("Also for everything inside")).visible(has_folder).build();
        body.append(&inside);
        let about = gtk::Label::builder().label(t("Files inside do not get the right to be entered.")).xalign(0.0).wrap(true).css_classes(["small"]).visible(has_folder).build();
        body.append(&about);
        body.append(&warning);
        let save = button(t("Save"), "primary", || ());
        body.append(&bottom(&label("", "small"), &[&cancel_button(&window), &save]));
        window.set_default_widget(Some(&save));

        let warn = {
            let (warning, save) = (warning.clone(), save.clone());
            move |mode: Option<u32>| {
                save.set_sensitive(mode.is_some());
                warning.set_visible(mode.is_some_and(|m| m & 0o002 != 0));
                warning.set_text(t("Everybody on this server could change it. Hosting companies often refuse to show such files."));
            }
        };
        warn(Some(mode));
        for (bit, check) in &checks {
            let (bit, now, number) = (*bit, now.clone(), number.clone());
            check.connect_toggled(move |check| {
                let mode = if check.is_active() { now.get() | bit } else { now.get() & !bit };
                if now.replace(mode) != mode {
                    number.set_text(&format!("{mode:03o}"));
                }
            });
        }
        let own = now.clone();
        number.connect_changed(move |number| {
            let typed = u32::from_str_radix(&number.text(), 8).ok().filter(|_| number.text().len() == 3);
            warn(typed);
            if let Some(mode) = typed {
                own.set(mode);
                checks.iter().for_each(|(bit, check)| check.set_active(mode & bit != 0));
            }
        });
        let (app, web, own) = (self.clone(), spot.web, window.clone());
        save.connect_clicked(move |_| {
            let (app, web, paths, mode, deep) = (app.clone(), web.clone(), paths.clone(), now.get(), inside.is_visible() && inside.is_active());
            own.close();
            spawn(async move {
                let (site, line) = (web.site.borrow().clone(), web.line.clone());
                let work = move |cancel: &Cancel| pick::set_rights(&site, &*line.to_look(true, cancel).map_err(told)?, &paths, mode, deep, cancel).map_err(told);
                let Some(failed) = app.work(t("Permissions"), t("Changing the permissions…"), work).await else { return };
                if failed.is_empty() {
                    app.toast(t("The permissions were changed."));
                } else {
                    let failed: Vec<String> = failed.iter().map(|(path, e)| format!("{}: {e}", path.display())).collect();
                    dialogs::info(&app.window, t("Permissions"), &list_of_problems(&failed));
                }
                app.reload(app.active());
            });
        });
        window.present();
    }
}
