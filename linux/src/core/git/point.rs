//! Runs a typed command, with a point to go back to where it changes something. Which one that will be is not known
//! before, so all branches, tags and put aside changes are compared.

use super::losses::{Danger, Losses};
use super::typed::Order;
use super::undo::{KEPT_TAGS, Operation, Step, Way};
use super::{Access, Head, Problem, Reason, Repository, Result};
use crate::{Cancel, trash};
use std::collections::HashMap;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

/// The last commits of branches of a server that were written over
const KEPT_ENDS: &str = "refs/margib/server/";
const MOST_ENDS: usize = 20;

/// Commands that move no branch and touch no file that has changes
const HARMLESS: [&str; 62] = [
    "",
    "status",
    "log",
    "diff",
    "show",
    "blame",
    "annotate",
    "grep",
    "shortlog",
    "describe",
    "rev-parse",
    "rev-list",
    "ls-files",
    "ls-tree",
    "ls-remote",
    "cat-file",
    "for-each-ref",
    "show-ref",
    "show-branch",
    "name-rev",
    "merge-base",
    "whatchanged",
    "count-objects",
    "help",
    "version",
    "check-ignore",
    "check-attr",
    "check-ref-format",
    "var",
    "cherry",
    "range-diff",
    "fetch",
    "push",
    "add",
    "stage",
    "mv",
    "config",
    "remote",
    "init",
    "clone",
    "worktree",
    "notes",
    "bugreport",
    "diagnose",
    "diff-files",
    "diff-index",
    "diff-tree",
    "difftool",
    "fsck",
    "gc",
    "maintenance",
    "merge-tree",
    "pack-refs",
    "prune",
    "repack",
    "verify-commit",
    "verify-tag",
    "verify-pack",
    "archive",
    "bundle",
    "format-patch",
    "hash-object",
];

/// Everything that a command can move.
struct State {
    branch: Option<String>,
    commit: Option<String>,
    refs: HashMap<String, String>,
    shelf: Vec<(String, String)>,
}

/// How the present branch goes back.
#[derive(Clone, Copy, Debug, PartialEq)]
enum How {
    /// Only the branch
    Soft,
    /// The branch and what is prepared
    Mixed,
    /// The files as well
    Keep,
}

const HOWS: [(How, &str); 3] = [(How::Soft, "soft"), (How::Mixed, "mixed"), (How::Keep, "keep")];

/// What the entry of a typed command holds, one after the other with a zero byte between them.
#[derive(Clone, Debug, Default, PartialEq)]
struct Notes {
    how: Option<How>,
    /// Name, old and new
    refs: Vec<(String, String, String)>,
    /// The branch before and after, empty for none, when it is another one
    branch: Option<(String, String)>,
    /// A branch with the one of the server that it followed
    upstreams: Vec<(String, String, String)>,
    /// Identifiers and descriptions of removed entries, the newest first
    shelf: Vec<(String, String)>,
    copy: Option<String>,
    /// Files that lost changes, with their state after the command
    files: Vec<(String, String)>,
    /// A server had the new commit already
    is_known: bool,
}

impl Notes {
    fn text(&self) -> String {
        let mut words: Vec<&str> = Vec::new();
        if let Some(how) = self.how {
            words.extend(["how", HOWS.iter().find(|h| h.0 == how).map_or("", |h| h.1), "", ""]);
        }
        self.refs.iter().for_each(|(name, old, new)| words.extend(["ref", name, old, new]));
        self.branch.iter().for_each(|(old, new)| words.extend(["branch", old, new, ""]));
        self.upstreams.iter().for_each(|(name, remote, to)| words.extend(["upstream", name, remote, to]));
        self.shelf.iter().for_each(|(id, text)| words.extend(["shelf", id, text, ""]));
        self.copy.iter().for_each(|copy| words.extend(["copy", copy, "", ""]));
        self.files.iter().for_each(|(path, state)| words.extend(["file", path, state, ""]));
        if self.is_known {
            words.extend(["known", "", "", ""]);
        }
        words.join("\0")
    }

    fn read(text: &str) -> Notes {
        let mut notes = Notes::default();
        let words: Vec<&str> = text.split('\0').collect();
        for four in words.as_chunks::<4>().0 {
            let [kind, a, b, c] = four.map(String::from);
            match kind.as_str() {
                "how" => notes.how = HOWS.iter().find(|h| h.1 == a).map(|h| h.0),
                "ref" => notes.refs.push((a, b, c)),
                "branch" => notes.branch = Some((a, b)),
                "upstream" => notes.upstreams.push((a, b, c)),
                "shelf" => notes.shelf.push((a, b)),
                "copy" => notes.copy = Some(a),
                "file" => notes.files.push((a, b)),
                "known" => notes.is_known = true,
                _ => {}
            }
        }
        notes
    }
}

/// Enough to notice that a file was changed again.
fn state_of(path: &Path) -> String {
    path.symlink_metadata().map_or(String::new(), |m| format!("{} {}.{}", m.len(), m.mtime(), m.mtime_nsec()))
}

fn refused() -> Problem {
    Problem::Git(Reason::Unknown, String::new())
}

fn text_of(out: &[u8]) -> String {
    String::from_utf8_lossy(out).trim().into()
}

impl Repository {
    fn state(&self) -> Result<State> {
        let out = self.ask(["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags"]).run()?;
        let refs = String::from_utf8_lossy(&out).lines().filter_map(|l| l.rsplit_once(' ')).map(|(name, id)| (name.into(), id.into())).collect();
        let branch = if let Head::Branch(name) = self.place.head() { Some(format!("refs/heads/{name}")) } else { None };
        let shelf = self.shelved()?.into_iter().map(|s| (s.commit.id, s.words)).collect();
        Ok(State { branch, commit: self.commit_of("HEAD")?, refs, shelf })
    }

    /// Files that a command writes over or deletes go to the Trash before.
    fn to_trash(&self, losses: &Losses) -> Result<Vec<(std::path::PathBuf, std::path::PathBuf)>> {
        let files = losses.covered.iter().chain(if losses.danger == Danger::Remove { &losses.files[..] } else { &[] });
        let mut moved = Vec::new();
        for file in files {
            let path = self.place.root.join(file);
            match trash::put(&path) {
                Ok(place) => moved.push((place, path)),
                Err(problem) => {
                    self.from_trash(&moved);
                    return Err(problem.into());
                }
            }
        }
        Ok(moved)
    }

    fn from_trash(&self, moved: &[(std::path::PathBuf, std::path::PathBuf)]) {
        for (place, path) in moved {
            let _ = trash::restore(place, path);
        }
    }

    /// Runs a command in a folder. What it takes away has to be what the user has agreed to.
    pub fn run_typed(&self, order: &Order, folder: &Path, agreed: Option<&Losses>, cancel: &Cancel, tell: &mut dyn FnMut(&[u8])) -> Result<i32> {
        self.check(Access::Change)?;
        let losses = self.losses(order, folder)?;
        if losses.as_ref() != agreed {
            return Err(Problem::ChangedMeanwhile(folder.into()));
        }
        let moved = losses.as_ref().map_or(Ok(Vec::new()), |l| self.to_trash(l))?;
        let answer = self.with_point(order, losses.as_ref(), || self.start(order, folder, cancel, tell));
        if !matches!(answer, Ok(0)) {
            self.from_trash(&moved);
        }
        answer
    }

    fn start(&self, order: &Order, folder: &Path, cancel: &Cancel, tell: &mut dyn FnMut(&[u8])) -> Result<i32> {
        // The same settings as in a terminal, only the colours are asked for and nothing can wait for an answer
        let words = ["-c", "color.ui=always", "-c", "core.pager=cat"].into_iter().chain(order.words());
        let call = self.within(folder, Access::Change, words).env("GIT_EDITOR", "false").env("GIT_SEQUENCE_EDITOR", "false").env("GIT_PAGER", "cat").env("TERM", "xterm-256color");
        let language = std::env::var_os("LANGUAGE").unwrap_or_default();
        call.env("LANGUAGE", language).cancel(cancel).tell(tell)
    }

    fn with_point(&self, order: &Order, losses: Option<&Losses>, run: impl FnOnce() -> Result<i32>) -> Result<i32> {
        let p = order.parts();
        let goes_on = p.has("", &["--continue", "--abort", "--skip", "--quit"]);
        if order.is_help() || HARMLESS.contains(&order.name.as_str()) {
            for end in losses.iter().flat_map(|l| &l.ends) {
                self.keep_end(end)?;
            }
            return run();
        }
        // These have a way back of their own
        let operation = match order.name.as_str() {
            "commit" if p.has("", &["--amend"]) => Some(Operation::Amend),
            "commit" => Some(Operation::Commit),
            "pull" => Some(Operation::Pull),
            "merge" => Some(Operation::Merge),
            "rebase" => Some(Operation::Rebase),
            "revert" => Some(Operation::Revert),
            "cherry-pick" => Some(Operation::Move),
            _ => None,
        };
        if operation.is_some() && (goes_on || self.place.unfinished().is_some()) {
            let step = self.open_step()?;
            let code = run()?;
            if self.place.unfinished().is_none() {
                self.after_all(step)?;
            }
            return Ok(code);
        }
        let Some(operation) = operation else { return self.with_notes(order, losses, run) };
        let mut code = 0;
        let done = self.recorded(operation, "", || {
            code = run()?;
            if code == 0 { Ok(()) } else { Err(refused()) }
        });
        match done {
            Err(problem) if code == 0 => Err(problem),
            _ => Ok(code),
        }
    }

    fn with_notes(&self, order: &Order, losses: Option<&Losses>, run: impl FnOnce() -> Result<i32>) -> Result<i32> {
        let before = self.state()?;
        // Before the first commit there is nothing to go back to
        let Some(commit) = before.commit.clone() else { return run() };
        let lost = losses.filter(|l| l.danger == Danger::Discard && l.can_undo).map_or(&[][..], |l| &l.files);
        let copy = if lost.is_empty() { None } else { Some(self.copy_changes()?.ok_or_else(refused)?) };
        let config = self.place.config();
        let reference = before.branch.clone().unwrap_or("HEAD".into());
        let first = Notes { copy: copy.clone(), ..Notes::default() };
        let step = self.begin(Step::new(Operation::Typed, &reference, commit.clone(), copy.clone(), &first.text()))?;
        let answer = run();
        // Whatever the command has said, something may have changed
        let _ = self.finish_notes(order, &before, lost, copy, &config, &step);
        answer
    }

    fn finish_notes(&self, order: &Order, before: &State, lost: &[std::path::PathBuf], copy: Option<String>, config: &super::config::Config, step: &Step) -> Result<()> {
        let after = self.state()?;
        let mut notes = Notes { copy: copy.clone(), ..Notes::default() };
        let present = after.commit.clone().unwrap_or_default();
        for (name, old) in &before.refs {
            let new = after.refs.get(name).cloned().unwrap_or_default();
            // The present branch goes back in its own way
            if new != *old && (before.branch.as_ref() != Some(name) || after.branch != before.branch) {
                notes.refs.push((name.clone(), old.clone(), new.clone()));
                if let Some((name, (remote, to))) = name.strip_prefix("refs/heads/").filter(|_| new.is_empty()).and_then(|n| Some((n, config.upstream(n)?))) {
                    notes.upstreams.push((name.into(), remote.into(), to.into()));
                }
            }
        }
        if matches!(order.name.as_str(), "stash") && order.parts().plain.first().is_some_and(|w| matches!(w.as_str(), "drop" | "clear")) {
            notes.shelf = before.shelf.iter().filter(|e| !after.shelf.contains(e)).cloned().collect();
        }
        notes.files = lost.iter().map(|f| (f.to_string_lossy().into_owned(), state_of(&self.place.root.join(f)))).collect();
        if after.branch != before.branch && (!notes.files.is_empty() || !notes.refs.is_empty()) {
            notes.branch = Some((before.branch.clone().unwrap_or_default(), after.branch.clone().unwrap_or_default()));
        }
        let has_moved = after.branch == before.branch && after.commit != before.commit;
        if has_moved {
            let p = order.parts();
            notes.how = Some(match order.name.as_str() {
                "reset" if p.has("", &["--soft"]) => How::Soft,
                "reset" if !p.has("", &["--hard", "--keep", "--merge"]) => How::Mixed,
                "update-ref" => How::Soft,
                _ => How::Keep,
            });
        }
        if !has_moved && notes.refs.is_empty() && notes.shelf.is_empty() && notes.files.is_empty() {
            return self.end(step, None);
        }
        notes.is_known = !present.is_empty() && self.is_sent(&present)?;
        // Everything that nothing leads to any more hangs on the entry
        let mut kept: Vec<String> = copy.into_iter().chain(notes.shelf.iter().map(|s| s.0.clone())).collect();
        for (_, old, _) in &notes.refs {
            let commit = self.commit_of(old)?;
            if commit.as_ref() != Some(old) {
                self.act(["update-ref", &format!("{KEPT_TAGS}{old}"), old]).run()?;
            }
            kept.extend(commit);
        }
        let bundle = match kept.as_slice() {
            [] => None,
            [one] => Some(one.clone()),
            all => Some(self.write_entry(&all.iter().map(String::as_str).collect::<Vec<_>>(), "")?),
        };
        self.end(step, Some(Step { after: Some(present), copy: bundle, more: notes.text(), ..step.clone() }))
    }

    /// Whether a typed command can be taken back.
    pub(super) fn way_before(&self, step: &Step) -> Result<Way> {
        let notes = Notes::read(&step.more);
        let Some(after) = &step.after else { return Ok(Way::Changed) };
        let branch = if let Head::Branch(name) = self.place.head() { format!("refs/heads/{name}") } else { String::new() };
        let touches_files = notes.how.is_some() || notes.branch.is_some() || !notes.files.is_empty();
        if touches_files {
            let expected = notes.branch.as_ref().map_or(if step.reference == "HEAD" { "" } else { &step.reference }, |b| &b.1);
            if branch != expected || self.commit_of("HEAD")?.unwrap_or_default() != *after {
                return Ok(Way::Changed);
            }
        }
        for (name, _, new) in &notes.refs {
            if self.target_of(name)?.unwrap_or_default() != *new {
                return Ok(Way::Changed);
            }
        }
        if notes.files.iter().any(|(path, state)| state_of(&self.place.root.join(path)) != *state) {
            return Ok(Way::Changed);
        }
        if notes.how.is_some() && !notes.is_known && self.is_sent(after)? {
            return Ok(Way::Sent);
        }
        Ok(Way::Free)
    }

    /// Takes a typed command back.
    pub(super) fn go_before(&self, step: &Step) -> Result<()> {
        let notes = Notes::read(&step.more);
        // Deleted ones first, because the present branch can be among them
        let (gone, moved): (Vec<_>, Vec<_>) = notes.refs.iter().partition(|(_, _, new)| new.is_empty());
        for (name, old, _) in gone {
            self.act(["update-ref", name, old, ""]).run()?;
        }
        for (name, remote, to) in &notes.upstreams {
            self.act(["config", "--local", &format!("branch.{name}.remote"), remote]).run()?;
            self.act(["config", "--local", &format!("branch.{name}.merge"), &format!("refs/heads/{to}")]).run()?;
        }
        if let Some((old, _)) = &notes.branch {
            match old.strip_prefix("refs/heads/") {
                Some(_) if step.after.as_ref() == Some(&step.before) => self.act(["symbolic-ref", "HEAD", old]).run()?,
                Some(name) => self.act(["switch", "--quiet", "--no-guess", name]).run()?,
                None => self.act(["switch", "--quiet", "--detach", &step.before]).run()?,
            };
        }
        for (name, old, new) in moved {
            self.act(["update-ref", name, old, new]).run()?;
        }
        if let Some(how) = notes.how {
            let how = match how {
                How::Soft => "--soft",
                How::Mixed => "--mixed",
                How::Keep => "--keep",
            };
            self.act(["reset", "--quiet", how, &step.before, "--"]).run()?;
        }
        if let Some(copy) = notes.copy.filter(|_| !notes.files.is_empty()) {
            let names = || notes.files.iter().map(|f| &f.0);
            let list = ["--pathspec-from-file=-", "--pathspec-file-nul"];
            // The second parent of the copy is what was prepared
            for (from, to) in [(copy.clone(), "--worktree"), (format!("{copy}^2"), "--staged")] {
                self.bring(&from, to, names().map(String::as_str), &list)?;
            }
        }
        for (id, words) in notes.shelf.iter().rev() {
            self.act(["stash", "store", "--quiet", "-m", words, id]).run()?;
        }
        for (_, old, _) in &notes.refs {
            let name = format!("{KEPT_TAGS}{old}");
            if self.target_of(&name)?.is_some() {
                self.act(["update-ref", "-d", &name]).run()?;
            }
        }
        Ok(())
    }

    /// Files as they are in a commit. One that is neither there nor known here is passed over.
    fn bring<'a>(&self, from: &str, to: &str, names: impl Iterator<Item = &'a str>, list: &[&str]) -> Result<()> {
        let names: Vec<&str> = names.collect();
        let there = self.ask(["ls-tree", "-r", "-z", "--name-only", "--full-tree", from]).run()?;
        let known = self.ask(["ls-files", "-z", "--full-name"]).run()?;
        let all: std::collections::HashSet<&[u8]> = there.split(|b| *b == 0).chain(known.split(|b| *b == 0)).collect();
        let names: Vec<&str> = names.into_iter().filter(|n| all.contains(n.as_bytes())).collect();
        if names.is_empty() {
            return Ok(());
        }
        let source = format!("--source={from}");
        self.act(["restore", "--quiet", &source, to].iter().chain(list)).send_paths(names).run().map(drop)
    }

    /// The commit at which a server stood, before it is written over.
    fn keep_end(&self, id: &str) -> Result<()> {
        let now = std::time::SystemTime::now().duration_since(std::time::SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let name = format!("{KEPT_ENDS}{now}-{}", &id[..id.len().min(10)]);
        self.act(["update-ref", &name, id]).run()?;
        let all = text_of(&self.ask(["for-each-ref", "--sort=-refname", "--format=%(refname)", KEPT_ENDS]).run()?);
        for old in all.lines().skip(MOST_ENDS) {
            self.act(["update-ref", "-d", old]).run()?;
        }
        Ok(())
    }
}
