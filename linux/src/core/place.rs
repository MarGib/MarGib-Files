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
    /// The bytes of files. The place chooses their order, because some have to be read from the beginning every time.
    fn contents(&self, folder: &Folder, items: &[u32], cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()>;
    /// Why something cannot be done here
    fn refuses(&self, wish: Wish) -> Option<&'static str>;
    /// The size of a folder with everything below it
    fn size(&self, path: &Path, cancel: &Cancel) -> Result<i64>;
    fn space(&self, path: &Path, cancel: &Cancel) -> Option<Space>;
    /// Files of this size and kind are read without asking, to be looked at
    fn is_quick(&self, size: i64, kind: Kind) -> bool;
    /// The panel offers its filters for photos and films
    fn is_media(&self, _path: &Path) -> bool {
        false
    }
    /// The next reading asks for everything anew
    fn forget(&self) {}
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
    PLACES.read().unwrap().iter().find(|p| OsStr::new(p.key()) == key).cloned()
}
