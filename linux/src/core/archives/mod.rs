//! Archives that can be looked through like folders: ZIP, 7z, RAR, TAR and more. A small program reads them
//! (see [`reader`]), here is what they mean: names, passwords, parts and safe files.

pub mod book;
mod change;
mod format;
mod pack;
pub mod place;
mod reader;
mod zip;

pub use format::{is_archive, is_archive_name, is_document, opens_as_folder, stem};
pub use pack::{Format, Options, Strength, common_folder, pack};
pub use reader::{is_installed, set_reader};

use crate::codepage::CodePage;
use crate::text::{language, system_language, tf};
use crate::{Cancel, Error, Result};
use reader::{Failure, Frame, Header, Reader};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    File,
    Folder,
    Link,
    /// Another name of a file that is in the archive once
    Copy,
    /// A device, a socket or a pipe; these are never unpacked
    Special,
}

/// One file or folder of an archive.
#[derive(Clone, Debug)]
pub struct Entry {
    /// Its place in the archive; None for a folder that is only known from the names of its files
    pub number: Option<u32>,
    /// With "/" between the parts, without one at the beginning and at the end
    pub path: String,
    pub kind: Kind,
    /// Of the unpacked file. A packed single file does not tell it.
    pub size: Option<u64>,
    /// In seconds since 1970
    pub time: Option<i64>,
    pub is_encrypted: bool,
    pub crc: Option<u32>,
    /// Where a link leads, or the first name of a copy
    pub target: String,
    mode: u16,
    /// Of the entry with the content, for a copy
    source: Option<u32>,
}

impl Entry {
    pub fn is_folder(&self) -> bool {
        self.kind == Kind::Folder
    }
    pub fn name(&self) -> &str {
        self.path.rsplit_once('/').map_or(&self.path, |(_, name)| name)
    }
}

/// More than this, packed 200 times smaller, is hardly ever honest
const HUGE: u64 = 10_000_000_000;
const HUGE_RATIO: u64 = 200;

/// Asks for a password, in the thread of the work, and waits for the answer. It gets the name of the archive or of the
/// file in it, and whether a password was wrong. None ends the work.
pub type AskPassword<'a> = &'a (dyn Fn(&str, bool) -> Option<String> + Sync);

/// Passwords that have worked. All clones are one list, so an archive in an archive, or in another tab, need not ask again.
/// They are nowhere but in memory.
#[derive(Clone, Default)]
pub struct Passwords(Arc<Mutex<Vec<String>>>);

impl Passwords {
    fn list(&self) -> Vec<String> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner).clone()
    }
    /// The last one that worked comes first next time.
    fn worked(&self, password: &str) {
        let mut list = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        list.retain(|p| p != password);
        list.insert(0, password.to_string());
    }
}

/// Goes through the known passwords, then asks.
struct Keys<'a> {
    known: Vec<String>,
    passwords: &'a Passwords,
    ask: AskPassword<'a>,
    current: Option<String>,
    was_asked: bool,
}

impl<'a> Keys<'a> {
    fn new(passwords: &'a Passwords, ask: AskPassword<'a>) -> Self {
        let mut keys = Keys { known: Vec::new(), passwords, ask, current: None, was_asked: false };
        keys.renew();
        keys
    }
    /// For the next file, which may have a password of its own.
    fn renew(&mut self) {
        self.known = self.passwords.list();
        self.was_asked = false;
        // The one in use has just failed or was never there
        self.known.retain(|k| Some(k) != self.current.as_ref());
        self.known.reverse();
    }
    fn next(&mut self, name: &str) -> Result<()> {
        self.current = match self.known.pop() {
            Some(known) => Some(known),
            None => {
                let given = (self.ask)(name, self.was_asked).ok_or(Error::Cancelled)?;
                self.was_asked = true;
                Some(given)
            }
        };
        Ok(())
    }
    fn worked(&self) {
        if let Some(password) = &self.current {
            self.passwords.worked(password);
        }
    }
}

/// An archive that was opened. Its list stays in memory; the file is read again for every content.
pub struct Archive {
    path: PathBuf,
    parts: Vec<PathBuf>,
    passwords: Passwords,
    /// In the order of the archive, then folders that are only known from names
    pub entries: Vec<Entry>,
    /// "zip", "7z", "rar", "rar5", "tar", "iso", … or "raw" for a single packed file
    pub format: String,
    /// "gzip", "xz", … around it, or "none"
    pub filter: String,
    /// The first part that is not there: files from the parts before it can still be read
    pub missing: Option<String>,
    /// Entries with names that lead out of any folder, a known trick of harmful archives. They are never unpacked.
    pub unsafe_names: Vec<String>,
    /// Headers as they came, for reading the names again in another code page; empty when all are Unicode
    raw: Vec<Header>,
}

impl Archive {
    /// Any part opens the whole archive. A password is asked for only when even the names are encrypted.
    pub fn open(path: &Path, passwords: &Passwords, ask: AskPassword, cancel: &Cancel) -> Result<Self> {
        let parts = format::parts_of(path)?;
        let mut keys = Keys::new(passwords, ask);
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        let (headers, about) = loop {
            match list(&parts.paths, keys.current.as_deref(), cancel) {
                Ok(list) => break list,
                Err(Failure::NeedsPassword | Failure::WrongPassword) => keys.next(&name)?,
                Err(Failure::Other(Error::Text(_))) if parts.missing.is_some() => {
                    return Err(Error::Text(tf("Part {0} is missing.", &[&parts.missing.unwrap_or_default()])));
                }
                // The marks of the beginning were right, so it is not something else
                Err(Failure::Other(e)) => return Err(e),
            }
        };
        keys.worked();
        let next = || about.is_part_missing.then(|| format::next_name(&parts.paths)).flatten();
        let mut archive = Archive {
            path: path.to_path_buf(),
            missing: parts.missing.or_else(next),
            parts: parts.paths,
            passwords: passwords.clone(),
            entries: Vec::new(),
            format: about.format,
            filter: about.filter,
            unsafe_names: Vec::new(),
            raw: headers,
        };
        archive.read_names(&[system_language(), language()]);
        if archive.raw.iter().all(|h| std::str::from_utf8(&h.name).is_ok()) {
            archive.raw = Vec::new();
        }
        Ok(archive)
    }

    /// Whether names were written in an old code page, which had to be guessed.
    pub fn has_old_names(&self) -> bool {
        !self.raw.is_empty()
    }

    /// Reads the names again as those of another language, when the guess was wrong.
    pub fn read_names_as(&mut self, language: &str) {
        if self.has_old_names() {
            self.read_names(&[language]);
        }
    }

    fn read_names(&mut self, languages: &[&str]) {
        // One name alone could be read in several ways, so all of them choose one code page together
        let old: Vec<&[u8]> = self.raw.iter().flat_map(|h| [&h.name[..], &h.link[..]]).filter(|n| std::str::from_utf8(n).is_err()).collect();
        let page = (!old.is_empty()).then(|| CodePage::of(&old, languages));
        let read = |raw: &[u8]| match (std::str::from_utf8(raw), page) {
            (Ok(name), _) => name.to_string(),
            (_, Some(page)) => page.read(raw),
            _ => String::from_utf8_lossy(raw).into_owned(),
        };
        self.entries = Vec::with_capacity(self.raw.len());
        self.unsafe_names = Vec::new();
        // First names of copies; a later file wins over an earlier one with the same name
        let has_copies = self.raw.iter().any(|h| h.kind == 3);
        let mut firsts: HashMap<&[u8], (u32, Option<u64>)> = HashMap::new();
        for header in &self.raw {
            let name = if self.format == "raw" { format::packed_name(&self.path) } else { read(&header.name) };
            let kind = match header.kind {
                0 => Kind::File,
                1 => Kind::Folder,
                2 => Kind::Link,
                3 => Kind::Copy,
                _ => Kind::Special,
            };
            let first = if kind == Kind::Copy { firsts.get(trimmed(&header.link)).copied() } else { None };
            if has_copies && let Some(first) = first.or((kind == Kind::File).then_some((header.number, header.size))) {
                firsts.insert(trimmed(&header.name), first);
            }
            let path = match plain_path(&name) {
                Some(path) if !path.is_empty() => path,
                // The folder itself, as in "tar c ."
                Some(_) => continue,
                None => {
                    self.unsafe_names.push(name);
                    continue;
                }
            };
            self.entries.push(Entry {
                number: Some(header.number),
                path,
                kind,
                size: if kind == Kind::File { header.size } else { first.and_then(|f| f.1) },
                time: header.time.map(|t| t.0),
                is_encrypted: header.is_encrypted,
                crc: header.crc.filter(|_| kind == Kind::File),
                target: read(&header.link),
                mode: header.mode,
                source: first.map(|f| f.0),
            });
        }
        self.add_folders();
    }

    /// Many archives name only files.
    fn add_folders(&mut self) {
        let mut known: HashSet<&str> = self.entries.iter().filter(|e| e.is_folder()).map(|e| e.path.as_str()).collect();
        let mut made = Vec::new();
        let mut last = "";
        for entry in &self.entries {
            let mut path = entry.path.as_str();
            while let Some((folder, _)) = path.rsplit_once('/').filter(|(folder, _)| *folder != last) {
                last = folder;
                if !known.insert(folder) {
                    break;
                }
                made.push(folder.to_string());
                path = folder;
            }
        }
        self.entries.extend(made.into_iter().map(|path| Entry {
            number: None,
            path,
            kind: Kind::Folder,
            size: None,
            time: None,
            is_encrypted: false,
            crc: None,
            target: String::new(),
            mode: 0,
            source: None,
        }));
    }

    /// The only folder at the top, when everything lies in it: unpacking needs no other one around it.
    pub fn single_folder(&self) -> Option<&str> {
        let mut tops = self.entries.iter().filter(|e| !e.path.contains('/'));
        tops.next().filter(|e| e.is_folder() && tops.next().is_none()).map(|e| e.path.as_str())
    }

    fn name(&self) -> String {
        self.path.file_name().unwrap_or_default().to_string_lossy().into_owned()
    }

    /// "ZIP", "RAR", "TAR.GZ"
    pub fn format_name(&self) -> String {
        let around = match self.filter.as_str() {
            "none" | "" => "",
            "gzip" => "GZ",
            "bzip2" => "BZ2",
            "zstd" => "ZST",
            "lzip" => "LZ",
            "compress" => "Z",
            other => other,
        };
        match (self.format.as_str(), around) {
            ("raw", around) => around.to_uppercase(),
            ("rar5", _) => "RAR".into(),
            ("tar", around) if !around.is_empty() => format!("TAR.{}", around.to_uppercase()),
            (format, _) => format.to_uppercase(),
        }
    }

    /// The entries at these paths with everything below them; without paths all of them.
    pub fn below(&self, paths: &[&str]) -> Vec<&Entry> {
        let chosen: HashSet<&str> = paths.iter().copied().collect();
        let is_chosen = |e: &&Entry| {
            let ends = e.path.match_indices('/').map(|(at, _)| at).chain([e.path.len()]);
            chosen.is_empty() || ends.into_iter().any(|at| chosen.contains(&e.path[..at]))
        };
        self.entries.iter().filter(is_chosen).collect()
    }

    /// Whether so much comes out of so little that the user should be asked first.
    pub fn is_suspicious(&self, entries: &[&Entry]) -> bool {
        let size = entries.iter().fold(0u64, |all, e| all.saturating_add(e.size.unwrap_or(0)));
        let packed: u64 = self.parts.iter().filter_map(|p| p.metadata().ok()).map(|m| m.len()).sum();
        size > HUGE && size / packed.max(1) > HUGE_RATIO
    }

    pub fn is_encrypted(&self) -> bool {
        self.entries.iter().any(|e| e.is_encrypted)
    }

    /// At most the first `most` bytes of one file. The second value says whether that is all.
    fn read_one(&self, number: u32, most: usize, password: Option<&str>, cancel: &Cancel) -> std::result::Result<(Vec<u8>, bool), Failure> {
        let mut reader = Reader::start("read", &self.parts, password, Some(&[number]), cancel)?;
        let mut content = Vec::new();
        loop {
            match reader.next()? {
                Frame::Data(data) => {
                    let room = most - content.len();
                    content.extend_from_slice(&data[..data.len().min(room)]);
                    if data.len() > room {
                        return Ok((content, false));
                    }
                }
                Frame::End(_, None) => return Ok((content, true)),
                Frame::End(_, Some(why)) => return Err(why),
                Frame::Done(_) => return Err(damaged().into()),
                _ => {}
            }
        }
    }

    /// Reads everything and compares the sums. Gives back what is damaged.
    pub fn test(&self, ask: AskPassword, cancel: &Cancel) -> Result<Vec<String>> {
        let names: HashMap<u32, &Entry> = self.entries.iter().filter_map(|e| Some((e.number?, e))).collect();
        let mut keys = Keys::new(&self.passwords, ask);
        'again: loop {
            let mut bad = Vec::new();
            let mut done = 0;
            let mut reader = Reader::start("test", &self.parts, keys.current.as_deref(), None, cancel)?;
            loop {
                match reader.next() {
                    Ok(Frame::Progress(now, all)) => {
                        cancel.expect(all);
                        cancel.advance(now.saturating_sub(done) as usize);
                        done = done.max(now);
                    }
                    Ok(Frame::End(number, Some(why))) => {
                        let name = names.get(&number).map_or("", |e| e.path.as_str());
                        match why {
                            Failure::Other(e) => bad.push(format!("{name}: {e}")),
                            _ => {
                                keys.next(name)?;
                                continue 'again;
                            }
                        }
                    }
                    Ok(Frame::Done(_)) => {
                        keys.worked();
                        return Ok(bad);
                    }
                    Ok(_) => {}
                    Err(Failure::Other(Error::Cancelled)) => return Err(Error::Cancelled),
                    Err(Failure::Other(e)) => {
                        bad.push(e.to_string());
                        return Ok(bad);
                    }
                    Err(_) => {
                        keys.next(&self.name())?;
                        continue 'again;
                    }
                }
            }
        }
    }
}

fn damaged() -> Error {
    Error::Text(crate::text::t("The archive is damaged.").into())
}

struct About {
    is_part_missing: bool,
    format: String,
    filter: String,
}

fn list(parts: &[PathBuf], password: Option<&str>, cancel: &Cancel) -> std::result::Result<(Vec<Header>, About), Failure> {
    let mut reader = Reader::start("list", parts, password, None, cancel)?;
    let mut headers = Vec::new();
    let mut about = About { is_part_missing: false, format: String::new(), filter: String::new() };
    loop {
        match reader.next() {
            Ok(Frame::About { is_part_missing, format, filter }) => about = About { is_part_missing, format, filter },
            Ok(Frame::Entry(header)) => headers.push(header),
            Ok(Frame::Done(_)) => return Ok((headers, about)),
            Ok(_) => {}
            // What was found before a missing part or damage can still be used
            Err(Failure::Other(Error::Text(_))) if about.is_part_missing && !headers.is_empty() => return Ok((headers, about)),
            Err(e) => return Err(e),
        }
    }
}

/// A name of an archive as names of copies refer to it.
fn trimmed(name: &[u8]) -> &[u8] {
    let name = name.strip_prefix(b"./").unwrap_or(name);
    name.strip_prefix(b"/").unwrap_or(name)
}

/// The path below the folder of the archive, or None for one that leads out of it.
fn plain_path(name: &str) -> Option<String> {
    // The beginning of a path of Windows, with a disk or a server
    let bytes = name.as_bytes();
    let has_disk = bytes.len() > 1 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && matches!(bytes.get(2), None | Some(b'/' | b'\\'));
    if has_disk || name.starts_with("\\\\") || name.starts_with("//") || name.contains('\0') {
        return None;
    }
    let mut path = String::with_capacity(name.len());
    for part in name.split('/').filter(|p| !matches!(*p, "" | ".")) {
        // Windows would take "\" for "/"
        if part.split('\\').any(|p| p == "..") {
            return None;
        }
        if !path.is_empty() {
            path.push('/');
        }
        path.push_str(part);
    }
    Some(path)
}
