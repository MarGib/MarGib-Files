//! Copying with new names, and only some of the files.

use crate::disks::mount_of;
use crate::folder::{entries, open_dir};
use crate::names::{exists, folded, name_problem, split_name};
use crate::patterns::Patterns;
use crate::text::{t, tf};
use crate::{Cancel, Result};
use std::collections::HashSet;
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// The names that a template makes: `[C]` is the number of the file and `[N]` its old name. One file gets the
/// template as its whole name, more files keep their endings. Nothing when more files would get the same name.
pub fn new_names(template: &str, files: &[(&str, bool)]) -> Option<Vec<String>> {
    if template.trim().is_empty() {
        return Some(files.iter().map(|f| f.0.to_string()).collect());
    }
    let is_one = files.len() == 1;
    if !is_one && !template.contains("[C]") && !template.contains("[N]") {
        return None;
    }
    let digits = files.len().to_string().len().max(2);
    let one = |(n, (old, is_folder)): (usize, &(&str, bool))| {
        let (stem, ending) = if *is_folder { (*old, "") } else { split_name(old) };
        let ending = if is_one { "" } else { ending };
        // The same ending at the end of the template does not come twice
        let at = template.len().saturating_sub(ending.len());
        let short = template.get(at..).filter(|e| !e.is_empty() && folded(e) == folded(ending)).map_or(template, |_| &template[..at]);
        let mut name = String::new();
        let mut rest = short;
        // Step by step, so that marks in old names stay as they are
        while let Some(mark) = rest.find("[C]").into_iter().chain(rest.find("[N]")).min() {
            name.push_str(&rest[..mark]);
            if rest[mark..].starts_with("[C]") {
                name.push_str(&format!("{:0digits$}", n + 1));
            } else {
                name.push_str(stem);
            }
            rest = &rest[mark + 3..];
        }
        name + rest + ending
    };
    Some(files.iter().enumerate().map(one).collect())
}

/// Whether the disk takes only names that Windows allows, and does not tell capital letters. Asks only the kernel.
pub fn is_strict(folder: &Path) -> bool {
    mount_of(folder).is_some_and(|m| matches!(m.kind.as_str(), "vfat" | "msdos" | "exfat" | "ntfs" | "ntfs3" | "fuseblk"))
}

/// What is wrong with the new names, if anything.
pub fn problem(names: &[String], is_strict: bool) -> Option<String> {
    let mut taken = HashSet::new();
    for name in names {
        if let Some(problem) = name_problem(name) {
            return Some(problem.to_string());
        }
        if is_strict && (name.contains(|c: char| c < ' ' || r#"<>:"\|?*"#.contains(c)) || name.ends_with([' ', '.'])) {
            return Some(format!("{} {name}", t("Invalid name.")));
        }
        if !taken.insert(if is_strict { folded(name) } else { name.clone() }) {
            return Some(tf("Two files would be named {0}.", &[name]));
        }
    }
    None
}

/// Folders that have to be made for the target, the upper ones first. Asks the disk.
pub fn missing_folders(target: &Path) -> Vec<PathBuf> {
    let mut missing: Vec<_> = target.ancestors().take_while(|p| !exists(p)).map(Path::to_path_buf).collect();
    missing.reverse();
    missing
}

/// How many files there are and their size, with everything in folders. Reads the disk.
pub fn measure(paths: &[PathBuf], only: &Patterns, cancel: &Cancel) -> Result<(usize, i64)> {
    let (mut files, mut bytes) = (0, 0);
    let mut left = paths.to_vec();
    while let Some(path) = left.pop() {
        cancel.check()?;
        let Ok(info) = path.symlink_metadata() else { continue };
        if info.is_dir() {
            // What cannot be read is told when it is copied
            let Ok(mut dir) = open_dir(&path) else { continue };
            left.extend(entries(&mut dir).flatten().map(|(name, _)| path.join(OsStr::from_bytes(name.to_bytes()))));
        } else if takes(only, &path, &info) {
            files += 1;
            bytes += if info.is_file() { info.len() as i64 } else { 0 };
        }
    }
    Ok((files, bytes))
}

/// Whether a file is among those that are wanted; without patterns everything is.
pub fn takes(only: &Patterns, path: &Path, info: &std::fs::Metadata) -> bool {
    only.is_empty() || only.matches(&path.file_name().unwrap_or_default().to_string_lossy(), Some(info.len() as i64), Some(info.mtime()))
}

/// Which entries of a list are needed when only some files are copied: those files and the folders around them.
/// Folders stand in front of what is in them.
pub fn needed(list: &[(&Path, bool)]) -> Vec<bool> {
    let mut folders = HashSet::new();
    let mut needed: Vec<bool> = list
        .iter()
        .rev()
        .map(|(path, is_file)| {
            let is_needed = *is_file || folders.contains(path);
            if is_needed && let Some(folder) = path.parent() {
                folders.insert(folder);
            }
            is_needed
        })
        .collect();
    needed.reverse();
    needed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_that_do_not_work() {
        let wrong = |names: &[&str], strict| problem(&names.iter().map(|n| n.to_string()).collect::<Vec<_>>(), strict).is_some();
        assert!(!wrong(&["a", "A", "x:y?", "b."], false));
        assert!(wrong(&["a", "a"], false) && wrong(&["a/b"], false) && wrong(&[".."], false));
        assert!(wrong(&["ą", "Ą"], true) && wrong(&["x:y"], true) && wrong(&["b."], true) && !wrong(&["ą", "b.c"], true));
    }

    #[test]
    fn folders_around_files() {
        let list = [("/a", false), ("/b", false), ("/a/in", false), ("/a/no", false), ("/a/in/x.jpg", true)].map(|(p, f)| (Path::new(p), f));
        assert_eq!(needed(&list), [true, false, true, false, true]);
    }

    #[test]
    fn folders_have_no_endings() {
        assert_eq!(new_names("[N]!", &[("v1.2", true), ("v1.2", false)]).unwrap(), ["v1.2!", "v1!.2"]);
        assert_eq!(new_names("ż[C]", &[("a.jpg", false), ("ż", false)]).unwrap(), ["ż01.jpg", "ż02"]);
    }
}
