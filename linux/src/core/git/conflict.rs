//! Files that both sides have changed at the same place, and what becomes of them.

use super::run::{Problem, Result};
use super::{Repository, Unfinished};
use crate::textfile::{self, Encoding, LineEnd};
use crate::trash;
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::PathBuf;

/// Larger files are taken whole from one side
const LARGEST: usize = 5 << 20;

/// The kind and the contents of a file on one side.
#[derive(Clone, Debug, PartialEq)]
pub struct Version {
    pub mode: u32,
    pub id: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Conflicted {
    pub path: PathBuf,
    /// Nothing where the file was deleted. The sides are meant as the user sees them.
    pub mine: Option<Version>,
    pub base: Option<Version>,
    pub other: Option<Version>,
    is_turned: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Side {
    Mine,
    Other,
}

impl Conflicted {
    pub fn side(&self, side: Side) -> Option<&Version> {
        if side == Side::Mine { self.mine.as_ref() } else { self.other.as_ref() }
    }

    /// A repository inside of this one. Which version of it is right can only be told in the terminal.
    pub fn is_repository(&self) -> bool {
        [&self.mine, &self.base, &self.other].into_iter().flatten().any(|v| v.mode == 0o160000)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Piece {
    /// Both sides agree
    Same(String),
    Conflict {
        mine: String,
        base: String,
        other: String,
    },
}

/// Both versions of a text brought together as far as that is possible.
#[derive(Clone, Debug, PartialEq)]
pub struct Merged {
    pub pieces: Vec<Piece>,
    encoding: Encoding,
    line_end: LineEnd,
    /// When the file on the disk was written
    modified: Option<textfile::Stamp>,
}

/// Mine and then the other one.
pub fn both(mine: &str, other: &str) -> String {
    let end = if mine.is_empty() || mine.ends_with('\n') || other.is_empty() { "" } else { "\n" };
    format!("{mine}{end}{other}")
}

/// Lines that begin like those with which Git marks a conflict.
fn has_marks(text: &str) -> bool {
    text.lines().any(|l| l.starts_with("<<<<<<<") && l.trim_start_matches('<').starts_with(' '))
}

/// Text with simple ends of lines, and which ones it had. None for what is better taken whole.
fn text(bytes: &[u8]) -> Option<(String, Encoding, Option<LineEnd>)> {
    let (rest, encoding) = bytes.strip_prefix(b"\xEF\xBB\xBF").map_or((bytes, Encoding::Utf8), |rest| (rest, Encoding::Utf8Mark));
    let text = std::str::from_utf8(rest).ok().filter(|t| !t.contains('\0') && rest.len() <= LARGEST)?;
    let (all, wide) = (text.matches('\n').count(), text.matches("\r\n").count());
    if text.matches('\r').count() != wide || wide != 0 && wide != all {
        return None;
    }
    let end = (all > 0).then_some(if wide > 0 { LineEnd::CrLf } else { LineEnd::Lf });
    Some((text.replace("\r\n", "\n"), encoding, end))
}

/// The output of `git merge-file` with marks of this length, longer than anything like them in the text.
fn pieces(out: &str, size: usize, [mine, base, other]: [&str; 3]) -> Vec<Piece> {
    let marks = ['<', '|', '=', '>'].map(|c| c.to_string().repeat(size));
    let mut all = Vec::new();
    let mut same = String::new();
    let mut parts: Option<(usize, [String; 3])> = None;
    for line in out.split_inclusive('\n') {
        match (marks.iter().position(|m| line.starts_with(m.as_str())), &mut parts) {
            (Some(0), _) => {
                if !same.is_empty() {
                    all.push(Piece::Same(std::mem::take(&mut same)));
                }
                parts = Some((0, Default::default()));
            }
            (Some(3), _) => {
                if let Some((_, [mine, base, other])) = parts.take() {
                    all.push(Piece::Conflict { mine, base, other });
                }
            }
            (Some(at), Some((now, _))) => *now = at,
            (_, Some((now, texts))) => texts[*now].push_str(line),
            _ => same.push_str(line),
        }
    }
    if !same.is_empty() {
        all.push(Piece::Same(same));
    } else if let Some(Piece::Conflict { mine: m, base: b, other: o }) = all.last_mut() {
        // Git ends the last line, even where the file does not
        for (part, whole) in [(m, mine), (b, base), (o, other)] {
            if !whole.ends_with('\n') && part.ends_with('\n') {
                part.pop();
            }
        }
    }
    all
}

impl Repository {
    pub(super) fn conflicts(&self) -> Result<Vec<PathBuf>> {
        Ok(super::run::paths(&self.ask(["diff", "--name-only", "--diff-filter=U", "-z", "--"]).run()?).collect())
    }

    /// All files with a conflict.
    pub fn conflicted(&self) -> Result<Vec<Conflicted>> {
        // Git calls "ours" what it stands on, and there it stands on the other side
        let is_turned = matches!(self.place.unfinished(), None | Some(Unfinished::Rebase));
        let out = self.ask(["ls-files", "--unmerged", "-z"]).run()?;
        let mut all: Vec<Conflicted> = Vec::new();
        for line in out.split(|b| *b == 0) {
            let Some(at) = line.iter().position(|b| *b == b'\t') else { continue };
            let words = String::from_utf8_lossy(&line[..at]).into_owned();
            let [mode, id, stage] = words.split(' ').collect::<Vec<_>>()[..] else { continue };
            let path = PathBuf::from(OsStr::from_bytes(&line[at + 1..]));
            if all.last().is_none_or(|c| c.path != path) {
                all.push(Conflicted { path, mine: None, base: None, other: None, is_turned });
            }
            let version = Some(Version { mode: u32::from_str_radix(mode, 8).unwrap_or(0), id: id.into() });
            let Some(file) = all.last_mut() else { continue };
            match (stage, is_turned) {
                ("1", _) => file.base = version,
                ("2", false) | ("3", true) => file.mine = version,
                _ => file.other = version,
            }
        }
        Ok(all)
    }

    /// The contents of one side, for a look at it.
    pub fn contents(&self, version: &Version) -> Result<Vec<u8>> {
        self.ask(["cat-file", "blob", &version.id]).run()
    }

    fn contents_on_disk(&self, file: &Conflicted) -> Option<(Vec<u8>, Option<textfile::Stamp>)> {
        let path = self.place.root.join(&file.path);
        let info = path.symlink_metadata().ok().filter(|m| m.is_file() && m.len() <= 2 * LARGEST as u64)?;
        Some((std::fs::read(path).ok()?, info.modified().ok().map(|time| (time, info.len()))))
    }

    /// The two texts brought together. None for files that can only be taken whole.
    pub fn merged(&self, file: &Conflicted) -> Result<Option<Merged>> {
        let is_file = |v: &Version| v.mode & 0o170000 == 0o100000;
        let (Some(mine), Some(other)) = (&file.mine, &file.other) else { return Ok(None) };
        if ![Some(mine), Some(other), file.base.as_ref()].into_iter().flatten().all(is_file) {
            return Ok(None);
        }
        let base = file.base.as_ref().map(|v| self.contents(v)).transpose()?.unwrap_or_default();
        let sides = [text(&self.contents(mine)?), text(&base), text(&self.contents(other)?)];
        let [Some((mine, encoding, end)), Some((base, ..)), Some((other, _, other_end))] = sides else { return Ok(None) };
        let on_disk = self.contents_on_disk(file);
        let modified = on_disk.as_ref().and_then(|d| d.1);
        // The settings can ask for other ends on the disk than in the history
        let now = on_disk.as_ref().and_then(|d| text(&d.0));
        let line_end = now.as_ref().and_then(|n| n.2).or(end).or(other_end).unwrap_or_default();
        let merged = |pieces| Ok(Some(Merged { pieces, encoding, line_end, modified }));
        // Somebody has solved it in an editor
        if let Some((text, ..)) = now.filter(|n| !has_marks(&n.0)) {
            return merged(vec![Piece::Same(text)]);
        }
        let run = |line: &str| line.chars().next().filter(|c| "<|=>".contains(*c)).map_or(0, |c| line.chars().take_while(|l| *l == c).count());
        let size = [&mine, &base, &other].iter().flat_map(|t| t.lines()).map(run).max().unwrap_or(0).max(31) + 1;
        let folder = self.own_folder()?;
        let names = ["mine", "base", "other"].map(|n| folder.join(n));
        for (name, text) in names.iter().zip([&mine, &base, &other]) {
            std::fs::write(name, text)?;
        }
        let mut arguments = vec!["merge-file".into(), "--stdout".into(), format!("--marker-size={size}")];
        // Without a common version the lines that both have are found only without it
        arguments.extend(file.base.is_some().then(|| "--diff3".into()));
        let answer = self.ask(arguments.iter().map(OsStr::new).chain(names.iter().map(|n| n.as_os_str()))).answer();
        names.iter().for_each(|n| drop(std::fs::remove_file(n)));
        let answer = answer?;
        if !(0..=127).contains(&answer.code) {
            return Err(answer.problem());
        }
        merged(pieces(&String::from_utf8_lossy(&answer.out), size, [&mine, &base, &other]))
    }

    fn accept(&self, file: &Conflicted) -> Result<()> {
        self.act(["add"]).paths([&file.path]).run().map(drop)
    }

    /// Writes the text that the user has decided on.
    pub fn solve(&self, file: &Conflicted, merged: &Merged, text: &str) -> Result<()> {
        let path = self.place.root.join(&file.path);
        if textfile::modified(&path) != merged.modified {
            return Err(Problem::ChangedMeanwhile(file.path.clone()));
        }
        textfile::save(&path, text, merged.encoding, merged.line_end)?;
        self.accept(file)
    }

    /// Takes the file as one side has it. Where that side has deleted it, it goes to the Trash.
    pub fn take(&self, file: &Conflicted, side: Side) -> Result<()> {
        if file.side(side).is_some() {
            let is_ours = (side == Side::Mine) != file.is_turned;
            self.act(["checkout", "--quiet", if is_ours { "--ours" } else { "--theirs" }]).paths([&file.path]).run()?;
            return self.accept(file);
        }
        self.check(super::Access::Change)?;
        let path = self.place.root.join(&file.path);
        if path.symlink_metadata().is_ok() {
            trash::put(&path)?;
        }
        self.act(["rm", "--quiet", "--cached"]).paths([&file.path]).run().map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marks_are_taken_apart() {
        let conflict = |mine: &str, base: &str, other: &str| Piece::Conflict { mine: mine.into(), base: base.into(), other: other.into() };
        let out = "a\n<<<< x\nm\n|||| x\nb\n====\no\n>>>> x\n===\nz\n<<<< x\nm2\n||||\n====\n>>>>\n";
        let all = pieces(out, 4, ["a\nm\n===\nz\nm2", "a\nb\n===\nz\n", "a\no\n===\nz\n"]);
        assert_eq!(all, [Piece::Same("a\n".into()), conflict("m\n", "b\n", "o\n"), Piece::Same("===\nz\n".into()), conflict("m2", "", "")]);
        assert_eq!([both("a", "b"), both("a\n", "b"), both("", "b"), both("a", "")], ["a\nb", "a\nb", "b", "a"]);
        assert!(has_marks("x\n<<<<<<< HEAD\n") && has_marks("<<<<<<<<<< a") && !has_marks("<<<<<<<\n <<<<<<< a"));
    }

    #[test]
    fn mixed_ends_are_not_touched() {
        assert_eq!(text(b"a\r\nb\r\n"), Some(("a\nb\n".into(), Encoding::Utf8, Some(LineEnd::CrLf))));
        assert_eq!(text(b"\xEF\xBB\xBFa"), Some(("a".into(), Encoding::Utf8Mark, None)));
        for bad in [b"a\r\nb\n".as_slice(), b"a\rb", b"a\0", b"\xFF"] {
            assert_eq!(text(bad), None);
        }
    }
}
