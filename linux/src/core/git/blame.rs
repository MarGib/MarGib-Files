//! Which commit each line of a file comes from.

use super::Repository;
use super::history::Commit;
use super::run::Result;
use crate::Cancel;
use std::collections::HashMap;
use std::path::Path;

/// Longer files take Git too long
pub const LARGEST: usize = 2 << 20;
pub const LONGEST: usize = 20_000;

#[derive(Debug, Default, PartialEq)]
pub struct Blame {
    pub commits: Vec<Commit>,
    /// For each line the number of its commit above. None is not committed yet.
    pub lines: Vec<Option<usize>>,
}

impl Blame {
    /// The output of `git blame --porcelain`. A commit is described only where it comes for the first time.
    pub fn parse(out: &[u8]) -> Blame {
        let mut blame = Blame::default();
        let mut known: HashMap<String, usize> = HashMap::new();
        let mut now = None;
        for line in out.split(|b| *b == b'\n') {
            let text = String::from_utf8_lossy(line);
            if line.first() == Some(&b'\t') {
                let is_there = now.filter(|n: &usize| blame.commits[*n].id.bytes().any(|b| b != b'0'));
                blame.lines.push(is_there);
                now = None;
                continue;
            }
            let (name, value) = text.split_once(' ').unwrap_or((&text, ""));
            let Some(n) = now else {
                if matches!(name.len(), 40 | 64) {
                    now = Some(*known.entry(name.into()).or_insert_with(|| {
                        blame.commits.push(Commit { id: name.into(), parents: Vec::new(), author: String::new(), email: String::new(), time: 0, subject: String::new() });
                        blame.commits.len() - 1
                    }));
                }
                continue;
            };
            let commit = &mut blame.commits[n];
            match name {
                "author" => commit.author = value.into(),
                "author-mail" => commit.email = value.trim_matches(['<', '>']).into(),
                "author-time" => commit.time = value.parse().unwrap_or(0),
                "summary" => commit.subject = value.into(),
                _ => {}
            }
        }
        blame
    }

    pub fn commit(&self, line: usize) -> Option<&Commit> {
        self.commits.get((*self.lines.get(line)?)?)
    }
}

impl Repository {
    /// Of the file on the disk, or as it was at a commit. Changes of spaces do not count.
    pub fn blame(&self, commit: Option<&str>, file: &Path, cancel: &Cancel) -> Result<Blame> {
        let arguments = ["blame", "--porcelain", "-w", "--no-textconv", "--encoding=UTF-8"].into_iter().chain(commit);
        Ok(Blame::parse(&self.ask(arguments).paths([file]).cancel(cancel).run()?))
    }
}
