//! Files of a phone for work that needs them on this computer: looking at them, opening them, copying them with F5.

use super::{App, PhonePlace, Source, is_phone, report};
use crate::ui::dialogs;
use crate::ui::style::{background, spawn};
use gtk::prelude::*;
use margib_core::archives::place as archives;
use margib_core::conflicts::{Conflict, Decision};
use margib_core::disks::space;
use margib_core::folder::{SharedFolder, kind_of};
use margib_core::names::{display_name, exists, size_text};
use margib_core::phone::import::End;
use margib_core::phone::order::{Order, safe_name};
use margib_core::phone::place::MEDIA;
use margib_core::phone::task::memo;
use margib_core::phone::{Item, Trouble};
use margib_core::place::{self, Place, cache};
use margib_core::text::{t, tf};
use margib_core::transfer::Job;
use margib_core::{Cancel, Error, Result};
use std::collections::VecDeque;
use std::fs::{self, File};
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Duration, SystemTime};

/// Larger files are copied with F5
const LARGEST: i64 = 500 << 20;

/// Files that were already looked at. They are gone when the program ends.
#[derive(Default)]
pub struct Fetched {
    /// The path on the phone with its time and size, and the copy; the oldest one first
    files: VecDeque<((PathBuf, i64, i64), PathBuf)>,
    /// The file that is fetched for the preview
    preview: Cancel,
    number: u32,
}

/// Whether a file is only a copy for looking at, so changing it would change nothing on the phone.
pub fn is_fetched(path: &Path) -> bool {
    path.starts_with(cache())
}

pub fn forget_fetched() {
    let _ = fs::remove_dir_all(cache());
}

fn fetch(place: &dyn Place, folder: &SharedFolder, item: u32, to: &Path, cancel: &Cancel) -> Result<()> {
    if let Some(folder) = to.parent().and_then(|p| p.file_name()) {
        place::cache_folder(&folder.to_string_lossy())?;
    }
    let part = to.with_extension("part");
    let result = place.contents(folder, &[item], cancel, &mut |_, from| {
        let mut out = File::create(&part)?;
        let mut buffer = vec![0; 1 << 20];
        loop {
            cancel.check()?;
            let n = from.read(&mut buffer)?;
            if n == 0 {
                let modified = folder.items[item as usize].modified.max(0) as u64;
                out.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(modified))?;
                // Changes in this copy would be lost
                out.set_permissions(fs::Permissions::from_mode(0o400))?;
                return Ok(fs::rename(&part, to)?);
            }
            out.write_all(&buffer[..n])?;
            cancel.advance(n);
        }
    });
    if result.is_err() {
        let _ = fs::remove_file(part);
    }
    if cancel.is_set() { Err(Error::Cancelled) } else { result }
}

/// What F5 is going to do.
struct Plan {
    items: Vec<Item>,
    folders: Vec<PathBuf>,
    conflicts: Vec<(usize, Conflict)>,
}

fn plan(phone: &PhonePlace, paths: &[PathBuf], order: &Order, target: &Path, cancel: &Cancel) -> Result<Plan> {
    let (items, folders) = phone.collect(paths, cancel).map_err(|e| if matches!(e, Trouble::Cancelled) { Error::Cancelled } else { Error::Text(phone.why(e)) })?;
    let needed: u64 = items.iter().map(|i| i.size).sum();
    if let Some(space) = space(target).filter(|s| (s.free as u64) < needed) {
        let values: [&dyn std::fmt::Display; 3] = [&display_name(target), &size_text(needed as i64), &size_text(space.free)];
        return Err(Error::Text(tf("Not enough space on {0}: {1} needed, {2} free. Nothing was copied.", &values)));
    }
    let conflict = |(n, item): (usize, &Item)| {
        let to = target.join(order.folder(item, None, false)).join(safe_name(item.name()));
        let old = to.symlink_metadata().ok().filter(|m| m.is_file())?;
        use std::os::unix::fs::MetadataExt;
        let from = Path::new(phone.key()).join(&item.path);
        Some((
            n,
            Conflict { from, to, from_size: item.size as i64, to_size: old.len() as i64, from_time: item.modified, to_time: old.mtime(), from_folder: false, to_folder: false },
        ))
    };
    let conflicts = items.iter().enumerate().filter_map(conflict).collect();
    let folders = folders.iter().map(|f| target.join(order.folder(&Item { path: format!("{f}/"), size: 0, modified: 0 }, None, false))).collect();
    Ok(Plan { items, folders, conflicts })
}

impl App {
    /// Where a file that was fetched comes from.
    pub fn origin_of(&self, path: &Path) -> PathBuf {
        self.phones.fetched.borrow().files.iter().find(|f| f.1 == path).map_or_else(|| path.into(), |f| f.0.0.clone())
    }

    /// The copy has other contents now than the file had when it was fetched, so it is no answer to the next look.
    pub fn forget_contents(&self, copy: &Path) {
        self.phones.fetched.borrow_mut().files.iter_mut().filter(|f| f.1 == copy).for_each(|f| f.0.1 = -1);
    }

    /// The same for a file that is known only by its path.
    pub async fn one_local_file(self: &Rc<Self>, path: &Path) -> Option<PathBuf> {
        let Some(place) = place::of(path) else { return Some(path.into()) };
        let own = path.to_path_buf();
        let folder = background(move || place.everything(&[own], &Cancel::default())).await.ok()?;
        let n = folder.items.iter().position(|i| folder.path_of(i) == path)?;
        self.local_file(&folder.into(), n as u32, true).await
    }

    /// The current file of the list as a file of this computer. One from a phone is fetched first.
    pub async fn local_file(self: &Rc<Self>, folder: &SharedFolder, n: u32, is_asked: bool) -> Option<PathBuf> {
        let item = &folder.items[n as usize];
        let path = folder.path_of(item);
        let Some(place) = place::of(&path) else {
            return match self.reach(&path, false).await {
                Ok(()) => Some(path),
                Err(refusal) if is_asked => {
                    dialogs::info(&self.window, &display_name(&path), &refusal.why);
                    None
                }
                Err(_) => None,
            };
        };
        let size = item.size().max(0);
        let key = (path.clone(), size, item.modified);
        self.phones.fetched.borrow().preview.cancel();
        let known = self.phones.fetched.borrow().files.iter().find(|f| f.0 == key).map(|f| f.1.clone());
        if known.as_ref().is_some_and(|k| exists(k)) {
            return known;
        }
        let (name, is_near) = (display_name(&path), place.is_near());
        if !(is_asked && is_near) && !place.is_quick(&path, size, kind_of(&path)) {
            if !is_asked {
                return None;
            }
            if size > LARGEST {
                dialogs::info(&self.window, &name, &tf("This file has {0}. Copy it to the computer first (F5).", &[&size_text(size)]));
                return None;
            }
            let question = tf("This file has {0} and has to be fetched from the phone first.", &[&size_text(size)]);
            if !dialogs::confirm(&self.window, &name, &question, t("Fetch"), false).await {
                return None;
            }
        }
        let (to, old) = {
            let mut fetched = self.phones.fetched.borrow_mut();
            fetched.number += 1;
            let mut left = LARGEST - size;
            let kept = fetched
                .files
                .iter()
                .rev()
                .take_while(|f| {
                    left -= f.0.1;
                    left >= 0
                })
                .count();
            let old = fetched.files.len() - kept;
            let old: Vec<PathBuf> = fetched.files.drain(..old).map(|f| f.1).collect();
            (cache().join(fetched.number.to_string()).join(safe_name(&name)), old)
        };
        let (own, folder) = (to.clone(), folder.clone());
        let run = move |cancel: &Cancel| {
            old.iter().filter_map(|p| p.parent()).for_each(|p| drop(fs::remove_dir_all(p)));
            fetch(&*place, &folder, n, &own, cancel)
        };
        let is_here = if is_asked {
            let note = if is_near { t("Reading…") } else { t("Fetching from the phone…") };
            self.work(&name, note, move |cancel| {
                cancel.expect(size as u64);
                run(cancel)
            })
            .await
            .is_some()
        } else {
            let cancel = Cancel::default();
            self.phones.fetched.borrow_mut().preview = cancel.clone();
            background(move || run(&cancel)).await.is_ok()
        };
        is_here.then(|| {
            self.phones.fetched.borrow_mut().files.push_back((key, to.clone()));
            to
        })
    }

    /// F5 on a phone: names and folders stay as they are, and existing files are asked about first.
    /// F6 does the same, and asks at the end whether the files may go.
    pub fn copy_from_place(self: &Rc<Self>, paths: Vec<PathBuf>, target: PathBuf, moves: bool) {
        let Some(first) = paths.first() else { return };
        let Some(phone) = self.phones.place(first) else {
            if let Some(place) = place::of(first) {
                let sources = paths.iter().cloned().filter_map(|from| Some(margib_core::transfer::Source { to: target.join(from.file_name()?), from })).collect();
                let app = self.clone();
                spawn(async move {
                    if let Some(archive) = archives::of(&paths[0])
                        && !app.is_wanted(&archive, paths).await
                    {
                        return;
                    }
                    app.run_job(false, move |ask| Job::from_place(place, sources, &target, Some(ask)));
                });
            }
            return;
        };
        let address = phone.address();
        if paths.contains(&Path::new(phone.key()).join(MEDIA)) {
            // For all photos there is a window that sorts them
            return self.import_photos(Some(&address));
        }
        let app = self.clone();
        let base = self.panel(self.active()).path();
        let base = phone.inside(&base).unwrap_or_else(|| MEDIA.into());
        spawn(async move {
            if moves {
                let text = t("The files disappear from the phone only after their copies are verified and you confirm it.");
                if !dialogs::confirm(&app.window, t("Move"), text, t("Copy and verify"), false).await {
                    return;
                }
            }
            let mut order = Order::below(&base, false);
            let (own, planned, to, name) = (phone.clone(), order.clone(), target.clone(), phone.name());
            let run = move |cancel: &Cancel| plan(&own, &paths, &planned, &to, cancel);
            let Some(Plan { mut items, folders, conflicts }) = app.work(&name, t("Reading…"), run).await else { return };
            if !conflicts.is_empty() {
                let (numbers, list): (Vec<_>, Vec<_>) = conflicts.into_iter().unzip();
                // The journal of the phone keeps one answer for all files
                let Some(decisions) = app.ask_conflicts(&app.window, list.clone(), false).await.decisions(&list) else { return };
                order.replaces = decisions.contains(&Decision::Replace);
                numbers.into_iter().zip(decisions).rev().filter(|(_, d)| *d == Decision::Skip).for_each(|(n, _)| drop(items.remove(n)));
            }
            let made = background(move || folders.iter().try_for_each(fs::create_dir_all)).await;
            if let Err(e) = made {
                return dialogs::info(&app.window, &name, &Error::from(e).to_string());
            }
            if items.is_empty() {
                return app.refresh_both(app.active(), Default::default()).await;
            }
            let source = Source { title: name, is_phone: is_phone(&address), address };
            let task = app.copy_from_phone(&source, target, items, memo(&order, true));
            if moves {
                app.phones.moves.borrow_mut().push(task);
            }
        });
    }

    /// The window for photos shows its results itself; after F5 only problems are worth a word.
    pub(super) async fn tell_end(self: &Rc<Self>, task: &Arc<margib_core::phone::task::Task>) {
        let Some(outcome) = task.outcome() else { return };
        // Only in this run of the program: a wish to delete is never remembered
        let is_move = self.phones.moves.borrow().iter().any(|m| Arc::ptr_eq(m, task));
        self.phones.moves.borrow_mut().retain(|m| !Arc::ptr_eq(m, task));
        if !outcome.journal.head.memo.starts_with("below\t") {
            return;
        }
        if is_move && matches!(outcome.end, End::Done) && !outcome.checked.is_empty() {
            self.finish_move(&outcome).await;
        }
        match outcome.end {
            End::Cancelled => {}
            End::Done if outcome.failed().next().is_some() => report::show(self.window.upcast_ref(), &outcome, true),
            End::Done => {}
            _ => dialogs::info(&self.window, &task.title, &outcome.text()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The editor asks this before it lets anybody write.
    #[test]
    fn only_copies_from_the_phone_count_as_fetched() {
        let home = gtk::glib::user_cache_dir();
        assert!(is_fetched(&cache().join("3/notes.txt")));
        for own in ["notes.txt", "margib-files/notes.txt", "margib-files/phones/notes.txt"] {
            assert!(!is_fetched(&home.join(own)), "{own}");
        }
        assert!(!is_fetched(Path::new("/run/user/1000/gvfs/sftp:host=example.org/notes.txt")));
    }
}
