//! Whether the program of a cloud has already sent what was copied. Only what it says itself counts.

use super::plan::{Backup, Target};
use crate::disks::server_of;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sending {
    /// This program does not tell others
    Unknown,
    /// So many files are left
    Left(usize),
    Sent,
}

/// A command line has its limits
const AT_ONCE: usize = 200;

pub fn ask(backup: &Backup, target: &Target, files: &[PathBuf]) -> Sending {
    // The system answers only when the server has the file
    if server_of(&target.path).is_some() {
        return Sending::Sent;
    }
    if target.service != "Dropbox" || files.is_empty() {
        return Sending::Unknown;
    }
    let mut left = 0;
    for files in files.chunks(AT_ONCE) {
        let paths = files.iter().map(|f| backup.there(target, f));
        let Some(answer) = dropbox(Path::new("dropbox"), paths) else { return Sending::Unknown };
        let Some(count) = waiting(&answer) else { return Sending::Unknown };
        left += count;
    }
    if left == 0 { Sending::Sent } else { Sending::Left(left) }
}

fn dropbox(program: &Path, files: impl Iterator<Item = PathBuf>) -> Option<String> {
    let output = Command::new(program).arg("filestatus").args(files).env("LC_ALL", "C.UTF-8").stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    output.status.success().then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

/// Each line ends with a state: "/home/alex/Dropbox/a.txt: up to date". Any other word than the two known ones tells nothing.
fn waiting(answer: &str) -> Option<usize> {
    let states: Vec<&str> = answer.lines().filter(|l| !l.trim().is_empty()).map(|l| l.rsplit(": ").next().unwrap_or_default().trim()).collect();
    let is_known = !states.is_empty() && states.iter().all(|s| matches!(*s, "up to date" | "syncing"));
    is_known.then(|| states.iter().filter(|s| **s == "syncing").count())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn answers_of_dropbox() {
        assert_eq!(waiting("/d/a: b.txt: up to date\n/d/c.txt: syncing\n"), Some(1));
        assert_eq!(waiting("/d/a.txt: up to date\n"), Some(0));
        assert_eq!(waiting("/d/a.txt: unwatched\n"), None);
        assert_eq!(waiting("Dropbox isn't running!\n"), None);
        assert_eq!(waiting(""), None);
    }
}
