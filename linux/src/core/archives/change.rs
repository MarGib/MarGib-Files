//! Changes inside a ZIP. A new archive is written beside the old one: what stays is copied as it is, still packed. The old one
//! is not touched before the new one is complete and was read back.

use super::pack::{self, Format, Item, Options};
use super::zip::{Part, Writer, Zip};
use super::{Archive, Entry, damaged, list};
use crate::conflicts::{Conflict, Decision};
use crate::names::numbered;
use crate::text::{t, tf};
use crate::transfer::Ask;
use crate::{Cancel, Error, Result, files, place};
use gtk::glib;
use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::fs::File;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

/// Everything that one action changes. Paths are those of the entries, without a slash at the end.
#[derive(Default)]
pub struct Plan {
    /// With everything below
    pub remove: Vec<String>,
    /// From, to
    pub rename: Vec<(String, String)>,
    /// New ones
    pub folders: Vec<String>,
    pub(super) add: Vec<Item>,
}

/// Why an archive can only be read, or nothing. Only the end of the file is read.
pub(super) fn refusal(archive: &Archive) -> Option<&'static str> {
    let [path] = &archive.parts[..] else { return Some(ONLY_READ) };
    if archive.format != "zip" || archive.missing.is_some() || !crate::disks::is_near(path) {
        return Some(ONLY_READ);
    }
    let look = || {
        let file = File::open(path)?;
        let zip = Zip::read(&file)?;
        Ok::<_, Error>((zip.is_signed(&file)?, zip.parts.len()))
    };
    match look() {
        // The numbers of the entries have to be the same on both sides
        Ok((is_signed, count)) if archive.entries.iter().filter_map(|e| e.number).all(|n| (n as usize) < count) => {
            is_signed.then_some("This archive is digitally signed. A change would break the signature.")
        }
        _ => Some(ONLY_READ),
    }
}

pub(super) const ONLY_READ: &str = "This archive can only be read. Unpack it to a folder to change its files.";

/// The path without `from` and its slash, when it is `from` or lies in it.
fn below<'a>(path: &'a str, from: &str) -> Option<&'a str> {
    path.strip_prefix(from).filter(|rest| rest.is_empty() || rest.starts_with('/'))
}

/// Whether a name is the one that was read. Those in old alphabets are only counted.
fn is_same(part: &Part, name: &str) -> bool {
    let plain = |name: &str| super::plain_path(&name.replace('\\', "/"));
    std::str::from_utf8(&part.name).map_or(true, |own| own == name || plain(own) == plain(name))
}

/// What becomes of each entry, by its number.
struct Fate<'a> {
    entries: HashMap<usize, &'a Entry>,
    names: HashMap<usize, String>,
    gone: HashSet<usize>,
    /// New ones, and those to be made again because everything in them has gone
    folders: Vec<String>,
    /// Folders that will have an entry of their own
    known: HashSet<String>,
}

fn exists(name: &str) -> Error {
    Error::Text(tf("“{0}” already exists.", &[&name]))
}

/// The folders above a path, the nearest one last.
fn above(path: &str) -> impl Iterator<Item = &str> {
    path.match_indices('/').map(|(at, _)| &path[..at])
}

fn decide<'a>(archive: &'a Archive, plan: &Plan) -> Result<Fate<'a>> {
    let is_removed = |path: &str| plan.remove.iter().any(|r| below(path, r).is_some());
    let new_name = |path: &str| plan.rename.iter().find_map(|(from, to)| Some(format!("{to}{}", below(path, from)?)));
    let mut fate = Fate { entries: HashMap::new(), names: HashMap::new(), gone: HashSet::new(), folders: Vec::new(), known: HashSet::new() };
    // What will be there, and whether it is a folder
    let mut there: HashMap<String, bool> = HashMap::new();
    let mut emptied: Vec<&str> = Vec::new();
    let mut found: HashSet<&str> = HashSet::new();
    for entry in &archive.entries {
        let path = entry.path.as_str();
        found.insert(path);
        let (is_gone, new) = (is_removed(path), new_name(path));
        if is_gone || new.is_some() {
            emptied.extend(path.rsplit_once('/').map(|(folder, _)| folder).filter(|f| !is_removed(f) && new_name(f).is_none()));
        }
        if let Some(number) = entry.number.map(|n| n as usize) {
            fate.entries.insert(number, entry);
            if is_gone {
                fate.gone.insert(number);
            } else if let Some(name) = &new {
                fate.names.insert(number, name.clone());
            }
        }
        // A folder that is known only from its files goes away with them
        if !is_gone && entry.number.is_some() {
            there.insert(new.unwrap_or_else(|| path.into()), entry.is_folder());
        }
    }
    let missing = |path: &&str| !found.contains(path);
    if plan.remove.iter().chain(plan.rename.iter().map(|r| &r.0)).map(String::as_str).any(|p| missing(&p)) {
        return Err(rustix::io::Errno::NOENT.into());
    }
    for (from, to) in &plan.rename {
        if found.contains(to.as_str()) && !is_removed(to) && new_name(to).is_none() || from != to && below(to, from).is_some() {
            return Err(exists(to));
        }
    }
    // Folders that others stand in
    let mut folders: HashSet<String> = there.keys().flat_map(|path| above(path)).map(str::to_string).collect();
    emptied.sort_unstable();
    emptied.dedup();
    fate.folders = emptied.into_iter().filter(|f| !folders.contains(*f) && !there.contains_key(*f)).map(str::to_string).collect();
    for folder in &plan.folders {
        if there.contains_key(folder) || folders.contains(folder) {
            return Err(exists(folder));
        }
        fate.folders.push(folder.clone());
    }
    folders.extend(fate.folders.iter().cloned());
    // A file cannot take the place of a folder, nor stand in the way of one
    let mut replaced: HashSet<&str> = HashSet::new();
    for item in &plan.add {
        let Some(name) = item.name.to_str() else { continue };
        let is_folder = there.get(name).copied().or(folders.contains(name).then_some(true));
        if is_folder.is_some_and(|is| is != item.is_folder()) {
            return Err(exists(name));
        }
        if let Some(file) = above(name).find(|up| there.get(*up) == Some(&false)) {
            return Err(exists(file));
        }
        if !item.is_folder() {
            replaced.insert(name);
        }
    }
    for (number, entry) in &fate.entries {
        if replaced.contains(fate.names.get(number).map_or(entry.path.as_str(), String::as_str)) {
            fate.gone.insert(*number);
        }
    }
    fate.known = there.into_iter().filter(|(_, is_folder)| *is_folder).map(|t| t.0).chain(fate.folders.iter().cloned()).collect();
    Ok(fate)
}

/// Asks about new files whose names are taken, and gives them the names they get.
pub(super) fn settle(archive: &Archive, top: &Path, add: &mut Vec<Item>, ask: &Ask) -> Result<()> {
    let mut there: HashMap<&str, &Entry> = archive.entries.iter().map(|e| (e.path.as_str(), e)).collect();
    let size = |is_folder, size| if is_folder { 0 } else { size };
    let conflict = |item: &Item| {
        let old = there.get(item.name.to_str()?).filter(|old| !(old.is_folder() && item.is_folder()))?;
        Some(Conflict {
            from: item.path.clone(),
            to: top.join(&item.name),
            from_size: size(item.is_folder(), item.info.len() as i64),
            to_size: size(old.is_folder(), old.size.unwrap_or(0) as i64),
            from_time: item.info.mtime(),
            to_time: old.time.unwrap_or(0),
            from_folder: item.is_folder(),
            to_folder: old.is_folder(),
        })
    };
    let list: Vec<Conflict> = add.iter().filter_map(conflict).collect();
    if list.is_empty() {
        return Ok(());
    }
    let decisions = ask(list.clone()).decisions(&list).ok_or(Error::Cancelled)?;
    let mut taken: HashSet<OsString> = there.drain().map(|(path, _)| path.into()).chain(add.iter().map(|i| i.name.clone())).collect();
    // A folder takes along everything in it
    for (conflict, decision) in list.iter().zip(decisions).filter(|(_, d)| *d != Decision::Replace) {
        let Ok(old) = conflict.to.strip_prefix(top) else { continue };
        let new = numbered(old).find(|name| !taken.contains(name.as_os_str())).filter(|_| decision == Decision::KeepBoth);
        taken.extend(new.clone().map(PathBuf::into_os_string));
        add.retain_mut(|item| {
            let Ok(rest) = Path::new(&item.name).strip_prefix(old) else { return true };
            let Some(new) = &new else { return false };
            item.name = if rest.as_os_str().is_empty() { new.into() } else { new.join(rest).into() };
            true
        });
    }
    Ok(())
}

/// Date and time as MS-DOS kept them: from 1980, in local time, every second second.
fn dos_time() -> (u16, u16) {
    let Ok(now) = glib::DateTime::now_local() else { return (0, 33) };
    let (year, month, day, hour, minute, second) = (now.year().clamp(1980, 2107), now.month(), now.day_of_month(), now.hour(), now.minute(), now.second());
    ((hour << 11 | minute << 5 | second / 2) as u16, ((year - 1980) << 9 | month << 5 | day) as u16)
}

/// New files are packed into a small archive of their own first. Whatever goes wrong with them is known before the
/// large one is written.
fn pack_new(plan: &mut Plan, password: Option<String>, cancel: &Cancel) -> Result<(Option<File>, Vec<String>)> {
    static COUNT: AtomicU32 = AtomicU32::new(0);
    let mut skipped = Vec::new();
    if plan.add.is_empty() {
        return Ok((None, skipped));
    }
    let path = place::cache_folder("packed")?.join(format!("{}-new-{}", std::process::id(), COUNT.fetch_add(1, Relaxed)));
    let mut file = File::options().read(true).write(true).create(true).truncate(true).open(&path)?;
    let options = Options { format: Format::Zip, password, ..Default::default() };
    let made = pack::make(&mut plan.add, &mut skipped, &mut file, &path, &options, cancel);
    // The open file is enough
    let _ = std::fs::remove_file(&path);
    made.map(|()| (Some(file), skipped))
}

/// Writes the changed archive in the place of the old one, which stays open. What cannot be read is taken out of the plan;
/// the reasons are given back.
pub(super) fn change(archive: &Archive, target: &Path, old: &File, plan: &mut Plan, password: Option<String>, cancel: &Cancel) -> Result<Vec<String>> {
    if plan.folders.iter().chain(plan.rename.iter().map(|r| &r.1)).any(|name| name.len() > 60_000) {
        return Err(rustix::io::Errno::NAMETOOLONG.into());
    }
    let (new, skipped) = pack_new(plan, password, cancel)?;
    let fate = decide(archive, plan)?;
    let zip = Zip::read(old)?;
    if fate.entries.iter().any(|(n, entry)| zip.parts.get(*n).is_none_or(|part| !is_same(part, &entry.path))) {
        return Err(damaged());
    }
    let size = old.metadata()?.len() + new.as_ref().and_then(|f| f.metadata().ok()).map_or(0, |m| m.len());
    if let Some(space) = target.parent().and_then(crate::disks::space)
        && size as i64 > space.free
    {
        return Err(Error::Text(tf(
            "The whole archive is written anew, and that needs {0} on this disk. Free: {1}",
            &[&crate::names::size_text(size as i64), &crate::names::size_text(space.free)],
        )));
    }
    let time = dos_time();
    let write = |to: &mut File, path: &Path| {
        cancel.restart(size);
        let mut writer = Writer::new(to, cancel);
        let comment = writer.copy(old, zip, |n, part| match fate.names.get(&n) {
            _ if fate.gone.contains(&n) => None,
            Some(name) => Some(Some(if part.is_folder() { format!("{name}/") } else { name.clone() })),
            None => Some(None),
        })?;
        for folder in &fate.folders {
            writer.folder(&format!("{folder}/"), time, 0o755)?;
        }
        if let Some(new) = &new {
            let is_known = |part: &Part| std::str::from_utf8(&part.name).is_ok_and(|n| n.strip_suffix('/').is_some_and(|n| fate.known.contains(n)));
            writer.copy(new, Zip::read(new)?, |_, part| (!is_known(part)).then_some(None))?;
        }
        writer.finish(&comment)?;
        // The other program has to find the same in it
        let made = Zip::read(to)?.parts;
        let is_found = |h: &super::Header| made.get(h.number as usize).is_some_and(|p| is_same(p, &String::from_utf8_lossy(&h.name)));
        match list(&[path.to_path_buf()], None, cancel) {
            Ok((headers, _)) if headers.len() == made.len() && headers.iter().all(is_found) => Ok(()),
            Err(super::Failure::Other(Error::Cancelled)) => Err(Error::Cancelled),
            _ => Err(Error::Text(t("The new archive could not be read back, so it was not kept.").into())),
        }
    };
    files::replace_open(target, old, write)?;
    Ok(skipped)
}
