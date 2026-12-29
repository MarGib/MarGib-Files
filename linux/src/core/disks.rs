//! What kind of disk a path is on, and how much room there is.

use std::ffi::OsString;
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

pub struct Mount {
    pub point: PathBuf,
    /// The device, or the address of a server
    pub source: PathBuf,
    pub kind: String,
    pub read_only: bool,
}

impl Mount {
    /// Files behind a network or in the memory of another device.
    fn is_away(&self) -> bool {
        const AWAY: [&str; 9] = ["nfs", "nfs4", "cifs", "smb3", "9p", "ceph", "coda", "afs", "davfs"];
        AWAY.contains(&self.kind.as_str()) || self.kind == "fuse" || self.kind.starts_with("fuse.")
    }
}

pub fn mounts() -> Vec<Mount> {
    let list = std::fs::read("/proc/self/mountinfo").unwrap_or_default();
    list.split(|b| *b == b'\n').filter_map(mount).collect()
}

/// `36 35 98:0 / /mnt/a\040disk rw,noatime master:1 - ext4 /dev/sda1 rw`
fn mount(line: &[u8]) -> Option<Mount> {
    let mut words = line.split(|b| *b == b' ');
    let point = words.nth(4)?;
    let options = words.next()?;
    let mut words = words.skip_while(|w| *w != b"-").skip(1);
    let (kind, source) = (words.next()?, words.next()?);
    let read_only = options.split(|b| *b == b',').any(|o| o == b"ro");
    Some(Mount { point: unescaped(point), source: unescaped(source), kind: String::from_utf8_lossy(kind).into_owned(), read_only })
}

/// The kernel writes a space in a path as `\040`.
fn unescaped(text: &[u8]) -> PathBuf {
    let mut path = Vec::with_capacity(text.len());
    let mut rest = text;
    while let Some((first, after)) = rest.split_first() {
        let code = after.get(..3).and_then(|c| u8::from_str_radix(std::str::from_utf8(c).ok()?, 8).ok());
        match (first, code) {
            (b'\\', Some(byte)) => {
                path.push(byte);
                rest = &after[3..];
            }
            _ => {
                path.push(*first);
                rest = after;
            }
        }
    }
    OsString::from_vec(path).into()
}

/// The disk that holds a path. Asks only the kernel, so a server that does not answer cannot stop it.
pub fn mount_of(path: &Path) -> Option<Mount> {
    // Of two disks at one place, the later one covers the other
    mounts().into_iter().filter(|m| path.starts_with(&m.point)).max_by_key(|m| m.point.components().count())
}

fn last_mount<'a>(mounts: &'a [Mount], path: &Path) -> Option<&'a Mount> {
    mounts.iter().filter(|m| path.starts_with(&m.point)).max_by_key(|m| m.point.components().count())
}

/// Not a server or a phone. A link on the way may lead to one; links are read one by one, and only on disks in this computer.
pub fn is_near(path: &Path) -> bool {
    const MOST_LINKS: usize = 40;
    if !path.is_absolute() {
        return false;
    }
    let mounts = mounts();
    let is_far = |path: &Path| last_mount(&mounts, path).is_none_or(Mount::is_away);
    let mut rest: Vec<OsString> = path.components().rev().map(|c| c.as_os_str().to_os_string()).collect();
    let (mut at, mut links) = (PathBuf::from("/"), 0);
    while let Some(name) = rest.pop() {
        if name == ".." {
            at.pop();
            continue;
        }
        let next = at.join(&name);
        // The folder of all servers counts as well when nothing is attached there
        if next.ends_with("gvfs") && next.starts_with("/run/user") || is_far(&next) {
            return false;
        }
        match std::fs::read_link(&next) {
            Ok(target) if links < MOST_LINKS => {
                links += 1;
                rest.extend(target.components().rev().map(|c| c.as_os_str().to_os_string()));
            }
            _ => at = next,
        }
    }
    true
}

/// Folders of programs that keep files in a cloud
pub const CLOUDS: [&str; 5] = ["OneDrive", "Google Drive", "Dropbox", "Nextcloud", "MEGA"];

/// Whether a cloud looks after the path. Second accounts add something to the name: `Dropbox (Work)`.
pub fn is_cloud(path: &Path) -> bool {
    let has = |name: &str| CLOUDS.iter().any(|c| name.strip_prefix(c).is_some_and(|rest| !rest.starts_with(char::is_alphabetic)));
    path.components().any(|c| c.as_os_str().to_str().is_some_and(has))
}

/// Whether there is a folder. For servers it is believed, because they may not answer.
pub fn is_folder(path: &Path) -> bool {
    !is_near(path) || path.is_dir()
}

/// The folder of a server. All servers are one disk for the system.
pub fn server_of(path: &Path) -> Option<PathBuf> {
    let at = path.components().position(|c| c.as_os_str() == "gvfs")?;
    Some(path.components().take(at + 2).collect())
}

/// Whether the server of a path is attached. Asks only the folder with all servers, which is in this computer.
pub fn is_attached(path: &Path) -> bool {
    let Some(server) = server_of(path) else { return true };
    let all = server.parent().and_then(|p| std::fs::read_dir(p).ok());
    all.is_some_and(|list| list.flatten().any(|e| e.path() == server))
}

/// A disk that is always there. Ubuntu shows USB sticks and memory cards in /media.
pub fn is_built_in(path: &Path) -> bool {
    !path.starts_with("/media") && !path.starts_with("/run/media") && is_near(path)
}

/// Whether sizes of folders are counted without being asked for.
pub fn is_worth_counting(path: &Path) -> bool {
    const SYSTEM: [&str; 10] = ["/proc", "/sys", "/dev", "/run", "/usr", "/snap", "/var", "/lib", "/boot", "/etc"];
    path.parent().is_some() && !SYSTEM.iter().any(|s| path.starts_with(s)) && is_built_in(path)
}

/// The number of the disk with the path, or with the nearest folder above it that exists.
pub fn disk_of(path: &Path) -> Option<u64> {
    path.ancestors().find_map(|p| p.metadata().ok()).map(|m| m.dev())
}

/// Whether a file can get to the other place with only a new name.
pub fn same_disk(path: &Path, target: &Path) -> bool {
    let folder = |p: &Path| p.parent().and_then(disk_of);
    folder(path).is_some_and(|d| folder(target) == Some(d)) && server_of(path) == server_of(target)
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Space {
    pub total: i64,
    /// What the user can still write. A part of the disk is kept for the system, so it is less than what is not used.
    pub free: i64,
    pub used: i64,
}

/// Nothing for servers that do not tell.
pub fn space(path: &Path) -> Option<Space> {
    let s = rustix::fs::statvfs(path).ok().filter(|s| s.f_blocks > 0)?;
    let bytes = |blocks: u64| (blocks * s.f_frsize) as i64;
    Some(Space { total: bytes(s.f_blocks), free: bytes(s.f_bavail), used: bytes(s.f_blocks - s.f_bfree) })
}
