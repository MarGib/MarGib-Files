//! Points to go back to. Before anything moves a branch, the state is written down as a commit of its own in the
//! reference [`CHAIN`], with the old state as a parent, so Git never throws it away. It is never sent to a server.
//!
//! The parents of an entry are the entry before it, the state before the operation, and sometimes a copy of the files.

use super::run::{Problem, Reason, Result};
use super::{Head, Repository};
use std::collections::HashMap;
use std::time::SystemTime;
use tinyjson::JsonValue;

const CHAIN: &str = "refs/margib/undo";
/// Removed tags that have words of their own stay here as long as they can come back
pub(super) const KEPT_TAGS: &str = "refs/margib/tags/";
/// So many entries are shown and kept
const KEPT: usize = 20;
/// The old ones are removed only now and then, because the whole chain has to be written anew
const MOST: usize = 2 * KEPT;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Operation {
    Commit,
    Amend,
    Pull,
    Merge,
    Rebase,
    Tidy,
    Revert,
    Move,
    DeleteBranch,
    DeleteTag,
    DropStash,
    /// A command that the user typed, see [`super::point`]
    Typed,
}

const NAMES: [(Operation, &str); 12] = [
    (Operation::Commit, "commit"),
    (Operation::Amend, "amend"),
    (Operation::Pull, "pull"),
    (Operation::Merge, "merge"),
    (Operation::Rebase, "rebase"),
    (Operation::Tidy, "tidy"),
    (Operation::Revert, "revert"),
    (Operation::Move, "move"),
    (Operation::DeleteBranch, "delete-branch"),
    (Operation::DeleteTag, "delete-tag"),
    (Operation::DropStash, "drop-stash"),
    (Operation::Typed, "typed"),
];

/// One entry.
#[derive(Clone, Debug, PartialEq)]
pub struct Step {
    /// The commit that holds the entry
    pub(super) id: String,
    /// The entry before it
    pub(super) earlier: String,
    pub operation: Operation,
    /// The whole name of the branch or tag
    pub reference: String,
    pub before: String,
    /// None when the operation never came to its end. Empty when the reference is gone
    pub after: Option<String>,
    pub time: i64,
    /// A copy of files that were not recorded
    pub copy: Option<String>,
    /// What else belongs to it: the branch of the server, or the name of put aside changes
    pub more: String,
}

/// Whether the last operation can be taken back.
#[derive(Clone, Debug, PartialEq)]
pub enum Way {
    Free,
    /// It was broken off, and the old state can be brought back
    Broken,
    /// Something else has happened since then
    Changed,
    /// A server has it already
    Sent,
}

impl Step {
    pub(super) fn new(operation: Operation, reference: &str, before: String, copy: Option<String>, more: &str) -> Step {
        let time = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
        Step { id: String::new(), earlier: String::new(), operation, reference: reference.into(), before, after: None, time, copy, more: more.into() }
    }

    fn read(record: &[u8]) -> Option<Step> {
        let text = std::str::from_utf8(record).ok()?.trim_start_matches('\n');
        let mut parts = text.splitn(3, '\x1f');
        let (id, parents, words) = (parts.next()?, parts.next()?, parts.next()?);
        let words: JsonValue = words.trim().parse().ok()?;
        let words: &HashMap<String, JsonValue> = words.get()?;
        let word = |key: &str| words.get(key).and_then(|v| v.get::<String>().cloned());
        let name = word("op")?;
        Some(Step {
            id: id.into(),
            earlier: parents.split(' ').next().filter(|p| !p.is_empty())?.into(),
            operation: NAMES.iter().find(|n| n.1 == name)?.0,
            reference: word("ref")?,
            before: word("before")?,
            after: word("after"),
            time: words.get("time")?.get::<f64>().copied()? as i64,
            copy: word("copy"),
            more: word("more").unwrap_or_default(),
        })
    }

    fn words(&self) -> String {
        let name = NAMES.iter().find(|n| n.0 == self.operation).map_or("", |n| n.1);
        let mut words = HashMap::from([("v".to_string(), JsonValue::from(1.0)), ("time".into(), JsonValue::from(self.time as f64))]);
        let mut add = |key: &str, value: &str| drop(words.insert(key.into(), JsonValue::from(value.to_string())));
        add("op", name);
        add("ref", &self.reference);
        add("before", &self.before);
        self.after.iter().for_each(|a| add("after", a));
        self.copy.iter().for_each(|c| add("copy", c));
        if !self.more.is_empty() {
            add("more", &self.more);
        }
        JsonValue::from(words).stringify().unwrap_or_default()
    }

    /// Whether it changed the files on the disk as well.
    fn moves_files(&self) -> bool {
        use Operation::*;
        matches!(self.operation, Pull | Merge | Rebase | Tidy | Revert | Move)
    }
}

fn line(out: &[u8]) -> String {
    String::from_utf8_lossy(out).trim().into()
}

impl Repository {
    /// The commit under a name, or nothing.
    pub fn commit_of(&self, name: &str) -> Result<Option<String>> {
        let answer = self.ask(["rev-parse", "--verify", "--quiet", "--end-of-options", &format!("{name}^{{commit}}")]).answer()?;
        Ok((answer.code == 0).then(|| line(&answer.out)))
    }

    /// What stands under a whole name of a reference, also a tag with words of its own.
    pub(super) fn target_of(&self, reference: &str) -> Result<Option<String>> {
        let answer = self.ask(["rev-parse", "--verify", "--quiet", "--end-of-options", reference]).answer()?;
        Ok((answer.code == 0).then(|| line(&answer.out)))
    }

    /// Writes an entry, and gives back its name.
    pub(super) fn write_entry(&self, parents: &[&str], words: &str) -> Result<String> {
        let tree = line(&self.act(["hash-object", "-t", "tree", "-w", "--stdin"]).run()?);
        let mut arguments = vec!["-c", "commit.gpgsign=false", "commit-tree", &tree];
        for (n, parent) in parents.iter().enumerate() {
            if !parents[..n].contains(parent) {
                arguments.extend(["-p", parent]);
            }
        }
        Ok(line(&self.act(arguments).send(words.as_bytes()).as_program().run()?))
    }

    fn add_step(&self, earlier: &str, step: &Step) -> Result<Step> {
        let parents: Vec<&str> = [earlier, &step.before].into_iter().chain(step.copy.as_deref()).collect();
        let id = self.write_entry(&parents, &step.words())?;
        Ok(Step { id, earlier: earlier.into(), ..step.clone() })
    }

    /// Fails when another program was faster.
    fn move_chain(&self, to: &str, from: &str) -> Result<()> {
        self.act(["update-ref", CHAIN, to, from]).run().map(drop)
    }

    pub(super) fn begin(&self, step: Step) -> Result<Step> {
        let last = self.commit_of(CHAIN)?;
        let earlier = match &last {
            Some(last) => last.clone(),
            // With an empty beginning the chain never leads into the real history
            None => self.write_entry(&[], "{\"v\":1}")?,
        };
        let step = self.add_step(&earlier, &step)?;
        self.move_chain(&step.id, last.as_deref().unwrap_or(""))?;
        Ok(step)
    }

    /// Runs something that moves the present branch, with a point to go back to.
    pub(super) fn recorded<T>(&self, operation: Operation, more: &str, run: impl FnOnce() -> Result<T>) -> Result<T> {
        let reference = match self.place.head() {
            Head::Branch(name) => format!("refs/heads/{name}"),
            _ => "HEAD".into(),
        };
        // Before the first commit there is nothing to go back to
        let Some(before) = self.commit_of("HEAD")? else { return run() };
        self.recorded_at(operation, &reference, before, None, more, run)
    }

    pub(super) fn recorded_at<T>(&self, operation: Operation, reference: &str, before: String, copy: Option<String>, more: &str, run: impl FnOnce() -> Result<T>) -> Result<T> {
        let step = self.begin(Step::new(operation, reference, before, copy, more))?;
        let done = run();
        // The operation counts, and not whether its entry could be finished
        let after = self.target_of(reference).unwrap_or_default().unwrap_or_default();
        let is_over = done.is_ok() || self.place.unfinished().is_none();
        if after == step.before && step.copy.is_none() && is_over {
            let _ = self.move_chain(&step.earlier, &step.id);
        } else if done.is_ok() {
            let whole = Step { after: Some(after), ..step.clone() };
            let _ = self.add_step(&step.earlier, &whole).and_then(|whole| self.move_chain(&whole.id, &step.id)).and_then(|()| self.shorten());
        }
        done
    }

    /// Ends an entry with everything that became known, or takes it away when nothing has happened.
    pub(super) fn end(&self, step: &Step, whole: Option<Step>) -> Result<()> {
        let Some(whole) = whole else { return self.move_chain(&step.earlier, &step.id) };
        let whole = self.add_step(&step.earlier, &whole)?;
        self.move_chain(&whole.id, &step.id)?;
        self.shorten()
    }

    /// Writes down how an operation ended that has stopped on its way.
    pub(super) fn close_step(&self, step: &Step) -> Result<()> {
        let after = self.target_of(&step.reference)?.unwrap_or_default();
        if after == step.before {
            return self.move_chain(&step.earlier, &step.id);
        }
        let whole = self.add_step(&step.earlier, &Step { after: Some(after), ..step.clone() })?;
        self.move_chain(&whole.id, &step.id)
    }

    /// The last operations, the newest first.
    pub fn steps(&self) -> Result<Vec<Step>> {
        self.read_steps(KEPT)
    }

    fn read_steps(&self, count: usize) -> Result<Vec<Step>> {
        if self.commit_of(CHAIN)?.is_none() {
            return Ok(Vec::new());
        }
        let out = self.ask(["log", "-z", "--first-parent", "--no-show-signature", &format!("--max-count={count}"), "--format=%H%x1f%P%x1f%B", CHAIN, "--"]).run()?;
        // What another version of the program wrote and this one does not know ends the list
        Ok(out.split(|b| *b == 0).map_while(Step::read).collect())
    }

    fn shorten(&self) -> Result<()> {
        let count: usize = line(&self.ask(["rev-list", "--count", "--first-parent", CHAIN, "--"]).run()?).parse().unwrap_or(0);
        if count <= MOST {
            return Ok(());
        }
        let steps = self.read_steps(KEPT)?;
        let Some(last) = steps.first() else { return Ok(()) };
        let mut earlier = self.write_entry(&[], "{\"v\":1}")?;
        for step in steps.iter().rev() {
            earlier = self.add_step(&earlier, step)?.id;
        }
        self.move_chain(&earlier, &last.id)?;
        let kept = self.ask(["for-each-ref", "--format=%(refname)", KEPT_TAGS]).run()?;
        for name in String::from_utf8_lossy(&kept).lines() {
            if !steps.iter().any(|s| name.strip_prefix(KEPT_TAGS).is_some_and(|id| s.more.contains(id))) {
                self.act(["update-ref", "-d", name]).run()?;
            }
        }
        Ok(())
    }

    /// The operation that would be taken back now. One that was broken off before it did anything is passed over.
    pub fn last_step(&self) -> Result<Option<Step>> {
        for step in self.steps()? {
            if step.after.is_some() || self.place.unfinished().is_some() || self.target_of(&step.reference)?.as_ref() != Some(&step.before) {
                return Ok(Some(step));
            }
        }
        Ok(None)
    }

    /// The last operation and whether it can be taken back.
    pub fn last_way(&self) -> Result<Option<(Step, Way)>> {
        self.last_step()?.map(|step| self.way_back(&step).map(|way| (step, way))).transpose()
    }

    /// Whether the last operation can be taken back.
    pub fn way_back(&self, step: &Step) -> Result<Way> {
        if step.operation == Operation::DropStash {
            return Ok(Way::Free);
        }
        if step.operation == Operation::Typed {
            return self.way_before(step);
        }
        let is_here = match self.place.head() {
            Head::Branch(name) => step.reference == format!("refs/heads/{name}"),
            _ => step.reference == "HEAD",
        };
        let now = self.target_of(&step.reference)?.unwrap_or_default();
        let Some(after) = &step.after else {
            // After a break the branch can stand anywhere, so only what no server has may go
            let is_free = now.is_empty() || is_here && (now == step.before || !self.is_sent(&now)?);
            return Ok(if is_free { Way::Broken } else { Way::Changed });
        };
        if now != *after || (step.operation == Operation::Commit || step.operation == Operation::Amend || step.moves_files()) && !is_here {
            return Ok(Way::Changed);
        }
        // What came from the server is there in any case, and going back takes nothing from it
        if !after.is_empty() && step.operation != Operation::Pull && self.is_sent(after)? {
            return Ok(Way::Sent);
        }
        Ok(Way::Free)
    }

    /// Takes the newest operation back. Gives back the description of a commit that is no more.
    pub fn undo(&self, step: &Step) -> Result<Option<String>> {
        let refused = || Problem::Git(Reason::Unknown, String::new());
        // An unfinished operation has its own way back, unless this very one was broken off
        if step.after.is_some() {
            self.check_finished()?;
        }
        let last = self.commit_of(CHAIN)?.unwrap_or_default();
        if self.last_step()?.as_ref() != Some(step) || !matches!(self.way_back(step)?, Way::Free | Way::Broken) {
            return Err(refused());
        }
        let mut words = None;
        match (step.operation, &step.after) {
            (Operation::Commit | Operation::Amend, after) => {
                let after = match after {
                    Some(after) => after.clone(),
                    None => self.commit_of("HEAD")?.ok_or_else(refused)?,
                };
                if after != step.before {
                    let files = self.ask(["diff-tree", "-r", "-z", "--no-renames", "--name-only", &step.before, &after, "--"]).run()?;
                    words = Some(line(&self.ask(["log", "--max-count=1", "--no-show-signature", "--format=%B", &after, "--"]).run()?));
                    self.act(["reset", "--quiet", "--soft", &step.before, "--"]).run()?;
                    if !files.is_empty() {
                        self.act(["reset", "--quiet", "--pathspec-from-file=-", "--pathspec-file-nul"]).send(&files).run()?;
                    }
                }
            }
            (Operation::DeleteBranch | Operation::DeleteTag, _) => {
                let is_tag = step.operation == Operation::DeleteTag && !step.more.is_empty();
                self.act(["update-ref", &step.reference, if is_tag { &step.more } else { &step.before }, ""]).run()?;
                if is_tag {
                    let _ = self.act(["update-ref", "-d", &format!("{KEPT_TAGS}{}", step.more)]).run();
                }
                if let (Some(name), Some((remote, branch))) = (step.reference.strip_prefix("refs/heads/"), step.more.split_once('\n')) {
                    self.act(["config", "--local", &format!("branch.{name}.remote"), remote]).run()?;
                    self.act(["config", "--local", &format!("branch.{name}.merge"), branch]).run()?;
                }
            }
            (Operation::DropStash, _) => {
                let copy = step.copy.as_deref().ok_or_else(refused)?;
                self.act(["stash", "store", "--quiet", "-m", &step.more, copy]).run()?;
            }
            (Operation::Typed, _) => self.go_before(step)?,
            // Keeps changes that are not recorded, or refuses and touches nothing
            _ => drop(self.act(["reset", "--quiet", "--keep", &step.before, "--"]).run()?),
        }
        self.move_chain(&step.earlier, &last)?;
        Ok(words)
    }
}
