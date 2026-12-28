//! Commits of the past, and links to files as they are on the server.

use super::Repository;
use super::changes::{DIFF, Diff};
use super::run::{Problem, Result};
use super::status::{Change, Sign};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

/// How many commits are read at once
pub const PAGE: usize = 200;

#[derive(Clone, Debug, PartialEq)]
pub struct Commit {
    pub id: String,
    pub parents: Vec<String>,
    pub author: String,
    /// Seconds since 1970
    pub time: i64,
    pub subject: String,
}

/// The output of `git log -z` with the fields divided by the byte 1F.
pub fn parse(out: &[u8]) -> Vec<Commit> {
    let commit = |line: &[u8]| {
        let line = String::from_utf8_lossy(line);
        let mut parts = line.splitn(5, '\u{1f}');
        let mut next = || parts.next().map(str::to_string);
        Some(Commit { id: next()?, parents: next()?.split_whitespace().map(str::to_string).collect(), author: next()?, time: next()?.parse().ok()?, subject: next()? })
    };
    out.split(|b| *b == 0).filter_map(commit).collect()
}

/// The output of `git diff --name-status -z`.
pub fn parse_files(out: &[u8]) -> Vec<Change> {
    let mut words = out.split(|b| *b == 0).filter(|w| !w.is_empty());
    let mut files = Vec::new();
    while let Some(letter) = words.next().and_then(|w| w.first()) {
        let mut path = || words.next().map(|p| PathBuf::from(OsStr::from_bytes(p)));
        let from = if matches!(letter, b'R' | b'C') { path() } else { None };
        let Some(path) = path() else { break };
        let sign = match letter {
            b'A' | b'C' => Sign::New,
            b'D' => Sign::Deleted,
            b'R' => Sign::Renamed,
            _ => Sign::Changed,
        };
        files.push(Change { path, sign, from: from.filter(|_| *letter == b'R'), is_untracked: false, is_partly_prepared: false, is_folder: false });
    }
    files
}

pub struct Link {
    pub address: String,
    /// Otherwise the server does not have the last commit yet, and the link leads to what it has
    pub is_sent: bool,
}

impl Repository {
    /// One page of commits that touched a path; an empty path is the whole repository. A file is followed under its
    /// earlier names.
    pub fn log(&self, path: &Path, is_file: bool, skip: usize) -> Result<Vec<Commit>> {
        // With --skip Git does not notice a new name among the commits that it passes over, so a file is read from the start
        let (asked, passed) = if is_file { (0, skip) } else { (skip, 0) };
        let (count, skip) = (format!("--max-count={}", passed + PAGE), format!("--skip={asked}"));
        let mut arguments = vec!["log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z", "--format=%H%x1f%P%x1f%an%x1f%at%x1f%s", &count, &skip];
        arguments.push(if is_file { "--follow" } else { "--no-follow" });
        match self.ask(arguments).paths([path]).run() {
            Err(Problem::Git(_, text)) if text.contains("does not have any commits yet") => Ok(Vec::new()),
            answer => Ok(parse(&answer?).into_iter().skip(passed).collect()),
        }
    }

    /// All words of the author about a commit.
    pub fn message(&self, commit: &Commit) -> Result<String> {
        let text = self.ask(["log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--max-count=1", "--format=%B", &commit.id]).run()?;
        Ok(String::from_utf8_lossy(&text).trim_end().to_string())
    }

    /// The commit and what was before it. A merge is shown against the branch that it was made on.
    fn versions(&self, commit: &Commit) -> Result<[OsString; 2]> {
        let before = commit.parents.first().map_or_else(|| self.nothing(), |p| Ok(p.into()))?;
        Ok([before, commit.id.clone().into()])
    }

    pub fn files_of(&self, commit: &Commit) -> Result<Vec<Change>> {
        let versions = self.versions(commit)?;
        let arguments = DIFF.iter().filter(|a| !a.starts_with("--unified")).chain(&["--name-status", "-z"]).map(OsString::from).chain(versions);
        Ok(parse_files(&self.ask(arguments).run()?))
    }

    pub fn diff_in(&self, commit: &Commit, file: &Change) -> Result<Diff> {
        let versions = self.versions(commit)?;
        let mut diff = self.diff_of(&versions, file)?;
        if diff.is_binary {
            diff.sizes = Some((self.size(&versions[0], file.from.as_deref().unwrap_or(&file.path)), self.size(&versions[1], &file.path)));
        }
        Ok(diff)
    }

    /// The address of a file on GitHub at the present commit. None for other servers.
    pub fn link(&self, path: &Path, is_folder: bool) -> Result<Option<Link>> {
        let config = self.place.config();
        let branch = self.branch()?;
        let Some(remote) = config.remote_for(&branch) else { return Ok(None) };
        let address = super::address::Address::new(&remote.url);
        let commit = String::from_utf8_lossy(&self.ask(["rev-parse", "--verify", "HEAD^{commit}"]).run()?).trim().to_string();
        let on_server = format!("refs/remotes/{}/", remote.name);
        let is_sent = !self.ask(["for-each-ref", "--count=1", "--format=%(refname)", "--contains", &commit, &on_server]).run()?.is_empty();
        let version = if is_sent { commit } else { config.upstream(&branch).map_or(branch.clone(), |(_, name)| name.to_string()) };
        Ok(address.page_of(&version, path, is_folder).filter(|_| !version.is_empty()).map(|address| Link { address, is_sent }))
    }
}
