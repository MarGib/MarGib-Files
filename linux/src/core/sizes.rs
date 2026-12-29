//! Sizes of folders, counted in the background and remembered.

use crate::folder::{Folder, Item, open_dir};
use crate::{Cancel, Result, links};
use rustix::fs::{AtFlags, FileType, fstat, statat};
use std::collections::HashMap;
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{LazyLock, Mutex};

static KNOWN: LazyLock<Mutex<HashMap<PathBuf, i64>>> = LazyLock::new(Default::default);

pub fn add_known(folder: &Folder) {
    let known = KNOWN.lock().unwrap();
    if known.is_empty() {
        return;
    }
    for item in folder.items.iter().filter(|i| i.is_folder && !i.is_parent) {
        if let Some(size) = known.get(&folder.path_of(item)) {
            item.set_size(*size);
        }
    }
}

/// Something has changed there, so the folders above it have other sizes too.
pub fn forget(path: &Path) {
    let mut known = KNOWN.lock().unwrap();
    path.ancestors().for_each(|p| _ = known.remove(p));
}

/// Forgets the sizes of everything inside a folder.
pub fn forget_in(path: &Path) {
    KNOWN.lock().unwrap().retain(|p, _| !p.starts_with(path));
}

/// All files below a path. Other disks that are attached inside are left out.
pub fn of_tree(path: &Path, cancel: &Cancel) -> Result<i64> {
    let mut total = 0;
    let mut disk = None;
    let mut folders = vec![path.to_path_buf()];
    while let Some(at) = folders.pop() {
        cancel.check()?;
        let Ok(mut dir) = open_dir(&at) else { continue };
        let Ok(this) = dir.fd().and_then(fstat) else { continue };
        if *disk.get_or_insert(this.st_dev) != this.st_dev {
            continue;
        }
        let mut files = Vec::new();
        for (name, kind) in links::inside(&at, &mut dir).into_iter().flatten() {
            match kind {
                FileType::Directory => folders.push(at.join(OsStr::from_bytes(name.to_bytes()))),
                FileType::RegularFile => files.push(name),
                _ => {}
            }
        }
        if let Ok(fd) = dir.fd() {
            let size = |name| statat(fd, name, AtFlags::SYMLINK_NOFOLLOW).map_or(0, |s| s.st_size);
            total += files.iter().map(size).sum::<i64>();
        }
    }
    Ok(total)
}

/// Counts one folder of a list.
pub fn count_one(folder: &Folder, n: usize, cancel: &Cancel) {
    if let Some(item) = folder.items.get(n).filter(|i| i.is_folder && !i.is_parent && !i.is_link) {
        count_item(folder, item, cancel);
    }
}

fn count_item(folder: &Folder, item: &Item, cancel: &Cancel) -> bool {
    let path = folder.path_of(item);
    let size = folder.place.as_ref().map_or_else(|| of_tree(&path, cancel), |p| p.size(&path, cancel));
    let Ok(size) = size else { return false };
    item.set_size(size);
    KNOWN.lock().unwrap().insert(path, size);
    true
}

/// Counts the folders of a list; each one gets its size as soon as it is known. Blocks until all are done.
pub fn count(folder: &Folder, again: bool, cancel: &Cancel) {
    let waiting: Vec<_> = folder.items.iter().filter(|i| i.is_folder && !i.is_parent && !i.is_link && (again || i.size() < 0)).collect();
    let next = AtomicUsize::new(0);
    let work = || {
        while let Some(item) = waiting.get(next.fetch_add(1, Ordering::Relaxed)) {
            if !count_item(folder, item, cancel) {
                return;
            }
        }
    };
    std::thread::scope(|scope| {
        for _ in 1..waiting.len().min(3) {
            scope.spawn(work);
        }
        work();
    });
}
