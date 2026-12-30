//! Looks at the changes in files, records them and takes them back.

use super::Repository;
use super::run::{Problem, Reason, Result};
use super::status::{Change, Sign};
use super::undo::Operation;
use crate::{diff, trash};
use std::ffi::OsString;
use std::io::Read;
use std::path::{Path, PathBuf};

/// A view of changes stops at the first of these
const MOST_LINES: usize = 5_000;
pub(super) const MOST_BYTES: usize = 2 << 20;
/// GitHub refuses files over 100 MB, and even half of it is rarely meant
const LARGE: u64 = 50 << 20;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    Same,
    Added,
    Removed,
    /// Between two parts, with nothing to show
    Gap,
    /// The other version has a line here, and this one has none
    Missing,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Line {
    pub kind: Kind,
    /// Numbers from 1
    pub old: Option<usize>,
    pub new: Option<usize>,
    pub text: String,
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Diff {
    pub lines: Vec<Line>,
    pub is_binary: bool,
    /// Sizes before and after of what is not text
    pub sizes: Option<(u64, u64)>,
    /// There is more than is shown
    pub is_cut: bool,
}

impl Diff {
    /// The output of `git diff` for one file.
    pub fn parse(out: &[u8]) -> Diff {
        let mut diff = Diff::default();
        // Lines that are still to come in this part, before and after
        let (mut old_left, mut new_left) = (0, 0);
        let (mut old, mut new) = (0, 0);
        for line in out.split_inclusive(|b| *b == b'\n') {
            let line = line.strip_suffix(b"\n").unwrap_or(line);
            if diff.lines.len() >= MOST_LINES {
                diff.is_cut = true;
                break;
            }
            if old_left == 0 && new_left == 0 {
                if let Some(part) = lengths(&String::from_utf8_lossy(line)) {
                    ((old, old_left), (new, new_left)) = part;
                    if !diff.lines.is_empty() {
                        diff.lines.push(Line { kind: Kind::Gap, old: None, new: None, text: String::new() });
                    }
                } else if line.starts_with(b"Binary files ") {
                    diff.is_binary = true;
                }
                continue;
            }
            let Some((sign, text)) = line.split_first() else { continue };
            let kind = match sign {
                b' ' => Kind::Same,
                b'+' => Kind::Added,
                b'-' => Kind::Removed,
                // "\ No newline at end of file"
                _ => continue,
            };
            let next = |is_there: bool, number: &mut usize, left: &mut usize| {
                is_there.then(|| {
                    *number += 1;
                    *left = left.saturating_sub(1);
                    *number - 1
                })
            };
            let (old, new) = (next(kind != Kind::Added, &mut old, &mut old_left), next(kind != Kind::Removed, &mut new, &mut new_left));
            diff.lines.push(Line { kind, old, new, text: String::from_utf8_lossy(text).into_owned() });
        }
        diff
    }

    /// Two versions of a file that Git may know nothing about. None is a file that is not there.
    pub fn between(before: Option<&[u8]>, after: Option<&[u8]>) -> Diff {
        const AROUND: usize = 3;
        let whole = [before, after].map(Option::unwrap_or_default);
        if whole.iter().any(|b| b.iter().take(8000).any(|b| *b == 0)) {
            return Diff { is_binary: true, sizes: Some((whole[0].len() as u64, whole[1].len() as u64)), ..Diff::default() };
        }
        let texts = whole.map(|b| String::from_utf8_lossy(&b[..b.len().min(MOST_BYTES)]));
        let [old, new] = texts.each_ref().map(|t| t.split_inclusive('\n').map(|l| l.strip_suffix('\n').unwrap_or(l)).collect::<Vec<_>>());
        let rows = diff::compare(&old, &new);
        let mut is_near = vec![false; rows.len()];
        for at in (0..rows.len()).filter(|n| rows[*n].kind != diff::Kind::Same) {
            is_near[at.saturating_sub(AROUND)..(at + AROUND + 1).min(rows.len())].fill(true);
        }
        let mut found = Diff { is_cut: whole.iter().any(|b| b.len() > MOST_BYTES), ..Diff::default() };
        let mut at = 0;
        while at < rows.len() && found.lines.len() < MOST_LINES {
            if !is_near[at] {
                at += is_near[at..].iter().take_while(|n| !**n).count();
                if at < rows.len() && !found.lines.is_empty() {
                    found.lines.push(Line { kind: Kind::Gap, old: None, new: None, text: String::new() });
                }
                continue;
            }
            // What was removed comes before what is there instead
            let many = rows[at..].iter().take_while(|r| (r.kind == diff::Kind::Same) == (rows[at].kind == diff::Kind::Same)).count();
            let part = &rows[at..at + many];
            if rows[at].kind == diff::Kind::Same {
                let (left, right) = (rows[at].left, rows[at].right);
                found.lines.push(Line { kind: Kind::Same, old: left.map(|n| n + 1), new: right.map(|n| n + 1), text: left.map_or("", |n| old[n]).into() });
                at += 1;
                continue;
            }
            found.lines.extend(part.iter().filter_map(|r| r.left).map(|n| Line { kind: Kind::Removed, old: Some(n + 1), new: None, text: old[n].into() }));
            found.lines.extend(part.iter().filter_map(|r| r.right).map(|n| Line { kind: Kind::Added, old: None, new: Some(n + 1), text: new[n].into() }));
            at += many;
        }
        found.is_cut |= at < rows.len();
        found
    }

    /// A whole file as new.
    fn added(path: &Path) -> Result<Diff> {
        let info = path.symlink_metadata()?;
        let mut bytes = Vec::new();
        if info.is_symlink() {
            bytes = path.read_link()?.into_os_string().into_encoded_bytes();
        } else if info.is_file() {
            std::fs::File::open(path)?.take(MOST_BYTES as u64 + 1).read_to_end(&mut bytes)?;
        }
        // Git tells text from the rest by a zero in the first 8000 bytes too
        if bytes.iter().take(8000).any(|b| *b == 0) {
            return Ok(Diff { is_binary: true, sizes: Some((0, info.len())), ..Diff::default() });
        }
        let mut is_cut = bytes.len() > MOST_BYTES;
        bytes.truncate(MOST_BYTES);
        let mut lines = Vec::new();
        for (n, text) in bytes.split_inclusive(|b| *b == b'\n').enumerate() {
            if n == MOST_LINES {
                is_cut = true;
                break;
            }
            let text = text.strip_suffix(b"\n").unwrap_or(text);
            lines.push(Line { kind: Kind::Added, old: None, new: Some(n + 1), text: String::from_utf8_lossy(text).into_owned() });
        }
        Ok(Diff { lines, is_cut, ..Diff::default() })
    }
}

/// The words that differ between lines that were removed and the ones that came in their place.
pub fn changed_words(lines: &[(Kind, &str)]) -> Vec<Vec<diff::Part>> {
    let mut words = vec![Vec::new(); lines.len()];
    let mut at = 0;
    while at < lines.len() {
        let count = |from: usize, kind: Kind| lines[from..].iter().take_while(|l| l.0 == kind).count();
        let removed = count(at, Kind::Removed);
        let added = count(at + removed, Kind::Added);
        for n in 0..removed.min(added) {
            let (old, new) = (at + n, at + removed + n);
            if let Some([before, after]) = diff::words(lines[old].1, lines[new].1) {
                (words[old], words[new]) = (before, after);
            }
        }
        at += (removed + added).max(1);
    }
    words
}

type Range = (usize, usize);

/// `@@ -12,7 +12,9 @@`, where a missing length is one line.
pub(super) fn lengths(line: &str) -> Option<(Range, Range)> {
    let mut words = line.strip_prefix("@@ ")?.split(' ');
    let mut range = |sign| {
        let word: &str = words.next()?.strip_prefix(sign)?;
        let (start, count) = word.split_once(',').unwrap_or((word, "1"));
        Some((start.parse().ok()?, count.parse().ok()?))
    };
    Some((range('-')?, range('+')?))
}

/// Options that keep Git from running programs for a comparison.
pub(super) const DIFF: [&str; 8] = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--ignore-submodules=dirty", "--submodule=short", "--unified=3"];

/// Why a new file should not be recorded without a thought.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Doubt {
    /// It may hold a password or a key
    Secret,
    /// Something in it looks like a key
    Key,
    /// With its size
    Large(u64),
    /// A repository of its own, or a folder with very many files
    Folder,
}

/// Names of files that hold passwords and keys.
pub fn is_secret(name: &str) -> bool {
    let name = name.to_lowercase();
    [".env", "id_rsa", "id_ed25519"].iter().any(|s| name.starts_with(s)) || [".pem", ".key", ".p12", ".pfx"].iter().any(|s| name.ends_with(s))
}

impl Repository {
    /// Known files are chosen from the start, new ones only without a doubt.
    pub fn doubt(&self, change: &Change) -> Option<Doubt> {
        if !change.is_untracked {
            return None;
        }
        if change.is_folder {
            return Some(Doubt::Folder);
        }
        if is_secret(&change.path.file_name()?.to_string_lossy()) {
            return Some(Doubt::Secret);
        }
        self.place.root.join(&change.path).symlink_metadata().ok().map(|m| m.len()).filter(|size| *size >= LARGE).map(Doubt::Large)
    }

    /// The last commit, or nothing at all before the first one.
    pub(super) fn base(&self) -> Result<OsString> {
        let answer = self.ask(["rev-parse", "--quiet", "--verify", "HEAD^{commit}"]).answer()?;
        match answer.code {
            0 => Ok("HEAD".into()),
            1 => self.nothing(),
            _ => Err(answer.problem()),
        }
    }

    /// The name of an empty folder, which depends on the kind of the repository.
    pub(super) fn nothing(&self) -> Result<OsString> {
        let name = self.ask(["hash-object", "-t", "tree", "--stdin"]).run()?;
        Ok(String::from_utf8_lossy(&name).trim().into())
    }

    /// What has changed in a file since the last commit.
    pub fn diff(&self, change: &Change) -> Result<Diff> {
        if change.is_untracked {
            return if change.is_folder { Ok(Diff::default()) } else { Diff::added(&self.place.root.join(&change.path)) };
        }
        let base = self.base()?;
        let mut diff = self.diff_of(std::slice::from_ref(&base), change)?;
        if diff.is_binary {
            let before = self.size(&base, change.from.as_deref().unwrap_or(&change.path));
            let after = self.place.root.join(&change.path).symlink_metadata().map_or(0, |m| m.len());
            diff.sizes = Some((before, after));
        }
        Ok(diff)
    }

    pub(super) fn diff_of(&self, versions: &[OsString], change: &Change) -> Result<Diff> {
        let arguments = DIFF.iter().map(OsString::from).chain(versions.iter().cloned());
        let out = self.ask(arguments).paths(change.paths()).most(MOST_BYTES).run()?;
        let mut diff = Diff::parse(&out);
        diff.is_cut |= out.len() >= MOST_BYTES;
        Ok(diff)
    }

    /// Nothing when there is no such file in the version.
    pub(super) fn size(&self, version: &OsString, path: &Path) -> u64 {
        let mut name = version.clone();
        name.push(":");
        name.push(path);
        let size = self.ask(["cat-file".into(), "-s".into(), name]).run().unwrap_or_default();
        String::from_utf8_lossy(&size).trim().parse().unwrap_or(0)
    }

    /// Records the chosen files, whole. What another program has prepared and is not chosen stays prepared.
    pub fn commit(&self, message: &str, changes: &[Change]) -> Result<()> {
        const FROM_INPUT: [&str; 2] = ["--pathspec-from-file=-", "--pathspec-file-nul"];
        self.check_finished()?;
        // Without paths Git would take everything
        if changes.is_empty() || message.trim().is_empty() {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        let new: Vec<_> = changes.iter().filter(|c| c.is_untracked).map(|c| &c.path).collect();
        let forget = || self.act(["reset", "--quiet"].iter().chain(&FROM_INPUT)).send_paths(&new).run();
        if !new.is_empty()
            && let Err(problem) = self.act(["add", "--intent-to-add"].iter().chain(&FROM_INPUT)).send_paths(&new).run()
        {
            let _ = forget();
            return Err(problem);
        }
        let message = format!("--message={message}");
        let own_name = ["-c", "user.useConfigOnly=true"];
        let command = ["commit", "--quiet", "--only", "--cleanup=whitespace", &message];
        let commit = || self.act(own_name.iter().chain(&command).chain(&FROM_INPUT)).send_paths(changes.iter().flat_map(Change::paths)).run();
        let done = self.recorded(Operation::Commit, "", commit);
        if done.is_err() && !new.is_empty() {
            let _ = forget();
        }
        done.map(drop)
    }

    /// The name of the one who records, or nothing when Git does not know it.
    pub fn author(&self) -> Result<Option<(String, String)>> {
        let answer = self.ask(["-c", "user.useConfigOnly=true", "var", "GIT_AUTHOR_IDENT"]).answer()?;
        let out = String::from_utf8_lossy(&answer.out);
        let (name, rest) = out.split_once(" <").unwrap_or_default();
        let email = rest.rsplit_once("> ").unwrap_or_default().0;
        Ok((answer.code == 0).then(|| (name.to_string(), email.to_string())))
    }

    /// Only for this repository.
    pub fn set_author(&self, name: &str, email: &str) -> Result<()> {
        self.act(["config", "--local", "user.name", name.trim()]).run()?;
        self.act(["config", "--local", "user.email", email.trim()]).run().map(drop)
    }

    /// Whether there is a last version to go back to.
    pub fn can_restore(change: &Change) -> bool {
        change.sign != Sign::New && !change.is_folder
    }

    /// Puts back the last version of files. The present ones go to the Trash first; when one cannot, nothing changes.
    /// Gives back the places in the Trash with the paths, as [`trash::restore`] takes them.
    pub fn restore(&self, changes: &[Change]) -> Result<Vec<(PathBuf, PathBuf)>> {
        let changes: Vec<_> = changes.iter().filter(|c| Self::can_restore(c)).collect();
        if changes.is_empty() {
            return Ok(Vec::new());
        }
        self.check(super::run::Access::Change)?;
        let mut moved = Vec::new();
        let bring_back = |moved: &[(PathBuf, PathBuf)]| {
            for (place, path) in moved {
                let _ = trash::restore(place, path);
            }
        };
        for path in changes.iter().map(|c| self.place.root.join(&c.path)).filter(|p| p.symlink_metadata().is_ok()) {
            match trash::put(&path) {
                Ok(place) => moved.push((place, path)),
                Err(e) => {
                    bring_back(&moved);
                    return Err(e.into());
                }
            }
        }
        let done = self
            .act(["restore", "--source=HEAD", "--staged", "--worktree", "--pathspec-from-file=-", "--pathspec-file-nul"])
            .send_paths(changes.iter().flat_map(|c| c.paths()))
            .run();
        if done.is_err() {
            bring_back(&moved);
        }
        done.map(|_| moved)
    }
}
