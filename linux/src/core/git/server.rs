//! Speaks with the server, and only when the user asks for it. Git logs in by itself; this program never sees a password.

use super::Repository;
use super::address::cleaned;
use super::run::{Problem, Progress, Reason, Result, reason};
use super::undo::Operation;
use crate::Cancel;

/// Where the present branch is sent to.
#[derive(Clone, Debug, PartialEq)]
pub struct Target {
    pub remote: String,
    pub branch: String,
    /// The branch was not sent before
    pub is_new: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Sent {
    Done,
    /// The server already had everything
    Nothing,
}

/// The output of `git push --porcelain` for one branch.
pub fn parse(out: &str) -> Option<Result<Sent>> {
    out.lines().find_map(|line| {
        let mut parts = line.split('\t');
        let (flag, _, summary) = (parts.next()?, parts.next()?, parts.next()?);
        match flag {
            "!" if summary.contains("(fetch first)") || summary.contains("(non-fast-forward)") => Some(Err(Problem::Git(Reason::Behind, summary.into()))),
            "!" => Some(Err(Problem::Git(Reason::Refused, summary.into()))),
            "=" => Some(Ok(Sent::Nothing)),
            " " | "*" | "+" | "-" => Some(Ok(Sent::Done)),
            _ => None,
        }
    })
}

impl Repository {
    /// None without a branch or without a server.
    pub fn target(&self) -> Result<Option<Target>> {
        let (config, branch) = (self.place.config(), self.branch()?);
        let known = config.upstream(&branch).map(|(remote, name)| Target { remote: remote.into(), branch: name.into(), is_new: false });
        let first = || config.remote_for(&branch).map(|r| Target { remote: r.name.clone(), branch: branch.clone(), is_new: true });
        Ok(if branch.is_empty() { None } else { known.or_else(first) })
    }

    /// Asks the server what is new, and changes no files.
    pub fn fetch(&self, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<()> {
        let (config, branch) = (self.place.config(), self.branch()?);
        let Some(remote) = config.remote_for(&branch) else { return Err(Problem::Git(Reason::NoServer, String::new())) };
        self.act(["fetch", "--progress", "--no-recurse-submodules", "--", &remote.name]).cancel(cancel).on_progress(progress).run().map(drop)
    }

    /// Gets what is new on the server. When both sides have something new, no file changes.
    pub fn pull(&self, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<()> {
        self.check_finished()?;
        if self.target()?.is_none_or(|t| t.is_new) {
            return Err(Problem::Git(Reason::NoServer, String::new()));
        }
        self.fetch(cancel, progress)?;
        if cancel.is_set() {
            return Err(Problem::Cancelled);
        }
        // From here on it is not stopped, so files are never left half changed
        self.recorded(Operation::Pull, "", || self.act(["merge", "--quiet", "--ff-only", "--no-stat", "@{upstream}"]).run().map(drop))
    }

    /// Sends commits of the present branch. What the server has and this computer has not is never overwritten.
    pub fn push(&self, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<Sent> {
        let Some(target) = self.target()? else { return Err(Problem::Git(Reason::NoServer, String::new())) };
        let to = format!("HEAD:refs/heads/{}", target.branch);
        let mut arguments = vec!["push", "--porcelain", "--progress", "--no-recurse-submodules"];
        if target.is_new {
            arguments.push("--set-upstream");
        }
        arguments.extend(["--", &target.remote, &to]);
        self.send_to(&arguments, cancel, progress)
    }

    pub(super) fn send_to(&self, arguments: &[&str], cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<Sent> {
        let answer = self.act(arguments).cancel(cancel).on_progress(progress).answer()?;
        if answer.code != 0 {
            answer.log("push");
        }
        match parse(&String::from_utf8_lossy(&answer.out)) {
            Some(Err(Problem::Git(why, summary))) => Err(Problem::Git(why, cleaned(format!("{summary}\n{}", answer.err).trim()))),
            Some(sent) if answer.code == 0 => sent,
            // A hook on this computer says no before there is any answer
            _ if reason(&answer.err) == Reason::Unknown && answer.err.contains("failed to push some refs") => Err(Problem::Git(Reason::Refused, cleaned(answer.err.trim()))),
            _ => Err(answer.problem()),
        }
    }
}
