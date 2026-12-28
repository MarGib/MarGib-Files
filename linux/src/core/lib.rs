//! Everything that works on files and does not know about windows.

pub mod archive;
pub mod checksums;
pub mod disks;
pub mod files;
pub mod folder;
pub mod history;
pub mod lines;
pub mod names;
pub mod rename;
pub mod search;
pub mod sizes;
pub mod store;
pub mod syntax;
pub mod text;
pub mod textfile;
pub mod theme;
pub mod transfer;
pub mod trash;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

/// Tells work in the background that nobody waits for it any more.
#[derive(Clone, Default)]
pub struct Cancel(Arc<AtomicBool>);

impl Cancel {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }
    pub fn is_set(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
    pub fn check(&self) -> Result<()> {
        if self.is_set() { Err(Error::Cancelled) } else { Ok(()) }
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

/// The words of the system, without the number that Rust adds.
fn io_text(e: &std::io::Error) -> String {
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
