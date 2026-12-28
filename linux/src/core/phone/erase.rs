//! May a file disappear from the phone? One place decides, just before every single file.
//!
//! Nothing here goes on by itself. After a loose cable, a lost disk or a restart, the copies have to be read again
//! and the user has to be asked again. Whether the last file is gone is then told by the list of the phone.

use super::choice::Units;
use super::journal::{Journal, Known, Record, State};
use super::line::{Line, Link, Rank};
use super::settled;
use super::target::Disk;
use super::there::{Stamp, stamp_of};
use super::{Away, Entry, Item, Tried, Trouble};
use crate::Cancel;
use crate::names::grouped;
use crate::text::{t, tf};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::File;
use std::os::unix::fs::FileExt;
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// Everything that has to be known and true. What is not known stays None, and that is a refusal.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Facts {
    pub route_is_cable_mtp: Option<bool>,
    pub platform_can_delete: Option<bool>,
    pub icloud_off: Option<bool>,
    pub target_is_local_disk: Option<bool>,
    pub target_connected: Option<bool>,
    pub copy_hash_from_phone_bytes: Option<bool>,
    pub copy_reread_uncached: Option<bool>,
    pub hashes_equal: Option<bool>,
    pub copy_unchanged_since_check: Option<bool>,
    pub phone_size_same: Option<bool>,
    pub phone_date_same: Option<bool>,
    pub one_object_with_path: Option<bool>,
    pub unit_complete: Option<bool>,
    pub confirmed_in_this_run: Option<bool>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Refusal {
    Route,
    System,
    Cloud,
    Target,
    DiskAway,
    NoSum,
    NotChecked,
    Different,
    CopyChanged,
    PhoneChanged,
    Ambiguous,
    Unit,
    NoConsent,
    /// Everything was right, and the phone did not do it
    Phone,
}

impl Refusal {
    /// Why a file stays, for the report.
    pub fn text(self) -> &'static str {
        t(match self {
            Refusal::Route | Refusal::System | Refusal::Cloud => "Files can be deleted only from an Android phone that is set to “File transfer”.",
            Refusal::Target => "The copy is on a server or in a cloud folder. Copy the files also to a disk of this computer.",
            Refusal::DiskAway => "The disk with the copy was disconnected. The copy has to be verified again.",
            Refusal::NoSum | Refusal::NotChecked => "It has no verified copy.",
            Refusal::Different => "The copy differs from the file on the phone.",
            Refusal::CopyChanged => "The copy was changed or removed after it was verified.",
            Refusal::PhoneChanged => "The file on the phone was changed or removed after it was copied.",
            Refusal::Ambiguous => "The phone has two files with this name.",
            Refusal::Unit => "It belongs together with a file that has no verified copy.",
            Refusal::NoConsent => "It was not among the confirmed files.",
            Refusal::Phone => "The phone did not delete it.",
        })
    }
}

/// The first reason against it, in the order that all three systems share.
pub fn decide(facts: &Facts) -> Result<(), Refusal> {
    let order = [
        (facts.route_is_cable_mtp, Refusal::Route),
        (facts.platform_can_delete, Refusal::System),
        (facts.icloud_off, Refusal::Cloud),
        (facts.target_is_local_disk, Refusal::Target),
        (facts.target_connected, Refusal::DiskAway),
        (facts.copy_hash_from_phone_bytes, Refusal::NoSum),
        (facts.copy_reread_uncached, Refusal::NotChecked),
        (facts.hashes_equal, Refusal::Different),
        (facts.copy_unchanged_since_check, Refusal::CopyChanged),
        (facts.phone_size_same, Refusal::PhoneChanged),
        (facts.phone_date_same, Refusal::PhoneChanged),
        (facts.one_object_with_path, Refusal::Ambiguous),
        (facts.unit_complete, Refusal::Unit),
        (facts.confirmed_in_this_run, Refusal::NoConsent),
    ];
    order.into_iter().find(|(fact, _)| *fact != Some(true)).map_or(Ok(()), |(_, refusal)| Err(refusal))
}

/// A copy that was read again in this run of the program.
#[derive(Clone, Debug, PartialEq)]
pub struct Checked {
    pub item: Item,
    pub copy: Known,
    /// Size and date of the copy when it was read
    pub stamp: Stamp,
    /// See [`Disk::attached`], empty when it is not known
    pub attached: String,
    /// All bytes came from the phone in this run, so its file cannot be an older one
    pub is_fresh: bool,
}

/// Compared once more with the phone when the sums are from an earlier day
const SAMPLE: u64 = 64 << 10;
/// Then the phone does not want it, and asking on is of no use
const MOST_REFUSED: usize = 3;

#[derive(Debug)]
pub enum End {
    Done,
    Cancelled,
    Phone(Away),
    /// The disk with the copies is not there any more, or the journal cannot be written
    Disk,
    /// The phone refused several files one after another
    Refused,
}

/// What would happen. The window shows it, and only these files may be confirmed.
#[derive(Debug, Default)]
pub struct Plan {
    pub ready: Vec<Item>,
    pub staying: Vec<(Item, Refusal)>,
}

#[derive(Debug)]
pub struct Erased {
    pub end: End,
    /// The list of the phone does not show them any more
    pub deleted: Vec<Item>,
    pub staying: Vec<(Item, Refusal)>,
    /// The phone went away before it could be asked
    pub unknown: usize,
}

impl Erased {
    pub fn is_whole(&self) -> bool {
        matches!(self.end, End::Done) && self.staying.is_empty() && self.unknown == 0
    }

    /// Why it ended, and what stays.
    pub fn text(&self) -> String {
        let end = match self.end {
            End::Done => "",
            End::Cancelled => t("Stopped. The other files stay on the phone."),
            End::Phone(_) => t("The phone stopped answering, so the other files stay on it."),
            End::Disk => t("The disk with the copies is not there any more, so the other files stay on the phone."),
            End::Refused => t("The phone refused several files one after another, so the program stopped."),
        };
        let mut lines = vec![end.to_string()];
        if self.unknown > 0 {
            lines.push(tf("Files that will be known only when the phone is connected again: {0}.", &[&grouped(self.unknown as i64)]));
        }
        if !self.staying.is_empty() {
            lines.push(tf("Files that stay on the phone: {0}. The report says why.", &[&grouped(self.staying.len() as i64)]));
        }
        lines.retain(|l| !l.is_empty());
        lines.join(" ")
    }
}

pub struct Erase<'a> {
    pub line: &'a Line,
    pub disk: &'a dyn Disk,
    pub journal: &'a mut Journal,
    pub checked: &'a [Checked],
    pub cancel: &'a Cancel,
    /// While the phone still prepares its list
    pub pauses: &'a [Duration],
    /// Files done, and all of them
    pub tell: &'a dyn Fn(usize, usize),
}

/// Files that stay or go together, with the lines of the journal.
type Group<'a> = Vec<(usize, &'a Checked)>;
type Staying = Vec<(Item, Refusal)>;

enum Answer {
    /// The phone has said that it did it
    Deleted,
    /// The phone does not show it any more
    Gone,
    Stays(Refusal),
}

/// One file on its way through the last questions.
struct Question {
    item: Item,
    copy: PathBuf,
    stamp: Stamp,
    is_fresh: bool,
    facts: Facts,
}

fn end_of(trouble: Trouble) -> End {
    match trouble {
        Trouble::Cancelled => End::Cancelled,
        Trouble::Away(away) => End::Phone(away),
        Trouble::Silent => End::Phone(Away::Frozen),
        Trouble::File(_) => End::Refused,
        Trouble::Target(_) => End::Disk,
    }
}

/// A locked phone is there, but shows nothing, and that must not look like files that are gone.
fn is_open(link: &mut Link) -> Tried<()> {
    if link.folder("")?.iter().any(|e| e.is_folder) { Ok(()) } else { Err(Trouble::Away(Away::Locked)) }
}

/// The beginning, the middle and the end of a file, on the phone and in its copy.
fn has_same_samples(link: &mut Link, item: &Item, copy: &File) -> Tried<bool> {
    let length = item.size.min(SAMPLE);
    for at in [0, (item.size - length) / 2, item.size - length] {
        let mut own = vec![0; length as usize];
        copy.read_exact_at(&mut own, at)?;
        if link.read(&item.path, item.size, at, own.len())? != own {
            return Ok(false);
        }
    }
    Ok(true)
}

impl Question {
    /// Asks the phone, and the copy once more. Nothing comes between this and the deleting.
    fn ask(&mut self, link: &mut Link) -> Tried<Result<(), Refusal>> {
        if !self.is_fresh {
            let same = File::open(&self.copy).map_err(Trouble::Target).and_then(|copy| has_same_samples(link, &self.item, &copy));
            self.facts.hashes_equal = match same {
                Ok(same) => Some(same),
                // The copy cannot be read
                Err(Trouble::Target(_)) => Some(false),
                Err(other) => return Err(other),
            };
        }
        let found = link.look(&self.item.path)?;
        if found.is_none() {
            is_open(link)?;
        }
        self.facts.phone_size_same = found.as_ref().map(|e| e.size == self.item.size && !e.is_folder);
        self.facts.phone_date_same = found.as_ref().map(|e| e.modified == self.item.modified);
        self.facts.copy_unchanged_since_check = Some(stamp_of(&self.copy) == Some(self.stamp));
        Ok(decide(&self.facts))
    }
}

/// All files of a group, or none of them.
fn delete(link: &mut Link, questions: &mut [Question]) -> Tried<Vec<Answer>> {
    let mut refusals = Vec::new();
    for question in &mut *questions {
        refusals.push(match question.ask(link) {
            Ok(answer) => answer.err(),
            Err(Trouble::File(_)) => Some(Refusal::Phone),
            Err(other) => return Err(other),
        });
    }
    if refusals.iter().any(Option::is_some) {
        return Ok(refusals.into_iter().map(|r| Answer::Stays(r.unwrap_or(Refusal::Unit))).collect());
    }
    let mut answers = Vec::new();
    for question in &*questions {
        let is_refused = answers.iter().any(|a| matches!(a, Answer::Stays(_)));
        answers.push(match if is_refused { Err(Trouble::File(String::new())) } else { link.delete(&question.item.path) } {
            Ok(()) => Answer::Deleted,
            Err(Trouble::File(_)) if is_refused => Answer::Stays(Refusal::Unit),
            Err(Trouble::File(_)) => match link.look(&question.item.path)? {
                Some(_) => Answer::Stays(Refusal::Phone),
                None => Answer::Gone,
            },
            Err(other) => return Err(other),
        });
    }
    Ok(answers)
}

impl<'a> Erase<'a> {
    /// Reads the list of the phone and tells which files may go.
    pub fn plan(&mut self) -> Tried<Plan> {
        self.settle(None)?;
        let (groups, staying) = self.groups(None)?;
        Ok(Plan { ready: groups.iter().flatten().map(|(_, c)| c.item.clone()).collect(), staying })
    }

    /// Deletes what the user has just confirmed. The list is read anew, because the question may have waited for hours.
    pub fn run(mut self, consent: &HashSet<Item>) -> Erased {
        let (mut staying, mut sent) = (Vec::new(), Vec::new());
        let mut sure = HashSet::new();
        let end = self.everything(consent, &mut staying, &mut sent, &mut sure).err().unwrap_or(End::Done);
        // A phone that hangs is not asked again. Otherwise this only reads, so it may not be stopped.
        if !matches!(end, End::Phone(Away::Frozen)) {
            let _ = self.settle(Some(&sure)).and_then(|()| self.settle(None));
        }
        let mut erased = Erased { end, deleted: Vec::new(), staying, unknown: 0 };
        for n in sent {
            let file = &self.journal.files[n];
            match file.state {
                State::Deleted(_) => erased.deleted.push(file.item.clone()),
                State::Deleting(_) => erased.unknown += 1,
                _ => erased.staying.push((file.item.clone(), Refusal::Phone)),
            }
        }
        erased
    }

    fn everything(&mut self, consent: &HashSet<Item>, staying: &mut Staying, sent: &mut Vec<usize>, sure: &mut HashSet<usize>) -> Result<(), End> {
        self.settle(None).map_err(end_of)?;
        let (groups, refused) = self.groups(Some(consent)).map_err(end_of)?;
        staying.extend(refused);
        let all = groups.iter().map(Vec::len).sum();
        let (mut done, mut in_a_row) = (0, 0);
        for group in groups {
            (self.tell)(done, all);
            done += group.len();
            if self.cancel.is_set() {
                return Err(End::Cancelled);
            }
            // The disk may be gone since the list was read
            let mut questions: Vec<Question> = group.iter().map(|(_, c)| self.question(c, Some(consent))).collect();
            if questions.iter().any(|q| q.facts.target_connected != Some(true)) {
                return Err(End::Disk);
            }
            let before: Vec<(usize, State)> = group.iter().map(|(n, _)| (*n, self.journal.files[*n].state.clone())).collect();
            let deleting = before.iter().filter_map(|(n, s)| Some((*n, State::Deleting(s.place()?.into())))).collect();
            self.journal.set_all(deleting).map_err(|_| End::Disk)?;
            sent.extend(group.iter().map(|(n, _)| *n));
            // Once it has begun it is not broken off
            let answers = self.line.ask(Rank::Copy, &Cancel::default(), move |link| delete(link, &mut questions)).map_err(end_of)?;
            let mut kept = Vec::new();
            for (answer, ((n, checked), (_, state))) in answers.iter().zip(group.iter().zip(before)) {
                match answer {
                    Answer::Deleted => {
                        sure.insert(*n);
                    }
                    Answer::Gone => {}
                    Answer::Stays(refusal) => {
                        kept.push((*n, state));
                        staying.push((checked.item.clone(), *refusal));
                    }
                }
            }
            sent.retain(|n| !kept.iter().any(|k| k.0 == *n));
            in_a_row = match answers.iter().any(|a| matches!(a, Answer::Stays(Refusal::Phone))) {
                true => in_a_row + 1,
                false if kept.is_empty() => 0,
                false => in_a_row,
            };
            self.journal.set_all(kept).map_err(|_| End::Disk)?;
            if in_a_row >= MOST_REFUSED {
                return Err(End::Refused);
            }
        }
        (self.tell)(all, all);
        Ok(())
    }

    /// What is known without the phone. The rest is filled in later.
    fn question(&self, checked: &Checked, consent: Option<&HashSet<Item>>) -> Question {
        let Checked { item, copy, .. } = checked;
        let attached = self.disk.attached(&copy.path);
        let is_there = attached.as_ref() == Some(&checked.attached) && self.disk.volume(&copy.path).as_ref() == Some(&copy.volume);
        let may_delete = Some(self.line.phone().may_delete());
        let facts = Facts {
            route_is_cable_mtp: may_delete,
            platform_can_delete: may_delete,
            // Only an iPhone has it, and its files may not be deleted at all
            icloud_off: may_delete,
            target_is_local_disk: Some(attached.is_some()),
            target_connected: Some(is_there),
            // An empty file says nothing about what it was
            copy_hash_from_phone_bytes: Some(item.size > 0 && copy.length == item.size && !copy.sums.is_empty()),
            // Nothing else gets into the list of checked files
            copy_reread_uncached: Some(true),
            hashes_equal: Some(true),
            copy_unchanged_since_check: Some(stamp_of(&copy.path) == Some(checked.stamp)),
            // The list has told it
            phone_size_same: Some(true),
            phone_date_same: Some(item.modified > 0),
            one_object_with_path: Some(true),
            unit_complete: Some(true),
            confirmed_in_this_run: Some(consent.is_none_or(|c| c.contains(item))),
        };
        Question { item: item.clone(), copy: copy.path.clone(), stamp: checked.stamp, is_fresh: checked.is_fresh, facts }
    }

    /// Whole groups that may go, and all other files with the reason. Without `consent` it is what could be confirmed.
    fn groups(&self, consent: Option<&HashSet<Item>>) -> Tried<(Vec<Group<'a>>, Staying)> {
        let checked: &'a [Checked] = self.checked;
        let lines: HashMap<&str, usize> = self.journal.files.iter().enumerate().map(|(n, f)| (f.item.path.as_str(), n)).collect();
        // Of files that are gone already nothing has to be said
        let still = checked.iter().filter_map(|c| {
            let n = *lines.get(c.item.path.as_str())?;
            let file = &self.journal.files[n];
            let is_kept = !matches!(file.state, State::Deleted(_) | State::Deleting(_)) && file.state.place().is_some_and(|p| self.journal.head.target.join(p) == c.copy.path);
            (is_kept && file.item == c.item).then_some((c.item.path.as_str(), (n, c)))
        });
        let mut still: HashMap<&str, (usize, &'a Checked)> = still.collect();
        let (seen, _) = self.list(still.values().map(|(_, c)| (&c.item, consent.is_none_or(|a| a.contains(&c.item)))), self.cancel)?;
        let mut count: HashMap<&str, usize> = HashMap::with_capacity(seen.len());
        seen.iter().for_each(|i| *count.entry(&i.path).or_default() += 1);
        let units = Units::of(&seen).units;
        let mut is_alone = vec![true; seen.len()];
        units.iter().flat_map(|u| &u.items).for_each(|i| is_alone[*i] = false);
        let alone = (0..seen.len()).filter(|i| is_alone[*i]).map(|i| vec![i]);
        let (mut groups, mut staying) = (Vec::new(), Vec::new());
        for unit in units.into_iter().map(|u| u.items).chain(alone) {
            let mut group = Group::new();
            let mut refusals = Vec::new();
            for item in unit.iter().map(|i| &seen[*i]) {
                let Some(known) = still.remove(item.path.as_str()) else {
                    // A part without a checked copy, or a second file with the same path
                    refusals.push(Some(Refusal::Unit));
                    continue;
                };
                let mut facts = self.question(known.1, consent).facts;
                facts.phone_size_same = Some(item.size == known.1.item.size);
                facts.phone_date_same = Some(item.modified == known.1.item.modified && item.modified > 0);
                facts.one_object_with_path = Some(count[item.path.as_str()] == 1);
                refusals.push(decide(&facts).err());
                group.push(known);
            }
            if refusals.iter().all(Option::is_none) {
                groups.push(group);
                continue;
            }
            let own = |c: &Checked| unit.iter().position(|i| seen[*i].path == c.item.path).and_then(|at| refusals[at]);
            staying.extend(group.iter().map(|(_, c)| (c.item.clone(), own(c).unwrap_or(Refusal::Unit))));
        }
        staying.extend(still.into_values().map(|(_, c)| (c.item.clone(), Refusal::PhoneChanged)));
        // In the order of the journal, so that it looks the same every time
        groups.sort_by_key(|g| g.first().map(|f| f.0));
        staying.sort_by(|a, b| a.0.path.cmp(&b.0.path));
        Ok((groups, staying))
    }

    /// The files in the folders of some files as the phone shows them now, and the folders that could not be read.
    /// For files with the mark it waits until they are there, or until the list grows no more.
    fn list<'b>(&self, files: impl Iterator<Item = (&'b Item, bool)>, cancel: &Cancel) -> Tried<(Vec<Item>, HashSet<String>)> {
        let (mut items, mut unread) = (Vec::new(), HashSet::new());
        let mut folders: BTreeMap<&str, HashSet<&str>> = BTreeMap::new();
        for (item, is_awaited) in files {
            let names = folders.entry(item.folder()).or_default();
            if is_awaited {
                names.insert(item.name());
            }
        }
        if folders.is_empty() {
            return Ok((items, unread));
        }
        let sleep = |pause: Duration| {
            let start = Instant::now();
            while start.elapsed() < pause && !cancel.is_set() {
                std::thread::sleep(pause.min(Duration::from_millis(100)));
            }
            if cancel.is_set() { Err(Trouble::Cancelled) } else { Ok(()) }
        };
        for (folder, names) in folders {
            let is_whole = |list: &[Entry]| list.iter().filter(|e| names.contains(e.name.as_str())).count() >= names.len();
            let Some(entries) = settled::entries(self.line, cancel, folder, &is_whole, self.pauses, &sleep)? else {
                unread.insert(folder.to_string());
                continue;
            };
            // A folder that shows nothing, although others were left in it, tells nothing about its files
            let is_left = |f: &Record| f.item.folder() == folder && matches!(f.state, State::Copied(_) | State::Same(_) | State::Found(_));
            if entries.is_empty() && self.journal.files.iter().any(is_left) {
                unread.insert(folder.to_string());
            }
            items.extend(entries.into_iter().filter(|e| !e.is_folder).map(|e| {
                let path = if folder.is_empty() { e.name } else { format!("{folder}/{}", e.name) };
                Item { path, size: e.size, modified: e.modified }
            }));
        }
        self.line.ask(Rank::Copy, cancel, is_open)?;
        Ok((items, unread))
    }

    /// What became of files whose deleting was begun: the list tells it, and nothing is deleted again for it.
    /// With `sure`, the files that the phone has said to be deleted, one look is enough. For all others the whole
    /// list has to be there first, because a phone that was just connected shows only a part of it.
    fn settle(&mut self, sure: Option<&HashSet<usize>>) -> Tried<()> {
        let begun = |s: &State| if let State::Deleting(place) = s { Some(place.clone()) } else { None };
        let open: Vec<(usize, String)> = self.journal.files.iter().enumerate().filter_map(|(n, f)| Some((n, begun(&f.state)?))).collect();
        let item = |n: usize| &self.journal.files[n].item;
        // One look only reads, so it may not be stopped
        let never = Cancel::default();
        let cancel = if sure.is_some() { &never } else { self.cancel };
        let (seen, unread) = self.list(open.iter().map(|(n, _)| (item(*n), sure.is_none())), cancel)?;
        let seen: HashSet<&str> = seen.iter().map(|i| i.path.as_str()).collect();
        let states = open.into_iter().filter(|(n, _)| !unread.contains(item(*n).folder())).filter_map(|(n, place)| {
            if seen.contains(item(n).path.as_str()) { Some((n, State::Found(place))) } else { sure.is_none_or(|s| s.contains(&n)).then_some((n, State::Deleted(place))) }
        });
        let states = states.collect();
        self.journal.set_all(states).map_err(Trouble::Target)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use tinyjson::JsonValue;

    #[test]
    fn the_same_answers_as_on_other_systems() {
        let cases: JsonValue = include_str!("delete-cases.json").parse().unwrap();
        let cases: &Vec<JsonValue> = cases.get().unwrap();
        let mut allowed = 0;
        for case in cases {
            let case: &HashMap<String, JsonValue> = case.get().unwrap();
            let given: &HashMap<String, JsonValue> = case["in"].get().unwrap();
            let fact = |key: &str| given.get(key).and_then(|v| v.get::<bool>().copied());
            let facts = Facts {
                route_is_cable_mtp: fact("route_is_cable_mtp"),
                platform_can_delete: fact("platform_can_delete"),
                icloud_off: fact("icloud_off"),
                target_is_local_disk: fact("target_is_local_disk"),
                target_connected: fact("target_connected"),
                copy_hash_from_phone_bytes: fact("copy_hash_from_phone_bytes"),
                copy_reread_uncached: fact("copy_reread_uncached"),
                hashes_equal: fact("hashes_equal"),
                copy_unchanged_since_check: fact("copy_unchanged_since_check"),
                phone_size_same: fact("phone_size_same"),
                phone_date_same: fact("phone_date_same"),
                one_object_with_path: fact("one_object_with_path"),
                unit_complete: fact("unit_complete"),
                confirmed_in_this_run: fact("confirmed_in_this_run"),
            };
            let expected = match case["expect"].get::<String>().unwrap().as_str() {
                "wolno" => Ok(()),
                "droga" => Err(Refusal::Route),
                "system" => Err(Refusal::System),
                "icloud" => Err(Refusal::Cloud),
                "cel" => Err(Refusal::Target),
                "dysk-odlaczony" => Err(Refusal::DiskAway),
                "brak-sumy-z-telefonu" => Err(Refusal::NoSum),
                "kopia-niesprawdzona" => Err(Refusal::NotChecked),
                "kopia-inna" => Err(Refusal::Different),
                "kopia-zmieniona" => Err(Refusal::CopyChanged),
                "telefon-zmieniony" => Err(Refusal::PhoneChanged),
                "niejednoznaczny" => Err(Refusal::Ambiguous),
                "para" => Err(Refusal::Unit),
                "brak-zgody" => Err(Refusal::NoConsent),
                other => panic!("{other}"),
            };
            assert_eq!(decide(&facts), expected, "{:?}", case["name"]);
            allowed += usize::from(expected.is_ok());
        }
        assert_eq!((cases.len() > 20, allowed), (true, 1));
    }
}
