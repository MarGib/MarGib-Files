//! Safe work on single files: nothing is lost when it is interrupted.

use crate::disks::{is_built_in, is_near};
use crate::folder::entries;
use crate::names::{exists, free_name, readable};
use crate::sites::address_of;
use crate::text::tf;
use crate::{Cancel, Error, Result, fail, links};
use rustix::fs::{Advice, AtFlags, CWD, Dir, FileType, Mode, OFlags, RenameFlags, Timespec, Timestamps, XattrFlags};
use rustix::io::Errno;
use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{Read, Seek, Write};
use std::os::fd::AsFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::Duration;

pub(crate) const PART: &str = ".mgpart";
const CHUNK: usize = 1 << 20;
/// How much a slow disk may still have to write while copying goes on
const WINDOW: i64 = 32 << 20;

/// Whoever looks after the copying of one file.
pub trait Watch {
    /// Gets the bytes copied so far. It may block to pause; an error ends the copying.
    fn progress(&mut self, done: i64) -> Result<()>;
    /// Something went wrong. Ok means that a lost server is back, and that the copying goes on from where it ended.
    fn again(&mut self, why: Error) -> Result<()> {
        Err(why)
    }
}

impl<F: FnMut(i64) -> Result<()>> Watch for F {
    fn progress(&mut self, done: i64) -> Result<()> {
        self(done)
    }
}

pub type Progress<'a> = &'a mut dyn Watch;

pub fn is_other_disk(e: &Error) -> bool {
    matches!(e, Error::Io(e) if e.raw_os_error() == Some(Errno::XDEV.raw_os_error()))
}

/// Permissions of other users and marks of other programs stay with the file.
fn keep_attributes(from: &File, to: &File) {
    let (mut names, mut value) = (vec![0u8; 65536], vec![0u8; 65536]);
    let Ok(size) = rustix::fs::flistxattr(from, &mut names[..]) else { return };
    for name in names[..size].split_inclusive(|b| *b == 0).filter_map(|n| CStr::from_bytes_with_nul(n).ok()) {
        if (name.to_bytes().starts_with(b"user.") || name == c"system.posix_acl_access")
            && let Ok(length) = rustix::fs::fgetxattr(from, name, &mut value[..])
        {
            // A disk without attributes is no reason to stop
            let _ = rustix::fs::fsetxattr(to, name, &value[..length], XattrFlags::empty());
        }
    }
}

/// `start` is how much the copy has already.
fn copy_bytes(from: &mut File, to: &mut File, start: i64, size: i64, slow: bool, watch: Progress) -> Result<()> {
    // Some disks can use the same blocks for both files, then there is nothing to copy
    if start == 0 && size > 0 && rustix::fs::ioctl_ficlone(&*to, &*from).is_ok() {
        return watch.progress(size);
    }
    if start > 0 {
        from.seek(std::io::SeekFrom::Start(start as u64))?;
    }
    let _ = rustix::fs::fadvise(&*from, 0, None, Advice::Sequential);
    let mut done = start;
    let mut buffer = Vec::new();
    loop {
        let count = if buffer.is_empty() {
            match rustix::fs::copy_file_range(&*from, None, &*to, None, if slow { CHUNK } else { 8 * CHUNK }) {
                Err(Errno::INTR) => continue,
                Err(e @ (Errno::NOSPC | Errno::IO | Errno::DQUOT)) => return Err(e.into()),
                Err(e) if done > start => return Err(e.into()),
                // Not every disk can do it, and files made up by the kernel seem to be empty
                Err(_) => 0,
                Ok(n) => n,
            }
        } else {
            let n = match from.read(&mut buffer) {
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                n => n?,
            };
            to.write_all(&buffer[..n])?;
            n
        };
        if count == 0 {
            if done == start && buffer.is_empty() {
                buffer = vec![0; CHUNK];
                continue;
            }
            return Ok(());
        }
        let before = done;
        done += count as i64;
        // Otherwise a slow disk seems to take everything at once and keeps the user waiting at the end
        if slow && before / WINDOW != done / WINDOW {
            to.sync_data()?;
        }
        watch.progress(done)?;
    }
}

/// Reads the copy again from the disk, not from memory.
fn verify(from: &Path, to: &mut File, cancel: &Cancel) -> Result<()> {
    to.sync_all()?;
    let _ = rustix::fs::fadvise(&*to, 0, None, Advice::DontNeed);
    // Files on servers cannot always be read twice without being opened again
    let from = File::open(from)?;
    to.rewind()?;
    let (mut a, mut b) = (Vec::with_capacity(CHUNK), Vec::with_capacity(CHUNK));
    loop {
        cancel.check()?;
        a.clear();
        b.clear();
        (&from).take(CHUNK as u64).read_to_end(&mut a)?;
        (&*to).take(CHUNK as u64).read_to_end(&mut b)?;
        if a != b {
            return fail("The copy differs from the original. The original was kept.");
        }
        if a.is_empty() {
            return Ok(());
        }
    }
}

/// Renames only when the new name is free.
pub(crate) fn rename_new(from: &Path, to: &Path) -> rustix::io::Result<()> {
    match rustix::fs::renameat_with(CWD, from, CWD, to, RenameFlags::NOREPLACE) {
        Err(Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) if exists(to) => Err(Errno::EXIST),
        Err(Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) => rustix::fs::rename(from, to),
        result => result,
    }
}

/// A temporary name next to the target. The longest names leave no room for more letters.
pub(crate) fn part_path(to: &Path) -> PathBuf {
    let mut name = to.file_name().unwrap_or_default().to_os_string();
    name.push(PART);
    if name.len() > 255 {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
        name = format!(".{:x}{:x}{PART}", std::process::id(), now.as_nanos()).into();
    }
    to.with_file_name(name)
}

/// Unfinished copies on servers that do not answer.
static LEFT: LazyLock<Mutex<HashSet<PathBuf>>> = LazyLock::new(Default::default);

/// Removes an unfinished copy. A server that has gone away may come back, so it is tried again for an hour.
fn remove_part(part: PathBuf) {
    // A server that is not attached has no folder either
    let is_gone = |part: &Path| match std::fs::remove_file(part) {
        Ok(()) => true,
        Err(e) => e.kind() == std::io::ErrorKind::NotFound && part.parent().is_some_and(exists),
    };
    if is_gone(&part) || part.parent().is_some_and(|folder| is_near(folder) && exists(folder)) {
        return;
    }
    LEFT.lock().unwrap().insert(part.clone());
    std::thread::spawn(move || {
        for seconds in [5, 10, 30].into_iter().chain([60; 60]) {
            std::thread::sleep(Duration::from_secs(seconds));
            // The same file may be on its way again under this name
            if !LEFT.lock().unwrap().contains(&part) || is_gone(&part) {
                break;
            }
        }
        LEFT.lock().unwrap().remove(&part);
    });
}

fn new_file(path: &Path, mode: u32) -> std::io::Result<File> {
    File::options().read(true).write(true).create_new(true).mode(mode).open(path)
}

/// Many FTP servers have no command for it. Then they decide on their own, and the contents are as good as with it.
pub fn set_rights(file: &File, mode: u32) -> std::io::Result<()> {
    match file.set_permissions(PermissionsExt::from_mode(mode & 0o7777)) {
        Err(e) if matches!(Errno::from_io_error(&e), Some(Errno::OPNOTSUPP | Errno::NOSYS)) => Ok(()),
        result => result,
    }
}

/// How to copy one file.
#[derive(Clone, Copy, Default)]
pub struct Copy {
    /// An existing target is replaced only with this
    pub replace: bool,
    /// Compares the copy with the original
    pub verify: bool,
}

/// A smaller file is copied from its beginning again.
const WORTH_KEEPING: u64 = 5 << 20;

/// A copy that has been started.
struct Begun {
    info: std::fs::Metadata,
    /// It was about to get its name, and nobody knows whether it has it
    is_named: bool,
}

fn is_unchanged(a: &std::fs::Metadata, b: &std::fs::Metadata) -> bool {
    (a.len(), a.mtime(), a.mtime_nsec()) == (b.len(), b.mtime(), b.mtime_nsec())
}

/// How many bytes of an interrupted copy are good. Its end is compared, because it may not have arrived as it was sent.
fn kept(from: &Path, part: &Path, size: u64) -> Result<u64> {
    let length = part.symlink_metadata().ok().filter(|m| m.is_file()).map_or(0, |m| m.len());
    // The system reads and writes files over FTP only from their beginning
    let is_ftp = |path: &Path| address_of(path).is_some_and(|a| a.starts_with("ftp"));
    if size < WORTH_KEEPING || length == 0 || length > size || is_ftp(from) || is_ftp(part) {
        return Ok(0);
    }
    let end = |path: &Path| -> Result<Vec<u8>> {
        let count = length.min(CHUNK as u64);
        let (mut file, mut bytes) = (File::open(path)?, Vec::with_capacity(CHUNK));
        file.seek(std::io::SeekFrom::Start(length - count))?;
        file.take(count).read_to_end(&mut bytes)?;
        Ok(bytes)
    };
    Ok(if end(from)? == end(part)? { length } else { 0 })
}

/// The copy grows under a temporary name and gets its own only when it is complete.
pub fn copy_file(from: &Path, to: &Path, how: Copy, cancel: &Cancel, watch: Progress) -> Result<()> {
    copy(from, to, how, cancel, watch).map(drop)
}

/// Gives back what the original was like, unless it is a link.
fn copy(from: &Path, to: &Path, how: Copy, cancel: &Cancel, watch: Progress) -> Result<Option<std::fs::Metadata>> {
    let (part, mut begun) = (part_path(to), None);
    loop {
        let Err(why) = try_copy(from, to, &part, &mut begun, how, cancel, watch) else { return Ok(begun.map(|b| b.info)) };
        if let Err(why) = watch.again(why) {
            if begun.is_some() {
                remove_part(part);
            }
            return Err(why);
        }
    }
}

fn try_copy(from: &Path, to: &Path, part: &Path, begun: &mut Option<Begun>, how: Copy, cancel: &Cancel, watch: Progress) -> Result<()> {
    let info = from.symlink_metadata()?;
    if info.is_symlink() {
        return copy_link(from, &std::fs::read_link(from)?, to, how, false);
    }
    if !info.is_file() {
        return Err(Errno::OPNOTSUPP.into());
    }
    let mut start = 0;
    if let Some(begun) = begun.as_ref().filter(|b| is_unchanged(&b.info, &info)) {
        // The answer of the server may have got lost after it did what it was asked for
        if begun.is_named && !links::is_there(part)? && to.symlink_metadata().is_ok_and(|m| m.is_file() && m.len() == info.len()) {
            return if how.verify { verify(from, &mut File::open(to)?, cancel) } else { Ok(()) };
        }
        start = kept(from, part, info.len())?;
    }
    let mut source = File::open(from)?;
    // A server may let a file be made and read, but not changed
    let old = (start > 0).then(|| File::options().read(true).append(true).open(part).ok()).flatten();
    let mut target = match old {
        Some(file) => file,
        None => {
            start = 0;
            LEFT.lock().unwrap().remove(part);
            let _ = std::fs::remove_file(part);
            new_file(part, 0o600)?
        }
    };
    let begun = begun.insert(Begun { info, is_named: false });
    copy_bytes(&mut source, &mut target, start as i64, begun.info.size() as i64, !is_built_in(to), watch)?;
    finish(from, &mut source, target, to, &begun.info, how, cancel)?;
    begun.is_named = true;
    if how.replace {
        return Ok(std::fs::rename(part, to)?);
    }
    match rename_new(part, to) {
        Err(Errno::EXIST) => fail("A file with this name has appeared in the meantime."),
        result => Ok(result?),
    }
}

fn finish(from: &Path, source: &mut File, mut target: File, to: &Path, info: &std::fs::Metadata, how: Copy, cancel: &Cancel) -> Result<()> {
    // The file may have grown meanwhile
    let size = source.seek(std::io::SeekFrom::End(0)).or_else(|_| source.metadata().map(|m| m.len()))?;
    let copied = target.metadata()?.len();
    if copied < size && !(is_near(from) && is_near(to)) {
        // With FTP a broken connection looks like the end of the file
        return Err(Errno::NOTCONN.into());
    }
    if copied != size {
        return fail("The copy has a different size than the original.");
    }
    if how.verify {
        verify(from, &mut target, cancel)?;
    }
    keep_attributes(source, &target);
    if rustix::process::geteuid().is_root() {
        let _ = std::os::unix::fs::fchown(&target, Some(info.uid()), Some(info.gid()));
    }
    // Disks for cameras and Windows know neither rights nor exact times
    let _ = target.set_permissions(std::fs::Permissions::from_mode(info.mode() & 0o7777));
    let times =
        Timestamps { last_access: Timespec { tv_sec: info.atime(), tv_nsec: info.atime_nsec() }, last_modification: Timespec { tv_sec: info.mtime(), tv_nsec: info.mtime_nsec() } };
    let _ = rustix::fs::futimens(&target, &times);
    // Servers report a full disk only when everything has to be there
    if !is_near(to) {
        target.sync_all()?;
    }
    Ok(())
}

/// Puts the same link in another place. One that is moved from a server is deleted there afterwards.
pub fn copy_link(from: &Path, target: &Path, to: &Path, how: Copy, moves: bool) -> Result<()> {
    if how.replace {
        let _ = std::fs::remove_file(to);
    }
    links::make(target, to)?;
    if moves { delete(from, &Cancel::default()) } else { Ok(()) }
}

/// To another disk: the original is deleted only after the copy was written there and compared with it.
pub fn move_to_other_disk(from: &Path, to: &Path, replace: bool, cancel: &Cancel, watch: Progress) -> Result<()> {
    let info = copy(from, to, Copy { replace, verify: true }, cancel, watch)?;
    while let Err(why) = delete(from, cancel) {
        watch.again(why)?;
        if !links::is_there(from)? {
            break;
        }
        if info.as_ref().is_some_and(|old| from.symlink_metadata().is_ok_and(|now| !is_unchanged(old, &now))) {
            return fail("The copy differs from the original. The original was kept.");
        }
    }
    Ok(())
}

/// A new name on the same disk; never replaces anything. See [`is_other_disk`].
pub fn rename(from: &Path, to: &Path) -> Result<()> {
    match rename_new(from, to) {
        // A disk that does not tell capital letters sees the old name as taken
        Err(Errno::EXIST) if is_same_file(from, to) => Ok(std::fs::rename(from, to)?),
        result => Ok(result?),
    }
}

pub fn make_folder(path: &Path) -> Result<()> {
    Ok(std::fs::create_dir(path)?)
}

pub fn make_empty_file(path: &Path) -> Result<()> {
    new_file(path, 0o666)?;
    Ok(())
}

/// Deletes for good. A link is removed itself, never what it points to.
pub fn delete(path: &Path, cancel: &Cancel) -> Result<()> {
    if links::delete(path, cancel)? {
        return Ok(());
    }
    let is_folder = path.symlink_metadata()?.is_dir();
    let name = CString::new(path.as_os_str().as_bytes()).map_err(|_| Errno::INVAL)?;
    delete_entry(CWD, &name, is_folder, cancel)
}

fn delete_entry(parent: impl AsFd + std::marker::Copy, name: &CStr, is_folder: bool, cancel: &Cancel) -> Result<()> {
    cancel.check()?;
    if !is_folder {
        return Ok(rustix::fs::unlinkat(parent, name, AtFlags::empty())?);
    }
    // Some servers skip names in a listing when others disappear meanwhile
    for _ in 0..3 {
        let fd = rustix::fs::openat(parent, name, OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC, Mode::empty())?;
        let mut dir = Dir::new(fd)?;
        let inside = entries(&mut dir).collect::<Result<Vec<_>>>()?;
        for (entry, kind) in inside {
            delete_entry(dir.fd()?, &entry, kind == FileType::Directory, cancel)?;
        }
        match rustix::fs::unlinkat(parent, name, AtFlags::REMOVEDIR) {
            Err(Errno::NOTEMPTY) => {}
            result => return Ok(result?),
        }
    }
    Err(Errno::NOTEMPTY.into())
}

/// Whether both paths are one file, also on disks that do not tell capital letters.
pub fn is_same_file(a: &Path, b: &Path) -> bool {
    if a == b {
        return true;
    }
    let (Ok(x), Ok(y)) = (a.symlink_metadata(), b.symlink_metadata()) else { return false };
    if (x.dev(), x.ino()) != (y.dev(), y.ino()) {
        return false;
    }
    // Two hard links are two names of the same file, and both may stay
    let lower = |p: &Path| p.file_name().map(|n| n.to_string_lossy().to_lowercase());
    let folder = |p: &Path| p.parent().and_then(|f| f.metadata().ok()).map(|m| (m.dev(), m.ino()));
    x.nlink() == 1 || x.is_dir() || (folder(a) == folder(b) && lower(a) == lower(b))
}

/// Whether both paths are one folder although the system does not know it: what is made in one cannot be made in the
/// other again. Only this reaches the server for sure, because the system answers other questions from memory. At worst
/// an empty folder is left behind.
pub fn is_hidden_same_folder(a: &Path, b: &Path) -> Result<bool> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    let name = format!(".{:x}{:x}{PART}", std::process::id(), now.as_nanos());
    let (a, b) = (a.join(&name), b.join(&name));
    make_folder(&b)?;
    let second = std::fs::create_dir(&a);
    // Some servers do not say why they refuse
    let is_same = second.as_ref().is_err_and(|e| e.kind() == std::io::ErrorKind::AlreadyExists || std::fs::remove_dir(&a).is_ok());
    if second.is_ok() {
        let _ = std::fs::remove_dir(&a);
    }
    let _ = std::fs::remove_dir(&b);
    Ok(is_same)
}

/// Whether both paths are one file although the system does not know it, as through a link on a server. The second
/// one gets another name for a moment, and then the first one is gone as well.
pub fn is_hidden_same(a: &Path, b: &Path) -> Result<bool> {
    let aside = free_name(b);
    let answer = rename(b, &aside).and_then(|()| links::is_there(a));
    // The connection can break at any point, so the server says whether the name is back
    for _ in 0..30 {
        match links::is_there(&aside) {
            Ok(false) => return answer.map(|there| !there),
            Ok(true) if rename(&aside, b).is_ok() => {}
            _ => std::thread::sleep(Duration::from_secs(1)),
        }
    }
    Err(Error::Text(tf("The connection was lost. The file is safe, but it may be called now: {0}", &[&readable(&aside)])))
}

/// Whether reading it could wait forever.
pub fn is_special(path: &Path) -> bool {
    path.metadata().is_ok_and(|m| m.file_type().is_fifo() || m.file_type().is_socket() || m.file_type().is_char_device() || m.file_type().is_block_device())
}

/// Writes a new file that gets its name only when it is complete; an error leaves nothing behind.
pub fn write_whole(path: &Path, write: impl FnOnce(&mut File) -> Result<()>) -> Result<()> {
    let part = part_path(path);
    let _ = std::fs::remove_file(&part);
    let mut file = new_file(&part, 0o666)?;
    let result = write(&mut file).and_then(|()| Ok(file.sync_all()?)).and_then(|()| Ok(rename_new(&part, path)?));
    if result.is_err() {
        remove_part(part);
    }
    result
}

pub(crate) type Mark = (u64, u64, u64, i64, i64);

/// Two files with the same mark are one file that nobody has written to.
pub(crate) fn mark(info: &std::fs::Metadata) -> Mark {
    (info.dev(), info.ino(), info.len(), info.mtime(), info.mtime_nsec())
}

/// Puts a new file in the place of `old`, which is open and stays readable. Owner and rights remain. An error, or a change
/// by somebody else in the meantime, leaves everything as it was.
pub(crate) fn replace_open<T>(path: &Path, old: &File, write: impl FnOnce(&mut File, &Path) -> Result<T>) -> Result<T> {
    let info = old.metadata()?;
    let part = part_path(path);
    let _ = std::fs::remove_file(&part);
    let mut file = new_file(&part, 0o600)?;
    let work = || {
        let done = write(&mut file, &part)?;
        if (info.uid(), info.gid()) != file.metadata().map(|m| (m.uid(), m.gid()))? {
            let _ = std::os::unix::fs::fchown(&file, Some(info.uid()), Some(info.gid()));
        }
        set_rights(&file, info.mode())?;
        file.sync_all()?;
        if path.metadata().ok().is_none_or(|now| mark(&now) != mark(&info)) {
            return fail("Another program has changed this file in the meantime, so nothing was written.");
        }
        std::fs::rename(&part, path)?;
        Ok(done)
    };
    let result = work();
    if result.is_err() {
        remove_part(part);
    }
    result
}

/// Replaces the contents of a file. The new ones are written next to it and take its place, owner and
/// permissions only when they are complete.
pub fn replace_whole(path: &Path, bytes: &[u8]) -> Result<()> {
    // A link stays a link: what it points to is replaced
    let path = &links::real(path);
    let old = path.metadata().ok();
    let part = part_path(path);
    let _ = std::fs::remove_file(&part);
    let mut file = match new_file(&part, if old.is_some() { 0o600 } else { 0o666 }) {
        Ok(file) => file,
        // A file may be open for writing in a folder that is not
        Err(_) if old.is_some() => return Ok(std::fs::write(path, bytes)?),
        Err(e) => return Err(e.into()),
    };
    let mut write = || -> Result<()> {
        file.write_all(bytes)?;
        if let Some(old) = &old {
            if (old.uid(), old.gid()) != file.metadata().map(|m| (m.uid(), m.gid()))? {
                let _ = std::os::unix::fs::fchown(&file, Some(old.uid()), Some(old.gid()));
            }
            set_rights(&file, old.mode())?;
        }
        file.sync_all()?;
        Ok(std::fs::rename(&part, path)?)
    };
    let result = write();
    if result.is_err() {
        remove_part(part);
    }
    result
}
