//! What was copied, with the sums of what the phone sent. Lines are only added, each after the disk confirmed the
//! data it speaks about, so the work goes on after a power cut. An unfinished last line is passed over.

use super::Item;
use crate::store;
use openssl::sha::Sha256;
use std::collections::HashMap;
use std::fs::{File, OpenOptions};
use std::io::{Read, Result, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use tinyjson::JsonValue;

/// Files are compared and continued in pieces of this size.
pub const CHUNK: usize = 8 << 20;

pub type Sum = [u8; 32];

/// The sum of a whole file is made of the sums of its pieces and of its size.
pub fn print_of(sums: &[Sum], size: u64) -> Sum {
    let mut hash = Sha256::new();
    sums.iter().for_each(|s| hash.update(s));
    hash.update(&size.to_be_bytes());
    hash.finish()
}

fn hex(sum: &Sum) -> String {
    sum.iter().map(|b| format!("{b:02x}")).collect()
}

fn from_hex(text: &str) -> Option<Sum> {
    let mut sum = [0; 32];
    if text.len() != 64 || !text.is_ascii() {
        return None;
    }
    for (i, byte) in sum.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(sum)
}

/// What the whole task is about. `memo` holds the choice of the user in the words of the window.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Head {
    pub phone: String,
    pub phone_name: String,
    /// The disk with the copies by its own number, see [`super::target::Disk::volume`]
    pub volume: String,
    pub target: PathBuf,
    /// The same path without the place where the disk was attached
    pub inside: Option<PathBuf>,
    pub started: i64,
    pub memo: String,
}

/// What became of a file.
#[derive(Clone, Debug, Default, PartialEq)]
pub enum State {
    #[default]
    Waiting,
    /// The path inside of the target, written just before the file gets it
    Copied(String),
    /// There was such a file already, and nothing is known about its content
    Found(String),
    /// Another file has the same content, so it was not written again
    Same(String),
    Failed(String),
    /// Only written down before the phone is asked
    Deleting(String),
    Deleted(String),
}

impl State {
    /// The path of the copy inside of the target.
    pub fn place(&self) -> Option<&str> {
        match self {
            State::Copied(p) | State::Found(p) | State::Same(p) | State::Deleting(p) | State::Deleted(p) => Some(p),
            State::Waiting | State::Failed(_) => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Record {
    pub item: Item,
    /// Sums of the pieces as the phone sent them
    pub sums: Vec<Sum>,
    /// How much really came; differs from the promised size when an iPhone converts
    pub length: Option<u64>,
    pub state: State,
}

impl Record {
    pub fn print(&self) -> Option<Sum> {
        self.length.map(|l| print_of(&self.sums, l))
    }
}

#[derive(Debug)]
pub struct Journal {
    pub path: PathBuf,
    pub head: Head,
    pub files: Vec<Record>,
    pub is_finished: bool,
    /// The user ended it, so it does not begin again by itself
    pub is_stopped: bool,
    out: Option<File>,
}

type Object = HashMap<String, JsonValue>;

fn object<const N: usize>(pairs: [(&str, JsonValue); N]) -> Object {
    pairs.into_iter().map(|(k, v)| (k.to_string(), v)).collect()
}

fn text(value: impl Into<String>) -> JsonValue {
    JsonValue::from(value.into())
}

fn number(value: impl TryInto<i64>) -> JsonValue {
    JsonValue::from(value.try_into().unwrap_or(0) as f64)
}

fn get_text(line: &Object, key: &str) -> Option<String> {
    line.get(key)?.get::<String>().cloned()
}

fn get_number(line: &Object, key: &str) -> Option<i64> {
    line.get(key)?.get::<f64>().map(|n| *n as i64)
}

pub fn folder() -> PathBuf {
    store::state_path("phone")
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

fn line_of(n: usize, state: &State) -> Object {
    let (kind, key, value) = match state {
        State::Waiting => ("waiting", "why", ""),
        State::Copied(to) => ("copied", "to", to.as_str()),
        State::Found(to) => ("found", "to", to.as_str()),
        State::Same(to) => ("same", "to", to.as_str()),
        State::Deleting(to) => ("deleting", "to", to.as_str()),
        State::Deleted(to) => ("deleted", "to", to.as_str()),
        State::Failed(why) => ("failed", "why", why.as_str()),
    };
    object([("k", text(kind)), ("n", number(n as i64)), (key, text(value))])
}

impl Journal {
    /// For work that could not even begin.
    pub(super) fn empty() -> Self {
        Journal { path: PathBuf::new(), head: Head::default(), files: Vec::new(), is_finished: false, is_stopped: false, out: None }
    }

    pub fn create(folder: &Path, mut head: Head, items: &[Item]) -> Result<Self> {
        std::fs::create_dir_all(folder)?;
        head.started = now();
        let mut n = 0;
        let (path, out) = loop {
            let path = folder.join(format!("{}-{n}.jsonl", head.started));
            match OpenOptions::new().append(true).create_new(true).open(&path) {
                Ok(out) => break (path, out),
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => n += 1,
                Err(e) => return Err(e),
            }
        };
        let mut journal = Journal { path, head, files: Vec::new(), is_finished: false, is_stopped: false, out: Some(out) };
        let h = &journal.head;
        let mut line = object([
            ("k", text("head")),
            ("version", number(1)),
            ("phone", text(&h.phone)),
            ("name", text(&h.phone_name)),
            ("volume", text(&h.volume)),
            ("target", text(h.target.to_string_lossy())),
            ("started", number(h.started)),
            ("memo", text(&h.memo)),
        ]);
        if let Some(inside) = &h.inside {
            line.insert("inside".into(), text(inside.to_string_lossy()));
        }
        let mut lines = vec![line];
        lines.extend(items.iter().map(|i| object([("k", text("file")), ("path", text(&i.path)), ("size", number(i.size as i64)), ("modified", number(i.modified))])));
        // The number of files tells whether the list is whole
        lines.push(object([("k", text("listed")), ("count", number(items.len() as i64))]));
        journal.add(&lines)?;
        std::fs::write(journal.mark(), "")?;
        journal.files = items.iter().map(|i| Record { item: i.clone(), sums: Vec::new(), length: None, state: State::Waiting }).collect();
        Ok(journal)
    }

    /// Only the first line.
    pub fn head_of(path: &Path) -> Option<Head> {
        let mut line = String::new();
        std::io::BufRead::read_line(&mut std::io::BufReader::new(File::open(path).ok()?), &mut line).ok()?;
        let mut journal = Journal::empty();
        journal.take(line.parse::<JsonValue>().ok()?.get::<Object>()?)?;
        Some(journal.head).filter(|h| !h.phone.is_empty())
    }

    /// None when it is not a journal, or when its list of files was not finished.
    pub fn open(path: &Path) -> Option<Self> {
        let mut bytes = Vec::new();
        let mut file = File::open(path).ok()?;
        file.read_to_end(&mut bytes).ok()?;
        let mut journal = Journal { path: path.into(), ..Journal::empty() };
        let mut is_listed = false;
        for line in bytes.split(|b| *b == b'\n') {
            let Some(line) = std::str::from_utf8(line).ok().and_then(|l| l.parse::<JsonValue>().ok()) else { continue };
            if let Some(line) = line.get::<Object>() {
                is_listed |= journal.take(line).unwrap_or(false);
            }
        }
        is_listed.then_some(journal)
    }

    /// True for the line that ends the list of files.
    fn take(&mut self, line: &Object) -> Option<bool> {
        let kind = get_text(line, "k")?;
        match kind.as_str() {
            "head" => {
                self.head = Head {
                    phone: get_text(line, "phone")?,
                    phone_name: get_text(line, "name")?,
                    volume: get_text(line, "volume")?,
                    target: get_text(line, "target")?.into(),
                    inside: get_text(line, "inside").map(PathBuf::from),
                    started: get_number(line, "started")?,
                    memo: get_text(line, "memo")?,
                };
                return Some(false);
            }
            "file" => {
                let item = Item { path: get_text(line, "path")?, size: get_number(line, "size")? as u64, modified: get_number(line, "modified")? };
                self.files.push(Record { item, sums: Vec::new(), length: None, state: State::Waiting });
                return Some(false);
            }
            "listed" => return Some(get_number(line, "count")? as usize == self.files.len()),
            "finished" => {
                self.is_finished = true;
                return Some(false);
            }
            "stopped" | "begun" => {
                self.is_stopped = kind == "stopped";
                self.is_finished = false;
                return Some(false);
            }
            _ => {}
        }
        let record = self.files.get_mut(usize::try_from(get_number(line, "n")?).ok()?)?;
        let to = get_text(line, "to");
        match kind.as_str() {
            "sums" => {
                record.sums.truncate(get_number(line, "from")? as usize);
                if record.sums.len() != get_number(line, "from")? as usize {
                    return None;
                }
                for sum in line.get("sums")?.get::<Vec<JsonValue>>()? {
                    record.sums.push(from_hex(sum.get::<String>()?)?);
                }
                record.length = get_number(line, "length").map(|l| l as u64);
            }
            // The phone has another file under this path now
            "changed" => {
                record.item.size = get_number(line, "size")? as u64;
                record.item.modified = get_number(line, "modified")?;
                record.sums.clear();
                record.length = None;
                record.state = State::Waiting;
            }
            "copied" => record.state = State::Copied(to?),
            "found" => record.state = State::Found(to?),
            "same" => record.state = State::Same(to?),
            "deleting" => record.state = State::Deleting(to?),
            "deleted" => record.state = State::Deleted(to?),
            "failed" => record.state = State::Failed(get_text(line, "why")?),
            "waiting" => record.state = State::Waiting,
            _ => {}
        }
        Some(false)
    }

    fn add(&mut self, lines: &[Object]) -> Result<()> {
        let mut bytes = String::new();
        for line in lines {
            bytes += &JsonValue::from(line.clone()).stringify().map_err(std::io::Error::other)?;
            bytes.push('\n');
        }
        if self.out.is_none() {
            let mut out = OpenOptions::new().read(true).append(true).open(&self.path)?;
            // An unfinished line must not swallow the next one
            if out.seek(SeekFrom::End(0))? > 0 {
                out.seek(SeekFrom::End(-1))?;
                let mut last = [0];
                out.read_exact(&mut last)?;
                if last != *b"\n" {
                    bytes.insert(0, '\n');
                }
            }
            self.out = Some(out);
        }
        let Some(out) = &mut self.out else { return Ok(()) };
        let written = out.write_all(bytes.as_bytes()).and_then(|()| out.sync_data());
        if written.is_err() {
            // Half of a line may be there
            self.out = None;
        }
        written
    }

    /// Sums of pieces that the disk has confirmed. `length` comes with the last ones.
    pub fn add_sums(&mut self, n: usize, from: usize, sums: &[Sum], length: Option<u64>) -> Result<()> {
        let list: Vec<JsonValue> = sums.iter().map(|s| text(hex(s))).collect();
        let mut line = object([("k", text("sums")), ("n", number(n as i64)), ("from", number(from as i64)), ("sums", JsonValue::from(list))]);
        if let Some(length) = length {
            line.insert("length".into(), number(length as i64));
        }
        self.add(&[line])?;
        let record = &mut self.files[n];
        record.sums.truncate(from);
        record.sums.extend_from_slice(sums);
        record.length = length;
        Ok(())
    }

    pub fn change(&mut self, n: usize, item: Item) -> Result<()> {
        self.add(&[object([("k", text("changed")), ("n", number(n as i64)), ("size", number(item.size as i64)), ("modified", number(item.modified))])])?;
        self.files[n] = Record { item, sums: Vec::new(), length: None, state: State::Waiting };
        Ok(())
    }

    pub fn set(&mut self, n: usize, state: State) -> Result<()> {
        self.set_all(vec![(n, state)])
    }

    /// Several files at once, because the disk confirms every call.
    pub fn set_all(&mut self, states: Vec<(usize, State)>) -> Result<()> {
        if states.is_empty() {
            return Ok(());
        }
        let lines: Vec<Object> = states.iter().map(|(n, state)| line_of(*n, state)).collect();
        self.add(&lines)?;
        for (n, state) in states {
            self.files[n].state = state;
        }
        Ok(())
    }

    /// A small file next to the journal while the work is not done. Journals can be long, so the start of the
    /// program looks only at these.
    fn mark(&self) -> PathBuf {
        self.path.with_extension("open")
    }

    pub fn finish(&mut self) -> Result<()> {
        self.add(&[object([("k", text("finished"))])])?;
        let _ = std::fs::remove_file(self.mark());
        self.is_finished = true;
        Ok(())
    }

    /// The user ended the work, or goes on with it.
    pub fn stop(&mut self, is_stopped: bool) -> Result<()> {
        self.add(&[object([("k", text(if is_stopped { "stopped" } else { "begun" }))])])?;
        std::fs::write(self.mark(), if is_stopped { "stopped" } else { "" })?;
        (self.is_stopped, self.is_finished) = (is_stopped, false);
        Ok(())
    }
}

/// Work that is not done: its journal, and whether the user ended it.
pub fn unfinished(folder: &Path) -> Vec<(PathBuf, bool)> {
    let marks = std::fs::read_dir(folder).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|e| e == "open"));
    marks.map(|m| (m.with_extension("jsonl"), std::fs::read(&m).is_ok_and(|t| t == b"stopped"))).collect()
}

/// All journals of this computer, the newest first.
pub fn all(folder: &Path) -> Vec<Journal> {
    let files = std::fs::read_dir(folder).into_iter().flatten().flatten().map(|e| e.path());
    let mut list: Vec<Journal> = files.filter(|p| p.extension().is_some_and(|e| e == "jsonl")).filter_map(|p| Journal::open(&p)).collect();
    list.sort_by_key(|j| std::cmp::Reverse(j.head.started));
    list
}

/// A copy that was made earlier, with the sum of what the phone sent.
#[derive(Clone, Debug, PartialEq)]
pub struct Known {
    pub volume: String,
    pub path: PathBuf,
    pub sums: Vec<Sum>,
    pub length: u64,
}

/// What the journals know about the files of one phone.
#[derive(Default)]
pub struct History {
    copies: HashMap<Item, Vec<Known>>,
}

impl History {
    pub fn of(journals: &[Journal], phone: &str) -> Self {
        let mut copies: HashMap<Item, Vec<Known>> = HashMap::new();
        for journal in journals.iter().filter(|j| j.head.phone == phone) {
            for record in &journal.files {
                let (Some(place), Some(length)) = (record.state.place(), record.length) else { continue };
                let known = Known { volume: journal.head.volume.clone(), path: journal.head.target.join(place), sums: record.sums.clone(), length };
                let list = copies.entry(record.item.clone()).or_default();
                if !list.iter().any(|k| k.volume == known.volume && k.path == known.path) {
                    list.push(known);
                }
            }
        }
        History { copies }
    }

    pub fn copies(&self, item: &Item) -> &[Known] {
        self.copies.get(item).map_or(&[], Vec::as_slice)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cut_journal_is_read_up_to_its_last_whole_line() {
        let folder = std::env::temp_dir().join(format!("margib-journal-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        let items: Vec<Item> = (0..3).map(|i| Item { path: format!("DCIM/ż \"{i}\"\n.jpg"), size: 5_000_000_000 + i, modified: 1_700_000_000 }).collect();
        let head = Head { phone: "serial".into(), volume: "disk".into(), target: "/a b".into(), ..Default::default() };
        let mut journal = Journal::create(&folder, head, &items).unwrap();
        journal.add_sums(1, 0, &[[1; 32], [2; 32]], None).unwrap();
        journal.add_sums(1, 1, &[[3; 32]], Some(items[1].size)).unwrap();
        journal.set(1, State::Copied("2026/a.jpg".into())).unwrap();
        journal.set(2, State::Failed("no".into())).unwrap();
        let whole = std::fs::read(&journal.path).unwrap();
        let read = Journal::open(&journal.path).unwrap();
        assert_eq!((&read.head, &read.files), (&journal.head, &journal.files));
        assert_eq!(read.files[1].sums, [[1; 32], [3; 32]]);
        assert_eq!(History::of(&[read], "serial").copies(&items[1])[0].path, Path::new("/a b/2026/a.jpg"));
        // Cut at every byte it is either the state before a line or after it, and new lines can be added
        let listed = whole.windows(8).position(|w| w == b"\"listed\"").unwrap();
        for cut in listed + 40..whole.len() {
            std::fs::write(&journal.path, &whole[..cut]).unwrap();
            let mut read = Journal::open(&journal.path).unwrap();
            read.set(0, State::Found("x".into())).unwrap();
            let again = Journal::open(&journal.path).unwrap();
            assert_eq!(again.files, read.files, "cut at {cut}");
        }
        std::fs::write(&journal.path, &whole[..listed]).unwrap();
        assert!(Journal::open(&journal.path).is_none());
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
