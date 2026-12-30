//! Earlier versions in the clouds, and files that come back from there.

use super::look::is_there;
use super::plan::{Backup, Target};
use crate::crypt::{self, Key};
use crate::files::{self, Copy};
use crate::names::{self, date};
use crate::www::compare::files_here;
use crate::www::record::{Record, key};
use crate::www::skip::{Skip, is_own};
use crate::{Cancel, Error, Result, clouds, disks, fail};
use gtk::glib;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

const FORM: &str = "%Y-%m-%d %H.%M.%S";

/// The name of a folder for a moment: "2026-12-30 14.02.11"
pub fn stamp(seconds: i64) -> String {
    date(seconds, FORM)
}

/// The moment of such a folder.
pub fn moment(stamp: &str) -> Option<i64> {
    let numbers: Vec<i32> = stamp.split([' ', '-', '.']).map(|n| n.parse().ok()).collect::<Option<_>>()?;
    let [year, month, day, hour, minute, second] = numbers[..] else { return None };
    glib::DateTime::from_local(year, month, day, hour, minute, f64::from(second)).ok().map(|d| d.to_unix())
}

fn folder(backup: &Backup, target: &Target) -> PathBuf {
    backup.base(target).join(&backup.versions)
}

/// All moments of which there are earlier versions, the oldest first.
pub fn stamps(backup: &Backup, target: &Target) -> Vec<String> {
    let entries = std::fs::read_dir(folder(backup, target)).into_iter().flatten().flatten();
    let mut all: Vec<String> =
        entries.filter(|e| e.file_type().is_ok_and(|k| k.is_dir())).filter_map(|e| e.file_name().into_string().ok()).filter(|n| moment(n).is_some()).collect();
    all.sort();
    all
}

pub fn path_in(backup: &Backup, target: &Target, stamp: &str, path: &Path) -> PathBuf {
    folder(backup, target).join(stamp).join(backup.name_there(path))
}

/// Files in one folder of a cloud, with their real places and sizes.
fn files_in(top: &Path, skip: &Skip, cancel: &Cancel) -> Result<Vec<(PathBuf, u64)>> {
    let all = files_here(top, skip, false, cancel)?;
    Ok(all.files.into_values().filter(|(path, _)| !is_own(path)).map(|(path, here)| (path, here.size)).collect())
}

#[derive(Clone, Debug, PartialEq)]
pub struct Old {
    pub stamp: String,
    pub at: i64,
    pub files: Vec<(PathBuf, u64)>,
}

impl Old {
    pub fn size(&self) -> u64 {
        self.files.iter().map(|f| f.1).sum()
    }
}

/// The earlier versions in one cloud, the oldest first.
pub fn old(backup: &Backup, target: &Target, cancel: &Cancel) -> Result<Vec<Old>> {
    if !is_there(target) {
        return Ok(Vec::new());
    }
    let mut all = Vec::new();
    for stamp in stamps(backup, target) {
        let mut files = files_in(&folder(backup, target).join(&stamp), &Skip::default(), cancel)?;
        files.sort();
        all.push(Old { at: moment(&stamp).unwrap_or_default(), files, stamp });
    }
    Ok(all)
}

/// Deletes exactly the files of the list that the user has seen. Gives back how many bytes are free now.
pub fn free(backup: &Backup, target: &Target, list: &[Old], cancel: &Cancel) -> Result<u64> {
    let mut freed = 0;
    for old in list {
        // Nothing but a folder of earlier versions may be emptied here
        if moment(&old.stamp).is_none() {
            continue;
        }
        let top = folder(backup, target).join(&old.stamp);
        let mut folders: HashSet<PathBuf> = HashSet::new();
        for (path, size) in &old.files {
            cancel.check()?;
            std::fs::remove_file(top.join(path))?;
            freed += size;
            folders.extend(path.ancestors().skip(1).map(Path::to_path_buf));
        }
        let mut folders: Vec<PathBuf> = folders.into_iter().collect();
        folders.sort_by_key(|f| std::cmp::Reverse(f.components().count()));
        // Only empty ones go, so nothing that came in the meantime is lost
        folders.iter().for_each(|f| drop(std::fs::remove_dir(top.join(f))));
    }
    let _ = std::fs::remove_dir(folder(backup, target));
    Ok(freed)
}

/// A file that can come back.
#[derive(Clone, Debug, PartialEq)]
pub struct Back {
    /// As it was called on this computer
    pub path: PathBuf,
    pub from: PathBuf,
    pub size: u64,
    /// The moment when it was replaced, for an earlier version
    pub until: Option<i64>,
}

/// The files of a cloud as they were before the copy of a moment, or as they are now.
pub fn as_of(backup: &Backup, target: &Target, before: Option<&str>, record: Option<&Record>, cancel: &Cancel) -> Result<Vec<Back>> {
    if !is_there(target) {
        return fail("The folder of this cloud is not there now.");
    }
    let base = backup.base(target);
    let plain = |path: &Path| match path.file_name().and_then(|n| n.to_str()).and_then(crypt::plain_name) {
        Some(name) => path.with_file_name(name),
        None => path.to_path_buf(),
    };
    let mut all: HashMap<PathBuf, Back> = HashMap::new();
    if base.is_dir() {
        for (path, size) in files_in(&base, &Skip::new([format!("/{}", backup.versions)]), cancel)? {
            let shown = plain(&path);
            all.insert(key(&shown), Back { path: shown, from: base.join(&path), size, until: None });
        }
    }
    if let Some(before) = before {
        let since = moment(before).unwrap_or_default();
        // What was copied for the first time later was not there yet
        all.retain(|path, _| record.and_then(|r| r.sent.get(path)).is_none_or(|sent| sent.at < since));
        // From the newest to the oldest, so the one closest to the moment stays
        for stamp in stamps(backup, target).into_iter().rev().filter(|s| s.as_str() >= before) {
            let top = folder(backup, target).join(&stamp);
            for (path, size) in files_in(&top, &Skip::default(), cancel)? {
                let shown = plain(&path);
                all.insert(key(&shown), Back { path: shown, from: top.join(&path), size, until: moment(&stamp) });
            }
        }
    }
    let mut all: Vec<Back> = all.into_values().collect();
    all.sort_by_cached_key(|b| names::path_key(&b.path));
    Ok(all)
}

/// Copies files into a folder that nobody has used yet. One bad file does not stop the others. Gives back what did not work.
pub fn restore(files: &[Back], to: &Path, password: Option<&str>, cancel: &Cancel) -> Result<Vec<(PathBuf, Error)>> {
    if names::exists(to) {
        return fail("This name is already there.");
    }
    let size: u64 = files.iter().map(|f| f.size).sum();
    if disks::space(to.parent().unwrap_or(to)).is_some_and(|s| s.free < size as i64) {
        return fail("There is not enough space for it.");
    }
    std::fs::create_dir(to)?;
    let mut problems = Vec::new();
    let mut last: Option<Key> = None;
    cancel.expect(size.max(1));
    for file in files {
        cancel.check()?;
        let target = to.join(&file.path);
        let quiet = cancel.quiet();
        let mut one = || -> Result<()> {
            std::fs::create_dir_all(target.parent().unwrap_or(to))?;
            if crypt::salt_of(&file.from).is_some() && file.from.extension().is_some_and(|e| e == "mgenc") && file.path.extension() != file.from.extension() {
                let Some(password) = password else { return fail("The password is needed for it.") };
                crypt::decrypt_with(&file.from, &target, password, &mut last, &quiet)?;
                let time = file.from.metadata()?.modified()?;
                let _ = std::fs::File::options().write(true).open(&target).and_then(|f| f.set_modified(time));
                return Ok(());
            }
            files::copy_file(&file.from, &target, Copy::default(), &quiet, &mut |_: i64| quiet.check())
        };
        match one() {
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            Err(e) => problems.push((file.path.clone(), e)),
            Ok(()) => {}
        }
        cancel.advance(file.size as usize);
    }
    Ok(problems)
}

/// Whether reading these files loads them from the account.
pub fn is_loaded(target: &Target) -> bool {
    target.is_disk || clouds::around(&target.path) == Some(true)
}
