//! What a typed command would take away, so that the user is told before it runs. A command that cannot be judged is
//! asked about as well.

use super::history::{self, Commit};
use super::run::paths;
use super::typed::{Order, Parts};
use super::{Access, Head, Problem, Repository, Result};
use std::ffi::OsString;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Danger {
    /// Files go back to what is recorded
    #[default]
    Discard,
    /// Files that Git does not know are deleted
    Clean,
    /// Files are deleted from the disk and from Git
    Remove,
    /// The branch of a server is written over
    Force,
    /// Branches or tags disappear from a server
    ServerDelete,
    /// Branches of this computer are deleted or moved
    Branch,
    Tag,
    Stash,
    /// Commits that a server has are written anew
    Rewrite,
    /// The data from which Git finds lost commits
    Rescue,
    /// Nobody knows
    Unknown,
}

/// So many commits are read; more are only "and others".
pub const MOST: usize = 200;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Losses {
    pub danger: Danger,
    /// Files that lose changes, or that are deleted, from the folder of the repository
    pub files: Vec<PathBuf>,
    /// Files that Git does not know and would write over. They go to the Trash first.
    pub covered: Vec<PathBuf>,
    pub commits: Vec<Commit>,
    /// Branches, tags or descriptions of put aside changes
    pub names: Vec<String>,
    /// So many of the commits are on a server
    pub sent: usize,
    /// Commits at which the server stands now
    pub ends: Vec<String>,
    /// It could not be found out completely
    pub is_unknown: bool,
    /// Whether it can be taken back afterwards
    pub can_undo: bool,
}

impl Losses {
    fn of(danger: Danger) -> Losses {
        Losses { danger, can_undo: true, ..Losses::default() }
    }
}

/// The folder in which a command runs, and the options of Git in front of it.
struct Here<'a> {
    of: &'a Repository,
    folder: &'a Path,
    before: &'a [String],
}

impl Here<'_> {
    fn ask(&self, arguments: &[&str], more: &[String]) -> Result<Vec<u8>> {
        let words = self.before.iter().map(String::as_str).chain(arguments.iter().copied()).chain(more.iter().map(String::as_str));
        self.of.within(self.folder, Access::Look, words).run()
    }

    fn names(&self, arguments: &[&str], more: &[String]) -> Result<Vec<PathBuf>> {
        Ok(paths(&self.ask(arguments, more)?).collect())
    }

    fn commit(&self, name: &str) -> Result<Option<String>> {
        // A word like "-" stands for the branch before
        self.of.commit_of(if name == "-" { "@{-1}" } else { name })
    }

    /// Known files that differ from a commit, or from what is prepared.
    fn changed(&self, from: Option<&str>, within: &[String]) -> Result<Vec<PathBuf>> {
        let mut arguments = vec!["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", "--ignore-submodules=dirty"];
        arguments.extend(from);
        arguments.push("--");
        self.names(&arguments, within)
    }

    /// Files on the disk that Git does not know, and that a commit has.
    fn covered(&self, tree: &str, within: &[String]) -> Result<Vec<PathBuf>> {
        let mut files = self.names(&["diff", "--cached", "--name-only", "-z", "--no-renames", "--no-ext-diff", "--diff-filter=D", tree, "--"], within)?;
        files.retain(|f| self.of.place.root.join(f).symlink_metadata().is_ok_and(|m| !m.is_dir()));
        Ok(files)
    }

    fn log(&self, range: &[&str]) -> Result<Vec<Commit>> {
        let most = format!("--max-count={MOST}");
        let start = ["log", "-z", "--no-show-signature", "--encoding=UTF-8", &most, history::FIELDS];
        Ok(history::parse(&self.of.ask(start.iter().chain(range).chain(&["--"])).run()?))
    }

    /// Commits that are left behind when the present branch goes to another one, and how many of them are sent.
    fn left(&self, target: &str, from: &str) -> Result<(Vec<Commit>, usize)> {
        let all = self.log(&[from, "--not", target])?;
        let own = self.log(&[from, "--not", target, "--remotes"])?;
        let sent = all.len().saturating_sub(own.len());
        Ok((all, sent))
    }

    /// Commits that only these names lead to.
    fn only_in(&self, names: &[String], kept: &[&str]) -> Result<Vec<Commit>> {
        if names.is_empty() {
            return Ok(Vec::new());
        }
        let exclude = |under: &str| names.iter().filter(|n| n.starts_with(under)).map(|n| format!("--exclude={n}")).collect::<Vec<_>>();
        let (branches, tags) = (exclude("refs/heads/"), exclude("refs/tags/"));
        let mut words: Vec<&str> = names.iter().map(String::as_str).collect();
        words.push("--not");
        words.extend(branches.iter().map(String::as_str).chain(["--glob=refs/heads/*"]));
        words.extend(tags.iter().map(String::as_str).chain(["--glob=refs/tags/*", "--remotes"]));
        words.extend(kept);
        // The present branch keeps its own commits, unless it is the one that moves
        if !matches!(self.of.place.head(), Head::Branch(name) if names.contains(&format!("refs/heads/{name}"))) {
            words.push("HEAD");
        }
        self.log(&words)
    }

    fn exists(&self, reference: &str) -> Result<bool> {
        Ok(self.of.target_of(reference)?.is_some())
    }
}

fn whole(name: &str, under: &str) -> String {
    if name.starts_with("refs/") { name.into() } else { format!("{under}{name}") }
}

/// A name as Git prints it, with signs of its own between quotation marks.
fn unquoted(text: &str) -> Option<PathBuf> {
    let Some(inner) = text.strip_prefix('"').and_then(|t| t.strip_suffix('"')) else { return Some(text.into()) };
    let mut name = Vec::new();
    let mut bytes = inner.bytes();
    while let Some(byte) = bytes.next() {
        if byte != b'\\' {
            name.push(byte);
            continue;
        }
        name.push(match bytes.next()? {
            b'a' => 7,
            b'b' => 8,
            b't' => b'\t',
            b'n' => b'\n',
            b'v' => 11,
            b'f' => 12,
            b'r' => b'\r',
            digit @ b'0'..=b'3' => (digit - b'0') * 64 + (bytes.next()? - b'0') * 8 + (bytes.next()? - b'0'),
            other => other,
        });
    }
    Some(OsString::from_vec(name).into())
}

impl Repository {
    /// What a command takes away, or nothing when no question is needed.
    pub fn losses(&self, order: &Order, folder: &Path) -> Result<Option<Losses>> {
        let here = Here { of: self, folder, before: &order.before };
        if order.is_help() {
            return Ok(None);
        }
        match here.judge(order) {
            // The question of trust and a wish to stop go on; whatever else went wrong, nobody knows
            Err(problem @ (Problem::NotTrusted(_) | Problem::Cancelled)) => Err(problem),
            Err(_) => Ok(Some(Losses { is_unknown: true, can_undo: false, ..Losses::of(Danger::Unknown) })),
            found => found,
        }
    }

    /// A copy of all changes in known files, as a commit that nothing points to yet. Nothing when Git cannot make one.
    pub(super) fn copy_changes(&self) -> Result<Option<String>> {
        let answer = self.act(["-c", "commit.gpgsign=false", "stash", "create"]).as_program().answer()?;
        let copy = String::from_utf8_lossy(&answer.out).trim().to_string();
        if answer.code != 0 || copy.is_empty() {
            return Ok(None);
        }
        // Whether it really has everything
        let is_same = self.ask(["diff", "--quiet", "--no-ext-diff", "--ignore-submodules=all", &copy, "--"]).answer()?.code == 0;
        Ok(is_same.then_some(copy))
    }
}

impl Here<'_> {
    fn judge(&self, order: &Order) -> Result<Option<Losses>> {
        let p = order.parts();
        let first = p.plain.first().map_or("", String::as_str);
        let unknown = || Ok(Some(Losses { is_unknown: true, can_undo: false, ..Losses::of(Danger::Unknown) }));
        let is_written_over = |name: Option<&str>| name.is_some_and(|name| self.folder.join(name).symlink_metadata().is_ok());
        if is_written_over(p.value(&["--output"])) {
            return unknown();
        }
        match order.name.as_str() {
            "reset" => self.reset(&p),
            "checkout" | "switch" => self.checkout(&p, order.name == "switch"),
            "restore" => self.restore(&p),
            "clean" => self.clean(order, &p),
            "push" => self.push(&p),
            "branch" => self.branch(&p),
            "tag" => self.tag(&p),
            "stash" => self.stash(&p),
            "rm" => self.rm(order, &p),
            "commit" if p.has("", &["--amend"]) && !p.has("", &["--dry-run"]) => {
                let Some(head) = self.of.commit_of("HEAD")? else { return Ok(None) };
                let is_sent = self.of.is_sent(&head)?;
                Ok(if is_sent { Some(Losses { commits: self.log(&["--max-count=1", &head])?, sent: 1, ..Losses::of(Danger::Rewrite) }) } else { None })
            }
            "rebase" if !p.has("", &["--continue", "--abort", "--skip", "--quit", "--show-current-patch"]) => self.rebase(&p),
            "reflog" if matches!(first, "expire" | "delete") && !p.has("n", &["--dry-run"]) => Ok(Some(Losses { can_undo: false, ..Losses::of(Danger::Rescue) })),
            "gc" if p.has("", &["--prune"]) => Ok(Some(Losses { can_undo: false, ..Losses::of(Danger::Rescue) })),
            "prune" if !p.has("n", &["--dry-run"]) => Ok(Some(Losses { can_undo: false, ..Losses::of(Danger::Rescue) })),
            "update-ref" if p.has("d", &["--stdin"]) => Ok(Some(Losses { can_undo: false, ..Losses::of(Danger::Rescue) })),
            "worktree" if first == "remove" && p.has("f", &["--force"]) => unknown(),
            "submodule" if matches!(first, "deinit" | "update") && p.has("f", &["--force"]) => unknown(),
            "mv" | "checkout-index" | "apply" if p.has("f", &["--force", "--unsafe-paths"]) => unknown(),
            "read-tree" if p.has("u", &["--reset"]) => unknown(),
            "archive" | "bundle" | "format-patch" if is_written_over(p.plain.get(usize::from(order.name == "bundle")).map(String::as_str).filter(|_| p.has("o", &[]))) => unknown(),
            "sparse-checkout" | "replace" if p.has("f", &["--force"]) => unknown(),
            _ => Ok(None),
        }
    }

    /// Adds whether there is a copy, and leaves out what loses nothing.
    fn discard(&self, mut losses: Losses) -> Result<Option<Losses>> {
        if !losses.files.is_empty() {
            losses.can_undo = self.of.copy_changes()?.is_some();
        }
        Ok(Some(losses).filter(|l| !l.files.is_empty() || !l.covered.is_empty() || !l.commits.is_empty() || l.is_unknown))
    }

    fn reset(&self, p: &Parts) -> Result<Option<Losses>> {
        let Some(head) = self.of.commit_of("HEAD")? else { return Ok(p.has("", &["--hard"]).then(|| Losses { is_unknown: true, can_undo: false, ..Losses::of(Danger::Discard) })) };
        let target = p.plain.first().map_or("HEAD", String::as_str);
        let is_hard = p.has("", &["--hard"]);
        let Some(to) = self.commit(target)? else { return Ok(None) };
        if p.paths.as_ref().is_some_and(|p| !p.is_empty()) || p.plain.len() > 1 {
            return Ok(None);
        }
        let (commits, sent) = self.left(&to, &head)?;
        if !is_hard && !p.has("", &["--merge"]) {
            return Ok((sent > 0).then(|| Losses { commits, sent, ..Losses::of(Danger::Rewrite) }));
        }
        let files =
            if is_hard { self.changed(Some("HEAD"), &[])? } else { self.names(&["diff", "--cached", "--name-only", "-z", "--no-renames", "--no-ext-diff", "HEAD", "--"], &[])? };
        self.discard(Losses { files, covered: self.covered(&to, &[])?, commits, sent, ..Losses::of(Danger::Discard) })
    }

    fn checkout(&self, p: &Parts, is_switch: bool) -> Result<Option<Losses>> {
        let created = p.value(if is_switch { &["-C", "--force-create"] } else { &["-B"] });
        let is_forced = p.has("f", &["--force", "--discard-changes"]);
        if let Some(name) = created {
            // The branch with this name goes somewhere else
            let name = whole(name, "refs/heads/");
            if self.exists(&name)? {
                let to = self.commit(p.plain.first().map_or("HEAD", String::as_str))?.unwrap_or_default();
                let commits = self.only_in(std::slice::from_ref(&name), &[&to])?;
                if !commits.is_empty() && !is_forced {
                    return Ok(Some(Losses { names: vec![short(&name)], commits, ..Losses::of(Danger::Branch) }));
                }
            }
        }
        let is_change = is_switch || created.is_some() || p.has("bdt", &["--orphan", "--detach", "--track"]);
        let tree = p.plain.first().map(|name| self.commit(name)).transpose()?.flatten();
        let files = match (&p.paths, &tree) {
            _ if is_change => &[][..],
            (Some(paths), _) => paths,
            (None, Some(_)) => &p.plain[1..],
            // The branch of a server with this name is meant when there is no such file
            (None, None) if p.plain.len() == 1 && self.folder.join(&p.plain[0]).symlink_metadata().is_err() && !p.plain[0].contains(['*', '?', ':', '[']) => &[],
            (None, None) => &p.plain,
        };
        if p.has("", &["--pathspec-from-file"]) {
            return Ok(Some(Losses { is_unknown: true, can_undo: false, ..Losses::of(Danger::Discard) }));
        }
        if !files.is_empty() {
            return self.from_tree(tree.as_deref(), files);
        }
        if !is_forced {
            return Ok(None);
        }
        let covered = tree.as_ref().map(|t| self.covered(t, &[])).transpose()?.unwrap_or_default();
        self.discard(Losses { files: self.changed(Some("HEAD"), &[])?, covered, ..Losses::of(Danger::Discard) })
    }

    /// Files that are taken from a commit, or from what is prepared.
    fn from_tree(&self, tree: Option<&str>, within: &[String]) -> Result<Option<Losses>> {
        let Some(tree) = tree else {
            return self.discard(Losses { files: self.changed(None, within)?, ..Losses::of(Danger::Discard) });
        };
        let mut files = self.changed(Some("HEAD"), within)?;
        let different = self.changed(Some(tree), within)?;
        files.retain(|f| different.contains(f));
        self.discard(Losses { files, covered: self.covered(tree, within)?, ..Losses::of(Danger::Discard) })
    }

    fn restore(&self, p: &Parts) -> Result<Option<Losses>> {
        let is_staged = p.has("S", &["--staged"]);
        if is_staged && !p.has("W", &["--worktree"]) {
            return Ok(None);
        }
        if p.has("", &["--pathspec-from-file"]) {
            return Ok(Some(Losses { is_unknown: true, can_undo: false, ..Losses::of(Danger::Discard) }));
        }
        let files = [p.plain.as_slice(), p.paths.as_deref().unwrap_or_default()].concat();
        if files.is_empty() {
            return Ok(None);
        }
        let source = p.value(&["-s", "--source"]).or(is_staged.then_some("HEAD"));
        let tree = match source {
            Some(name) => Some(self.commit(name)?.unwrap_or_else(|| name.into())),
            None => None,
        };
        self.from_tree(tree.as_deref(), &files)
    }

    fn clean(&self, order: &Order, p: &Parts) -> Result<Option<Losses>> {
        let needs_force = self.of.ask(["config", "--type=bool", "--get", "clean.requireForce"]).answer()?.out != b"false\n";
        if p.has("n", &["--dry-run"]) || needs_force && !p.has("f", &["--force"]) {
            return Ok(None);
        }
        let out = self.ask(&["-c", "core.quotePath=false", "clean", "-n"], &order.rest)?;
        let out = String::from_utf8_lossy(&out);
        let mut losses = Losses { can_undo: false, ..Losses::of(Danger::Clean) };
        let names: Vec<&str> = out.lines().filter_map(|l| l.strip_prefix("Would remove ")).collect();
        // With --quiet nothing is listed
        losses.is_unknown = p.has("q", &["--quiet"]);
        for name in names {
            match unquoted(name).and_then(|name| inside(&self.of.place.root, &self.folder.join(name))) {
                Some(file) => losses.files.push(file),
                None => losses.is_unknown = true,
            }
        }
        Ok(Some(losses).filter(|l| !l.files.is_empty() || l.is_unknown))
    }

    fn rm(&self, order: &Order, p: &Parts) -> Result<Option<Losses>> {
        if p.has("n", &["--cached", "--dry-run"]) {
            return Ok(None);
        }
        // Where Git refuses, there is nothing to ask about
        let words = order.before.iter().map(String::as_str).chain(["rm", "-n"]).chain(order.rest.iter().map(String::as_str));
        if self.of.within(self.folder, Access::Look, words).answer()?.code != 0 {
            return Ok(None);
        }
        let mut losses = Losses::of(Danger::Remove);
        let within = [p.plain.as_slice(), p.paths.as_deref().unwrap_or_default()].concat();
        losses.is_unknown = p.has("", &["--pathspec-from-file"]);
        if !losses.is_unknown {
            losses.files = self.names(&["ls-files", "-z", "--full-name", "--"], &within)?;
            losses.files.retain(|f| self.of.place.root.join(f).symlink_metadata().is_ok());
        }
        Ok(Some(losses).filter(|l| !l.files.is_empty() || l.is_unknown))
    }

    fn rebase(&self, p: &Parts) -> Result<Option<Losses>> {
        let from = p.plain.get(1).map_or("HEAD", String::as_str);
        let Some(head) = self.commit(from)? else { return Ok(None) };
        let (commits, sent) = if p.has("", &["--root"]) {
            let all = self.log(&[&head])?;
            let own = self.log(&[&head, "--not", "--remotes"])?.len();
            let sent = all.len().saturating_sub(own);
            (all, sent)
        } else {
            let Some(to) = self.commit(p.plain.first().map_or("@{upstream}", String::as_str))? else { return Ok(None) };
            // Nothing is written anew when the branch stands on the other one already
            let base = self.of.ask(["merge-base", &to, &head]).answer()?;
            let is_there = String::from_utf8_lossy(&base.out).trim() == to && !p.has("f", &["--force-rebase", "--no-ff", "--onto"]);
            if is_there { (Vec::new(), 0) } else { self.left(&to, &head)? }
        };
        Ok((sent > 0).then(|| Losses { commits, sent, ..Losses::of(Danger::Rewrite) }))
    }

    fn stash(&self, p: &Parts) -> Result<Option<Losses>> {
        let entries = self.of.shelved()?;
        let names = match p.plain.first().map(String::as_str) {
            Some("clear") => entries.iter().map(|e| e.words.clone()).collect(),
            Some("drop") => {
                let which = p.plain.get(1).map_or("0", String::as_str);
                let number = which.strip_prefix("stash@{").and_then(|w| w.strip_suffix('}')).unwrap_or(which).parse::<usize>();
                let Some(entry) = number.ok().and_then(|n| entries.get(n)) else { return Ok(None) };
                vec![entry.words.clone()]
            }
            _ => Vec::new(),
        };
        Ok((!names.is_empty()).then(|| Losses { names, ..Losses::of(Danger::Stash) }))
    }

    fn tag(&self, p: &Parts) -> Result<Option<Losses>> {
        let is_deleted = p.has("d", &["--delete"]);
        let is_moved = p.has("f", &["--force"]);
        let mut names: Vec<String> = Vec::new();
        for name in p.plain.iter().take(if is_deleted { usize::MAX } else { usize::from(is_moved) }) {
            let name = whole(name, "refs/tags/");
            if self.exists(&name)? {
                names.push(name);
            }
        }
        if names.is_empty() {
            return Ok(None);
        }
        let to = if is_deleted { String::new() } else { self.commit(p.plain.get(1).map_or("HEAD", String::as_str))?.unwrap_or_default() };
        let commits = self.only_in(&names, if to.is_empty() { &[] } else { std::slice::from_ref(&to) }.iter().map(String::as_str).collect::<Vec<_>>().as_slice())?;
        let is_asked = is_deleted || !commits.is_empty();
        Ok(is_asked.then(|| Losses { names: names.iter().map(|n| short(n)).collect(), commits, ..Losses::of(Danger::Tag) }))
    }

    fn branch(&self, p: &Parts) -> Result<Option<Losses>> {
        let is_forced = p.has("f", &["--force"]);
        // What is remembered of a server comes back with the next fetch
        if p.has("r", &["--remotes"]) {
            return Ok(None);
        }
        let mut names = Vec::new();
        let mut kept = Vec::new();
        let is_deleted = p.short.contains(&'D') || is_forced && p.has("d", &["--delete"]);
        if is_deleted {
            names.extend(p.plain.iter().map(|n| whole(n, "refs/heads/")));
        } else if p.has("MC", &[]) || is_forced && p.has("mc", &["--move", "--copy"]) {
            names.extend(p.plain.last().map(|n| whole(n, "refs/heads/")));
            // The one that takes the name stays
            let from = if p.plain.len() > 1 { p.plain[0].as_str() } else { "HEAD" };
            kept.extend(self.commit(from)?);
        } else if is_forced && !p.plain.is_empty() && !p.has("d", &["--delete", "--list"]) {
            names.push(whole(&p.plain[0], "refs/heads/"));
            kept.extend(self.commit(p.plain.get(1).map_or("HEAD", String::as_str))?);
        }
        let mut there = Vec::new();
        for name in names {
            if self.exists(&name)? {
                there.push(name);
            }
        }
        let commits = self.only_in(&there, &kept.iter().map(String::as_str).collect::<Vec<_>>())?;
        let is_asked = is_deleted && !there.is_empty() || !commits.is_empty();
        Ok(is_asked.then(|| Losses { names: there.iter().map(|n| short(n)).collect(), commits, ..Losses::of(Danger::Branch) }))
    }

    fn push(&self, p: &Parts) -> Result<Option<Losses>> {
        if p.has("n", &["--dry-run"]) {
            return Ok(None);
        }
        let config = self.of.place.config();
        let present = if let Head::Branch(name) = self.of.place.head() { name } else { String::new() };
        let remote = p.plain.first().map(String::as_str).or(p.value(&["--repo"])).or_else(|| config.remote_for(&present).map(|r| r.name.as_str())).unwrap_or_default();
        let is_lease = p.has("", &["--force-with-lease"]);
        let is_forced = p.short.contains(&'f') || p.long.iter().any(|l| l.len() > 2 && "--force".starts_with(l.as_str())) || is_lease;
        let is_mirror = p.has("", &["--mirror"]);
        let is_whole = is_mirror || p.has("", &["--prune"]);
        let is_deleted = p.has("d", &["--delete"]);
        let known = format!("refs/remotes/{remote}/");
        let is_known = config.remotes.iter().any(|r| r.name == remote);
        let out = self.of.ask(["for-each-ref", "--format=%(refname)", &known, "refs/heads/"]).run()?;
        let all: Vec<String> = String::from_utf8_lossy(&out).lines().filter(|l| !l.ends_with("/HEAD")).map(String::from).collect();
        let heads: Vec<&str> = all.iter().filter_map(|n| n.strip_prefix("refs/heads/")).collect();
        let there: Vec<&str> = all.iter().filter_map(|n| n.strip_prefix(&known)).collect();

        // What goes where: the commit here, or nothing for a deletion
        let mut moves: Vec<(Option<String>, String)> = Vec::new();
        let mut gone: Vec<String> = Vec::new();
        let mut is_unknown = !is_known;
        for word in p.plain.iter().skip(1) {
            let (word, is_plus) = word.strip_prefix('+').map_or((word.as_str(), false), |w| (w, true));
            is_unknown |= word.contains('*');
            match word.split_once(':') {
                Some(("", "")) => {}
                Some(("", to)) => gone.push(to.into()),
                _ if is_deleted => gone.push(word.into()),
                Some((from, to)) if is_forced || is_plus => moves.push((self.commit(from)?, to.into())),
                None if is_forced || is_plus => {
                    let name = if word == "HEAD" { &present } else { word };
                    moves.push((self.commit(word)?, name.into()));
                }
                _ => {}
            }
        }
        if is_whole {
            gone.extend(there.iter().filter(|n| !heads.contains(n)).map(|n| n.to_string()));
        }
        if is_mirror || is_forced && p.has("", &["--all", "--branches"]) {
            for head in &heads {
                moves.push((self.commit(&whole(head, "refs/heads/"))?, head.to_string()));
            }
        } else if is_forced && p.plain.len() < 2 && !is_whole && !present.is_empty() {
            let to = config.upstream(&present).filter(|u| u.0 == remote).map_or(present.as_str(), |u| u.1);
            moves.push((self.commit("HEAD")?, to.into()));
        }
        let is_deleting = !gone.is_empty() || is_mirror;
        if !is_deleting && moves.is_empty() {
            return Ok((is_unknown && (is_forced || is_whole)).then(|| Losses { is_unknown, can_undo: false, ..Losses::of(Danger::Force) }));
        }

        let mut losses = Losses { can_undo: false, is_unknown, ..Losses::of(if is_deleting { Danger::ServerDelete } else { Danger::Force }) };
        let clean = |name: &str| name.strip_prefix("refs/heads/").unwrap_or(name).to_string();
        let tracked = |name: &str| format!("{known}{}", clean(name));
        for name in &gone {
            losses.names.push(clean(name).trim_start_matches("refs/tags/").into());
            losses.ends.extend(self.of.commit_of(&tracked(name))?);
        }
        let mut ranges: Vec<String> = losses.ends.clone();
        // What still leads to a commit after the command: the other branches of the server and what is sent
        let mut kept: Vec<String> = there.iter().filter(|n| !gone.iter().chain(moves.iter().map(|m| &m.1)).any(|g| clean(g) == **n)).map(|n| tracked(n)).collect();
        for (from, to) in &moves {
            if !is_deleting {
                losses.names.push(clean(to));
            }
            kept.extend(from.clone());
            match self.of.commit_of(&tracked(to))? {
                Some(end) => {
                    if from.as_ref() != Some(&end) {
                        losses.ends.push(end.clone());
                        ranges.push(end);
                    }
                }
                // Nothing is known about a branch that was never fetched; with a lease Git finds out itself
                None => losses.is_unknown |= !is_lease,
            }
        }
        if !ranges.is_empty() {
            let mut words: Vec<&str> = ranges.iter().map(String::as_str).collect();
            words.push("--not");
            words.extend(kept.iter().map(String::as_str));
            losses.commits = self.log(&words)?;
        }
        // With a lease Git itself makes sure that nothing unseen gets lost
        Ok(Some(losses).filter(|l| is_deleting || !l.commits.is_empty() || !is_lease))
    }
}

fn short(name: &str) -> String {
    name.strip_prefix("refs/heads/").or(name.strip_prefix("refs/tags/")).unwrap_or(name).into()
}

/// The path from one folder on, without "..".
fn inside(root: &Path, path: &Path) -> Option<PathBuf> {
    let mut clean = PathBuf::new();
    for part in path.components() {
        if part == std::path::Component::ParentDir {
            clean.pop();
        } else {
            clean.push(part);
        }
    }
    clean.strip_prefix(root).ok().map(Into::into)
}
