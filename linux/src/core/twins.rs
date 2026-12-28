//! Two folders side by side: what is missing or older on one side, and files with the same content.

use crate::checksums::sha256;
use crate::folder::{Folder, same_time_and_size};
use crate::names::sort_key;
use crate::transfer::Source;
use crate::{Cancel, Error, Result};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::OsStr;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

pub struct Difference {
    pub name: String,
    pub to_right: bool,
    /// The file is on both sides, and the newer one replaces the other
    pub replaces: bool,
    /// None for a folder
    pub size: Option<i64>,
    pub modified: i64,
    pub source: Source,
}

/// What is missing or older on one of the two sides. Folders that are on both sides are not opened, and links are left
/// alone. Without `hidden`, hidden files are only counted: the second result says how many of them differ.
pub fn differences(left: &Path, right: &Path, hidden: bool, cancel: &Cancel) -> Result<(Vec<Difference>, usize)> {
    let read = |path: &Path| {
        let folder = Folder::read(path, true, cancel);
        match &folder.error {
            Some(error) => Err(Error::Text(error.clone())),
            None => Ok(folder),
        }
    };
    let (l, r) = (read(left)?, read(right)?);
    cancel.check()?;
    let mut names: BTreeMap<(Vec<u8>, &OsStr), [Option<&crate::folder::Item>; 2]> = BTreeMap::new();
    for (side, folder) in [&l, &r].into_iter().enumerate() {
        for item in folder.items.iter().filter(|i| !i.is_parent && !i.is_link) {
            let name = folder.raw_name(item);
            let mut key = Vec::new();
            sort_key(&name.to_string_lossy(), &mut key);
            names.entry((key, name)).or_default()[side] = Some(item);
        }
    }
    let (mut list, mut skipped) = (Vec::new(), 0);
    for ((_, name), sides) in names {
        let (from, to_right, replaces) = match sides {
            [Some(a), Some(b)] if a.is_folder || b.is_folder || same_time_and_size(a.modified, a.size(), b.modified, b.size()) => continue,
            [Some(a), Some(b)] => (if a.modified >= b.modified { a } else { b }, a.modified >= b.modified, true),
            // A link of the same name is on the other side
            [Some(_), None] if r.find(name).is_some() => continue,
            [None, Some(_)] if l.find(name).is_some() => continue,
            [Some(a), None] => (a, true, false),
            [None, Some(b)] => (b, false, false),
            [None, None] => continue,
        };
        if from.is_hidden && !hidden {
            skipped += 1;
            continue;
        }
        let (here, there) = if to_right { (left, right) } else { (right, left) };
        list.push(Difference {
            name: name.to_string_lossy().into_owned(),
            to_right,
            replaces,
            size: (!from.is_folder).then(|| from.size()),
            modified: from.modified,
            source: Source { from: here.join(name), to: there.join(name) },
        });
    }
    Ok((list, skipped))
}

pub struct Twin {
    pub path: PathBuf,
    pub size: i64,
    pub modified: i64,
}

/// Groups of files with the same content, the largest first: compared by size, then by checksum.
/// Links do not count, and neither does one file under two names: deleting those would free nothing.
pub fn same_files(folders: &[&Folder], cancel: &Cancel) -> Result<Vec<Vec<Twin>>> {
    let mut by_size: HashMap<i64, Vec<Twin>> = HashMap::new();
    for folder in folders {
        for item in folder.items.iter().filter(|i| !i.is_folder && !i.is_link && i.size() > 0) {
            by_size.entry(item.size()).or_default().push(Twin { path: folder.path_of(item), size: item.size(), modified: item.modified });
        }
    }
    cancel.expect(by_size.values().filter(|t| t.len() > 1).flatten().map(|t| t.size as u64).sum());
    let mut groups = Vec::new();
    let mut seen = HashSet::new();
    for twins in by_size.into_values().filter(|t| t.len() > 1) {
        let real: Vec<Twin> = twins.into_iter().filter(|t| t.path.symlink_metadata().is_ok_and(|m| m.is_file() && seen.insert((m.dev(), m.ino())))).collect();
        if real.len() < 2 {
            continue;
        }
        let mut by_sum: BTreeMap<String, Vec<Twin>> = BTreeMap::new();
        for twin in real {
            match sha256(&twin.path, cancel) {
                Ok(sum) => by_sum.entry(sum).or_default().push(twin),
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                Err(_) => {} // a file that cannot be read is not compared
            }
        }
        groups.extend(by_sum.into_values().filter(|g| g.len() > 1));
    }
    groups.sort_by(|a, b| b[0].size.cmp(&a[0].size).then_with(|| a[0].path.cmp(&b[0].path)));
    Ok(groups)
}
