//! Earlier versions of files from the server. They stay on this computer: on the server anybody could read them.

use super::record::Record;
use crate::log::{self, Area};
use crate::names::now;
use crate::{Cancel, Result, checksums};
use openssl::sha::sha256;
use std::collections::HashSet;
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

/// Texts up to this size stay here also as they were sent, so differences are shown without the network
pub const TEXT: u64 = 2 << 20;
/// Larger files are replaced without a copy only when the user agrees
pub const MOST: u64 = 20 << 20;
const DAYS: i64 = 30;
const ALL: u64 = 500 << 20;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum How {
    ByHand,
    AtOnce,
    /// An earlier version was put back
    Back,
    Deleted,
}

const LETTERS: [(How, &str); 4] = [(How::ByHand, "s"), (How::AtOnce, "a"), (How::Back, "b"), (How::Deleted, "d")];

/// One file in the history of sending.
#[derive(Clone, Debug, PartialEq)]
pub struct Event {
    pub at: i64,
    /// Files that went together have the same one
    pub group: i64,
    pub how: How,
    /// What was on the server before; None when there was nothing or no copy was made
    pub before: Option<String>,
    pub after: Option<String>,
    pub path: PathBuf,
}

#[derive(Clone)]
pub struct Kept {
    folder: PathBuf,
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Whether it reads as a text.
pub fn is_text(bytes: &[u8]) -> bool {
    !bytes[..bytes.len().min(8192)].contains(&0)
}

impl Kept {
    /// In the folder that the program has for this website.
    pub fn new(folder: &Path) -> Result<Kept> {
        fs::DirBuilder::new().recursive(true).mode(0o700).create(folder.join("kept"))?;
        Ok(Kept { folder: folder.into() })
    }

    pub fn path(&self, sum: &str) -> PathBuf {
        self.folder.join("kept").join(sum)
    }

    pub fn has(&self, sum: &str) -> bool {
        self.path(sum).is_file()
    }

    pub fn read(&self, sum: &str) -> Result<Vec<u8>> {
        Ok(fs::read(self.path(sum))?)
    }

    /// Takes whatever `fill` writes. Gives its sum.
    pub fn keep<E: From<std::io::Error> + From<crate::Error>>(
        &self,
        cancel: &Cancel,
        fill: impl FnOnce(&mut File) -> std::result::Result<(), E>,
    ) -> std::result::Result<String, E> {
        let part = self.path(&format!("{}.new", super::ask::random_name()));
        let mut file = File::options().write(true).create_new(true).mode(0o600).open(&part)?;
        let result = fill(&mut file).and_then(|()| {
            file.sync_data()?;
            let sum = checksums::sha256(&part, cancel)?;
            fs::rename(&part, self.path(&sum))?;
            Ok(sum)
        });
        if result.is_err() {
            let _ = fs::remove_file(&part);
        }
        result
    }

    /// Small texts as they are here now.
    pub fn keep_text(&self, bytes: &[u8]) -> Result<Option<String>> {
        if bytes.len() as u64 > TEXT || !is_text(bytes) {
            return Ok(None);
        }
        let sum = hex(&sha256(bytes));
        if !self.has(&sum) {
            self.keep(&Cancel::default(), |file| Ok::<_, crate::Error>(file.write_all(bytes)?))?;
        }
        Ok(Some(sum))
    }

    pub fn note(&self, event: &Event) {
        let letter = LETTERS.iter().find(|l| l.0 == event.how).map_or("s", |l| l.1);
        let sum = |s: &Option<String>| s.clone().unwrap_or("-".into());
        let head = format!("{} {} {letter} {} {} ", event.at, event.group, sum(&event.before), sum(&event.after));
        let line = [head.as_bytes(), event.path.as_os_str().as_bytes(), b"\n"].concat();
        let file = File::options().append(true).create(true).mode(0o600).open(self.folder.join("history"));
        if let Err(e) = file.and_then(|mut f| f.write_all(&line)) {
            log::problem(Area::Sync, Some(&self.folder), None, &e.into());
        }
    }

    /// The newest first.
    pub fn history(&self) -> Vec<Event> {
        let read = |line: &[u8]| {
            let mut parts = line.splitn(6, |b| *b == b' ');
            let mut word = || std::str::from_utf8(parts.next()?).ok();
            let (at, group, letter) = (word()?.parse().ok()?, word()?.parse().ok()?, word()?);
            let how = LETTERS.iter().find(|l| l.1 == letter)?.0;
            let mut sum = || word().filter(|s| s.len() == 64).map(str::to_string);
            let (before, after) = (sum(), sum());
            Some(Event { at, group, how, before, after, path: OsStr::from_bytes(parts.next()?).into() })
        };
        let mut text = Vec::new();
        let _ = File::open(self.folder.join("history")).and_then(|mut f| f.read_to_end(&mut text));
        let mut all: Vec<_> = text.split(|b| *b == b'\n').filter_map(read).collect();
        all.reverse();
        all
    }

    /// Throws away what is older than thirty days, and the oldest when all of it is too much. The texts of the record stay.
    pub fn tidy(&self, record: &Record) {
        let needed: HashSet<&str> = record.sent.values().map(|s| s.sum.as_str()).collect();
        let since = now() - DAYS * 86_400;
        let mut left = ALL;
        let mut wanted = HashSet::new();
        for event in self.history().iter().filter(|e| e.at >= since) {
            if let Some(sum) = event.before.clone().filter(|s| !wanted.contains(s)) {
                let size = self.path(&sum).metadata().map_or(0, |m| m.len());
                match left.checked_sub(size) {
                    Some(rest) => left = rest,
                    None => break,
                }
                wanted.insert(sum);
            }
        }
        let is_needed = |path: &Path, name: &str| {
            wanted.contains(name)
                || needed.contains(name) && path.metadata().is_ok_and(|m| m.len() <= TEXT)
                // Just being written
                || path.metadata().is_ok_and(|m| std::os::unix::fs::MetadataExt::mtime(&m) > now() - 3600)
        };
        for file in fs::read_dir(self.folder.join("kept")).into_iter().flatten().flatten() {
            if !is_needed(&file.path(), &file.file_name().to_string_lossy()) {
                let _ = fs::remove_file(file.path());
            }
        }
    }

    /// All earlier versions at once.
    pub fn clear(&self) {
        let _ = fs::remove_file(self.folder.join("history"));
        for file in fs::read_dir(self.folder.join("kept")).into_iter().flatten().flatten() {
            let _ = fs::remove_file(file.path());
        }
    }
}
