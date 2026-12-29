//! Copying from a phone that breaks in every way, to disks that lie, by a program that is killed at any moment.

use gtk::gio;
use gtk::prelude::*;
use margib_core::phone::erase::{self, Checked, Erase, Erased, Plan, Refusal};
use margib_core::phone::import::{Control, End, Import, Now, Progress};
use margib_core::phone::journal::{self, CHUNK, Head, History, Journal, State};
use margib_core::phone::line::{Line, Patience, Rank};
use margib_core::phone::order::{Folders, Order};
use margib_core::phone::place::{MEDIA, PhonePlace};
use margib_core::phone::target::{Disk, RealDisk, Room, target_of};
use margib_core::phone::{Away, Entry, Item, Phone, Session, Tried, Trouble, scan};
use margib_core::place::Place as _;
use margib_core::{Cancel, phone};
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{ErrorKind, Read, Result};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const PATIENCE: Patience = Patience { quiet: Duration::from_millis(400), stopped: Duration::from_millis(200) };
const PAUSES: [Duration; 2] = [Duration::from_millis(1), Duration::from_millis(3)];
const JULY: i64 = 1_784_030_400;

struct Place(PathBuf);

impl Place {
    fn new(name: &str) -> Self {
        let at = std::env::temp_dir().join(format!("margib-phone-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        Place(at)
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Numbers that look random and are the same for the same seed.
struct Dice(AtomicU64);

impl Dice {
    fn below(&self, end: u64) -> u64 {
        let mut x = self.0.fetch_add(0x9E37_79B9_7F4A_7C15, SeqCst).wrapping_add(0x9E37_79B9_7F4A_7C15);
        x = (x ^ (x >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        x = (x ^ (x >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        (x ^ (x >> 31)) % end
    }
    fn one_in(&self, n: u64) -> bool {
        n > 0 && self.below(n) == 0
    }
}

/// Content is counted from a number, so 300 GB need no disk.
#[derive(Clone, Debug, PartialEq)]
struct Photo {
    content: u64,
    size: u64,
    modified: i64,
    /// What the list says; the same as the size, or a lie
    promised: u64,
}

fn fill(content: u64, at: u64, buffer: &mut [u8]) {
    for (i, piece) in buffer.chunks_mut(8).enumerate() {
        // Reads begin at any byte
        let word = |n: u64| (n.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ content.wrapping_mul(0xD6E8_FEB8_6659_FD93)).rotate_left(23).wrapping_mul(0xA076_1D64_78BD_642F).to_le_bytes();
        let from = at + 8 * i as u64;
        let (first, second, shift) = (word(from / 8), word(from / 8 + 1), (from % 8) as usize);
        for (k, b) in piece.iter_mut().enumerate() {
            *b = if k + shift < 8 { first[k + shift] } else { second[k + shift - 8] };
        }
    }
}

fn bytes_of(photo: &Photo) -> Vec<u8> {
    let mut bytes = vec![0; photo.size as usize];
    fill(photo.content, 0, &mut bytes);
    bytes
}

/// How often things go wrong: one time in so many, 0 for never.
#[derive(Clone, Copy, Default)]
struct Troubles {
    /// The cable, during a read or any other call
    cable: u64,
    /// A call that does not come back
    silent: u64,
    /// The same, and stopping it does not help
    stuck: u64,
    /// A file that ends too early
    early: u64,
    error: u64,
    /// Asked to connect, it is locked
    locked: u64,
    /// It does not want to delete a file
    refuses: u64,
    /// The cable goes just after a file was deleted, so nobody hears about it
    unheard: u64,
}

struct Fake {
    files: Mutex<BTreeMap<String, Photo>>,
    dice: Dice,
    troubles: Mutex<Troubles>,
    away_for: AtomicUsize,
    /// No call comes back while this is set
    is_frozen: AtomicBool,
    /// The number of the cable connection, when somebody watches it
    cable: AtomicU32,
    /// Calls that were broken off
    broken_off: AtomicUsize,
    /// Grows with every new conversation; the old ones are dead
    session: AtomicU64,
    calls: AtomicUsize,
    at_once: AtomicUsize,
    converts: bool,
    reads: Mutex<BTreeMap<String, u64>>,
    /// Called with the path before a read
    before_read: Mutex<Option<Box<dyn FnMut(&Fake, &str) + Send>>>,
    deleted: Mutex<Vec<String>>,
    /// Called with the path when a file was looked at for the last time
    after_look: Mutex<Option<Box<dyn FnMut(&Fake, &str) + Send>>>,
    /// Remembers deleted files for a phone that lives longer than the program
    gone: Option<PathBuf>,
    is_iphone: bool,
    shows_nothing: bool,
    /// So many more lists of folders show only every third file
    partly_for: AtomicUsize,
    /// The phone goes away in the middle of a list of the folder with photos, after so many whole ones, and comes back
    goes_in_list: AtomicUsize,
    /// These folders show nothing in so many more lists, and no error
    empty_for: Mutex<BTreeMap<String, usize>>,
}

impl Fake {
    fn new(seed: u64, files: impl IntoIterator<Item = (String, Photo)>) -> Arc<Self> {
        Arc::new(Fake {
            files: Mutex::new(files.into_iter().collect()),
            dice: Dice(AtomicU64::new(seed)),
            troubles: Mutex::default(),
            away_for: AtomicUsize::new(0),
            is_frozen: AtomicBool::new(false),
            cable: AtomicU32::new(0),
            broken_off: AtomicUsize::new(0),
            session: AtomicU64::new(0),
            calls: AtomicUsize::new(0),
            at_once: AtomicUsize::new(0),
            converts: false,
            reads: Mutex::default(),
            before_read: Mutex::new(None),
            deleted: Mutex::default(),
            after_look: Mutex::new(None),
            gone: None,
            is_iphone: false,
            shows_nothing: false,
            partly_for: AtomicUsize::new(0),
            goes_in_list: AtomicUsize::new(0),
            empty_for: Mutex::default(),
        })
    }
    fn items(&self) -> Vec<Item> {
        self.files.lock().unwrap().iter().map(|(path, p)| Item { path: path.clone(), size: p.promised, modified: p.modified }).collect()
    }
    fn set(&self, troubles: Troubles) {
        *self.troubles.lock().unwrap() = troubles;
    }
    /// A phone that has just been connected does not have all of its files yet.
    fn is_hidden(&self, path: &str) -> bool {
        self.partly_for.load(SeqCst) > 0 && !path.bytes().map(usize::from).sum::<usize>().is_multiple_of(3)
    }
    fn is_cable_out(&self) -> bool {
        let out = self.dice.one_in(self.troubles.lock().unwrap().cable);
        if out {
            self.session.fetch_add(1, SeqCst);
            self.away_for.store(self.dice.below(4) as usize, SeqCst);
        }
        out
    }
}

struct Phoned(Arc<Fake>);

impl Phone for Phoned {
    fn connect(&self, stop: &gio::Cancellable) -> Tried<Box<dyn Session>> {
        let left = self.0.away_for.load(SeqCst);
        if left > 0 {
            self.0.away_for.store(left - 1, SeqCst);
            return Err(Trouble::Away(Away::Missing));
        }
        let troubles = *self.0.troubles.lock().unwrap();
        if self.0.dice.one_in(troubles.locked) {
            return Err(Trouble::Away(Away::Locked));
        }
        let own = self.0.session.fetch_add(1, SeqCst) + 1;
        let session = Talk { phone: self.0.clone(), own };
        session.call(stop)?;
        Ok(Box::new(session))
    }
    fn converts(&self) -> bool {
        self.0.converts
    }
    fn may_delete(&self) -> bool {
        !self.0.is_iphone
    }
    fn cable(&self) -> Option<u32> {
        Some(self.0.cable.load(SeqCst)).filter(|n| *n > 0)
    }
}

struct Talk {
    phone: Arc<Fake>,
    own: u64,
}

impl Talk {
    /// Everything that can happen to any call.
    fn call(&self, stop: &gio::Cancellable) -> Tried<()> {
        let phone = &self.phone;
        phone.calls.fetch_add(1, SeqCst);
        let troubles = *phone.troubles.lock().unwrap();
        if phone.is_frozen.load(SeqCst) || phone.dice.one_in(troubles.silent) {
            let start = Instant::now();
            while !stop.is_cancelled() {
                assert!(start.elapsed() < Duration::from_secs(20), "nobody stopped a silent call");
                thread::sleep(Duration::from_millis(5));
            }
            return Err(Trouble::Silent);
        }
        if phone.dice.one_in(troubles.stuck) {
            thread::sleep(Duration::from_millis(1500));
            return Err(Trouble::Silent);
        }
        if phone.session.load(SeqCst) != self.own || phone.is_cable_out() {
            return Err(Trouble::Away(Away::Missing));
        }
        if phone.dice.one_in(troubles.error) {
            return Err(Trouble::File("error".into()));
        }
        Ok(())
    }
}

impl Session for Talk {
    fn folder(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Vec<Entry>> {
        // A call that was left alone may still be there
        let others = self.phone.at_once.fetch_add(1, SeqCst);
        assert!(others == 0 || self.phone.troubles.lock().unwrap().stuck > 0, "two calls at once");
        let result = self.call(stop);
        self.phone.at_once.fetch_sub(1, SeqCst);
        result?;
        if let Some(left) = self.phone.empty_for.lock().unwrap().get_mut(path).filter(|n| **n > 0) {
            *left -= 1;
            return Ok(Vec::new());
        }
        let files = self.phone.files.lock().unwrap();
        let start = if path.is_empty() { String::new() } else { format!("{path}/") };
        let mut entries: Vec<Entry> = Vec::new();
        for (path, p) in files.range(start.clone()..).take_while(|(p, _)| p.starts_with(&start)) {
            if self.phone.is_hidden(path) {
                continue;
            }
            let rest = &path[start.len()..];
            match rest.split_once('/') {
                Some((folder, _)) if entries.last().is_some_and(|e| e.name == folder) => {}
                Some((folder, _)) => entries.push(Entry { name: folder.into(), is_folder: true, size: 0, modified: 0 }),
                None => entries.push(Entry { name: rest.into(), is_folder: false, size: p.promised, modified: p.modified }),
            }
        }
        if !path.is_empty() {
            let _ = self.phone.partly_for.try_update(SeqCst, SeqCst, |n| n.checked_sub(1));
        }
        // Its storage stays when all files are gone
        if path.is_empty() && entries.is_empty() && !self.phone.shows_nothing {
            entries.push(Entry { name: "Phone".into(), is_folder: true, size: 0, modified: 0 });
        }
        // The order is another one after each connection
        let count = entries.len().max(1);
        entries.rotate_left(self.own as usize % count);
        let is_long = count > 5;
        if is_long && self.phone.goes_in_list.try_update(SeqCst, SeqCst, |n| n.checked_sub(1)) == Ok(1) {
            // As the system does it: the beginning of the list, and no error
            entries.truncate(count / 2);
            self.phone.session.fetch_add(1, SeqCst);
        }
        Ok(entries)
    }

    fn stayed(&mut self, _: &gio::Cancellable) -> Tried<()> {
        if self.phone.session.load(SeqCst) == self.own { Ok(()) } else { Err(Trouble::Away(Away::Missing)) }
    }

    fn look(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Option<Entry>> {
        self.call(stop)?;
        let name = path.rsplit('/').next().unwrap().to_string();
        let found =
            self.phone.files.lock().unwrap().get(path).filter(|_| !self.phone.is_hidden(path)).map(|p| Entry { name, is_folder: false, size: p.promised, modified: p.modified });
        if let Some(after) = &mut *self.phone.after_look.lock().unwrap() {
            after(&self.phone, path);
        }
        Ok(found)
    }

    fn open(&mut self, path: &str, at: u64, stop: &gio::Cancellable) -> Tried<Box<dyn Read>> {
        self.call(stop)?;
        if let Some(before) = &mut *self.phone.before_read.lock().unwrap() {
            before(&self.phone, path);
        }
        let photo = self.phone.files.lock().unwrap().get(path).cloned().filter(|_| !self.phone.is_hidden(path)).ok_or(Trouble::File("not found".into()))?;
        let troubles = *self.phone.troubles.lock().unwrap();
        // At the first, the middle and the last byte of a piece and of the file, and anywhere
        let cut = |chance: u64| {
            let far = photo.size.max(1);
            let piece = CHUNK as u64;
            let place = [0, 1, piece - 1, piece, piece + 1, far / 2, far - 1, self.phone.dice.below(far)][self.phone.dice.below(8) as usize];
            self.phone.dice.one_in(chance).then_some(place.min(far))
        };
        let end = cut(troubles.early).unwrap_or(photo.size);
        let breaks = cut(troubles.cable);
        *self.phone.reads.lock().unwrap().entry(path.into()).or_default() += 1;
        Ok(Box::new(Stream { phone: self.phone.clone(), own: self.own, photo, at, end, breaks, stop: stop.clone() }))
    }

    fn delete(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<()> {
        self.call(stop)?;
        let troubles = *self.phone.troubles.lock().unwrap();
        if self.phone.dice.one_in(troubles.refuses) {
            return Err(Trouble::File("refused".into()));
        }
        if let Some(gone) = &self.phone.gone {
            fs::write(gone.join(path.replace('/', "|")), "").unwrap();
            // Leaves enough time to be killed in the middle, however fast the computer is
            thread::sleep(Duration::from_millis(4));
            thread::sleep(Duration::from_millis(self.phone.dice.below(6)));
        }
        assert!(self.phone.files.lock().unwrap().remove(path).is_some(), "{path} was deleted twice");
        self.phone.deleted.lock().unwrap().push(path.into());
        if self.phone.dice.one_in(troubles.unheard) {
            self.phone.session.fetch_add(1, SeqCst);
            return Err(Trouble::Away(Away::Missing));
        }
        Ok(())
    }

    fn space(&mut self, _: &str, stop: &gio::Cancellable) -> Tried<Option<(u64, u64)>> {
        self.call(stop)?;
        Ok(Some((1 << 30, 2 << 30)))
    }
}

struct Stream {
    phone: Arc<Fake>,
    own: u64,
    photo: Photo,
    at: u64,
    end: u64,
    breaks: Option<u64>,
    stop: gio::Cancellable,
}

impl Read for Stream {
    fn read(&mut self, buffer: &mut [u8]) -> Result<usize> {
        let is_dead = self.phone.session.load(SeqCst) != self.own;
        if self.stop.is_cancelled() {
            self.phone.broken_off.fetch_add(1, SeqCst);
        }
        if is_dead || self.stop.is_cancelled() || self.breaks.is_some_and(|b| self.at >= b) {
            if !is_dead && self.breaks.is_some() {
                self.phone.session.fetch_add(1, SeqCst);
                self.phone.away_for.store(self.phone.dice.below(3) as usize, SeqCst);
            }
            return Err(std::io::Error::other("cable"));
        }
        let end = self.breaks.map_or(self.end, |b| b.min(self.end));
        // Fewer bytes than asked for
        let most = (end.saturating_sub(self.at)).min(buffer.len() as u64).min(1 + self.phone.dice.below(4 << 20));
        fill(self.photo.content, self.at, &mut buffer[..most as usize]);
        self.at += most;
        Ok(most as usize)
    }
}

/// A disk with its own troubles.
#[derive(Default)]
struct Bad {
    free: Option<AtomicU64>,
    /// Attached or not; when away, `other` may stand at the same place
    away_for: AtomicUsize,
    other: AtomicBool,
    /// The next so many writes put down something else
    lies: AtomicUsize,
    fat: bool,
    fails: AtomicUsize,
    /// How many times it was taken out, or a cloud
    taken_out: AtomicUsize,
    is_cloud: bool,
    /// Where it is attached, when a test moves it
    place: Mutex<Option<PathBuf>>,
    settled: AtomicUsize,
}

impl Disk for Bad {
    fn volume(&self, path: &Path) -> Option<String> {
        if self.place.lock().unwrap().as_ref().is_some_and(|p| !path.starts_with(p)) {
            return Some("system".into());
        }
        let left = self.away_for.load(SeqCst);
        if left > 0 {
            self.away_for.store(left - 1, SeqCst);
            return self.other.load(SeqCst).then(|| "other".into());
        }
        Some("disk".into())
    }
    fn find(&self, volume: &str, inside: &Path) -> Option<PathBuf> {
        self.place.lock().unwrap().as_ref().filter(|_| volume == "disk").map(|p| p.join(inside))
    }
    fn settle(&self, _: &Path) -> Result<()> {
        self.settled.fetch_add(1, SeqCst);
        Ok(())
    }
    fn attached(&self, _: &Path) -> Option<String> {
        (!self.is_cloud).then(|| format!("disk {}", self.taken_out.load(SeqCst)))
    }
    fn room(&self, path: &Path) -> Option<Room> {
        let free = self.free.as_ref().map_or(u64::MAX / 2, |f| f.load(SeqCst));
        let mut room = RealDisk.room(path)?;
        (room.free, room.reserve) = (free, 0);
        room.largest_file = if self.fat { (4 << 30) - 1 } else { u64::MAX };
        Some(room)
    }
    fn write(&self, file: &mut File, bytes: &[u8]) -> Result<()> {
        if self.away_for.load(SeqCst) > 0 {
            return Err(std::io::Error::from_raw_os_error(5));
        }
        if self.fails.try_update(SeqCst, SeqCst, |n| n.checked_sub(1)).is_ok() {
            return Err(std::io::Error::from_raw_os_error(5));
        }
        if let Some(free) = &self.free {
            let left = free.load(SeqCst);
            if left < bytes.len() as u64 {
                let _ = RealDisk.write(file, &bytes[..left as usize]);
                free.store(0, SeqCst);
                return Err(ErrorKind::StorageFull.into());
            }
            free.store(left - bytes.len() as u64, SeqCst);
        }
        if self.lies.try_update(SeqCst, SeqCst, |n| n.checked_sub(1)).is_ok() {
            let mut wrong = bytes.to_vec();
            wrong[bytes.len() / 2] ^= 1;
            return RealDisk.write(file, &wrong);
        }
        RealDisk.write(file, bytes)
    }
    fn sync(&self, _: &File) -> Result<()> {
        Ok(())
    }
    fn read_again(&self, path: &Path, piece: usize, each: &mut dyn FnMut(&[u8]) -> bool) -> Result<()> {
        RealDisk.read_again(path, piece, each)
    }
}

struct Work {
    order: Order,
    keeps_repeated: bool,
    control: Control,
    history: Vec<Journal>,
}

impl Default for Work {
    fn default() -> Self {
        let order = Order { folders: Folders::YearAndMonth, no_date: "No date".into(), ..Default::default() };
        Work { order, keeps_repeated: false, control: Control::default(), history: Vec::new() }
    }
}

impl Work {
    fn run(&self, line: &Line, disk: &dyn Disk, journal: &mut Journal, tell: &dyn Fn(&Progress)) -> (End, Vec<Checked>) {
        let history = History::of(&self.history, &journal.head.phone);
        let (earlier, order) = (&self.history, &self.order);
        Import { line, disk, journal, history: &history, earlier, order, keeps_repeated: self.keeps_repeated, checks: true, control: &self.control, tell, pauses: &PAUSES }.run()
    }
}

fn start(place: &Place, phone: &Fake) -> Journal {
    let head = Head { phone: "serial".into(), volume: "disk".into(), target: place.0.join("copies"), ..Default::default() };
    Journal::create(&place.0.join("journal"), head, &phone.items()).unwrap()
}

fn photo(content: u64, size: u64) -> Photo {
    Photo { content, size, modified: JULY + content as i64, promised: size }
}

fn small_set(count: u64) -> Vec<(String, Photo)> {
    (0..count).map(|i| (format!("Phone/DCIM/Camera/IMG_{i:04}.jpg"), photo(i + 1, 1000 + 7919 * i))).collect()
}

fn mixed_set() -> Vec<(String, Photo)> {
    let piece = CHUNK as u64;
    let mut files = small_set(30);
    for (i, size) in [piece - 1, piece, piece + 1, 2 * piece, 3 * piece + 12_345, 9 * piece + 5].into_iter().enumerate() {
        files.push((format!("Phone/DCIM/Camera/VID_{i}.mp4"), photo(100 + i as u64, size)));
    }
    // The same name with other content, and the same content under another name
    files.push(("Phone/Pictures/IMG_0001.jpg".into(), photo(200, 5000)));
    files.push(("Phone/Pictures/again.jpg".into(), Photo { modified: JULY, ..photo(5, 1000 + 7919 * 4) }));
    files
}

/// Every file is either copied exactly or named as failed.
fn verify(phone: &Fake, journal: &Journal) -> usize {
    let files = phone.files.lock().unwrap();
    let mut failed = 0;
    for file in &journal.files {
        match &file.state {
            State::Failed(why) => {
                assert!(!why.is_empty());
                failed += 1;
            }
            state => {
                let place = state.place().unwrap_or_else(|| panic!("{} was forgotten", file.item.path));
                let bytes = fs::read(journal.head.target.join(place)).unwrap();
                assert!(bytes == bytes_of(&files[&file.item.path]), "{} differs", file.item.path);
            }
        }
    }
    assert!(!journal.head.target.join(".margib-part").exists());
    failed
}

fn count_files(folder: &Path) -> usize {
    fs::read_dir(folder).into_iter().flatten().flatten().map(|e| if e.path().is_dir() { count_files(&e.path()) } else { 1 }).sum()
}

fn nothing(_: &Progress) {}

#[test]
fn copies_into_folders_and_checks() {
    let place = Place::new("plain");
    let phone = Fake::new(1, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    let last = Mutex::new(Progress::default());
    let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &|p| *last.lock().unwrap() = p.clone());
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!(verify(&phone, &journal), 0);
    assert_eq!(checked.len(), journal.files.len());
    let states: BTreeMap<&str, &State> = journal.files.iter().map(|f| (f.item.path.as_str(), &f.state)).collect();
    assert_eq!(states["Phone/Pictures/again.jpg"], &State::Same("2026/2026-07/IMG_0004.jpg".into()));
    assert_eq!(states["Phone/Pictures/IMG_0001.jpg"], &State::Copied("2026/2026-07/IMG_0001 (1).jpg".into()));
    assert_eq!(count_files(&journal.head.target), 37);
    // Every file was read once, and the bytes add up
    assert!(phone.reads.lock().unwrap().values().all(|n| *n == 1));
    let last = last.lock().unwrap();
    assert_eq!((last.now, last.files_done + 1), (Now::Checking, last.files));

    // The next time there is nothing to do, also when the order is another one and the journal is lost
    let reads = || phone.reads.lock().unwrap().values().sum::<u64>();
    let before = reads();
    let mut again = start(&place, &phone);
    let work = Work { order: Order { folders: Folders::Month, ..Work::default().order }, ..Default::default() };
    assert!(matches!(work.run(&line, &Bad::default(), &mut again, &nothing).0, End::Done));
    assert_eq!(reads(), before + 1, "only the repeated one, which nobody knows, comes again");
    assert_eq!(count_files(&journal.head.target), 37);
    // With the journal even that is known, and all of it can be checked
    let mut third = start(&place, &phone);
    let work = Work { history: vec![Journal::open(&journal.path).unwrap()], ..Default::default() };
    let (end, checked) = work.run(&line, &Bad::default(), &mut third, &nothing);
    assert!(matches!(end, End::Done));
    assert!(checked.len() >= 37 && reads() <= before + 2);
}

#[test]
fn a_breaking_phone_gives_whole_files() {
    // All of them take two minutes
    let seeds = std::env::var("MARGIB_SEEDS").ok().and_then(|s| s.parse().ok()).unwrap_or(12);
    for seed in 0..seeds {
        let place = Place::new(&format!("breaks-{seed}"));
        let phone = Fake::new(seed, mixed_set());
        phone.set(match seed % 4 {
            0 => Troubles { cable: 4, ..Default::default() },
            1 => Troubles { early: 4, error: 12, ..Default::default() },
            2 => Troubles { cable: 12, early: 12, error: 20, locked: 6, silent: 60, stuck: 0, ..Default::default() },
            _ => Troubles { cable: 9, stuck: 80, silent: 80, ..Default::default() },
        });
        let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
        let mut journal = start(&place, &phone);
        let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &nothing);
        assert!(matches!(end, End::Done), "seed {seed}: {end:?}");
        let failed = verify(&phone, &journal);
        assert_eq!(checked.len() + failed, journal.files.len());
        // Only errors of single files may use up the attempts
        assert!(failed <= if seed % 4 == 1 || seed % 4 == 2 { 6 } else { 0 }, "seed {seed}: {failed} failed");
        // Failed ones can be tried again
        phone.set(Troubles::default());
        let mut again = Journal::open(&journal.path).unwrap();
        assert!(matches!(Work::default().run(&line, &Bad::default(), &mut again, &nothing).0, End::Done));
        assert_eq!(verify(&phone, &again), 0);
    }
}

#[test]
fn wrong_sizes_and_changes_are_named() {
    let place = Place::new("sizes");
    let mut files = small_set(12);
    files[0].1.promised = 0;
    files[1].1.promised += 1;
    files[2].1.promised -= 1;
    files[3].1.promised = 0xFFFF_FFFF;
    files[4].1.size = 0;
    let phone = Fake::new(3, files);
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    // One is deleted and one replaced while the others are copied
    phone.files.lock().unwrap().remove("Phone/DCIM/Camera/IMG_0010.jpg");
    phone.files.lock().unwrap().insert("Phone/DCIM/Camera/IMG_0011.jpg".into(), photo(777, 4321));
    assert!(matches!(Work::default().run(&line, &Bad::default(), &mut journal, &nothing).0, End::Done));
    let failed: Vec<usize> = (0..12).filter(|i| matches!(journal.files[*i].state, State::Failed(_))).collect();
    assert_eq!(failed, [0, 1, 2, 3, 4, 10]);
    phone.files.lock().unwrap().insert("Phone/DCIM/Camera/IMG_0010.jpg".into(), photo(1, 1));
    assert_eq!(verify(&phone, &journal), 6);
}

/// After a loose cable the phone shows only some of its files, and the others are not deleted for that.
#[test]
fn a_list_that_is_not_whole_yet() {
    let place = Place::new("partly");
    for seen_after in [1, 3] {
        let phone = Fake::new(3, small_set(40));
        let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
        let mut journal = start(&place, &phone);
        let mut reads = 0;
        *phone.before_read.lock().unwrap() = Some(Box::new(move |phone, _| {
            reads += 1;
            if reads == 10 {
                phone.session.fetch_add(1, SeqCst);
                phone.partly_for.store(seen_after, SeqCst);
                // One was really deleted meanwhile
                phone.files.lock().unwrap().remove("Phone/DCIM/Camera/IMG_0030.jpg");
            }
        }));
        let was_told = AtomicBool::new(false);
        let tell = |p: &Progress| {
            was_told.fetch_or(p.now == Now::Listing, SeqCst);
        };
        let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &tell);
        assert!(matches!(end, End::Done) && was_told.load(SeqCst));
        assert_eq!(phone.partly_for.load(SeqCst), 0);
        let failed: Vec<&str> = journal.files.iter().filter(|f| matches!(f.state, State::Failed(_))).map(|f| f.item.name()).collect();
        assert_eq!((failed, checked.len()), (vec!["IMG_0030.jpg"], 39));
        assert!(matches!(&journal.files[30].state, State::Failed(why) if why.contains("no longer")));
        let _ = fs::remove_dir_all(&place.0);
        fs::create_dir_all(&place.0).unwrap();
    }
}

/// While another program reads from the phone, a list may come empty and without an error.
#[test]
fn an_empty_list_is_no_proof() {
    let phone = Fake::new(3, small_set(40));
    phone.cable.store(1, SeqCst);
    let line = Arc::new(Line::new(Arc::new(Phoned(phone.clone())), PATIENCE));
    let empty = |folder: &str, times| {
        phone.empty_for.lock().unwrap().insert(folder.into(), times);
    };
    let read = || {
        let mut found = Vec::new();
        scan::read(&line, true, &Cancel::default(), &mut |items| found.extend(items)).map(|()| found.len())
    };
    // The whole phone, and one storage of two
    empty("Phone", 1);
    assert!(matches!(read(), Err(Trouble::Away(Away::Busy))));
    assert!(matches!(read(), Ok(40)));
    phone.files.lock().unwrap().insert("Card/DCIM/a.jpg".into(), photo(900, 10));
    empty("Card", 1);
    assert!(matches!(read(), Ok(40)));
    phone.files.lock().unwrap().remove("Card/DCIM/a.jpg");

    // A folder in a panel, the list of all photos, and copying from a panel
    let place = PhonePlace::new("mtp://Pixel_9/", "Pixel 9", line.clone());
    let top = PathBuf::from(place.key());
    let camera = top.join("Phone/DCIM/Camera");
    let look = |path: &Path| {
        let folder = place.read(path, false, &Cancel::default(), &|_| {});
        (folder.items.iter().filter(|i| !i.is_parent).count(), folder.error.is_some(), folder.asks_again)
    };
    empty("Phone/DCIM/Camera", 1);
    assert_eq!(look(&top.join(MEDIA)).0, 0);
    assert_eq!(look(&top.join(MEDIA)).0, 40);
    let collect = || place.collect(std::slice::from_ref(&top.join("Phone/DCIM")), &Cancel::default()).map(|(items, _)| items.len());
    empty("Phone/DCIM/Camera", 1);
    assert!(matches!(collect(), Ok(40)));
    phone.files.lock().unwrap().insert("Phone/DCIM/Camera/.temp-1.mp4".into(), photo(901, 0));
    assert!(matches!(collect(), Ok(40)));
    phone.files.lock().unwrap().remove("Phone/DCIM/Camera/.temp-1.mp4");
    empty("Phone/DCIM/Camera", 2);
    assert!(matches!(collect(), Err(Trouble::Away(Away::Busy))));
    empty("Phone/DCIM/Camera", 1);
    assert_eq!((look(&camera), look(&camera)), ((0, true, true), (40, false, false)));

    // While files are being copied: for a while, and to the end
    for (times, is_shown) in [(8, true), (usize::MAX, false)] {
        let place = Place::new("empty");
        let mut journal = start(&place, &phone);
        let mut reads = 0;
        *phone.before_read.lock().unwrap() = Some(Box::new(move |phone, _| {
            reads += 1;
            if reads == 10 {
                phone.session.fetch_add(1, SeqCst);
                phone.partly_for.store(2, SeqCst);
                phone.empty_for.lock().unwrap().insert("Phone/DCIM/Camera".into(), times);
            }
        }));
        // One was really deleted, so the list is asked for
        let gone = phone.files.lock().unwrap().remove("Phone/DCIM/Camera/IMG_0030.jpg").unwrap();
        let was_busy = AtomicBool::new(false);
        let tell = |p: &Progress| {
            was_busy.fetch_or(p.now == Now::Phone(Away::Busy), SeqCst);
        };
        let (end, _) = Work::default().run(&line, &Bad::default(), &mut journal, &tell);
        assert!(matches!(end, End::Done) && was_busy.load(SeqCst));
        let why: Vec<&str> = journal.files.iter().filter_map(|f| if let State::Failed(why) = &f.state { Some(why.as_str()) } else { None }).collect();
        assert!(!why.is_empty() && why.iter().all(|w| w.contains("no longer") == is_shown), "{why:?}");
        phone.files.lock().unwrap().insert("Phone/DCIM/Camera/IMG_0030.jpg".into(), gone);
        phone.empty_for.lock().unwrap().clear();
        phone.partly_for.store(0, SeqCst);
        *phone.before_read.lock().unwrap() = None;
    }
}

/// The phone goes away while it is telling what it has, and the system hands over a part of the list as if it was whole.
#[test]
fn a_list_that_was_broken_off() {
    let phone = Fake::new(3, small_set(40));
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let read = || {
        let mut found = Vec::new();
        scan::read(&line, true, &Cancel::default(), &mut |items| found.extend(items)).map(|()| found.len())
    };
    phone.goes_in_list.store(1, SeqCst);
    assert!(matches!(read(), Err(Trouble::Away(Away::Missing))));
    assert!(matches!(read(), Ok(40)));
    phone.goes_in_list.store(1, SeqCst);
    assert!(matches!(line.ask(Rank::Look, &Cancel::default(), |link| link.folder("Phone/DCIM/Camera")), Err(Trouble::Away(_))));

    // While files are being copied, each time that the list is read
    for time in 1..=5 {
        let place = Place::new("broken-off");
        let mut journal = start(&place, &phone);
        // One was really deleted, so the list is asked for
        phone.files.lock().unwrap().remove("Phone/DCIM/Camera/IMG_0030.jpg");
        phone.goes_in_list.store(time, SeqCst);
        let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &nothing);
        assert!(matches!(end, End::Done));
        assert_eq!(phone.goes_in_list.load(SeqCst), 0);
        let failed: Vec<&str> = journal.files.iter().filter(|f| matches!(f.state, State::Failed(_))).map(|f| f.item.name()).collect();
        assert_eq!((failed, checked.len()), (vec!["IMG_0030.jpg"], 39), "{time}");
        phone.files.lock().unwrap().insert("Phone/DCIM/Camera/IMG_0030.jpg".into(), photo(31, 1000 + 7919 * 30));
    }
}

/// A file that the phone did not hear to delete is not called deleted because of a list that is not whole.
#[test]
fn a_list_that_is_not_whole_after_deleting() {
    let place = Place::new("partly-deleted");
    let phone = Fake::new(1, small_set(20));
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let disk = Bad::default();
    let (mut journal, checked) = copied(&place, &phone, &line, &disk);
    // The program was killed before the phone was asked
    let begun = (0..20).map(|n| (n, State::Deleting(journal.files[n].state.place().unwrap().into()))).collect();
    journal.set_all(begun).unwrap();
    // A folder that shows nothing, although other photos were left in it
    let state = journal.files[0].state.place().map(|p| State::Copied(p.into())).unwrap();
    journal.set_all(vec![(0, state)]).unwrap();
    phone.empty_for.lock().unwrap().insert("Phone/DCIM/Camera".into(), usize::MAX);
    let _ = plan(&line, &disk, &mut journal, &checked);
    assert!(journal.files[1..].iter().all(|f| matches!(f.state, State::Deleting(_))));
    phone.empty_for.lock().unwrap().clear();
    phone.partly_for.store(3, SeqCst);
    let first = plan(&line, &disk, &mut journal, &checked);
    assert_eq!((first.ready.len(), first.staying.len()), (20, 0));
    assert!(journal.files[1..].iter().all(|f| matches!(f.state, State::Found(_))));
    // What was confirmed is waited for as well
    phone.partly_for.store(3, SeqCst);
    let erased = delete(&line, &disk, &mut journal, &checked, &first.ready);
    assert_eq!((erased.deleted.len(), erased.staying.len(), erased.unknown), (20, 0, 0));
}

#[test]
fn a_disk_that_is_full_away_or_lies() {
    let phone = Fake::new(5, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);

    // Full in the middle of a film, then there is room again
    let place = Place::new("full");
    let mut journal = start(&place, &phone);
    let disk = Bad { free: Some(AtomicU64::new(30 << 20)), ..Default::default() };
    assert!(matches!(Work::default().run(&line, &disk, &mut journal, &nothing).0, End::Full));
    let mut journal = Journal::open(&journal.path).unwrap();
    assert!(matches!(Work::default().run(&line, &Bad::default(), &mut journal, &nothing).0, End::Done));
    assert_eq!(verify(&phone, &journal), 0);

    // Taken out, and another one at the same place meanwhile
    let place = Place::new("away");
    let mut journal = start(&place, &phone);
    let disk = Bad::default();
    disk.other.store(true, SeqCst);
    let (told, waited) = (AtomicUsize::new(0), AtomicUsize::new(0));
    let tell = |p: &Progress| {
        waited.fetch_add(usize::from(p.now == Now::Disk), SeqCst);
        if p.now == Now::Copying && told.fetch_add(1, SeqCst) % 9 == 5 {
            disk.away_for.store(4, SeqCst);
        }
    };
    assert!(matches!(Work::default().run(&line, &disk, &mut journal, &tell).0, End::Done));
    assert!(waited.load(SeqCst) > 0);
    assert_eq!(verify(&phone, &journal), 0);

    // It lies three times, and everything is right in the end
    let place = Place::new("lies");
    let mut journal = start(&place, &phone);
    let disk = Bad { lies: AtomicUsize::new(3), ..Default::default() };
    let (end, checked) = Work::default().run(&line, &disk, &mut journal, &nothing);
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!((verify(&phone, &journal), checked.len()), (0, journal.files.len()));

    // It always lies
    let place = Place::new("always");
    let mut journal = start(&place, &phone);
    let (end, checked) = Work::default().run(&line, &Bad { lies: AtomicUsize::new(usize::MAX), ..Default::default() }, &mut journal, &nothing);
    assert!(matches!(end, End::BadDisk), "{end:?}");
    assert!(checked.is_empty());

    // A short refusal
    let place = Place::new("short");
    let mut journal = start(&place, &phone);
    assert!(matches!(Work::default().run(&line, &Bad { fails: AtomicUsize::new(2), ..Default::default() }, &mut journal, &nothing).0, End::Done));
    assert_eq!(verify(&phone, &journal), 0);
}

#[test]
fn the_disk_comes_back_at_another_place() {
    let phone = Fake::new(8, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let place = Place::new("moved");
    let (first, second) = (place.0.join("DISK"), place.0.join("DISK1"));
    fs::create_dir_all(first.join("Photos")).unwrap();
    let head = Head { phone: "serial".into(), volume: "disk".into(), target: first.join("Photos"), inside: Some("Photos".into()), ..Default::default() };
    let mut journal = Journal::create(&place.0.join("journal"), head, &phone.items()).unwrap();
    let disk = Bad { place: Mutex::new(Some(first.clone())), ..Default::default() };
    // Once while copying and once back again while the copies are being read
    let tell = |p: &Progress| {
        let (from, to) = if p.now == Now::Checking { (&second, &first) } else { (&first, &second) };
        let is_time = p.files_done == 12 && disk.place.lock().unwrap().as_ref() == Some(from);
        if is_time {
            fs::rename(from, to).unwrap();
            *disk.place.lock().unwrap() = Some(to.clone());
        }
    };
    let (end, checked) = Work::default().run(&line, &disk, &mut journal, &tell);
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!((verify(&phone, &journal), checked.len()), (0, journal.files.len()));
    assert!(!second.exists() && journal.head.target == first.join("Photos"));
    assert!(checked.iter().all(|c| c.copy.path.starts_with(&first)));

    // The next start of the program finds it too
    let journal = Journal::open(&journal.path).unwrap();
    fs::rename(&first, &second).unwrap();
    *disk.place.lock().unwrap() = Some(second.clone());
    assert_eq!(target_of(&disk, &journal.head), Some(second.join("Photos")));
}

#[test]
fn a_removed_work_folder_is_made_again() {
    let phone = Fake::new(9, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let place = Place::new("parts");
    let mut journal = start(&place, &phone);
    let (told, copies) = (AtomicUsize::new(0), place.0.join("copies"));
    let tell = |p: &Progress| {
        if p.now == Now::Copying && told.fetch_add(1, SeqCst) % 37 == 7 {
            let _ = fs::remove_dir_all(copies.join(".margib-part"));
        }
    };
    let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &tell);
    assert!(matches!(end, End::Done), "{end:?}");
    assert!(told.load(SeqCst) > 40);
    assert_eq!((verify(&phone, &journal), checked.len()), (0, journal.files.len()));
}

/// After a power cut the journal can say more than the disk holds.
#[test]
fn copies_are_read_again_after_a_power_cut() {
    let phone = Fake::new(10, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let place = Place::new("power");
    let mut journal = start(&place, &phone);
    let work = Work::default();
    let tell = |p: &Progress| {
        if p.files_done == 20 {
            work.control.stop();
        }
    };
    assert!(matches!(work.run(&line, &Bad::default(), &mut journal, &tell).0, End::Cancelled));
    let mut journal = Journal::open(&journal.path).unwrap();
    let copies: Vec<PathBuf> = journal.files.iter().filter_map(|f| f.state.place()).map(|p| journal.head.target.join(p)).collect();
    assert!(copies.len() >= 15);
    for (n, path) in copies.iter().enumerate() {
        let file = File::options().write(true).open(path).unwrap();
        let data = file.metadata().unwrap();
        match n % 4 {
            // Zeros of the right size and date, half of a file, no file
            0 => {
                file.set_len(0).unwrap();
                file.set_len(data.len()).unwrap();
            }
            1 => file.set_len(data.len() / 2).unwrap(),
            2 => fs::remove_file(path).unwrap(),
            _ => {}
        }
        file.set_modified(data.modified().unwrap()).unwrap();
    }
    fs::remove_dir_all(journal.head.target.join(".margib-part")).unwrap();
    let disk = Bad::default();
    let (end, checked) = Work::default().run(&line, &disk, &mut journal, &nothing);
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!((verify(&phone, &journal), checked.len()), (0, journal.files.len()));
    assert!(disk.settled.load(SeqCst) >= 2);
}

#[test]
fn large_files_do_not_go_to_fat() {
    let place = Place::new("fat");
    let phone = Fake::new(5, [("DCIM/film.mp4".to_string(), photo(1, 5 << 30)), ("DCIM/a.jpg".to_string(), photo(2, 100))]);
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    assert!(matches!(Work::default().run(&line, &Bad { fat: true, ..Default::default() }, &mut journal, &nothing).0, End::Done));
    assert_eq!(verify(&phone, &journal), 1);
    assert!(!phone.reads.lock().unwrap().contains_key("DCIM/film.mp4"));
    assert!(matches!(&journal.files.iter().find(|f| f.item.size > 5000).unwrap().state, State::Failed(why) if why.contains("4 GB")));
}

#[test]
fn android_needs_the_same_size() {
    let place = Place::new("android");
    let phone = Fake::new(5, small_set(3));
    let target = place.0.join("copies");
    fs::create_dir_all(&target).unwrap();
    let other = target.join("IMG_0001.jpg");
    fs::write(&other, b"something shorter").unwrap();
    File::options().write(true).open(&other).unwrap().set_modified(std::time::UNIX_EPOCH + Duration::from_secs(JULY as u64 + 2)).unwrap();
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    let work = Work { order: Order { folders: Folders::None, ..Work::default().order }, ..Default::default() };
    assert!(matches!(work.run(&line, &Bad::default(), &mut journal, &nothing).0, End::Done));
    assert_eq!(verify(&phone, &journal), 0);
    assert_eq!(fs::read(&other).unwrap(), b"something shorter");
    assert!(target.join("IMG_0001 (1).jpg").exists());
}

#[test]
fn pausing_and_stopping() {
    let place = Place::new("pause");
    let phone = Fake::new(5, mixed_set());
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    let work = Work::default();
    let control = work.control.clone();
    let told = AtomicUsize::new(0);
    let tell = |p: &Progress| match told.fetch_add(1, SeqCst) {
        10 => control.pause(true),
        _ if p.now == Now::Paused => {
            let control = control.clone();
            thread::spawn(move || {
                thread::sleep(Duration::from_millis(50));
                control.pause(false);
            });
        }
        25 => control.stop(),
        _ => {}
    };
    assert!(matches!(work.run(&line, &Bad::default(), &mut journal, &tell).0, End::Cancelled));
    let mut journal = Journal::open(&journal.path).unwrap();
    assert!(matches!(Work::default().run(&line, &Bad::default(), &mut journal, &nothing).0, End::Done));
    assert_eq!(verify(&phone, &journal), 0);
    // Breaking off a read would hang the driver of the phone
    assert_eq!(phone.broken_off.load(SeqCst), 0);
}

#[test]
fn a_phone_that_hangs_waits_for_its_cable() {
    let place = Place::new("hang");
    let phone = Fake::new(5, mixed_set());
    phone.cable.store(1, SeqCst);
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    let work = Work::default();
    let (control, told, helper) = (work.control.clone(), AtomicUsize::new(0), Mutex::new(None));
    let tell = |p: &Progress| {
        if told.fetch_add(1, SeqCst) == 10 {
            phone.is_frozen.store(true, SeqCst);
        }
        let mut helper = helper.lock().unwrap();
        if p.now == Now::Phone(Away::Frozen) && helper.is_none() {
            let (phone, control) = (phone.clone(), control.clone());
            *helper = Some(thread::spawn(move || {
                thread::sleep(Duration::from_millis(300));
                let calls = phone.calls.load(SeqCst);
                thread::sleep(Duration::from_millis(700));
                assert_eq!(phone.calls.load(SeqCst), calls, "a phone that hangs is not asked again");
                phone.is_frozen.store(false, SeqCst);
                phone.cable.store(2, SeqCst);
                control.nudge();
            }));
        }
    };
    assert!(matches!(work.run(&line, &Bad::default(), &mut journal, &tell).0, End::Done));
    helper.lock().unwrap().take().expect("the state was shown").join().unwrap();
    assert_eq!(verify(&phone, &journal), 0);
}

#[test]
fn a_look_does_not_wait_for_the_whole_film() {
    let place = Place::new("look");
    let phone = Fake::new(5, [("DCIM/film.mp4".to_string(), photo(1, 400 << 20)), ("DCIM/a.jpg".to_string(), photo(2, 100_000))]);
    let line = Arc::new(Line::new(Arc::new(Phoned(phone.clone())), PATIENCE));
    let mut journal = start(&place, &phone);
    let (told, answer) = (AtomicUsize::new(0), Mutex::new(None));
    let tell = |p: &Progress| {
        if p.name == "film.mp4" && p.now == Now::Copying && told.fetch_add(1, SeqCst) == 3 {
            let line = line.clone();
            *answer.lock().unwrap() = Some(thread::spawn(move || {
                let start = Instant::now();
                let bytes = line.ask(Rank::Look, &Cancel::default(), |link| link.read("DCIM/a.jpg", 1 << 20, 0, 1 << 20)).unwrap();
                (bytes, start.elapsed())
            }));
        }
    };
    assert!(matches!(Work::default().run(&line, &Bad::default(), &mut journal, &tell).0, End::Done));
    let (bytes, took) = answer.lock().unwrap().take().unwrap().join().unwrap();
    assert_eq!(bytes, bytes_of(&photo(2, 100_000)));
    assert!(took < Duration::from_secs(3), "{took:?}");
    assert_eq!(verify(&phone, &journal), 0);
    assert!(phone.reads.lock().unwrap()["DCIM/film.mp4"] <= 3, "the film goes on where it stopped");
}

#[test]
fn the_list_of_a_phone() {
    let at = |path: &str| (path.to_string(), photo(1, 10));
    let phone = Fake::new(
        1,
        [
            "Phone/DCIM/Camera/a.jpg",
            "Phone/DCIM/.thumbnails/b.jpg",
            "Phone/Android/data/x/c.jpg",
            "Phone/Android/media/com.whatsapp/WhatsApp/d.jpg",
            "Phone/Music/e.jpg",
            "Phone/Telegram/f.mp4",
            "Phone/Download/g.png",
            "Phone/Download/g.pdf",
            "Card/DCIM/100/h.cr2",
            "Card/Movies/i.mkv",
        ]
        .map(at),
    );
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut found = Vec::new();
    scan::read(&line, true, &Cancel::default(), &mut |items| found.extend(items)).unwrap();
    let mut names: Vec<&str> = found.iter().map(|i| i.name()).collect();
    names.sort_unstable();
    assert_eq!(names, ["a.jpg", "d.jpg", "f.mp4", "g.png", "h.cr2", "i.mkv"]);
    let usual: Vec<String> = scan::groups(&found).into_iter().filter(|g| g.is_usual).map(|g| g.path).collect();
    assert_eq!(usual.len(), 3, "{usual:?}");
}

/// The program is killed at any moment, again and again, until a run comes to the end.
#[test]
fn a_phone_in_a_panel() {
    let fake = Fake::new(8, mixed_set());
    let line = Arc::new(Line::new(Arc::new(Phoned(fake.clone())), PATIENCE));
    let phone = PhonePlace::new("mtp://Pixel_9/", "Pixel 9", line);
    let top = PathBuf::from(phone.key());
    assert_eq!(phone.address(), "mtp://Pixel_9/");
    let read = |path: &Path| phone.read(path, false, &Cancel::default(), &|_| {});
    // The only storage is not a step of its own
    let folder = read(&top);
    assert_eq!(folder.error, None);
    let mut rows: Vec<PathBuf> = folder.items.iter().map(|i| folder.path_of(i)).collect();
    rows.sort();
    assert_eq!(rows, [top.join(MEDIA), top.join("Phone/DCIM"), top.join("Phone/Pictures")]);
    assert_eq!((phone.above(&top.join("Phone/DCIM")), phone.above(&top)), (Some(top.clone()), None));
    let camera = read(&top.join("Phone/DCIM/Camera"));
    assert_eq!(camera.items.iter().filter(|i| !i.is_parent).count(), 36);
    assert_eq!(phone.size(&top.join("Phone/Pictures"), &Cancel::default()).unwrap(), 5000 + 1000 + 7919 * 4);
    // All photos and films, read once for each connection
    fake.cable.store(3, SeqCst);
    assert_eq!(read(&top.join(MEDIA)).items.iter().filter(|i| !i.is_folder).count(), 38);
    let calls = fake.calls.load(SeqCst);
    read(&top.join(MEDIA));
    assert_eq!(fake.calls.load(SeqCst), calls);
    fake.cable.store(4, SeqCst);
    read(&top.join(MEDIA));
    assert!(fake.calls.load(SeqCst) > calls);
    // A film of several pieces arrives as it is, also while the cable is being unplugged later
    let n = camera.items.iter().position(|i| camera.path_of(i).ends_with("VID_4.mp4")).unwrap() as u32;
    let mut bytes = Vec::new();
    let mut each = |_, from: &mut dyn Read| Ok(from.read_to_end(&mut bytes).map(drop)?);
    phone.contents(&camera, &[n], &Cancel::default(), &mut each).unwrap();
    assert!(bytes == bytes_of(&photo(104, 3 * CHUNK as u64 + 12_345)));
    fake.away_for.store(1000, SeqCst);
    fake.session.fetch_add(1, SeqCst);
    assert!(read(&top.join("Phone/DCIM")).error.unwrap().contains("Pixel 9"));
}

#[test]
fn copying_from_a_panel() {
    let place = Place::new("panel");
    let mut files = small_set(4);
    files.push(("Phone/DCIM/Camera/empty.txt".into(), photo(9, 0)));
    files.push(("Phone/DCIM/Trip/IMG_0000.jpg".into(), photo(50, 700)));
    files.push(("Phone/DCIM/Trip/same.jpg".into(), photo(1, 1000)));
    let fake = Fake::new(9, files);
    let line = Line::new(Arc::new(Phoned(fake.clone())), PATIENCE);
    let copies = place.0.join("copies");
    let run = |base: &str, replaces, name: &str| {
        let mut journal = start(&place, &fake);
        journal.head.target = copies.join(name);
        let work = Work { order: Order::below(base, replaces), keeps_repeated: true, ..Default::default() };
        let (end, checked) = work.run(&line, &Bad::default(), &mut journal, &nothing);
        assert!(matches!(end, End::Done), "{end:?}");
        assert_eq!((checked.len(), verify(&fake, &journal)), (7, 0));
        journal
    };
    // Folders as on the phone, the same content twice and an empty file
    run("Phone/DCIM", false, "a");
    let trip = fs::read(copies.join("a/Trip/IMG_0000.jpg")).unwrap();
    assert_eq!((trip.len(), count_files(&copies.join("a"))), (700, 7));
    assert_eq!(fs::read(copies.join("a/Trip/same.jpg")).unwrap(), fs::read(copies.join("a/Camera/IMG_0000.jpg")).unwrap());
    assert_eq!(fs::metadata(copies.join("a/Camera/empty.txt")).unwrap().len(), 0);
    // What is there stays, and the new ones get numbers
    run("Phone/DCIM", false, "a");
    assert_eq!((fs::read(copies.join("a/Trip/IMG_0000.jpg")).unwrap(), count_files(&copies.join("a"))), (trip.clone(), 14));
    assert!(copies.join("a/Trip/IMG_0000 (1).jpg").exists());
    // All photos together: two files with one name do not replace each other
    fs::create_dir_all(copies.join("b")).unwrap();
    fs::write(copies.join("b/IMG_0000.jpg"), "old").unwrap();
    run(MEDIA, true, "b");
    assert_eq!(count_files(&copies.join("b")), 7);
    assert_ne!(fs::read(copies.join("b/IMG_0000.jpg")).unwrap(), b"old");
    assert!(copies.join("b/IMG_0000 (1).jpg").exists());
}

// ── Deleting ──

/// Copies everything and reads it again.
fn copied(place: &Place, phone: &Fake, line: &Line, disk: &Bad) -> (Journal, Vec<Checked>) {
    let mut journal = start(place, phone);
    let (end, checked) = Work::default().run(line, disk, &mut journal, &nothing);
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!(checked.len(), journal.files.len());
    (journal, checked)
}

fn plan(line: &Line, disk: &dyn Disk, journal: &mut Journal, checked: &[Checked]) -> Plan {
    Erase { line, disk, journal, checked, cancel: &Cancel::default(), pauses: &PAUSES, tell: &|_, _| {} }.plan().unwrap()
}

/// The user confirms all that was offered.
fn delete(line: &Line, disk: &dyn Disk, journal: &mut Journal, checked: &[Checked], agreed: &[Item]) -> Erased {
    let agreed: HashSet<Item> = agreed.iter().cloned().collect();
    Erase { line, disk, journal, checked, cancel: &Cancel::default(), pauses: &PAUSES, tell: &|_, _| {} }.run(&agreed)
}

/// The only thing that counts: what the phone has lost is on the disk, exactly.
fn nothing_is_lost(before: &BTreeMap<String, Photo>, phone: &Fake, journal: &Journal) -> usize {
    let files = phone.files.lock().unwrap();
    let mut gone = 0;
    for (path, photo) in before.iter().filter(|(p, _)| !files.contains_key(*p)) {
        let file = journal.files.iter().find(|f| f.item.path == *path).unwrap();
        let copy = fs::read(journal.head.target.join(file.state.place().unwrap())).unwrap();
        assert!(copy == bytes_of(photo), "{path} is lost");
        gone += 1;
    }
    gone
}

fn reasons(staying: &[(Item, Refusal)]) -> BTreeMap<&str, Refusal> {
    staying.iter().map(|(i, r)| (i.name(), *r)).collect()
}

#[test]
fn deletes_only_what_was_confirmed() {
    let place = Place::new("delete");
    let phone = Fake::new(1, mixed_set());
    let before = phone.files.lock().unwrap().clone();
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let disk = Bad::default();
    let (mut journal, checked) = copied(&place, &phone, &line, &disk);
    let plan = plan(&line, &disk, &mut journal, &checked);
    assert_eq!((plan.ready.len(), plan.staying.len()), (before.len(), 0));
    assert!(phone.deleted.lock().unwrap().is_empty(), "a plan deletes nothing");
    // Nobody agreed
    let erased = delete(&line, &disk, &mut journal, &checked, &[]);
    assert_eq!((erased.deleted.len(), erased.staying.len()), (0, before.len()));
    assert!(erased.staying.iter().all(|s| s.1 == Refusal::NoConsent));
    // To five of them
    let erased = delete(&line, &disk, &mut journal, &checked, &plan.ready[..5]);
    assert!(matches!(erased.end, erase::End::Done));
    assert_eq!((erased.deleted, erased.staying.len()), (plan.ready[..5].to_vec(), before.len() - 5));
    let erased = delete(&line, &disk, &mut journal, &checked, &plan.ready);
    assert_eq!((erased.deleted.len(), erased.staying.len(), erased.unknown), (before.len() - 5, 0, 0));
    assert_eq!(nothing_is_lost(&before, &phone, &journal), before.len());
    // The journal tells it later too
    let read = Journal::open(&journal.path).unwrap();
    assert!(read.files.iter().all(|f| matches!(f.state, State::Deleted(_))));
}

#[test]
fn stays_when_anything_is_not_right() {
    let names = ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "live.heic", "live.mov", "new.jpg", "text.pdf"];
    let files = names.iter().enumerate().map(|(i, n)| (format!("Phone/DCIM/{n}"), photo(i as u64 + 1, 200_000 + i as u64)));
    let place = Place::new("stays");
    let phone = Fake::new(1, files);
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let disk = Bad::default();
    let (mut journal, checked) = copied(&place, &phone, &line, &disk);
    let copy = |name: &str| checked.iter().find(|c| c.item.name() == name).unwrap().copy.path.clone();
    let before = phone.files.lock().unwrap().clone();

    fs::write(copy("a.jpg"), bytes_of(&photo(9, 200_000))).unwrap();
    fs::remove_file(copy("b.jpg")).unwrap();
    {
        let mut files = phone.files.lock().unwrap();
        files.insert("Phone/DCIM/c.jpg".into(), photo(3, 200_003));
        files.remove("Phone/DCIM/d.jpg");
        // A part that came after the copying
        files.insert("Phone/DCIM/new.xmp".into(), photo(50, 50));
    }
    fs::remove_file(copy("live.mov")).unwrap();
    let plan = plan(&line, &disk, &mut journal, &checked);
    let why = reasons(&plan.staying);
    assert_eq!(plan.ready.iter().map(Item::name).collect::<Vec<_>>(), ["text.pdf"]);
    let expected = [
        ("a.jpg", Refusal::CopyChanged),
        ("b.jpg", Refusal::CopyChanged),
        ("c.jpg", Refusal::PhoneChanged),
        ("d.jpg", Refusal::PhoneChanged),
        ("live.heic", Refusal::Unit),
        ("live.mov", Refusal::CopyChanged),
        ("new.jpg", Refusal::Unit),
    ];
    assert_eq!(why, expected.into_iter().collect());

    // Whole tasks: an iPhone, a cloud, a disk that was taken out for a moment, a list that shows nothing
    let cloud = Bad { is_cloud: true, ..Default::default() };
    let all = |plan: Plan, refusal: Refusal| assert!(plan.ready.is_empty() && plan.staying.iter().any(|s| s.1 == refusal), "{refusal:?} {plan:?}");
    all(self::plan(&line, &cloud, &mut journal, &checked), Refusal::Target);
    disk.taken_out.store(1, SeqCst);
    all(self::plan(&line, &disk, &mut journal, &checked), Refusal::DiskAway);
    let iphone = Arc::new(Fake { is_iphone: true, files: Mutex::new(before), ..Arc::into_inner(Fake::new(1, [])).unwrap() });
    all(self::plan(&Line::new(Arc::new(Phoned(iphone)), PATIENCE), &Bad::default(), &mut journal, &checked), Refusal::Route);
    let locked = Line::new(Arc::new(Phoned(Arc::new(Fake { shows_nothing: true, ..Arc::into_inner(Fake::new(1, [])).unwrap() }))), PATIENCE);
    let cancel = Cancel::default();
    let result = Erase { line: &locked, disk: &Bad::default(), journal: &mut journal, checked: &checked, cancel: &cancel, pauses: &PAUSES, tell: &|_, _| {} }.plan();
    assert!(matches!(result, Err(Trouble::Away(Away::Locked))));
    assert!(phone.deleted.lock().unwrap().is_empty());
}

#[test]
fn an_older_copy_is_compared_with_the_phone() {
    let place = Place::new("older");
    let phone = Fake::new(1, small_set(6));
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let disk = Bad::default();
    let (first, _) = copied(&place, &phone, &line, &disk);
    // Another content with the same name, size and date
    phone.files.lock().unwrap().get_mut("Phone/DCIM/Camera/IMG_0003.jpg").unwrap().content = 999;
    let mut again = start(&place, &phone);
    let work = Work { history: vec![Journal::open(&first.path).unwrap()], ..Default::default() };
    let (_, checked) = work.run(&line, &disk, &mut again, &nothing);
    assert_eq!(checked.iter().filter(|c| c.is_fresh).count(), 0);
    let agreed = plan(&line, &disk, &mut again, &checked).ready;
    let erased = delete(&line, &disk, &mut again, &checked, &agreed);
    assert_eq!(erased.deleted.len(), 5);
    assert_eq!(reasons(&erased.staying), [("IMG_0003.jpg", Refusal::Different)].into_iter().collect());
}

/// The copy of one photo was deleted, and another one with the same name and size got its place.
#[test]
fn a_place_that_belongs_to_another_photo_now() {
    let place = Place::new("taken");
    let (first, second) = ("Phone/DCIM/IMG_1.jpg".to_string(), "Phone/Pictures/IMG_1.jpg".to_string());
    let same = |content| Photo { modified: JULY, ..photo(content, 5000) };
    let old = Fake::new(1, [(second.clone(), same(2))]);
    let line = Line::new(Arc::new(Phoned(old.clone())), PATIENCE);
    let (before, _) = copied(&place, &old, &line, &Bad::default());
    fs::remove_dir_all(place.0.join("copies")).unwrap();

    let phone = Fake::new(1, [(first, same(1)), (second, same(2))]);
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = start(&place, &phone);
    let work = Work { history: vec![Journal::open(&before.path).unwrap()], ..Default::default() };
    let (_, checked) = work.run(&line, &Bad::default(), &mut journal, &nothing);
    assert_eq!((verify(&phone, &journal), checked.len(), count_files(&place.0.join("copies"))), (0, 2, 2));

    // Even when a journal already says so, the second reading finds it out
    let mut journal = start(&place, &phone);
    let known = |n: usize| (before.files[0].sums.clone(), checked.iter().find(|c| c.item == journal.files[n].item).unwrap().copy.sums.clone());
    let ((wrong, right), copy) = (known(0), checked.iter().find(|c| c.item == journal.files[0].item).unwrap().copy.path.clone());
    let at = copy.strip_prefix(place.0.join("copies")).unwrap().to_str().unwrap().to_string();
    for (n, sums) in [(0, right), (1, wrong)] {
        journal.add_sums(n, 0, &sums, Some(5000)).unwrap();
        journal.set(n, State::Found(at.clone())).unwrap();
    }
    let (end, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &nothing);
    assert!(matches!(end, End::Done), "{end:?}");
    assert_eq!((verify(&phone, &journal), checked.len()), (0, 2));
}

#[test]
fn a_phone_that_breaks_while_deleting() {
    for seed in 0..60 {
        let place = Place::new(&format!("erase-{seed}"));
        let films = (0..10).map(|i| (format!("Phone/DCIM/Camera/IMG_{i:04}.mov"), photo(300 + i, 90_000)));
        let phone = Fake::new(seed, small_set(40).into_iter().chain(films));
        let before = phone.files.lock().unwrap().clone();
        let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
        let disk = Bad::default();
        let (mut journal, checked) = copied(&place, &phone, &line, &disk);
        phone.set(match seed % 4 {
            0 => Troubles { refuses: 5, ..Default::default() },
            1 => Troubles { unheard: 8, ..Default::default() },
            2 => Troubles { cable: 25, error: 25, unheard: 12, refuses: 12, ..Default::default() },
            _ => Troubles { locked: 2, cable: 15, silent: 90, ..Default::default() },
        });
        let mut rounds = 0;
        while !phone.files.lock().unwrap().is_empty() {
            rounds += 1;
            assert!(rounds < 400, "seed {seed}");
            let cancel = Cancel::default();
            let Ok(plan) = Erase { line: &line, disk: &disk, journal: &mut journal, checked: &checked, cancel: &cancel, pauses: &PAUSES, tell: &|_, _| {} }.plan() else {
                continue;
            };
            let deleted = phone.deleted.lock().unwrap().len();
            let erased = delete(&line, &disk, &mut journal, &checked, &plan.ready);
            let now = phone.deleted.lock().unwrap().len() - deleted;
            // Said is only what is true, and what is not known is called so
            assert!(erased.deleted.len() <= now && now <= erased.deleted.len() + erased.unknown, "seed {seed}: {now} {erased:?}");
            nothing_is_lost(&before, &phone, &journal);
            journal = Journal::open(&journal.path).unwrap();
        }
        assert_eq!(nothing_is_lost(&before, &phone, &journal), before.len());
    }
}

#[test]
fn stops_at_the_first_trouble() {
    let place = Place::new("stops");
    let phone = Fake::new(1, small_set(30));
    let before = phone.files.lock().unwrap().clone();
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let disk = Bad::default();
    let (mut journal, checked) = copied(&place, &phone, &line, &disk);
    let agreed = plan(&line, &disk, &mut journal, &checked).ready;
    // It wants nothing at all
    phone.set(Troubles { refuses: 1, ..Default::default() });
    let erased = delete(&line, &disk, &mut journal, &checked, &agreed);
    assert!(matches!(erased.end, erase::End::Refused));
    assert_eq!((erased.deleted.len(), erased.staying.len()), (0, 3));
    phone.set(Troubles::default());
    // The disk is taken out in the middle, and put back at once
    let tell = |done: usize, _: usize| {
        if done == 4 {
            disk.taken_out.fetch_add(1, SeqCst);
        }
    };
    let consent: HashSet<Item> = agreed.iter().cloned().collect();
    let erased = Erase { line: &line, disk: &disk, journal: &mut journal, checked: &checked, cancel: &Cancel::default(), pauses: &PAUSES, tell: &tell }.run(&consent);
    assert!(matches!(erased.end, erase::End::Disk));
    assert_eq!(erased.deleted.len(), 4);
    disk.taken_out.store(0, SeqCst);
    // Stopped by the user
    let cancel = Cancel::default();
    let tell = |done: usize, _: usize| {
        if done == 6 {
            cancel.cancel()
        }
    };
    let erased = Erase { line: &line, disk: &disk, journal: &mut journal, checked: &checked, cancel: &cancel, pauses: &PAUSES, tell: &tell }.run(&consent);
    assert!(matches!(erased.end, erase::End::Cancelled));
    assert_eq!((erased.deleted.len(), erased.unknown), (6, 0));
    // Another photo takes the place of one just before its turn
    let mut looks = 0;
    *phone.after_look.lock().unwrap() = Some(Box::new(move |phone, _| {
        looks += 1;
        if looks == 3 {
            let mut files = phone.files.lock().unwrap();
            let path = files.keys().nth(5).unwrap().clone();
            files.insert(path, photo(5000, 77));
        }
    }));
    let erased = delete(&line, &disk, &mut journal, &checked, &agreed);
    assert_eq!((erased.deleted.len(), reasons(&erased.staying).into_values().collect::<Vec<_>>()), (19, vec![Refusal::PhoneChanged]));
    assert_eq!(nothing_is_lost(&before, &phone, &journal), 29);
}

/// Killed at any moment, also between the deleting and its line in the journal.
#[test]
fn killed_while_deleting() {
    if std::env::var_os("MARGIB_ERASED").is_some() {
        return;
    }
    let place = Place::new("killed-erase");
    fs::create_dir_all(place.0.join("gone")).unwrap();
    let phone = Fake::new(1, small_set(200));
    let before = phone.files.lock().unwrap().clone();
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let (journal, _) = copied(&place, &phone, &line, &Bad::default());
    let dice = Dice(AtomicU64::new(3));
    // Kills before the first file was deleted say nothing
    let (mut killed, mut idle, mut left) = (0, 0, before.len());
    while left > 0 {
        let program = std::env::current_exe().unwrap();
        let mut child = std::process::Command::new(program)
            .args(["--exact", "child_that_deletes", "--nocapture"])
            .env("MARGIB_ERASED", &place.0)
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        thread::sleep(Duration::from_millis(50 + dice.below(150) + 40 * idle));
        let is_done = child.try_wait().unwrap().is_some();
        let _ = child.kill();
        assert!(!is_done || child.wait().unwrap().success());
        let _ = child.wait();
        for entry in fs::read_dir(place.0.join("gone")).unwrap().flatten() {
            phone.files.lock().unwrap().remove(&entry.file_name().to_string_lossy().replace('|', "/"));
        }
        nothing_is_lost(&before, &phone, &Journal::open(&journal.path).unwrap());
        let now = phone.files.lock().unwrap().len();
        (killed, idle) = if now < left { (killed + usize::from(!is_done), idle.saturating_sub(1)) } else { (killed, idle + 1) };
        assert!(idle < 100);
        left = now;
    }
    assert!(killed > 5, "{killed} killed");
    // The list of the phone tells about the last ones
    let mut journal = Journal::open(&journal.path).unwrap();
    plan(&line, &Bad::default(), &mut journal, &[]);
    assert!(journal.files.iter().all(|f| matches!(f.state, State::Deleted(_))));
}

#[test]
fn child_that_deletes() {
    let Some(folder) = std::env::var_os("MARGIB_ERASED") else { return };
    let place = std::mem::ManuallyDrop::new(Place(folder.into()));
    let gone = place.0.join("gone");
    let mut phone = Arc::into_inner(Fake::new(1, small_set(200))).unwrap();
    phone.files.lock().unwrap().retain(|path, _| !gone.join(path.replace('/', "|")).exists());
    phone.gone = Some(gone);
    let line = Line::new(Arc::new(Phoned(Arc::new(phone))), PATIENCE);
    let mut journal = journal::all(&place.0.join("journal")).pop().unwrap();
    // After every start the copies are read again
    let (_, checked) = Work::default().run(&line, &Bad::default(), &mut journal, &nothing);
    let agreed = plan(&line, &Bad::default(), &mut journal, &checked).ready;
    delete(&line, &Bad::default(), &mut journal, &checked, &agreed);
}

#[test]
fn killed_two_hundred_times() {
    if std::env::var_os("MARGIB_KILLED").is_some() {
        return;
    }
    let place = Place::new("killed");
    let dice = Dice(AtomicU64::new(11));
    let (mut killed, mut rounds) = (0, 0);
    while killed < 200 {
        rounds += 1;
        let folder = place.0.join(rounds.to_string());
        fs::create_dir_all(&folder).unwrap();
        for attempt in 0.. {
            let program = std::env::current_exe().unwrap();
            let mut child = std::process::Command::new(program)
                .args(["--exact", "child_of_the_killing_test", "--nocapture"])
                .env("MARGIB_KILLED", &folder)
                .stdout(std::process::Stdio::null())
                .spawn()
                .unwrap();
            let end = Instant::now() + Duration::from_millis(5 + dice.below(150 + 15 * attempt));
            let done = loop {
                if let Some(status) = child.try_wait().unwrap() {
                    assert!(status.success());
                    break true;
                }
                if Instant::now() >= end {
                    child.kill().unwrap();
                    child.wait().unwrap();
                    break false;
                }
                thread::sleep(Duration::from_millis(1));
            };
            if done {
                break;
            }
            killed += 1;
        }
        let journal = journal::all(&folder.join("journal")).pop().unwrap();
        assert!(journal.is_finished);
        let phone = Fake::new(1, mixed_set());
        assert_eq!(verify(&phone, &journal), 0);
        assert_eq!(count_files(&folder.join("copies")), 37, "nothing twice");
        fs::remove_dir_all(&folder).unwrap();
    }
}

#[test]
fn child_of_the_killing_test() {
    let Some(folder) = std::env::var_os("MARGIB_KILLED") else { return };
    let place = std::mem::ManuallyDrop::new(Place(folder.into()));
    let phone = Fake::new(std::process::id().into(), mixed_set());
    phone.set(Troubles { cable: 30, ..Default::default() });
    let line = Line::new(Arc::new(Phoned(phone.clone())), PATIENCE);
    let mut journal = journal::all(&place.0.join("journal")).pop().unwrap_or_else(|| start(&place, &phone));
    assert!(matches!(Work::default().run(&line, &Bad::default(), &mut journal, &nothing).0, End::Done));
}

#[test]
fn fifty_thousand_files_are_counted_at_once() {
    let items: Vec<Item> =
        (0..50_000).map(|i| Item { path: format!("Phone/DCIM/Camera/IMG_{i:05}.{}", ["jpg", "mov", "heic"][i % 3]), size: 6 << 20, modified: JULY - 5000 * i as i64 }).collect();
    let units = phone::choice::Units::of(&items);
    let start = Instant::now();
    let chosen = units.chosen(phone::choice::Kinds::Photos, phone::choice::Dates { from: JULY - 100_000_000, to: JULY }, |_| true);
    assert!(chosen.len() > 10_000);
    assert!(start.elapsed() < Duration::from_millis(50), "{:?}", start.elapsed());
}
