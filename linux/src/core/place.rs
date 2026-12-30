//! Folders that are on no disk of this computer, such as a phone. A panel shows them like any other folder and asks
//! the place what it can do, never what it is.
//!
//! Paths in a place begin with its key, which has a colon and no slash before it: `phone:…/DCIM/Camera`. They are
//! never handed to the system.

use crate::disks::Space;
use crate::folder::Folder;
use crate::theme::Kind;
use crate::{Cancel, Result};
use std::borrow::Cow;
use std::ffi::OsStr;
use std::io::Read;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

/// What someone may want to do with files.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Wish {
    /// Put files in, or change them
    Write,
    Move,
    Rename,
    Delete,
    NewFolder,
    /// Give a file to work that needs it on a disk
    RealPath,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Likeness {
    Same,
    /// The same text, but with other line ends
    LineEnds,
    Different,
}

pub trait Place: Send + Sync {
    /// The first part of all its paths
    fn key(&self) -> &str;
    /// The name at the top
    fn name(&self) -> String;
    /// The folder above, which may lie outside of the place
    fn above(&self, path: &Path) -> Option<PathBuf>;
    /// The text for the last part of a path
    fn title<'a>(&self, name: &'a OsStr) -> Cow<'a, str> {
        name.to_string_lossy()
    }
    /// Reads a folder in the background. The number of files found so far goes to `done`.
    fn read(&self, path: &Path, hidden: bool, cancel: &Cancel, done: &dyn Fn(usize)) -> Folder;
    /// All files below a folder, when that costs next to nothing
    fn read_flat(&self, _path: &Path, _hidden: bool, _cancel: &Cancel) -> Option<Folder> {
        None
    }
    /// Everything below some paths of the place with their folders, to be copied. Names are given as they are, whatever
    /// they are.
    fn everything(&self, _paths: &[PathBuf], _cancel: &Cancel) -> Result<Folder> {
        Err(rustix::io::Errno::OPNOTSUPP.into())
    }
    /// The bytes of files. The place chooses their order, because some have to be read from the beginning every time.
    fn contents(&self, folder: &Folder, items: &[u32], cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()>;
    /// Why something cannot be done here
    fn refuses(&self, wish: Wish) -> Option<&'static str>;
    /// The size of a folder with everything below it
    fn size(&self, path: &Path, cancel: &Cancel) -> Result<i64>;
    fn space(&self, path: &Path, cancel: &Cancel) -> Option<Space>;
    /// Files of this size and kind are read without asking, to be looked at
    fn is_quick(&self, path: &Path, size: i64, kind: Kind) -> bool;
    /// The panel offers its filters for photos and films
    fn is_media(&self, _path: &Path) -> bool {
        false
    }
    /// Reading takes no longer than from a disk
    fn is_near(&self) -> bool {
        false
    }
    /// A line above the list about what is shown: its beginning stands out
    fn note(&self) -> Option<(String, String)> {
        None
    }
    /// The same for files with the same content. Nothing when only dates and sizes can be compared.
    fn mark_of(&self, _path: &Path) -> Option<String> {
        None
    }
    /// Compares the content of a file that has a mark with a file on a disk.
    fn compare(&self, _path: &Path, _file: &Path, _cancel: &Cancel) -> Result<Likeness> {
        Ok(Likeness::Different)
    }
    /// The ordinary folder to show when what the place stands for is gone
    fn instead(&self, _path: &Path) -> Option<PathBuf> {
        None
    }
    /// The next reading asks for everything anew
    fn forget(&self) {}
}

/// Where files of places lie while somebody looks at them. It is emptied when the program starts and ends.
pub fn cache() -> PathBuf {
    gtk::glib::user_cache_dir().join("margib-files/phone")
}

/// A new folder there, which nobody else can look into.
pub fn cache_folder(name: &str) -> Result<PathBuf> {
    let folder = cache().join(name);
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&folder)?;
    Ok(folder)
}

static PLACES: RwLock<Vec<Arc<dyn Place>>> = RwLock::new(Vec::new());

pub fn add(place: Arc<dyn Place>) {
    PLACES.write().unwrap().push(place);
}

/// The place that a path leads into.
pub fn of(path: &Path) -> Option<Arc<dyn Place>> {
    if path.is_absolute() {
        return None;
    }
    let key = path.components().next()?.as_os_str();
    let find = || PLACES.read().unwrap().iter().find(|p| OsStr::new(p.key()) == key).cloned();
    find().or_else(|| {
        // Another thread may add the same one, and then the first counts
        let key = key.to_str()?;
        crate::git::past::from_key(key).or_else(|| crate::archives::place::from_key(key)).map(add)?;
        find()
    })
}
