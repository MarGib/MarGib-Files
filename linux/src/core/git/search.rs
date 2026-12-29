//! Looks for a text or a name in the files that Git takes care of, on the disk or in a version of the past.

use super::past::entry;
use super::run::{Reason, Result, paths};
use super::{Problem, Repository};
use crate::Cancel;
use crate::folder::{Info, look, open_dir};
use crate::names::now;
use crate::patterns::Patterns;
use crate::search::{Found, Hit, MOST};
use std::collections::HashSet;
use std::ffi::OsString;
use std::io::BufRead;
use std::os::fd::AsFd;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// So much of a line is shown, and so much of it before the place that was found
const SHOWN: usize = 300;
const BEFORE: usize = 60;

fn hit(line: u32, column: usize, bytes: &[u8]) -> Hit {
    let text = String::from_utf8_lossy(bytes);
    let column = String::from_utf8_lossy(&bytes[..column.min(bytes.len())]).chars().count();
    let start = text.chars().count() - text.trim_start().chars().count();
    let from = if column > start + SHOWN / 2 { column - BEFORE } else { start.min(column) };
    let mut shown: String = text.chars().skip(from).take(SHOWN).collect();
    if from > start {
        shown.insert(0, '…');
    }
    Hit { line, column, text: shown.trim_end().into() }
}

/// The next part up to a sign. None at the end.
fn part(from: &mut impl BufRead, end: u8) -> std::io::Result<Option<Vec<u8>>> {
    let mut part = Vec::new();
    let count = from.read_until(end, &mut part)?;
    part.pop_if(|b| *b == end);
    Ok((count > 0).then_some(part))
}

fn number(bytes: &[u8]) -> usize {
    std::str::from_utf8(bytes).ok().and_then(|t| t.parse().ok()).unwrap_or(0)
}

fn is_named(name: &Patterns, path: &Path) -> bool {
    name.names_fit(&path.file_name().unwrap_or_default().to_string_lossy())
}

/// On the disk, where the date is known too.
fn is_wanted(name: &Patterns, path: &Path, info: &Info) -> bool {
    is_named(name, path) && name.limits_fit(Some(info.size), Some(info.modified))
}

/// About a file on the disk. None when it is not there.
fn info(path: &Path) -> Option<Info> {
    let dir = open_dir(path.parent()?).ok()?;
    look(dir.fd().ok()?.as_fd(), path.file_name()?).ok()
}

impl Repository {
    /// Fills `found` as the work goes on, with paths from the folder `inside`. Without a commit the files on the disk
    /// are meant, also new ones, but not those that Git passes over.
    pub fn search_files(&self, commit: Option<&str>, inside: &Path, name: &str, text: &str, cancel: &Cancel, found: &Mutex<Vec<Found>>) -> Result<()> {
        let name = &Patterns::filter(name, now());
        if text.is_empty() { self.search_names(commit, inside, name, cancel, found) } else { self.search_text(commit, inside, name, text, cancel, found) }
    }

    fn search_names(&self, commit: Option<&str>, inside: &Path, name: &Patterns, cancel: &Cancel, found: &Mutex<Vec<Found>>) -> Result<()> {
        let add = |path: PathBuf, info: Info| {
            let mut found = found.lock().unwrap();
            if let Ok(own) = path.strip_prefix(inside)
                && found.len() < MOST
            {
                found.push(Found { path: own.into(), info, hit: None });
            }
        };
        if let Some(commit) = commit {
            let out = self.ask(["ls-tree", "-r", "-l", "-z", "--full-tree", commit]).paths([inside]).cancel(cancel).run()?;
            for entry in out.split(|b| *b == 0).filter_map(entry).filter(|e| is_named(name, &e.name) && name.limits_fit(Some(e.size), None)) {
                add(entry.name, Info { mode: entry.mode, size: entry.size, ..Info::default() });
            }
            return Ok(());
        }
        let out = self.ask(["ls-files", "-z", "--cached", "--others", "--exclude-standard"]).paths([inside]).cancel(cancel).run()?;
        let mut seen = HashSet::new();
        for path in paths(&out) {
            cancel.check()?;
            // A file with a conflict is named once for each side
            if !is_named(name, &path) || !seen.insert(path.clone()) {
                continue;
            }
            // What was deleted is still known to Git
            if let Some(info) = info(&self.place.root.join(&path)).filter(|i| is_wanted(name, &path, i)) {
                add(path, info);
            }
        }
        Ok(())
    }

    fn search_text(&self, commit: Option<&str>, inside: &Path, name: &Patterns, text: &str, cancel: &Cancel, found: &Mutex<Vec<Found>>) -> Result<()> {
        let mut arguments = vec!["grep", "-n", "--column", "-I", "-z", "-F", "-i", "--no-color", "--no-textconv"];
        if commit.is_none() {
            arguments.push("--untracked");
        }
        arguments.extend(["-e", text]);
        arguments.extend(commit);
        let mut stream = self.ask(arguments).paths([inside]).stream()?;
        let (stopper, is_over) = (stream.stopper(), AtomicBool::new(false));
        // Sizes in a version are asked before, all at once
        let sized = if commit.is_some() && name.has_limits() {
            let list = Mutex::default();
            self.search_names(commit, inside, name, cancel, &list)?;
            Some(list.into_inner().unwrap().into_iter().map(|f| inside.join(f.path)).collect::<HashSet<_>>())
        } else {
            None
        };
        std::thread::scope(|scope| {
            scope.spawn(|| {
                while !is_over.load(Ordering::Relaxed) {
                    if cancel.is_set() {
                        return stopper.stop();
                    }
                    std::thread::sleep(Duration::from_millis(20));
                }
            });
            let mut read = || -> Result<bool> {
                let mut last: Option<(PathBuf, Option<Info>)> = None;
                let from = stream.raw();
                while let Some(path) = part(from, 0)? {
                    let path = match commit {
                        // The name of the version comes first, and a file can have a colon in its name too
                        Some(commit) => path.strip_prefix(commit.as_bytes()).and_then(|p| p.strip_prefix(b":")).unwrap_or(&path).to_vec(),
                        None => path,
                    };
                    let path: PathBuf = OsString::from_vec(path).into();
                    let line = number(&part(from, 0)?.unwrap_or_default()) as u32;
                    let column = number(&part(from, 0)?.unwrap_or_default());
                    let words = part(from, b'\n')?.unwrap_or_default();
                    if last.as_ref().is_none_or(|l| l.0 != path) {
                        let info = if commit.is_some() { Some(Info::default()) } else { info(&self.place.root.join(&path)) };
                        let fits = |i: &Info| match &sized {
                            Some(list) => list.contains(&path),
                            None if commit.is_some() => is_named(name, &path),
                            None => is_wanted(name, &path, i),
                        };
                        let info = info.filter(fits);
                        last = Some((path.clone(), info));
                    }
                    let Some((_, Some(info))) = last else { continue };
                    let Ok(own) = path.strip_prefix(inside) else { continue };
                    let mut found = found.lock().unwrap();
                    found.push(Found { path: own.into(), info, hit: Some(hit(line, column.saturating_sub(1), &words)) });
                    if found.len() >= MOST {
                        return Ok(false);
                    }
                }
                Ok(true)
            };
            let result = read();
            is_over.store(true, Ordering::Relaxed);
            cancel.check()?;
            if result? {
                match stream.next() {
                    // That is how Git says that there is nothing
                    Err(Problem::Git(Reason::Unknown, text)) if text.is_empty() => {}
                    end => drop(end?),
                }
            }
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_lines_are_cut_around_the_place() {
        assert_eq!(hit(3, 4, "\t\tżx = 1;  ".as_bytes()), Hit { line: 3, column: 3, text: "żx = 1;".into() });
        let long = "a".repeat(1000) + "needle" + &"b".repeat(1000);
        let hit = hit(1, 1000, long.as_bytes());
        assert_eq!(hit.column, 1000);
        assert!(hit.text.starts_with("…aaa") && hit.text.contains("needle") && hit.text.chars().count() == SHOWN + 1);
    }
}
