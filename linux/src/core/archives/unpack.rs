//! Writing files from an archive. Everything in it comes from a stranger, so every file is made anew in a folder that was
//! reached without following links, grows under a temporary name, and gets its own only when it is complete and right.

use super::reader::{Failure, Frame, Reader};
use super::{Archive, AskPassword, Entry, Keys, Kind, damaged};
use crate::disks::space;
use crate::names::{exists, free_name, size_text};
use crate::text::{t, tf};
use crate::transfer::{Choice, Conflict};
use crate::{Cancel, Error, Result, fail};
use rustix::fs::{AtFlags, Mode, OFlags, RenameFlags, Timespec, Timestamps, UTIME_OMIT};
use rustix::io::Errno;
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs::File;
use std::io::Write;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

/// What stays free on the disk when an archive does not tell how big its files are.
const RESERVE: i64 = 1 << 30;
/// How often the free space is looked at
const LOOK_EVERY: u64 = 64 << 20;
/// More than this, packed 200 times smaller, is hardly ever honest
const HUGE: u64 = 10_000_000_000;
const HUGE_RATIO: u64 = 200;

/// What came out of unpacking.
#[derive(Default, Debug)]
pub struct Unpacked {
    pub files: usize,
    /// Files, folders and links that were not there before, the outer ones first; removing them undoes the unpacking
    pub made: Vec<PathBuf>,
    /// What was left out, with the reason
    pub skipped: Vec<String>,
    /// Why it stopped before the end, for example Cancel or a full disk. The files listed here are complete.
    pub ended_by: Option<Error>,
}

/// One file on its way to the disk.
struct Target<'a> {
    entry: &'a Entry,
    /// Below the folder of unpacking
    path: &'a str,
    choice: Option<Choice>,
}

/// An open folder and its path below the folder of unpacking.
struct Place {
    fd: OwnedFd,
    path: String,
}

struct Unpacking<'a> {
    folder: &'a Path,
    root: OwnedFd,
    /// The last one used, because files of one folder follow each other
    last: Option<Place>,
    result: Unpacked,
    cancel: &'a Cancel,
    counter: u32,
    until_look: u64,
    /// Whether all sizes are known, so that written bytes can be counted; else it is the read part of the archive
    is_known: bool,
    read: u64,
}

fn folder_flags() -> OFlags {
    OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC
}

fn split(path: &str) -> (&str, &str) {
    path.rsplit_once('/').unwrap_or(("", path))
}

/// Whether a link lying in a folder `depth` levels deep stays inside. A step up is allowed only at the beginning, because
/// after a name, which can be a link too, nobody knows where it leads.
fn stays_inside(depth: usize, target: &str) -> bool {
    let mut ups = 0;
    let mut has_name = false;
    !target.is_empty()
        && Path::new(target).components().all(|part| match part {
            Component::Normal(_) => {
                has_name = true;
                true
            }
            Component::ParentDir => {
                ups += 1;
                !has_name && ups <= depth
            }
            Component::CurDir => true,
            _ => false,
        })
}

fn times(entry: &Entry) -> Option<Timestamps> {
    let time = Timespec { tv_sec: entry.time?, tv_nsec: 0 };
    Some(Timestamps { last_access: Timespec { tv_sec: 0, tv_nsec: UTIME_OMIT }, last_modification: time })
}

impl Unpacking<'_> {
    fn progress(&mut self, now: u64, all: u64) {
        if !self.is_known {
            self.cancel.expect(all);
            self.cancel.advance(now.saturating_sub(self.read) as usize);
            self.read = self.read.max(now);
        }
    }

    /// Opens a folder below the one of unpacking and makes what is missing on the way.
    fn open(&mut self, path: &str) -> Result<&Place> {
        if self.last.as_ref().is_none_or(|l| l.path != path) {
            let mut fd = self.root.try_clone()?;
            let mut done = PathBuf::from(self.folder);
            for name in path.split('/').filter(|n| !n.is_empty()) {
                done.push(name);
                fd = match rustix::fs::openat(&fd, name, folder_flags(), Mode::empty()) {
                    Err(Errno::NOENT) => {
                        match rustix::fs::mkdirat(&fd, name, Mode::from_raw_mode(0o777)) {
                            Ok(()) => self.result.made.push(done.clone()),
                            Err(Errno::EXIST) => {}
                            Err(e) => return Err(e.into()),
                        }
                        rustix::fs::openat(&fd, name, folder_flags(), Mode::empty())?
                    }
                    // A link in the place of a folder could lead anywhere
                    Err(Errno::LOOP | Errno::NOTDIR) => return Err(Errno::EXIST.into()),
                    fd => fd?,
                };
            }
            self.last = Some(Place { fd, path: path.to_string() });
        }
        self.last.as_ref().ok_or_else(|| Errno::NOENT.into())
    }

    /// Gives a finished file its name. Only a file that the user has agreed to replace is replaced.
    fn name_it(&mut self, part: &str, path: &str, may_replace: bool) -> Result<()> {
        let folder = self.folder;
        let place = self.last.as_ref().ok_or(Errno::NOENT)?;
        let fd = place.fd.as_fd();
        let mut full = folder.join(path);
        if may_replace && full.symlink_metadata().is_ok_and(|m| !m.is_dir()) {
            return Ok(rustix::fs::renameat(fd, part, fd, split(path).1)?);
        }
        loop {
            let name = full.file_name().unwrap_or_default();
            match rustix::fs::renameat_with(fd, part, fd, name, RenameFlags::NOREPLACE) {
                Err(Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) if !exists(&full) => rustix::fs::renameat(fd, part, fd, name)?,
                // Two names can be one on this disk, and archives can repeat names
                Err(Errno::EXIST | Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) => {
                    full = free_name(&full);
                    continue;
                }
                result => result?,
            }
            self.result.made.push(full);
            return Ok(());
        }
    }

    fn check_space(&mut self, written: usize) -> Result<()> {
        self.until_look = self.until_look.saturating_sub(written as u64);
        if self.until_look > 0 {
            return Ok(());
        }
        self.until_look = LOOK_EVERY;
        match space(self.folder) {
            Some(space) if space.free < RESERVE => Err(Errno::NOSPC.into()),
            _ => Ok(()),
        }
    }

    fn start_file(&mut self, entry: &Entry, path: &str) -> Result<(File, String)> {
        self.counter += 1;
        let part = format!(".{:x}-{:x}.mgpart", std::process::id(), self.counter);
        // Rights of a stranger go no further than this: reading, writing and running
        let mode = if entry.mode & 0o777 == 0 { 0o666 } else { u32::from(entry.mode) & 0o777 | 0o600 };
        let place = self.open(split(path).0)?;
        let flags = OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC;
        let file = match rustix::fs::openat(&place.fd, &part, flags, Mode::from_raw_mode(mode)) {
            Err(Errno::EXIST) => {
                rustix::fs::unlinkat(&place.fd, &part, AtFlags::empty())?;
                rustix::fs::openat(&place.fd, &part, flags, Mode::from_raw_mode(mode))?
            }
            file => file?,
        };
        Ok((File::from(file), part))
    }

    /// Writes the content of one entry, which is next in the reader, to a file of its own.
    fn write(&mut self, reader: &mut Reader, target: &Target) -> std::result::Result<(), Failure> {
        let entry = target.entry;
        let (mut file, part) = match self.start_file(entry, target.path) {
            Ok(started) => started,
            // The rest of the archive may still go well
            Err(e) => {
                while !matches!(reader.next()?, Frame::End(..)) {}
                return Err(e.into());
            }
        };
        let mut size = 0;
        let mut write = || -> std::result::Result<(), Failure> {
            loop {
                match reader.next()? {
                    Frame::Data(data) => {
                        size += data.len() as u64;
                        if entry.size.is_some_and(|s| size > s) {
                            return Err(damaged().into());
                        }
                        file.write_all(data)?;
                        if self.is_known {
                            self.cancel.advance(data.len());
                        }
                        self.check_space(data.len())?;
                    }
                    Frame::End(_, None) if entry.size.is_some_and(|s| size != s) => return Err(damaged().into()),
                    Frame::End(_, None) => return Ok(()),
                    Frame::End(_, Some(why)) => return Err(why),
                    Frame::Progress(now, all) => self.progress(now, all),
                    _ => return Err(damaged().into()),
                }
            }
        };
        let result = write().and_then(|()| {
            if let Some(times) = times(entry) {
                let _ = rustix::fs::futimens(&file, &times);
            }
            Ok(self.name_it(&part, target.path, target.choice.is_some())?)
        });
        if result.is_err()
            && let Some(place) = &self.last
        {
            let _ = rustix::fs::unlinkat(&place.fd, &part, AtFlags::empty());
        }
        result
    }

    /// Another name of a file that was just unpacked. It becomes a file of its own: changing one must not change the other.
    fn copy(&mut self, from: &Path, target: &Target) -> Result<()> {
        let mut source = File::open(from)?;
        let (mut file, part) = self.start_file(target.entry, target.path)?;
        let result = std::io::copy(&mut source, &mut file).map_err(Error::from).and_then(|_| {
            if let Some(times) = times(target.entry) {
                let _ = rustix::fs::futimens(&file, &times);
            }
            self.name_it(&part, target.path, target.choice.is_some())
        });
        if result.is_err()
            && let Some(place) = &self.last
        {
            let _ = rustix::fs::unlinkat(&place.fd, &part, AtFlags::empty());
        }
        result
    }

    fn link(&mut self, entry: &Entry, path: &str) -> Result<()> {
        let (folder, name) = split(path);
        let depth = folder.split('/').filter(|n| !n.is_empty()).count();
        if !stays_inside(depth, &entry.target) {
            let link = format!("{path} → {}", entry.target);
            self.result.skipped.push(tf("Skipped, because it leads out of the folder: {0}", &[&link]));
            return Ok(());
        }
        let mut full = self.folder.join(path);
        let place = self.open(folder)?;
        while let Err(e) = rustix::fs::symlinkat(&entry.target, &place.fd, full.file_name().unwrap_or(name.as_ref())) {
            if e != Errno::EXIST {
                return Err(e.into());
            }
            full = free_name(&full);
        }
        self.result.made.push(full);
        Ok(())
    }
}

impl Archive {
    /// The entries at these paths with everything below them; without paths all of them.
    pub fn below(&self, paths: &[&str]) -> Vec<&Entry> {
        let chosen: HashSet<&str> = paths.iter().copied().collect();
        let is_chosen = |e: &&Entry| {
            let ends = e.path.match_indices('/').map(|(at, _)| at).chain([e.path.len()]);
            chosen.is_empty() || ends.into_iter().any(|at| chosen.contains(&e.path[..at]))
        };
        self.entries.iter().filter(is_chosen).collect()
    }

    /// Whether so much comes out of so little that the user should be asked first.
    pub fn is_suspicious(&self, entries: &[&Entry]) -> bool {
        let size = entries.iter().fold(0u64, |all, e| all.saturating_add(e.size.unwrap_or(0)));
        let packed: u64 = self.parts.iter().filter_map(|p| p.metadata().ok()).map(|m| m.len()).sum();
        size > HUGE && size / packed.max(1) > HUGE_RATIO
    }

    /// Unpacks the given entries into a folder, as they lie below `top` in the archive. Existing files are asked about
    /// once, before anything is written; without `ask` new ones get a free name.
    pub fn unpack(
        &self,
        entries: &[&Entry],
        top: &str,
        folder: &Path,
        ask_password: AskPassword,
        ask: Option<&(dyn Fn(Vec<Conflict>) -> Choice + Sync)>,
        cancel: &Cancel,
    ) -> Result<Unpacked> {
        let below = |entry: &&Entry| if top.is_empty() { Some(0) } else { entry.path.strip_prefix(top)?.starts_with('/').then_some(top.len() + 1) };
        let chosen: Vec<(&Entry, &str)> = entries.iter().filter_map(|e| Some((*e, &e.path[below(e)?..]))).collect();
        let mut files: HashMap<u32, Vec<Target>> = HashMap::new();
        let mut result = Unpacked::default();
        for (entry, path) in &chosen {
            match (entry.kind, entry.source.or(entry.number)) {
                (Kind::File, Some(number)) => files.entry(number).or_default().push(Target { entry, path, choice: None }),
                (Kind::Copy, Some(number)) if entry.source.is_some() => files.entry(number).or_default().push(Target { entry, path, choice: None }),
                (Kind::Copy | Kind::Special, _) => result.skipped.push(tf("Skipped, because it is not a usual file: {0}", &[&entry.path])),
                _ => {}
            }
        }
        // Only a whole archive has to tell about them
        if entries.len() == self.entries.len() {
            result.skipped.extend(self.unsafe_names.iter().map(|name| tf("Skipped, because it leads out of the folder: {0}", &[name])));
        }
        let needed = files.values().flatten().fold(0u64, |all, t| all.saturating_add(t.entry.size.unwrap_or(0)));
        let is_known = files.values().flatten().all(|t| t.entry.size.is_some());
        self.ask_about_existing(&mut files, folder, ask)?;

        let is_new = !exists(folder);
        std::fs::create_dir_all(folder)?;
        if is_new {
            result.made.push(folder.to_path_buf());
        }
        if let Some(space) = space(folder).filter(|s| (s.free.max(0) as u64) < needed) {
            let _ = std::fs::remove_dir(folder); // only when it is empty
            return Err(Error::Text(tf("Not enough space: {0} needed, {1} free.", &[&size_text(needed.min(i64::MAX as u64) as i64), &size_text(space.free)])));
        }
        // The folder itself may be a link: it is the one that the user has chosen
        let root = rustix::fs::open(folder, OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty())?;
        let mut work = Unpacking { folder, root, last: None, result, cancel, counter: 0, until_look: LOOK_EVERY, is_known, read: 0 };
        for (entry, path) in chosen.iter().filter(|(e, _)| e.is_folder()) {
            cancel.check()?;
            if let Err(e) = work.open(path) {
                work.result.skipped.push(format!("{}: {e}", entry.path));
            }
        }
        cancel.expect(if is_known { needed } else { 0 });
        if let Err(e) = self.unpack_files(&mut work, files, ask_password) {
            work.result.ended_by = Some(e);
            return Ok(work.result);
        }
        // Links come last, so that nothing can be written through them
        for (entry, path) in chosen.iter().filter(|(e, _)| e.kind == Kind::Link) {
            if let Err(e) = work.link(entry, path) {
                work.result.skipped.push(format!("{}: {e}", entry.path));
            }
        }
        // Folders get their dates when nothing changes in them any more
        let made: HashSet<PathBuf> = work.result.made.iter().cloned().collect();
        for (entry, path) in chosen.iter().rev().filter(|(e, p)| e.is_folder() && made.contains(&folder.join(p))) {
            if let (Some(times), Ok(place)) = (times(entry), work.open(path)) {
                let _ = rustix::fs::futimens(&place.fd, &times);
            }
        }
        Ok(work.result)
    }

    fn ask_about_existing(&self, files: &mut HashMap<u32, Vec<Target>>, folder: &Path, ask: Option<&(dyn Fn(Vec<Conflict>) -> Choice + Sync)>) -> Result<()> {
        let Some(ask) = ask.filter(|_| exists(folder)) else { return Ok(()) };
        let mut conflicts = Vec::new();
        let mut in_the_way: HashSet<(u32, usize)> = HashSet::new();
        let mut order: Vec<_> = files.iter().collect();
        order.sort_by_key(|(number, _)| **number);
        for (number, targets) in order {
            for (at, target) in targets.iter().enumerate() {
                let to = folder.join(target.path);
                // Only a file can be replaced; next to anything else the new one gets a free name
                let Some(old) = to.symlink_metadata().ok().filter(|m| m.is_file()) else { continue };
                in_the_way.insert((*number, at));
                conflicts.push(Conflict {
                    from: self.path.join(&target.entry.path),
                    to,
                    from_size: target.entry.size.map_or(-1, |s| s as i64),
                    to_size: old.size() as i64,
                    from_time: target.entry.time.unwrap_or(0),
                    to_time: old.mtime(),
                });
            }
        }
        if conflicts.is_empty() {
            return Ok(());
        }
        let is_older: HashMap<PathBuf, bool> = conflicts.iter().map(|c| (c.to.clone(), c.to_time < c.from_time)).collect();
        let choice = ask(conflicts);
        if choice == Choice::Cancel {
            return Err(Error::Cancelled);
        }
        for (number, targets) in files.iter_mut() {
            let mut at = 0;
            targets.retain_mut(|target| {
                let is_in_the_way = in_the_way.contains(&(*number, at));
                at += 1;
                if !is_in_the_way || choice == Choice::KeepBoth {
                    return true;
                }
                target.choice = Some(choice);
                choice == Choice::Replace || choice == Choice::ReplaceOlder && is_older.get(&folder.join(target.path)).copied().unwrap_or(false)
            });
        }
        files.retain(|_, targets| !targets.is_empty());
        Ok(())
    }

    fn unpack_files(&self, work: &mut Unpacking, mut files: HashMap<u32, Vec<Target>>, ask: AskPassword) -> Result<()> {
        let mut numbers: VecDeque<u32> = files.keys().copied().collect();
        numbers.make_contiguous().sort_unstable();
        // The second file that wants one name must not replace the first
        let mut taken: HashSet<PathBuf> = HashSet::new();
        for number in &numbers {
            for target in files.get_mut(number).into_iter().flatten().filter(|t| t.choice.is_some()) {
                if !taken.insert(work.folder.join(target.path)) {
                    target.choice = None;
                }
            }
        }
        let mut keys = Keys::new(&self.passwords, ask);
        let is_encrypted = |targets: &[Target]| targets.iter().any(|t| t.entry.is_encrypted);
        if let Some(first) = numbers.iter().filter_map(|n| files.get(n)).find(|t| is_encrypted(t)).and_then(|t| t.first()) {
            keys.next(&first.entry.path)?;
        }
        let mut failed_at = None;
        // Every turn begins with a file that needs another password
        'again: while !numbers.is_empty() {
            let mut reader = Reader::start("read", &self.parts, keys.current.as_deref(), Some(numbers.make_contiguous()), work.cancel)?;
            loop {
                let number = match reader.next() {
                    Ok(Frame::Entry(header)) if header.kind == 0 => header.number,
                    Ok(Frame::Progress(now, all)) => {
                        work.progress(now, all);
                        continue;
                    }
                    Ok(Frame::Done) => break 'again,
                    Ok(_) => continue,
                    Err(Failure::Other(Error::Text(why))) => {
                        // Nothing more can be read, but what is there stays
                        self.report_rest(work, &numbers, &files, &why);
                        return Ok(());
                    }
                    Err(Failure::Other(e)) => return Err(e),
                    Err(_) => {
                        keys.next(&self.path.file_name().unwrap_or_default().to_string_lossy())?;
                        continue 'again;
                    }
                };
                let Some(targets) = files.get(&number).filter(|_| numbers.front() == Some(&number)) else { return Err(damaged()) };
                let before = work.result.made.len();
                match targets.split_first().map(|(first, others)| (work.write(&mut reader, first), first, others)) {
                    Some((Ok(()), first, others)) => {
                        work.result.files += 1;
                        // A new file has the name that it really got; a replaced one keeps its own
                        let place = work.result.made.get(before..).and_then(|made| made.last()).filter(|_| first.choice.is_none()).cloned();
                        let place = place.unwrap_or_else(|| work.folder.join(first.path));
                        for other in others {
                            match work.copy(&place, other) {
                                Ok(()) => work.result.files += 1,
                                Err(e) => work.result.skipped.push(format!("{}: {e}", other.entry.path)),
                            }
                        }
                        if first.entry.is_encrypted {
                            keys.worked();
                        }
                    }
                    Some((Err(Failure::NeedsPassword | Failure::WrongPassword), first, _)) => {
                        if failed_at.replace(number) != Some(number) {
                            keys.renew();
                        }
                        keys.next(&first.entry.path)?;
                        continue 'again;
                    }
                    Some((Err(Failure::Other(e)), first, _)) => {
                        // A full disk or a lost one ends everything, the rest concerns one file
                        let is_final = match &e {
                            Error::Cancelled => true,
                            Error::Io(e) => matches!(Errno::from_io_error(e), Some(Errno::NOSPC | Errno::DQUOT | Errno::ROFS | Errno::IO | Errno::NOTCONN | Errno::STALE)),
                            Error::Text(_) => false,
                        };
                        if is_final {
                            return Err(e);
                        }
                        work.result.skipped.push(format!("{}: {e}", first.entry.path));
                    }
                    None => return fail("The archive is damaged."),
                }
                numbers.pop_front();
            }
        }
        if !numbers.is_empty() {
            self.report_rest(work, &numbers, &files, t("The archive is damaged."));
        }
        Ok(())
    }

    fn report_rest(&self, work: &mut Unpacking, numbers: &VecDeque<u32>, files: &HashMap<u32, Vec<Target>>, why: &str) {
        for target in numbers.iter().filter_map(|n| files.get(n)).flatten() {
            work.result.skipped.push(format!("{}: {why}", target.entry.path));
        }
    }
}
