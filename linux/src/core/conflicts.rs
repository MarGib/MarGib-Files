//! Files that would land on others, and what becomes of them.

use crate::files::is_same_file;
use crate::names::free_name;
use crate::transfer::Choice;
use gtk::glib;
use std::cmp::Ordering;
use std::collections::HashMap;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// What arrives, and what is already there.
#[derive(Clone, Debug)]
pub struct Conflict {
    pub from: PathBuf,
    pub to: PathBuf,
    pub from_size: i64,
    pub to_size: i64,
    pub from_time: i64,
    pub to_time: i64,
    pub from_folder: bool,
    pub to_folder: bool,
}

/// What becomes of one file.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Decision {
    Replace,
    KeepBoth,
    Skip,
}

/// The answer of the user: one for all files, or one for each in their order.
pub enum Answer {
    All(Choice),
    Each(Vec<Decision>),
}

impl From<Choice> for Answer {
    fn from(choice: Choice) -> Self {
        Answer::All(choice)
    }
}

impl Answer {
    /// Nothing when the user has cancelled. A file without an answer stays next to the other one.
    pub fn decisions(self, conflicts: &[Conflict]) -> Option<Vec<Decision>> {
        match self {
            Answer::All(Choice::Cancel) => None,
            Answer::All(choice) => Some(conflicts.iter().map(|c| c.decide(choice)).collect()),
            Answer::Each(mut each) => {
                each.resize(conflicts.len(), Decision::KeepBoth);
                Some(conflicts.iter().zip(each).map(|(c, d)| c.allowed(d)).collect())
            }
        }
    }
}

impl Conflict {
    /// A file and a folder of the same name never replace each other.
    pub fn is_mixed(&self) -> bool {
        self.from_folder != self.to_folder
    }

    /// Greater when the file that arrives is newer. Sticks and archives keep only every second second.
    pub fn age(&self) -> Ordering {
        if (self.from_time - self.to_time).abs() <= 2 { Ordering::Equal } else { self.from_time.cmp(&self.to_time) }
    }

    /// What stands in the window before the user decides about each file.
    pub fn suggestion(&self) -> Decision {
        self.allowed(if self.age() == Ordering::Greater { Decision::Replace } else { Decision::KeepBoth })
    }

    pub fn allowed(&self, decision: Decision) -> Decision {
        if self.is_mixed() && decision == Decision::Replace { Decision::KeepBoth } else { decision }
    }

    fn decide(&self, choice: Choice) -> Decision {
        self.allowed(match choice {
            Choice::Replace => Decision::Replace,
            Choice::ReplaceOlder if self.is_mixed() || self.age() == Ordering::Greater => Decision::Replace,
            Choice::KeepBoth => Decision::KeepBoth,
            Choice::ReplaceOlder | Choice::Skip | Choice::Cancel => Decision::Skip,
        })
    }
}

/// Looks for conflicts among files that are listed folder by folder. Asks the disk.
#[derive(Default)]
pub struct Finder {
    /// Nothing can be in the way in a folder that is not there, and most files of a large copy go to such folders
    last: Option<(PathBuf, bool)>,
    /// What has been met, with its disk and number
    taken: HashMap<glib::GString, Vec<(PathBuf, u64, u64)>>,
}

impl Finder {
    /// What has the name already. Folders that meet become one, so they are no conflict.
    pub fn meet(&mut self, from: impl FnOnce() -> PathBuf, to: &Path, is_folder: bool, size: i64, modified: i64) -> Option<Conflict> {
        let folder = to.parent()?;
        if self.last.as_ref().is_none_or(|(last, _)| last != folder) {
            self.last = Some((folder.to_path_buf(), folder.is_dir()));
        }
        if self.last.as_ref().is_some_and(|(_, is_there)| !is_there) {
            return None;
        }
        let there = to.symlink_metadata().ok()?;
        if is_folder && to.is_dir() {
            return None;
        }
        // Files from different folders may get one name; some disks do not tell capital letters either
        let same = self.taken.entry(glib::casefold(to.to_string_lossy())).or_default();
        if same.iter().any(|(path, disk, number)| path == to || (*disk, *number) == (there.dev(), there.ino())) {
            return None;
        }
        let from = from();
        if is_same_file(&from, to) {
            return None;
        }
        same.push((to.to_path_buf(), there.dev(), there.ino()));
        let to_size = if there.is_dir() { 0 } else { there.len() as i64 };
        let (to_time, to_folder) = (there.mtime(), there.is_dir());
        Some(Conflict { from, to: to.to_path_buf(), from_size: size, to_size, from_time: modified, to_time, from_folder: is_folder, to_folder })
    }
}

/// Where folders go that would land on files, or nowhere.
pub struct Detours(Vec<(PathBuf, Option<PathBuf>)>);

impl Detours {
    pub fn new(conflicts: &[Conflict], decisions: &[Decision]) -> Self {
        let folders = conflicts.iter().zip(decisions).filter(|(c, _)| c.from_folder);
        Detours(folders.map(|(c, d)| (c.to.clone(), (*d != Decision::Skip).then(|| free_name(&c.to)))).collect())
    }

    /// The new target of everything in such a folder. Nothing when it stays where it is.
    pub fn target(&self, to: PathBuf) -> Option<PathBuf> {
        for (old, new) in &self.0 {
            if let Ok(rest) = to.strip_prefix(old) {
                // Joining nothing would add a slash
                return new.as_ref().map(|new| if rest.as_os_str().is_empty() { new.clone() } else { new.join(rest) });
            }
        }
        Some(to)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn conflict(from_time: i64, to_time: i64, from_folder: bool, to_folder: bool) -> Conflict {
        Conflict { from: "/a/x".into(), to: "/b/x".into(), from_size: 1, to_size: 1, from_time, to_time, from_folder, to_folder }
    }

    #[test]
    fn every_choice() {
        use Decision::*;
        let all =
            [conflict(100, 90, false, false), conflict(90, 100, false, false), conflict(100, 98, false, false), conflict(100, 90, true, false), conflict(90, 100, false, true)];
        let decided = |choice: Choice| Answer::from(choice).decisions(&all);
        assert_eq!(decided(Choice::Replace).unwrap(), [Replace, Replace, Replace, KeepBoth, KeepBoth]);
        assert_eq!(decided(Choice::ReplaceOlder).unwrap(), [Replace, Skip, Skip, KeepBoth, KeepBoth]);
        assert_eq!(decided(Choice::KeepBoth).unwrap(), [KeepBoth; 5]);
        assert_eq!(decided(Choice::Skip).unwrap(), [Skip; 5]);
        assert!(decided(Choice::Cancel).is_none());
        assert_eq!(all.each_ref().map(Conflict::suggestion), [Replace, KeepBoth, KeepBoth, KeepBoth, KeepBoth]);
        let each = Answer::Each(vec![Skip, Replace, Replace, Replace]).decisions(&all).unwrap();
        assert_eq!(each, [Skip, Replace, Replace, KeepBoth, KeepBoth], "without an answer nothing is lost");
    }

    #[test]
    fn folders_take_their_files_along() {
        let folder = |to: &str| Conflict { to: to.into(), ..conflict(0, 0, true, false) };
        let detours = Detours::new(&[folder("/none/a"), folder("/none/b"), conflict(0, 0, false, true)], &[Decision::KeepBoth, Decision::Skip, Decision::Skip]);
        let target = |to: &str| detours.target(to.into());
        assert_eq!(target("/none/a").unwrap().to_str(), Some("/none/a (1)"));
        assert_eq!(target("/none/a/in/x").unwrap().to_str(), Some("/none/a (1)/in/x"));
        assert_eq!(target("/none/b/x"), None);
        assert_eq!(target("/none/ab").unwrap().to_str(), Some("/none/ab"));
        assert_eq!(target("/b/x").unwrap().to_str(), Some("/b/x"), "files are decided about one by one");
    }
}
