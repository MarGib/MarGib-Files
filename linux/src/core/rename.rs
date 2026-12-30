//! New names for many files at once.

use crate::folder::with_path;
use crate::history::{self, Step};
use crate::log::{self, Area};
use crate::names::{display_name, exists, name_problem, split_name, strip_diacritics};
use crate::text::{t, tf};
use crate::{Result, connection, files, sizes, store};
use std::collections::HashSet;
use std::path::PathBuf;

#[derive(Default)]
pub struct Rules {
    pub find: String,
    pub replace: String,
    /// "[C]" in it becomes the number of the file
    pub prefix: String,
    pub plain_letters: bool,
}

pub struct Renamed {
    pub from: PathBuf,
    pub is_folder: bool,
    pub name: String,
}

impl Renamed {
    fn to(&self) -> PathBuf {
        self.from.with_file_name(&self.name)
    }
    pub fn is_change(&self) -> bool {
        self.from.file_name().is_some_and(|n| n != self.name.as_str())
    }
}

/// Capital and small letters count as the same, as in the search.
fn replace_all(text: &str, find: &str, replace: &str) -> String {
    let find: Vec<char> = find.to_lowercase().chars().collect();
    // How many bytes of the beginning match
    let found = |text: &str| {
        let mut n = 0;
        for (at, c) in text.char_indices() {
            if n == find.len() {
                return Some(at);
            }
            for small in c.to_lowercase() {
                if find.get(n) != Some(&small) {
                    return None;
                }
                n += 1;
            }
        }
        (n == find.len()).then_some(text.len())
    };
    let (mut made, mut rest) = (String::with_capacity(text.len()), text);
    while let Some(c) = rest.chars().next() {
        let length = match found(rest) {
            Some(length) => {
                made.push_str(replace);
                length
            }
            None => {
                made.push(c);
                c.len_utf8()
            }
        };
        rest = &rest[length..];
    }
    made
}

/// What the rules make of the names; endings of files stay as they are.
pub fn plan(files: &[(PathBuf, bool)], rules: &Rules) -> Vec<Renamed> {
    let digits = files.len().to_string().len().max(2);
    let one = |(n, (path, is_folder)): (usize, &(PathBuf, bool))| {
        let old = display_name(path);
        let (stem, ending) = if *is_folder { (old.as_str(), "") } else { split_name(&old) };
        let stem = if rules.find.is_empty() { stem.to_string() } else { replace_all(stem, &rules.find, &rules.replace) };
        let stem = rules.prefix.replace("[C]", &format!("{:0digits$}", n + 1)) + &stem;
        let stem = if rules.plain_letters { strip_diacritics(&stem) } else { stem };
        Renamed { from: path.clone(), is_folder: *is_folder, name: stem + ending }
    };
    files.iter().enumerate().map(one).collect()
}

/// A name that is not valid, two files with the same new name, or a name that another file has already.
pub fn problem(plan: &[Renamed]) -> Option<String> {
    let changes = || plan.iter().filter(|r| r.is_change());
    let leaving: HashSet<_> = changes().map(|r| &r.from).collect();
    let mut taken = HashSet::new();
    for file in changes() {
        if let Some(problem) = name_problem(file.name.trim()) {
            return Some(problem.to_string());
        }
        let to = file.to();
        let is_other = || !files::is_same_file(&file.from, &to);
        if !taken.insert(to.clone()) || !leaving.contains(&to) && exists(&to) && is_other() {
            return Some(tf("Two files would be named {0}.", &[&file.name]));
        }
    }
    None
}

/// Gives the names and tells how many files got one, and what went wrong with the others.
pub fn run(plan: &[Renamed]) -> (usize, Vec<String>) {
    let _doing = log::doing(Area::Move);
    let changes: Vec<_> = plan.iter().filter(|r| r.is_change()).collect();
    let leaving: HashSet<_> = changes.iter().map(|r| r.from.clone()).collect();
    let (mut steps, mut errors, mut second, mut count) = (Vec::new(), Vec::new(), Vec::new(), 0);
    let mut rename = |from: PathBuf, to: PathBuf| -> bool {
        let result: Result<()> = files::rename(&from, &to);
        match result {
            Ok(()) => {
                store::move_tags(&from, &to);
                sizes::forget_in(&from);
                steps.push(Step::Moved { from, to });
                true
            }
            Err(e) => {
                errors.push(with_path(&from, connection::reason(&from, e)));
                false
            }
        }
    };
    for file in &changes {
        let to = file.to();
        if !leaving.contains(&to) {
            count += usize::from(rename(file.from.clone(), to));
            continue;
        }
        // Names that swap among the files (a → b, b → a) go through one that nobody uses
        let mut n = 0;
        let middle = loop {
            let middle = file.from.with_file_name(format!(".mg{n}-{}", std::process::id()));
            if !exists(&middle) {
                break middle;
            }
            n += 1;
        };
        if rename(file.from.clone(), middle.clone()) {
            second.push((middle, to, file.from.clone()));
        }
    }
    for (middle, to, old) in second {
        if rename(middle.clone(), to) {
            count += 1;
        } else {
            rename(middle, old);
        }
    }
    history::record(format!("{}: {count}", t("Rename")), steps);
    (count, errors)
}
