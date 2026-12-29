//! Copies files from the phone, goes on after every interruption, and reads the copies again.

use super::choice::{Kind, Units, kind_of};
use super::erase::Checked;
use super::journal::{CHUNK, History, Journal, Known, State, Sum};
use super::line::{Line, Rank};
use super::order::{Folders, Order, date_of, is_film, safe_name};
use super::settled;
use super::target::{Disk, part_folder, target_of};
use super::there::{Stamp, There, key, known_in, stamp_of};
use super::{Away, Entry, Item, Tried, Trouble, date};
use crate::Cancel;
use crate::files::rename_new;
use crate::names::split_name;
use crate::text::t;
use crate::trash;
use rustix::io::Errno;
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime};

/// How often the data is confirmed by the disk
const CONFIRMED: usize = 64 << 20;
const ATTEMPTS: usize = 3;
/// A file that takes the phone down with it every time
const MOST_LOST: usize = 5;
const MOST_READ: usize = 3;
/// The last one repeats without end
pub const PAUSES: [Duration; 5] = [Duration::from_secs(2), Duration::from_secs(5), Duration::from_secs(15), Duration::from_secs(30), Duration::from_secs(60)];

#[derive(Default)]
struct Wishes {
    is_paused: bool,
    is_nudged: bool,
    skips_check: bool,
}

/// How the window speaks to the work.
#[derive(Clone, Default)]
pub struct Control {
    pub cancel: Cancel,
    wishes: Arc<(Mutex<Wishes>, Condvar)>,
}

impl Control {
    fn wish(&self, change: impl FnOnce(&mut Wishes)) {
        change(&mut self.wishes.0.lock().unwrap());
        self.wishes.1.notify_all();
    }

    pub fn pause(&self, is_paused: bool) {
        self.wish(|w| w.is_paused = is_paused);
    }

    pub fn is_paused(&self) -> bool {
        self.wishes.0.lock().unwrap().is_paused
    }

    /// Something was plugged in, so waiting may be over.
    pub fn nudge(&self) {
        self.wish(|w| w.is_nudged = true);
    }

    /// The copies are not read again; the work ends with what is known so far.
    pub fn skip_check(&self) {
        self.wish(|w| w.skips_check = true);
    }

    fn skips_check(&self) -> bool {
        self.wishes.0.lock().unwrap().skips_check
    }

    pub fn stop(&self) {
        self.cancel.cancel();
        self.wishes.1.notify_all();
    }

    fn check(&self) -> Tried<()> {
        if self.cancel.is_set() { Err(Trouble::Cancelled) } else { Ok(()) }
    }

    /// Stays here while the work is paused.
    fn gate(&self, tell: impl FnOnce()) -> Tried<()> {
        let mut wishes = self.wishes.0.lock().unwrap();
        if wishes.is_paused {
            tell();
        }
        while wishes.is_paused && !self.cancel.is_set() {
            wishes = self.wishes.1.wait(wishes).unwrap();
        }
        self.check()
    }

    /// The whole time, whatever is plugged in meanwhile.
    fn sleep_all(&self, pause: Duration) -> Tried<()> {
        let start = Instant::now();
        while let Some(left) = pause.checked_sub(start.elapsed()).filter(|l| !l.is_zero()) {
            self.sleep(left)?;
        }
        self.check()
    }

    fn sleep(&self, pause: Duration) -> Tried<()> {
        let wishes = self.wishes.0.lock().unwrap();
        let is_waiting = |w: &mut Wishes| !w.is_nudged && !self.cancel.is_set();
        let (mut wishes, _) = self.wishes.1.wait_timeout_while(wishes, pause, is_waiting).unwrap();
        wishes.is_nudged = false;
        self.check()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Now {
    #[default]
    Copying,
    Checking,
    Paused,
    Phone(Away),
    /// The phone is there, but does not show all of its files yet
    Listing,
    /// The disk with the copies is not there
    Disk,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Progress {
    pub now: Now,
    pub files: usize,
    pub files_done: usize,
    pub bytes: u64,
    pub bytes_done: u64,
    pub name: String,
    pub file_size: u64,
    pub file_done: u64,
    /// Tried again after all others
    pub postponed: usize,
}

#[derive(Debug)]
pub enum End {
    Done,
    Cancelled,
    Full,
    /// The disk cannot be used: read-only, or it refuses again and again
    Disk(std::io::Error),
    /// Twice it gave back something else than was written
    BadDisk,
}

pub struct Import<'a> {
    pub line: &'a Line,
    pub disk: &'a dyn Disk,
    pub journal: &'a mut Journal,
    pub history: &'a History,
    /// Earlier tasks with copies in the same folder
    pub earlier: &'a [Journal],
    pub order: &'a Order,
    pub keeps_repeated: bool,
    /// Without the second reading nothing can be deleted
    pub checks: bool,
    pub control: &'a Control,
    pub tell: &'a dyn Fn(&Progress),
    pub pauses: &'a [Duration],
}

struct Run<'a> {
    task: Import<'a>,
    target: PathBuf,
    parts: PathBuf,
    /// Begins the names of unfinished files, so that two tasks do not mix
    own: String,
    there: There,
    used: HashSet<PathBuf>,
    /// Copies whose content turned out to be different
    bad: HashSet<PathBuf>,
    /// Their files come from the phone again, whatever else looks like them
    anew: HashSet<usize>,
    /// Names that are taken, for every folder that was needed so far
    names: HashMap<PathBuf, HashSet<String>>,
    /// Content that is already in the folder
    prints: HashMap<Sum, String>,
    unit_of: Vec<usize>,
    units: Vec<Vec<usize>>,
    unit_folders: HashMap<usize, PathBuf>,
    progress: Progress,
    checked: HashMap<usize, (Stamp, String)>,
    /// All of their bytes came in this run
    fresh: HashSet<usize>,
    /// Files that are not in the settled list of their folder
    gone: HashMap<String, (HashSet<String>, bool)>,
}

/// Why a file was given up for now.
struct Refused {
    why: String,
    /// The phone does not show it, which may be true only for a while
    is_absent: bool,
}

impl Import<'_> {
    /// Gives back also the copies that were read again and are the same as what the phone sent.
    pub fn run(self) -> (End, Vec<Checked>) {
        let target = self.journal.head.target.clone();
        let own = self.journal.path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
        let items: Vec<Item> = self.journal.files.iter().map(|f| f.item.clone()).collect();
        let mut run = Run {
            parts: part_folder(&target),
            target,
            own,
            there: There::default(),
            used: HashSet::new(),
            bad: HashSet::new(),
            anew: HashSet::new(),
            names: HashMap::new(),
            prints: HashMap::new(),
            unit_of: vec![usize::MAX; items.len()],
            units: Units::of(&items).units.into_iter().map(|u| u.items).collect(),
            unit_folders: HashMap::new(),
            progress: Progress::default(),
            checked: HashMap::new(),
            fresh: HashSet::new(),
            gone: HashMap::new(),
            task: self,
        };
        for (unit, items) in run.units.iter().enumerate() {
            items.iter().for_each(|i| run.unit_of[*i] = unit);
        }
        let end = match run.everything() {
            Ok(()) => End::Done,
            Err(end) => end,
        };
        let known = |(n, (stamp, attached)): (&usize, &(Stamp, String))| {
            let file = &run.task.journal.files[*n];
            let copy = Known { volume: run.task.journal.head.volume.clone(), path: run.target.join(file.state.place()?), sums: file.sums.clone(), length: file.length? };
            Some(Checked { item: file.item.clone(), copy, stamp: *stamp, attached: attached.clone(), is_fresh: run.fresh.contains(n) })
        };
        let checked = run.checked.iter().filter_map(known).collect();
        (end, checked)
    }
}

fn is_full(e: &std::io::Error) -> bool {
    matches!(e.kind(), ErrorKind::StorageFull | ErrorKind::QuotaExceeded)
}

fn too_large() -> String {
    t("This disk does not take files over 4 GB.").into()
}

fn reason(trouble: Trouble) -> String {
    if let Trouble::File(why) = trouble { why } else { t("The phone did not answer in time.").into() }
}

impl Run<'_> {
    fn everything(&mut self) -> Result<(), End> {
        self.wait_for_disk()?;
        self.look_around();
        // The photo goes first, because its date is the date of the whole unit
        let rank = |n: &usize| match kind_of(self.item(*n).name()) {
            Some(Kind::Photo) => 0,
            Some(Kind::Film) => 1,
            _ => 2,
        };
        let mut waiting: Vec<usize> = Vec::new();
        for unit in &self.units {
            let mut items: Vec<usize> = unit.iter().copied().filter(|n| self.is_waiting(*n)).collect();
            items.sort_by_key(rank);
            waiting.extend(items);
        }
        waiting.extend((0..self.unit_of.len()).filter(|n| self.unit_of[*n] == usize::MAX && self.is_waiting(*n)));
        // They are not even tried, but the report names them
        let largest = self.task.disk.room(&self.target).map_or(u64::MAX, |r| r.largest_file);
        let large: Vec<usize> = waiting.extract_if(.., |n| self.item(*n).size > largest).collect();
        for n in &large {
            self.with_disk(|r| Ok(r.task.journal.set(*n, State::Failed(too_large()))?))?;
        }
        let all = &self.task.journal.files;
        let bytes = all.iter().map(|f| f.item.size).sum::<u64>() - large.iter().map(|n| self.item(*n).size).sum::<u64>();
        self.progress = Progress { files: all.len(), files_done: all.len() - waiting.len(), bytes, ..Default::default() };
        self.progress.bytes_done = self.progress.bytes - waiting.iter().map(|n| self.item(*n).size).sum::<u64>();
        let postponed = self.round(&waiting, true)?;
        if !postponed.is_empty() {
            self.renew()?;
            self.round(&postponed, false)?;
        }
        if self.task.checks && !self.task.control.skips_check() {
            self.settle()?;
            self.check_all()?;
        }
        let _ = fs::remove_dir_all(self.parts.join("bad"));
        self.remove_parts();
        self.settle()?;
        self.with_disk(|r| Ok(r.task.journal.finish()?))
    }

    /// Copied from a panel: what was asked for is copied, wherever else it may be.
    fn is_plain(&self) -> bool {
        self.task.order.folders == Folders::Below
    }

    fn item(&self, n: usize) -> &Item {
        &self.task.journal.files[n].item
    }

    fn is_waiting(&self, n: usize) -> bool {
        matches!(self.task.journal.files[n].state, State::Waiting | State::Failed(_))
    }

    fn part(&self, n: usize) -> PathBuf {
        self.parts.join(format!("{}-{n}", self.own))
    }

    fn remove_parts(&self) {
        for entry in fs::read_dir(&self.parts).into_iter().flatten().flatten() {
            if entry.file_name().to_string_lossy().strip_prefix(&self.own).is_some_and(|n| n.starts_with('-')) {
                let _ = fs::remove_file(entry.path());
            }
        }
        // Goes only when no other task needs it
        let _ = fs::remove_dir(&self.parts);
    }

    fn say(&self, now: Now) {
        (self.task.tell)(&Progress { now, ..self.progress.clone() });
    }

    // ── What is there ──

    fn look_around(&mut self) {
        if !self.is_plain() {
            self.there = There::read(&self.target, &self.task.control.cancel);
        }
        // The file was written down just before it got its name; now it is clear whether it did
        for n in 0..self.task.journal.files.len() {
            let file = &self.task.journal.files[n];
            let Some(place) = file.state.place() else { continue };
            let is_kept = matches!(file.state, State::Deleting(_) | State::Deleted(_));
            let stamp = stamp_of(&self.target.join(place));
            let is_whole = stamp.is_some_and(|s| file.length.is_none_or(|l| l == s.0));
            if is_kept || is_whole && !(matches!(file.state, State::Copied(_)) && self.part(n).exists()) {
                self.remember(n);
            } else {
                self.task.journal.files[n].state = State::Waiting;
            }
        }
        for journal in self.task.earlier.iter().filter(|j| j.head.volume == self.task.journal.head.volume) {
            for file in &journal.files {
                let path = file.state.place().map(|p| journal.head.target.join(p));
                if let (Some(path), Some(print)) = (path, file.print())
                    && let Some(place) = path.strip_prefix(&self.target).ok().and_then(Path::to_str)
                {
                    self.prints.entry(print).or_insert_with(|| place.into());
                }
            }
        }
    }

    fn remember(&mut self, n: usize) {
        let file = &self.task.journal.files[n];
        let Some(place) = file.state.place() else { return };
        self.used.insert(self.target.join(place));
        if let Some(print) = file.print() {
            self.prints.entry(print).or_insert_with(|| place.into());
        }
        if !matches!(file.state, State::Same(_)) && self.unit_of[n] != usize::MAX {
            let folder = Path::new(place).parent().unwrap_or(Path::new("")).to_path_buf();
            self.unit_folders.entry(self.unit_of[n]).or_insert(folder);
        }
    }

    /// A copy from an earlier task, or a file that is probably the same.
    fn find(&self, item: &Item) -> Option<PathBuf> {
        let mut known = known_in(self.task.history.copies(item), &self.task.journal.head.volume, &self.target);
        // Its copy may be gone, and a file of this task may have its place
        let is_own =
            |k: &Known| !self.used.contains(&k.path) || self.task.journal.files.iter().any(|f| f.sums == k.sums && f.state.place().is_some_and(|p| self.target.join(p) == k.path));
        if let Some(known) = known.find(|k| !self.bad.contains(&k.path) && stamp_of(&k.path).is_some_and(|s| s.0 == k.length) && is_own(k)) {
            return Some(known.path.clone());
        }
        let (path, stamp) = self.there.find(item, self.task.line.phone().converts(), &self.used)?;
        (stamp_of(path) == Some(*stamp)).then(|| path.clone())
    }

    fn place_of(&self, path: &Path) -> Option<String> {
        path.strip_prefix(&self.target).ok()?.to_str().map(str::to_string)
    }

    // ── Patience ──

    fn has_disk(&mut self) -> bool {
        let Some(target) = target_of(self.task.disk, &self.task.journal.head) else { return false };
        if target != self.target {
            self.move_to(target);
        }
        true
    }

    /// The disk came back at another place.
    fn move_to(&mut self, target: PathBuf) {
        let old = std::mem::replace(&mut self.target, target.clone());
        let moved = |path: &PathBuf| path.strip_prefix(&old).map_or_else(|_| path.clone(), |p| target.join(p));
        self.used = self.used.iter().map(moved).collect();
        self.bad = self.bad.iter().map(moved).collect();
        self.parts = part_folder(&target);
        if !self.is_plain() {
            self.there = There::read(&target, &self.task.control.cancel);
        }
        self.task.journal.head.target = target;
    }

    fn settle(&mut self) -> Result<(), End> {
        self.with_disk(|r| Ok(r.task.disk.settle(&r.target)?))
    }

    fn wait_for_disk(&mut self) -> Result<(), End> {
        let mut pauses = self.task.pauses.iter().copied();
        let mut pause = Duration::from_millis(1);
        while !self.has_disk() {
            self.say(Now::Disk);
            pause = pauses.next().unwrap_or(pause);
            self.sleep(pause)?;
        }
        Ok(())
    }

    fn sleep(&self, pause: Duration) -> Result<(), End> {
        self.task.control.sleep(pause).map_err(|_| End::Cancelled)
    }

    /// For work that needs only the disk.
    fn with_disk<T>(&mut self, mut work: impl FnMut(&mut Self) -> Tried<T>) -> Result<T, End> {
        for attempt in 1.. {
            match work(self) {
                Ok(done) => return Ok(done),
                Err(Trouble::Target(e)) if is_full(&e) => return Err(End::Full),
                Err(Trouble::Target(_)) if !self.has_disk() => self.wait_for_disk()?,
                Err(Trouble::Target(e)) if attempt >= ATTEMPTS => return Err(End::Disk(e)),
                Err(Trouble::Target(_)) => self.sleep(self.task.pauses[0])?,
                Err(_) => return Err(End::Cancelled),
            }
        }
        unreachable!("the loop ends only with a result")
    }

    fn renew(&self) -> Result<(), End> {
        let renewed = self.task.line.ask(Rank::Check, &self.task.control.cancel, |link| {
            link.renew();
            Ok(())
        });
        if matches!(renewed, Err(Trouble::Cancelled)) { Err(End::Cancelled) } else { Ok(()) }
    }

    /// None when the phone shows its folders.
    fn what_is_missing(&self) -> Tried<Option<Away>> {
        match self.task.line.ask(Rank::Check, &self.task.control.cancel, |link| link.folder("")) {
            // A locked phone is there, but shows nothing
            Ok(list) => Ok(list.is_empty().then_some(Away::Locked)),
            Err(Trouble::Away(away)) => Ok(Some(away)),
            Err(Trouble::Cancelled) => Err(Trouble::Cancelled),
            Err(Trouble::Silent) => Ok(Some(Away::Frozen)),
            Err(_) => Ok(Some(Away::Missing)),
        }
    }

    fn wait_for_phone(&mut self, mut away: Away) -> Result<(), End> {
        let mut pauses = self.task.pauses.iter().copied();
        let mut pause = Duration::from_millis(1);
        loop {
            self.say(Now::Phone(away));
            pause = pauses.next().unwrap_or(pause);
            let cable = self.task.line.phone().cable();
            self.sleep(pause)?;
            // Its driver hangs, so asking again only makes it worse. A new cable connection wakes the work.
            while away == Away::Frozen && cable.is_some() && self.task.line.phone().cable() == cable {
                self.sleep(PAUSES[0])?;
            }
            self.renew()?;
            match self.what_is_missing() {
                Ok(None) => {
                    // Its list begins anew too
                    self.gone.clear();
                    return Ok(());
                }
                Ok(Some(still)) => away = still,
                Err(_) => return Err(End::Cancelled),
            }
        }
    }

    /// The phone does not show the file now. After a loose cable that may be true for many files, and only for a while.
    fn is_absent(&self, n: usize) -> bool {
        let path = self.item(n).path.clone();
        matches!(self.task.line.ask(Rank::Copy, &self.task.control.cancel, move |link| link.look(&path)), Ok(None))
    }

    /// Whether the file is missing also in the whole list of its folder. Waits until the phone has it ready.
    /// A folder that shows nothing at all is no proof, so it is read again, and at the end its files count as not shown.
    fn why_gone(&mut self, n: usize) -> Result<Option<&'static str>, End> {
        let folder = self.item(n).folder().to_string();
        for round in 1..=MOST_LOST {
            if let Some((gone, is_empty)) = self.gone.get(&folder) {
                let why = if *is_empty { t("The phone does not show this file at the moment.") } else { t("The photo is no longer on the phone.") };
                return Ok(gone.contains(self.item(n).name()).then_some(why));
            }
            self.say(Now::Listing);
            let wanted = (0..self.task.journal.files.len()).filter(|i| self.is_waiting(*i) && self.item(*i).folder() == folder);
            let mut wanted: HashSet<String> = wanted.map(|i| self.item(i).name().to_string()).collect();
            let is_whole = |list: &[Entry]| list.iter().filter(|e| wanted.contains(&e.name)).count() >= wanted.len();
            let control = self.task.control;
            let away = match settled::entries(self.task.line, &control.cancel, &folder, &is_whole, self.task.pauses, &|p| control.sleep_all(p)) {
                Ok(list) => {
                    let seen: HashSet<&str> = list.iter().flatten().map(|e| e.name.as_str()).collect();
                    wanted.retain(|n| !seen.contains(n.as_str()));
                    // A phone that was locked meanwhile shows nothing
                    let is_empty = list.is_some_and(|l| l.is_empty());
                    match self.what_is_missing() {
                        Ok(None) if is_empty && round + 1 < MOST_LOST => Ok(Some(Away::Busy)),
                        Ok(None) => {
                            self.gone.insert(folder.clone(), (wanted, is_empty));
                            Ok(None)
                        }
                        away => away,
                    }
                }
                Err(Trouble::Away(away)) => Ok(Some(away)),
                Err(Trouble::Cancelled) => return Err(End::Cancelled),
                Err(_) => self.what_is_missing(),
            };
            match away {
                Ok(Some(away)) => self.wait_for_phone(away)?,
                Ok(None) => {}
                Err(_) => return Err(End::Cancelled),
            }
        }
        Ok(None)
    }

    /// Gives back what did not work and may be tried again.
    fn round(&mut self, files: &[usize], is_first: bool) -> Result<Vec<usize>, End> {
        let mut postponed = Vec::new();
        let mut in_a_row = 0;
        for n in files {
            let before = self.progress.bytes_done;
            let size = self.item(*n).size;
            let result = self.patiently(*n, is_first)?;
            if let Err(Refused { why, is_absent }) = result {
                in_a_row += usize::from(!is_absent);
                self.with_disk(|r| Ok(r.task.journal.set(*n, State::Failed(why.clone()))?))?;
                postponed.push(*n);
                self.progress.postponed = postponed.len();
                // Three different files are not to blame, but the phone
                if in_a_row % ATTEMPTS == 0 && !is_absent {
                    self.renew()?;
                    self.sleep(self.task.pauses[1.min(self.task.pauses.len() - 1)])?;
                }
                self.progress.bytes_done = before + if is_first { 0 } else { size };
                self.progress.files_done += usize::from(!is_first);
            } else {
                in_a_row = 0;
                self.progress.bytes_done = before + size;
                self.progress.files_done += 1;
            }
        }
        Ok(postponed)
    }

    /// One file, with as much patience as the cable needs. In the first round a file that the phone does not show is
    /// only put off.
    fn patiently(&mut self, n: usize, is_first: bool) -> Result<Result<(), Refused>, End> {
        let (mut attempts, mut lost) = (0, 0);
        let start = self.progress.bytes_done;
        loop {
            self.progress.bytes_done = start;
            self.progress.name = self.item(n).name().to_string();
            let had = self.task.journal.files[n].sums.len();
            let result = self.wait_for_disk().map(|()| self.one(n, attempts + lost > 0))?;
            if self.task.journal.files[n].sums.len() > had {
                (attempts, lost) = (0, 0);
            }
            let why = match result {
                Ok(()) => return Ok(Ok(())),
                Err(Trouble::Cancelled) => return Err(End::Cancelled),
                Err(Trouble::Away(away)) => {
                    lost += 1;
                    self.wait_for_phone(away)?;
                    if lost < MOST_LOST {
                        continue;
                    }
                    t("The phone disconnects at this file.").to_string()
                }
                Err(Trouble::Target(e)) if is_full(&e) => return Err(End::Full),
                Err(Trouble::Target(e)) if e.kind() == ErrorKind::ReadOnlyFilesystem && self.has_disk() => return Err(End::Disk(e)),
                Err(Trouble::Target(_)) if !self.has_disk() => continue,
                Err(Trouble::Target(e)) => crate::Error::from(e).to_string(),
                Err(trouble @ (Trouble::Silent | Trouble::File(_))) => match self.what_is_missing() {
                    Ok(None) if matches!(trouble, Trouble::File(_)) && self.is_absent(n) => {
                        if is_first {
                            return Ok(Err(Refused { why: t("The phone does not show this file at the moment.").into(), is_absent: true }));
                        }
                        if let Some(why) = self.why_gone(n)? {
                            return Ok(Err(Refused { why: why.into(), is_absent: true }));
                        }
                        reason(trouble)
                    }
                    Ok(None) => reason(trouble),
                    // The file is not to blame
                    Ok(Some(away)) => {
                        lost += 1;
                        self.wait_for_phone(away)?;
                        if lost < MOST_LOST {
                            continue;
                        }
                        reason(trouble)
                    }
                    Err(_) => return Err(End::Cancelled),
                },
            };
            attempts += 1;
            if attempts >= ATTEMPTS || lost >= MOST_LOST {
                return Ok(Err(Refused { why, is_absent: false }));
            }
            self.sleep(self.task.pauses[(attempts - 1).min(self.task.pauses.len() - 1)])?;
        }
    }

    // ── One file ──

    fn one(&mut self, n: usize, is_again: bool) -> Tried<()> {
        // It is made again when somebody removed it, or when the disk was away
        fs::create_dir_all(&self.parts)?;
        let item = self.item(n).clone();
        let has_begun = !self.task.journal.files[n].sums.is_empty();
        if !has_begun
            && !self.is_plain()
            && !self.anew.contains(&n)
            && let Some(path) = self.find(&item)
            && let Some(place) = self.place_of(&path)
        {
            // What an earlier journal knows about the copy stays true
            let known = self.task.history.copies(&item).iter().find(|k| k.path == path && k.volume == self.task.journal.head.volume).cloned();
            if let Some(known) = known {
                self.task.journal.add_sums(n, 0, &known.sums, Some(known.length))?;
            }
            self.task.journal.set(n, State::Found(place))?;
            self.remember(n);
            return Ok(());
        }
        if let Some(room) = self.task.disk.room(&self.target) {
            if item.size > room.largest_file {
                return Err(Trouble::File(too_large()));
            }
            let have = self.task.journal.files[n].sums.len() as u64 * CHUNK as u64;
            let reserve = if self.is_plain() { 0 } else { room.reserve };
            if room.free < reserve.saturating_add(item.size.saturating_sub(have)) {
                return Err(Trouble::Target(ErrorKind::StorageFull.into()));
            }
        }
        if has_begun || is_again {
            self.look_again(n)?;
        }
        if self.task.journal.files[n].length.is_none() || self.whole_pieces(n)? < self.task.journal.files[n].sums.len() {
            let begin = self.where_to_go_on(n)?;
            self.download(n, begin)?;
        }
        self.finish(n)
    }

    /// The phone may have another file under this path after a while.
    fn look_again(&mut self, n: usize) -> Tried<()> {
        let path = self.item(n).path.clone();
        let own = path.clone();
        let found = self.task.line.ask(Rank::Copy, &self.task.control.cancel, move |link| link.look(&own))?;
        let item = self.item(n);
        match found {
            None => Err(Trouble::File(t("The photo is no longer on the phone.").to_string())),
            Some(e) if e.size != item.size || e.modified != item.modified => {
                let now = Item { path, size: e.size, modified: e.modified };
                self.progress.bytes = self.progress.bytes + now.size - item.size;
                Ok(self.task.journal.change(n, now)?)
            }
            Some(_) => Ok(()),
        }
    }

    /// How many pieces of the unfinished file are what the phone sent.
    fn whole_pieces(&self, n: usize) -> Tried<usize> {
        let sums = &self.task.journal.files[n].sums;
        let part = self.part(n);
        if sums.is_empty() || !part.exists() {
            return Ok(0);
        }
        Ok(self.same_pieces(&part, sums)?)
    }

    fn same_pieces(&self, path: &Path, sums: &[Sum]) -> std::io::Result<usize> {
        let mut same = 0;
        let mut compare = |piece: &[u8]| {
            let is_same = sums.get(same) == Some(&openssl::sha::sha256(piece));
            same += usize::from(is_same);
            is_same && !self.task.control.cancel.is_set()
        };
        self.task.disk.read_again(path, CHUNK, &mut compare)?;
        Ok(same)
    }

    /// The number of the piece from which the copy goes on. The one before it is asked for again: when it differs,
    /// the phone has another file now.
    fn where_to_go_on(&mut self, n: usize) -> Tried<usize> {
        // The last piece of a whole file is shorter, so it cannot be gone on from
        let is_ended = self.task.journal.files[n].length.is_some();
        let whole = self.whole_pieces(n)?.min(self.task.journal.files[n].sums.len() - usize::from(is_ended));
        let Some(last) = whole.checked_sub(1) else { return Ok(0) };
        let (path, size) = (self.item(n).path.clone(), self.item(n).size);
        let piece = self.task.line.ask(Rank::Copy, &self.task.control.cancel, move |link| link.read(&path, size, (last * CHUNK) as u64, CHUNK))?;
        Ok(if self.task.journal.files[n].sums[last] == openssl::sha::sha256(&piece) { whole } else { 0 })
    }

    fn confirm(&mut self, n: usize, file: &File, from: &mut usize, sums: &mut Vec<Sum>, length: Option<u64>) -> Tried<()> {
        // A file that ends with a whole piece may have only its length left to write down
        if !sums.is_empty() || length.is_some() {
            self.task.disk.sync(file)?;
            self.task.journal.add_sums(n, *from, sums, length)?;
            *from += sums.len();
            sums.clear();
        }
        Ok(())
    }

    fn download(&mut self, n: usize, begin: usize) -> Tried<()> {
        let item = self.item(n).clone();
        let mut file = OpenOptions::new().write(true).create(true).truncate(false).open(self.part(n))?;
        file.set_len((begin * CHUNK) as u64)?;
        file.seek(SeekFrom::Start((begin * CHUNK) as u64))?;
        // Sums that the disk has not confirmed yet, and where they begin
        let (mut sums, mut from) = (Vec::new(), begin);
        let result = self.pieces(n, &item, &mut file, &mut from, &mut sums);
        let sent = result.as_ref().ok().copied();
        let is_whole = match sent {
            Some(0) if item.size > 0 || !self.is_plain() => {
                return Err(Trouble::File(t("The phone has no content for this file. The original is probably only in the cloud.").to_string()));
            }
            Some(length) => length == item.size || self.task.line.phone().converts() && self.ends_there_again(&item, length)?,
            None => false,
        };
        if let Some(length) = sent.filter(|_| !is_whole) {
            // The end came too early, so the last piece is not a whole one
            sums.truncate((length / CHUNK as u64) as usize - from);
        }
        // What came before the trouble does not have to come again
        self.confirm(n, &file, &mut from, &mut sums, sent.filter(|_| is_whole))?;
        result?;
        if is_whole && begin == 0 {
            self.fresh.insert(n);
        }
        if is_whole { Ok(()) } else { Err(Trouble::File(t("The connection ended before the whole file arrived.").to_string())) }
    }

    /// Gives back how long the file is now.
    fn pieces(&mut self, n: usize, item: &Item, file: &mut File, from: &mut usize, sums: &mut Vec<Sum>) -> Tried<u64> {
        let ask = |at: u64| {
            let (path, size) = (item.path.clone(), item.size);
            self.task.line.begin(Rank::Copy, move |link| link.read(&path, size, at, CHUNK))
        };
        let mut at = (*from * CHUNK) as u64;
        let start = self.progress.bytes_done;
        let mut next = ask(at);
        loop {
            self.progress.bytes_done = start + at.min(item.size);
            (self.progress.file_done, self.progress.file_size) = (at, item.size);
            self.say(Now::Copying);
            self.task.control.gate(|| self.say(Now::Paused))?;
            let bytes = next.wait(&self.task.control.cancel)?;
            // The next piece comes while this one is counted and written
            let ask = |at: u64| {
                let (path, size) = (item.path.clone(), item.size);
                self.task.line.begin(Rank::Copy, move |link| link.read(&path, size, at, CHUNK))
            };
            let is_last = bytes.len() < CHUNK;
            let follows = (!is_last).then(|| ask(at + CHUNK as u64));
            if at + bytes.len() as u64 > item.size && !self.task.line.phone().converts() {
                return Err(Trouble::File(t("The phone sent more than it had promised.").to_string()));
            }
            if !bytes.is_empty() {
                sums.push(openssl::sha::sha256(&bytes));
                if let Err(e) = self.task.disk.write(file, &bytes) {
                    sums.pop();
                    return Err(e.into());
                }
                at += bytes.len() as u64;
            }
            match follows {
                Some(follows) => next = follows,
                None => return Ok(at),
            }
            if sums.len() * CHUNK >= CONFIRMED {
                self.confirm(n, file, from, sums, None)?;
            }
        }
    }

    /// An iPhone that converts photos for computers names the size before the conversion. Such a file is whole when
    /// a second reading ends at the same place.
    fn ends_there_again(&self, item: &Item, length: u64) -> Tried<bool> {
        let mut again = 0;
        loop {
            let (path, size) = (item.path.clone(), item.size);
            let piece = self.task.line.ask(Rank::Copy, &self.task.control.cancel, move |link| link.read(&path, size, again, CHUNK))?;
            again += piece.len() as u64;
            if piece.len() < CHUNK || again > length {
                return Ok(again == length);
            }
        }
    }

    // ── Its place ──

    fn finish(&mut self, n: usize) -> Tried<()> {
        let part = self.part(n);
        let item = self.item(n).clone();
        let (Some(print), Some(length)) = (self.task.journal.files[n].print(), self.task.journal.files[n].length) else {
            return Err(Trouble::File(String::new()));
        };
        if !self.task.keeps_repeated
            && let Some(place) = self.repeated(n, &print, length)?
        {
            self.task.journal.set(n, State::Same(place))?;
            fs::remove_file(&part)?;
            return Ok(());
        }
        let unit = self.unit_of[n];
        let folder = match self.unit_folders.get(&unit) {
            _ if self.is_plain() => self.task.order.folder(&item, None, false),
            Some(folder) => folder.clone(),
            None => {
                let content = date::of_content(&mut File::open(&part)?);
                let all: Vec<&Item> = self.units.get(unit).into_iter().flatten().map(|i| self.item(*i)).collect();
                self.task.order.folder(&item, date_of(&item, content), is_film(&item, &all))
            }
        };
        if item.modified > 0 {
            File::options().write(true).open(&part)?.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(item.modified as u64))?;
        }
        fs::create_dir_all(self.target.join(&folder))?;
        let name = safe_name(item.name());
        let (stem, ending) = split_name(&name);
        for number in 0.. {
            let name = if number == 0 { name.clone() } else { format!("{stem} ({number}){ending}") };
            let path = self.target.join(&folder).join(&name);
            let Some(place) = self.place_of(&path) else { return Err(Trouble::File(t("The name is too long.").to_string())) };
            if number == 0 && self.may_replace(&path) {
                self.task.journal.set(n, State::Copied(place))?;
                self.replace(&part, &path)?;
                break;
            }
            if self.is_taken(&folder, &name) {
                let same = !self.task.keeps_repeated && stamp_of(&path).is_some_and(|s| s.0 == length);
                if same && self.same_pieces(&path, &self.task.journal.files[n].sums)? == self.task.journal.files[n].sums.len() {
                    self.task.journal.set(n, State::Found(place))?;
                    fs::remove_file(&part)?;
                    break;
                }
                continue;
            }
            self.task.journal.set(n, State::Copied(place))?;
            let renamed = rename_new(&part, &path);
            self.names.entry(folder.clone()).or_default().insert(key(&name));
            match renamed {
                Err(Errno::EXIST) => {}
                Err(e) => return Err(Trouble::Target(e.into())),
                Ok(()) => break,
            }
        }
        self.remember(n);
        Ok(())
    }

    /// Only what was there when the user was asked, and never a file of this task.
    fn may_replace(&self, path: &Path) -> bool {
        use std::os::unix::fs::MetadataExt;
        let is_old = |m: fs::Metadata| m.is_file() && m.ctime() <= self.task.journal.head.started;
        self.task.order.replaces && !self.used.contains(path) && path.symlink_metadata().is_ok_and(is_old)
    }

    /// The old file goes to the Trash when there is one, and comes back when the new one cannot take its place.
    fn replace(&self, part: &Path, path: &Path) -> Tried<()> {
        let bin = if trash::is_available(path) { Some(trash::put(path).map_err(|e| Trouble::File(e.to_string()))?) } else { None };
        fs::rename(part, path).inspect_err(|_| {
            if let Some(bin) = &bin {
                let _ = trash::restore(bin, path);
            }
        })?;
        Ok(())
    }

    /// The place of another file with the same content.
    fn repeated(&self, n: usize, print: &Sum, length: u64) -> Tried<Option<String>> {
        if let Some(place) = self.prints.get(print).filter(|p| stamp_of(&self.target.join(p)).is_some_and(|s| s.0 == length)) {
            return Ok(Some(place.clone()));
        }
        // Copies that no journal knows. Some cameras make all their photos equally large, so only a few are read.
        let sums = &self.task.journal.files[n].sums;
        for path in self.there.sizes.get(&length).into_iter().flatten().take(MOST_READ) {
            if self.same_pieces(path, sums).is_ok_and(|same| same == sums.len()) && stamp_of(path).is_some_and(|s| s.0 == length) {
                return Ok(self.place_of(path));
            }
        }
        Ok(None)
    }

    /// Some disks do not tell capital letters, so names are compared without them everywhere.
    fn is_taken(&mut self, folder: &Path, name: &str) -> bool {
        let path = self.target.join(folder);
        let names = self.names.entry(folder.to_path_buf()).or_insert_with(|| {
            let entries = fs::read_dir(&path).into_iter().flatten().flatten();
            entries.map(|e| key(&e.file_name().to_string_lossy())).collect()
        });
        names.contains(&key(name)) || path.join(name).symlink_metadata().is_ok()
    }

    // ── The second reading ──

    /// Begins after everything is copied: a memory stick that claims to be larger than it is writes the end over
    /// the beginning.
    fn check_all(&mut self) -> Result<(), End> {
        // Files with one copy are read once, unless the journals know different sums for them
        let mut places: HashMap<(String, Option<Sum>), Vec<usize>> = HashMap::new();
        for (n, file) in self.task.journal.files.iter().enumerate() {
            let is_known = file.length.is_some() && !matches!(file.state, State::Deleting(_) | State::Deleted(_));
            if let Some(place) = file.state.place().filter(|_| is_known) {
                places.entry((place.into(), file.print())).or_default().push(n);
            }
        }
        let mut places: Vec<(String, Vec<usize>)> = places.into_iter().map(|((place, _), files)| (place, files)).collect();
        places.sort();
        let size = |files: &[usize]| self.task.journal.files[files[0]].length.unwrap_or(0);
        (self.task.tell)(&self.progress);
        let progress = Progress { now: Now::Checking, files: places.len(), bytes: places.iter().map(|p| size(&p.1)).sum(), ..Default::default() };
        let copying = std::mem::replace(&mut self.progress, progress);
        let mut bad = Vec::new();
        for (place, files) in places {
            if self.task.control.skips_check() {
                return Ok(());
            }
            self.progress.name = Path::new(&place).file_name().unwrap_or_default().to_string_lossy().into_owned();
            let before = self.progress.bytes_done;
            if !self.is_good(&place, &files)? {
                bad.push((place, files.clone()));
            }
            self.progress.bytes_done = before + self.task.journal.files[files[0]].length.unwrap_or(0);
            self.progress.files_done += 1;
        }
        self.progress = Progress { files: bad.len(), bytes: bad.iter().map(|b| self.item(b.1[0]).size).sum(), ..copying };
        (self.progress.files_done, self.progress.bytes_done) = (0, 0);
        for (place, files) in bad {
            self.put_aside(&place, &files)?;
            let failed = self.round(&files, false)?;
            self.settle()?;
            for n in files.iter().filter(|n| !failed.contains(n)) {
                let Some(place) = self.task.journal.files[*n].state.place().map(str::to_string) else { continue };
                if !self.is_good(&place, &[*n])? {
                    return Err(End::BadDisk);
                }
            }
        }
        Ok(())
    }

    /// Whether the disk holds what the phone sent.
    fn is_good(&mut self, place: &str, files: &[usize]) -> Result<bool, End> {
        let n = files[0];
        let mut refusals = 0;
        loop {
            let path = self.target.join(place);
            self.say(Now::Checking);
            self.task.control.gate(|| self.say(Now::Paused)).map_err(|_| End::Cancelled)?;
            let sums = &self.task.journal.files[n].sums;
            let length = self.task.journal.files[n].length.unwrap_or(0);
            let before = stamp_of(&path);
            let attached = self.task.disk.attached(&path).unwrap_or_default();
            let start = self.progress.bytes_done;
            let mut progress = self.progress.clone();
            progress.now = Now::Checking;
            let mut same = 0;
            let mut compare = |piece: &[u8]| {
                let is_same = sums.get(same) == Some(&openssl::sha::sha256(piece));
                same += usize::from(is_same);
                progress.bytes_done = start + ((same * CHUNK) as u64).min(length);
                (self.task.tell)(&progress);
                is_same && !self.task.control.cancel.is_set() && !self.task.control.is_paused() && !self.task.control.skips_check()
            };
            let result = self.task.disk.read_again(&path, CHUNK, &mut compare);
            let is_all = same == sums.len();
            if self.task.control.cancel.is_set() {
                return Err(End::Cancelled);
            }
            if !self.has_disk() {
                self.wait_for_disk()?;
                continue;
            }
            // A disk that was away for a moment is not a wrong copy
            if result.is_err() && refusals < ATTEMPTS && self.target.join(place).exists() {
                self.sleep(self.task.pauses[refusals.min(self.task.pauses.len() - 1)])?;
                refusals += 1;
                continue;
            }
            if self.task.control.is_paused() && !is_all {
                continue;
            }
            if self.task.control.skips_check() && !is_all {
                // Not read to its end, so nothing is known about it
                return Ok(true);
            }
            let after = stamp_of(&path);
            let is_good = result.is_ok() && is_all && before == after && after.is_some_and(|s| Some(s.0) == self.task.journal.files[n].length);
            if let Some(stamp) = after.filter(|_| is_good) {
                self.checked.extend(files.iter().map(|f| (*f, (stamp, attached.clone()))));
            }
            return Ok(is_good);
        }
    }

    /// A copy that the disk damaged makes room for a new one. A file that somebody changed since stays.
    fn put_aside(&mut self, place: &str, files: &[usize]) -> Result<(), End> {
        let path = self.target.join(place);
        let is_own = files.iter().any(|n| {
            let file = &self.task.journal.files[*n];
            matches!(file.state, State::Copied(_))
                && stamp_of(&path).is_some_and(|s| Some(s.0) == file.length && (file.item.modified == 0 || s.1.abs_diff(file.item.modified) <= 2))
        });
        self.prints.retain(|_, p| p != place);
        self.used.insert(path.clone());
        self.bad.insert(path.clone());
        if is_own {
            let aside = self.parts.join("bad");
            let number = files[0];
            self.with_disk(|r| {
                fs::create_dir_all(&aside)?;
                fs::rename(&path, aside.join(format!("{}-{number}", r.own)))?;
                Ok(())
            })?;
            let (folder, name) = place.rsplit_once('/').unwrap_or(("", place));
            if let Some(names) = self.names.get_mut(Path::new(folder)) {
                names.remove(&key(name));
            }
        }
        for n in files {
            self.anew.insert(*n);
            let item = self.item(*n).clone();
            self.with_disk(|r| Ok(r.task.journal.change(*n, item.clone())?))?;
        }
        Ok(())
    }
}
