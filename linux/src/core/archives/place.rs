//! An archive as a folder of a panel. The list is read once; the files stay packed until somebody looks at them or
//! copies them out. An archive in another place, for example in an archive, is copied to the computer first.

use super::change::{self, ONLY_READ, Plan};
use super::reader::{Content, Failure, Frame, Reader};
use super::{Archive, Entry, Keys, Kind, Passwords, damaged, pack};
use crate::disks::Space;
use crate::files::{self, Mark};
use crate::folder::{Folder, Info};
use crate::history::Step;
use crate::log::{self, Area, Noted};
use crate::names::display_name;
use crate::place::{self, Likeness, Place, Wish};
use crate::text::{t, tf};
use crate::theme::Kind as FileKind;
use crate::transfer::{Ask, Source};
use crate::{Cancel, Error, Result, fail};
use gtk::glib;
use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::fs::File;
use std::io::{Cursor, Read};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::Relaxed};
use std::sync::{Arc, LazyLock, Mutex, OnceLock, PoisonError};

const START: &str = "archive:";
/// Archives in archives
const DEEPEST: usize = 4;
/// More is not read for a look that nobody asked for
const QUICK: u64 = 64 << 20;
/// So much of a file shows whether a password fits
const PROBE: usize = 16 << 20;

type Asker = Box<dyn Fn(&str, bool) -> Option<String> + Send + Sync>;

static ASKER: OnceLock<Asker> = OnceLock::new();
static PASSWORDS: LazyLock<Passwords> = LazyLock::new(Passwords::default);
static PLACES: Mutex<Vec<Arc<ArchivePlace>>> = Mutex::new(Vec::new());

/// How the user is asked for a password, from any thread but the main one. See [`super::AskPassword`].
pub fn set_asker(ask: impl Fn(&str, bool) -> Option<String> + Send + Sync + 'static) {
    let _ = ASKER.set(Box::new(ask));
}

fn ask_password(name: &str, was_wrong: bool) -> Option<String> {
    ASKER.get()?(name, was_wrong)
}

/// The path for a panel that leads into the archive at a path, which may lie in a place itself.
pub fn path_into(archive: &Path) -> PathBuf {
    format!("{START}{}", glib::Uri::escape_bytes(archive.as_os_str().as_bytes(), None)).into()
}

/// The archive that a path leads into.
fn outer(key: &str) -> Option<PathBuf> {
    let bytes = glib::Uri::unescape_bytes(key.strip_prefix(START)?, None).ok()?;
    Some(std::ffi::OsString::from_vec(bytes.to_vec()).into()).filter(|p: &PathBuf| !p.as_os_str().is_empty())
}

fn depth(path: &Path) -> usize {
    let above = path.components().next().and_then(|c| outer(c.as_os_str().to_str()?));
    above.map_or(0, |a| 1 + depth(&a))
}

/// Makes a place from its key alone, also for tabs of an earlier time. The disk is not asked yet.
pub fn from_key(key: &str) -> Option<Arc<dyn Place>> {
    let path = outer(key).filter(|p| depth(p) < DEEPEST)?;
    let place = Arc::new(ArchivePlace {
        key: key.into(),
        path,
        copy: Mutex::default(),
        open: Mutex::default(),
        is_old: AtomicBool::default(),
        language: Mutex::default(),
        refusal: Mutex::new(Some(ONLY_READ)),
        change: Mutex::default(),
    });
    PLACES.lock().unwrap().push(place.clone());
    Some(place)
}

/// The archive that a path of a panel leads into.
pub fn of(path: &Path) -> Option<Arc<ArchivePlace>> {
    let key = path.components().next()?.as_os_str().to_str().filter(|k| k.starts_with(START))?;
    place::of(path)?;
    PLACES.lock().unwrap().iter().find(|p| p.key == key).cloned()
}

/// Lists and passwords stay in memory only as long as a tab shows them. Gives back the keys of those that went away.
pub fn forget_unused(shown: &[PathBuf]) -> Vec<String> {
    let places = PLACES.lock().unwrap().clone();
    let (used, unused): (Vec<_>, Vec<_>) = places.into_iter().partition(|place| shown.iter().any(|p| keys_of(p).any(|k| k == place.key)));
    if used.is_empty() {
        PASSWORDS.0.lock().unwrap_or_else(PoisonError::into_inner).clear();
    }
    unused.into_iter().filter(|p| p.close()).map(|p| p.key.clone()).collect()
}

/// Whether the path is the beginning of an archive.
pub fn is_top(path: &Path) -> bool {
    path.parent().is_some_and(|p| p.as_os_str().is_empty()) && path.as_os_str().as_bytes().starts_with(START.as_bytes())
}

/// The file on a disk in which a path of a panel lies, or the path itself.
pub fn on_disk(path: &Path) -> PathBuf {
    let above = path.components().next().and_then(|c| outer(c.as_os_str().to_str()?));
    above.map_or_else(|| path.into(), |a| on_disk(&a))
}

/// The key of a path and those of all archives around it.
fn keys_of(path: &Path) -> impl Iterator<Item = String> {
    let key = |path: &Path| path.components().next().and_then(|c| c.as_os_str().to_str()).filter(|k| k.starts_with(START)).map(str::to_string);
    std::iter::successors(key(path), move |k| key(&outer(k)?))
}

/// A path as people write it, "/home/alex/photos.zip/2024", for a path of a panel.
pub fn plain_path(path: &Path) -> Option<PathBuf> {
    let mut rest = path.components();
    let above = outer(rest.next()?.as_os_str().to_str()?)?;
    let above = plain_path(&above).unwrap_or(above);
    // Joining nothing would add a slash
    Some(above.components().chain(rest).collect())
}

/// The other way round. Asks the disk where the archive ends.
pub fn from_plain_path(path: &Path) -> Option<PathBuf> {
    let file = path.ancestors().find(|p| p.symlink_metadata().is_ok()).filter(|p| p.is_file() && super::is_archive(p))?;
    let mut way = path_into(file);
    for part in path.strip_prefix(file).ok()?.components() {
        way.push(part);
        if super::is_archive_name(part.as_os_str()) {
            way = path_into(&way);
        }
    }
    Some(way)
}

/// What the badge and its menu say.
#[derive(Clone)]
pub struct About {
    pub format: String,
    pub files: usize,
    pub folders: usize,
    /// Of the archive itself
    pub packed: i64,
    pub unpacked: i64,
    pub is_encrypted: bool,
    /// Names in an old code page, which can be read in another way
    pub has_old_names: bool,
    /// The only folder at the top
    pub single_folder: Option<String>,
    /// Sums of all files, which tell whether they are whole
    pub has_sums: bool,
    pub language: Option<&'static str>,
}

/// Changes of one action. The paths are those of a panel.
#[derive(Default)]
pub struct Changes {
    /// With everything below
    pub remove: Vec<PathBuf>,
    pub rename: Vec<(PathBuf, PathBuf)>,
    pub folders: Vec<PathBuf>,
    /// Files and folders of a disk. Without a question files of the same names are replaced.
    pub add: Vec<Source>,
    /// The archive has to be the one of [`ArchivePlace::version`] still
    pub version: Option<Version>,
}

/// Tells one state of an archive from another.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Version(Mark);

/// What has become of a change.
pub struct Changed {
    /// Undoes it
    pub step: Step,
    /// Files that could not be read, with the reasons
    pub skipped: Vec<String>,
    /// Those of `Changes::add` that are in the archive with everything in them
    pub whole: Vec<PathBuf>,
}

/// An archive of another place as a file of this computer. It goes with the last one who uses it.
struct Copied(PathBuf);

impl Drop for Copied {
    fn drop(&mut self) {
        let folder = self.0.parent().map(Path::to_path_buf);
        // A large file takes the disk a while
        let _ = std::thread::Builder::new().spawn(move || folder.map(std::fs::remove_dir_all));
    }
}

struct Opened {
    archive: Archive,
    /// The file that is read, when it is only a copy
    _copy: Option<Arc<Copied>>,
    /// Numbers of the entries by their folder and name, so that a folder is one piece of it
    order: Vec<u32>,
    about: About,
    /// Of the archive when it was read
    stamp: Mark,
    /// A password that has opened a file of it
    proven: Mutex<Option<String>>,
}

pub struct ArchivePlace {
    key: String,
    /// Where the archive is, maybe in another place
    pub path: PathBuf,
    /// Of an archive in another place: a file of this computer
    copy: Mutex<Option<Arc<Copied>>>,
    open: Mutex<Option<Arc<Opened>>>,
    /// The next reading asks the disk again
    is_old: AtomicBool,
    language: Mutex<Option<&'static str>>,
    /// Why nothing can be changed in it, as far as is known
    refusal: Mutex<Option<&'static str>>,
    /// One change after another
    change: Mutex<()>,
}

/// Something that cannot be read, and why.
struct Closed(String);

impl Read for Closed {
    fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> {
        Err(std::io::Error::other(self.0.clone()))
    }
}

fn split(path: &str) -> (&str, &str) {
    path.rsplit_once('/').unwrap_or(("", path))
}

fn stamp(path: &Path) -> Result<Mark> {
    Ok(files::mark(&path.metadata()?))
}

fn info(entry: &Entry) -> Info {
    let mode = match entry.kind {
        Kind::Folder => 0o040755,
        Kind::Link => 0o120777,
        Kind::File | Kind::Copy => 0o100000 | if entry.mode & 0o777 == 0 { 0o644 } else { u32::from(entry.mode) & 0o777 },
        Kind::Special => 0,
    };
    let size = if entry.kind == Kind::Link { entry.target.len() as i64 } else { entry.size.map_or(-1, |s| s.min(i64::MAX as u64) as i64) };
    Info { mode, size, modified: entry.time.unwrap_or(0), is_link: entry.kind == Kind::Link }
}

impl Opened {
    fn new(archive: Archive, copy: Option<Arc<Copied>>, stamp: Mark, language: Option<&'static str>) -> Opened {
        let mut order: Vec<u32> = (0..archive.entries.len() as u32).collect();
        // Of the same names the first in the archive stays the first
        order.sort_by(|a, b| split(&archive.entries[*a as usize].path).cmp(&split(&archive.entries[*b as usize].path)));
        let folders = archive.entries.iter().filter(|e| e.is_folder()).count();
        let about = About {
            format: archive.format_name(),
            files: archive.entries.len() - folders,
            folders,
            packed: archive.parts.iter().filter_map(|p| p.metadata().ok()).map(|m| m.len() as i64).sum(),
            unpacked: archive.entries.iter().filter_map(|e| e.size).fold(0u64, u64::saturating_add).min(i64::MAX as u64) as i64,
            is_encrypted: archive.is_encrypted(),
            has_old_names: archive.has_old_names(),
            // Names that lead out of the folder are told about only with everything
            single_folder: archive.single_folder().filter(|_| archive.unsafe_names.is_empty()).map(str::to_string),
            has_sums: archive.entries.iter().all(|e| e.kind != Kind::File || e.crc.is_some()),
            language,
        };
        Opened { archive, _copy: copy, order, about, stamp, proven: Mutex::default() }
    }

    fn entry(&self, n: u32) -> &Entry {
        &self.archive.entries[n as usize]
    }

    /// The entries of one folder, sorted by name.
    fn inside(&self, folder: &str) -> &[u32] {
        let first = self.order.partition_point(|n| split(&self.entry(*n).path).0 < folder);
        let count = self.order[first..].partition_point(|n| split(&self.entry(*n).path).0 == folder);
        &self.order[first..first + count]
    }

    /// All entries with this path; the last one is what unpacking would leave.
    fn at(&self, path: &str) -> &[u32] {
        let (folder, name) = split(path);
        let list = self.inside(folder);
        let first = list.partition_point(|n| self.entry(*n).name() < name);
        let count = list[first..].partition_point(|n| self.entry(*n).name() == name);
        &list[first..first + count]
    }

    /// Bytes that have to be unpacked before this file and with it.
    fn way_to(&self, entry: &Entry) -> u64 {
        let is_solid = matches!(self.archive.format.as_str(), "7z" | "rar" | "rar5") || self.archive.filter != "none";
        let before = |e: &&Entry| if is_solid { e.number <= entry.number } else { e.number == entry.number };
        self.archive.entries.iter().filter(|e| e.kind == Kind::File).filter(before).fold(0, |all: u64, e| all.saturating_add(e.size.unwrap_or(QUICK + 1)))
    }

    /// Gives out files in the order of the archive. Those that cannot be read come first, each with its reason.
    fn contents(&self, wanted: Vec<(u32, &Entry)>, cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()> {
        let mut files: HashMap<u32, Vec<(u32, &Entry)>> = HashMap::new();
        for (n, entry) in wanted {
            match (entry.kind, entry.source.or(entry.number)) {
                (Kind::Link, _) => each(n, &mut Cursor::new(entry.target.as_bytes()))?,
                (Kind::File, Some(number)) => files.entry(number).or_default().push((n, entry)),
                (Kind::Copy, Some(number)) if entry.source.is_some() => files.entry(number).or_default().push((n, entry)),
                _ => each(n, &mut Closed(t("This is not an ordinary file.").into()))?,
            }
        }
        // A file with several names is read once for each of them
        while !files.is_empty() {
            let mut turn: Vec<(u32, u32, &Entry)> = files.iter_mut().filter_map(|(number, list)| list.pop().map(|(n, entry)| (*number, n, entry))).collect();
            files.retain(|_, list| !list.is_empty());
            turn.sort_unstable_by_key(|f| f.0);
            self.one_way(turn.into(), cancel, each)?;
        }
        Ok(())
    }

    /// Finds the password for a file before anything is given out.
    fn prove(&self, keys: &mut Keys, number: u32, entry: &Entry, cancel: &Cancel) -> Result<()> {
        if let Some(known) = self.proven.lock().unwrap().clone() {
            keys.current = Some(known);
            return Ok(());
        }
        keys.next(&entry.path)?;
        loop {
            match self.archive.read_one(number, PROBE, keys.current.as_deref(), cancel) {
                Err(Failure::NeedsPassword | Failure::WrongPassword) => keys.next(&entry.path)?,
                Err(Failure::Other(Error::Cancelled)) => return Err(Error::Cancelled),
                // It may be damaged, which is told when its turn comes
                Err(_) => return Ok(()),
                Ok(_) => {
                    keys.worked();
                    self.proven.lock().unwrap().clone_from(&keys.current);
                    return Ok(());
                }
            }
        }
    }

    fn one_way(&self, mut files: VecDeque<(u32, u32, &Entry)>, cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()> {
        let mut keys = Keys::new(&PASSWORDS, &ask_password);
        if let Some((number, _, entry)) = files.iter().find(|f| f.2.is_encrypted) {
            self.prove(&mut keys, *number, entry, cancel)?;
        }
        // Why the rest cannot be read
        let mut why = damaged().to_string();
        let mut failed_at = None;
        // Every turn begins with a file that needs another password
        'again: while !files.is_empty() {
            let numbers: Vec<u32> = files.iter().map(|f| f.0).collect();
            let mut reader = Reader::start("read", &self.archive.parts, keys.current.as_deref(), Some(&numbers), cancel)?;
            loop {
                let number = match reader.next() {
                    Ok(Frame::Entry(header)) if header.kind == 0 => header.number,
                    Ok(Frame::Done(_)) => break 'again,
                    Ok(_) => continue,
                    Err(Failure::Other(Error::Text(words))) => {
                        why = words;
                        break 'again;
                    }
                    Err(Failure::Other(e)) => return Err(e),
                    Err(_) => {
                        keys.next(&self.archive.name())?;
                        continue 'again;
                    }
                };
                let Some((_, n, entry)) = files.front().copied().filter(|f| f.0 == number) else { return Err(damaged()) };
                match Content::open(&mut reader) {
                    Ok(mut content) => {
                        each(n, &mut content)?;
                        files.pop_front();
                        match content.skip() {
                            Err(Failure::Other(Error::Cancelled)) => return Err(Error::Cancelled),
                            Err(_) => break 'again,
                            Ok(()) => {}
                        }
                    }
                    Err(Failure::Other(Error::Text(words))) => {
                        files.pop_front();
                        each(n, &mut Closed(words))?;
                    }
                    Err(Failure::Other(e)) => return Err(e),
                    // It has a password of its own
                    Err(_) => {
                        if failed_at.replace(number) != Some(number) {
                            keys.renew();
                        }
                        keys.next(&entry.path)?;
                        continue 'again;
                    }
                }
            }
        }
        // What is there stays, and nothing is passed over in silence
        files.into_iter().try_for_each(|(_, n, _)| each(n, &mut Closed(why.clone())))
    }
}

impl ArchivePlace {
    /// The path in the archive, as its entries have it.
    fn inside<'a>(&self, path: &'a Path) -> std::borrow::Cow<'a, str> {
        path.strip_prefix(&self.key).unwrap_or(path).to_string_lossy()
    }

    /// A copy of the archive as a file of this computer, when it lies in another place.
    fn copied(&self, cancel: &Cancel) -> Result<Option<Arc<Copied>>> {
        let Some(place) = place::of(&self.path) else { return Ok(None) };
        let mut copy = self.copy.lock().unwrap();
        if let Some(there) = copy.as_ref().filter(|c| c.0.exists()) {
            return Ok(Some(there.clone()));
        }
        static NUMBER: AtomicU32 = AtomicU32::new(0);
        let folder = place::cache_folder(&format!("inside-{}", NUMBER.fetch_add(1, Relaxed)))?;
        let to = Copied(folder.join(self.path.file_name().unwrap_or(OsStr::new("archive"))));
        let list = place.everything(std::slice::from_ref(&self.path), cancel)?;
        let Some(n) = list.items.iter().position(|i| !i.is_parent && !i.is_folder && list.path_of(i) == self.path) else { return Err(rustix::io::Errno::NOENT.into()) };
        place.contents(&list, &[n as u32], cancel, &mut |_, from| {
            std::io::copy(from, &mut File::create(&to.0)?)?;
            Ok(())
        })?;
        cancel.check()?;
        Ok(Some(copy.insert(Arc::new(to)).clone()))
    }

    /// The list, read again when the archive has changed.
    fn opened(&self, cancel: &Cancel) -> Result<Arc<Opened>> {
        let copy = self.copied(cancel)?;
        let file = copy.as_ref().map_or(&self.path, |c| &c.0);
        let mut open = self.open.lock().unwrap();
        let now = stamp(file)?;
        let is_old = self.is_old.swap(false, Relaxed);
        if let Some(known) = open.as_ref().filter(|o| o.stamp == now && !is_old) {
            return Ok(known.clone());
        }
        *open = None;
        let mut archive = Archive::open(file, &PASSWORDS, &ask_password, cancel).noted(Area::Archive, &self.path)?;
        let language = *self.language.lock().unwrap();
        if let Some(language) = language {
            archive.read_names_as(language);
        }
        // One in another place is only a copy
        *self.refusal.lock().unwrap() = if copy.is_none() { change::refusal(&archive) } else { Some(ONLY_READ) };
        Ok(open.insert(Arc::new(Opened::new(archive, copy, now, language))).clone())
    }

    pub fn version(&self, cancel: &Cancel) -> Result<Version> {
        Ok(Version(self.opened(cancel)?.stamp))
    }

    /// Changes files in the archive. All of it is done or nothing.
    pub fn change(&self, changes: &Changes, ask: Option<&Ask>, cancel: &Cancel) -> Result<Changed> {
        let _doing = log::doing(Area::Archive);
        let _one = self.change.lock().unwrap_or_else(PoisonError::into_inner);
        let real = self.path.canonicalize()?;
        let old = File::open(&real)?;
        let open = self.opened(cancel)?;
        if let Some(why) = *self.refusal.lock().unwrap() {
            return fail(why);
        }
        if open.stamp != files::mark(&old.metadata()?) || changes.version.is_some_and(|v| v.0 != open.stamp) {
            return fail("Another program has changed this file in the meantime, so nothing was written.");
        }
        let inside = |path: &Path| self.inside(path).into_owned();
        let mut skipped = Vec::new();
        let mut sources = Vec::with_capacity(changes.add.len());
        let mut plan = Plan {
            remove: changes.remove.iter().map(|p| inside(p)).collect(),
            rename: changes.rename.iter().map(|(from, to)| (inside(from), inside(to))).collect(),
            folders: changes.folders.iter().map(|p| inside(p)).collect(),
            add: Vec::new(),
        };
        for source in &changes.add {
            let before = skipped.len();
            let mut items = pack::list_as(&source.from, &inside(&source.to), &mut skipped, cancel)?;
            sources.push((&source.from, items.len(), skipped.len() == before));
            plan.add.append(&mut items);
        }
        if let Some(ask) = ask {
            change::settle(&open.archive, Path::new(&self.key), &mut plan.add, ask)?;
        }
        if !changes.add.is_empty() && plan.add.is_empty() {
            return Err(if skipped.is_empty() { Error::Cancelled } else { Error::Text(skipped.join("\n")) });
        }
        // New files are locked with the same password as the others
        let locked = open.archive.entries.iter().find(|e| e.is_encrypted).filter(|_| plan.add.iter().any(|i| !i.is_folder()));
        let mut password = None;
        if let Some((entry, number)) = locked.and_then(|e| Some((e, e.number?))) {
            let mut keys = Keys::new(&PASSWORDS, &ask_password);
            open.prove(&mut keys, number, entry, cancel)?;
            password = Some(open.proven.lock().unwrap().clone().ok_or_else(damaged)?);
        }
        skipped.append(&mut change::change(&open.archive, &real, &old, &mut plan, password, cancel)?);
        self.is_old.store(true, Relaxed);
        let is_whole = |(path, count, is_read): &(&PathBuf, usize, bool)| *is_read && plan.add.iter().filter(|i| i.path.starts_with(path)).count() == *count;
        let whole = sources.into_iter().filter(is_whole).map(|s| s.0.clone()).collect();
        Ok(Changed { step: Step::swapped(&real, old)?, skipped, whole })
    }

    /// Writes new contents of one file, which keeps its rights.
    pub fn save(&self, path: &Path, bytes: &[u8], cancel: &Cancel) -> Result<Changed> {
        static NUMBER: AtomicU32 = AtomicU32::new(0);
        let open = self.opened(cancel)?;
        let mode = open.at(&self.inside(path)).last().map_or(0o644, |n| info(open.entry(*n)).mode & 0o777);
        let folder = place::cache_folder(&format!("saved-{}", NUMBER.fetch_add(1, Relaxed)))?;
        let write = || {
            let from = folder.join("file");
            std::fs::write(&from, bytes)?;
            // Without the right to read it could not be packed
            files::set_rights(&File::open(&from)?, mode | 0o400)?;
            self.change(&Changes { add: vec![Source { from, to: path.into() }], ..Changes::default() }, None, cancel)
        };
        let done = write();
        let _ = std::fs::remove_dir_all(&folder);
        done
    }

    /// The list that is there already. Asks no disk.
    fn known(&self) -> Option<Arc<Opened>> {
        // While it is being read nothing is known
        self.open.try_lock().ok()?.clone()
    }

    pub fn about(&self) -> Option<About> {
        Some(self.known()?.about.clone())
    }

    /// Reads the list, when it is not there yet.
    pub fn open(&self, cancel: &Cancel) -> Result<About> {
        Ok(self.opened(cancel)?.about.clone())
    }

    /// Whether there was anything to forget. Never waits for a list that is being read.
    fn close(&self) -> bool {
        self.is_old.store(true, Relaxed);
        // Whoever reads it at this moment keeps it until the end
        drop(self.copy.try_lock().ok().and_then(|mut c| c.take()));
        if self.path.is_absolute() {
            let path = self.path.clone();
            std::thread::spawn(move || path.canonicalize().map(|path| crate::history::forget_versions(&path)));
        }
        self.open.try_lock().is_ok_and(|mut open| open.take().is_some())
    }

    /// Reads names that are not Unicode as those of another language.
    pub fn read_names_as(&self, language: &'static str) {
        *self.language.lock().unwrap() = Some(language);
        self.is_old.store(true, Relaxed);
    }

    /// Whether so much comes out of so little that the user should be asked first.
    pub fn is_suspicious(&self, paths: &[PathBuf], cancel: &Cancel) -> bool {
        let Ok(open) = self.opened(cancel) else { return false };
        let paths: Vec<_> = paths.iter().map(|p| self.inside(p)).collect();
        let is_all = paths.iter().any(|p| p.is_empty());
        let paths: Vec<&str> = if is_all { Vec::new() } else { paths.iter().map(|p| &**p).collect() };
        open.archive.is_suspicious(&open.archive.below(&paths))
    }

    /// Reads everything and compares the sums. Gives back what is damaged.
    pub fn test(&self, cancel: &Cancel) -> Result<Vec<String>> {
        self.opened(cancel)?.archive.test(&ask_password, cancel)
    }

    fn fill(&self, folder: &mut Folder, hidden: bool, cancel: &Cancel) -> Result<()> {
        let open = self.opened(cancel)?;
        let at = folder.path.clone();
        let inside = self.inside(&at);
        if !inside.is_empty() && !open.at(&inside).last().is_some_and(|n| open.entry(*n).is_folder()) {
            return Err(rustix::io::Errno::NOENT.into());
        }
        // Everything is known, so folders have their sizes at once
        let start = if inside.is_empty() { String::new() } else { format!("{inside}/") };
        let mut sizes: HashMap<&str, i64> = HashMap::new();
        for entry in open.archive.entries.iter().filter(|e| !e.is_folder()) {
            if let Some((name, _)) = entry.path.strip_prefix(&start).and_then(|rest| rest.split_once('/')) {
                *sizes.entry(name).or_default() += entry.size.unwrap_or(0) as i64;
            }
        }
        let list = open.inside(&inside);
        for (n, entry) in list.iter().map(|n| open.entry(*n)).enumerate() {
            let is_doubled = list.get(n + 1).is_some_and(|next| open.entry(*next).name() == entry.name());
            if is_doubled || !hidden && entry.name().starts_with('.') {
                continue;
            }
            folder.add(&at, entry.name().as_ref(), &info(entry));
            if entry.is_folder()
                && let Some(item) = folder.items.last()
            {
                item.set_size(sizes.get(entry.name()).copied().unwrap_or(0));
            }
        }
        Ok(())
    }
}

impl Place for ArchivePlace {
    fn key(&self) -> &str {
        &self.key
    }

    fn name(&self) -> String {
        display_name(&self.path)
    }

    fn above(&self, path: &Path) -> Option<PathBuf> {
        if self.inside(path).is_empty() { crate::names::folder_above(&self.path) } else { path.parent().map(Path::to_path_buf) }
    }

    fn read(&self, path: &Path, hidden: bool, cancel: &Cancel, _done: &dyn Fn(usize)) -> Folder {
        let mut folder = Folder::in_place(path, true);
        if let Err(e) = self.fill(&mut folder, hidden, cancel) {
            folder.error = Some(e.to_string());
        }
        folder
    }

    fn read_flat(&self, path: &Path, hidden: bool, cancel: &Cancel) -> Option<Folder> {
        let mut list = self.everything(&[path.to_path_buf()], cancel).ok()?;
        list.path = path.to_path_buf();
        list.items.retain(|i| i.is_parent || !i.is_folder && (hidden || !i.is_hidden));
        Some(list)
    }

    fn everything(&self, paths: &[PathBuf], cancel: &Cancel) -> Result<Folder> {
        let open = self.opened(cancel)?;
        let paths: Vec<_> = paths.iter().map(|p| self.inside(p)).collect();
        let is_all = paths.iter().any(|p| p.is_empty());
        let paths: Vec<&str> = if is_all { Vec::new() } else { paths.iter().map(|p| &**p).collect() };
        let top = Path::new(&self.key);
        let mut list = Folder::new_list(top);
        for entry in open.archive.below(&paths) {
            let (folder, name) = split(&entry.path);
            let folder = if folder.is_empty() { top.to_path_buf() } else { top.join(folder) };
            list.add(&folder, name.as_ref(), &info(entry));
        }
        if is_all {
            // They are refused by name when the files are written
            open.archive.unsafe_names.iter().for_each(|name| list.add(top, name.as_ref(), &Info::default()));
        }
        Ok(list)
    }

    fn contents(&self, folder: &Folder, items: &[u32], cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()> {
        let open = self.opened(cancel)?;
        let is_list = folder.is_list;
        let mut seen: HashMap<PathBuf, usize> = HashMap::new();
        let mut wanted = Vec::with_capacity(items.len());
        for n in items {
            let path = folder.path_of(&folder.items[*n as usize]);
            let same = open.at(&self.inside(&path));
            // A list has all files of one name, a folder only the last one
            let turn = seen.entry(path).or_default();
            let found = if is_list { same.get(*turn).or(same.last()) } else { same.last() };
            *turn += 1;
            match found {
                Some(entry) => wanted.push((*n, open.entry(*entry))),
                None => each(*n, &mut Closed(Error::from(rustix::io::Errno::NOENT).to_string()))?,
            }
        }
        open.contents(wanted, cancel, each)
    }

    fn refuses(&self, wish: Wish) -> Option<&'static str> {
        if wish == Wish::RealPath {
            return Some(t("This works only with files on a disk. Copy them first (F5)."));
        }
        self.refusal.lock().unwrap().map(t)
    }

    fn size(&self, path: &Path, cancel: &Cancel) -> Result<i64> {
        let list = self.everything(&[path.to_path_buf()], cancel)?;
        Ok(list.items.iter().filter(|i| !i.is_folder).map(|i| i.size().max(0)).sum())
    }

    fn space(&self, _: &Path, _: &Cancel) -> Option<Space> {
        None
    }

    /// What is locked, or lies behind much else, waits for a clear wish.
    fn is_quick(&self, path: &Path, _: i64, _: FileKind) -> bool {
        let Some(open) = self.known() else { return false };
        let Some(entry) = open.at(&self.inside(path)).last().map(|n| open.entry(*n)) else { return false };
        (!entry.is_encrypted || open.proven.lock().unwrap().is_some()) && open.way_to(entry) <= QUICK
    }

    fn is_near(&self) -> bool {
        true
    }

    fn note(&self) -> Option<(String, String)> {
        let missing = self.known()?.archive.missing.clone()?;
        Some((tf("Part {0} is missing.", &[&missing]), t("Files that lie in the other parts can be copied.").into()))
    }

    fn mark_of(&self, path: &Path) -> Option<String> {
        let open = self.known()?;
        let entry = open.entry(*open.at(&self.inside(path)).last()?);
        entry.crc.map(|crc| format!("{crc:08x}"))
    }

    fn compare(&self, path: &Path, file: &Path, cancel: &Cancel) -> Result<Likeness> {
        let open = self.opened(cancel)?;
        let entry = open.at(&self.inside(path)).last().map(|n| open.entry(*n));
        let info = file.symlink_metadata()?;
        let Some((size, crc)) = entry.and_then(|e| e.size.zip(e.crc)).filter(|_| info.is_file()) else { return Ok(Likeness::Different) };
        if info.len() != size {
            return Ok(Likeness::Different);
        }
        let mut sum = crc32fast::Hasher::new();
        let (mut from, mut buffer) = (File::open(file)?, vec![0; 1 << 16]);
        loop {
            cancel.check()?;
            match from.read(&mut buffer)? {
                0 => break,
                count => sum.update(&buffer[..count]),
            }
        }
        Ok(if sum.finalize() == crc { Likeness::Same } else { Likeness::Different })
    }

    fn instead(&self, _: &Path) -> Option<PathBuf> {
        let is_gone = self.path.is_absolute() && self.path.symlink_metadata().is_err();
        is_gone.then(|| self.path.parent().map(Path::to_path_buf)).flatten()
    }

    fn forget(&self) {
        self.is_old.store(true, Relaxed);
    }
}

/// Refuses what the panel cannot show as a folder, with words for the user.
pub fn check_depth(path: &Path) -> Result<()> {
    if depth(path) < DEEPEST { Ok(()) } else { fail("This archive lies too deep in others. Copy it out first (F5).") }
}
