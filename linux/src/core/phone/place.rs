//! A phone as a folder in a panel. Everything it reads goes through the only line to the phone.

use super::journal::{self, CHUNK, History};
use super::line::{Line, Link, Rank};
use super::there::stamp_of;
use super::{Away, Entry, Item, Tried, Trouble, scan};
use crate::disks::Space;
use crate::folder::{Folder, Info};
use crate::log::{self, Area};
use crate::place::{Place, Wish};
use crate::text::{t, tf};
use crate::theme::Kind;
use crate::{Cancel, Error, Result};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// The folder at the top with all photos and films
pub const MEDIA: &str = ":media";
/// Larger files are only fetched when someone asks for them
const QUICK: i64 = 30 << 20;
/// A folder that had files and shows nothing is believed after this time
const DOUBT: Duration = Duration::from_secs(60);
/// An empty folder is read once more after this time before it is copied
const AGAIN: Duration = Duration::from_millis(500);
const FOLDER: u32 = 0o040000;
const FILE: u32 = 0o100000;

pub struct PhonePlace {
    key: String,
    name: String,
    line: Arc<Line>,
    /// Phones with one storage show at once what is in it
    only_storage: Mutex<Option<String>>,
    /// All photos and films, with the number of the cable connection in which they were read
    media: Mutex<Option<(u32, Arc<Vec<Item>>)>>,
    /// Folders that had something in them, and since when they show nothing
    full: Mutex<HashMap<String, Option<Instant>>>,
}

/// The beginning of all paths of a phone.
pub fn key_of(address: &str) -> String {
    format!("phone:{}", gtk::glib::Uri::escape_string(address, None, false))
}

pub fn address_of(key: &str) -> Option<String> {
    Some(gtk::glib::Uri::unescape_string(key.strip_prefix("phone:")?, None)?.into())
}

/// What a panel says when the phone does not show its files.
fn why(trouble: Trouble, name: &str) -> String {
    match trouble {
        Trouble::Away(Away::Missing) => tf("Connect the phone “{0}”. This folder then opens by itself.", &[&name]),
        Trouble::Away(Away::Locked) => t("Unlock the phone and allow access to its files.").into(),
        Trouble::Away(Away::Busy) => t("Another program is using the phone").into(),
        Trouble::Away(Away::Frozen) | Trouble::Silent => format!("{}. {}", t("The phone stopped answering"), t("Unplug the cable, wait 5 seconds and plug it in again.")),
        Trouble::Cancelled => String::new(),
        Trouble::File(why) => why,
        Trouble::Target(e) => Error::from(e).to_string(),
    }
}

/// A file of the phone, read piece by piece, so that nothing is broken off and copying gets its turn in between.
struct Pieces<'a> {
    line: &'a Line,
    path: String,
    size: u64,
    at: u64,
    piece: io::Cursor<Vec<u8>>,
    cancel: &'a Cancel,
}

impl Read for Pieces<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let n = self.piece.read(buffer)?;
        if n > 0 || self.at >= self.size {
            return Ok(n);
        }
        let (path, size, at) = (self.path.clone(), self.size, self.at);
        let piece = self.line.look(self.cancel, move |link| link.read(&path, size, at, CHUNK)).map_err(|e| match e {
            Trouble::Cancelled => io::ErrorKind::Interrupted.into(),
            Trouble::Target(e) => e,
            other => io::Error::other(why(other, "")),
        })?;
        // A shorter piece is the last one
        self.at = if piece.len() < CHUNK { self.size } else { at + CHUNK as u64 };
        self.piece = io::Cursor::new(piece);
        self.piece.read(buffer)
    }
}

impl PhonePlace {
    pub fn new(address: &str, name: &str, line: Arc<Line>) -> Self {
        PhonePlace { key: key_of(address), name: name.into(), line, only_storage: Mutex::default(), media: Mutex::default(), full: Mutex::default() }
    }

    /// The path on the phone. Nothing for the folder with all photos and films.
    pub fn inside(&self, path: &Path) -> Option<String> {
        let path = path.strip_prefix(&self.key).ok()?.to_str()?;
        (path != MEDIA).then(|| path.to_string())
    }

    fn cable(&self) -> u32 {
        self.line.phone().cable().unwrap_or(1)
    }

    fn list(&self, path: &str, cancel: &Cancel) -> Tried<Vec<Entry>> {
        let path = path.to_string();
        let key = path.clone();
        let list = self.line.ask(Rank::Look, cancel, move |link| link.folder(&path))?;
        let mut full = self.full.lock().unwrap();
        if !list.is_empty() {
            full.insert(key, None);
        } else if let Some(since) = full.get_mut(&key) {
            // It had files a moment ago. A busy phone shows nothing and no error, so only time tells that it is true.
            if since.get_or_insert_with(Instant::now).elapsed() < DOUBT {
                return Err(Trouble::Away(Away::Busy));
            }
            full.remove(&key);
        }
        Ok(list)
    }

    fn fill(&self, folder: &mut Folder, inside: &str, hidden: bool, cancel: &Cancel) -> Tried<()> {
        let mut list = self.list(inside, cancel)?;
        let mut at = folder.path.clone();
        if inside.is_empty() {
            let only = list.first().filter(|e| list.len() == 1 && e.is_folder && !e.name.eq_ignore_ascii_case("DCIM")).map(|e| e.name.clone());
            if let Some(storage) = &only {
                list = self.list(storage, cancel)?;
                at.push(storage);
            }
            *self.only_storage.lock().unwrap() = only;
            // First by name and by date
            let modified = list.iter().map(|e| e.modified).max().unwrap_or(0);
            folder.add(Path::new(&self.key), OsStr::new(MEDIA), &Info { mode: FOLDER, modified, ..Default::default() });
        }
        for entry in list.iter().filter(|e| hidden || !e.name.starts_with('.')) {
            let mode = if entry.is_folder { FOLDER } else { FILE };
            folder.add(&at, OsStr::new(&entry.name), &Info { mode, size: entry.size as i64, modified: entry.modified, is_link: false });
        }
        Ok(())
    }

    /// All photos and films. They are read once for each connection of the cable.
    pub fn media(&self, cancel: &Cancel, done: &dyn Fn(usize)) -> Tried<Arc<Vec<Item>>> {
        let cable = self.cable();
        if let Some((_, items)) = self.media.lock().unwrap().as_ref().filter(|m| m.0 == cable && cable > 0) {
            return Ok(items.clone());
        }
        let mut all = Vec::new();
        scan::read(&self.line, self.line.phone().cable().is_some(), cancel, &mut |items| {
            all.extend(items);
            done(all.len());
        })?;
        let all = Arc::new(all);
        // No photos at all may be true only for a while
        *self.media.lock().unwrap() = (!all.is_empty()).then(|| (cable, all.clone()));
        Ok(all)
    }

    fn fill_media(&self, folder: &mut Folder, cancel: &Cancel, done: &dyn Fn(usize)) -> Tried<()> {
        let items = self.media(cancel, done)?;
        let journals = journal::all(&journal::folder());
        let history = History::of(&journals, &self.address());
        let top = PathBuf::from(&self.key);
        for item in items.iter() {
            folder.add(&top.join(item.folder()), OsStr::new(item.name()), &Info { mode: FILE, size: item.size as i64, modified: item.modified, is_link: false });
            // A copy that was deleted, or whose disk is not here, is none
            if history.copies(item).iter().any(|k| stamp_of(&k.path).is_some_and(|s| s.0 == k.length)) {
                folder.mark_last_copied();
            }
        }
        Ok(())
    }

    pub fn address(&self) -> String {
        address_of(&self.key).unwrap_or_default()
    }

    /// Files of the chosen rows and of the folders among them, and these folders with all inside.
    pub fn collect(&self, paths: &[PathBuf], cancel: &Cancel) -> Tried<(Vec<Item>, Vec<String>)> {
        let wanted: HashSet<&PathBuf> = paths.iter().collect();
        let (mut items, mut inner) = (Vec::new(), Vec::new());
        let mut folders: Vec<&Path> = paths.iter().filter_map(|p| p.parent()).collect();
        folders.sort();
        folders.dedup();
        for folder in folders {
            let Some(inside) = self.inside(folder) else { continue };
            for entry in self.list(&inside, cancel)?.into_iter().filter(|e| wanted.contains(&folder.join(&e.name))) {
                let path = join(&inside, &entry.name);
                if !entry.is_folder {
                    items.push(Item { path, size: entry.size, modified: entry.modified });
                    continue;
                }
                let mut waiting = vec![path];
                while let Some(at) = waiting.pop() {
                    let mut list = self.list(&at, cancel)?;
                    if list.is_empty() {
                        // A folder that only seems empty would be missing in the copy without a word
                        std::thread::sleep(AGAIN);
                        list = self.list(&at, cancel)?;
                    }
                    inner.push(at.clone());
                    // The camera leaves empty hidden files behind while it makes a film
                    for entry in list.into_iter().filter(|e| e.size > 0 || !e.name.starts_with(".temp-")) {
                        let path = join(&at, &entry.name);
                        if entry.is_folder { waiting.push(path) } else { items.push(Item { path, size: entry.size, modified: entry.modified }) }
                    }
                }
            }
        }
        Ok((items, inner))
    }

    /// Files were deleted, so the list has to be read anew.
    pub fn forget_media(&self) {
        *self.media.lock().unwrap() = None;
        self.full.lock().unwrap().clear();
    }

    pub fn why(&self, trouble: Trouble) -> String {
        why(trouble, &self.name)
    }
}

fn join(folder: &str, name: &str) -> String {
    if folder.is_empty() { name.into() } else { format!("{folder}/{name}") }
}

impl Place for PhonePlace {
    fn key(&self) -> &str {
        &self.key
    }

    fn name(&self) -> String {
        self.name.clone()
    }

    fn above(&self, path: &Path) -> Option<PathBuf> {
        let up = path.parent().filter(|p| !p.as_os_str().is_empty())?;
        let is_only = self.only_storage.lock().unwrap().as_ref().is_some_and(|s| up == Path::new(&self.key).join(s));
        Some(if is_only { self.key.clone().into() } else { up.into() })
    }

    fn title<'a>(&self, name: &'a OsStr) -> Cow<'a, str> {
        if name == MEDIA { t("All photos and videos").into() } else { name.to_string_lossy() }
    }

    fn read(&self, path: &Path, hidden: bool, cancel: &Cancel, done: &dyn Fn(usize)) -> Folder {
        let inside = self.inside(path);
        let mut folder = Folder::in_place(path, self.above(path).is_some());
        let result = match &inside {
            Some(inside) => self.fill(&mut folder, inside, hidden, cancel),
            None => self.fill_media(&mut folder, cancel, done),
        };
        if let Err(trouble) = result {
            folder.asks_again = matches!(trouble, Trouble::Away(Away::Locked | Away::Busy));
            let is_known = matches!(trouble, Trouble::Cancelled | Trouble::Away(Away::Missing | Away::Locked | Away::Busy));
            let why = self.why(trouble);
            if !is_known {
                log::error(Area::Phone, "app", &[("path", &crate::names::readable(path)), ("msg", &why)]);
            }
            folder.error = Some(why);
        }
        folder
    }

    fn contents(&self, folder: &Folder, items: &[u32], cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()> {
        for n in items {
            let item = &folder.items[*n as usize];
            let Some(path) = self.inside(&folder.path_of(item)) else { continue };
            each(*n, &mut Pieces { line: &self.line, path, size: item.size().max(0) as u64, at: 0, piece: Default::default(), cancel })?;
        }
        Ok(())
    }

    fn refuses(&self, wish: Wish) -> Option<&'static str> {
        Some(match wish {
            Wish::Write | Wish::Rename | Wish::NewFolder => t("Files on the phone cannot be changed from here. Copy them to the computer first."),
            Wish::Move if self.line.phone().may_delete() => return None,
            Wish::Move if super::DELETES => super::erase::Refusal::Route.text(),
            Wish::Move | Wish::Delete => t("Files on the phone cannot be deleted from here."),
            Wish::RealPath => t("This works only with files on the computer. Copy them from the phone first (F5)."),
        })
    }

    fn size(&self, path: &Path, cancel: &Cancel) -> Result<i64> {
        let items = if self.is_media(path) { self.media(cancel, &|_| {}).map(|m| m.to_vec()) } else { self.collect(&[path.into()], cancel).map(|c| c.0) };
        match items {
            Ok(items) => Ok(items.iter().map(|i| i.size as i64).sum()),
            Err(Trouble::Cancelled) => Err(Error::Cancelled),
            Err(trouble) => Err(Error::Text(self.why(trouble))),
        }
    }

    fn space(&self, path: &Path, cancel: &Cancel) -> Option<Space> {
        let mut inside = self.inside(path).unwrap_or_default();
        let ask = move |link: &mut Link| {
            if inside.is_empty() {
                inside = link.folder("")?.into_iter().find(|e| e.is_folder).map(|e| e.name).unwrap_or_default();
            }
            link.space(&inside)
        };
        let (free, total) = self.line.ask(Rank::Rest, cancel, ask).ok()??;
        Some(Space { total: total as i64, free: free as i64, used: total.saturating_sub(free) as i64 })
    }

    fn is_quick(&self, _: &Path, size: i64, kind: Kind) -> bool {
        size <= QUICK && !matches!(kind, Kind::Video)
    }

    fn is_media(&self, path: &Path) -> bool {
        self.inside(path).is_none()
    }

    fn forget(&self) {
        *self.media.lock().unwrap() = None;
    }
}
