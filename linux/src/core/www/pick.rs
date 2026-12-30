//! Files that the user has chosen by hand in a panel, and what both sides know about them.

use super::compare::{Row, is_changed, judge};
use super::record::{Here, There, key};
use super::server::{Entry, Kind, Problem, Remote, Result};
use super::site::{Books, Website};
use super::skip::{Skip, holds_secrets, is_own};
use crate::Cancel;
use std::collections::HashMap;
use std::path::{Path, PathBuf};

#[derive(Default)]
pub struct Found {
    pub files: Vec<(PathBuf, Entry)>,
    /// The ones above come first
    pub folders: Vec<PathBuf>,
    /// Links and other things that are no files
    pub others: Vec<PathBuf>,
    /// Folders that could not be read
    pub closed: Vec<PathBuf>,
}

/// Everything in the chosen files and folders of the server. Rules apply only below what was chosen.
pub fn found_there(site: &Website, server: &dyn Remote, chosen: &[PathBuf], skip: Option<&Skip>, cancel: &Cancel) -> Result<Found> {
    let mut found = Found::default();
    for top in chosen {
        let whole = site.there.join(top);
        let Some(entry) = server.look(&whole, cancel)? else { continue };
        match entry.kind {
            Kind::File => found.files.push((top.clone(), entry)),
            Kind::Folder => {
                found.folders.push(top.clone());
                let closed = server.walk(&whole, cancel, &mut |path, entry| {
                    let path = top.join(path);
                    if is_own(&path) || skip.is_some_and(|s| s.has(&path)) {
                        return false;
                    }
                    match entry.kind {
                        Kind::File => found.files.push((path, entry.clone())),
                        Kind::Folder => found.folders.push(path),
                        _ => found.others.push(path),
                    }
                    true
                })?;
                found.closed.extend(closed.iter().map(|p| top.join(p)));
            }
            _ => found.others.push(top.clone()),
        }
    }
    Ok(found)
}

/// The same on this computer. Links to files count as files, and nothing goes through a link to a folder.
pub fn found_here(top: &Path, chosen: &[PathBuf], skip: Option<&Skip>, cancel: &Cancel) -> crate::Result<Vec<(PathBuf, Here)>> {
    let mut files = Vec::new();
    let mut waiting: Vec<PathBuf> = chosen.iter().rev().cloned().collect();
    while let Some(path) = waiting.pop() {
        cancel.check()?;
        let whole = top.join(&path);
        let about = whole.metadata()?;
        if about.is_file() {
            files.push((path, Here::of(&about)));
        } else if about.is_dir() && (chosen.contains(&path) || !whole.is_symlink()) {
            for entry in std::fs::read_dir(&whole)? {
                let inside = path.join(entry?.file_name());
                // A link that leads nowhere is no file of the website
                if !is_own(&inside) && !skip.is_some_and(|s| s.has(&inside)) && top.join(&inside).exists() {
                    waiting.push(inside);
                }
            }
        }
    }
    Ok(files)
}

/// Where a file of the server is on this computer, when its name is written there with other letters.
fn name_here(there: &Path, top: &Path) -> Option<PathBuf> {
    let name = key(there);
    let folder = there.parent().unwrap_or(Path::new(""));
    if top.join(there).exists() {
        return Some(there.into());
    }
    let list = std::fs::read_dir(top.join(folder)).ok()?;
    list.flatten().map(|e| folder.join(e.file_name())).find(|p| key(p) == name)
}

/// Rows for the chosen files of one side, as if the whole website had been compared.
pub fn rows(site: &Website, books: &Books, server: &dyn Remote, chosen: &[PathBuf], is_there: bool, cancel: &Cancel) -> Result<Vec<Row>> {
    let mut pairs: Vec<(PathBuf, PathBuf, Option<Here>, Option<There>)> = Vec::new();
    if is_there {
        let found = found_there(site, server, chosen, Some(&site.skip), cancel)?;
        for (path, entry) in found.files {
            let here = name_here(&path, &site.here).unwrap_or_else(|| path.clone());
            let about = site.here.join(&here).metadata().ok().filter(|m| m.is_file()).map(|m| Here::of(&m));
            pairs.push((here, path, about, Some(There::of(&entry))));
        }
    } else {
        // One list for each folder is quicker than a question for each file
        let mut lists: HashMap<PathBuf, HashMap<PathBuf, Entry>> = HashMap::new();
        for (path, here) in found_here(&site.here, chosen, Some(&site.skip), cancel)? {
            let folder = path.parent().unwrap_or(Path::new("")).to_path_buf();
            if !lists.contains_key(&folder) {
                let whole = if folder.as_os_str().is_empty() { site.there.clone() } else { site.there.join(&folder) };
                let list = match server.list(&whole, cancel) {
                    Err(Problem::NotThere) => Vec::new(),
                    // Some servers have no other word for a folder that does not exist
                    Err(Problem::Server(_)) if server.look(&whole, cancel)?.is_none() => Vec::new(),
                    list => list?,
                };
                lists.insert(folder.clone(), list.into_iter().map(|e| (key(Path::new(&e.name)), e)).collect());
            }
            let name = key(Path::new(path.file_name().unwrap_or_default()));
            let entry = lists.get(&folder).and_then(|l| l.get(&name));
            if entry.is_some_and(|e| e.kind != Kind::File) {
                return Err(Problem::Server(path.display().to_string()));
            }
            let there_path = entry.map_or(path.clone(), |e| folder.join(&e.name));
            pairs.push((path, there_path, Some(here), entry.map(There::of)));
        }
    }
    let mut rows = Vec::new();
    for (here_path, there_path, here, there) in pairs {
        let path = key(&there_path);
        let sent = books.record().sent.get(&path).cloned();
        let is_changed = match (&sent, here) {
            (Some(sent), Some(here)) => is_changed(sent, here, &site.here.join(&here_path), cancel)?,
            _ => false,
        };
        let state = judge(sent.as_ref(), here, is_changed, there.as_ref());
        rows.push(Row { path, here_path, there_path, here, there, state });
    }
    Ok(rows)
}

/// Whether something among the chosen files usually holds passwords.
pub fn secrets(top: &Path, chosen: &[PathBuf], cancel: &Cancel) -> crate::Result<Vec<PathBuf>> {
    Ok(found_here(top, chosen, None, cancel)?.into_iter().map(|f| f.0).filter(|p| holds_secrets(p)).collect())
}

/// Sets the rights of what was chosen. Below a folder only folders get the right to be entered.
pub fn set_rights(site: &Website, server: &dyn Remote, chosen: &[PathBuf], mode: u32, inside: bool, cancel: &Cancel) -> Result<Vec<(PathBuf, Problem)>> {
    let mut failed = Vec::new();
    let mut set = |path: &Path, mode: u32| match server.set_mode(&site.there.join(path), mode, cancel) {
        Err(e @ (Problem::Cancelled | Problem::Lost(_))) => Err(e),
        Err(e) => {
            failed.push((path.to_path_buf(), e));
            Ok(())
        }
        Ok(()) => Ok(()),
    };
    if inside {
        let found = found_there(site, server, chosen, None, cancel)?;
        cancel.expect((found.files.len() + found.folders.len()) as u64);
        for (path, _) in &found.files {
            set(path, if chosen.contains(path) { mode } else { mode & !0o111 })?;
            cancel.advance(1);
        }
        // From below, so that a folder that gets closed does not close the way to the others
        for path in found.folders.iter().rev() {
            set(path, mode)?;
            cancel.advance(1);
        }
    } else {
        chosen.iter().try_for_each(|path| set(path, mode))?;
    }
    Ok(failed)
}
