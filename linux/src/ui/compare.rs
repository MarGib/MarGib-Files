//! Windows that compare: two folders, two texts, and files with the same content.

use super::panel::Cursor;
use super::style::spawn;
use super::table::{Table, column, number};
use super::tools::{bottom, button, cancel_button, close_button, wide_frame};
use super::{App, dialogs, label};
use gtk::glib;
use gtk::prelude::*;
use margib_core::diff::{self, Kind, Row};
use margib_core::folder::kind_of;
use margib_core::names::{date_text, display_name, size_text};
use margib_core::text::{t, tf};
use margib_core::theme::Kind as FileKind;
use margib_core::transfer::Source;
use margib_core::twins::{self, Difference, Twin};
use margib_core::{Error, textfile, trash};
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

/// Texts larger than this are not compared
const MOST: u64 = 5 << 20;

#[derive(Default)]
pub struct Checking {
    timer: RefCell<Option<glib::SourceId>>,
    /// One window about differences is enough
    is_shown: Cell<bool>,
    /// What was shown last: the same differences are not shown by themselves again
    last: RefCell<Vec<PathBuf>>,
}

impl App {
    // ── Synchronizing ──

    pub fn is_checking(&self) -> bool {
        self.checking.timer.borrow().is_some()
    }

    pub fn toggle_auto_sync(self: &Rc<Self>) {
        let old = self.checking.timer.take();
        let is_on = old.is_none();
        match old {
            Some(timer) => timer.remove(),
            None => {
                self.checking.last.take();
                let app = self.clone();
                let timer = glib::timeout_add_local(Duration::from_secs(60), move || {
                    app.synchronize(true);
                    glib::ControlFlow::Continue
                });
                self.checking.timer.replace(Some(timer));
            }
        }
        self.toast(t(if is_on { "Every 60 s the panels are compared; copying always waits for your decision." } else { "Automatic checking is off." }));
    }

    /// Shows what differs. By itself it only appears when there is something new, and never over other work.
    pub fn synchronize(self: &Rc<Self>, by_itself: bool) {
        let [left, right] = [0, 1].map(|side| self.panel(side).path());
        let title = t("Synchronize folders");
        if self.checking.is_shown.get() || by_itself && (!self.window.is_active() || self.queue.is_working()) {
            return;
        }
        if left == right {
            if !by_itself {
                self.toast(t("Both panels show the same folder."));
            }
            return;
        }
        let app = self.clone();
        self.checking.is_shown.set(true);
        spawn(async move {
            let (l, r) = (left.clone(), right.clone());
            let hidden = app.options().hidden;
            let found = if by_itself {
                gtk::gio::spawn_blocking(move || twins::differences(&l, &r, hidden, &Default::default())).await.ok().and_then(Result::ok)
            } else {
                app.work(title, t("Comparing contents…"), move |cancel| twins::differences(&l, &r, hidden, cancel)).await
            };
            let (list, skipped) = found.unwrap_or_else(|| {
                app.checking.is_shown.set(false);
                Default::default()
            });
            let skipped = if skipped > 0 { tf("Hidden files that differ and were skipped: {0}", &[&skipped]) } else { String::new() };
            if !app.checking.is_shown.get() {
                return;
            }
            let targets: Vec<PathBuf> = list.iter().map(|d| d.source.to.clone()).collect();
            let is_known = *app.checking.last.borrow() == targets;
            if list.is_empty() || by_itself && (is_known || !app.window.is_active()) {
                app.checking.is_shown.set(false);
                if !by_itself {
                    dialogs::info(&app.window, title, format!("{}\n{skipped}", t("Both folders hold the same files.")).trim_end());
                }
                return;
            }
            app.checking.last.replace(targets);
            app.show_differences(&left, &right, list, &skipped);
        });
    }

    fn show_differences(self: &Rc<Self>, left: &Path, right: &Path, list: Vec<Difference>, skipped: &str) {
        let (window, content) = wide_frame(self, t("Synchronize folders"), 920, 600);
        window.set_modal(true);
        let paths = label(&format!("{}   ⇄   {}", left.display(), right.display()), "small");
        paths.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        content.append(&paths);
        let table = Table::new(&[column(t("Name"), 0), column(t("Direction"), 110), column(t("Reason"), 200), number(t("Size"), 85), column(t("Modified"), 135)], true);
        table.set(list.iter().map(|d| {
            vec![
                d.name.clone(),
                t(if d.to_right { "→ to right" } else { "← to left" }).into(),
                t(if d.replaces { "newer, replaces the older" } else { "missing on the other side" }).into(),
                d.size.map_or_else(|| t("folder").to_string(), size_text),
                date_text(d.modified),
            ]
        }));
        let kinds: Vec<FileKind> = list.iter().map(|d| if d.size.is_none() { FileKind::Dir } else { kind_of(&d.source.from) }).collect();
        table.add_icons(move |row| kinds.get(row).copied());
        content.append(&table.root);
        if !skipped.is_empty() {
            content.append(&label(skipped, "small"));
        }

        let replaces: Vec<&Difference> = list.iter().filter(|d| d.replaces).collect();
        let is_kept = replaces.iter().all(|d| trash::is_available(&d.source.to));
        let note = label(
            if replaces.is_empty() {
                ""
            } else if is_kept {
                t("Replaced files go to the Trash, and Ctrl+Z brings them back.")
            } else {
                t("This disk has no Trash. Replaced files cannot be brought back.")
            },
            "small",
        );
        let count = list.len();
        let copy = {
            let (app, table, own, left, right) = (self.clone(), table.clone(), window.downgrade(), left.to_path_buf(), right.to_path_buf());
            button(t("Copy selected"), "primary", move || {
                let chosen: Vec<&Difference> = table.checked().into_iter().map(|row| &list[row]).collect();
                let Some(first) = chosen.first() else { return };
                let target = if first.to_right { &right } else { &left };
                let sources = chosen.iter().map(|d| Source { from: d.source.from.clone(), to: d.source.to.clone() }).collect();
                app.run_transfer(sources, target.clone(), false, false);
                if let Some(window) = own.upgrade() {
                    window.close();
                }
            })
        };
        let own = copy.clone();
        table.add_checks(vec![true; count], move |checked| own.set_sensitive(checked.contains(&true)));
        content.append(&bottom(&note, &[&cancel_button(&window), &copy]));
        let app = self.clone();
        window.connect_close_request(move |_| {
            app.checking.is_shown.set(false);
            glib::Propagation::Proceed
        });
        window.present();
        table.focus();
    }

    // ── Two texts ──

    pub fn compare_texts(self: &Rc<Self>) {
        let files = [0, 1].map(|side| {
            let list = &self.panel(side).list;
            let folder = list.folder();
            list.current().map(|i| &folder.items[i as usize]).filter(|i| !i.is_folder).map(|i| folder.path_of(i))
        });
        let [Some(left), Some(right)] = files else { return self.toast(t("Select a file in each panel.")) };
        let title = t("Compare Text Files (Left ↔ Right)");
        let app = self.clone();
        spawn(async move {
            let (l, r) = (left.clone(), right.clone());
            let work = move |_: &margib_core::Cancel| {
                let texts = [read_text(&l)?, read_text(&r)?];
                let [a, b] = [0, 1].map(|n| texts[n].split('\n').collect::<Vec<_>>());
                let rows = diff::compare(&a, &b);
                let text = |lines: &[&str], at: Option<usize>| [at.map_or(String::new(), |n| (n + 1).to_string()), at.map_or(String::new(), |n| shown(lines[n]))];
                let cells: Vec<Vec<String>> = rows.iter().map(|r| [text(&a, r.left), text(&b, r.right)].concat()).collect();
                Ok((rows, cells))
            };
            let Some((rows, cells)) = app.work(title, t("Comparing contents…"), work).await else { return };
            if rows.iter().all(|r| r.kind == Kind::Same) {
                return dialogs::info(&app.window, title, t("The files are identical."));
            }
            app.show_texts(&left, &right, rows, cells);
        });
    }

    fn show_texts(self: &Rc<Self>, left: &Path, right: &Path, rows: Vec<Row>, cells: Vec<Vec<String>>) {
        let (window, content) = wide_frame(self, &format!("{} ↔ {}", display_name(left), display_name(right)), 1080, 640);
        let (l, r) = (left.display().to_string(), right.display().to_string());
        let table = Table::new(&[number("", 52), column(&l, 0), number("", 52), column(&r, 0)], false);
        table.root.add_css_class("code");
        table.set_kinds(
            rows.iter()
                .map(|r| match r.kind {
                    Kind::Same => "",
                    Kind::Changed => "changed",
                    Kind::OnlyLeft => "left",
                    Kind::OnlyRight => "right",
                })
                .collect(),
        );
        table.set(cells);
        content.append(&table.root);
        let count = rows.iter().filter(|r| r.kind != Kind::Same).count();
        // Where each block of differences begins
        let blocks: Vec<usize> = (0..rows.len()).filter(|n| rows[*n].kind != Kind::Same && (*n == 0 || rows[*n - 1].kind == Kind::Same)).collect();
        let first = blocks[0];
        let own = table.clone();
        let next = button(t("Next difference"), "primary", move || {
            let from = own.selected().first().copied().unwrap_or(0);
            own.show_row(blocks.iter().copied().find(|n| *n > from).unwrap_or(blocks[0]));
        });
        content.append(&bottom(&label(&tf("Lines that differ: {0}", &[&count]), "small"), &[&close_button(&window), &next]));
        window.set_default_widget(Some(&next));
        window.present();
        glib::idle_add_local_once(move || table.show_row(first));
        next.grab_focus();
    }

    // ── Duplicates ──

    pub fn find_duplicates(self: &Rc<Self>) {
        let folders = [0, 1].map(|side| self.panel(side).list.folder());
        let app = self.clone();
        spawn(async move {
            let title = t("Files with identical content");
            let work = move |cancel: &margib_core::Cancel| twins::same_files(&[&folders[0], &folders[1]], cancel);
            let Some(groups) = app.work(title, t("Comparing contents…"), work).await else { return };
            if groups.is_empty() {
                return app.toast(t("No duplicates."));
            }
            app.show_duplicates(title, groups);
        });
    }

    fn show_duplicates(self: &Rc<Self>, title: &str, groups: Vec<Vec<Twin>>) {
        let (window, content) = wide_frame(self, title, 920, 600);
        window.set_modal(true);
        let table = Table::new(&[number(t("Group"), 64), column(t("Name"), 230), column(t("Folder"), 0), number(t("Size"), 90), column(t("Modified"), 130)], true);
        // The first one of each group stays, unless the user says otherwise
        let checks: Vec<bool> = groups.iter().flat_map(|g| (0..g.len()).map(|n| n > 0)).collect();
        let twins: Rc<Vec<(usize, Twin)>> = Rc::new(groups.into_iter().enumerate().flat_map(|(n, g)| g.into_iter().map(move |t| (n, t))).collect());
        table.set(twins.iter().map(|(group, f)| {
            let folder = f.path.parent().unwrap_or(&f.path).display().to_string();
            vec![(group + 1).to_string(), display_name(&f.path), folder, size_text(f.size), date_text(f.modified)]
        }));
        let own = twins.clone();
        table.add_icons(move |row| own.get(row).map(|(_, f)| kind_of(&f.path)));
        content.append(&table.root);
        let note = label("", "small");
        let remove = {
            let (app, table, twins, own) = (self.clone(), table.clone(), twins.clone(), window.downgrade());
            button(t("Move checked to Trash"), "primary", move || {
                let paths: Vec<PathBuf> = table.checked().into_iter().map(|row| twins[row].1.path.clone()).collect();
                let Some(window) = own.upgrade() else { return };
                // Nothing here is deleted for good
                if !paths.iter().all(|p| trash::is_available(p)) {
                    return dialogs::info(&window, t("Move to Trash"), t("This disk has no Trash."));
                }
                window.close();
                let app = app.clone();
                spawn(async move { app.delete_now(paths, false, None).await });
            })
        };
        let tell = {
            let (note, remove, twins) = (note.clone(), remove.clone(), twins.clone());
            move |checked: &[bool]| {
                let last = twins.last().map_or(0, |t| t.0);
                let mut stays = vec![false; last + 1];
                twins.iter().zip(checked).for_each(|((group, _), on)| stays[*group] |= !on);
                let is_safe = !stays.contains(&false);
                let size: i64 = twins.iter().zip(checked).filter(|(_, on)| **on).map(|((_, f), _)| f.size).sum();
                note.set_text(&if is_safe { tf("Will be freed: {0}", &[&size_text(size)]) } else { t("Leave one copy in every group.").to_string() });
                note.set_css_classes(&[if is_safe { "small" } else { "problem" }]);
                remove.set_sensitive(is_safe && checked.contains(&true));
            }
        };
        tell(&checks);
        table.add_checks(checks, tell);
        let app = self.clone();
        let own = window.downgrade();
        table.on_open(move |row| {
            let path = &twins[row].1.path;
            if let (Some(folder), Some(window)) = (path.parent(), own.upgrade()) {
                window.close();
                app.navigate_to(app.active(), folder, Cursor { name: path.file_name().map(|n| n.to_os_string()), row: None });
            }
        });
        content.append(&bottom(&note, &[&close_button(&window), &remove]));
        window.present();
        table.focus();
    }
}

fn read_text(path: &Path) -> margib_core::Result<String> {
    let no_text = || Error::Text(format!("{}\n{}", display_name(path), t("This is not a text file.")));
    if path.metadata()?.len() > MOST || margib_core::files::is_special(path) {
        return Err(no_text());
    }
    let bytes = std::fs::read(path)?;
    if !textfile::looks_like_text(&bytes) {
        return Err(no_text());
    }
    Ok(textfile::decode_any(bytes).replace("\r\n", "\n").replace('\r', "\n"))
}

/// A row is one line: tabs get a width, and a very long line is cut.
fn shown(line: &str) -> String {
    const LONGEST: usize = 2000;
    line.chars().take(LONGEST).collect::<String>().replace('\t', "    ")
}
