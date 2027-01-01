//! Everything that works on files and does not know about windows.

pub mod album;
pub mod archives;
pub mod backup;
pub mod book;
pub mod checksums;
pub mod clouds;
pub mod codepage;
pub mod commander;
pub mod conflicts;
pub mod connection;
pub mod copyto;
pub mod crypt;
pub mod diff;
pub mod disks;
pub mod documents;
pub mod export;
pub mod files;
pub mod folder;
pub mod git;
pub mod goto;
pub mod history;
pub mod lines;
pub mod links;
pub mod log;
pub mod manual;
pub mod metadata;
pub mod names;
pub mod naming;
pub mod parts;
pub mod patterns;
pub mod phone;
pub mod place;
pub mod places;
pub mod positions;
pub mod projects;
pub mod rename;
pub mod search;
pub mod share;
pub mod signature;
pub mod sites;
pub mod sizes;
pub mod spectrum;
pub mod store;
pub mod subtitles;
pub mod syntax;
pub mod text;
pub mod textfile;
pub mod theme;
pub mod transfer;
pub mod trash;
pub mod twins;
pub mod unsent;
pub mod update;
pub mod www;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

/// The link between work in the background and whoever waits for it: one side ends the work, the other one
/// tells how much is done.
#[derive(Clone, Default)]
pub struct Cancel {
    shared: Arc<Shared>,
    /// Its work is not a part of what the user waits for
    is_quiet: bool,
}

#[derive(Default)]
struct Shared {
    is_set: AtomicBool,
    done: AtomicU64,
    total: AtomicU64,
}

impl Cancel {
    pub fn cancel(&self) {
        self.shared.is_set.store(true, Ordering::Relaxed);
    }
    pub fn is_set(&self) -> bool {
        self.shared.is_set.load(Ordering::Relaxed)
    }
    pub fn check(&self) -> Result<()> {
        if self.is_set() { Err(Error::Cancelled) } else { Ok(()) }
    }
    /// How many bytes there are to do.
    pub fn expect(&self, bytes: u64) {
        self.shared.total.store(bytes, Ordering::Relaxed);
    }
    /// The same work once more from the beginning.
    pub fn restart(&self, bytes: u64) {
        self.shared.done.store(0, Ordering::Relaxed);
        self.expect(bytes);
    }
    pub fn advance(&self, bytes: usize) {
        if !self.is_quiet {
            self.shared.done.fetch_add(bytes as u64, Ordering::Relaxed);
        }
    }
    /// Stops together with this one, but does not count.
    pub fn quiet(&self) -> Cancel {
        Cancel { is_quiet: true, ..self.clone() }
    }
    /// How many bytes are done.
    pub fn done(&self) -> u64 {
        self.shared.done.load(Ordering::Relaxed)
    }
    /// From 0 to 100, or None while it is not known.
    pub fn percent(&self) -> Option<u64> {
        let total = self.shared.total.load(Ordering::Relaxed);
        (total > 0).then(|| (u128::from(self.shared.done.load(Ordering::Relaxed)) * 100 / u128::from(total)).min(100) as u64)
    }
}

/// Why something could not be done, in the language of the user.
#[derive(Debug)]
pub enum Error {
    Cancelled,
    Io(std::io::Error),
    Text(String),
}

pub type Result<T> = std::result::Result<T, Error>;

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            Error::Cancelled => f.write_str(text::t("Cancelled")),
            Error::Io(e) => f.write_str(&io_text(e)),
            Error::Text(t) => f.write_str(t),
        }
    }
}

/// Common errors in the language of the program, others in the words of the system, without the number that Rust adds.
fn io_text(e: &std::io::Error) -> String {
    use rustix::io::Errno;
    let known = match Errno::from_io_error(e) {
        Some(Errno::NOENT) => "It does not exist any more.",
        Some(Errno::ACCESS | Errno::PERM) => "You have no permission for that.",
        Some(Errno::NOSPC | Errno::DQUOT) => "The disk is full.",
        Some(Errno::ROFS) => "This disk is read-only.",
        Some(Errno::EXIST | Errno::NOTEMPTY) => "This name is already there.",
        Some(Errno::NAMETOOLONG) => "The name is too long.",
        Some(Errno::BUSY | Errno::TXTBSY) => "Another program is using it.",
        Some(Errno::IO | Errno::NOTCONN | Errno::TIMEDOUT | Errno::NODEV | Errno::STALE | Errno::HOSTUNREACH) => "The disk or the server does not answer.",
        _ => "",
    };
    if !known.is_empty() {
        return text::t(known).to_string();
    }
    let text = e.to_string();
    text.rsplit_once(" (os error").map_or(text.clone(), |(words, _)| words.to_string())
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Error::Io(e)
    }
}

impl From<rustix::io::Errno> for Error {
    fn from(e: rustix::io::Errno) -> Self {
        Error::Io(e.into())
    }
}

/// An error with a text of the program.
pub fn fail<T>(key: &'static str) -> Result<T> {
    Err(Error::Text(text::t(key).to_string()))
}
