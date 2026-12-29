//! Two versions of files next to each other: commits, or the files as they are on the disk now.

use super::Repository;
use super::changes::{DIFF, Kind};
use super::history::{Counts, parse_counts, parse_files};
use super::run::Result;
use super::status::{Change, Sign};
use crate::diff::{self, Part};
use crate::syntax::{self, State};
use crate::textfile;
use std::ffi::OsString;
use std::io::Read;
use std::ops::Range;
use std::path::Path;

/// Larger files are only named with their sizes
pub const LARGEST: u64 = 5 << 20;
/// Lines that stay around a change
const AROUND: usize = 3;
/// Fewer lines than this are not worth hiding
const FEWEST: usize = 4;
/// The rest of a longer line is not shown
const LONGEST: usize = 5_000;

#[derive(Clone, Debug, PartialEq)]
pub enum Version {
    /// The files as they are now
    Disk,
    /// The last commit, also when it changes. Before the first one there is nothing in it.
    Last,
    /// Before the first commit
    Nothing,
    Commit(String),
}

/// What is in one version of a file.
#[derive(Clone, Default, Debug)]
pub struct Content {
    pub bytes: Vec<u8>,
    pub size: u64,
    /// There is no such file in this version
    pub is_missing: bool,
}

/// A line of the comparison in one version.
#[derive(Clone, Debug, PartialEq)]
pub struct Side {
    pub kind: Kind,
    /// From 1
    pub number: Option<usize>,
    pub text: String,
    /// What differs from the other version
    pub words: Vec<Part>,
    /// What the language was in the middle of before this line, such as a comment
    pub before: State,
}

/// The whole comparison of two texts.
#[derive(Default)]
pub struct Comparison {
    /// Only its name, because the patterns of a language belong to one thread
    pub language: Option<&'static str>,
    pub lines: Vec<[Side; 2]>,
    /// Lines that differ and follow each other
    pub blocks: Vec<Range<usize>>,
    /// Added and removed lines
    pub counts: (usize, usize),
}

/// What is on the screen: one line, or a number of equal ones in the place of which stands one row.
#[derive(Clone, Debug, PartialEq)]
pub enum Piece {
    Line(usize),
    Fold(Range<usize>),
}

impl Repository {
    fn name_of(&self, version: &Version) -> Result<Option<OsString>> {
        Ok(match version {
            Version::Disk => None,
            Version::Last => Some(self.base()?),
            Version::Nothing => Some(self.nothing()?),
            Version::Commit(id) => Some(id.into()),
        })
    }

    /// Files that differ, with the numbers of their lines. Only below the paths; with none of them everywhere.
    pub fn compare_files(&self, before: &Version, after: &Version, paths: &[impl AsRef<Path>]) -> Result<Vec<(Change, Counts)>> {
        let (first, second) = (self.name_of(before)?, self.name_of(after)?);
        // Git compares a commit with the disk, and the other way round only when it is told so
        let is_turned = first.is_none();
        let names: Vec<OsString> = first.into_iter().chain(second).collect();
        if names.is_empty() {
            return Ok(Vec::new());
        }
        let ask = |how: &str| {
            let options = DIFF.iter().filter(|a| !a.starts_with("--unified")).copied().chain(["-z", how]).chain(is_turned.then_some("-R"));
            let call = self.ask(options.map(OsString::from).chain(names.iter().cloned()));
            if paths.is_empty() { call.paths(["."]) } else { call.paths(paths) }.run()
        };
        let mut counts = parse_counts(&ask("--numstat")?);
        let mut files: Vec<_> = parse_files(&ask("--name-status")?).into_iter().map(|c| (counts.remove(&c.path).flatten(), c)).map(|(n, c)| (c, n)).collect();
        if [before, after].contains(&&Version::Disk) {
            let sign = if is_turned { Sign::Deleted } else { Sign::New };
            let status = self.with_new_files(self.status(Path::new(""))?)?;
            let is_asked = |path: &Path| paths.is_empty() || paths.iter().any(|p| path.starts_with(p));
            let new = status.changes.into_iter().filter(|c| c.is_untracked && !c.is_folder && is_asked(&c.path));
            // What the older version still had under this name has been compared already
            let known: Vec<_> = files.iter().map(|f| f.0.path.clone()).collect();
            files.extend(new.filter(|c| !known.contains(&c.path)).map(|c| (Change { sign, ..c }, None)));
            files.sort_by(|a, b| a.0.path.cmp(&b.0.path));
        }
        Ok(files)
    }

    /// Not more than `most` bytes; the size is always the whole one.
    pub fn content(&self, version: &Version, path: &Path, most: u64) -> Result<Content> {
        let missing = Content { is_missing: true, ..Content::default() };
        let Some(name) = self.name_of(version)? else {
            let path = self.place.root.join(path);
            let Ok(info) = path.symlink_metadata() else { return Ok(missing) };
            let mut bytes = Vec::new();
            if info.is_symlink() {
                bytes = path.read_link()?.into_os_string().into_encoded_bytes();
            } else if info.is_file() {
                std::fs::File::open(path)?.take(most).read_to_end(&mut bytes)?;
            }
            return Ok(Content { bytes, size: info.len(), is_missing: false });
        };
        let mut whole = name.clone();
        whole.push(":");
        whole.push(path);
        let answer = self.ask(["cat-file".as_ref(), "blob".as_ref(), whole.as_os_str()]).most(most as usize).answer()?;
        if answer.code != 0 && !answer.is_cut {
            return Ok(missing);
        }
        let size = if answer.is_cut { self.size(&name, path) } else { answer.out.len() as u64 };
        Ok(Content { bytes: answer.out, size, is_missing: false })
    }

    /// The commit at which two branches went apart.
    pub fn fork(&self, one: &str, other: &str) -> Result<Option<String>> {
        let answer = self.ask(["merge-base", one, other]).answer()?;
        Ok((answer.code == 0).then(|| String::from_utf8_lossy(&answer.out).trim().into()))
    }
}

impl Content {
    pub fn is_text(&self) -> bool {
        self.size <= LARGEST && textfile::looks_like_text(&self.bytes)
    }

    fn text(self) -> String {
        textfile::decode_any(self.bytes).replace("\r\n", "\n").replace('\r', "\n")
    }
}

/// Lines of a text. The end of the last line does not begin another one.
fn lines(text: &str) -> Vec<&str> {
    text.strip_suffix('\n').map_or_else(|| if text.is_empty() { Vec::new() } else { text.split('\n').collect() }, |t| t.split('\n').collect())
}

/// Without what would begin another line on the screen, and not without end.
fn shown(line: &str) -> String {
    let end = line.char_indices().nth(LONGEST).map_or(line.len(), |c| c.0);
    line[..end].replace(['\0', '\u{2028}', '\u{2029}', '\u{b}', '\u{c}', '\u{85}'], " ")
}

impl Comparison {
    pub fn new(contents: [Content; 2], name: &str, skip_spaces: bool) -> Self {
        let texts = contents.map(Content::text);
        let sides = [lines(&texts[0]), lines(&texts[1])];
        let rows = if skip_spaces {
            let keys = sides.each_ref().map(|s| s.iter().map(|l| l.split_whitespace().collect::<String>()).collect::<Vec<_>>());
            let keys = keys.each_ref().map(|k| k.iter().map(String::as_str).collect::<Vec<_>>());
            diff::compare(&keys[0], &keys[1])
        } else {
            diff::compare(&sides[0], &sides[1])
        };
        let language = syntax::detect(name, sides[1].first().or(sides[0].first()).unwrap_or(&""));
        let mut states = [State::default(), State::default()];
        let mut pieces = Vec::new();
        let mut counts = (0, 0);
        let lines: Vec<[Side; 2]> = rows
            .iter()
            .map(|row| {
                let mut side = |n: usize, at: Option<usize>, other: Kind| {
                    let before = states[n].clone();
                    let Some(at) = at else { return Side { kind: Kind::Missing, number: None, text: String::new(), words: Vec::new(), before } };
                    let text = shown(sides[n][at]);
                    if let Some(language) = language {
                        pieces.clear();
                        states[n] = syntax::color(language, &text, before.clone(), &mut pieces);
                    }
                    Side { kind: if row.kind == diff::Kind::Same { Kind::Same } else { other }, number: Some(at + 1), text, words: Vec::new(), before }
                };
                let mut pair = [side(0, row.left, Kind::Removed), side(1, row.right, Kind::Added)];
                counts.0 += usize::from(pair[1].kind == Kind::Added);
                counts.1 += usize::from(pair[0].kind == Kind::Removed);
                if row.kind == diff::Kind::Changed
                    && let Some([left, right]) = diff::words(&pair[0].text, &pair[1].text)
                {
                    (pair[0].words, pair[1].words) = (left, right);
                }
                pair
            })
            .collect();
        let mut blocks: Vec<Range<usize>> = Vec::new();
        for (n, _) in rows.iter().enumerate().filter(|(_, r)| r.kind != diff::Kind::Same) {
            match blocks.last_mut() {
                Some(last) if last.end == n => last.end = n + 1,
                _ => blocks.push(n..n + 1),
            }
        }
        Comparison { language: language.map(|l| l.id.as_str()), lines, blocks, counts }
    }

    /// Equal lines far from every change are folded, unless `is_open` says that the fold beginning there was opened.
    pub fn pieces(&self, is_open: impl Fn(usize) -> bool) -> Vec<Piece> {
        let mut pieces = Vec::new();
        let mut same = |from: usize, to: usize| {
            let start = if from == 0 { 0 } else { (from + AROUND).min(to) };
            let end = if to == self.lines.len() { to } else { to.saturating_sub(AROUND).max(start) };
            if end - start < FEWEST || is_open(start) {
                return pieces.extend((from..to).map(Piece::Line));
            }
            pieces.extend((from..start).map(Piece::Line));
            pieces.push(Piece::Fold(start..end));
            pieces.extend((end..to).map(Piece::Line));
        };
        let mut at = 0;
        let mut changed = Vec::new();
        for block in &self.blocks {
            same(at, block.start);
            changed.push(block.clone());
            at = block.end;
        }
        same(at, self.lines.len());
        // The changes themselves come in their places
        let mut all: Vec<Piece> = pieces.into_iter().chain(changed.into_iter().flatten().map(Piece::Line)).collect();
        all.sort_by_key(|p| match p {
            Piece::Line(n) => *n,
            Piece::Fold(range) => range.start,
        });
        all
    }
}
