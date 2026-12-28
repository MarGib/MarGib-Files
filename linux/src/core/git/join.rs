//! Work that brings two histories together, and can stop half way: merging, moving a branch onto another one, taking
//! over or reverting commits. Each of them can be broken off or finished, also when another program has begun it.

use super::history::{Commit, FIELDS, parse};
use super::run::{Call, Problem, Reason, Result};
use super::shelf::Unshelved;
use super::undo::Operation;
use super::{Head, Repository, Unfinished, read};
use std::path::PathBuf;

/// Merging without touching files exists since this version.
const PREVIEW: (u32, u32) = (2, 38);
/// More commits than this are not put in order
pub const MOST: usize = 100;

/// What stands in the middle of its way.
#[derive(Clone, Debug, PartialEq)]
pub struct Standing {
    /// None when changes that were put aside did not fit
    pub what: Option<Unfinished>,
    /// The names of both sides as the user knows them, not as Git does. Empty for changes that were put aside.
    pub mine: String,
    /// A branch, or the subject of a commit. Empty while commits are put in order
    pub other: String,
    /// Which commit of how many
    pub turn: Option<(u32, u32)>,
    /// This program has begun it, and knows where it goes back to
    pub is_own: bool,
}

/// One line of the list in which commits are put in order.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub id: String,
    pub fate: Fate,
    /// Other words than before
    pub words: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Fate {
    Keep,
    /// Becomes a part of the one before it
    Join,
    Leave,
}

/// Where the files stand after commits were put in order.
#[derive(Clone, Debug, PartialEq)]
pub enum Tidied {
    Same,
    /// Though nothing was left out
    Different,
}

fn line(out: &[u8]) -> String {
    String::from_utf8_lossy(out).trim().into()
}

impl Repository {
    /// Nothing waits for an editor.
    fn quiet<'a>(&'a self, arguments: &[&str]) -> Call<'a> {
        self.act(arguments).env("GIT_EDITOR", ":").env("GIT_SEQUENCE_EDITOR", ":")
    }

    /// Whether every change of a known file is recorded.
    pub fn is_clean(&self) -> Result<bool> {
        Ok(self.status("".as_ref())?.changes.iter().all(|c| c.is_untracked))
    }

    /// The files that would not fit, before anything is touched. None when this Git cannot say.
    pub fn preview(&self, other: &str) -> Result<Option<Vec<PathBuf>>> {
        if self.git.version < PREVIEW {
            return Ok(None);
        }
        let answer = self.ask(["merge-tree", "--write-tree", "--name-only", "-z", "--no-messages", "HEAD", other]).answer()?;
        match answer.code {
            0 => Ok(Some(Vec::new())),
            // The first word is the tree
            1 => Ok(Some(super::run::paths(&answer.out).skip(1).collect())),
            _ => Err(answer.problem()),
        }
    }

    /// Runs one of the operations. With `aside` the changes that are not recorded wait aside and come back at the end.
    fn join(&self, operation: Operation, name: &str, aside: bool, run: impl FnOnce() -> Result<()>) -> Result<Unshelved> {
        self.check_finished()?;
        if !self.conflicts()?.is_empty() {
            return Err(Problem::Conflict);
        }
        let shelf = if aside && self.shelve("", None)? { self.shelved()?.first().map(|s| s.commit.id.clone()) } else { None };
        let more = shelf.as_ref().map_or(name.to_string(), |id| format!("{name}\n{id}"));
        let done = self.recorded(operation, &more, || run().or_else(|problem| self.stopped(problem)));
        // In the middle of the way they still wait
        if done.is_err() && self.place.unfinished().is_some() {
            return Err(done.err().unwrap_or(Problem::Conflict));
        }
        let back = self.bring_back(shelf.as_deref());
        done.map(|()| back)
    }

    fn stopped(&self, problem: Problem) -> Result<()> {
        // A commit whose changes are here already is passed over, as Git itself does it when branches are moved
        while matches!(self.place.unfinished(), Some(Unfinished::CherryPick | Unfinished::Revert)) && self.conflicts()?.is_empty() {
            if self.ask(["diff", "--cached", "--quiet", "HEAD", "--"]).answer()?.code != 0 {
                return Err(problem);
            }
            let command = if self.place.unfinished() == Some(Unfinished::Revert) { "revert" } else { "cherry-pick" };
            if self.quiet(&[command, "--skip"]).answer()?.code == 0 {
                return Ok(());
            }
        }
        // Git says nothing at all when there is nothing left to revert
        let is_silent = matches!(&problem, Problem::Git(Reason::Unknown, words) if words.is_empty());
        if is_silent && self.place.unfinished().is_none() && self.is_clean()? {
            return Ok(());
        }
        Err(if self.conflicts()?.is_empty() { problem } else { Problem::Conflict })
    }

    fn bring_back(&self, shelf: Option<&str>) -> Unshelved {
        let Some(id) = shelf else { return Unshelved::Whole };
        let entry = self.shelved().ok().and_then(|all| all.into_iter().find(|s| s.commit.id == id));
        // Whatever goes wrong, they are still put aside
        entry.map_or(Unshelved::Whole, |entry| self.unshelve_unseen(&entry).unwrap_or(Unshelved::Waits))
    }

    /// Joins a branch with the present one. The name is the short one, which also gets into the words of the commit.
    pub fn merge(&self, name: &str, aside: bool) -> Result<Unshelved> {
        // A tag of the same name would be taken before the branch
        let is_double = self.ask(["show-ref", "--verify", "--quiet", &format!("refs/tags/{name}")]).answer()?.code == 0;
        let is_here = self.ask(["show-ref", "--verify", "--quiet", &format!("refs/heads/{name}")]).answer()?.code == 0;
        let exact = if is_double { format!("{}/{name}", if is_here { "heads" } else { "remotes" }) } else { name.to_string() };
        self.join(Operation::Merge, name, aside, || self.quiet(&["-c", "merge.autoStash=false", "merge", "--quiet", "--ff", "--no-edit", "--no-stat", &exact]).run().map(drop))
    }

    /// Commits that only the second one has, the newest first.
    pub fn commits_between(&self, from: &str, to: &str) -> Result<Vec<Commit>> {
        let out = self.ask(["log", "-z", "--no-show-signature", "--encoding=UTF-8", FIELDS, to, "--not", from, "--"]).run()?;
        Ok(parse(&out))
    }

    /// Whether the user has told Git to put own commits on top when something new comes from the server.
    pub fn likes_rebase(&self) -> Result<bool> {
        let branch = self.branch()?;
        for name in [format!("branch.{branch}.rebase"), "pull.rebase".into()] {
            let answer = self.ask(["config", "--get", &name]).answer()?;
            if answer.code == 0 {
                return Ok(!matches!(line(&answer.out).to_lowercase().as_str(), "false" | "no" | "off" | "0" | ""));
            }
        }
        Ok(false)
    }

    /// Commits that no server has, the newest first, and never more than one over [`MOST`].
    pub fn unsent(&self) -> Result<Vec<Commit>> {
        let out = self
            .ask(["log", "-z", "--no-show-signature", "--encoding=UTF-8", "--topo-order", &format!("--max-count={}", MOST + 1), FIELDS, "HEAD", "--not", "--remotes", "--"])
            .run()?;
        Ok(parse(&out))
    }

    /// What a server has is never written anew, and neither is a history in which branches were joined.
    pub fn may_rebase(&self, onto: &str) -> Result<()> {
        let count = |more: &[&str]| -> Result<u32> {
            let range = format!("{onto}..HEAD");
            let words = ["rev-list", "--count"].into_iter().chain(more.iter().take(1).copied()).chain([range.as_str()]).chain(more.iter().skip(1).copied()).chain(["--"]);
            Ok(line(&self.ask(words).run()?).parse().unwrap_or(0))
        };
        if count(&["--merges"])? > 0 {
            return Err(Problem::Git(Reason::HasMerges, String::new()));
        }
        if count(&["--topo-order", "--not", "--remotes"])? < count(&[])? {
            return Err(Problem::Git(Reason::Sent, String::new()));
        }
        Ok(())
    }

    /// Moves the commits that only the present branch has onto another one.
    pub fn rebase(&self, name: &str, onto: &str, aside: bool) -> Result<Unshelved> {
        self.may_rebase(onto)?;
        let command = ["-c", "rebase.updateRefs=false", "-c", "rebase.autoStash=false", "rebase", "--quiet", "--no-autosquash", "--no-stat", "--empty=drop", onto];
        self.join(Operation::Rebase, name, aside, || self.quiet(&command).run().map(drop))
    }

    /// Takes commits over from another branch, the oldest first.
    pub fn pick(&self, commits: &[&Commit], aside: bool) -> Result<Unshelved> {
        let [first, ..] = commits else { return Ok(Unshelved::Whole) };
        let command: Vec<&str> = ["cherry-pick", "-x"].into_iter().chain(commits.iter().map(|c| c.id.as_str())).collect();
        self.join(Operation::Move, &first.subject, aside, || self.quiet(&command).run().map(drop))
    }

    /// Records the opposite of a commit, which stays in the history.
    pub fn revert(&self, commit: &Commit, aside: bool) -> Result<Unshelved> {
        let mut command = vec!["revert", "--no-edit"];
        if commit.parents.len() > 1 {
            command.extend(["-m", "1"]);
        }
        command.push(&commit.id);
        self.join(Operation::Revert, &commit.subject, aside, || self.quiet(&command).run().map(drop))
    }

    /// Writes commits that no server has anew, in this order, the oldest first.
    pub fn tidy(&self, entries: &[Entry], aside: bool) -> Result<(Tidied, Unshelved)> {
        let unsent = self.unsent()?;
        let is_whole = entries.len() == unsent.len() && unsent.iter().all(|c| entries.iter().any(|e| e.id == c.id));
        if !is_whole || unsent.len() > MOST || unsent.iter().any(|c| c.parents.len() > 1) {
            return Err(Problem::Git(Reason::Sent, String::new()));
        }
        let Some(oldest) = unsent.last() else { return Ok((Tidied::Same, Unshelved::Whole)) };
        let folder = self.own_folder()?;
        let quoted = |path: &std::path::Path| format!("'{}'", path.to_string_lossy().replace('\'', "'\\''"));
        let mut list = String::new();
        let mut files = Vec::new();
        let mut words: Option<&String> = None;
        let mut close = |words: Option<&String>, list: &mut String| -> Result<()> {
            let Some(words) = words else { return Ok(()) };
            let file = folder.join(format!("words-{}", files.len()));
            std::fs::write(&file, words)?;
            *list += &format!("exec git commit --quiet --amend --only --allow-empty --no-verify --cleanup=whitespace -F {}\n", quoted(&file));
            files.push(file);
            Ok(())
        };
        let mut is_first = true;
        for entry in entries.iter().filter(|e| e.fate != Fate::Leave) {
            // Without one before it there is nothing to become a part of
            let is_part = entry.fate == Fate::Join && !is_first;
            if !is_part {
                close(words.take(), &mut list)?;
                words = entry.words.as_ref();
            }
            list += &format!("{} {}\n", if is_part { "fixup" } else { "pick" }, entry.id);
            is_first = false;
        }
        close(words.take(), &mut list)?;
        if list.is_empty() {
            list = "noop\n".into();
        }
        let todo = folder.join("order");
        std::fs::write(&todo, list)?;
        let tree = || self.ask(["rev-parse", "HEAD^{tree}"]).run();
        let before = tree()?;
        let mut command = vec!["-c", "rebase.updateRefs=false", "-c", "rebase.autoStash=false", "-c", "rebase.missingCommitsCheck=ignore", "-c", "rebase.abbreviateCommands=false"];
        command.extend(["rebase", "--quiet", "-i", "--empty=keep", "--no-autosquash", "--no-stat"]);
        command.push(oldest.parents.first().map_or("--root", String::as_str));
        let run = || self.quiet(&command).env("GIT_SEQUENCE_EDITOR", format!("cp {}", quoted(&todo))).run().map(drop);
        let back = self.join(Operation::Tidy, "", aside, run)?;
        let is_same = entries.iter().any(|e| e.fate == Fate::Leave) || tree()? == before;
        Ok((if is_same { Tidied::Same } else { Tidied::Different }, back))
    }

    /// The operation of this program that is still open. After a break an older one can be there, so it has to have
    /// begun at the same commit.
    pub(super) fn open_step(&self) -> Result<Option<super::undo::Step>> {
        let Some(step) = self.steps()?.into_iter().next().filter(|s| s.after.is_none()) else { return Ok(None) };
        let begun = read(&self.place.own.join("rebase-merge/orig-head")).or_else(|| read(&self.place.own.join("sequencer/head")));
        let begun = begun.map(|id| line(&id)).map_or_else(|| self.commit_of("HEAD"), |id| Ok(Some(id)))?;
        Ok(Some(step).filter(|s| begun.as_ref() == Some(&s.before)))
    }

    pub fn title_of(&self, commit: &str) -> Result<String> {
        let out = self.ask(["for-each-ref", &format!("--points-at={commit}"), "--format=%(refname)", "refs/heads", "refs/remotes"]).run()?;
        let names = String::from_utf8_lossy(&out).into_owned();
        let name = names.lines().filter(|n| !n.ends_with("/HEAD")).find_map(|n| n.strip_prefix("refs/heads/").or(n.strip_prefix("refs/remotes/")));
        match name {
            Some(name) => Ok(name.into()),
            None => self.subject_of(commit),
        }
    }

    pub fn subject_of(&self, commit: &str) -> Result<String> {
        Ok(line(&self.ask(["log", "--max-count=1", "--no-show-signature", "--encoding=UTF-8", "--format=%s", commit, "--"]).run()?))
    }

    /// What has not come to its end, or nothing.
    pub fn standing(&self) -> Result<Option<Standing>> {
        let what = self.place.unfinished();
        let own = |name: &str| read(&self.place.own.join(name)).map(|text| line(&text)).unwrap_or_default();
        let mut standing = Standing { what, mine: String::new(), other: String::new(), turn: None, is_own: false };
        let present = || if let Head::Commit(id) = self.place.head() { Ok(id) } else { self.branch() };
        match what {
            None if self.conflicts()?.is_empty() => return Ok(None),
            None => standing.other = present()?,
            Some(Unfinished::Rebase) => {
                let mine = own("rebase-merge/head-name");
                standing.mine = mine.strip_prefix("refs/heads/").map_or_else(|| own("rebase-merge/orig-head").chars().take(7).collect(), Into::into);
                let onto = own("rebase-merge/onto");
                standing.other = if onto.is_empty() { onto } else { self.title_of(&onto)? };
                standing.turn = own("rebase-merge/msgnum").parse().ok().zip(own("rebase-merge/end").parse().ok());
            }
            Some(_) => {
                standing.mine = present()?;
                standing.other = match what {
                    Some(Unfinished::Merge) => self.title_of("MERGE_HEAD")?,
                    Some(Unfinished::CherryPick) => self.subject_of("CHERRY_PICK_HEAD")?,
                    Some(Unfinished::Revert) => self.subject_of("REVERT_HEAD")?,
                    _ => String::new(),
                };
            }
        }
        if let Some(step) = self.open_step()?.filter(|_| what.is_some()) {
            standing.is_own = true;
            let name = step.more.lines().next().unwrap_or("");
            if step.operation == Operation::Tidy || !name.is_empty() && matches!(what, Some(Unfinished::Merge | Unfinished::Rebase)) {
                standing.other = name.into();
            }
        }
        Ok(Some(standing))
    }

    fn command_of(&self, what: Unfinished) -> Result<&'static str> {
        match what {
            Unfinished::Merge => Ok("merge"),
            Unfinished::Rebase if !self.place.own.join("rebase-apply").exists() => Ok("rebase"),
            Unfinished::CherryPick => Ok("cherry-pick"),
            Unfinished::Revert => Ok("revert"),
            _ => Err(Problem::Unfinished(what)),
        }
    }

    /// Goes on after all conflicts are solved, to the end or to the next conflict.
    pub fn finish(&self) -> Result<Unshelved> {
        if !self.conflicts()?.is_empty() {
            return Err(Problem::Conflict);
        }
        let Some(what) = self.place.unfinished() else {
            self.finish_shelf()?;
            return Ok(Unshelved::Whole);
        };
        let command = self.command_of(what)?;
        let step = self.open_step()?;
        let done = match what {
            Unfinished::Merge => self.quiet(&["commit", "--quiet", "--no-edit", "--cleanup=strip"]).run(),
            _ => self.quiet(&[command, "--continue"]).run(),
        };
        done.map(drop).or_else(|problem| self.stopped(problem))?;
        if self.place.unfinished().is_some() {
            return Err(Problem::Conflict);
        }
        self.after_all(step)
    }

    /// Goes back to where it began.
    pub fn abort(&self) -> Result<Unshelved> {
        let Some(what) = self.place.unfinished() else {
            self.abort_shelf()?;
            return Ok(Unshelved::Whole);
        };
        let command = self.command_of(what)?;
        let step = self.open_step()?;
        self.quiet(&[command, "--abort"]).run()?;
        self.after_all(step)
    }

    pub(super) fn after_all(&self, step: Option<super::undo::Step>) -> Result<Unshelved> {
        let Some(step) = step else { return Ok(Unshelved::Whole) };
        let _ = self.close_step(&step);
        Ok(self.bring_back(step.more.split_once('\n').map(|m| m.1)))
    }

    /// The folder of this program inside of the one of Git.
    pub(super) fn own_folder(&self) -> Result<PathBuf> {
        let folder = self.place.own.join("margib");
        std::fs::create_dir_all(&folder)?;
        Ok(folder)
    }
}
