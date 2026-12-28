//! Photos and films from a phone, a camera or a memory card.
//!
//! What the device sends is written down in a journal together with its sums, so the work goes on in the middle of
//! a file after a loose cable or a restart of the computer, and the copies can be read again and compared.

pub mod choice;
pub mod date;
pub mod erase;
pub mod gvfs;
pub mod import;
pub mod journal;
pub mod line;
pub mod order;
pub mod place;
pub mod plan;
pub mod scan;
mod settled;
pub mod target;
pub mod task;
pub mod there;
pub mod usb;

use gtk::gio;
use std::io::Read;

/// The only switch for deleting files from a phone. It stays off until that was tried with made-up files on a real
/// phone. Without it nothing is deleted and nothing in the program or its Help speaks of it.
pub const DELETES: bool = false;

/// One file on the phone. The path begins with its storage and never changes; the numbers inside of the phone do.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Item {
    pub path: String,
    pub size: u64,
    /// Seconds, 0 when it is not known
    pub modified: i64,
}

impl Item {
    pub fn name(&self) -> &str {
        self.path.rsplit('/').next().unwrap_or(&self.path)
    }

    pub fn folder(&self) -> &str {
        self.path.rsplit_once('/').map_or("", |(folder, _)| folder)
    }
}

/// What a folder of the phone holds.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub name: String,
    pub is_folder: bool,
    pub size: u64,
    pub modified: i64,
}

/// Why the phone cannot be read now.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Away {
    Missing,
    /// It is there and shows nothing: locked, or nobody allowed this computer to read it
    Locked,
    Busy,
    /// It answers nothing any more, and only a loose cable helps
    Frozen,
}

#[derive(Debug)]
pub enum Trouble {
    Cancelled,
    Away(Away),
    /// The call did not come back in time
    Silent,
    /// Only this file
    File(String),
    Target(std::io::Error),
}

impl From<std::io::Error> for Trouble {
    fn from(e: std::io::Error) -> Self {
        Trouble::Target(e)
    }
}

pub type Tried<T> = std::result::Result<T, Trouble>;

/// A device that can be connected again and again. Tests bring their own one that breaks.
pub trait Phone: Send + Sync {
    fn connect(&self, stop: &gio::Cancellable) -> Tried<Box<dyn Session>>;
    /// Photos are changed on the way to the computer, so their sizes differ from the promised ones
    fn converts(&self) -> bool {
        false
    }
    /// A new number with every connection of the cable, 0 without it. None when nobody watches the cable.
    fn cable(&self) -> Option<u32> {
        None
    }
    /// A single file can be deleted, and nothing else goes with it
    fn may_delete(&self) -> bool {
        false
    }
    /// Opening a file brings all of it at once, which takes long for a film
    fn opens_whole(&self) -> bool {
        false
    }
}

/// One conversation with the device. It is held by a single thread. `stop` ends a call that does not come back.
pub trait Session {
    fn folder(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Vec<Entry>>;
    /// Whether the phone has been here all the time since the conversation began. When it goes away in the middle of
    /// a list, the system gives the beginning of the list and no error.
    fn stayed(&mut self, stop: &gio::Cancellable) -> Tried<()>;
    /// The file that is read or deleted under this path. None when there is none.
    fn look(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Option<Entry>>;
    fn open(&mut self, path: &str, at: u64, stop: &gio::Cancellable) -> Tried<Box<dyn Read>>;
    fn delete(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<()>;
    /// Free and all bytes of the storage with the path
    fn space(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Option<(u64, u64)>>;
}
