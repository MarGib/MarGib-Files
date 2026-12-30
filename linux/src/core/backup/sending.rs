//! Whether the program of a cloud has already sent what was copied. Only what it says itself counts.

use super::look::Arrived;
use super::plan::{Backup, Target};
use crate::disks::server_of;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Sending {
    /// This program does not tell others, or it has not confirmed every file
    #[default]
    Unknown,
    /// So many files are left
    Left(usize),
    /// Every file of the copy
    Sent,
}

/// A command line has its limits
const AT_ONCE: usize = 200;

/// Whether the program of this cloud tells it about single files.
pub fn can_tell(target: &Target) -> bool {
    target.service == "Dropbox" && server_of(&target.path).is_none()
}

/// Asks about the files that the last look has found there. Those that are confirmed leave the list.
pub fn ask(backup: &Backup, target: &Target, arrived: &mut Arrived) -> Sending {
    ask_with(Path::new("dropbox"), backup, target, arrived)
}

/// The same with another program in the place of Dropbox, for the tests.
pub fn ask_with(program: &Path, backup: &Backup, target: &Target, arrived: &mut Arrived) -> Sending {
    let whole = if arrived.is_whole { Sending::Sent } else { Sending::Unknown };
    // The system answers only when the server has the file
    if server_of(&target.path).is_some() {
        return whole;
    }
    if !can_tell(target) {
        return Sending::Unknown;
    }
    let mut left = Vec::new();
    for files in arrived.files.chunks(AT_ONCE) {
        let paths = files.iter().map(|f| backup.there(target, f));
        let states = dropbox(program, paths).and_then(|answer| waiting(&answer)).filter(|s| s.len() == files.len());
        let Some(states) = states else { return Sending::Unknown };
        left.extend(files.iter().zip(states).filter(|(_, waits)| *waits).map(|(file, _)| file.clone()));
    }
    arrived.files = left;
    if arrived.files.is_empty() { whole } else { Sending::Left(arrived.files.len()) }
}

fn dropbox(program: &Path, files: impl Iterator<Item = PathBuf>) -> Option<String> {
    let output = Command::new(program).arg("filestatus").args(files).env("LC_ALL", "C.UTF-8").stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    output.status.success().then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

/// Which files still wait. Each line ends with a state: "/home/alex/Dropbox/a.txt: up to date". Any other word than the
/// two known ones tells nothing.
fn waiting(answer: &str) -> Option<Vec<bool>> {
    let state = |line: &str| match line.rsplit(": ").next().unwrap_or_default().trim() {
        "up to date" => Some(false),
        "syncing" => Some(true),
        _ => None,
    };
    answer.lines().filter(|l| !l.trim().is_empty()).map(state).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn answers_of_dropbox() {
        assert_eq!(waiting("/d/a: b.txt: up to date\n/d/c.txt: syncing\n"), Some(vec![false, true]));
        assert_eq!(waiting("/d/a.txt: up to date\n"), Some(vec![false]));
        assert_eq!(waiting("/d/a.txt: unwatched\n"), None);
        assert_eq!(waiting("Dropbox isn't running!\n"), None);
        assert_eq!(waiting(""), Some(vec![]));
    }
}
