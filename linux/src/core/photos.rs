//! Copies photos from a phone, a camera or a memory card. The system reads the phones (GVfs).
//!
//! Photos that are already there are skipped. When the cable comes loose or the phone locks itself, it waits and
//! goes on in the middle of the same file. A photo with the same name as another one gets a number.

use crate::disks;
use crate::files::rename;
use crate::names::{grouped, size_text};
use crate::text::{t, tf};
use crate::{Error, Result};
use gtk::prelude::*;
use gtk::{gio, glib};
use std::fs::{self, File, OpenOptions};
use std::io::{Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread::sleep;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const ATTEMPTS: u32 = 3;
const FOLDERS: [&str; 3] = ["dcim", "pictures", "movies"];
const EXTENSIONS: [&str; 28] = [
    "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif", "tif", "tiff", "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "raf", "mp4", "mov", "m4v", "3gp", "avi",
    "mkv", "mts", "m2ts", "webm",
];

/// Something that photos come from: a phone, or any folder.
#[derive(Clone)]
pub struct Source {
    pub address: String,
    pub is_phone: bool,
    /// Whether the phone is on its cable. The window keeps this true or false.
    pub is_connected: Arc<AtomicBool>,
}

#[derive(Clone, Default)]
pub struct Progress {
    pub percent: f64,
    pub text: String,
    /// The import waits for the user, and the text says what to do.
    pub is_waiting: bool,
}

#[derive(Default, Debug)]
pub struct Report {
    pub copied: usize,
    pub skipped: usize,
    /// Names, and why they were not copied
    pub missed: Vec<(String, String)>,
    pub is_cancelled: bool,
}

#[derive(Clone)]
struct Photo {
    /// The place on the device, the same after the cable is plugged in again
    address: String,
    name: String,
    size: u64,
    /// Seconds, 0 when it is not known
    modified: u64,
}

enum Trouble {
    Cancelled,
    /// The phone or the disk with the photos
    Source(String),
    /// The folder that the photos go to
    Target(std::io::Error),
}

impl From<glib::Error> for Trouble {
    fn from(e: glib::Error) -> Self {
        if e.matches(gio::IOErrorEnum::Cancelled) { Trouble::Cancelled } else { Trouble::Source(e.message().to_string()) }
    }
}

impl From<std::io::Error> for Trouble {
    fn from(e: std::io::Error) -> Self {
        Trouble::Target(e)
    }
}

type Tried<T> = std::result::Result<T, Trouble>;

pub fn is_photo(name: &str) -> bool {
    !name.starts_with('.') && name.rsplit_once('.').is_some_and(|(_, ending)| EXTENSIONS.contains(&ending.to_lowercase().as_str()))
}

pub struct Import<'a> {
    source: &'a Source,
    target: &'a Path,
    by_month: bool,
    tell: &'a dyn Fn(Progress),
    cancel: &'a gio::Cancellable,
    /// How long to wait before a phone is asked again; shorter in tests
    pub pause: Duration,
    photos: Vec<Photo>,
    index: usize,
    total: u64,
    done: u64,
    moved: u64,
    started: Instant,
    told: Instant,
    report: Report,
}

impl<'a> Import<'a> {
    pub fn new(source: &'a Source, target: &'a Path, by_month: bool, tell: &'a dyn Fn(Progress), cancel: &'a gio::Cancellable) -> Self {
        let now = Instant::now();
        let (photos, report) = (Vec::new(), Report::default());
        Import { source, target, by_month, tell, cancel, pause: Duration::from_secs(2), photos, index: 0, total: 1, done: 0, moved: 0, started: now, told: now, report }
    }

    /// An error means that the folder for the photos cannot be used, or that its disk is full.
    pub fn run(mut self) -> Result<Report> {
        match self.copy_all() {
            Err(Trouble::Cancelled) => self.report.is_cancelled = true,
            Err(Trouble::Source(why)) => return Err(Error::Text(why)),
            Err(Trouble::Target(e)) => return Err(e.into()),
            Ok(()) => {}
        }
        Ok(self.report)
    }

    fn copy_all(&mut self) -> Tried<()> {
        fs::create_dir_all(self.target)?;
        self.photos = self.list_patiently()?;
        self.total = self.photos.iter().map(|p| p.size).sum::<u64>().max(1);
        // What an earlier import has already copied needs no place
        let needed: u64 = self.photos.iter().filter(|p| !self.find(p).1).map(|p| p.size).sum();
        if let Some(space) = disks::space(self.target).filter(|s| (s.free as u64) < needed) {
            return Err(Trouble::Source(tf("Not enough space: {0} needed, {1} free.", &[&size_text(needed as i64), &size_text(space.free)])));
        }
        self.started = Instant::now();
        for index in 0..self.photos.len() {
            self.index = index;
            self.copy_patiently()?;
        }
        Ok(())
    }

    fn check(&self) -> Tried<()> {
        if self.cancel.is_cancelled() { Err(Trouble::Cancelled) } else { Ok(()) }
    }

    fn rest(&self) -> Tried<()> {
        let end = Instant::now() + self.pause;
        while Instant::now() < end {
            self.check()?;
            sleep(self.pause.min(Duration::from_millis(100)));
        }
        self.check()
    }

    // ── Waiting for the source ──

    fn list_patiently(&self) -> Tried<Vec<Photo>> {
        for attempt in 1.. {
            self.check()?;
            self.say(t("Reading the list of photos…").to_string());
            match self.list() {
                // An empty list often means that the phone is locked
                Ok(photos) if photos.is_empty() => match self.what_is_missing() {
                    Some(missing) => self.wait(missing)?,
                    None => return Ok(photos),
                },
                Ok(photos) => return Ok(photos),
                Err(Trouble::Source(why)) => match self.what_is_missing() {
                    Some(missing) => self.wait(missing)?,
                    None if attempt >= ATTEMPTS => return Err(Trouble::Source(why)),
                    None => self.rest()?,
                },
                Err(e) => return Err(e),
            }
        }
        unreachable!("The loop ends only with a result")
    }

    fn wait(&self, mut missing: &'static str) -> Tried<()> {
        loop {
            (self.tell)(Progress { percent: self.percent(0), text: missing.to_string(), is_waiting: true });
            self.rest()?;
            match self.what_is_missing() {
                Some(still) => missing = still,
                None => return Ok(()),
            }
        }
    }

    /// Nothing when the source answers, otherwise what the user should do.
    fn what_is_missing(&self) -> Option<&'static str> {
        let root = gio::File::for_uri(&self.source.address);
        if !self.source.is_phone {
            return (!root.query_exists(Some(self.cancel))).then(|| t("The disk with the photos is not there. Connect it and copying goes on."));
        }
        if !self.source.is_connected.load(Ordering::Relaxed) {
            return Some(t("The phone is not connected. Plug it in and copying goes on."));
        }
        // After the cable was loose, the system has to attach the phone anew
        let context = glib::MainContext::new();
        let mount = || context.block_on(root.mount_enclosing_volume_future(gio::MountMountFlags::NONE, None::<&gio::MountOperation>));
        let _ = context.with_thread_default(mount);
        // A locked phone is there, but shows nothing
        let has_folder = self.read(&root).is_ok_and(|list| list.iter().any(|i| i.file_type() == gio::FileType::Directory));
        (!has_folder).then(|| t("Unlock the phone and tap “Trust” if it asks."))
    }

    /// One photo, with as much patience as the cable needs.
    fn copy_patiently(&mut self) -> Tried<()> {
        let mut attempt = 1;
        loop {
            self.check()?;
            let photo = self.photos[self.index].clone();
            let why = match self.copy(&photo, attempt >= ATTEMPTS) {
                Ok(is_new) => {
                    if is_new {
                        self.report.copied += 1;
                    } else {
                        self.report.skipped += 1;
                    }
                    self.done += photo.size;
                    return Ok(());
                }
                Err(Trouble::Target(e)) if matches!(e.kind(), std::io::ErrorKind::StorageFull | std::io::ErrorKind::QuotaExceeded | std::io::ErrorKind::ReadOnlyFilesystem) => {
                    return Err(Trouble::Target(e));
                }
                Err(Trouble::Target(e)) => {
                    self.miss(&photo, Error::from(e).to_string());
                    return Ok(());
                }
                Err(Trouble::Source(why)) => why,
                Err(e) => return Err(e),
            };
            if let Some(missing) = self.what_is_missing() {
                self.wait(missing)?;
                // The photo is not to blame
                attempt = 0;
            } else if attempt >= ATTEMPTS {
                self.miss(&photo, why);
                return Ok(());
            } else {
                self.rest()?;
            }
            attempt += 1;
            if !gio::File::for_uri(&photo.address).query_exists(Some(self.cancel)) && !self.list_patiently()?.iter().any(|p| p.address == photo.address) {
                self.miss(&photo, t("The photo is no longer on the phone.").to_string());
                return Ok(());
            }
        }
    }

    fn miss(&mut self, photo: &Photo, why: String) {
        self.report.missed.push((photo.name.clone(), why));
        self.done += photo.size;
    }

    // ── The list ──

    fn read(&self, folder: &gio::File) -> Tried<Vec<gio::FileInfo>> {
        let what = "standard::name,standard::type,standard::size,time::modified";
        let list = folder.enumerate_children(what, gio::FileQueryInfoFlags::NOFOLLOW_SYMLINKS, Some(self.cancel))?;
        Ok(list.collect::<std::result::Result<_, _>>()?)
    }

    fn list(&self) -> Tried<Vec<Photo>> {
        let root = gio::File::for_uri(&self.source.address);
        let mut photos = Vec::new();
        let mut waiting = if self.source.is_phone { self.photo_folders(&root, true, &mut photos)? } else { vec![root] };
        while let Some(folder) = waiting.pop() {
            for info in self.read(&folder)? {
                self.check()?;
                self.sort_out(&folder, &info, &mut photos, &mut waiting);
            }
            self.say(format!("{} {}", t("Reading the list of photos…"), grouped(photos.len() as i64)));
        }
        photos.sort_by(|a, b| a.address.cmp(&b.address));
        Ok(photos)
    }

    fn sort_out(&self, folder: &gio::File, info: &gio::FileInfo, photos: &mut Vec<Photo>, folders: &mut Vec<gio::File>) {
        let path = info.name();
        let name = path.to_string_lossy().into_owned();
        match info.file_type() {
            // Small copies and the bin of Android begin with a dot
            gio::FileType::Directory if !name.starts_with('.') => folders.push(folder.child(&path)),
            gio::FileType::Regular if is_photo(&name) => {
                photos.push(Photo { address: folder.child(&path).uri().into(), name, size: info.size().max(0) as u64, modified: info.attribute_uint64("time::modified") })
            }
            _ => {}
        }
    }

    /// The whole memory of a phone holds thousands of small pictures of its programs, so only the folders with
    /// photos are read. They are at the top, or in each of its storages.
    fn photo_folders(&self, top: &gio::File, may_go_deeper: bool, photos: &mut Vec<Photo>) -> Tried<Vec<gio::File>> {
        let (mut files, mut all) = (Vec::new(), Vec::new());
        for info in self.read(top)? {
            self.sort_out(top, &info, &mut files, &mut all);
        }
        let is_known = |f: &gio::File| f.basename().is_some_and(|n| FOLDERS.contains(&n.to_string_lossy().to_lowercase().as_str()));
        let known: Vec<_> = all.iter().filter(|f| is_known(f)).cloned().collect();
        if !known.is_empty() {
            return Ok(known);
        }
        photos.append(&mut files);
        if !may_go_deeper {
            return Ok(all);
        }
        let mut found = Vec::new();
        for storage in all {
            found.append(&mut self.photo_folders(&storage, false, photos)?);
        }
        Ok(found)
    }

    // ── One file ──

    /// Where the photo goes, and whether it is there already.
    fn find(&self, photo: &Photo) -> (PathBuf, bool) {
        let month = glib::DateTime::from_unix_local(photo.modified as i64).and_then(|d| d.format("%Y-%m")).ok().filter(|_| self.by_month && photo.modified > 0);
        let folder = month.map_or(self.target.to_path_buf(), |m| self.target.join(m));
        let (stem, ending) = photo.name.rsplit_once('.').unwrap_or((&photo.name, ""));
        let mut path = folder.join(&photo.name);
        // Cameras start numbering again, so another photo may already have this name
        for n in 1.. {
            let Ok(there) = path.symlink_metadata() else { break };
            let time = there.modified().ok().and_then(|m| m.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs());
            let same_time = photo.modified == 0 || time.abs_diff(photo.modified) <= 2;
            if same_time && (there.len() == photo.size || self.source.is_phone && photo.modified > 0) {
                return (path, true);
            }
            path = folder.join(format!("{stem} ({n}).{ending}"));
        }
        (path, false)
    }

    fn open(&self, photo: &Photo) -> Tried<gio::FileInputStream> {
        Ok(gio::File::for_uri(&photo.address).read(Some(self.cancel))?)
    }

    /// False when the photo is already in the folder.
    fn copy(&mut self, photo: &Photo, is_last: bool) -> Tried<bool> {
        let (target, is_there) = self.find(photo);
        if is_there {
            return Ok(false);
        }
        fs::create_dir_all(target.parent().unwrap_or(self.target))?;
        // The size in the name keeps an interrupted photo from being continued with a different one
        let mut part = target.clone().into_os_string();
        part.push(format!(".{}.part", photo.size));
        let part = PathBuf::from(part);
        let mut to = OpenOptions::new().write(true).create(true).truncate(false).open(&part)?;
        let have = to.metadata()?.len();
        let from = if have < photo.size { have } else { 0 };
        let stream = self.open(photo)?;
        let begins = if from > 0 && stream.seek(from as i64, glib::SeekType::Set, Some(self.cancel)).is_ok() { from } else { 0 };
        to.set_len(begins)?;
        to.seek(SeekFrom::Start(begins))?;
        let mut length = begins;
        let mut buffer = vec![0; 1 << 20];
        loop {
            let n = stream.read(&mut buffer, Some(self.cancel))?;
            if n == 0 {
                break;
            }
            to.write_all(&buffer[..n])?;
            length += n as u64;
            self.moved += n as u64;
            self.tell_speed(photo, length);
        }
        if length == 0 && photo.size > 0 {
            fs::remove_file(&part)?;
            return Err(Trouble::Source(t("The phone has no content for this file. The original is probably only in iCloud.").to_string()));
        }
        if length != photo.size && !(self.source.is_phone && is_last && self.is_whole(photo, length)?) {
            if length > photo.size {
                fs::remove_file(&part)?;
            }
            return Err(Trouble::Source(t("The connection ended before the whole file arrived.").to_string()));
        }
        self.finish(to, &part, &target, photo)?;
        Ok(true)
    }

    fn finish(&self, file: File, part: &Path, target: &Path, photo: &Photo) -> Tried<()> {
        if photo.modified > 0 {
            file.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(photo.modified))?;
        }
        drop(file);
        rename(part, target).map_err(|e| match e {
            Error::Io(e) => Trouble::Target(e),
            e => Trouble::Target(std::io::Error::other(e.to_string())),
        })
    }

    /// An iPhone that converts photos for computers names the size before the conversion. Such a file is whole
    /// when a second reading from the beginning ends at the same place.
    fn is_whole(&self, photo: &Photo, length: u64) -> Tried<bool> {
        let stream = self.open(photo)?;
        let (mut buffer, mut again) = (vec![0; 1 << 20], 0);
        loop {
            match stream.read(&mut buffer, Some(self.cancel))? {
                0 => return Ok(again == length),
                n => again += n as u64,
            }
        }
    }

    // ── Progress ──

    fn percent(&self, more: u64) -> f64 {
        ((self.done + more) as f64 * 100.0 / self.total as f64).min(100.0)
    }

    fn say(&self, text: String) {
        (self.tell)(Progress { percent: self.percent(0), text, is_waiting: false });
    }

    fn tell_speed(&mut self, photo: &Photo, length: u64) {
        if self.told.elapsed() < Duration::from_millis(150) {
            return;
        }
        self.told = Instant::now();
        let speed = self.moved as f64 / self.started.elapsed().as_secs_f64().max(0.5);
        let now = self.done + length;
        let left = (self.total.saturating_sub(now) as f64 / speed.max(1.0)).min(359_999.0) as u64;
        let text = format!(
            "{}  •  {} / {}  •  {:.1} MB/s  •  {}:{:02}:{:02}\n{}",
            tf("files: {0} of {1}", &[&(self.index + 1), &self.photos.len()]),
            size_text(now as i64),
            size_text(self.total as i64),
            speed / 1048576.0,
            left / 3600,
            left / 60 % 60,
            left % 60,
            photo.name
        );
        (self.tell)(Progress { percent: self.percent(length), text, is_waiting: false });
    }
}
