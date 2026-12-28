//! Phones and cameras as the system shows them (GVfs), and ordinary folders in the same way.

use super::usb;
use super::{Away, Entry, Phone, Session, Tried, Trouble};
use gtk::prelude::*;
use gtk::{gio, glib};
use std::collections::BTreeSet;
use std::io::Read;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};

const WHAT: &str = "standard::name,standard::type,standard::size,time::modified";
const NO_LINKS: gio::FileQueryInfoFlags = gio::FileQueryInfoFlags::NOFOLLOW_SYMLINKS;

/// What to copy from: the address of a phone, or of any folder.
#[derive(Clone)]
pub struct Device {
    pub address: String,
    pub is_phone: bool,
    /// A new number with every connection of the cable, 0 without it. The window keeps it.
    pub cable: Arc<AtomicU32>,
}

struct Attached {
    root: gio::File,
    /// What was on the cables when the conversation began
    cables: Option<BTreeSet<String>>,
}

struct Stream {
    from: gio::FileInputStream,
    stop: gio::Cancellable,
}

fn trouble(e: glib::Error) -> Trouble {
    match e.kind::<gio::IOErrorEnum>() {
        Some(gio::IOErrorEnum::Cancelled | gio::IOErrorEnum::TimedOut) => Trouble::Silent,
        Some(gio::IOErrorEnum::NotMounted | gio::IOErrorEnum::Closed | gio::IOErrorEnum::HostNotFound) => Trouble::Away(Away::Missing),
        Some(gio::IOErrorEnum::Busy) => Trouble::Away(Away::Busy),
        _ => Trouble::File(e.message().to_string()),
    }
}

impl Phone for Device {
    fn connect(&self, stop: &gio::Cancellable) -> Tried<Box<dyn Session>> {
        let mut attached = Attached { root: gio::File::for_uri(&self.address), cables: self.is_phone.then(usb::connections) };
        if !self.is_phone {
            return if attached.root.query_exists(Some(stop)) { Ok(Box::new(attached)) } else { Err(Trouble::Away(Away::Missing)) };
        }
        if self.cable.load(Ordering::Relaxed) == 0 {
            return Err(Trouble::Away(Away::Missing));
        }
        // After the cable was loose, the system has to attach the phone anew
        let context = glib::MainContext::new();
        let mount =
            || context.block_on(gio::CancellableFuture::new(attached.root.mount_enclosing_volume_future(gio::MountMountFlags::NONE, None::<&gio::MountOperation>), stop.clone()));
        match context.with_thread_default(mount) {
            Ok(Ok(Err(e))) if e.matches(gio::IOErrorEnum::Busy) => return Err(Trouble::Away(Away::Busy)),
            Ok(Err(_)) => return Err(Trouble::Silent),
            _ => {}
        }
        // A locked phone is there, but shows nothing
        match attached.folder("", stop) {
            Ok(list) if list.iter().any(|e| e.is_folder) => Ok(Box::new(attached)),
            Err(Trouble::Silent) => Err(Trouble::Silent),
            Err(Trouble::Away(Away::Busy)) => Err(Trouble::Away(Away::Busy)),
            _ => Err(Trouble::Away(Away::Locked)),
        }
    }

    fn converts(&self) -> bool {
        self.address.starts_with("gphoto2://") || self.address.starts_with("afc://")
    }

    fn cable(&self) -> Option<u32> {
        self.is_phone.then(|| self.cable.load(Ordering::Relaxed))
    }

    /// Only Android. Photos of an iPhone may be in the cloud of its owner, and would disappear from there too.
    fn may_delete(&self) -> bool {
        super::DELETES && self.is_phone && self.address.starts_with("mtp://")
    }

    fn opens_whole(&self) -> bool {
        self.address.starts_with("gphoto2://")
    }
}

impl Attached {
    fn file(&self, path: &str) -> gio::File {
        path.split('/').filter(|p| !p.is_empty()).fold(self.root.clone(), |folder, name| folder.child(name))
    }

    /// An error of one file, or of the whole phone.
    fn sort_out(&self, e: glib::Error, stop: &gio::Cancellable) -> Trouble {
        match trouble(e) {
            Trouble::File(_) if !stop.is_cancelled() && !self.root.query_exists(Some(stop)) => Trouble::Away(Away::Missing),
            other => other,
        }
    }
}

fn entry(info: &gio::FileInfo) -> Entry {
    Entry {
        name: info.name().to_string_lossy().into_owned(),
        is_folder: info.file_type() == gio::FileType::Directory,
        size: info.size().max(0) as u64,
        modified: info.attribute_uint64("time::modified") as i64,
    }
}

impl Session for Attached {
    fn folder(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Vec<Entry>> {
        let read = || -> Result<Vec<Entry>, glib::Error> {
            let list = self.file(path).enumerate_children(WHAT, NO_LINKS, Some(stop))?;
            let mut entries = Vec::new();
            for info in list {
                let info = info?;
                // Links and devices are no photos
                if matches!(info.file_type(), gio::FileType::Regular | gio::FileType::Directory) {
                    entries.push(entry(&info));
                }
            }
            Ok(entries)
        };
        read().map_err(|e| self.sort_out(e, stop))
    }

    fn stayed(&mut self, stop: &gio::Cancellable) -> Tried<()> {
        if self.cables.is_none() {
            return Ok(());
        }
        // Its storages are asked from the phone itself. A phone that has gone has none, and one that was away and is
        // back has another number on the cable.
        let storages = self.folder("", stop)?;
        let has_storage = storages.iter().any(|e| e.is_folder);
        let same_cable = self.cables.as_ref().is_some_and(|before| before.is_subset(&usb::connections()));
        if has_storage && same_cable { Ok(()) } else { Err(Trouble::Away(Away::Missing)) }
    }

    /// Asks for one file only: a folder with thousands of photos takes minutes.
    fn look(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Option<Entry>> {
        match self.file(path).query_info(WHAT, NO_LINKS, Some(stop)) {
            Ok(info) => Ok(Some(entry(&info))),
            Err(e) if e.matches(gio::IOErrorEnum::NotFound) => match self.sort_out(e, stop) {
                Trouble::File(_) => Ok(None),
                other => Err(other),
            },
            Err(e) => Err(self.sort_out(e, stop)),
        }
    }

    fn open(&mut self, path: &str, at: u64, stop: &gio::Cancellable) -> Tried<Box<dyn Read>> {
        let open = || self.file(path).read(Some(stop)).map(|from| Stream { from, stop: stop.clone() }).map_err(|e| self.sort_out(e, stop));
        let mut stream = open()?;
        if at > 0 && stream.from.seek(at as i64, glib::SeekType::Set, Some(stop)).is_err() {
            // Some phones read only from the beginning
            stream = open()?;
            let skipped = std::io::copy(&mut (&mut stream).take(at), &mut std::io::sink()).map_err(|e| Trouble::File(e.to_string()))?;
            if skipped < at {
                return Ok(Box::new(std::io::empty()));
            }
        }
        Ok(Box::new(stream))
    }

    fn delete(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<()> {
        self.file(path).delete(Some(stop)).map_err(|e| self.sort_out(e, stop))
    }

    fn space(&mut self, path: &str, stop: &gio::Cancellable) -> Tried<Option<(u64, u64)>> {
        let info = self.file(path).query_filesystem_info("filesystem::free,filesystem::size", Some(stop)).map_err(|e| self.sort_out(e, stop))?;
        let total = info.attribute_uint64("filesystem::size");
        Ok((total > 0).then(|| (info.attribute_uint64("filesystem::free"), total)))
    }
}

impl Read for Stream {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        self.from.read(buffer, Some(&self.stop)).map_err(|e| std::io::Error::other(e.message().to_string()))
    }
}
