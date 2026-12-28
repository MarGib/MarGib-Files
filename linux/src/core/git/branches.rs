//! Branches: the list of them, changing to another one and making a new one.

use super::run::{Problem, Reason, Result};
use super::{Head, Repository};

#[derive(Clone, Debug, PartialEq)]
pub struct Branch {
    pub name: String,
    /// Only on the server, or none for a branch of this computer
    pub remote: Option<String>,
    pub is_current: bool,
    /// The branch of the server that belongs to it
    pub upstream: Option<String>,
    /// That branch does not exist any more
    pub is_gone: bool,
    /// The time of its last commit, in seconds since 1970
    pub time: i64,
}

const FORMAT: &str = "--format=%(refname)%00%(HEAD)%00%(upstream)%00%(symref)%00%(committerdate:unix)";

/// The output of `git for-each-ref` with the fields above. Names of remotes are needed, because they can have a slash.
pub fn parse(out: &str, remotes: &[String]) -> Vec<Branch> {
    let lines: Vec<Vec<&str>> = out.lines().map(|l| l.split('\0').collect()).filter(|l: &Vec<_>| l.len() == 5).collect();
    let exists = |name: &str| lines.iter().any(|l| l[0] == name);
    let split = |name: &str| {
        let name = name.strip_prefix("refs/remotes/")?;
        let remote = remotes.iter().filter(|r| name.strip_prefix(r.as_str()).is_some_and(|n| n.starts_with('/'))).max_by_key(|r| r.len())?;
        Some((remote.clone(), name[remote.len() + 1..].to_string()))
    };
    let branch = |l: &Vec<&str>| {
        let (remote, name) = match l[0].strip_prefix("refs/heads/") {
            Some(name) => (None, name.to_string()),
            // "origin/HEAD" is only another name of a branch
            None if !l[3].is_empty() => return None,
            None => split(l[0]).map(|(remote, name)| (Some(remote), name))?,
        };
        let short = |full: &str| full.strip_prefix("refs/remotes/").or(full.strip_prefix("refs/heads/")).unwrap_or(full).to_string();
        let upstream = Some(l[2]).filter(|u| !u.is_empty());
        Some(Branch { name, remote, is_current: l[1] == "*", is_gone: upstream.is_some_and(|u| !exists(u)), upstream: upstream.map(short), time: l[4].parse().unwrap_or(0) })
    };
    lines.iter().filter_map(branch).collect()
}

impl Repository {
    /// The name of the present branch, or nothing without one.
    pub(super) fn branch(&self) -> Result<String> {
        if let Head::Branch(name) = self.place.head() {
            return Ok(name);
        }
        let answer = self.ask(["symbolic-ref", "--quiet", "--short", "HEAD"]).answer()?;
        Ok(if answer.code == 0 { String::from_utf8_lossy(&answer.out).trim().into() } else { String::new() })
    }

    /// First those of this computer, then those that are only on the server; the latest ones first.
    pub fn branches(&self) -> Result<Vec<Branch>> {
        let out = self.ask(["for-each-ref", "--sort=-committerdate", FORMAT, "refs/heads", "refs/remotes"]).run()?;
        let remotes: Vec<_> = self.place.config().remotes.into_iter().map(|r| r.name).collect();
        let (mut here, mut there): (Vec<_>, Vec<_>) = parse(&String::from_utf8_lossy(&out), &remotes).into_iter().partition(|b| b.remote.is_none());
        there.retain(|b| !here.iter().any(|h| h.name == b.name));
        here.append(&mut there);
        Ok(here)
    }

    /// Changes the files to those of another branch. Git refuses when changes would be lost.
    pub fn switch(&self, branch: &Branch) -> Result<()> {
        self.check_finished()?;
        match &branch.remote {
            None => self.act(["switch", "--quiet", "--no-guess", &branch.name]).run(),
            Some(remote) => {
                let start = format!("refs/remotes/{remote}/{}", branch.name);
                self.act(["switch", "--quiet", "--no-guess", "--track", "--create", &branch.name, &start]).run()
            }
        }
        .map(drop)
    }

    /// Whether a new branch can have this name.
    pub fn is_branch_name(&self, name: &str) -> Result<bool> {
        // The other form stands for a branch that was used before
        Ok(!name.is_empty() && !name.contains("@{") && self.ask(["check-ref-format", "--branch", name]).answer()?.code == 0)
    }

    /// Starts a branch here and changes to it. Files stay as they are.
    pub fn create_branch(&self, name: &str) -> Result<()> {
        self.check_finished()?;
        if !self.is_branch_name(name)? {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        self.act(["switch", "--quiet", "--no-guess", "--create", name]).run().map(drop)
    }
}
