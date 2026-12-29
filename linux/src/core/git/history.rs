//! Commits of the past, and links to files as they are on the server.

use super::Repository;
use super::changes::{DIFF, Diff};
use super::lanes::{Lanes, Row};
use super::run::{Result, Stream};
use super::status::{Change, Sign};
use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq)]
pub struct Commit {
    pub id: String,
    pub parents: Vec<String>,
    pub author: String,
    pub email: String,
    /// Seconds since 1970
    pub time: i64,
    pub subject: String,
}

/// The output of `git log -z` with the fields divided by the byte 1F.
pub fn parse(out: &[u8]) -> Vec<Commit> {
    out.split(|b| *b == 0).filter_map(commit).collect()
}

fn commit(line: &[u8]) -> Option<Commit> {
    let line = String::from_utf8_lossy(line);
    let mut parts = line.splitn(6, '\u{1f}');
    let mut next = || parts.next().map(str::to_string);
    Some(Commit { id: next()?, parents: next()?.split_whitespace().map(str::to_string).collect(), author: next()?, email: next()?, time: next()?.parse().ok()?, subject: next()? })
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

/// Added and removed lines, or nothing for what is not text.
pub type Counts = Option<(u32, u32)>;

/// The output of `git diff --numstat -z`, by the present names.
pub fn parse_counts(out: &[u8]) -> HashMap<PathBuf, Counts> {
    let mut lines = out.split(|b| *b == 0);
    let mut counts = HashMap::new();
    while let Some(line) = lines.next() {
        let mut parts = line.splitn(3, |b| *b == b'\t');
        let mut number = || std::str::from_utf8(parts.next()?).ok()?.parse().ok();
        let count = (number(), number());
        let Some(path) = parts.next() else { continue };
        // With an empty path both names follow
        let path = if path.is_empty() { lines.nth(1) } else { Some(path) };
        if let Some(path) = path {
            counts.insert(PathBuf::from(OsStr::from_bytes(path)), count.0.zip(count.1));
        }
    }
    counts
}

/// Which commits are shown.
#[derive(Clone, Default, Debug, PartialEq)]
pub struct Filter {
    /// A file or folder; an empty path is the whole repository
    pub path: PathBuf,
    /// A file is followed under its earlier names
    pub is_file: bool,
    /// The whole name of a branch or tag. Without it all of them.
    pub from: Option<String>,
    /// The address of the author
    pub author: Option<String>,
}

impl Filter {
    /// Otherwise commits in between are missing, and lines would lead to nothing.
    pub fn has_graph(&self) -> bool {
        self.path.as_os_str().is_empty() && self.author.is_none()
    }
}

/// Commits that Git gives as fast as they are wanted. It waits by itself when nobody reads.
pub struct Log {
    /// Nothing before the first commit
    stream: Option<Stream>,
    lanes: Option<Lanes>,
}

impl Log {
    /// Fewer than asked for means that these are the last ones.
    pub fn next(&mut self, count: usize) -> Result<Vec<(Commit, Option<Row>)>> {
        let mut commits = Vec::new();
        let Some(stream) = &mut self.stream else { return Ok(commits) };
        while commits.len() < count {
            let Some(line) = stream.next()? else { break };
            let Some(commit) = commit(&line) else { continue };
            let row = self.lanes.as_mut().map(|l| l.next(&commit.id, &commit.parents));
            commits.push((commit, row));
        }
        Ok(commits)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Look {
    /// In the message and in the name and address of the author
    Words,
    /// In lines that a commit added or removed
    Changed,
}

/// What `parse` reads
pub(super) const FIELDS: &str = "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s";

/// The text as a pattern that means only itself.
fn quoted(text: &str) -> String {
    text.chars().flat_map(|c| "\\.[]{}()*+?^$|".contains(c).then_some('\\').into_iter().chain([c])).collect()
}

pub struct Link {
    pub address: String,
    /// Otherwise the server does not have the last commit yet, and the link leads to what it has
    pub is_sent: bool,
}

impl Repository {
    /// The present commit, or nothing before the first one.
    pub fn present(&self) -> Result<Option<String>> {
        self.find_commit("HEAD")
    }

    /// The commit that is meant by an identifier or by the name of a branch or a tag.
    pub fn find_commit(&self, name: &str) -> Result<Option<String>> {
        if name.is_empty() || name.starts_with('-') {
            return Ok(None);
        }
        let answer = self.ask(["rev-parse", "--verify", "--quiet", &format!("{name}^{{commit}}")]).answer()?;
        Ok((answer.code == 0).then(|| String::from_utf8_lossy(&answer.out).trim().into()))
    }

    fn walk(&self, filter: &Filter, more: &[&str]) -> Result<Option<Stream>> {
        let present = self.present()?;
        let author = filter.author.as_ref().map(|a| format!("--author={a}"));
        let mut arguments = vec!["log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z"];
        arguments.extend(more);
        if let Some(author) = &author {
            arguments.extend(["--regexp-ignore-case", "--fixed-strings", author]);
        }
        arguments.extend(if filter.is_file { &["--follow"] as &[_] } else { &["--no-follow", "--full-history"] });
        if filter.has_graph() {
            arguments.push("--topo-order");
        }
        match &filter.from {
            Some(name) => arguments.push(name),
            // Not --all, which also has what Git keeps for itself
            None => arguments.extend(["--branches", "--remotes", "--tags"].into_iter().chain(present.is_some().then_some("HEAD"))),
        }
        if filter.from.is_none() && present.is_none() && self.ask(["for-each-ref", "--count=1"]).run()?.is_empty() {
            return Ok(None);
        }
        let ask = self.ask(arguments);
        // Even the path of everything would leave out merges, and a whole side of one that took over the files of the other
        let ask = if filter.path.as_os_str().is_empty() { ask.paths::<&Path>([]) } else { ask.paths([&filter.path]) };
        ask.stream().map(Some)
    }

    /// Reads while it is wanted, and stops when it is dropped.
    pub fn log(&self, filter: &Filter) -> Result<Log> {
        let stream = self.walk(filter, &[FIELDS])?;
        let lanes = if filter.has_graph() { Some(Lanes::new(&self.present()?.unwrap_or_default())) } else { None };
        Ok(Log { stream, lanes })
    }

    /// Identifiers of the commits in which the text was found, as they are found. One can come twice.
    pub fn search(&self, filter: &Filter, look: Look, text: &str) -> Result<Vec<Stream>> {
        let asked = match look {
            // Together in one call they would mean "and"
            Look::Words => {
                let words = ["--format=%H", "--regexp-ignore-case", "--fixed-strings"];
                let (message, author) = (format!("--grep={text}"), format!("--author={text}"));
                let message = self.walk(filter, &[words.as_slice(), &[&message]].concat())?;
                let by_author = if filter.author.is_none() { self.walk(filter, &[words.as_slice(), &[&author]].concat())? } else { None };
                [message, by_author]
            }
            Look::Changed => [self.walk(filter, &["--format=%H", "--no-ext-diff", "--no-textconv", &format!("-G{}", quoted(text))])?, None],
        };
        Ok(asked.into_iter().flatten().collect())
    }

    /// Whether a server has it. What a server has is never changed.
    pub fn is_sent(&self, commit: &str) -> Result<bool> {
        Ok(self.ask(["rev-list", "--max-count=1", commit, "--not", "--remotes", "--"]).run()?.is_empty())
    }

    /// The commit as a file that can be sent by mail. None of a merge.
    pub fn patch(&self, commit: &str) -> Result<Vec<u8>> {
        self.ask(["format-patch", "-1", "--stdout", "--no-ext-diff", "--no-textconv", "--no-signature", commit]).run()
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

    pub fn files_of(&self, commit: &Commit) -> Result<Vec<(Change, Counts)>> {
        self.files_between(&self.versions(commit)?)
    }

    /// One version is compared with the files on the disk.
    pub(super) fn files_between(&self, versions: &[OsString]) -> Result<Vec<(Change, Counts)>> {
        let ask = |how: &str| {
            let options = DIFF.iter().filter(|a| !a.starts_with("--unified")).chain(&["-z"]).map(OsString::from);
            self.ask(options.chain([how.into()]).chain(versions.iter().cloned()).chain(["--".into()])).run()
        };
        let mut counts = parse_counts(&ask("--numstat")?);
        Ok(parse_files(&ask("--name-status")?).into_iter().map(|c| (counts.remove(&c.path).flatten(), c)).map(|(n, c)| (c, n)).collect())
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
