//! What to know before a commit: keys inside of files, files to ignore, and descriptions used before.

use super::Repository;
use super::changes::{DIFF, Diff, Kind};
use super::parts::FROM_INPUT;
use super::run::{Problem, Reason, Result, paths};
use super::status::{Change, Sign};
use std::collections::HashSet;
use std::ffi::OsString;
use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

/// Larger files are not searched for keys
const MOST_BYTES: u64 = 2 << 20;
/// Nor more than so much in all of them together
const MOST_TOGETHER: u64 = 64 << 20;
/// The same signs as in [`has_key`], for Git to find files that may have one
const KEYS: &str = "-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pos]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9]|AKIA[A-Z0-9]{16}";

/// Whether a line holds a key. A short list of sure signs, because false alarms teach to pass over warnings.
pub fn has_key(line: &[u8]) -> bool {
    let after = |start: &str, count: usize, fits: fn(&u8) -> bool| {
        line.windows(start.len()).enumerate().filter(|(_, w)| *w == start.as_bytes()).any(|(at, _)| line[at + start.len()..].iter().take_while(|b| fits(b)).count() >= count)
    };
    let is_letter: fn(&u8) -> bool = u8::is_ascii_alphanumeric;
    let is_private = || {
        let text = String::from_utf8_lossy(line);
        text.split("-----BEGIN ").skip(1).any(|t| t.split_once("PRIVATE KEY-----").is_some_and(|(kind, _)| kind.bytes().all(|b| b == b' ' || b.is_ascii_uppercase())))
    };
    ["ghp_", "gho_", "ghs_"].iter().any(|s| after(s, 36, is_letter))
        || after("github_pat_", 1, is_letter)
        || after("AKIA", 16, |b| b.is_ascii_uppercase() || b.is_ascii_digit())
        || is_private()
}

/// A line for `.gitignore` that means just this path.
pub fn pattern(path: &Path) -> Vec<u8> {
    let mut out = vec![b'/'];
    out.extend(escaped(path.as_os_str().as_bytes()));
    out
}

/// All files with the ending of this one.
pub fn ending(path: &Path) -> Option<Vec<u8>> {
    path.extension().map(|e| [b"*.", escaped(e.as_bytes()).as_slice()].concat())
}

fn escaped(name: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(name.len());
    // Spaces at the end would be left out
    let end = name.iter().rposition(|b| *b != b' ').map_or(0, |n| n + 1);
    for (n, b) in name.iter().enumerate() {
        if matches!(b, b'\\' | b'*' | b'?' | b'[' | b']') || n >= end {
            out.push(b'\\');
        }
        out.push(*b);
    }
    out
}

impl Repository {
    /// Files with a key in what was added.
    pub fn with_keys(&self, changes: &[Change]) -> Result<HashSet<PathBuf>> {
        let mut left = MOST_TOGETHER;
        let mut is_small = |c: &&Change| {
            let size = self.place.root.join(&c.path).symlink_metadata().ok().filter(|m| m.is_file()).map_or(u64::MAX, |m| m.len());
            let fits = size <= MOST_BYTES && size <= left;
            left -= if fits { size } else { 0 };
            fits
        };
        let (new, known): (Vec<&Change>, Vec<&Change>) = changes.iter().filter(|c| c.sign != Sign::Deleted).filter(&mut is_small).partition(|c| c.is_untracked);
        let mut found = HashSet::new();
        for change in new {
            let mut bytes = Vec::new();
            let read = fs::File::open(self.place.root.join(&change.path)).and_then(|f| f.take(MOST_BYTES).read_to_end(&mut bytes));
            if read.is_ok() && !bytes.iter().take(8000).any(|b| *b == 0) && bytes.split(|b| *b == b'\n').any(has_key) {
                found.insert(change.path.clone());
            }
        }
        if !known.is_empty() {
            let base = self.base()?;
            let options = DIFF.iter().map(OsString::from).chain(["--name-only".into(), "-z".into(), format!("-G{KEYS}").into(), base.clone()]);
            // Many names do not fit in one command
            for some in known.chunks(500) {
                let out = self.ask(options.clone()).paths(some.iter().flat_map(|c| c.paths())).run()?;
                for path in paths(&out) {
                    // It may also be a line that was removed
                    let Some(change) = some.iter().find(|c| c.path == path) else { continue };
                    let Diff { lines, .. } = self.diff_of(std::slice::from_ref(&base), change)?;
                    if lines.iter().any(|l| l.kind == Kind::Added && has_key(l.text.as_bytes())) {
                        found.insert(path);
                    }
                }
            }
        }
        Ok(found)
    }

    /// Adds a line to `.gitignore` at the top of the repository.
    pub fn ignore(&self, pattern: &[u8]) -> Result<()> {
        // A line cannot hold the end of a line
        if pattern.contains(&b'\n') || pattern.contains(&b'\r') {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        let path = self.place.root.join(".gitignore");
        let old = match fs::read(&path) {
            Err(e) if e.kind() == ErrorKind::NotFound => Vec::new(),
            other => other?,
        };
        if old.split(|b| *b == b'\n').any(|l| l.strip_suffix(b"\r").unwrap_or(l) == pattern) {
            return Ok(());
        }
        let end: &[u8] = if old.windows(2).any(|w| w == b"\r\n") { b"\r\n" } else { b"\n" };
        let mut line = Vec::new();
        if !old.is_empty() && !old.ends_with(b"\n") {
            line.extend(end);
        }
        line.extend(pattern);
        line.extend(end);
        Ok(OpenOptions::new().append(true).create(true).open(&path)?.write_all(&line)?)
    }

    /// Git keeps the file no more, and it stays on the disk.
    pub fn stop_keeping(&self, path: &Path) -> Result<()> {
        self.act(["rm", "--quiet", "--cached", "--force"].iter().chain(&FROM_INPUT)).send_paths([path]).run().map(drop)
    }

    /// Descriptions that the user has written here before, the newest first.
    pub fn descriptions(&self) -> Result<Vec<String>> {
        let Some((_, email)) = self.author()? else { return Ok(Vec::new()) };
        if self.commit_of("HEAD")?.is_none() {
            return Ok(Vec::new());
        }
        let author = format!("--author=<{email}>");
        let out =
            self.ask(["log", "-z", "--max-count=20", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--fixed-strings", &author, "--format=%B", "HEAD", "--"]).run()?;
        let mut list: Vec<String> = Vec::new();
        for text in String::from_utf8_lossy(&out).split('\0').map(str::trim).filter(|t| !t.is_empty()) {
            if !list.iter().any(|l| l == text) {
                list.push(text.into());
            }
        }
        Ok(list)
    }

    /// What the settings of Git want a description to begin with.
    pub fn template(&self) -> Result<Option<String>> {
        let answer = self.ask(["config", "--type=path", "--get", "commit.template"]).answer()?;
        let path = String::from_utf8_lossy(&answer.out).trim_end_matches('\n').to_string();
        if answer.code != 0 || path.is_empty() {
            return Ok(None);
        }
        let mut text = Vec::new();
        let file = fs::File::open(self.place.root.join(path));
        Ok(file.and_then(|f| f.take(1 << 16).read_to_end(&mut text)).ok().map(|_| String::from_utf8_lossy(&text).into_owned()))
    }
}

/// A description without the lines that a template explains itself with.
pub fn without_comments(text: &str) -> String {
    text.lines().filter(|l| !l.starts_with('#')).collect::<Vec<_>>().join("\n").trim().into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys() {
        let long = "a1B2".repeat(9);
        for line in [
            "-----BEGIN PRIVATE KEY-----".to_string(),
            "  -----BEGIN OPENSSH PRIVATE KEY-----".into(),
            format!("token = \"ghp_{long}\""),
            format!("x gho_{long}"),
            format!("ghs_{long}"),
            "github_pat_11ABC".into(),
            "id=AKIAABCDEFGHIJKLMNOP".into(),
        ] {
            assert!(has_key(line.as_bytes()), "{line}");
        }
        for line in ["password = secret", "-----BEGIN PUBLIC KEY-----", "-----BEGIN CERTIFICATE-----", "ghp_short", "AKIAabcdefghijklmnop", "github_pat_", ""] {
            assert!(!has_key(line.as_bytes()), "{line}");
        }
    }
}
