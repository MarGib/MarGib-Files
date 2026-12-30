//! Looks for files by a part of the name, a pattern, or a text inside.

use crate::folder::{Folder, Info, Item, look, open_dir};
use crate::names::{now, path_key};
use crate::patterns::Patterns;
use crate::place;
use crate::textfile::{self, looks_like_text};
use crate::{Cancel, Error, Result, links};
use rustix::fs::FileType;
use std::collections::VecDeque;
use std::ffi::{OsStr, OsString};
use std::io::Read;
use std::os::fd::AsFd;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex};

pub const MOST: usize = 5000;
/// Longer files are not opened to look for a text
const LARGEST_TEXT: i64 = 2 << 20;

pub struct Found {
    /// Path from the folder of the search
    pub path: PathBuf,
    pub info: Info,
    /// Where the text is, when Git has looked for it
    pub hit: Option<Hit>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Hit {
    pub line: u32,
    /// How many signs are before it in the line
    pub column: usize,
    /// The line, or a part of it when it is long
    pub text: String,
}

struct Work<'a> {
    root: &'a Path,
    name: Patterns,
    text: String,
    cancel: &'a Cancel,
    found: &'a Mutex<Vec<Found>>,
    /// Folders that wait, and how many are being read now
    folders: Mutex<(VecDeque<PathBuf>, usize)>,
    changed: Condvar,
}

/// Searches a folder with all its subfolders. What is found is added to `found` as the work goes on.
pub fn find(root: &Path, name: &str, text: &str, cancel: &Cancel, found: &Mutex<Vec<Found>>) {
    let work = Work {
        root,
        name: Patterns::filter(name, now()),
        text: text.to_lowercase(),
        cancel,
        found,
        folders: Mutex::new((VecDeque::from([PathBuf::new()]), 0)),
        changed: Condvar::new(),
    };
    let threads = std::thread::available_parallelism().map_or(2, |n| n.get().clamp(2, 6));
    std::thread::scope(|scope| {
        for _ in 0..threads {
            scope.spawn(|| work.run());
        }
    });
}

impl Work<'_> {
    fn is_over(&self) -> bool {
        self.cancel.is_set() || self.found.lock().unwrap().len() >= MOST
    }

    fn run(&self) {
        let mut turn = self.folders.lock().unwrap();
        loop {
            if let Some(folder) = turn.0.pop_front() {
                turn.1 += 1;
                drop(turn);
                let below = if self.is_over() { Vec::new() } else { self.read(&folder) };
                turn = self.folders.lock().unwrap();
                turn.1 -= 1;
                turn.0.extend(below);
                self.changed.notify_all();
            } else if turn.1 == 0 {
                return;
            } else {
                turn = self.changed.wait(turn).unwrap();
            }
        }
    }

    /// Looks through one folder and gives back its subfolders. Links are not followed.
    fn read(&self, at: &Path) -> Vec<PathBuf> {
        let mut below = Vec::new();
        let full = self.root.join(at);
        let Ok(mut dir) = open_dir(&full) else { return below };
        let names = links::inside(&full, &mut dir);
        let Ok(fd) = dir.fd() else { return below };
        for (name, kind) in names.into_iter().flatten() {
            let own = OsStr::from_bytes(name.to_bytes());
            let path = at.join(own);
            let is_folder = kind == FileType::Directory;
            // The system shows its own state there as files without an end
            if is_folder && !["/proc", "/sys", "/dev"].iter().any(|p| full.join(own) == Path::new(p)) {
                below.push(path.clone());
            }
            if self.cancel.is_set() {
                return Vec::new();
            }
            let early = self.name.names_fit(&own.to_string_lossy());
            if !early || is_folder && !self.text.is_empty() {
                continue;
            }
            let Ok(info) = look(fd.as_fd(), &name) else { continue };
            if self.name.limits_fit((!info.is_folder()).then_some(info.size), Some(info.modified)) && (self.text.is_empty() || self.has_text(&full.join(own), &info)) {
                let mut found = self.found.lock().unwrap();
                if found.len() >= MOST {
                    return Vec::new();
                }
                found.push(Found { path, info, hit: None });
            }
        }
        below
    }

    fn has_text(&self, path: &Path, info: &Info) -> bool {
        if FileType::from_raw_mode(info.mode) != FileType::RegularFile || info.size > LARGEST_TEXT || info.size < 1 {
            return false;
        }
        std::fs::File::open(path).is_ok_and(|file| holds(file, info.size, &self.text))
    }
}

/// Whether a file is a text with these words, which are in small letters.
fn holds(file: impl Read, size: i64, words: &str) -> bool {
    let mut bytes = Vec::with_capacity(size as usize + 1);
    if file.take(LARGEST_TEXT as u64).read_to_end(&mut bytes).is_err() || !looks_like_text(&bytes) {
        return false;
    }
    let mut text = textfile::decode_any(bytes);
    if words.is_ascii() {
        text.make_ascii_lowercase();
        text.contains(words)
    } else {
        text.to_lowercase().contains(words)
    }
}

/// The same in a place that knows all its files, such as an archive.
pub fn find_in_place(root: &Path, name: &str, text: &str, cancel: &Cancel, found: &Mutex<Vec<Found>>) -> Result<()> {
    let pattern = Patterns::filter(name, now());
    let Some(place) = place::of(root) else { return Ok(()) };
    let list = place.everything(&[root.to_path_buf()], cancel)?;
    let fits = |item: &&Item| pattern.fit(&list.path_of(item).file_name().unwrap_or_default().to_string_lossy(), item);
    let below = |item: &Item| Some(list.path_of(item).strip_prefix(root).ok()?.to_path_buf()).filter(|p| !p.as_os_str().is_empty());
    let info = |item: &Item| Info { mode: item.mode, size: item.size(), modified: item.modified, is_link: item.is_link };
    let one = |item: &Item| Some(Found { path: below(item)?, info: info(item), hit: None });
    if text.is_empty() {
        found.lock().unwrap().extend(list.items.iter().filter(fits).filter_map(one).take(MOST));
        return Ok(());
    }
    let is_text = |item: &Item| FileType::from_raw_mode(item.mode) == FileType::RegularFile && (1..=LARGEST_TEXT).contains(&item.size());
    let (words, mut count) = (text.to_lowercase(), 0);
    let wanted: Vec<u32> = (0..list.items.len() as u32).filter(|n| Some(&list.items[*n as usize]).filter(fits).is_some_and(is_text)).collect();
    let result = place.contents(&list, &wanted, cancel, &mut |n, from| {
        let item = &list.items[n as usize];
        if holds(from, item.size(), &words)
            && let Some(one) = one(item)
        {
            found.lock().unwrap().push(one);
            count += 1;
        }
        if count < MOST { cancel.check() } else { Err(Error::Cancelled) }
    });
    if count < MOST { result } else { Ok(()) }
}

/// The folder that was searched comes first, then what is below it.
pub fn sort(found: &mut [Found]) {
    found.sort_by_cached_key(|f| (path_key(&f.path), f.path.clone()));
}

/// The results as a list for a panel.
pub fn as_folder(root: &Path, found: &[Found]) -> Folder {
    let mut list = Folder::new_list(root);
    let mut last = None;
    for file in found.iter().filter(|f| last.replace(&f.path) != Some(&f.path)) {
        let name: &OsString = &file.path.clone().into_os_string();
        list.add(root, name, &file.info);
    }
    list.add_tags();
    list
}
