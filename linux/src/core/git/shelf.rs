//! Changes that are put aside for later, which Git calls a stash.

use super::Repository;
use super::branches::Branch;
use super::changes::Diff;
use super::history::{Commit, Counts, parse};
use super::parts::FROM_INPUT;
use super::run::{Problem, Reason, Result, paths};
use super::status::{Change, Sign};
use super::undo::Operation;
use crate::trash;
use std::ffi::OsString;
use std::io::ErrorKind;
use std::path::PathBuf;

const REFERENCE: &str = "refs/stash";
/// The file that says whose changes are in the conflict
const COMING_BACK: &str = "coming-back";

/// One entry. Its number changes when another program adds one, so it is always asked for by its identifier.
#[derive(Clone, Debug, PartialEq)]
pub struct Shelved {
    /// The subject is what the user wrote, or empty
    pub commit: Commit,
    /// Where it was made, or nothing without a branch
    pub branch: String,
    /// The words of Git, with which it can be put back
    pub(super) words: String,
}

impl Shelved {
    fn new(mut commit: Commit) -> Self {
        let words = commit.subject.clone();
        let own = words.strip_prefix("On ").and_then(|w| w.split_once(": "));
        let given = words.strip_prefix("WIP on ").and_then(|w| w.split_once(": "));
        let branch = own.or(given).map_or("", |w| w.0).to_string();
        commit.subject = own.map_or(if given.is_some() { "" } else { &words }, |w| w.1).into();
        Shelved { commit, branch: if branch == "(no branch)" { String::new() } else { branch }, words }
    }

    /// The commit with files that Git did not know.
    fn new_files(&self) -> Option<&String> {
        self.commit.parents.get(2)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Unshelved {
    Whole,
    /// These files have both versions in them now, and the entry stays
    Conflict(Vec<PathBuf>),
    /// They could not come back yet, and are still put aside
    Waits,
}

impl Repository {
    /// The newest first.
    pub fn shelved(&self) -> Result<Vec<Shelved>> {
        let out = self.ask(["stash", "list", "-z", "--no-show-signature", "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%ct%x1f%gs"]).run()?;
        Ok(parse(&out).into_iter().map(Shelved::new).collect())
    }

    /// Whether something is prepared in other files than these. Git would put it aside together with them.
    pub fn is_more_prepared(&self, chosen: &[Change]) -> Result<bool> {
        let out = self.ask(["diff", "--cached", "--name-only", "--no-renames", "-z", "--"]).run()?;
        Ok(paths(&out).any(|p| !chosen.iter().any(|c| c.paths().any(|own| own == p))))
    }

    /// Puts these changes aside, or all of them. Says no when there was nothing to put aside.
    pub fn shelve(&self, words: &str, chosen: Option<&[Change]>) -> Result<bool> {
        self.check_finished()?;
        let before = self.commit_of(REFERENCE)?;
        let mut arguments = vec!["stash", "push", "--quiet", "--include-untracked"];
        if !words.is_empty() {
            arguments.extend(["-m", words]);
        }
        match chosen {
            // Git itself removes the new files then, by a path that is not meant word for word
            None => drop(self.act(arguments).not_literal().run()?),
            Some([]) => return Ok(false),
            Some(chosen) => {
                // Git finds no file by a name that is already gone from its list
                let moved: Vec<&Change> = chosen.iter().filter(|c| c.from.is_some() || c.sign == Sign::Deleted).collect();
                if !moved.is_empty() {
                    self.act(["reset", "--quiet"].iter().chain(&FROM_INPUT)).send_paths(moved.iter().flat_map(|c| c.paths())).run()?;
                }
                arguments.extend(FROM_INPUT);
                self.act(arguments).send_paths(chosen.iter().flat_map(Change::paths)).run()?;
            }
        }
        Ok(self.commit_of(REFERENCE)? != before)
    }

    /// Goes to a branch without the changes, which wait aside. When that fails too, they come back.
    pub fn shelve_and_switch(&self, branch: &Branch) -> Result<()> {
        let is_done = self.shelve("", None)?;
        self.switch(branch).inspect_err(|_| {
            if let Some(entry) = self.shelved().ok().filter(|_| is_done).and_then(|list| list.into_iter().next()) {
                let _ = self.unshelve(&entry, false);
            }
        })
    }

    /// Files of an entry, also those that Git did not know.
    pub fn files_of_shelved(&self, entry: &Shelved) -> Result<Vec<(Change, Counts)>> {
        let mut files = self.files_of(&entry.commit)?;
        if let Some(id) = entry.new_files() {
            let new = self.files_between(&[self.nothing()?, id.into()])?;
            files.extend(new.into_iter().map(|(change, counts)| (Change { is_untracked: true, ..change }, counts)));
        }
        files.sort_by(|a, b| a.0.path.cmp(&b.0.path));
        Ok(files)
    }

    pub fn diff_of_shelved(&self, entry: &Shelved, file: &Change) -> Result<Diff> {
        match entry.new_files().filter(|_| file.is_untracked) {
            Some(id) => self.diff_in(&Commit { id: id.clone(), parents: Vec::new(), ..entry.commit.clone() }, file),
            None => self.diff_in(&entry.commit, file),
        }
    }

    /// Brings the changes back. The entry goes away, unless it is to be kept or something did not fit.
    pub fn unshelve(&self, entry: &Shelved, keep: bool) -> Result<Unshelved> {
        let done = self.apply(entry)?;
        if done == Unshelved::Whole && !keep {
            self.drop_shelved(entry)?;
        }
        Ok(done)
    }

    /// Those that another operation has put aside for its own time. It is no step of the user to take back.
    pub(super) fn unshelve_unseen(&self, entry: &Shelved) -> Result<Unshelved> {
        let done = self.apply(entry)?;
        if done == Unshelved::Whole {
            self.forget(&entry.commit.id)?;
        }
        Ok(done)
    }

    /// The number is asked for at the last moment.
    fn forget(&self, id: &str) -> Result<()> {
        let Some(number) = self.shelved()?.iter().position(|s| s.commit.id == id) else { return Ok(()) };
        self.act(["stash", "drop", "--quiet", &format!("stash@{{{number}}}")]).run().map(drop)
    }

    fn apply(&self, entry: &Shelved) -> Result<Unshelved> {
        self.check_finished()?;
        if !self.conflicts()?.is_empty() {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        // Git would notice these only after it has changed the other files
        if let Some(id) = entry.new_files() {
            let names = self.ask(["ls-tree", "-r", "-z", "--name-only", "--full-tree", id]).run()?;
            let is_there = |p: &PathBuf| !matches!(self.place.root.join(p).symlink_metadata(), Err(e) if e.kind() == ErrorKind::NotFound);
            let there: Vec<PathBuf> = paths(&names).filter(is_there).collect();
            if !there.is_empty() {
                return Err(Problem::WouldOverwrite(there));
            }
        }
        let id = OsString::from(&entry.commit.id);
        let apply = |how: &[&str]| self.act(["stash", "apply", "--quiet"].iter().chain(how).map(OsString::from).chain([id.clone()])).run();
        let mut done = apply(&["--index"]);
        // What was prepared does not fit any more, but the files themselves can
        if matches!(done, Err(Problem::Git(Reason::Unknown, _))) && self.conflicts()?.is_empty() {
            done = apply(&[]);
        }
        if let Err(problem) = done {
            let files = self.conflicts()?;
            if files.is_empty() {
                return Err(problem);
            }
            // Going back means all files of the entry, also those that did fit
            std::fs::write(self.own_folder()?.join(COMING_BACK), &entry.commit.id)?;
            return Ok(Unshelved::Conflict(files));
        }
        Ok(Unshelved::Whole)
    }

    /// The entry whose changes did not fit.
    fn coming_back(&self) -> Option<Shelved> {
        let id = super::read(&self.place.own.join("margib").join(COMING_BACK))?;
        self.shelved().ok()?.into_iter().find(|s| s.commit.id.as_bytes() == id)
    }

    fn unprepare(&self, files: &[(Change, Counts)]) -> Result<()> {
        let _ = std::fs::remove_file(self.place.own.join("margib").join(COMING_BACK));
        if files.is_empty() {
            return Ok(());
        }
        self.act(["reset", "--quiet"].iter().chain(&FROM_INPUT)).send_paths(files.iter().flat_map(|f| f.0.paths())).run().map(drop)
    }

    /// After all conflicts are solved the changes stand in the files, not prepared, as they were before. The entry stays.
    pub(super) fn finish_shelf(&self) -> Result<()> {
        let files = self.coming_back().map(|entry| self.files_of_shelved(&entry)).transpose()?.unwrap_or_default();
        self.unprepare(&files)
    }

    /// Takes away everything that came from the entry. Its files had no other changes, or Git would have refused.
    pub(super) fn abort_shelf(&self) -> Result<()> {
        let files = self.coming_back().map(|entry| self.files_of_shelved(&entry)).transpose()?.unwrap_or_default();
        let mut known = self.conflicts()?;
        for (change, _) in &files {
            let is_new = change.is_untracked || change.sign == Sign::New;
            let path = self.place.root.join(&change.path);
            if !is_new {
                known.push(change.path.clone());
            } else if path.symlink_metadata().is_ok() && !known.contains(&change.path) {
                trash::put(&path)?;
            }
        }
        let is_missing = |path: &PathBuf| -> Result<bool> { Ok(self.ask(["ls-tree", "-z", "--name-only", "--full-tree", "HEAD"]).paths([path]).run()?.is_empty()) };
        // A file that both sides have added is not in the last version when only the entry has it
        let mut old = Vec::new();
        for path in known {
            if is_missing(&path)? {
                self.act(["rm", "--quiet", "--cached", "--ignore-unmatch"]).paths([&path]).run()?;
                let whole = self.place.root.join(&path);
                if whole.symlink_metadata().is_ok() {
                    trash::put(&whole)?;
                }
            } else {
                old.push(path);
            }
        }
        if !old.is_empty() {
            self.act(["restore", "--source=HEAD", "--staged", "--worktree"].iter().chain(&FROM_INPUT)).send_paths(&old).run()?;
        }
        self.unprepare(&files)
    }

    /// Throws an entry away, with a way back.
    pub fn drop_shelved(&self, entry: &Shelved) -> Result<()> {
        let id = &entry.commit.id;
        let Some(before) = self.commit_of(REFERENCE)? else { return Ok(()) };
        self.recorded_at(Operation::DropStash, REFERENCE, before, Some(id.clone()), &entry.words, || self.forget(id))
    }
}
