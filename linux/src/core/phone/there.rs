//! What the folder with the copies already holds.

use super::Item;
use super::choice::kind_of;
use super::date;
use super::journal::Known;
use super::order::safe_name;
use crate::Cancel;
use crate::names::split_name;
use gtk::glib;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// Size and date
pub type Stamp = (u64, i64, i64);

pub fn stamp_of(path: &Path) -> Option<Stamp> {
    let data = path.symlink_metadata().ok().filter(|d| d.is_file())?;
    Some((data.len(), data.mtime(), data.mtime_nsec()))
}

/// Disks of other systems see `É` and `é`, or two ways to write `é`, as one name.
pub fn key(name: &str) -> String {
    if name.is_ascii() { name.to_ascii_lowercase() } else { glib::normalize(glib::casefold(name), glib::NormalizeMode::DefaultCompose).into() }
}

/// `a (2).jpg` is a copy of `a.jpg`.
fn without_number(name: &str) -> Option<String> {
    let (stem, ending) = split_name(name);
    let (start, number) = stem.strip_suffix(')')?.rsplit_once(" (")?;
    (!number.is_empty() && number.bytes().all(|b| b.is_ascii_digit())).then(|| format!("{start}{ending}"))
}

/// The clock of a phone may be in another time zone.
fn is_same_time(a: i64, b: i64) -> bool {
    let apart = a.abs_diff(b);
    apart <= 2 || apart <= 14 * 3600 && matches!(apart % 900, 0..=2 | 898..)
}

#[derive(Default)]
pub struct There {
    names: HashMap<String, Vec<(PathBuf, Stamp)>>,
    pub sizes: HashMap<u64, Vec<PathBuf>>,
}

impl There {
    /// Photos and films in the folder and below it.
    pub fn read(target: &Path, cancel: &Cancel) -> Self {
        let mut there = There::default();
        let mut waiting = vec![(target.to_path_buf(), 0)];
        while let Some((folder, depth)) = waiting.pop().filter(|_| !cancel.is_set()) {
            for entry in fs::read_dir(&folder).into_iter().flatten().flatten() {
                let (Ok(kind), Ok(name)) = (entry.file_type(), entry.file_name().into_string()) else { continue };
                if kind.is_dir() && !name.starts_with('.') && depth < 32 {
                    waiting.push((entry.path(), depth + 1));
                } else if let Some(stamp) = (kind.is_file() && kind_of(&name).is_some()).then(|| stamp_of(&entry.path())).flatten() {
                    if let Some(plain) = without_number(&name) {
                        there.names.entry(key(&plain)).or_default().push((entry.path(), stamp));
                    }
                    there.names.entry(key(&name)).or_default().push((entry.path(), stamp));
                    there.sizes.entry(stamp.0).or_default().push(entry.path());
                }
            }
        }
        there
    }

    /// Whether an earlier copy is still in its place.
    pub fn has(&self, known: &Known) -> bool {
        self.sizes.get(&known.length).is_some_and(|l| l.contains(&known.path))
    }

    /// A file that is probably the same: its name and size say so. The date must fit too, unless the name holds
    /// it, because cameras use names again and some photos always have the same size. A file stands only for one.
    pub fn find(&self, item: &Item, converts: bool, used: &HashSet<PathBuf>) -> Option<&(PathBuf, Stamp)> {
        let same_time = |s: &Stamp| item.modified > 0 && is_same_time(s.1, item.modified);
        let has_date = || date::of_name(item.name()).is_some();
        let fits = |s: &Stamp| if s.0 == item.size { same_time(s) || has_date() } else { converts && same_time(s) };
        let candidates = self.names.get(&key(&safe_name(item.name())))?;
        candidates.iter().filter(|(p, s)| !used.contains(p) && fits(s)).min_by_key(|(_, s)| (s.0 != item.size, !same_time(s)))
    }
}

/// Copies in the folder that an earlier task has made.
pub fn known_in<'a>(copies: &'a [Known], volume: &'a str, target: &'a Path) -> impl Iterator<Item = &'a Known> {
    copies.iter().filter(move |k| k.volume == volume && k.path.starts_with(target))
}
