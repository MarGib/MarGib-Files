//! What differs between this computer and the server, and which side has changed.

use super::kept::TEXT;
use super::record::{Here, Record, Sent, There, key};
use super::server::{self, Kind, Problem, Remote, is_fit};
use super::skip::{Skip, is_own};
use crate::folder::Way;
use crate::names::now;
use crate::{Cancel, Error, Result, checksums, fail};
use openssl::sha::Sha256;
use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum State {
    Same,
    /// Only here, and never sent
    New,
    /// Changed here
    Changed,
    /// Changed on the server
    Newer,
    /// Changed here and there
    Both,
    /// Deleted here, on the server as it was sent
    DeletedHere,
    /// Deleted here, and changed on the server
    DeletedHereChangedThere,
    DeletedThere,
    DeletedThereChangedHere,
    /// Gone on both sides, only the record knows it
    Nowhere,
    /// Only on the server, and never seen here
    OnlyThere,
    /// Different sizes, and no record tells which one is newer
    Differs,
    /// The same size, and nobody has compared the contents yet
    Unchecked,
}

impl State {
    /// Goes to the server without another question.
    pub fn way(self) -> Way {
        match self {
            State::Same | State::Nowhere | State::OnlyThere => Way::None,
            State::New | State::Changed | State::DeletedHere => Way::Up,
            State::Newer => Way::Down,
            _ => Way::Both,
        }
    }
    pub fn is_to_send(self) -> bool {
        matches!(self, State::New | State::Changed)
    }
    /// The user has to decide.
    pub fn is_conflict(self) -> bool {
        matches!(self, State::Both | State::DeletedHereChangedThere | State::DeletedThere | State::DeletedThereChangedHere | State::Differs | State::Unchecked)
    }
}

/// A file as the last look has found it.
#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    /// Where the record has it
    pub path: PathBuf,
    /// The same in the letters of each side
    pub here_path: PathBuf,
    pub there_path: PathBuf,
    pub here: Option<Here>,
    pub there: Option<There>,
    pub state: State,
}

/// The table of all cases. `is_changed` tells about the contents here.
pub fn judge(sent: Option<&Sent>, here: Option<Here>, is_changed: bool, there: Option<&There>) -> State {
    let Some(sent) = sent else {
        return match (here, there) {
            (Some(here), Some(there)) if here.size == there.size => State::Unchecked,
            (Some(_), Some(_)) => State::Differs,
            (Some(_), None) => State::New,
            (None, Some(_)) => State::OnlyThere,
            (None, None) => State::Nowhere,
        };
    };
    let is_changed_there = there.is_some_and(|t| !t.is_same(&sent.there));
    match (here.is_some(), there.is_some()) {
        (true, true) => match (is_changed, is_changed_there) {
            (false, false) => State::Same,
            (true, false) => State::Changed,
            (false, true) => State::Newer,
            (true, true) => State::Both,
        },
        (false, true) if is_changed_there => State::DeletedHereChangedThere,
        (false, true) => State::DeletedHere,
        (true, false) if is_changed => State::DeletedThereChangedHere,
        (true, false) => State::DeletedThere,
        (false, false) => State::Nowhere,
    }
}

/// Whether a file here is another one than in the record. Only a different time is no difference.
pub fn is_changed(sent: &Sent, here: Here, path: &Path, cancel: &Cancel) -> Result<bool> {
    if here == sent.here {
        return Ok(false);
    }
    Ok(here.size != sent.here.size || checksums::sha256(path, cancel)? != sent.sum)
}

/// All files here, by their keys, and folders that could not be read.
pub struct Files {
    pub files: HashMap<PathBuf, (PathBuf, Here)>,
    pub skipped: Vec<PathBuf>,
    pub closed: Vec<PathBuf>,
    pub links: usize,
    /// With names that cannot be written down in a record
    pub odd: Vec<PathBuf>,
}

/// Links to folders are not entered. Links to files count as files only when it is asked for.
pub fn files_here(top: &Path, skip: &Skip, with_links: bool, cancel: &Cancel) -> Result<Files> {
    let mut all = Files { files: HashMap::new(), skipped: Vec::new(), closed: Vec::new(), links: 0, odd: Vec::new() };
    let mut folders = vec![PathBuf::new()];
    while let Some(folder) = folders.pop() {
        cancel.check()?;
        let entries = match std::fs::read_dir(top.join(&folder)) {
            Ok(entries) => entries,
            Err(e) if folder.as_os_str().is_empty() => return Err(e.into()),
            Err(_) => {
                all.closed.push(key(&folder));
                continue;
            }
        };
        for entry in entries {
            let entry = entry?;
            let path = folder.join(entry.file_name());
            if !is_fit(&entry.file_name()) {
                all.odd.push(path);
                continue;
            }
            if skip.has(&path) {
                all.skipped.push(path);
                continue;
            }
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_dir() {
                folders.push(path);
                continue;
            }
            if kind.is_symlink() && !with_links {
                all.links += 1;
                all.closed.push(key(&path));
                continue;
            }
            let Ok(about) = (if kind.is_symlink() { entry.path().metadata() } else { entry.metadata() }) else { continue };
            if about.is_file() {
                all.files.insert(key(&path), (path, Here::of(&about)));
            } else if about.is_dir() {
                // Behind a link nobody looks, so nothing there counts as deleted
                all.closed.push(key(&path));
            }
        }
    }
    Ok(all)
}

/// What was on the server at the last look, and what this program has done there since.
#[derive(Clone, Debug, Default)]
pub struct Theirs {
    /// By their keys, with the path in the letters of the server
    pub files: HashMap<PathBuf, (PathBuf, There)>,
    /// Links and other things that are no files are left alone, also when a file here has their name
    strange: HashSet<PathBuf>,
    skipped: Vec<PathBuf>,
    closed: Vec<PathBuf>,
    pub at: i64,
}

impl Theirs {
    /// As the server was when this program was there the last time. Nobody has looked at it since.
    pub fn as_sent(record: &Record) -> Theirs {
        Theirs { files: record.sent.iter().map(|(path, sent)| (path.clone(), (path.clone(), sent.there))).collect(), ..Default::default() }
    }
}

/// Reads the whole folder on the server. `tell` gets the number of files on the way.
pub fn look_there(top: &Path, skip: &Skip, server: &dyn Remote, cancel: &Cancel, tell: &mut dyn FnMut(usize)) -> server::Result<Theirs> {
    let mut theirs = Theirs::default();
    let closed = server.walk(top, cancel, &mut |path, entry| {
        if skip.has(path) {
            if !is_own(path) {
                theirs.skipped.push(path.into());
            }
            return false;
        }
        match entry.kind {
            Kind::File => {
                theirs.files.insert(key(path), (path.into(), There::of(entry)));
                if theirs.files.len() % 100 == 0 {
                    tell(theirs.files.len());
                }
            }
            Kind::Folder => {}
            _ => drop(theirs.strange.insert(key(path))),
        }
        true
    })?;
    theirs.closed = closed.iter().map(|p| key(p)).collect();
    theirs.at = now();
    Ok(theirs)
}

#[derive(Clone, Debug, Default)]
pub struct Survey {
    /// Everything that is not the same
    pub rows: Vec<Row>,
    pub same: usize,
    pub skipped: Vec<PathBuf>,
    /// Folders on one of the sides that could not be read. Nothing is said about what is inside
    pub closed: Vec<PathBuf>,
    /// When the server was looked at
    pub at: i64,
}

impl Survey {
    pub fn count(&self, is: impl Fn(State) -> bool) -> usize {
        self.rows.iter().filter(|r| is(r.state)).count()
    }

    /// What to show next to the names in one folder. A folder has the strongest sign of what is inside.
    pub fn ways_in(&self, folder: &Path, is_there: bool) -> HashMap<OsString, Way> {
        let mut ways = HashMap::new();
        let mut add = |path: &Path, way: Way| {
            if let Some(name) = path.strip_prefix(folder).ok().and_then(|p| p.iter().next()) {
                let known = ways.entry(name.to_os_string()).or_insert(way);
                *known = way.max(*known);
            }
        };
        for row in self.rows.iter().filter(|r| r.state.way() != Way::None) {
            add(if is_there { &row.there_path } else { &row.here_path }, row.state.way());
        }
        for path in self.skipped.iter().filter(|p| p.parent() == Some(folder)) {
            add(path, Way::Skipped);
        }
        ways
    }

    /// Files of the same size without a record that are worth comparing by themselves, and their size together.
    pub fn small_unchecked(&self) -> (usize, u64) {
        let sizes = self.rows.iter().filter(|r| r.state == State::Unchecked).filter_map(|r| r.there).map(|t| t.size).filter(|s| *s <= TEXT);
        sizes.fold((0, 0), |(count, all), size| (count + 1, all + size))
    }
}

/// Compares what is here now with what the server had at the last look. The record learns about files that were only
/// touched, and about those that are gone everywhere.
pub fn survey(top: &Path, skip: &Skip, theirs: &Theirs, record: &mut Record, cancel: &Cancel) -> Result<Survey> {
    let here = files_here(top, skip, true, cancel)?;
    // A disk that is not there leaves an empty folder. That never means that everything was deleted
    if here.files.is_empty() && !record.sent.is_empty() {
        return fail("The folder of the website is empty. Is its disk connected?");
    }
    let skipped: HashSet<PathBuf> = here.skipped.into_iter().filter(|p| !is_own(p)).chain(theirs.skipped.iter().cloned()).collect();
    let closed = here.closed.into_iter().chain(theirs.closed.iter().cloned()).collect();
    let mut survey = Survey { skipped: skipped.into_iter().collect(), closed, at: theirs.at, ..Default::default() };
    let known: Vec<PathBuf> = record.sent.keys().cloned().collect();
    let names: HashSet<&PathBuf> = here.files.keys().chain(theirs.files.keys()).chain(&known).collect();
    for name in names {
        cancel.check()?;
        let is_below = |above: &PathBuf| name.starts_with(above);
        if theirs.strange.iter().any(is_below) || survey.closed.iter().any(is_below) || skip.has_within(name) {
            continue;
        }
        let (own, other) = (here.files.get(name), theirs.files.get(name));
        let sent = record.sent.get(name).cloned();
        let is_changed = match (&sent, own) {
            (Some(sent), Some((path, here))) => match is_changed(sent, *here, &top.join(path), cancel) {
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                // It cannot be read now, so nothing is known
                Err(_) => continue,
                Ok(is_changed) => is_changed,
            },
            _ => false,
        };
        let state = judge(sent.as_ref(), own.map(|o| o.1), is_changed, other.map(|o| &o.1));
        match (state, sent, own, other) {
            (State::Same, Some(sent), Some((_, here)), Some((_, there))) => {
                // A look at one file tells more than a list
                let there = There { exact: there.exact.or(sent.there.exact), ..*there };
                record.set(name, Sent { here: *here, there, ..sent });
                survey.same += 1;
                continue;
            }
            (State::Nowhere, ..) => {
                record.forget(name);
                continue;
            }
            _ => {}
        }
        let (here_path, there_path) = (own.map(|o| o.0.clone()), other.map(|o| o.0.clone()));
        survey.rows.push(Row {
            path: name.clone(),
            here_path: here_path.clone().or(there_path.clone()).unwrap_or(name.clone()),
            there_path: there_path.or(here_path).unwrap_or(name.clone()),
            here: own.map(|o| o.1),
            there: other.map(|o| o.1),
            state,
        });
    }
    survey.rows.sort_by_cached_key(|r| crate::names::path_key(&r.path));
    survey.skipped.sort();
    Ok(survey)
}

struct Count(Sha256);

impl Write for Count {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.update(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Compares the contents of files that have the same size but no record, several at a time. Those that are the same come
/// into the record. What was found out stays in the survey also when it was stopped.
pub fn check_contents(
    top: &Path,
    there: &Path,
    survey: &mut Survey,
    record: &Mutex<Record>,
    server: &dyn Remote,
    only: &dyn Fn(&Row) -> bool,
    cancel: &Cancel,
) -> server::Result<()> {
    let rows: Vec<(&mut Row, Here, There)> =
        survey.rows.iter_mut().filter(|r| r.state == State::Unchecked && only(r)).filter_map(|r| r.here.zip(r.there).map(|(here, there)| (r, here, there))).collect();
    if rows.is_empty() {
        return Ok(());
    }
    cancel.expect(rows.iter().map(|r| r.1.size + r.2.size + 1000).sum());
    let lanes = server.lanes().min(rows.len());
    let rows = Mutex::new(rows.into_iter());
    let next = || rows.lock().unwrap_or_else(|e| e.into_inner()).next();
    let lane = || -> server::Result<()> {
        while let Some((row, here, on_server)) = next() {
            cancel.check()?;
            let sum = checksums::sha256(&top.join(&row.here_path), cancel);
            let mut count = Count(Sha256::new());
            match server.fetch(&there.join(&row.there_path), &mut count, cancel) {
                Err(e @ (Problem::Lost(_) | Problem::Cancelled)) => return Err(e),
                Ok(()) if sum.as_ref().is_ok_and(|s| *s == super::kept::hex(&count.0.finish())) => {
                    row.state = State::Same;
                    let sent = Sent { here, sum: sum.unwrap_or_default(), there: on_server, at: now() };
                    record.lock().unwrap_or_else(|e| e.into_inner()).set(&row.path, sent);
                }
                Ok(()) if sum.is_ok() => row.state = State::Differs,
                _ => {}
            }
            cancel.advance(1000);
        }
        Ok(())
    };
    let result = std::thread::scope(|scope| {
        let others: Vec<_> = (1..lanes).map(|_| scope.spawn(lane)).collect();
        let own = lane();
        others.into_iter().map(|o| o.join().unwrap_or(Err(Problem::Cancelled))).fold(own, |all, one| all.and(one))
    });
    let before = survey.rows.len();
    survey.rows.retain(|r| r.state != State::Same);
    survey.same += before - survey.rows.len();
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every line of the table, with the clock of the server hours away from the one here.
    #[test]
    fn the_whole_table() {
        for ahead in [5 * 3600, -3 * 3600] {
            let here = Here { size: 5, time: 1_000_000_000_000 };
            let there = There { size: 5, time: 1000 + ahead, is_rough: false, exact: None, mode: None };
            let sent = Sent { here, sum: String::new(), there, at: 0 };
            let other = There { time: 1001 + ahead, ..there };
            let of = |here: Option<bool>, there: Option<&There>| judge(Some(&sent), here.map(|_| sent.here), here == Some(true), there);
            assert_eq!(of(Some(false), Some(&there)), State::Same);
            assert_eq!(of(Some(true), Some(&there)), State::Changed);
            assert_eq!(of(Some(false), Some(&other)), State::Newer);
            assert_eq!(of(Some(true), Some(&other)), State::Both);
            assert_eq!(of(None, Some(&there)), State::DeletedHere);
            assert_eq!(of(None, Some(&other)), State::DeletedHereChangedThere);
            assert_eq!(of(Some(false), None), State::DeletedThere);
            assert_eq!(of(Some(true), None), State::DeletedThereChangedHere);
            assert_eq!(of(None, None), State::Nowhere);
            assert_eq!(judge(None, Some(here), false, None), State::New);
            assert_eq!(judge(None, None, false, Some(&there)), State::OnlyThere);
            assert_eq!(judge(None, Some(here), false, Some(&there)), State::Unchecked);
            assert_eq!(judge(None, Some(here), false, Some(&There { size: 6, ..there })), State::Differs);
        }
    }
}
