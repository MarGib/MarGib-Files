//! Records only some parts of a file, and corrects the last commit.

use super::Repository;
use super::changes::{DIFF, Diff, MOST_BYTES, lengths};
use super::run::{Access, Problem, Reason, Result};
use super::status::{Change, Sign};
use super::undo::Operation;
use std::ffi::OsString;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

pub(super) const FROM_INPUT: [&str; 2] = ["--pathspec-from-file=-", "--pathspec-file-nul"];

/// A file that is recorded only in part.
#[derive(Clone, Debug)]
pub struct Chosen {
    pub change: Change,
    /// What the user has seen
    pub diff: Diff,
    /// Numbers of the parts, from 0
    pub parts: Vec<usize>,
}

/// Whether the last commit can be corrected.
#[derive(Clone, Debug, PartialEq)]
pub enum Last {
    None,
    /// With its description
    Free(String),
    Sent,
    /// It joins two branches
    Merge,
}

impl Diff {
    /// How many parts can be chosen one by one. None of a file that is new, renamed or not shown as a whole.
    pub fn parts(&self, change: &Change) -> usize {
        let is_whole = matches!(change.sign, Sign::Changed) && change.from.is_none() && !change.is_partly_prepared && !self.is_cut && !self.is_binary;
        if is_whole && !self.lines.is_empty() { self.lines.iter().filter(|l| l.kind == super::changes::Kind::Gap).count() + 1 } else { 0 }
    }
}

/// The patch with only some of its parts.
fn choose(patch: &[u8], parts: &[usize]) -> Vec<u8> {
    let (mut out, mut number, mut is_in) = (Vec::with_capacity(patch.len()), 0, true);
    let (mut old_left, mut new_left) = (0, 0);
    // Lines that the parts left out would have added
    let mut missing = 0;
    for line in patch.split_inclusive(|b| *b == b'\n') {
        if old_left == 0
            && new_left == 0
            && let Some(((old, old_count), (new, new_count))) = lengths(&String::from_utf8_lossy(line))
        {
            (old_left, new_left) = (old_count, new_count);
            is_in = parts.contains(&number);
            number += 1;
            if is_in {
                // Git looks for the place at the second number, and text that repeats would mislead it
                out.extend(format!("@@ -{old},{old_count} +{},{new_count} @@\n", new as i64 - missing).bytes());
            } else {
                missing += new_count as i64 - old_count as i64;
            }
            continue;
        }
        match line[0] {
            b'-' if old_left > 0 => old_left -= 1,
            b'+' if new_left > 0 => new_left -= 1,
            b' ' if old_left > 0 => (old_left, new_left) = (old_left - 1, new_left - 1),
            _ => {}
        }
        if is_in {
            out.extend(line);
        }
    }
    out
}

/// A list of prepared files of its own, which goes away with it.
struct Index(PathBuf);

impl Drop for Index {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
        let _ = fs::remove_file(self.0.with_extension("lock"));
    }
}

impl Repository {
    /// What the correction of the last commit would begin with.
    pub fn last_commit(&self) -> Result<Last> {
        let Some(id) = self.commit_of("HEAD")? else { return Ok(Last::None) };
        let out = self.ask(["log", "--max-count=1", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--format=%P%n%B", &id, "--"]).run()?;
        let text = String::from_utf8_lossy(&out);
        let (parents, words) = text.split_once('\n').unwrap_or_default();
        if parents.contains(' ') {
            return Ok(Last::Merge);
        }
        Ok(if self.is_sent(&id)? { Last::Sent } else { Last::Free(words.trim().into()) })
    }

    /// Records whole files together with parts of others. The files on the disk are not touched.
    pub fn commit_parts(&self, message: &str, whole: &[Change], chosen: &[Chosen], amend: bool) -> Result<()> {
        if amend && !matches!(self.last_commit()?, Last::Free(_)) {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        // Git keeps them no more, but they are still on the disk, where a commit would find them again
        let (dropped, kept): (Vec<&Change>, Vec<&Change>) = whole.iter().partition(|c| c.sign == Sign::Deleted && self.place.root.join(&c.path).symlink_metadata().is_ok());
        if chosen.is_empty() && !amend && dropped.is_empty() {
            return self.commit(message, whole);
        }
        self.check_finished()?;
        if message.trim().is_empty() || !amend && whole.is_empty() && chosen.is_empty() {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        let message = format!("--message={message}");
        let mut arguments = vec!["-c", "user.useConfigOnly=true", "commit", "--quiet", "--cleanup=whitespace", &message];
        let operation = if amend {
            arguments.push("--amend");
            Operation::Amend
        } else {
            Operation::Commit
        };
        if whole.is_empty() && chosen.is_empty() {
            arguments.push("--only");
            return self.recorded(operation, "", || self.act(&arguments).run().map(drop));
        }
        self.check(Access::Change)?;
        let patch = self.patch_of(chosen)?;
        let index = self.own_index()?;
        if !kept.is_empty() {
            let add = ["add", "--force"].iter().chain(&FROM_INPUT);
            self.act(add).index(&index.0).send_paths(kept.iter().flat_map(|c| c.paths())).run()?;
        }
        if !dropped.is_empty() {
            let remove = ["rm", "--quiet", "--cached", "--force"].iter().chain(&FROM_INPUT);
            self.act(remove).index(&index.0).send_paths(dropped.iter().map(|c| &c.path)).run()?;
        }
        if !patch.is_empty() {
            self.act(["apply", "--cached", "--whitespace=nowarn", "-"]).index(&index.0).send(&patch).run()?;
        }
        self.recorded(operation, "", || self.act(&arguments).index(&index.0).run())?;
        // Otherwise the usual list would seem to take the recorded parts back
        let done = whole.iter().chain(chosen.iter().map(|c| &c.change));
        self.act(["reset", "--quiet"].iter().chain(&FROM_INPUT)).send_paths(done.flat_map(Change::paths)).run().map(drop)
    }

    /// The chosen parts of all files, as Git takes them. Refuses when a file is not what the user has seen.
    fn patch_of(&self, chosen: &[Chosen]) -> Result<Vec<u8>> {
        let mut all = Vec::new();
        for file in chosen {
            // The settings of the user can leave the prefixes out
            let options = DIFF.iter().copied().chain(["--src-prefix=a/", "--dst-prefix=b/", "HEAD"]).map(OsString::from);
            let patch = self.ask(options).paths(file.change.paths()).most(MOST_BYTES).run()?;
            if Diff::parse(&patch) != file.diff || patch.len() >= MOST_BYTES {
                return Err(Problem::ChangedMeanwhile(file.change.path.clone()));
            }
            all.extend(choose(&patch, &file.parts));
        }
        Ok(all)
    }

    /// The state of the last commit, made from the usual list, so that Git need not read all files again.
    fn own_index(&self) -> Result<Index> {
        let index = Index(self.place.own.join("margib-index"));
        match fs::copy(self.place.own.join("index"), &index.0) {
            Err(e) if e.kind() != ErrorKind::NotFound => return Err(e.into()),
            _ => {}
        }
        let is_begun = self.commit_of("HEAD")?.is_some();
        self.act(["read-tree"].into_iter().chain(if is_begun { ["-m", "HEAD"].as_slice() } else { &["--empty"] }.iter().copied())).index(&index.0).run()?;
        Ok(index)
    }
}

impl super::run::Call<'_> {
    fn index(self, path: &Path) -> Self {
        self.env("GIT_INDEX_FILE", path)
    }
}
