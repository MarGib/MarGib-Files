//! Files out of a place, written to a disk. What the place says about names and links is not trusted: nothing is
//! written outside of the target, nothing goes through a link, and nothing that is there is lost.

use super::{Finder, Run};
use crate::conflicts::Decision;
use crate::disks::{is_near, space};
use crate::files::{part_path, rename_new};
use crate::folder::{Folder, with_path};
use crate::history::Step;
use crate::names::exists;
use crate::place::Place;
use crate::text::t;
use crate::{Error, Result, fail};
use rustix::fs::{AtFlags, CWD, Mode, OFlags, ResolveFlags, Timespec, Timestamps, UTIME_OMIT};
use rustix::io::Errno;
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, SystemTime};

const CHUNK: usize = 1 << 20;
/// No system takes longer paths
const LONGEST_LINK: u64 = 4096;

/// What stays free on the disk when a file may be of any size, and how often that is looked at
const RESERVE: i64 = 1 << 30;
const LOOK_EVERY: i64 = 64 << 20;

struct Wanted {
    /// From the target
    to: PathBuf,
    /// Below 0 when the place does not know it
    size: i64,
    modified: i64,
    is_program: bool,
    is_link: bool,
    decision: Option<Decision>,
}

/// The folder in which the last file was written, because the next one often goes there too.
struct Open {
    root: OwnedFd,
    last: Option<(PathBuf, OwnedFd)>,
}

/// A path that stays in the folder it begins in.
fn is_inside(path: &Path) -> bool {
    path.components().next().is_some() && path.components().all(|c| matches!(c, Component::Normal(_)))
}

/// Whether a link leads to something in the same target. `..` is taken only at its beginning: after another name, which
/// may be a link itself, nobody knows where it leads.
fn stays_inside(link: &Path, target: &Path) -> bool {
    let depth = link.components().count() - 1;
    let up = target.components().take_while(|c| *c == Component::ParentDir).count();
    up <= depth && target.components().skip(up).all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
}

/// A name in an opened folder, wherever its path leads meanwhile.
fn name_in(folder: &OwnedFd, name: &Path) -> PathBuf {
    Path::new("/proc/self/fd").join(folder.as_raw_fd().to_string()).join(name)
}

fn open(folder: impl AsFd, path: &Path) -> rustix::io::Result<OwnedFd> {
    let path = if path.as_os_str().is_empty() { Path::new(".") } else { path };
    let how = OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC;
    rustix::fs::openat2(folder, path, how, Mode::empty(), ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_MAGICLINKS)
}

impl Run<'_> {
    /// Everything in the place that was asked for.
    pub(super) fn bring(&mut self, place: &dyn Place) -> Result<()> {
        let job = self.job;
        let paths: Vec<PathBuf> = job.sources.iter().map(|s| s.from.clone()).collect();
        let targets: HashMap<&Path, &Path> = job.sources.iter().map(|s| (s.from.as_path(), s.to.as_path())).collect();
        let list = place.everything(&paths, &job.cancel)?;

        let mut wanted: HashMap<u32, Wanted> = HashMap::new();
        let mut folders = Vec::new();
        for (n, item) in list.items.iter().enumerate().filter(|(_, i)| !i.is_parent) {
            let from = list.path_of(item);
            let to = from.ancestors().find_map(|a| Some(targets.get(a)?.join(from.strip_prefix(a).ok()?)));
            // Joining an empty rest adds a slash, which the components do not have
            let to = to.and_then(|to| Some(to.strip_prefix(&job.target).ok()?.components().collect::<PathBuf>()));
            let Some(to) = to.filter(|to| is_inside(to) && is_inside(from.strip_prefix(place.key()).unwrap_or(&from))) else {
                self.errors.push(with_path(&from, Error::Text(t("Its name leads out of the folder, so it was not copied.").into())));
                continue;
            };
            if item.is_folder {
                folders.push((from, to, item.modified));
                continue;
            }
            let is_program = item.mode & 0o111 != 0 && !item.is_link;
            if !job.only.is_empty() && !job.only.matches(&list.name(item), (item.size() >= 0).then(|| item.size()), Some(item.modified)) {
                continue;
            }
            wanted.insert(n as u32, Wanted { to, size: item.size(), modified: item.modified, is_program, is_link: item.is_link, decision: None });
        }
        self.total = wanted.values().map(|w| w.size.max(0)).fold(0, i64::saturating_add);
        self.files = wanted.len();
        self.check_room(self.total)?;
        if !job.only.is_empty() {
            let needed: HashSet<&Path> = wanted.values().flat_map(|w| w.to.ancestors().skip(1)).collect();
            folders.retain(|(_, to, _)| needed.contains(to.as_path()));
        }
        self.ask_about(&list, &mut wanted, &mut folders)?;
        self.started = std::time::Instant::now();
        self.make_target()?;
        let mut open = Open { root: rustix::fs::openat(CWD, &job.target, OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty())?, last: None };

        for (from, to, _) in &folders {
            job.cancel.check()?;
            if let Err(e) = self.enter(&mut open, to) {
                self.errors.push(with_path(from, e));
            }
        }
        // In the order of the place, and links at the end: nothing is written through them
        let mut links = Vec::new();
        let mut order: Vec<u32> = wanted.keys().copied().collect();
        order.sort_unstable();
        let result = place.contents(&list, &order, &job.cancel, &mut |n, from| {
            let Some(file) = wanted.remove(&n) else { return Ok(()) };
            let path = list.path_of(&list.items[n as usize]);
            if file.is_link {
                let mut target = Vec::new();
                match from.take(LONGEST_LINK).read_to_end(&mut target) {
                    Ok(_) => links.push((path, file, PathBuf::from(std::ffi::OsString::from_vec(target)))),
                    Err(e) => self.errors.push(with_path(&path, e.into())),
                }
                return Ok(());
            }
            self.go_on()?;
            let before = self.done;
            let result = self.enter(&mut open, file.to.parent().unwrap_or(Path::new("")));
            let result =
                result.and_then(|folder| self.land(None, &job.target.join(&file.to), file.decision, |run, to, replace| run.write(folder, to, replace, &file, from, &path)));
            self.end_one(&path, before, file.size.max(0), result.map(|to| to.map(|to| Step::Made { to, bin: None })))
        });
        match result {
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            Err(e) => self.errors.push(e.to_string()),
            Ok(()) => {}
        }
        for (path, file, target) in links {
            let before = self.done;
            let result = if stays_inside(&file.to, &target) {
                self.enter(&mut open, file.to.parent().unwrap_or(Path::new(""))).and_then(|folder| {
                    self.land(None, &job.target.join(&file.to), file.decision, |_, to, replace| {
                        let part = name_in(folder, Path::new(part_path(to).file_name().unwrap_or_default()));
                        std::os::unix::fs::symlink(&target, &part)?;
                        settle(&part, &name_in(folder, Path::new(to.file_name().unwrap_or_default())), replace)
                    })
                })
            } else {
                fail("The link leads out of the folder, so it was not copied.")
            };
            self.end_one(&path, before, file.size.max(0), result.map(|to| to.map(|to| Step::Made { to, bin: None })))?;
        }
        // Folders get their dates when nothing more is put into them
        let made: HashSet<&Path> = self.undo.iter().filter_map(|step| if let Step::CreatedFolder(path) = step { Some(path.as_path()) } else { None }).collect();
        for (_, to, modified) in folders.iter().filter(|f| f.2 > 0 && made.contains(job.target.join(&f.1).as_path())) {
            if let Ok(folder) = self::open(&open.root, to) {
                let times = Timestamps { last_access: Timespec { tv_sec: 0, tv_nsec: UTIME_OMIT }, last_modification: Timespec { tv_sec: *modified, tv_nsec: 0 } };
                let _ = rustix::fs::utimensat(CWD, name_in(&folder, Path::new("")), &times, AtFlags::empty());
            }
        }
        Ok(())
    }

    fn end_one(&mut self, path: &Path, before: i64, size: i64, result: Result<Option<Step>>) -> Result<()> {
        match result {
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            Err(e) => {
                self.errors.push(with_path(path, e));
                self.lost += size;
            }
            Ok(step) => {
                self.undo.extend(step);
                self.files_done += 1;
            }
        }
        self.done = before + size;
        self.report(path, false);
        Ok(())
    }

    fn ask_about(&mut self, list: &Folder, wanted: &mut HashMap<u32, Wanted>, folders: &mut Vec<(PathBuf, PathBuf, i64)>) -> Result<()> {
        let target = &self.job.target;
        let mut finder = Finder::default();
        let mut found: Vec<_> = folders.iter().filter_map(|(from, to, modified)| Some((None, finder.meet(|| from.clone(), &target.join(to), true, 0, *modified)?))).collect();
        let mut order: Vec<_> = wanted.iter().collect();
        order.sort_unstable_by_key(|(n, _)| **n);
        found.extend(order.into_iter().filter_map(|(n, file)| {
            let from = || list.path_of(&list.items[*n as usize]);
            Some((Some(*n), finder.meet(from, &target.join(&file.to), false, file.size, file.modified)?))
        }));
        found.sort_by(|a, b| a.1.to.cmp(&b.1.to));
        let (numbers, conflicts): (Vec<_>, Vec<_>) = found.into_iter().unzip();
        let (decisions, detours) = self.choose(conflicts)?;
        for (n, decision) in numbers.into_iter().zip(decisions) {
            if let Some(file) = n.and_then(|n| wanted.get_mut(&n)) {
                file.decision = Some(decision);
            }
        }
        if let Some(detours) = detours {
            let turn = |to: &mut PathBuf| {
                let new = detours.target(target.join(&to)).and_then(|new| Some(new.strip_prefix(target).ok()?.to_path_buf()));
                new.map(|new| *to = new).is_some()
            };
            wanted.retain(|_, file| turn(&mut file.to));
            folders.retain_mut(|(_, to, _)| turn(to));
        }
        Ok(())
    }

    /// Opens a folder of the target and makes it when it is not there. A link in its place is not followed.
    fn enter<'o>(&mut self, open_now: &'o mut Open, path: &Path) -> Result<&'o OwnedFd> {
        if open_now.last.as_ref().is_none_or(|(last, _)| last != path) {
            let folder = match open(&open_now.root, path) {
                Err(Errno::NOENT) => {
                    let mut made = PathBuf::new();
                    let mut above = open(&open_now.root, &made)?;
                    for name in path.components() {
                        made.push(name);
                        above = match open(&open_now.root, &made) {
                            Err(Errno::NOENT) => {
                                rustix::fs::mkdirat(&above, Path::new(&name), Mode::from_raw_mode(0o777))?;
                                self.undo.push(Step::CreatedFolder(self.job.target.join(&made)));
                                open(&open_now.root, &made)?
                            }
                            other => other?,
                        };
                    }
                    above
                }
                Err(Errno::LOOP) => return fail("There is a link in place of a folder, and nothing is written through it."),
                other => other?,
            };
            open_now.last = Some((path.to_path_buf(), folder));
        }
        Ok(open_now.last.as_ref().map(|(_, folder)| folder).unwrap_or(&open_now.root))
    }

    fn write(&mut self, folder: &OwnedFd, to: &Path, replace: bool, file: &Wanted, from: &mut dyn Read, path: &Path) -> Result<()> {
        let part = name_in(folder, Path::new(part_path(to).file_name().unwrap_or_default()));
        let _ = std::fs::remove_file(&part);
        // The system takes away what the user does not give to others
        let mode = if file.is_program { 0o777 } else { 0o666 };
        let mut out = File::options().write(true).create_new(true).mode(mode).open(&part)?;
        let mut copy = || {
            let (start, mut size) = (self.done, 0);
            let mut buffer = vec![0; if file.size < 0 { CHUNK } else { CHUNK.min(file.size as usize + 1) }];
            loop {
                let count = match from.read(&mut buffer) {
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {
                        self.job.cancel.check()?;
                        continue;
                    }
                    count => count?,
                };
                size += count as i64;
                if count == 0 || file.size >= 0 && size > file.size {
                    break;
                }
                out.write_all(&buffer[..count])?;
                // Nobody has said how much will come, and it may never end
                if file.size < 0 && size / LOOK_EVERY > (size - count as i64) / LOOK_EVERY && space(to).is_some_and(|s| s.free < RESERVE) {
                    return Err(Errno::NOSPC.into());
                }
                self.progress(path, start + size)?;
            }
            if file.size >= 0 && size != file.size {
                return fail("The copy has a different size than the original.");
            }
            if file.modified > 0 {
                out.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(file.modified as u64))?;
            }
            // Servers report a full disk only when everything has to be there
            if !is_near(to) {
                out.sync_all()?;
            }
            settle(&part, &name_in(folder, Path::new(to.file_name().unwrap_or_default())), replace)
        };
        copy().inspect_err(|_| drop(std::fs::remove_file(&part)))
    }
}

/// A finished file gets its name.
fn settle(part: &Path, to: &Path, replace: bool) -> Result<()> {
    if replace {
        return Ok(std::fs::rename(part, to)?);
    }
    match rename_new(part, to) {
        Err(Errno::EXIST) if exists(to) => fail("A file with this name has appeared in the meantime."),
        result => Ok(result?),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_leads_out() {
        let link = |at: &str, to: &str| stays_inside(Path::new(at), Path::new(to));
        assert!(link("a", "b") && link("x/a", "../b") && link("x/a", "./y/z") && link("x/y/a", "../../b"));
        assert!(!link("a", "../b") && !link("a", "/etc/passwd") && !link("x/a", "y/../../b") && !link("x/a", "../../b"));
        let inside = |p: &str| is_inside(Path::new(p));
        assert!(inside("a/b") && inside(r"..\x") && !inside("../a") && !inside("a/../b") && !inside("/a") && !inside(""));
    }
}
