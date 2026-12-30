//! Windows that compare: two folders, two texts, and files with the same content.

use super::panel::Cursor;
use super::style::{blocking, spawn};
use super::table::{Table, column, number};
use super::tools::{bottom, button, cancel_button, close_button, wide_frame};
use super::{App, dialogs, label};
use gtk::glib;
use gtk::prelude::*;
use margib_core::diff::{self, Kind, Row};
use margib_core::folder::kind_of;
use margib_core::names::{date_text, display_name, readable, size_text};
use margib_core::text::{t, tf};
use margib_core::theme::Kind as FileKind;
use margib_core::transfer::Source;
use margib_core::twins::{self, Difference, Differences, Reason, Twin};
use margib_core::{Cancel, Error, textfile, trash};
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

/// Texts larger than this are not compared
const MOST: u64 = 5 << 20;
/// The check that runs by itself every minute gives up after this time
const LONGEST_CHECK: Duration = Duration::from_secs(10);

#[derive(Default)]
pub struct Checking {
    timer: RefCell<Option<glib::SourceId>>,
    /// One window about differences is enough
    is_shown: Cell<bool>,
    /// The check that runs by itself now. A slow disk may hold it, but never a second one.
    quiet: RefCell<Option<Cancel>>,
    /// What was found last: the same differences are not shown by themselves again
    last: RefCell<HashSet<(PathBuf, Reason)>>,
}

/// Lines of two texts next to each other: the number and the text of each side.
fn lines_beside(texts: [String; 2]) -> (Vec<Row>, Vec<Vec<String>>) {
    let [a, b] = [0, 1].map(|n| texts[n].split('\n').collect::<Vec<_>>());
    let rows = diff::compare(&a, &b);
    let text = |lines: &[&str], at: Option<usize>| [at.map_or(String::new(), |n| (n + 1).to_string()), at.map_or(String::new(), |n| shown(lines[n]))];
    let cells = rows.iter().map(|r| [text(&a, r.left), text(&b, r.right)].concat()).collect();
    (rows, cells)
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
        let is_quiet = self.checking.quiet.borrow().is_some();
        if self.checking.is_shown.get() || by_itself && (is_quiet || !self.window.is_active() || self.queue.is_working()) {
            return;
        }
        if left == right {
            if !by_itself {
                self.toast(t("Both panels show the same folder."));
            }
            return;
        }
        let app = self.clone();
        let (l, r, hidden) = (left.clone(), right.clone(), self.options().hidden);
        if by_itself {
            let cancel = Cancel::default();
            self.checking.quiet.replace(Some(cancel.clone()));
            spawn(async move {
                let own = cancel.clone();
                let run = move || twins::differences(&l, &r, hidden, Some(Instant::now() + LONGEST_CHECK), &own);
                let found = blocking(run).await.ok().and_then(Result::ok);
                app.checking.quiet.take();
                let Some(found) = found.filter(|_| !cancel.is_set() && !app.checking.is_shown.get() && app.window.is_active()) else { return };
                let now = keys(&found.list);
                let is_new = !now.is_subset(&app.checking.last.borrow());
                if is_new || !found.is_late {
                    app.checking.last.replace(now);
                }
                if is_new {
                    app.show_differences(&left, &right, found);
                }
            });
            return;
        }
        if let Some(quiet) = &*self.checking.quiet.borrow() {
            quiet.cancel();
        }
        self.checking.is_shown.set(true);
        spawn(async move {
            let found = app.work(title, t("Comparing contents…"), move |cancel| twins::differences(&l, &r, hidden, None, cancel)).await;
            app.checking.is_shown.set(false);
            let Some(found) = found else { return };
            app.checking.last.replace(keys(&found.list));
            if !found.list.is_empty() {
                return app.show_differences(&left, &right, found);
            }
            let left_out = left_out(&found);
            let result = t(if left_out.is_empty() { "Both folders hold the same files." } else { "In what was checked there are no differences." });
            dialogs::info(&app.window, title, format!("{result}\n{left_out}").trim_end());
        });
    }

    fn show_differences(self: &Rc<Self>, left: &Path, right: &Path, found: Differences) {
        self.checking.is_shown.set(true);
        let mut notes = left_out(&found);
        let list = Rc::new(found.list);
        if list.iter().any(|d| matches!(d.reason, Reason::Inside(_))) {
            notes = format!("{}\n{notes}", t("Open folders that differ inside with a double click."));
        }
        let (window, content) = wide_frame(self, t("Synchronize folders"), 920, 600);
        window.set_modal(true);
        let paths = label(&format!("{}   ⇄   {}", readable(left), readable(right)), "small");
        paths.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        content.append(&paths);
        let table = Table::new(
            t("Synchronize folders"),
            &[column(t("Name"), 0), column(t("Direction"), 110), column(t("Reason"), 230), number(t("Size"), 85), column(t("Modified"), 140)],
            true,
        );
        table.set(list.iter().map(|d| {
            vec![
                d.name.clone(),
                if d.can_be_copied() { t(if d.to_right { "→ to right" } else { "← to left" }).into() } else { String::new() },
                match d.reason {
                    Reason::Missing => t("missing on the other side").into(),
                    Reason::Newer => t("newer, replaces the older").into(),
                    Reason::SameDate => t("same date, different size").into(),
                    Reason::OtherKind => t("a file on one side, a folder on the other").into(),
                    Reason::Inside(count) => tf("differs inside: {0}", &[&count]),
                    Reason::Unread => t("could not be checked").into(),
                },
                d.size.map_or_else(|| t("folder").to_string(), size_text),
                if d.can_be_copied() { date_text(d.modified) } else { String::new() },
            ]
        }));
        let kinds: Vec<FileKind> = list.iter().map(|d| if d.size.is_none() { FileKind::Dir } else { kind_of(&d.source.from) }).collect();
        table.add_icons(move |row| kinds.get(row).copied());
        content.append(&table.root);
        if !notes.is_empty() {
            content.append(&label(notes.trim_end(), "small"));
        }

        let replaces: Vec<&Difference> = list.iter().filter(|d| d.replaces()).collect();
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
        let copy = {
            let (app, table, own, list, left, right) = (self.clone(), table.clone(), window.downgrade(), list.clone(), left.to_path_buf(), right.to_path_buf());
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
        // Nothing is chosen when it is not known which file is the good one
        let checked: Vec<bool> = list.iter().map(|d| matches!(d.reason, Reason::Missing | Reason::Newer)).collect();
        copy.set_sensitive(checked.contains(&true));
        let rows = list.clone();
        table.add_checks(checked, move |row| rows[row].can_be_copied(), move |checked| own.set_sensitive(checked.contains(&true)));
        let (app, own) = (self.clone(), window.downgrade());
        table.on_open(move |row| {
            let d = &list[row];
            if let (Reason::Inside(_), Some(window)) = (d.reason, own.upgrade()) {
                window.close();
                let sides = if d.to_right { [&d.source.from, &d.source.to] } else { [&d.source.to, &d.source.from] };
                sides.into_iter().enumerate().for_each(|(side, path)| app.navigate(side, path));
                app.synchronize(false);
            }
        });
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
        self.compare_files(left, right);
    }

    pub fn compare_files(self: &Rc<Self>, left: PathBuf, right: PathBuf) {
        let title = t("Compare Text Files (Left ↔ Right)");
        let app = self.clone();
        spawn(async move {
            let (l, r) = (left.clone(), right.clone());
            let work = move |_: &Cancel| Ok(lines_beside([read_text(&l)?, read_text(&r)?]));
            let Some((rows, cells)) = app.work(title, t("Comparing contents…"), work).await else { return };
            if rows.iter().all(|r| r.kind == Kind::Same) {
                return dialogs::info(&app.window, title, t("The files are identical."));
            }
            let title = format!("{} ↔ {}", display_name(&left), display_name(&right));
            app.show_texts(&title, [readable(&left), readable(&right)], rows, cells);
        });
    }

    /// Two texts that are not files of this computer both.
    pub fn compare_contents(self: &Rc<Self>, names: [String; 2], texts: [String; 2]) {
        let app = self.clone();
        spawn(async move {
            if let Ok((rows, cells)) = blocking(move || lines_beside(texts)).await {
                app.show_texts(&names.join(" ↔ "), names, rows, cells);
            }
        });
    }

    fn show_texts(self: &Rc<Self>, title: &str, [l, r]: [String; 2], rows: Vec<Row>, cells: Vec<Vec<String>>) {
        let (window, content) = wide_frame(self, title, 1080, 640);
        let table = Table::new(title, &[number("", 52), column(&l, 0), number("", 52), column(&r, 0)], false);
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
            let work = move |cancel: &Cancel| twins::same_files(&[&folders[0], &folders[1]], cancel);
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
        let table = Table::new(title, &[column(t("Group"), 64), column(t("Name"), 230), column(t("Folder"), 0), number(t("Size"), 90), column(t("Modified"), 140)], true);
        // The first one of each group stays, unless the user says otherwise
        let checks: Vec<bool> = groups.iter().flat_map(|g| (0..g.len()).map(|n| n > 0)).collect();
        let twins: Rc<Vec<(usize, Twin)>> = Rc::new(groups.into_iter().enumerate().flat_map(|(n, g)| g.into_iter().map(move |t| (n, t))).collect());
        table.set(twins.iter().map(|(group, f)| {
            let folder = readable(f.path.parent().unwrap_or(&f.path));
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
        table.add_checks(checks, |_| true, tell);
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

fn keys(list: &[Difference]) -> HashSet<(PathBuf, Reason)> {
    list.iter().map(|d| (d.source.to.clone(), d.reason)).collect()
}

/// What was not compared, one line for each reason.
fn left_out(found: &Differences) -> String {
    let lines = [("Hidden files that differ and were skipped: {0}", found.hidden), ("Links that were skipped: {0}", found.links)];
    lines.iter().filter(|l| l.1 > 0).map(|l| tf(l.0, &[&l.1])).collect::<Vec<_>>().join("\n")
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
