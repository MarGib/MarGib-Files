//! What has changed since the last commit.

use super::run::{Problem, Result, paths};
use super::{Repository, Unfinished};
use std::collections::{HashMap, HashSet};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

/// Without the last option Git runs programs from the settings of repositories inside of this one.
const STATUS: [&str; 6] = ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignore-submodules=dirty"];
const LIMIT: Duration = Duration::from_secs(10);
/// New files are listed one by one only up to this number
const MOST_NEW: usize = 10_000;

/// From the least to the most important.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Sign {
    /// A folder with changes inside
    Inside,
    Deleted,
    Changed,
    New,
    Renamed,
    Conflict,
}

impl Sign {
    pub fn letter(self) -> &'static str {
        match self {
            Sign::Inside => "•",
            Sign::Deleted => "D",
            Sign::Changed => "M",
            Sign::New => "N",
            Sign::Renamed => "R",
            Sign::Conflict => "!",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Change {
    /// From the folder of the repository
    pub path: PathBuf,
    pub sign: Sign,
    /// The name before
    pub from: Option<PathBuf>,
    /// Git does not know the file yet
    pub is_untracked: bool,
    /// Another program has prepared one part of the changes, and there are more
    pub is_partly_prepared: bool,
    /// A whole new folder, or a repository inside of this one
    pub is_folder: bool,
}

impl Change {
    /// Both names, because a new name is recorded and taken back as one thing.
    pub fn paths(&self) -> impl Iterator<Item = &Path> {
        self.from.as_deref().into_iter().chain([self.path.as_path()])
    }
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Status {
    /// None without a branch
    pub branch: Option<String>,
    /// None before the first commit
    pub commit: Option<String>,
    pub upstream: Option<String>,
    /// To send and to get. None when the branch of the server does not exist (any more).
    pub distance: Option<(u32, u32)>,
    pub changes: Vec<Change>,
    /// Only one folder was looked at, because the whole repository takes too long
    pub is_partial: bool,
}

/// Signs for the list of one folder.
#[derive(Default, Debug, PartialEq)]
pub struct Signs {
    /// Everything in the folder is new
    pub all_new: bool,
    names: HashMap<OsString, Sign>,
}

impl Signs {
    pub fn get(&self, name: &OsStr) -> Option<Sign> {
        self.names.get(name).copied().or(self.all_new.then_some(Sign::New))
    }
}

/// What makes sense to do now. The window gives this button its color, and never changes what a button does.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Next {
    Solve,
    Finish(Unfinished),
    Pull(u32),
    Commit(usize),
    Push(u32),
    /// The server does not know the branch yet
    PushBranch,
}

impl Status {
    pub fn next(&self, unfinished: Option<Unfinished>, has_server: bool) -> Option<Next> {
        if self.changes.iter().any(|c| c.sign == Sign::Conflict) {
            return Some(Next::Solve);
        }
        if let Some(what) = unfinished {
            return Some(Next::Finish(what));
        }
        let (ahead, behind) = self.distance.unwrap_or_default();
        if behind > 0 {
            return Some(Next::Pull(behind));
        }
        if !self.changes.is_empty() {
            return Some(Next::Commit(self.changes.len()));
        }
        if ahead > 0 {
            return Some(Next::Push(ahead));
        }
        let is_new = has_server && self.distance.is_none() && self.branch.is_some() && self.commit.is_some();
        is_new.then_some(Next::PushBranch)
    }

    /// The output of `git status --porcelain=v2 -z --branch`. Lines of an unknown kind are passed over, as Git asks.
    pub fn parse(out: &[u8]) -> Status {
        let mut status = Status::default();
        let mut lines = out.split(|b| *b == 0);
        while let Some(line) = lines.next() {
            let words = |count| line.splitn(count, |b| *b == b' ').collect::<Vec<_>>();
            let change = match line.first() {
                Some(b'#') => {
                    status.header(&String::from_utf8_lossy(line));
                    None
                }
                Some(b'1') => words(9).get(..9).and_then(|w| change(w[1], w[2], w[8], None)),
                Some(b'2') => {
                    let from = lines.next();
                    words(10).get(..10).and_then(|w| change(w[1], w[2], w[9], from.filter(|_| w[8].starts_with(b"R"))))
                }
                Some(b'u') => words(11).get(..11).and_then(|w| change(b"U", w[2], w[10], None)),
                Some(b'?') => line.get(2..).and_then(|path| change(b"?", b"N...", path, None)),
                _ => None,
            };
            status.changes.extend(change);
        }
        status
    }

    fn header(&mut self, line: &str) {
        let known = |value: &str| (!value.starts_with('(')).then(|| value.to_string());
        match line.strip_prefix("# branch.").and_then(|l| l.split_once(' ')) {
            Some(("oid", value)) => self.commit = known(value),
            Some(("head", value)) => self.branch = (value != "(detached)").then(|| value.to_string()),
            Some(("upstream", value)) => self.upstream = Some(value.into()),
            Some(("ab", value)) => self.distance = value.split_once(' ').and_then(|(a, b)| Some((a.strip_prefix('+')?.parse().ok()?, b.strip_prefix('-')?.parse().ok()?))),
            _ => {}
        }
    }

    /// Signs for the names in a folder, given from the folder of the repository.
    pub fn signs_in(&self, folder: &Path) -> Signs {
        let mut signs = Signs::default();
        for change in &self.changes {
            if change.is_folder && change.is_untracked && folder.starts_with(&change.path) {
                signs.all_new = true;
            }
            for path in change.paths() {
                let Ok(rest) = path.strip_prefix(folder) else { continue };
                let mut parts = rest.components();
                let Some(Component::Normal(name)) = parts.next() else { continue };
                let is_here = parts.next().is_none();
                let sign = match change.sign {
                    // What is gone has no row, and the old name neither
                    _ if is_here && (change.sign == Sign::Deleted || path != change.path) => continue,
                    Sign::Conflict => Sign::Conflict,
                    sign if is_here => sign,
                    _ => Sign::Inside,
                };
                match signs.names.get_mut(name) {
                    Some(known) => *known = sign.max(*known),
                    None => {
                        signs.names.insert(name.into(), sign);
                    }
                }
            }
        }
        signs
    }
}

/// `XY` is what was prepared for the next commit, and what has changed since.
fn change(xy: &[u8], sub: &[u8], path: &[u8], from: Option<&[u8]>) -> Option<Change> {
    let clean = |bytes: &[u8]| PathBuf::from(OsStr::from_bytes(bytes.strip_suffix(b"/").unwrap_or(bytes)));
    let is_folder = sub.first() == Some(&b'S') || path.ends_with(b"/");
    let is_untracked = xy == b"?";
    let sign = match xy {
        b"U" => Sign::Conflict,
        b"?" => Sign::New,
        [_, b'D'] | [b'D', _] => Sign::Deleted,
        _ if from.is_some() => Sign::Renamed,
        [b'A' | b'C', _] | [_, b'A' | b'C'] => Sign::New,
        [_, _] => Sign::Changed,
        _ => return None,
    };
    let is_partly_prepared = matches!(xy, [a, b] if *a != b'.' && *b != b'.');
    Some(Change { path: clean(path), sign, from: from.map(clean), is_untracked, is_partly_prepared, is_folder })
}

impl Repository {
    /// Looks at the whole repository, or only at the given folder of it when that takes too long.
    pub fn status(&self, folder: &Path) -> Result<Status> {
        match self.ask(STATUS).limit(LIMIT).run() {
            Err(Problem::TooLong) => self.status_of(folder),
            answer => Ok(Status::parse(&answer?)),
        }
    }

    /// Only one folder, for a repository that is known to be slow.
    pub fn status_of(&self, folder: &Path) -> Result<Status> {
        Ok(Status { is_partial: true, ..Status::parse(&self.ask(STATUS).paths([folder]).limit(LIMIT).run()?) })
    }

    /// Lets Git remember what it has looked at, which makes the next look faster. It writes, so it can run a hook.
    pub fn refresh(&self) -> Result<()> {
        self.act(STATUS).run().map(drop)
    }

    /// Which of the names in a folder Git ignores.
    pub fn ignored(&self, folder: &Path, names: impl IntoIterator<Item = OsString>) -> Result<HashSet<OsString>> {
        // With a dot in front no name looks like an instruction for Git
        let names = names.into_iter().map(|n| Path::new(".").join(folder).join(n));
        let ask = |more: &[&str], names: Vec<PathBuf>| {
            let arguments = [&["check-ignore", "-z", "--stdin"], more].concat();
            let answer = self.ask(arguments).not_literal().send_paths(names).limit(LIMIT).answer()?;
            match answer.code {
                // One means that there are none
                0 | 1 => Ok(paths(&answer.out).collect::<Vec<PathBuf>>()),
                _ => Err(answer.problem()),
            }
        };
        // Files that Git keeps are not ignored even when a pattern fits them. To know them, Git goes through the whole
        // list of its files for every name, so only the few that fit are asked about in that way.
        let fitting = ask(&["--no-index"], names.collect())?;
        let ignored = if fitting.is_empty() { fitting } else { ask(&[], fitting)? };
        Ok(ignored.iter().filter_map(|p| p.file_name().map(OsStr::to_os_string)).collect())
    }

    /// Replaces new folders by the files in them, so that each can be chosen. What stays a folder is a repository of
    /// its own, or there are too many files.
    pub fn with_new_files(&self, mut status: Status) -> Result<Status> {
        let (folders, mut rest): (Vec<_>, Vec<_>) = status.changes.into_iter().partition(|c| c.is_untracked && c.is_folder);
        if !folders.is_empty() {
            let list = self.ask(["ls-files", "--others", "--exclude-standard", "-z"]).paths(folders.iter().map(|c| &c.path)).run()?;
            let files: Vec<_> = list.split(|b| *b == 0).filter(|p| !p.is_empty()).filter_map(|p| change(b"?", b"N...", p, None)).collect();
            rest.extend(if files.len() > MOST_NEW { folders } else { files });
        }
        rest.sort_by(|a, b| a.path.cmp(&b.path));
        status.changes = rest;
        Ok(status)
    }
}
