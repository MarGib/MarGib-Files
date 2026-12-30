//! What a website needs from a server, the same for SFTP and FTP.

use super::ask::Ask;
use super::ask::Question;
use super::{ftp::Ftp, sftp::Sftp, shell::Shell};
use crate::log::{self, Area};
use crate::sites::Site;
use crate::text::{t, tf};
use crate::{Cancel, Error};
use std::ffi::{OsStr, OsString};
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

#[derive(Debug)]
pub enum Problem {
    Cancelled,
    /// The connection broke or was never made. Trying again can help
    Lost(String),
    /// The server did not accept the name or the password. Trying again could close the server for this computer
    Login,
    /// Somebody has to answer a question, and nobody is asked now
    NeedsUser,
    /// The key of the server is not the one from before
    KeyChanged,
    NotThere,
    Denied,
    /// A file cannot be put in the place of another one in one step
    NoSwap,
    /// The file on the server is not what it was when the user or the record saw it
    Changed,
    /// The file here changed while it was being sent
    Moving,
    /// It is replaced only when the user agrees that no copy of it stays
    TooLarge,
    /// The server speaks SSH but offers no SFTP
    NoSftp,
    /// In the words of the server
    Server(String),
    /// Something on this computer
    Here(Error),
}

pub type Result<T> = std::result::Result<T, Problem>;

impl Problem {
    /// Whether the same thing may work in a moment.
    pub fn is_passing(&self) -> bool {
        matches!(self, Problem::Lost(_))
    }

    /// Into the problem log. A mistyped password and the wish to stop are no problems.
    pub fn log(&self, area: Area, path: &Path) {
        let words = match self {
            Problem::Cancelled | Problem::Login | Problem::NeedsUser => return,
            Problem::Here(e) => return log::problem(area, Some(path), None, e),
            Problem::Lost(words) if !words.is_empty() => words.clone(),
            _ => self.to_string(),
        };
        let name = format!("{self:?}");
        log::error(area, name.split('(').next().unwrap_or_default(), &[("path", &path.to_string_lossy()), ("msg", &words)]);
    }
}

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        let text = match self {
            Problem::Cancelled => t("Cancelled"),
            Problem::Lost(_) => t("The server does not answer. Check the address, the port and the network."),
            Problem::Login => t("The server did not accept the user or the password."),
            Problem::NeedsUser => t("Sign in to go on sending."),
            Problem::KeyChanged => t(
                "The key of the server is not the same as before. Somebody may be pretending to be the server, or the company has changed the key. Ask the company before you connect.",
            ),
            Problem::NotThere => t("It does not exist any more."),
            Problem::Denied => t("You have no permission for that."),
            Problem::NoSwap => t("The server does not let a file be replaced safely."),
            Problem::Changed => t("Somebody has changed this file on the server."),
            Problem::Moving => t("The file was changing while it was being sent."),
            Problem::TooLarge => t("The file is too large to keep its earlier version here."),
            Problem::NoSftp => t("This server offers only SCP."),
            Problem::Server(words) => return f.write_str(&tf("The server refused: {0}", &[words])),
            Problem::Here(e) => return e.fmt(f),
        };
        f.write_str(text)
    }
}

impl From<Error> for Problem {
    fn from(e: Error) -> Self {
        if matches!(e, Error::Cancelled) { Problem::Cancelled } else { Problem::Here(e) }
    }
}

impl From<std::io::Error> for Problem {
    fn from(e: std::io::Error) -> Self {
        Problem::Here(e.into())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    File,
    Folder,
    /// Shown, but never entered or replaced
    Link,
    Other,
}

/// What a server tells about a file.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub name: OsString,
    pub kind: Kind,
    pub size: u64,
    /// By the clock of the server
    pub time: i64,
    /// The time has no seconds, and for old files not even hours
    pub is_rough: bool,
    /// The time to the second, where a list tells only a rough one and the server was asked for this file
    pub exact: Option<i64>,
    pub mode: Option<u32>,
}

/// Names that could lead out of a folder, or that the programs on the way cannot carry.
pub fn is_fit(name: &OsStr) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty() && bytes != b"." && bytes != b".." && !bytes.iter().any(|b| matches!(b, b'/' | b'\n' | b'\r' | 0))
}

/// A connection to a server. Every call waits for its answer, but not after the wish to stop.
pub trait Remote: Send + Sync {
    fn list(&self, folder: &Path, cancel: &Cancel) -> Result<Vec<Entry>>;

    /// Everything below a folder, with paths from there. `enter` says which entries are wanted; a folder that is not
    /// wanted stays closed. A folder that cannot be read is told as an error of its own.
    fn walk(&self, top: &Path, cancel: &Cancel, enter: &mut dyn FnMut(&Path, &Entry) -> bool) -> Result<Vec<PathBuf>> {
        let mut closed = Vec::new();
        let mut folders = vec![PathBuf::new()];
        while let Some(folder) = folders.pop() {
            let entries = match self.list(&if folder.as_os_str().is_empty() { top.to_path_buf() } else { top.join(&folder) }, cancel) {
                Err(Problem::Denied | Problem::NotThere | Problem::Server(_)) if !folder.as_os_str().is_empty() => {
                    closed.push(folder);
                    continue;
                }
                answer => answer?,
            };
            for entry in entries {
                let path = folder.join(&entry.name);
                if enter(&path, &entry) && entry.kind == Kind::Folder {
                    folders.push(path);
                }
            }
        }
        Ok(closed)
    }

    /// Without following a link. None when there is nothing.
    fn look(&self, path: &Path, cancel: &Cancel) -> Result<Option<Entry>>;
    fn fetch(&self, path: &Path, out: &mut dyn Write, cancel: &Cancel) -> Result<()>;
    /// Writes a file from the given place on. A new file can be read by nobody else.
    fn store(&self, from: &mut dyn Read, path: &Path, start: u64, cancel: &Cancel) -> Result<()>;
    /// Rights and time. A server that cannot set one of them is left as it is.
    fn dress(&self, path: &Path, mode: Option<u32>, time: Option<i64>, cancel: &Cancel) -> Result<()>;
    /// Only the rights, and a refusal is told.
    fn set_mode(&self, path: &Path, mode: u32, cancel: &Cancel) -> Result<()>;
    /// Puts a file in the place of another one.
    fn swap(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()>;
    /// Never replaces anything.
    fn rename(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()>;
    fn remove(&self, path: &Path, cancel: &Cancel) -> Result<()>;
    fn make_folder(&self, path: &Path, cancel: &Cancel) -> Result<()>;
    fn remove_folder(&self, path: &Path, cancel: &Cancel) -> Result<()>;
    /// How many files can be sent at a time
    fn lanes(&self) -> usize;
    fn is_open(&self) -> bool;
}

/// Servers that have refused SFTP since the program was started
static NO_SFTP: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// Whether the server has only a shell, so that panels cannot show it.
pub fn has_no_sftp(site: &Site) -> bool {
    NO_SFTP.lock().unwrap().contains(&site.address())
}

/// Asks a server that the system could not open. Nobody is asked anything.
pub fn lacks_sftp(site: &Site, password: Option<String>) -> bool {
    has_no_sftp(site) || {
        let is_so = matches!(Sftp::connect(site, password, Arc::new(|_| None), &Cancel::default()), Err(Problem::NoSftp));
        if is_so {
            NO_SFTP.lock().unwrap().push(site.address());
        }
        is_so
    }
}

/// Asks nothing twice: what is wrong once is wrong.
pub fn connect(site: &Site, password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Arc<dyn Remote>> {
    if site.protocol != "SFTP" {
        return Ok(Arc::new(Ftp::connect(site, password, ask, cancel)?));
    }
    let known = Arc::new(Mutex::new(password));
    let password = || known.lock().unwrap().clone();
    let ask: Ask = {
        let known = known.clone();
        Arc::new(move |question| {
            let is_password = question == Question::Password;
            let answer = ask(question)?;
            if is_password {
                *known.lock().unwrap() = Some(answer.clone());
            }
            Some(answer)
        })
    };
    if !has_no_sftp(site) {
        match Sftp::connect(site, password(), ask.clone(), cancel) {
            Err(Problem::NoSftp) => NO_SFTP.lock().unwrap().push(site.address()),
            answer => return Ok(Arc::new(answer?)),
        }
    }
    Ok(Arc::new(Shell::connect(site, password(), ask, cancel)?))
}
