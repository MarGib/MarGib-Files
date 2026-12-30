//! What differs between this computer and each of the clouds. Lists of folders are enough for it; the contents of files are
//! read only when both of them are on this computer.

use super::plan::{Backup, Target};
use crate::disks::{is_attached, mount_of, server_of};
use crate::text::{t, tf};
use crate::www::compare::{State, files_here, is_changed, judge};
use crate::www::record::{Here, Record, Sent, There, key};
use crate::www::skip::{Skip, holds_secrets, is_own};
use crate::{Cancel, Error, Result, checksums, crypt, names};
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::path::{Path, PathBuf};

/// Clouds and disks keep the time less exactly
const CLOSE: i64 = 2;
/// More changes than this at a time look like a program that destroys files
const MANY: usize = 20;
/// In a record: the user does not want this file in the cloud as long as it does not change
const LEFT: u64 = u64::MAX;
/// So many files of an account are asked for their password when no record knows them
const ASKED: usize = 50;
/// The longest path that OneDrive takes, without its own folder
const LONGEST: usize = 400;

/// Why nothing can be copied to a cloud now.
#[derive(Clone, Debug, PartialEq)]
pub enum Wait {
    /// Its folder is not there, or nothing is attached to it
    Away,
    /// The folder is there, but the copy in it is gone
    Emptied,
    /// Files with another password are in the folder of the copy
    Foreign,
    Other(String),
}

impl Wait {
    pub fn text(&self, target: &Target) -> String {
        match self {
            Wait::Away => tf("The folder of {0} is not there, the copy waits.", &[&target.name]),
            Wait::Foreign => tf(
                "The folder of this copy in {0} holds files with another password, so nothing is copied there. Change the password in the settings of the backup, then a new folder begins.",
                &[&target.name],
            ),
            Wait::Emptied => tf("The copy is no longer in {0}. Check whether its program is signed in.", &[&target.name]),
            Wait::Other(why) => why.clone(),
        }
    }
}

/// A file as it is in one of the clouds.
#[derive(Clone, Debug, PartialEq)]
pub struct InCloud {
    pub state: State,
    pub there: Option<There>,
}

/// A file that is not the same everywhere.
#[derive(Clone, Debug, PartialEq)]
pub struct Line {
    /// From the folder of the copy, without the ending of encrypted files
    pub path: PathBuf,
    /// The same in the letters of this computer or of the first cloud that has it
    pub shown: PathBuf,
    pub here: Option<Here>,
    /// In the order of the clouds; None where nobody could look
    pub each: Vec<Option<InCloud>>,
}

impl Line {
    pub fn size(&self) -> u64 {
        self.here.map(|h| h.size).or_else(|| self.each.iter().flatten().find_map(|c| c.there).map(|t| t.size)).unwrap_or(0)
    }

    pub fn has(&self, is: impl Fn(State) -> bool) -> bool {
        self.each.iter().flatten().any(|c| is(c.state))
    }

    /// The groups of the preview: a file stands in the first one that fits.
    pub fn group(&self) -> Group {
        if self.has(|s| {
            matches!(s, State::Newer | State::Both | State::DeletedHereChangedThere | State::DeletedThere | State::DeletedThereChangedHere | State::Differs | State::Unchecked)
        }) {
            Group::ChangedThere
        } else if self.has(State::is_to_send) {
            Group::ToCopy
        } else if self.has(|s| s == State::DeletedHere) {
            Group::DeletedHere
        } else {
            Group::OnlyThere
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Group {
    ToCopy,
    ChangedThere,
    DeletedHere,
    OnlyThere,
}

/// What looks like a program that locks files for a ransom.
#[derive(Clone, Debug, PartialEq)]
pub enum Alarm {
    /// So many files of the copy have changed, of so many
    Changed(usize, usize),
    /// So many files have got this new ending
    Ending(usize, String),
}

impl Alarm {
    pub fn text(&self) -> String {
        match self {
            Alarm::Changed(count, all) => tf(
                "{0} of {1} files have changed at once. If it was not you, copy nothing and check this computer.",
                &[&names::grouped(*count as i64), &names::grouped(*all as i64)],
            ),
            Alarm::Ending(count, ending) => {
                tf("{0} files have got the new ending “{1}” at once. If it was not you, copy nothing and check this computer.", &[&names::grouped(*count as i64), ending])
            }
        }
    }
}

/// What lies in the folder of one cloud and can be on its way to the account.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Arrived {
    /// Without the ending of encrypted files, only for a cloud whose program can be asked
    pub files: Vec<PathBuf>,
    /// Files of the copy that are not there as they are here, without those that the user has left alone
    pub missing: usize,
    /// Every file of the copy is there as it is here
    pub is_whole: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Look {
    pub lines: Vec<Line>,
    /// Files that are the same everywhere
    pub same: usize,
    pub waits: Vec<Option<Wait>>,
    pub skipped: Vec<PathBuf>,
    /// Links are not followed
    pub links: usize,
    /// Folders that could not be read, and folders of the user that are not there now
    pub closed: Vec<PathBuf>,
    pub odd: Vec<PathBuf>,
    /// Names that this cloud does not take, by its place in the list
    pub refused: Vec<(usize, PathBuf)>,
    /// Files that may hold passwords, for the question at the first look
    pub secrets: Vec<PathBuf>,
    pub alarm: Option<Alarm>,
    /// In the order of the clouds
    pub arrived: Vec<Arrived>,
    /// Everything that is copied
    pub files: usize,
    pub size: u64,
    pub at: i64,
}

impl Look {
    pub fn count(&self, group: Group) -> usize {
        self.lines.iter().filter(|l| l.group() == group).count()
    }

    /// How many files and bytes go to one cloud when everything is copied that needs no decision.
    pub fn to_copy(&self, target: usize) -> (usize, u64) {
        let is_to_send = |l: &&Line| l.each.get(target).and_then(|c| c.as_ref()).is_some_and(|c| c.state.is_to_send());
        self.lines.iter().filter(is_to_send).fold((0, 0), |(count, size), l| (count + 1, size + l.size()))
    }

    /// Whether every file is in every cloud, and nothing there waits for a decision.
    pub fn is_complete(&self) -> bool {
        let is_open = |l: &Line| matches!(l.group(), Group::ToCopy | Group::ChangedThere);
        self.alarm.is_none() && self.waits.iter().all(Option::is_none) && !self.lines.iter().any(is_open)
    }

    /// Something that only the user can decide.
    pub fn needs_user(&self) -> bool {
        self.alarm.is_some() || !self.secrets.is_empty() || self.lines.iter().any(|l| l.has(State::is_conflict) || l.has(|s| s == State::Newer))
    }
}

/// Whether the folder of a cloud is there. An empty folder where nothing is attached is not the cloud.
pub fn is_there(target: &Target) -> bool {
    if server_of(&target.path).is_some() {
        return is_attached(&target.path) && target.path.is_dir();
    }
    target.path.is_dir()
        && (!target.is_disk
            || mount_of(&target.path).is_some_and(|m| m.point == target.path || m.point != Path::new("/") && target.path.starts_with(&m.point) && m.kind.starts_with("fuse")))
}

pub fn record_path(memory: &Path, target: &Target) -> PathBuf {
    memory.join(format!("{}.record", target.id))
}

/// Why OneDrive would not take this name. Other clouds take what Ubuntu takes.
fn is_refused(target: &Target, path: &Path) -> bool {
    let is_bad = |name: &OsStr| {
        let name = name.to_string_lossy();
        let stem = name.split('.').next().unwrap_or_default().to_ascii_uppercase();
        let is_device = matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
            || stem.len() == 4 && (stem.starts_with("COM") || stem.starts_with("LPT")) && stem.ends_with(|c: char| c.is_ascii_digit());
        name.contains(['"', '*', ':', '<', '>', '?', '\\', '|']) || name.ends_with([' ', '.']) || name.starts_with(' ') || is_device || name.starts_with("~$")
    };
    target.service == "OneDrive" && (path.iter().any(is_bad) || path.as_os_str().len() > LONGEST)
}

/// The user has decided that the clouds stay as they are for this file, until it changes here again.
pub fn leave(backup: &Backup, line: &Line, records: &mut [Record], cancel: &Cancel) -> Result<()> {
    let Some(here) = line.here else { return Ok(()) };
    let sum = checksums::sha256(&backup.here(&line.shown).unwrap_or_default(), cancel)?;
    for (one, record) in line.each.iter().zip(records) {
        let Some(one) = one.as_ref().filter(|o| o.state.is_conflict() || o.state == State::Newer) else { continue };
        let there = one.there.unwrap_or(There { size: LEFT, ..there_of(here) });
        record.set(&line.path, Sent { here, sum: sum.clone(), there, at: names::now() });
    }
    Ok(())
}

/// What is in one cloud. A folder of the copy that is not there yet is empty.
struct Theirs {
    files: HashMap<PathBuf, (PathBuf, There)>,
    closed: Vec<PathBuf>,
}

fn there_of(here: Here) -> There {
    There { size: here.size, time: here.seconds(), is_rough: false, exact: None, mode: None }
}

fn list_cloud(backup: &Backup, target: &Target, is_known: bool, cancel: &Cancel) -> std::result::Result<Theirs, Wait> {
    if !is_there(target) {
        return Err(Wait::Away);
    }
    let base = backup.base(target);
    if !base.is_dir() {
        return if is_known { Err(Wait::Emptied) } else { Ok(Theirs { files: HashMap::new(), closed: Vec::new() }) };
    }
    let versions = Skip::new([format!("/{}", backup.versions)]);
    let all = files_here(&base, &versions, false, cancel).map_err(|e| Wait::Other(e.to_string()))?;
    let plain = |path: PathBuf| match path.file_name().and_then(OsStr::to_str).filter(|_| backup.is_encrypted()).and_then(crypt::plain_name) {
        Some(name) => path.with_file_name(name),
        None => path,
    };
    let is_whole = |path: &Path| !is_own(path);
    let files = all.files.into_iter().filter(|(path, _)| is_whole(path)).map(|(path, (shown, here))| (plain(path), (plain(shown), there_of(here)))).collect();
    Ok(Theirs { files, closed: all.closed })
}

/// The encrypted files of a folder.
fn coded(base: &Path) -> Vec<(PathBuf, Here)> {
    let all = files_here(base, &Skip::new(Vec::<String>::new()), false, &Cancel::default());
    let is_coded = |path: &Path| path.file_name().and_then(OsStr::to_str).is_some_and(|n| crypt::plain_name(n).is_some());
    all.map(|all| all.files.into_values().filter(|(path, _)| is_coded(path)).map(|(path, here)| (base.join(path), here)).collect()).unwrap_or_default()
}

pub fn holds_coded(base: &Path) -> bool {
    !coded(base).is_empty()
}

/// A file of the copy that can tell the password, the one that is read soonest.
pub fn smallest_coded(backup: &Backup) -> Option<PathBuf> {
    let mut all: Vec<_> = backup.targets.iter().filter(|t| is_there(t)).flat_map(|t| coded(&backup.base(t))).collect();
    all.sort_by_key(|(_, here)| here.size);
    all.into_iter().map(|a| a.0).find(|file| crypt::salt_of(file) == backup.salt)
}

/// Whether the folder holds files with another password. Every password has a salt of its own, and it is at the beginning
/// of each file. The files that this backup has put there itself need no look.
fn is_foreign(backup: &Backup, target: &Target, theirs: &Theirs, record: &Record) -> bool {
    let is_own = |path: &Path, there: &There| record.sent.get(path).is_some_and(|s| !s.sum.is_empty() && s.there.size == there.size && is_close(s.there.time, there.time));
    let to_ask = theirs.files.iter().filter(|(path, (_, there))| !is_own(path, there)).map(|(_, (shown, _))| backup.there(target, shown));
    let is_other = |file: PathBuf| crypt::salt_of(&file).is_some_and(|salt| Some(salt) != backup.salt);
    // Every answer of an account takes a while
    backup.is_encrypted() && to_ask.take(if target.is_disk { ASKED } else { usize::MAX }).any(is_other)
}

/// The same just before the first file goes into a folder, which may have been filled since the look.
pub fn check_folder(backup: &Backup, target: &Target, record: &Record, cancel: &Cancel) -> std::result::Result<(), Wait> {
    match list_cloud(backup, target, false, cancel) {
        Ok(theirs) if is_foreign(backup, target, &theirs, record) => Err(Wait::Foreign),
        theirs => theirs.map(drop),
    }
}

pub fn size_there(backup: &Backup, size: u64) -> u64 {
    if backup.is_encrypted() { crypt::coded_size(size) } else { size }
}

fn is_close(a: i64, b: i64) -> bool {
    (a - b).abs() <= CLOSE
}

/// Whether the contents in the cloud are still the ones that were copied. Only for files on this computer.
fn is_untouched(backup: &Backup, sent: &Sent, file: &Path, cancel: &Cancel) -> bool {
    if backup.is_encrypted() {
        return sent.there.exact.is_some() && crypt::mark(file).ok() == sent.there.exact;
    }
    !sent.sum.is_empty() && checksums::sha256(file, &cancel.quiet()).is_ok_and(|sum| sum == sent.sum)
}

/// Compares this computer with all clouds. The records learn about files that only look different.
pub fn look(backup: &Backup, memory: &Path, records: &mut [Record], cancel: &Cancel) -> Result<Look> {
    let mut look = Look { at: names::now(), ..Default::default() };
    let mut own: HashMap<PathBuf, (PathBuf, Here)> = HashMap::new();
    // Whether nothing of the user is out of reach. Links stand among the closed folders as well, and nobody follows them
    let mut is_all_read = true;
    for source in &backup.sources {
        let name = Path::new(&source.name);
        let is_known = || records.iter().any(|r| r.sent.keys().any(|p| p.starts_with(name)));
        let files = match files_here(&source.path, &backup.skip, false, cancel) {
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            // A disk that is not there leaves an empty folder. That never means that everything was deleted
            Ok(files) if !files.files.is_empty() || !is_known() => files,
            _ => {
                look.closed.push(key(name));
                is_all_read = false;
                continue;
            }
        };
        is_all_read &= files.closed.len() == files.links && files.odd.is_empty();
        own.extend(files.files.into_iter().map(|(path, (shown, here))| (key(name).join(path), (name.join(shown), here))));
        look.skipped.extend(files.skipped.into_iter().filter(|p| !is_own(p)).map(|p| name.join(p)));
        look.closed.extend(files.closed.into_iter().map(|p| key(name).join(p)));
        look.odd.extend(files.odd.into_iter().map(|p| name.join(p)));
        look.links += files.links;
    }
    // Links stand among the closed folders as well, but only so that nothing there counts as deleted
    look.secrets = own.values().filter(|(path, _)| holds_secrets(path)).map(|(path, _)| path.clone()).collect();
    look.secrets.sort();
    if backup.copies_secrets == Some(false) {
        for path in &look.secrets {
            own.remove(&key(path));
        }
        look.skipped.append(&mut look.secrets);
    } else if backup.copies_secrets == Some(true) {
        look.secrets.clear();
    }
    let own_closed: HashSet<PathBuf> = look.closed.iter().cloned().collect();
    let own_skipped: HashSet<PathBuf> = look.skipped.iter().map(|p| key(p)).collect();
    look.files = own.len();
    look.size = own.values().map(|(_, here)| here.size).sum();

    let mut clouds = Vec::new();
    for (target, record) in backup.targets.iter().zip(records.iter_mut()) {
        cancel.check()?;
        super::copy::repair(backup, target, memory, record);
        let theirs = list_cloud(backup, target, !record.sent.is_empty(), cancel);
        let theirs = theirs.and_then(|theirs| if is_foreign(backup, target, &theirs, record) { Err(Wait::Foreign) } else { Ok(theirs) });
        cancel.check()?;
        look.waits.push(theirs.as_ref().err().cloned());
        // An emptied folder is shown file by file, so that the user can begin again
        clouds.push(match theirs {
            Err(Wait::Emptied) => Some(Theirs { files: HashMap::new(), closed: Vec::new() }),
            theirs => theirs.ok(),
        });
    }

    look.arrived =
        look.waits.iter().map(|wait| Arrived { files: Vec::new(), missing: look.odd.len(), is_whole: is_all_read && look.secrets.is_empty() && wait.is_none() }).collect();

    let mut all: HashSet<PathBuf> = own.keys().cloned().collect();
    for (theirs, record) in clouds.iter().zip(records.iter()).filter_map(|(t, r)| Some((t.as_ref()?, r))) {
        all.extend(theirs.files.keys().cloned());
        all.extend(record.sent.keys().cloned());
    }
    let is_below = |set: &HashSet<PathBuf>, path: &Path| !set.is_empty() && path.ancestors().any(|p| set.contains(p));
    for path in all {
        cancel.check()?;
        let here = own.get(&path);
        if here.is_none() && (is_below(&own_closed, &path) || is_below(&own_skipped, &path)) {
            continue;
        }
        let mut line = Line { shown: here.map_or(path.clone(), |h| h.0.clone()), here: here.map(|h| h.1), each: Vec::new(), path };
        for (n, target) in backup.targets.iter().enumerate() {
            let one = match &clouds[n] {
                Some(theirs) if !theirs.closed.iter().any(|c| line.path.starts_with(c)) => judge_one(backup, target, theirs, &mut records[n], &line.path, here, cancel)?,
                _ => None,
            };
            if here.is_none()
                && let Some((shown, _)) = clouds[n].as_ref().and_then(|t| t.files.get(&line.path))
            {
                line.shown = shown.clone();
            }
            if here.is_some() {
                let arrived = &mut look.arrived[n];
                // What the user has left alone may be the same without being there
                let is_same = one.as_ref().is_some_and(|o| o.state == State::Same);
                arrived.missing += usize::from(!is_same);
                match clouds[n].as_ref().and_then(|t| t.files.get(&line.path)).filter(|_| is_same) {
                    None => arrived.is_whole = false,
                    Some((shown, _)) if super::sending::can_tell(target) => arrived.files.push(shown.clone()),
                    Some(_) => {}
                }
            }
            if here.is_some() && one.as_ref().is_some_and(|o| o.state != State::Same) && is_refused(target, &backup.name_there(&line.shown)) {
                look.refused.push((n, line.shown.clone()));
                line.each.push(None);
                continue;
            }
            line.each.push(one);
        }
        if line.has(|s| !matches!(s, State::Same | State::Nowhere)) {
            look.lines.push(line);
        } else if line.each.iter().any(Option::is_some) && line.here.is_some() {
            look.same += 1;
        }
    }
    look.lines.sort_by_cached_key(|l| names::path_key(&l.shown));
    look.skipped.sort();
    look.refused.sort();
    look.alarm = alarm(&look, records);
    Ok(look)
}

fn judge_one(backup: &Backup, target: &Target, theirs: &Theirs, record: &mut Record, path: &Path, here: Option<&(PathBuf, Here)>, cancel: &Cancel) -> Result<Option<InCloud>> {
    let sent = record.sent.get(path).cloned();
    let mut there = theirs.files.get(path).map(|t| t.1);
    if let (Some(sent), Some((shown, now))) = (&sent, theirs.files.get(path)) {
        let is_same = now.size == sent.there.size && (is_close(now.time, sent.there.time) || !target.is_disk && is_untouched(backup, sent, &backup.there(target, shown), cancel));
        if is_same {
            there = Some(There { exact: sent.there.exact, time: sent.there.time, ..*now });
            if now.time != sent.there.time {
                record.set(path, Sent { there: There { exact: sent.there.exact, ..*now }, ..sent.clone() });
            }
        }
    }
    let sent = match (sent, here, there) {
        // The record is lost or on another computer. The copy has kept the time of the file
        (None, Some((_, here)), Some(there)) if there.size == size_there(backup, here.size) && is_close(there.time, here.seconds()) => {
            let exact = if backup.is_encrypted() && !target.is_disk { crypt::mark(&backup.there(target, &theirs.files[path].0)).ok() } else { None };
            let sent = Sent { here: *here, sum: String::new(), there: There { exact, ..there }, at: names::now() };
            record.set(path, sent.clone());
            Some(sent)
        }
        (sent, ..) => sent,
    };
    let is_changed = match (&sent, here) {
        (Some(sent), Some((shown, here))) => {
            let file = backup.here(shown).unwrap_or_default();
            match is_changed(sent, *here, &file, &cancel.quiet()) {
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                // It cannot be read now. Copying will say why
                Err(_) => true,
                Ok(is_changed) => is_changed,
            }
        }
        _ => false,
    };
    if let (Some(sent), None, false) = (&sent, there, is_changed)
        && sent.there.size == LEFT
        && here.is_some()
    {
        return Ok(Some(InCloud { state: State::Same, there: None }));
    }
    // Without the file there, what was left alone begins like a new one
    let sent = sent.filter(|s| s.there.size != LEFT || there.is_some());
    // An encrypted file is larger than its original, so sizes say nothing without a record
    let to_judge =
        there.map(|t| There { size: if sent.is_none() && here.is_some_and(|h| size_there(backup, h.1.size) == t.size) { here.map_or(0, |h| h.1.size) } else { t.size }, ..t });
    let state = judge(sent.as_ref(), here.map(|h| h.1), is_changed, to_judge.as_ref());
    match (state, sent, here) {
        (State::Same, Some(sent), Some((_, here))) if sent.here != *here => {
            let there = record.sent.get(path).map_or(sent.there, |s| s.there);
            record.set(path, Sent { here: *here, there, ..sent });
        }
        (State::Nowhere, Some(_), _) => record.forget(path),
        _ => {}
    }
    // What the copy is compared with before it is replaced has to be what is there now
    Ok((state != State::Nowhere).then_some(InCloud { state, there: theirs.files.get(path).map(|t| t.1) }))
}

fn alarm(look: &Look, records: &[Record]) -> Option<Alarm> {
    let changed = look.lines.iter().filter(|l| l.has(|s| matches!(s, State::Changed | State::Both))).count();
    let known = records.iter().map(|r| r.sent.len()).max().unwrap_or(0);
    if changed > MANY && changed * 10 > known * 3 {
        return Some(Alarm::Changed(changed, known));
    }
    // "a.jpg" is gone and "a.jpg.locked" or "a.locked" has come
    let mut gone: HashSet<PathBuf> = HashSet::new();
    for line in look.lines.iter().filter(|l| l.has(|s| matches!(s, State::DeletedHere | State::DeletedHereChangedThere))) {
        gone.insert(line.path.clone());
        gone.insert(line.path.with_extension(""));
    }
    let mut endings: HashMap<&OsStr, usize> = HashMap::new();
    for line in look.lines.iter().filter(|l| l.here.is_some() && l.has(|s| s == State::New)) {
        if let Some(ending) = line.path.extension().filter(|_| gone.contains(&line.path.with_extension(""))) {
            *endings.entry(ending).or_default() += 1;
        }
    }
    let (ending, count) = endings.into_iter().max_by_key(|e| e.1).filter(|e| e.1 > MANY)?;
    Some(Alarm::Ending(count, format!(".{}", ending.to_string_lossy())))
}

/// The word next to a file, in the column of a cloud.
pub fn word(state: State) -> &'static str {
    match state {
        State::Same | State::Nowhere => t("up to date"),
        State::New => t("new|file"),
        State::Changed => t("changed"),
        State::Newer | State::DeletedHereChangedThere => t("changed there"),
        State::Both => t("changed on both sides"),
        State::DeletedHere => t("deleted here"),
        State::DeletedThere | State::DeletedThereChangedHere => t("missing there"),
        State::OnlyThere => t("only there"),
        State::Differs | State::Unchecked => t("a different one"),
    }
}
