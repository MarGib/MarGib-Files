//! Copying to the clouds, one file at a time. In a cloud there is always the whole old file or the whole new one.

use super::look::{Group, Look, Wait, is_there, size_there};
use super::plan::{Backup, Target};
use super::versions::stamp;
use crate::crypt::{self, Key};
use crate::disks;
use crate::files::{is_other_disk, rename_new, set_rights};
use crate::log::{self, Area};
use crate::names::{decimal, exists, size_text};
use crate::text::{t, tf};
use crate::transfer::{self, Work};
use crate::www::ask::random_name;
use crate::www::compare::State;
use crate::www::kept::hex;
use crate::www::record::{Begun, Here, Record, Sent, There};
use crate::www::skip::is_own;
use crate::{Cancel, Error, Result, clouds};
use openssl::sha::Sha256;
use rustix::io::Errno;
use std::collections::HashMap;
use std::fs::{File, FileTimes, Metadata};
use std::io::{ErrorKind, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

const CHUNK: usize = 1 << 20;
/// What always stays free on the disk of the computer: this much or a twentieth, whichever is more
const FREE: i64 = 5 << 30;

/// Why a file was not copied to one of the clouds.
#[derive(Debug)]
pub enum Fault {
    /// It was written to while it was read
    Busy,
    /// Somebody has changed it there since the look
    ChangedThere,
    /// This cloud takes nothing now, so the others go on without it
    Cloud(Wait),
    /// The computer itself has no room left
    Low,
    Cancelled,
    File(Error),
}

impl Fault {
    fn log(&self, path: &Path, target: &Target) {
        if let Fault::File(e) = self {
            return log::problem(Area::Cloud, Some(path), Some(&target.path), e);
        }
        let name = format!("{self:?}");
        let fields = [("path", &*path.to_string_lossy()), ("to", &target.path.to_string_lossy()), ("msg", &self.text(target))];
        log::error(Area::Cloud, name.split('(').next().unwrap_or_default(), &fields);
    }

    pub fn text(&self, target: &Target) -> String {
        match self {
            Fault::Busy => t("It was being changed while it was copied.").into(),
            Fault::ChangedThere => t("It has changed in the cloud in the meantime.").into(),
            Fault::Cloud(wait) => wait.text(target),
            Fault::Low => t("Paused, there is little space left on the computer.").into(),
            Fault::Cancelled => t("Cancelled").into(),
            Fault::File(e) => e.to_string(),
        }
    }
}

impl From<Error> for Fault {
    fn from(e: Error) -> Self {
        if matches!(e, Error::Cancelled) { Fault::Cancelled } else { Fault::File(e) }
    }
}

impl From<std::io::Error> for Fault {
    fn from(e: std::io::Error) -> Self {
        Fault::File(e.into())
    }
}

type Outcome<T> = std::result::Result<T, Fault>;

#[derive(Clone, Debug, PartialEq)]
pub enum Act {
    Copy,
    /// To the earlier versions
    Remove,
}

/// What to do with one file in some of the clouds, and what was there at the look.
#[derive(Clone, Debug)]
pub struct Task {
    pub act: Act,
    pub path: PathBuf,
    pub shown: PathBuf,
    pub size: u64,
    pub to: Vec<(usize, Option<There>)>,
}

/// What needs no decision: new files and those that have changed only here. Files with passwords wait for an answer.
pub fn tasks(look: &Look) -> Vec<Task> {
    let is_open = |n: &usize| look.waits.get(*n).is_some_and(Option::is_none);
    let of = |line: &super::look::Line| {
        let to: Vec<_> = line.each.iter().enumerate().filter(|(n, _)| is_open(n)).filter_map(|(n, c)| c.as_ref().filter(|c| c.state.is_to_send()).map(|c| (n, c.there))).collect();
        (!to.is_empty()).then(|| Task { act: Act::Copy, path: line.path.clone(), shown: line.shown.clone(), size: line.size(), to })
    };
    look.lines.iter().filter(|l| !look.secrets.contains(&l.shown)).filter_map(of).collect()
}

/// The same for a line that the user has chosen. What is only in the cloud, and what is the same, stays as it is.
pub fn chosen(line: &super::look::Line) -> Option<Task> {
    let act = if line.group() == Group::DeletedHere { Act::Remove } else { Act::Copy };
    if act == Act::Copy && line.here.is_none() {
        return None;
    }
    let is_meant = |state: State| if act == Act::Remove { state == State::DeletedHere } else { !matches!(state, State::Same | State::Nowhere) };
    let to: Vec<_> = line.each.iter().enumerate().filter_map(|(n, c)| c.as_ref().filter(|c| is_meant(c.state)).map(|c| (n, c.there))).collect();
    (!to.is_empty()).then(|| Task { act, path: line.path.clone(), shown: line.shown.clone(), size: line.size(), to })
}

fn stat(path: &Path) -> std::io::Result<Option<Metadata>> {
    match path.symlink_metadata() {
        Ok(about) => Ok(Some(about)),
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => Ok(None),
        Err(e) => Err(e),
    }
}

fn there_now(about: &Metadata) -> There {
    let here = Here::of(about);
    There { size: here.size, time: here.seconds(), is_rough: false, exact: None, mode: None }
}

/// Makes the folders inside of the cloud. The folder of the cloud itself is never made: without its program nobody sends it.
pub fn make_folders(top: &Path, inside: &Path) -> std::io::Result<()> {
    let folder = top.join(inside);
    if folder.is_dir() {
        return Ok(());
    }
    let mut at = top.to_path_buf();
    for part in inside {
        at.push(part);
        match std::fs::create_dir(&at) {
            Err(e) if e.kind() == ErrorKind::AlreadyExists && at.is_dir() => {}
            result => result?,
        }
    }
    Ok(())
}

fn parts_folder(memory: &Path) -> PathBuf {
    memory.join("parts")
}

/// Puts right what an interruption has left: a file that is only in the earlier versions comes back, half files go away.
pub fn repair(backup: &Backup, target: &Target, memory: &Path, record: &mut Record) {
    if record.begun.is_empty() {
        return;
    }
    // The folder for half files is on this computer and belongs only to this backup
    let _ = std::fs::remove_dir_all(parts_folder(memory));
    if !is_there(target) {
        return;
    }
    let begun: Vec<(PathBuf, Begun)> = record.begun.iter().map(|(path, begun)| (path.clone(), begun.clone())).collect();
    for (path, begun) in begun {
        let file = backup.there(target, &path);
        let part = file.with_file_name(begun.part.file_name().unwrap_or_default());
        if is_own(&part) {
            let _ = std::fs::remove_file(part);
        }
        let is_new = |m: &Metadata| m.len() == size_there(backup, begun.here.size) && (there_now(m).time - begun.here.seconds()).abs() <= 2;
        if let Some(about) = stat(&file).ok().flatten().filter(is_new) {
            // Only the line in the record was missing
            let exact = if backup.is_encrypted() && target.is_near() { crypt::mark(&file).ok() } else { None };
            record.set(&path, Sent { here: begun.here, sum: String::new(), there: There { exact, ..there_now(&about) }, at: crate::names::now() });
        } else if !exists(&file)
            && let Some(sent) = record.sent.get(&path)
        {
            let is_it = |old: &PathBuf| stat(old).ok().flatten().is_some_and(|m| there_now(&m).size == sent.there.size && (there_now(&m).time - sent.there.time).abs() <= 2);
            let old = super::versions::stamps(backup, target).into_iter().rev().map(|s| super::versions::path_in(backup, target, &s, &path)).find(is_it);
            if let Some(old) = old {
                let _ = rename_new(&old, &file);
            }
        }
        record.end(&path);
    }
}

/// Reads a file only once, for the copy and for its sum.
fn write_part(from: &Path, part: &Path, key: Option<&Key>, cancel: &Cancel, hold: &dyn Fn() -> Outcome<()>) -> Outcome<(Here, String)> {
    let mut source = File::open(from)?;
    let before = source.metadata()?;
    let mut file = File::options().write(true).create_new(true).open(part)?;
    set_rights(&file, before.permissions().mode() & 0o777 | 0o600)?;
    let mut sum = Sha256::new();
    if let Some(key) = key {
        crypt::encrypt_into(&mut source, &mut file, key, cancel, &mut |bytes| sum.update(bytes))?;
    } else {
        let mut buffer = vec![0; CHUNK.min(before.len() as usize + 1)];
        loop {
            hold()?;
            let n = match source.read(&mut buffer) {
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                n => n?,
            };
            if n == 0 {
                break;
            }
            sum.update(&buffer[..n]);
            file.write_all(&buffer[..n])?;
            cancel.advance(n);
        }
    }
    // The time tells later that this is the same file, also when the record is lost. Not every server can keep it
    if let Ok(time) = before.modified() {
        let _ = file.set_times(FileTimes::new().set_modified(time));
    }
    file.sync_all()?;
    let here = Here::of(&before);
    // Its own name may already belong to another file: many programs save that way
    if from.metadata().map(|m| Here::of(&m)).ok() != Some(here) || source.metadata().map(|m| Here::of(&m)).ok() != Some(here) {
        return Err(Fault::Busy);
    }
    Ok((here, hex(&sum.finish())))
}

/// The older file goes to the earlier versions. Its own name keeps it until the new one is there, where the disk can do that.
fn keep_version(backup: &Backup, target: &Target, file: &Path, path: &Path, stamp: &str, stays: bool) -> Outcome<()> {
    let old = super::versions::path_in(backup, target, stamp, path);
    let inside = old.strip_prefix(&target.path).ok().and_then(Path::parent).unwrap_or(Path::new(""));
    make_folders(&target.path, inside)?;
    if stays && target.is_near() && std::fs::hard_link(file, &old).is_ok() {
        return Ok(());
    }
    rename_new(file, &old).map_err(|e| Fault::File(e.into()))
}

impl Target {
    fn is_near(&self) -> bool {
        !self.is_disk && disks::server_of(&self.path).is_none()
    }
}

/// Whether a file of this size leaves enough room on the disk of the computer.
pub fn has_room(free: i64, total: i64, size: u64) -> bool {
    free.saturating_sub_unsigned(size) >= FREE.max(total / 20)
}

fn check_room(target: &Target, size: u64, leaves_room: bool) -> Outcome<()> {
    if target.is_near() {
        let is_enough = disks::space(&target.path).is_none_or(|s| !leaves_room || has_room(s.free, s.total, size));
        return if is_enough { Ok(()) } else { Err(Fault::Low) };
    }
    let is_enough = clouds::space(&target.path).is_none_or(|s| s.free >= size as i64);
    if is_enough { Ok(()) } else { Err(full(target)) }
}

fn full(target: &Target) -> Fault {
    Fault::Cloud(Wait::Other(tf("{0} is full.", &[&target.name])))
}

/// Everything that stays the same while one backup is copied.
pub struct Copier<'a> {
    pub backup: &'a Backup,
    pub memory: &'a Path,
    pub key: Option<&'a Key>,
    /// The name of the earlier versions of this copy
    pub stamp: String,
    pub cancel: &'a Cancel,
    /// Without it the disk of the computer may be filled up
    pub leaves_room: bool,
    pub hold: &'a dyn Fn() -> Outcome<()>,
}

impl Copier<'_> {
    pub fn copy(&self, task: &Task, target: &Target, seen: Option<&There>, record: &mut Record) -> Outcome<()> {
        let from = self.backup.here(&task.shown).ok_or(Fault::File(Errno::NOENT.into()))?;
        let there = self.backup.name_there(&task.shown);
        let inside = self.backup.folder.join(&there);
        let file = target.path.join(&inside);
        let here = Here::of(&from.metadata()?);
        if self.backup.salt != self.key.map(|k| k.salt) {
            return Err(Fault::Cancelled);
        }
        if self.key.is_some() && record.sent.is_empty() {
            super::look::check_folder(self.backup, target, record, self.cancel).map_err(Fault::Cloud)?;
        }
        check_room(target, size_there(self.backup, here.size), self.leaves_room)?;
        self.check_there(target, &file, seen)?;
        make_folders(&target.path, inside.parent().unwrap_or(Path::new("")))?;
        let own = parts_folder(self.memory);
        std::fs::create_dir_all(&own)?;
        let name = format!(".mg-{}.part", random_name());
        let beside = file.with_file_name(&name);
        // A cloud never sees half a file when its folder is on the same disk
        let mut part = if target.is_near() && disks::same_disk(&own.join(&name), &file) { own.join(&name) } else { beside.clone() };
        record.begin(&task.path, Begun { part: beside.clone(), here, sum: None });
        let result = (|| {
            let (here, sum) = match write_part(&from, &part, self.key, self.cancel, self.hold) {
                Err(Fault::File(Error::Io(e))) if matches!(Errno::from_io_error(&e), Some(Errno::NOSPC | Errno::DQUOT)) => return Err(full(target)),
                result => result?,
            };
            // Between the two looks a long file may have taken an hour
            self.check_there(target, &file, seen)?;
            if seen.is_some() {
                keep_version(self.backup, target, &file, &task.path, &self.stamp, true)?;
            }
            let put = |part: &Path| if exists(&file) { std::fs::rename(part, &file) } else { rename_new(part, &file).map_err(Into::into) };
            if let Err(e) = put(&part) {
                let e = Error::from(e);
                if !is_other_disk(&e) {
                    return Err(e.into());
                }
                std::fs::copy(&part, &beside)?;
                let _ =
                    File::options().write(true).open(&beside).and_then(|f| f.set_times(FileTimes::new().set_modified(from.metadata()?.modified()?)).and_then(|()| f.sync_all()));
                let _ = std::fs::remove_file(std::mem::replace(&mut part, beside.clone()));
                put(&part)?;
            }
            let about = file.metadata()?;
            let exact = if self.key.is_some() && target.is_near() { crypt::mark(&file).ok() } else { None };
            Ok(Sent { here, sum, there: There { exact, ..there_now(&about) }, at: crate::names::now() })
        })();
        match result {
            Ok(sent) => {
                record.set(&task.path, sent);
                Ok(())
            }
            Err(e) => {
                let _ = std::fs::remove_file(&part);
                if exists(&file) || !record.sent.contains_key(&task.path) {
                    record.end(&task.path);
                } else {
                    // It went to the earlier versions, and nothing came in its place
                    repair(self.backup, target, self.memory, record);
                }
                Err(e)
            }
        }
    }

    /// Nothing is replaced that the look has not seen.
    fn check_there(&self, target: &Target, file: &Path, seen: Option<&There>) -> Outcome<()> {
        if !is_there(target) {
            return Err(Fault::Cloud(Wait::Away));
        }
        match (stat(file)?, seen) {
            (None, None) => Ok(()),
            (Some(now), Some(seen)) if now.is_file() && there_now(&now).size == seen.size && there_now(&now).time == seen.time => Ok(()),
            _ => Err(Fault::ChangedThere),
        }
    }

    pub fn remove(&self, task: &Task, target: &Target, seen: Option<&There>, record: &mut Record) -> Outcome<()> {
        let file = self.backup.there(target, &task.shown);
        self.check_there(target, &file, seen)?;
        if seen.is_some() {
            keep_version(self.backup, target, &file, &task.path, &self.stamp, false)?;
        }
        record.forget(&task.path);
        Ok(())
    }
}

#[derive(Default)]
struct Shown {
    detail: String,
    paused: bool,
    finished: bool,
    failed: bool,
    left: usize,
    speed: String,
    counted: Option<(Instant, u64)>,
}

/// What a copy has done.
#[derive(Debug, Default)]
pub struct Report {
    /// For each cloud: the files that have come there now
    pub copied: Vec<Vec<PathBuf>>,
    /// The cloud, the file and the reason
    pub faults: Vec<(usize, PathBuf, Fault)>,
}

impl Report {
    /// Why a whole cloud was left out, or the first file that did not work.
    pub fn problem(&self, n: usize) -> Option<(Option<&Path>, &Fault)> {
        let of_cloud = || self.faults.iter().filter(move |f| f.0 == n);
        let whole = of_cloud().find(|f| matches!(f.2, Fault::Cloud(_) | Fault::Low));
        whole.map(|f| (None, &f.2)).or_else(|| of_cloud().next().map(|f| (Some(f.1.as_path()), &f.2)))
    }
}

/// One copy of one backup to all of its clouds.
pub struct Run {
    title: String,
    pub backup: Backup,
    tasks: Vec<Task>,
    pub cancel: Cancel,
    pub leaves_room: bool,
    shown: Mutex<Shown>,
    changed: Condvar,
    total: u64,
    /// Ends after the file that is being copied: the program is closed
    is_last: std::sync::atomic::AtomicBool,
}

impl Run {
    pub fn new(backup: &Backup, tasks: Vec<Task>) -> Run {
        let total = tasks.iter().map(|task| (task.size + 1000) * task.to.len() as u64).sum();
        let cancel = Cancel::default();
        cancel.expect(total);
        let shown = Shown { left: tasks.len(), ..Default::default() };
        Run {
            title: tf("Backup “{0}”", &[&backup.name]),
            backup: backup.clone(),
            tasks,
            cancel,
            leaves_room: true,
            shown: Mutex::new(shown),
            changed: Condvar::new(),
            total,
            is_last: Default::default(),
        }
    }

    fn shown(&self) -> MutexGuard<'_, Shown> {
        self.shown.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Files that are still to be copied.
    pub fn left(&self) -> usize {
        self.shown().left
    }

    pub fn finish_file(&self) {
        self.is_last.store(true, std::sync::atomic::Ordering::Relaxed);
        self.pause(false);
    }

    fn rest(&self) -> Outcome<()> {
        let mut shown = self.shown();
        while shown.paused {
            self.cancel.check()?;
            shown = self.changed.wait_timeout(shown, Duration::from_millis(200)).unwrap_or_else(|e| e.into_inner()).0;
        }
        Ok(self.cancel.check()?)
    }

    pub fn run(&self, memory: &Path, key: Option<&Key>, records: &mut [Record]) -> Report {
        let _doing = log::doing(Area::Cloud);
        let hold = || self.rest();
        let copier = Copier { backup: &self.backup, memory, key, stamp: stamp(crate::names::now()), cancel: &self.cancel, leaves_room: self.leaves_room, hold: &hold };
        let mut report = Report { copied: vec![Vec::new(); self.backup.targets.len()], ..Default::default() };
        let mut closed: HashMap<usize, ()> = HashMap::new();
        let mut later: Vec<(&Task, usize)> = Vec::new();
        let all = self.tasks.iter().flat_map(|task| task.to.iter().map(move |to| (task, to)));
        'files: for (task, (n, seen)) in all {
            let is_first = task.to[0].0 == *n;
            if is_first {
                self.shown().detail = task.shown.display().to_string();
            }
            if !closed.contains_key(n) {
                let before = self.cancel.done();
                match self.one(&copier, task, *n, seen.as_ref(), &mut records[*n]) {
                    Ok(()) => report.copied[*n].push(task.shown.clone()),
                    Err(Fault::Cancelled) => break 'files,
                    Err(Fault::Busy) => later.push((task, *n)),
                    Err(fault) => {
                        if matches!(fault, Fault::Cloud(_) | Fault::Low) {
                            closed.insert(*n, ());
                        }
                        report.faults.push((*n, task.shown.clone(), fault));
                    }
                }
                self.catch_up(before, task.size + 1000);
            } else {
                self.cancel.advance(task.size as usize + 1000);
            }
            if task.to.last().is_some_and(|to| to.0 == *n) {
                self.shown().left -= 1;
                if self.is_last.load(std::sync::atomic::Ordering::Relaxed) {
                    self.cancel.cancel();
                    break;
                }
            }
        }
        for (task, n) in later {
            let seen = task.to.iter().find(|to| to.0 == n).and_then(|to| to.1);
            match self.one(&copier, task, n, seen.as_ref(), &mut records[n]) {
                Ok(()) => report.copied[n].push(task.shown.clone()),
                Err(Fault::Cancelled) => break,
                Err(fault) => report.faults.push((n, task.shown.clone(), fault)),
            }
        }
        report.faults.iter().for_each(|(n, path, why)| why.log(path, &self.backup.targets[*n]));
        records.iter().for_each(Record::keep);
        let _ = std::fs::remove_dir(parts_folder(memory));
        let mut shown = self.shown();
        shown.failed = self.cancel.is_set() || !report.faults.is_empty();
        shown.detail = if self.cancel.is_set() {
            t("Cancelled").into()
        } else {
            report.faults.first().map_or(String::new(), |(n, path, why)| format!("{}: {}", path.display(), why.text(&self.backup.targets[*n])))
        };
        shown.finished = true;
        report
    }

    fn one(&self, copier: &Copier, task: &Task, n: usize, seen: Option<&There>, record: &mut Record) -> Outcome<()> {
        self.rest()?;
        let target = &self.backup.targets[n];
        match task.act {
            Act::Copy => copier.copy(task, target, seen, record),
            Act::Remove => copier.remove(task, target, seen, record),
        }
    }

    /// A file that could not be read to its end counts as well, or the bar would never be full.
    fn catch_up(&self, before: u64, size: u64) {
        self.cancel.advance((before + size).saturating_sub(self.cancel.done()) as usize);
    }
}

impl Work for Run {
    fn title(&self) -> &str {
        &self.title
    }

    fn state(&self) -> transfer::State {
        let mut shown = self.shown();
        let done = self.cancel.done();
        match shown.counted {
            Some((when, before)) if when.elapsed() >= Duration::from_secs(1) => {
                let speed = done.saturating_sub(before) as f64 / when.elapsed().as_secs_f64();
                shown.speed = if speed < 1.0 { String::new() } else { format!("{}/s", size_text(speed as i64)) };
                shown.counted = Some((Instant::now(), done));
            }
            None => shown.counted = Some((Instant::now(), done)),
            _ => {}
        }
        let part = if shown.finished && !shown.failed { 1.0 } else { (done as f64 / self.total.max(1) as f64).min(0.99) };
        let speed = if shown.finished { String::new() } else { decimal(shown.speed.clone()) };
        transfer::State { part, speed, detail: shown.detail.clone(), paused: shown.paused, is_cut_off: false, finished: shown.finished, failed: shown.failed }
    }

    fn pause(&self, pause: bool) {
        self.shown().paused = pause;
        self.changed.notify_all();
    }

    fn cancel(&self) {
        self.cancel.cancel();
        self.changed.notify_all();
    }
}

/// Opens the records of all clouds. Whoever has them is the only one that works on this backup.
pub fn open_records(backup: &Backup, memory: &Path) -> Result<Vec<Record>> {
    std::fs::create_dir_all(memory)?;
    Ok(backup.targets.iter().map(|target| Record::open(&super::look::record_path(memory, target))).collect())
}
