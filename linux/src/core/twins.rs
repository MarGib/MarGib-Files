//! Two folders side by side: what is missing or older on one side, and files with the same content.

use crate::checksums::sha256;
use crate::folder::{Folder, Info, Item, look, open_dir, same_time, same_time_and_size};
use crate::names::sort_key;
use crate::transfer::Source;
use crate::{Cancel, Error, Result, links};
use rustix::fs::FileType;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Instant;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Reason {
    Missing,
    /// It is on both sides, and the newer one would replace the other
    Newer,
    /// Of two files with one date and two sizes nobody knows which one is good
    SameDate,
    /// A file on one side, a folder on the other
    OtherKind,
    /// A folder on both sides, and how many differences there are in it
    Inside(usize),
    /// A folder on both sides that could not be read to the end
    Unread,
}

pub struct Difference {
    pub name: String,
    pub reason: Reason,
    pub to_right: bool,
    /// None for a folder
    pub size: Option<i64>,
    pub modified: i64,
    pub source: Source,
}

impl Difference {
    pub fn can_be_copied(&self) -> bool {
        matches!(self.reason, Reason::Missing | Reason::Newer | Reason::SameDate)
    }

    pub fn replaces(&self) -> bool {
        matches!(self.reason, Reason::Newer | Reason::SameDate)
    }
}

/// What two folders differ in, and what was left out.
#[derive(Default)]
pub struct Differences {
    pub list: Vec<Difference>,
    /// Hidden files that differ, on any level, when they are not asked for
    pub hidden: usize,
    /// Links, on any level: they are never followed
    pub links: usize,
    /// There was no time for all folders
    pub is_late: bool,
}

/// What is missing or older on one of the two sides. Folders that are on both sides are looked into, on every level,
/// but only to count what differs there. Names, sizes and dates are compared, never what is in the files.
pub fn differences(left: &Path, right: &Path, hidden: bool, until: Option<Instant>, cancel: &Cancel) -> Result<Differences> {
    let read = |path: &Path| {
        let folder = Folder::read(path, true, cancel);
        match &folder.error {
            Some(error) => Err(Error::Text(error.clone())),
            None => Ok(folder),
        }
    };
    let (l, r) = (read(left)?, read(right)?);
    cancel.check()?;
    let mut names: BTreeMap<(Vec<u8>, &OsStr), [Option<&Item>; 2]> = BTreeMap::new();
    for (side, folder) in [&l, &r].into_iter().enumerate() {
        for item in folder.items.iter().filter(|i| !i.is_parent) {
            let name = folder.raw_name(item);
            let mut key = Vec::new();
            sort_key(&name.to_string_lossy(), &mut key);
            names.entry((key, name)).or_default()[side] = Some(item);
        }
    }
    let mut found = Differences::default();
    let entry = |i: &Item| {
        if i.is_link {
            Entry::Link
        } else if i.is_folder {
            Entry::Folder
        } else {
            Entry::File(i.size(), i.modified)
        }
    };
    for ((_, name), sides) in names {
        let reason = match compare(sides.map(|s| s.map(entry))) {
            Verdict::Same => continue,
            Verdict::Link => {
                found.links += 1;
                continue;
            }
            Verdict::Both => {
                let is_shown = hidden || name.as_bytes()[0] != b'.';
                let inside = look_inside(&left.join(name), &right.join(name), is_shown.then_some(hidden), until, cancel)?;
                (found.hidden, found.links) = (found.hidden + inside.hidden, found.links + inside.links);
                found.is_late |= inside.is_late;
                match inside {
                    Inside { is_late: true, .. } => continue,
                    Inside { count: 1.., .. } => Reason::Inside(inside.count),
                    Inside { is_unread: true, .. } => Reason::Unread,
                    _ => continue,
                }
            }
            Verdict::Differ(reason) => reason,
        };
        let (from, to_right) = match sides {
            [Some(a), Some(b)] if a.modified < b.modified && reason != Reason::SameDate => (b, false),
            [None, Some(b)] => (b, false),
            [Some(a), _] => (a, true),
            [None, None] => continue,
        };
        if from.is_hidden && !hidden && reason != Reason::Unread {
            found.hidden += 1;
            continue;
        }
        let (here, there) = if to_right { (left, right) } else { (right, left) };
        found.list.push(Difference {
            name: name.to_string_lossy().into_owned(),
            reason,
            to_right,
            size: (!from.is_folder).then(|| from.size()),
            modified: from.modified,
            source: Source { from: here.join(name), to: there.join(name) },
        });
    }
    Ok(found)
}

#[derive(Clone, Copy)]
enum Entry {
    Link,
    Folder,
    /// Size and date
    File(i64, i64),
}

enum Verdict {
    Same,
    Link,
    /// A folder on both sides
    Both,
    Differ(Reason),
}

fn compare(sides: [Option<Entry>; 2]) -> Verdict {
    match sides {
        [Some(Entry::Link), _] | [_, Some(Entry::Link)] => Verdict::Link,
        [Some(Entry::Folder), Some(Entry::Folder)] => Verdict::Both,
        [Some(Entry::File(size_a, time_a)), Some(Entry::File(size_b, time_b))] => {
            if same_time_and_size(time_a, size_a, time_b, size_b) {
                Verdict::Same
            } else {
                Verdict::Differ(if same_time(time_a, time_b) { Reason::SameDate } else { Reason::Newer })
            }
        }
        [Some(_), Some(_)] => Verdict::Differ(Reason::OtherKind),
        _ => Verdict::Differ(Reason::Missing),
    }
}

#[derive(Default)]
struct Inside {
    count: usize,
    hidden: usize,
    links: usize,
    is_unread: bool,
    is_late: bool,
}

/// Counts what differs below two folders. `hidden` says whether hidden files count; None when the folders themselves
/// are hidden and not shown.
fn look_inside(left: &Path, right: &Path, hidden: Option<bool>, until: Option<Instant>, cancel: &Cancel) -> Result<Inside> {
    let mut found = Inside::default();
    let mut folders = vec![(PathBuf::new(), hidden.is_some())];
    while let Some((at, is_shown)) = folders.pop() {
        cancel.check()?;
        if until.is_some_and(|u| Instant::now() > u) {
            found.is_late = true;
            break;
        }
        let (Ok(mut l), Ok(r)) = (entries_of(&left.join(&at), cancel), entries_of(&right.join(&at), cancel)) else {
            cancel.check()?;
            found.is_unread = true;
            continue;
        };
        let only_right: Vec<_> = r.iter().filter(|(name, _)| !l.contains_key(*name)).map(|(name, e)| (name.clone(), [None, Some(*e)])).collect();
        let both = l.drain().map(|(name, e)| {
            let other = r.get(&name).copied();
            (name, [Some(e), other])
        });
        for (name, sides) in both.chain(only_right) {
            let is_shown = is_shown && (hidden == Some(true) || name.as_bytes()[0] != b'.');
            match compare(sides) {
                Verdict::Same => {}
                Verdict::Link => found.links += 1,
                Verdict::Both => folders.push((at.join(name), is_shown)),
                Verdict::Differ(_) if is_shown => found.count += 1,
                Verdict::Differ(_) => found.hidden += 1,
            }
        }
    }
    Ok(found)
}

/// Only files are asked for their size and date, so folders with few of them take next to no time.
fn entries_of(path: &Path, cancel: &Cancel) -> Result<HashMap<OsString, Entry>> {
    let mut dir = open_dir(path)?;
    if let Some(list) = links::list(path, dir.fd()?, cancel) {
        cancel.check()?;
        let entry = |i: Info| match i {
            _ if i.is_link => Entry::Link,
            _ if i.is_folder() => Entry::Folder,
            _ => Entry::File(i.size, i.modified),
        };
        return Ok(list.into_iter().map(|(name, info)| (OsString::from_vec(name.into_bytes()), entry(info))).collect());
    }
    let names = links::inside(path, &mut dir).into_iter().collect::<Result<Vec<_>>>()?;
    let fd = dir.fd()?;
    let mut all = HashMap::with_capacity(names.len());
    for (n, (name, kind)) in names.into_iter().enumerate() {
        if n % 256 == 0 {
            cancel.check()?;
        }
        let entry = match kind {
            FileType::Symlink => Entry::Link,
            FileType::Directory => Entry::Folder,
            _ => {
                let info = look(fd, &name)?;
                Entry::File(info.size, info.modified)
            }
        };
        all.insert(OsString::from_vec(name.into_bytes()), entry);
    }
    Ok(all)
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
