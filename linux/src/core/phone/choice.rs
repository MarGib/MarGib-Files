//! Which files are copied: kinds, dates and folders, always whole units, and as much as fits on the disk.

use super::order::date_of;
use super::{Item, date};
use std::collections::HashMap;

const PHOTOS: [&str; 21] =
    ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif", "tif", "tiff", "bmp", "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "raf", "jxl"];
const FILMS: [&str; 10] = ["mp4", "mov", "m4v", "3gp", "avi", "mkv", "mts", "m2ts", "webm", "mpg"];
/// Changes and descriptions of the photo with the same name
const SIDES: [&str; 2] = ["aae", "xmp"];
/// The film of a Live Photo takes three seconds
const LARGEST_LIVE: u64 = 50 << 20;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Photo,
    Film,
    Side,
}

pub fn kind_of(name: &str) -> Option<Kind> {
    let ending = name.rsplit_once('.').filter(|(stem, _)| !stem.is_empty())?.1.to_lowercase();
    let is_in = |list: &[&str]| list.contains(&ending.as_str());
    match () {
        () if name.starts_with('.') => None,
        () if is_in(&PHOTOS) => Some(Kind::Photo),
        () if is_in(&FILMS) => Some(Kind::Film),
        () if is_in(&SIDES) => Some(Kind::Side),
        () => None,
    }
}

/// Files that belong together: a Live Photo, RAW with JPG, a photo with its changes. `IMG_E1234` is the changed `IMG_1234`.
fn unit_name(path: &str) -> String {
    let (folder, name) = path.rsplit_once('/').unwrap_or(("", path));
    // `IMG_1.JPG.xmp` belongs to `IMG_1.JPG`
    let mut stem = name.rsplit_once('.').map_or(name, |n| n.0);
    if kind_of(name) == Some(Kind::Side) && kind_of(stem).is_some() {
        stem = stem.rsplit_once('.').map_or(stem, |n| n.0);
    }
    let stem = stem.to_lowercase();
    let stem = stem.strip_prefix("img_e").filter(|n| n.starts_with(|c: char| c.is_ascii_digit())).map(|n| format!("img_{n}")).unwrap_or(stem);
    format!("{folder}/{stem}")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Kinds {
    #[default]
    All,
    Photos,
    Films,
}

/// Days in seconds; the end does not belong to it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Dates {
    pub from: i64,
    pub to: i64,
}

impl Default for Dates {
    fn default() -> Self {
        Dates { from: i64::MIN, to: i64::MAX }
    }
}

/// The files of a phone, put together into units.
#[derive(Default)]
pub struct Units {
    pub units: Vec<Unit>,
}

#[derive(Clone, Debug)]
pub struct Unit {
    /// Numbers of the items
    pub items: Vec<usize>,
    pub size: u64,
    /// The oldest date of its photos
    pub date: Option<i64>,
    pub has_photo: bool,
    pub has_film: bool,
}

impl Units {
    pub fn of(items: &[Item]) -> Self {
        let mut found: HashMap<String, usize> = HashMap::with_capacity(items.len());
        let mut units: Vec<Unit> = Vec::with_capacity(items.len());
        for (at, item) in items.iter().enumerate() {
            let number = *found.entry(unit_name(&item.path)).or_insert_with(|| {
                units.push(Unit { items: Vec::new(), size: 0, date: None, has_photo: false, has_film: false });
                units.len() - 1
            });
            let unit = &mut units[number];
            unit.items.push(at);
            unit.size += item.size;
            unit.date = [unit.date, date_of(item, None)].into_iter().flatten().min();
        }
        for unit in &mut units {
            let kind = |at: &usize| kind_of(items[*at].name());
            unit.has_photo = unit.items.iter().any(|i| kind(i) == Some(Kind::Photo));
            // The short film of a photo is a part of it
            unit.has_film = unit.items.iter().any(|i| {
                let is_live = unit.has_photo && items[*i].size <= LARGEST_LIVE && items[*i].name().to_lowercase().ends_with(".mov");
                kind(i) == Some(Kind::Film) && !is_live
            });
        }
        // A description without its photo is nothing to look at
        units.retain(|u| u.has_photo || u.has_film);
        Units { units }
    }

    /// Units that fit the kinds and the dates. A file without a date is there only when all dates are.
    pub fn chosen(&self, kinds: Kinds, dates: Dates, is_wanted: impl Fn(usize) -> bool) -> Vec<&Unit> {
        let fits = |unit: &&Unit| {
            let kind = match kinds {
                Kinds::All => true,
                Kinds::Photos => unit.has_photo,
                Kinds::Films => unit.has_film,
            };
            let date = dates == Dates::default() || unit.date.is_some_and(|d| (dates.from..dates.to).contains(&d));
            kind && date && unit.items.iter().any(|i| is_wanted(*i))
        };
        self.units.iter().filter(fits).collect()
    }
}

/// How much room a file takes on a disk that gives it whole blocks.
pub fn on_disk(size: u64, block: u64) -> u64 {
    size.div_ceil(block.max(1)) * block.max(1)
}

/// The oldest units, one after another until the first that does not fit, so it is clear what is left. Gives back
/// how many of them there are and the last date.
pub fn oldest_that_fit(units: &mut [(&Unit, u64)], room: u64) -> (usize, Option<i64>) {
    units.sort_by_key(|(unit, _)| (unit.date.unwrap_or(i64::MIN), unit.items.first().copied()));
    let mut left = room;
    let count = units.iter().take_while(|(_, size)| left.checked_sub(*size).map(|l| left = l).is_some()).count();
    (count, count.checked_sub(1).and_then(|last| units[last].0.date).filter(|d| date::is_likely(*d)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(path: &str, size: u64) -> Item {
        Item { path: path.into(), size, modified: 1_700_000_000 }
    }

    #[test]
    fn units_are_never_divided() {
        let items = [
            item("DCIM/IMG_1234.HEIC", 10),
            item("DCIM/IMG_1234.MOV", 20),
            item("DCIM/IMG_E1234.HEIC", 5),
            item("DCIM/IMG_1234.AAE", 1),
            item("DCIM/20200101_101010.jpg", 3),
            item("DCIM/20200101_101010.DNG", 30),
            item("DCIM/20200101_101010.jpg.xmp", 1),
            item("DCIM/film.mp4", 1000),
            item("Movies/IMG_1234.MOV", 7),
            item("DCIM/alone.xmp", 1),
        ];
        let units = Units::of(&items);
        let all: Vec<Vec<usize>> = units.units.iter().map(|u| u.items.clone()).collect();
        assert_eq!(all, [vec![0, 1, 2, 3], vec![4, 5, 6], vec![7], vec![8]]);
        let sizes = |kinds| units.chosen(kinds, Dates::default(), |_| true).iter().map(|u| u.size).collect::<Vec<_>>();
        assert_eq!((sizes(Kinds::Photos), sizes(Kinds::Films)), (vec![36, 34], vec![1000, 7]));
        // A folder that was not chosen
        assert_eq!(units.chosen(Kinds::Films, Dates::default(), |i| items[i].path.starts_with("DCIM")).len(), 1);
        let dates = Dates { from: 1_577_000_000, to: 1_600_000_000 };
        assert_eq!(units.chosen(Kinds::All, dates, |_| true).len(), 1);
    }

    #[test]
    fn a_part_ends_where_the_room_does() {
        let items: Vec<Item> = [("20210101", 30), ("20190101", 10), ("20200101", 50), ("20180101", 5)].map(|(d, s)| item(&format!("{d}.jpg"), s)).to_vec();
        let units = Units::of(&items);
        let mut sized: Vec<_> = units.units.iter().map(|u| (u, u.size)).collect();
        // The one from 2021 would fit, but then there would be a gap
        let (count, last) = oldest_that_fit(&mut sized, 60);
        assert_eq!((count, last), (2, date::of_name("20190101")));
        assert_eq!((on_disk(1, 4096), on_disk(8192, 4096), on_disk(0, 4096)), (4096, 8192, 0));
    }
}
