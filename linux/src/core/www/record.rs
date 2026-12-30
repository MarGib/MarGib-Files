//! What was the same here and on the server the last time. Each side is compared with its own part of the record, so
//! the clock of the server does not matter, and a change on both sides is known for sure.

use super::server::Entry;
use crate::log::{self, Area};
use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::fs::{File, Metadata};
use std::io::Write;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

/// A file on this computer.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Here {
    pub size: u64,
    /// In billionths of a second
    pub time: i64,
}

impl Here {
    pub fn of(about: &Metadata) -> Here {
        Here { size: about.len(), time: about.mtime().saturating_mul(1_000_000_000).saturating_add(about.mtime_nsec()) }
    }

    pub fn seconds(self) -> i64 {
        self.time.div_euclid(1_000_000_000)
    }
}

/// A file on the server.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct There {
    pub size: u64,
    pub time: i64,
    pub is_rough: bool,
    pub exact: Option<i64>,
    pub mode: Option<u32>,
}

impl There {
    pub fn of(entry: &Entry) -> There {
        There { size: entry.size, time: entry.time, is_rough: entry.is_rough, exact: entry.exact, mode: entry.mode }
    }

    /// Whether nobody has written to it since. Rights alone are no change.
    pub fn is_same(&self, other: &There) -> bool {
        // Lists for people leave the hour out when a file gets old
        let is_day = |t: &There| t.is_rough && t.time % 86_400 == 0;
        let same_time = self.time == other.time || (is_day(self) || is_day(other)) && self.time.div_euclid(86_400) == other.time.div_euclid(86_400);
        self.size == other.size && same_time && (self.exact.is_none() || other.exact.is_none() || self.exact == other.exact)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Sent {
    pub here: Here,
    /// SHA-256 of the contents
    pub sum: String,
    pub there: There,
    /// When it was sent, or found to be the same
    pub at: i64,
}

/// Files that are being sent: if the program or the connection breaks, only these may be tidied up.
#[derive(Clone, Debug, PartialEq)]
pub struct Begun {
    /// The temporary file next to the real one
    pub part: PathBuf,
    pub here: Here,
    pub sum: Option<String>,
}

/// Paths are the ones from the folder of the website, with letters in their composed form.
pub struct Record {
    file: Option<File>,
    path: PathBuf,
    pub sent: HashMap<PathBuf, Sent>,
    pub begun: HashMap<PathBuf, Begun>,
    lines: usize,
}

/// The same letters can be written in two ways, and a server may have the other one.
pub fn key(path: &Path) -> PathBuf {
    match path.to_str() {
        Some(text) if !text.is_ascii() => gtk::glib::normalize(text, gtk::glib::NormalizeMode::DefaultCompose).as_str().into(),
        _ => path.to_path_buf(),
    }
}

fn number<T: std::str::FromStr>(text: &str) -> Option<T> {
    text.parse().ok()
}

fn optional<T: ToString>(value: Option<T>) -> String {
    value.map_or("-".into(), |v| v.to_string())
}

fn line_of_sent(path: &Path, sent: &Sent) -> Vec<u8> {
    let Sent { here, sum, there, at } = sent;
    let (exact, mode) = (optional(there.exact), optional(there.mode));
    let rough = if there.is_rough { 1 } else { 0 };
    let head = format!("= {} {} {sum} {} {} {rough} {exact} {mode} {at} ", here.size, here.time, there.size, there.time);
    [head.as_bytes(), path.as_os_str().as_bytes(), b"\n"].concat()
}

impl Record {
    /// Without a file yet it is empty. What was cut off when the power went is left out.
    pub fn open(path: &Path) -> Record {
        let mut record = Record { file: None, path: path.into(), sent: HashMap::new(), begun: HashMap::new(), lines: 0 };
        for line in std::fs::read(path).unwrap_or_default().split_inclusive(|b| *b == b'\n') {
            if let Some(line) = line.strip_suffix(b"\n") {
                record.lines += 1;
                let _ = record.read(line);
            }
        }
        if record.lines > 2 * record.sent.len() + 100 {
            record.tidy();
        }
        record
    }

    fn read(&mut self, line: &[u8]) -> Option<()> {
        let count = match line.first()? {
            b'=' => 10,
            b'>' => 4,
            _ => 1,
        };
        let mut parts = line.splitn(count + 1, |b| *b == b' ');
        let words: Vec<&str> = parts.by_ref().take(count).map(|p| std::str::from_utf8(p).unwrap_or_default()).collect();
        let path = PathBuf::from(OsStr::from_bytes(parts.next()?));
        match words[..] {
            ["=", size, time, sum, there_size, there_time, rough, exact, mode, at] => {
                let there = There { size: number(there_size)?, time: number(there_time)?, is_rough: rough == "1", exact: number(exact), mode: number(mode) };
                self.begun.remove(&path);
                self.sent.insert(path, Sent { here: Here { size: number(size)?, time: number(time)? }, sum: sum.into(), there, at: number(at)? });
            }
            [">", size, time, sum] => {
                // The name of the temporary file is in front of the path
                let (part, path) = path.as_os_str().as_bytes().split_at_checked(25)?;
                let path = PathBuf::from(OsString::from_vec(path.get(1..)?.to_vec()));
                let sum = (sum != "-").then(|| sum.to_string());
                self.begun.insert(path.clone(), Begun { part: path.with_file_name(OsStr::from_bytes(part)), here: Here { size: number(size)?, time: number(time)? }, sum });
            }
            ["-"] => drop(self.sent.remove(&path)),
            ["<"] => drop(self.begun.remove(&path)),
            _ => {}
        }
        Some(())
    }

    fn write(&mut self, line: &[u8]) {
        let open = || File::options().append(true).create(true).mode(0o600).open(&self.path);
        if self.file.is_none() {
            self.file = open().map_err(|e| log::problem(Area::Sync, Some(&self.path), None, &e.into())).ok();
        }
        if let Some(file) = &mut self.file {
            let _ = file.write_all(line);
            self.lines += 1;
        }
    }

    /// Everything once more, without what is out of date.
    fn tidy(&mut self) {
        let mut text: Vec<u8> = self.sent.iter().flat_map(|(path, sent)| line_of_sent(path, sent)).collect();
        for (path, begun) in &self.begun {
            text.extend(line_of_begun(path, begun));
        }
        let fresh = self.path.with_extension("new");
        let write = || -> std::io::Result<()> {
            let mut file = File::options().write(true).create(true).truncate(true).mode(0o600).open(&fresh)?;
            file.write_all(&text)?;
            file.sync_all()?;
            std::fs::rename(&fresh, &self.path)
        };
        if write().is_ok() {
            self.file = None;
            self.lines = self.sent.len() + self.begun.len();
        }
    }

    pub fn set(&mut self, path: &Path, sent: Sent) {
        let line = line_of_sent(path, &sent);
        self.begun.remove(path);
        if self.sent.insert(path.into(), sent.clone()).as_ref() != Some(&sent) {
            self.write(&line);
        }
    }

    pub fn forget(&mut self, path: &Path) {
        if self.sent.remove(path).is_some() {
            self.write(&[b"- ", path.as_os_str().as_bytes(), b"\n"].concat());
        }
    }

    /// Before the first byte goes to the server.
    pub fn begin(&mut self, path: &Path, begun: Begun) {
        self.write(&line_of_begun(path, &begun));
        self.begun.insert(path.into(), begun);
    }

    pub fn end(&mut self, path: &Path) {
        if self.begun.remove(path).is_some() {
            self.write(&[b"< ", path.as_os_str().as_bytes(), b"\n"].concat());
        }
    }

    /// Makes sure that a cut of the power does not lose it.
    pub fn keep(&self) {
        if let Some(file) = &self.file {
            let _ = file.sync_data();
        }
    }
}

fn line_of_begun(path: &Path, begun: &Begun) -> Vec<u8> {
    let head = format!("> {} {} {} ", begun.here.size, begun.here.time, optional(begun.sum.as_ref()));
    [head.as_bytes(), begun.part.file_name().unwrap_or_default().as_bytes(), b" ", path.as_os_str().as_bytes(), b"\n"].concat()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn is_read_as_written() {
        let path = std::env::temp_dir().join(format!("margib-record-{}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let there = There { size: 9, time: 86_400 * 5 + 7, is_rough: false, exact: Some(3), mode: Some(0o644) };
        let sent = Sent { here: Here { size: 9, time: -5 }, sum: "ab".into(), there, at: 7 };
        let begun = Begun { part: "a b/.mg-0123456789abcdef.part".into(), here: sent.here, sum: None };
        let mut record = Record::open(&path);
        for n in 0..300 {
            record.set(Path::new("a b/ż c"), Sent { at: n, ..sent.clone() });
        }
        record.set(Path::new("gone"), sent.clone());
        record.forget(Path::new("gone"));
        record.begin(Path::new("a b/x"), begun.clone());
        std::fs::OpenOptions::new().append(true).open(&path).unwrap().write_all(b"= 1 2 cut").unwrap();
        for _ in 0..2 {
            let again = Record::open(&path);
            assert_eq!(again.sent, HashMap::from([("a b/ż c".into(), Sent { at: 299, ..sent.clone() })]));
            assert_eq!(again.begun, HashMap::from([("a b/x".into(), begun.clone())]));
        }
        assert!(std::fs::read_to_string(&path).unwrap().lines().count() == 2);
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn times_of_servers() {
        let at = |time, is_rough, exact| There { size: 1, time, is_rough, exact, mode: None };
        let day = 86_400 * 100;
        assert!(at(day + 3600, true, None).is_same(&at(day, true, None)) && !at(day + 3600, true, None).is_same(&at(day + 7200, true, None)));
        assert!(!at(day + 3600, false, None).is_same(&at(day, false, None)));
        assert!(!at(day, true, Some(1)).is_same(&at(day, true, Some(2))) && at(day, true, Some(1)).is_same(&at(day, true, None)));
        assert_eq!(key(Path::new("z\u{307}/a")), Path::new("ż/a"));
    }
}
