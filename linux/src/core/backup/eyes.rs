//! Notices that something in the folders of a backup has changed. What it was, a look finds out later.

use crate::names::now;
use crate::www::skip::Skip;
use rustix::event::{PollFd, PollFlags, poll};
use rustix::fs::inotify::{self, CreateFlags, ReadFlags, Reader, WatchFlags};
use std::collections::HashMap;
use std::ffi::OsStr;
use std::io::PipeWriter;
use std::mem::MaybeUninit;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering::Relaxed};

/// Ends the watching when it is dropped.
pub struct Eyes {
    last: Arc<AtomicI64>,
    _end: PipeWriter,
}

impl Eyes {
    /// None where the system cannot do it. Then the copy of each day still finds everything.
    pub fn open(folders: Vec<PathBuf>, skip: Skip) -> Option<Eyes> {
        let watch = inotify::init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK).ok()?;
        let (end, own_end) = std::io::pipe().ok()?;
        let last = Arc::new(AtomicI64::new(0));
        let changed = last.clone();
        std::thread::Builder::new()
            .name("backups".into())
            .spawn(move || {
                let mut known = HashMap::new();
                folders.iter().for_each(|f| add(&watch, f.clone(), &skip, &mut known));
                let mut buffer = [MaybeUninit::uninit(); 1 << 13];
                loop {
                    let mut ends = [PollFd::new(&end, PollFlags::IN), PollFd::new(&watch, PollFlags::IN)];
                    let answer = poll(&mut ends, None);
                    if !ends[0].revents().is_empty() || answer.is_err_and(|e| e != rustix::io::Errno::INTR) {
                        return;
                    }
                    if read(&watch, &mut buffer, &skip, &mut known) {
                        changed.store(now(), Relaxed);
                    }
                }
            })
            .ok()?;
        Some(Eyes { last, _end: own_end })
    }

    /// When something has changed the last time, 0 for never.
    pub fn last_change(&self) -> i64 {
        self.last.load(Relaxed)
    }
}

fn add(watch: &OwnedFd, folder: PathBuf, skip: &Skip, known: &mut HashMap<i32, PathBuf>) {
    let flags = WatchFlags::CLOSE_WRITE | WatchFlags::CREATE | WatchFlags::DELETE | WatchFlags::MOVE | WatchFlags::ONLYDIR | WatchFlags::DONT_FOLLOW;
    let mut folders = vec![folder];
    while let Some(folder) = folders.pop() {
        let Ok(number) = inotify::add_watch(watch, &folder, flags) else { continue };
        for entry in std::fs::read_dir(&folder).into_iter().flatten().flatten() {
            if entry.file_type().is_ok_and(|k| k.is_dir()) && !skip.has(entry.file_name().as_ref()) {
                folders.push(entry.path());
            }
        }
        known.insert(number, folder);
    }
}

fn read(watch: &OwnedFd, buffer: &mut [MaybeUninit<u8>], skip: &Skip, known: &mut HashMap<i32, PathBuf>) -> bool {
    let mut reader = Reader::new(watch, buffer);
    let mut has_changed = false;
    while let Ok(event) = reader.next() {
        let flags = event.events();
        if flags.contains(ReadFlags::IGNORED) {
            known.remove(&event.wd());
            continue;
        }
        let name = event.file_name().map(|n| OsStr::from_bytes(n.to_bytes()).to_os_string());
        if name.as_ref().is_some_and(|n| skip.has(n.as_ref())) {
            continue;
        }
        has_changed = true;
        if flags.contains(ReadFlags::ISDIR)
            && flags.intersects(ReadFlags::CREATE | ReadFlags::MOVED_TO)
            && let (Some(name), Some(folder)) = (name, known.get(&event.wd()).cloned())
        {
            add(watch, folder.join(name), skip, known);
        }
    }
    has_changed
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn changes_are_noticed_also_in_new_folders() {
        let top = std::env::temp_dir().join(format!("margib-eyes-{}", std::process::id()));
        std::fs::create_dir_all(top.join("a")).unwrap();
        let eyes = Eyes::open(vec![top.clone()], Skip::new(["*.tmp"])).unwrap();
        let waits = |has_to: bool| {
            let start = Instant::now();
            while eyes.last_change() == 0 && start.elapsed() < Duration::from_millis(if has_to { 5000 } else { 200 }) {
                std::thread::sleep(Duration::from_millis(10));
            }
            eyes.last.swap(0, Relaxed) > 0
        };
        assert!(!waits(false));
        std::fs::write(top.join("a/x.tmp"), "x").unwrap();
        assert!(!waits(false));
        std::fs::write(top.join("a/x.txt"), "x").unwrap();
        assert!(waits(true));
        std::fs::create_dir(top.join("a/new")).unwrap();
        assert!(waits(true));
        std::thread::sleep(Duration::from_millis(100));
        eyes.last.store(0, Relaxed);
        std::fs::write(top.join("a/new/y"), "y").unwrap();
        assert!(waits(true));
        std::fs::remove_dir_all(top).unwrap();
    }
}
