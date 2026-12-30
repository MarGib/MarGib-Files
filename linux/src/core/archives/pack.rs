//! Making archives. The files are read here and given to the same small program that reads archives, which writes the new
//! one. It has its real name only after everything in it was read back.

use super::reader::{Failure, Frame, Guard, Reader, program_is_missing, send, start};
use crate::disks::is_near;
use crate::files::{part_path, write_whole};
use crate::folder::{open_dir, with_path};
use crate::log::{self, Area};
use crate::names::sort_key;
use crate::text::t;
use crate::{Cancel, Error, Result, links, place};
use rustix::fs::FileType;
use rustix::io::Errno;
use std::collections::{HashMap, HashSet};
use std::ffi::{OsStr, OsString};
use std::fs::{File, Metadata};
use std::io::{ErrorKind, Read, Seek, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::{ChildStdin, Stdio};
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum Format {
    #[default]
    Zip,
    Seven,
    TarGz,
    TarXz,
    TarZst,
}

impl Format {
    pub const ALL: [Format; 5] = [Format::Zip, Format::Seven, Format::TarGz, Format::TarXz, Format::TarZst];

    /// Without the dot; in capitals it is also the name.
    pub fn ending(self) -> &'static str {
        ["zip", "7z", "tar.gz", "tar.xz", "tar.zst"][self as usize]
    }

    /// The format that the ending of a name asks for.
    pub fn of(name: &str) -> Option<Format> {
        let name = name.to_ascii_lowercase();
        let has = |ending: &str| name.strip_suffix(ending).is_some_and(|stem| stem.ends_with('.'));
        let short = [("tgz", Format::TarGz), ("txz", Format::TarXz), ("tzst", Format::TarZst)];
        Self::ALL.into_iter().find(|f| has(f.ending())).or_else(|| short.into_iter().find(|s| has(s.0)).map(|s| s.1))
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Default)]
pub enum Strength {
    Fast,
    #[default]
    Normal,
    Strong,
}

#[derive(Clone, Default)]
pub struct Options {
    pub format: Format,
    pub strength: Strength,
    /// For ZIP and 7z
    pub password: Option<String>,
}

const CHUNK: usize = 1 << 18;

/// The nearest folder that holds everything on the list.
pub fn common_folder(paths: &[PathBuf]) -> PathBuf {
    let mut folders = paths.iter().map(|p| p.parent().unwrap_or(p));
    let mut common = folders.next().unwrap_or(Path::new("/"));
    for folder in folders {
        while !folder.starts_with(common) {
            common = common.parent().unwrap_or(Path::new("/"));
        }
    }
    common.to_path_buf()
}

/// Files that are compressed already would only take time.
fn is_compressed(name: &OsStr) -> bool {
    const ENDINGS: &[&str] = &[
        "zip", "7z", "rar", "gz", "tgz", "xz", "txz", "bz2", "zst", "deb", "rpm", "jar", "apk", "jpg", "jpeg", "png", "gif", "webp", "heic", "avif", "mp3", "m4a", "aac", "ogg",
        "opus", "flac", "mp4", "m4v", "mov", "mkv", "webm", "avi", "docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "mgenc", "ncenc",
    ];
    Path::new(name).extension().is_some_and(|end| ENDINGS.iter().any(|e| end.eq_ignore_ascii_case(e)))
}

/// What a Mac puts on foreign disks for itself.
fn is_litter(name: &OsStr) -> bool {
    name == ".DS_Store" || name.as_bytes().starts_with(b"._")
}

// ── What goes in ──

enum What {
    File,
    Folder,
    Link(PathBuf),
}

pub(super) struct Item {
    pub path: PathBuf,
    /// In the archive
    pub name: OsString,
    what: What,
    pub info: Metadata,
}

impl Item {
    pub fn is_folder(&self) -> bool {
        matches!(self.what, What::Folder)
    }
}

struct List<'a> {
    items: Vec<Item>,
    skipped: Vec<String>,
    cancel: &'a Cancel,
}

impl List<'_> {
    fn skip(&mut self, path: &Path, why: impl Into<Error>) -> Result<()> {
        self.skipped.push(with_path(path, why.into()));
        Ok(())
    }

    /// What cannot be read is left out and named at the end.
    fn add(&mut self, path: PathBuf, name: OsString, may_be_link: bool) -> Result<()> {
        self.cancel.check()?;
        let info = match path.symlink_metadata() {
            Ok(info) => info,
            Err(e) => return self.skip(&path, e),
        };
        // A link of a server looks like a folder
        let link = match if may_be_link { links::target(&path) } else { Ok(None) } {
            Ok(link) => link.filter(|_| !info.is_file()),
            Err(e) => return self.skip(&path, e),
        };
        let what = match link {
            Some(link) => What::Link(link),
            None if info.is_symlink() => match std::fs::read_link(&path) {
                Ok(link) => What::Link(link),
                Err(e) => return self.skip(&path, e),
            },
            None if info.is_dir() => What::Folder,
            None if info.is_file() => What::File,
            None => return self.skip(&path, Errno::OPNOTSUPP),
        };
        let is_folder = matches!(what, What::Folder);
        self.items.push(Item { path: path.clone(), name: name.clone(), what, info });
        if !is_folder {
            return Ok(());
        }
        let mut inside: Vec<_> = match open_dir(&path).and_then(|mut dir| links::inside(&path, &mut dir).into_iter().collect::<Result<Vec<_>>>()) {
            Ok(names) => names.into_iter().map(|(n, kind)| (OsStr::from_bytes(n.to_bytes()).to_os_string(), Vec::new(), kind)).collect(),
            Err(e) => return self.skip(&path, e),
        };
        inside.retain(|(name, ..)| !is_litter(name));
        inside.iter_mut().for_each(|(name, key, _)| sort_key(&name.to_string_lossy(), key));
        inside.sort_by(|a, b| a.1.cmp(&b.1));
        for (child, _, kind) in inside {
            let mut inner = name.clone();
            inner.push("/");
            inner.push(&child);
            self.add(path.join(&child), inner, kind == FileType::Symlink)?;
        }
        Ok(())
    }
}

/// A file or a folder with everything below it, under the given name.
pub(super) fn list_as(path: &Path, name: &str, skipped: &mut Vec<String>, cancel: &Cancel) -> Result<Vec<Item>> {
    let mut list = List { items: Vec::new(), skipped: Vec::new(), cancel };
    list.add(path.to_path_buf(), name.into(), true)?;
    skipped.append(&mut list.skipped);
    Ok(list.items)
}

/// Files and folders, also from different places. They lie side by side in the archive; those that share a name keep
/// their folders.
fn list<'a>(paths: &[PathBuf], cancel: &'a Cancel) -> Result<List<'a>> {
    // The same file can be listed twice, once by itself and once inside a chosen folder
    let all: HashSet<&Path> = paths.iter().map(PathBuf::as_path).collect();
    let mut seen = HashSet::new();
    let chosen: Vec<PathBuf> = paths.iter().filter(|p| !p.ancestors().skip(1).any(|up| all.contains(up)) && seen.insert(p.as_path())).cloned().collect();
    let common = common_folder(&chosen);
    let mut count: HashMap<&OsStr, usize> = HashMap::new();
    for path in &chosen {
        *count.entry(path.file_name().unwrap_or_default()).or_default() += 1;
    }
    let mut list = List { items: Vec::new(), skipped: Vec::new(), cancel };
    for path in &chosen {
        let name = path.file_name().unwrap_or_default();
        let name = if count[name] > 1 { path.strip_prefix(&common).map_or(name, Path::as_os_str) } else { name };
        list.add(path.clone(), name.to_os_string(), true)?;
    }
    Ok(list)
}

// ── Writing ──

/// Why an archive did not come about.
enum Stop {
    /// This one file cannot be read; a part of it is in the archive already
    Unreadable(usize, Error),
    Other(Error),
}

impl<E: Into<Error>> From<E> for Stop {
    fn from(e: E) -> Self {
        Stop::Other(e.into())
    }
}

/// What cannot be read is taken out of the list and named.
pub(super) fn make(items: &mut Vec<Item>, skipped: &mut Vec<String>, file: &mut File, path: &Path, options: &Options, cancel: &Cancel) -> Result<()> {
    loop {
        let mut closed = Vec::new();
        match write(items, &mut closed, file, options, cancel) {
            Ok(()) => {
                skipped.extend(closed.iter().map(|(at, why)| with_path(&items[*at].path, std::io::Error::from_raw_os_error(*why).into())));
                let mut at = 0..;
                items.retain(|_| at.next().is_some_and(|at| closed.binary_search_by_key(&at, |c| c.0).is_err()));
                // Empty folders alone are not what somebody wanted to keep
                if !skipped.is_empty() && items.iter().all(Item::is_folder) {
                    return Err(Error::Text(format!("{}\n\n{}", t("The archive could not be made."), skipped.join("\n"))));
                }
                return check(path, items.len(), options, cancel);
            }
            Err(Stop::Other(e)) => return Err(e),
            // This happens to a disk that breaks, or to a file that is just being written. Without it, from the beginning
            Err(Stop::Unreadable(at, why)) => {
                skipped.push(with_path(&items.remove(at).path, why));
                file.set_len(0)?;
                file.rewind()?;
            }
        }
    }
}

/// Packs files and folders, and reads the new archive back. Gives back what had to be left out, with the reason.
pub fn pack(paths: &[PathBuf], target: &Path, options: &Options, cancel: &Cancel) -> Result<Vec<String>> {
    let _doing = log::doing(Area::Archive);
    let List { mut items, mut skipped, .. } = list(paths, cancel)?;
    if options.format == Format::Seven {
        // Files that are only stored would break the others into parts
        items.sort_by_key(|i| matches!(i.what, What::File) && is_compressed(&i.name));
    }
    let mut make = |file: &mut File, path: &Path| make(&mut items, &mut skipped, file, path, options, cancel);
    if target.parent().is_some_and(is_near) {
        write_whole(target, |file| make(file, &part_path(target)))?;
    } else {
        // Made here and sent once: reading it back from a server would take as long again
        static COUNT: AtomicU64 = AtomicU64::new(0);
        let path = place::cache_folder("packed")?.join(format!("{}-{}", std::process::id(), COUNT.fetch_add(1, Relaxed)));
        let made = File::options().read(true).write(true).create(true).truncate(true).open(&path).map_err(Error::from).and_then(|mut file| {
            make(&mut file, &path)?;
            file.rewind()?;
            write_whole(target, |to| send_whole(&mut file, to, cancel))
        });
        let _ = std::fs::remove_file(&path);
        made?;
    }
    Ok(skipped)
}

fn send_whole(from: &mut File, to: &mut File, cancel: &Cancel) -> Result<()> {
    let mut buffer = vec![0; CHUNK];
    loop {
        cancel.check()?;
        match from.read(&mut buffer)? {
            0 => return Ok(()),
            n => to.write_all(&buffer[..n])?,
        }
    }
}

/// `closed` gets the files that do not open, with the reason: nothing of them is in the archive.
fn write(items: &[Item], closed: &mut Vec<(usize, i32)>, file: &File, options: &Options, cancel: &Cancel) -> std::result::Result<(), Stop> {
    let size = |i: &Item| if matches!(i.what, What::File) { i.info.len() } else { 0 };
    cancel.restart(items.iter().map(size).sum());
    let mut child = match start("pack").stdin(Stdio::piped()).stdout(file.try_clone()?).stderr(Stdio::piped()).spawn() {
        Err(e) if e.kind() == ErrorKind::NotFound => return Err(program_is_missing().into()),
        child => child?,
    };
    let (Some(mut input), Some(mut errors)) = (child.stdin.take(), child.stderr.take()) else { return Err(std::io::Error::from(ErrorKind::BrokenPipe).into()) };
    let guard = Guard::new(child, cancel);
    let sent = send_all(items, closed, &mut input, options, cancel);
    // The end of the input lets it finish, or give up when something is missing
    drop(input);
    cancel.check()?;
    match sent {
        // It ended early, and its answer says why
        Err(Stop::Other(Error::Io(e))) if e.kind() == ErrorKind::BrokenPipe => {}
        sent => sent?,
    }
    // Its errors end when it ends
    let mut words = Vec::new();
    let _ = errors.read_to_end(&mut words);
    cancel.check()?;
    match guard.wait()?.code() {
        Some(0) => Ok(()),
        Some(number @ 2..=125) => Err(std::io::Error::from_raw_os_error(number).into()),
        _ => Err(Error::Text(format!("{} {}", t("The archive could not be made."), String::from_utf8_lossy(&words)).trim_end().into()).into()),
    }
}

fn send_all(items: &[Item], closed: &mut Vec<(usize, i32)>, to: &mut ChildStdin, options: &Options, cancel: &Cancel) -> std::result::Result<(), Stop> {
    if let Some(password) = &options.password {
        send(to, b'P', password.as_bytes())?;
    }
    send(to, b'O', &[options.format as u8, options.strength as u8])?;
    let mut buffer = vec![0; CHUNK];
    for (at, item) in items.iter().enumerate() {
        cancel.check()?;
        let unreadable = |e: std::io::Error| Stop::Unreadable(at, e.into());
        if !matches!(item.what, What::File) {
            send(to, b'E', &head(item, &item.info, options))?;
            continue;
        }
        let mut file = match File::open(&item.path) {
            Ok(file) => file,
            Err(e) => {
                closed.push((at, e.raw_os_error().unwrap_or(0)));
                cancel.advance(item.info.len() as usize);
                continue;
            }
        };
        let info = file.metadata().map_err(unreadable)?;
        send(to, b'E', &head(item, &info, options))?;
        // What is added to a file meanwhile stays out of the archive
        let mut left = info.len();
        while left > 0 {
            cancel.check()?;
            let room = left.min(CHUNK as u64) as usize;
            match file.read(&mut buffer[..room]) {
                Ok(0) => return Err(Stop::Unreadable(at, Error::Text(t("The file became shorter while it was being read.").into()))),
                Ok(n) => {
                    send(to, b'D', &buffer[..n])?;
                    left -= n as u64;
                    cancel.advance(n);
                }
                Err(e) if e.kind() == ErrorKind::Interrupted => {}
                Err(e) => return Err(unreadable(e)),
            }
        }
    }
    Ok(send(to, b'Q', b"")?)
}

/// The same 40 bytes that the reader gives, the name and the target of a link.
fn head(item: &Item, info: &Metadata, options: &Options) -> Vec<u8> {
    // Only TAR keeps names that are not Unicode
    let text = |name: &OsStr| match options.format {
        Format::Zip | Format::Seven => name.to_string_lossy().into_owned().into_bytes(),
        _ => name.to_os_string().into_vec(),
    };
    let name = text(&item.name);
    let (kind, size, link) = match &item.what {
        What::File => (0, info.len(), Vec::new()),
        What::Folder => (1, 0, Vec::new()),
        What::Link(link) => (2, 0, text(link.as_os_str())),
    };
    let is_stored = kind == 0 && is_compressed(&item.name);
    let mut head = vec![0, 0, 0, 0, kind, 6 | u8::from(is_stored) << 4];
    head.extend(((info.mode() & 0o777) as u16).to_le_bytes());
    head.extend(size.to_le_bytes());
    head.extend(info.mtime().to_le_bytes());
    head.extend((info.mtime_nsec() as u32).to_le_bytes());
    head.extend([0; 4]);
    head.extend((name.len() as u32).to_le_bytes());
    head.extend((link.len() as u32).to_le_bytes());
    head.extend(name);
    head.extend(link);
    head
}

/// Reads all of the new archive, so that a disk with a fault is noticed while the files are still there.
fn check(path: &Path, count: usize, options: &Options, cancel: &Cancel) -> Result<()> {
    let bad = || Error::Text(t("The new archive could not be read back, so it was not kept.").into());
    let mut reader = Reader::start("test", &[path.to_path_buf()], options.password.as_deref(), None, cancel)?;
    loop {
        match reader.next() {
            Ok(Frame::Done(all)) if all as usize == count => return Ok(()),
            Ok(Frame::Done(_) | Frame::End(_, Some(_))) => return Err(bad()),
            Ok(_) => {}
            Err(Failure::Other(e @ (Error::Cancelled | Error::Io(_)))) => return Err(e),
            Err(_) => return Err(bad()),
        }
    }
}
