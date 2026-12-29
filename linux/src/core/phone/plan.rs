//! What will be copied, and whether it fits. Everything is counted from lists in memory.

use super::Item;
use super::choice::{Dates, Kinds, Unit, Units, oldest_that_fit, on_disk};
use super::journal::History;
use super::scan::group_of;
use super::target::Room;
use super::there::{There, known_in};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

/// The files of a phone, sorted out once.
#[derive(Default)]
pub struct Phoned {
    pub items: Vec<Item>,
    pub units: Units,
    pub converts: bool,
}

impl Phoned {
    pub fn new(items: Vec<Item>, converts: bool) -> Self {
        Phoned { units: Units::of(&items), items, converts }
    }

    /// What each folder has of the chosen kinds and dates.
    pub fn groups(&self, kinds: Kinds, dates: Dates) -> HashMap<&str, Sum> {
        let mut groups: HashMap<&str, Sum> = HashMap::new();
        for item in self.units.chosen(kinds, dates, |_| true).iter().flat_map(|u| &u.items).map(|n| &self.items[*n]) {
            groups.entry(group_of(&item.path)).or_default().add(item.size);
        }
        groups
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Wish {
    pub kinds: Kinds,
    pub dates: Dates,
    pub groups: HashSet<String>,
    /// Files that are copied to another disk come here too
    pub also_here: bool,
    /// Numbers of files that the user chose one by one. Then only they count, whatever else is chosen.
    pub picked: Option<HashSet<usize>>,
}

impl Wish {
    /// Files that belong together stay together.
    pub fn units<'a>(&self, phone: &'a Phoned) -> Vec<&'a Unit> {
        match &self.picked {
            Some(picked) => phone.units.units.iter().filter(|u| u.items.iter().any(|i| picked.contains(i))).collect(),
            None => phone.units.chosen(self.kinds, self.dates, |i| self.groups.contains(group_of(&phone.items[i].path))),
        }
    }
}

/// What is known about the copy of a file.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Copy {
    None,
    Elsewhere,
    Here,
}

impl Place {
    pub fn copy_of(&self, item: &Item, converts: bool) -> Copy {
        let copies = self.history.copies(item);
        if known_in(copies, &self.volume, &self.target).any(|k| self.there.has(k)) || self.there.find(item, converts, &HashSet::new()).is_some() {
            Copy::Here
        } else if copies.iter().any(|c| c.volume != self.volume) {
            Copy::Elsewhere
        } else {
            Copy::None
        }
    }
}

/// The folder for the copies, as it was read in the background.
#[derive(Default)]
pub struct Place {
    pub target: PathBuf,
    pub volume: String,
    pub there: There,
    pub history: History,
    pub room: Option<Room>,
    /// The folder for films that is there already, perhaps from another system or in another language
    pub films: Option<&'static str>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Sum {
    pub files: usize,
    pub bytes: u64,
}

impl Sum {
    fn add(&mut self, bytes: u64) {
        self.files += 1;
        self.bytes += bytes;
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Plan {
    /// Numbers of all chosen files; those that are already there only need to be checked
    pub chosen: Vec<usize>,
    pub to_copy: Sum,
    pub photos: Sum,
    pub films: Sum,
    pub there: Sum,
    /// Left out, because another disk has them
    pub elsewhere: Sum,
    /// What stays free, less than nothing when it does not fit
    pub left: Option<i64>,
    pub short: u64,
    pub too_large: Vec<usize>,
    /// The oldest part that fits, with its last date
    pub part: Option<(Vec<usize>, Sum, Option<i64>)>,
}

pub fn make(phone: &Phoned, wish: &Wish, place: &Place) -> Plan {
    let mut plan = Plan::default();
    let mut used = HashSet::new();
    let block = place.room.as_ref().map_or(4096, |r| r.block);
    let largest = place.room.as_ref().map_or(u64::MAX, |r| r.largest_file);
    let mut new: Vec<(&Unit, u64)> = Vec::new();
    let mut needed = 0;
    let mut copied = HashSet::new();
    for unit in wish.units(phone) {
        let mut size = 0;
        let mut is_new = false;
        for n in &unit.items {
            let item = &phone.items[*n];
            let copies = place.history.copies(item);
            // Files with the same content share one copy
            let own = known_in(copies, &place.volume, &place.target).find(|k| place.there.has(k)).map(|k| &k.path);
            let found = own.or_else(|| place.there.find(item, phone.converts, &used).map(|f| &f.0));
            if let Some(path) = found {
                used.insert(path.clone());
                plan.there.add(item.size);
            } else if !wish.also_here && wish.picked.is_none() && copies.iter().any(|c| c.volume != place.volume) {
                plan.elsewhere.add(item.size);
                continue;
            } else if item.size > largest {
                plan.too_large.push(*n);
                continue;
            } else {
                is_new = true;
                copied.insert(*n);
                size += on_disk(item.size, block);
                plan.to_copy.add(item.size);
                if unit.has_photo { &mut plan.photos } else { &mut plan.films }.add(item.size);
            }
            plan.chosen.push(*n);
        }
        needed += size;
        if is_new {
            new.push((unit, size));
        }
    }
    let Some(room) = &place.room else { return plan };
    plan.left = Some(room.free as i64 - needed as i64);
    if needed > 0 && needed + room.reserve > room.free {
        plan.short = needed + room.reserve - room.free;
        let (count, last) = oldest_that_fit(&mut new, room.free.saturating_sub(room.reserve));
        if count > 0 {
            let part = new[..count].iter().flat_map(|(u, _)| &u.items).filter(|n| copied.contains(*n));
            let left_out: HashSet<usize> = new[count..].iter().flat_map(|(u, _)| &u.items).copied().collect();
            let chosen: Vec<usize> = plan.chosen.iter().copied().filter(|n| !left_out.contains(n)).collect();
            let sum = part.fold(Sum::default(), |mut s, n| {
                s.add(phone.items[*n].size);
                s
            });
            plan.part = Some((chosen, sum, last));
        }
    }
    plan
}

/// Where copies of a phone go when nothing else was chosen.
pub fn usual_target(pictures: &Path, folder: &str, phone: &str) -> PathBuf {
    pictures.join(folder).join(super::order::safe_name(phone))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_and_the_part_that_fits() {
        let item = |path: &str, size| Item { path: path.into(), size, modified: 1_700_000_000 };
        let items = vec![item("DCIM/Camera/20210101.jpg", 100), item("DCIM/Camera/20210101.dng", 1000), item("DCIM/Camera/20200101.mp4", 3000), item("Download/20190101.jpg", 7)];
        let phone = Phoned::new(items, false);
        let wish = Wish { groups: ["DCIM/Camera".to_string()].into(), ..Default::default() };
        let room = |free| Some(Room { free, block: 1, reserve: 50, largest_file: u64::MAX });
        let plan = make(&phone, &wish, &Place { room: room(10_000), ..Default::default() });
        assert_eq!((plan.to_copy, plan.photos.files, plan.films.files), (Sum { files: 3, bytes: 4100 }, 2, 1));
        assert_eq!((plan.left, plan.short, plan.part), (Some(5900), 0, None));
        let plan = make(&phone, &wish, &Place { room: room(4000), ..Default::default() });
        assert_eq!((plan.left, plan.short), (Some(-100), 150));
        let part = plan.part.unwrap();
        assert_eq!((part.0, part.1), (vec![2], Sum { files: 1, bytes: 3000 }));
        // Not even the reserve is free
        let plan = make(&phone, &wish, &Place { room: room(20), ..Default::default() });
        assert_eq!((plan.left, plan.short, plan.part), (Some(-4080), 4130, None));
        let year = Dates { from: 1_600_000_000, ..Default::default() };
        assert_eq!(phone.groups(Kinds::All, year), [("DCIM/Camera", Sum { files: 2, bytes: 1100 })].into());
    }
}
