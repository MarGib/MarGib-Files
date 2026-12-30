//! The disk that gets the copies. It is asked to write for sure, and to read again what it really holds.

use super::journal::Head;
use crate::{clouds, disks};
use rustix::fs::{Advice, OFlags, fadvise};
use std::fs::{File, OpenOptions};
use std::io::{Error, ErrorKind, Read, Result, Seek, SeekFrom, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

/// Disks read past the memory only in whole blocks; no disk has larger ones.
const BLOCK: usize = 4096;
const GIGABYTE: u64 = 1 << 30;
/// The largest file of FAT32
const FAT: u64 = (4 << 30) - 1;

#[derive(Clone, Debug, PartialEq)]
pub struct Room {
    pub free: u64,
    pub block: u64,
    /// What has to stay free
    pub reserve: u64,
    pub largest_file: u64,
}

/// Tests bring their own disk that lies or goes away.
pub trait Disk: Sync {
    /// The disk itself, not the place where it is attached. None when it is not there.
    fn volume(&self, path: &Path) -> Option<String>;
    /// Where a folder of a disk is now. A disk that comes back can get another place: "DISK1" after "DISK".
    fn find(&self, volume: &str, inside: &Path) -> Option<PathBuf>;
    /// Changes when the disk was taken out. None when nobody can tell what is really stored: a server, a cloud.
    fn attached(&self, path: &Path) -> Option<String>;
    fn room(&self, path: &Path) -> Option<Room>;
    fn write(&self, file: &mut File, bytes: &[u8]) -> Result<()>;
    /// Only what this has confirmed may be written into the journal.
    fn sync(&self, file: &File) -> Result<()>;
    /// Names, too, are on the disk for sure, so a power cut takes nothing away.
    fn settle(&self, folder: &Path) -> Result<()>;
    /// Reads a file piece by piece past the memory of the system.
    fn read_again(&self, path: &Path, piece: usize, each: &mut dyn FnMut(&[u8]) -> bool) -> Result<()>;
}

pub struct RealDisk;

fn existing(path: &Path) -> Option<&Path> {
    path.ancestors().find(|p| p.exists())
}

/// What the journal calls a disk: its own number, or the address of a server.
fn volume_of(path: &Path) -> Option<String> {
    let mount = disks::mount_of(&path.canonicalize().ok()?)?;
    let device = std::fs::canonicalize(&mount.source);
    let links = std::fs::read_dir("/dev/disk/by-uuid").into_iter().flatten().flatten();
    let own = device.ok().and_then(|device| links.into_iter().find(|l| std::fs::canonicalize(l.path()).is_ok_and(|d| d == device)));
    Some(own.map_or_else(|| format!("{} {}", mount.source.display(), mount.point.display()), |l| l.file_name().to_string_lossy().into_owned()))
}

/// The path as its disk knows it, without the place where the disk is attached.
pub fn inside_of(path: &Path) -> Option<PathBuf> {
    let path = path.canonicalize().ok()?;
    Some(path.strip_prefix(disks::mount_of(&path)?.point).ok()?.into())
}

/// Where the copies of a task are now. None while their disk is not there.
pub fn target_of(disk: &dyn Disk, head: &Head) -> Option<PathBuf> {
    if disk.volume(&head.target).as_ref() == Some(&head.volume) {
        return Some(head.target.clone());
    }
    disk.find(&head.volume, head.inside.as_deref()?)
}

impl Disk for RealDisk {
    fn volume(&self, path: &Path) -> Option<String> {
        volume_of(existing(path)?)
    }

    fn find(&self, volume: &str, inside: &Path) -> Option<PathBuf> {
        let device = std::fs::canonicalize(Path::new("/dev/disk/by-uuid").join(volume)).ok()?;
        let is_its = |m: &disks::Mount| !disks::is_built_in(&m.point) && std::fs::canonicalize(&m.source).is_ok_and(|d| d == device);
        let path = disks::mounts().into_iter().find(is_its)?.point.join(inside);
        (self.volume(&path)? == volume).then_some(path)
    }

    fn attached(&self, path: &Path) -> Option<String> {
        let path = path.canonicalize().ok()?;
        if !disks::is_near(&path) || clouds::is_cloud(&path) {
            return None;
        }
        let disk = rustix::fs::stat(&disks::mount_of(&path)?.source).ok()?.st_rdev;
        let about = format!("/sys/dev/block/{}:{}", rustix::fs::major(disk), rustix::fs::minor(disk));
        // The system counts every disk that is plugged in. A partition has the number of its disk.
        [format!("{about}/diskseq"), format!("{about}/../diskseq")].iter().find_map(|p| std::fs::read_to_string(p).ok())
    }

    fn room(&self, path: &Path) -> Option<Room> {
        let path = existing(path)?;
        let s = rustix::fs::statvfs(path).ok().filter(|s| s.f_blocks > 0)?;
        let is_system = path.metadata().ok()?.dev() == Path::new("/").metadata().ok()?.dev();
        let kind = path.canonicalize().ok().and_then(|p| disks::mount_of(&p)).map(|m| m.kind);
        Some(Room {
            free: s.f_bavail * s.f_frsize,
            block: s.f_frsize,
            reserve: if is_system { 10 * GIGABYTE } else { GIGABYTE },
            largest_file: if kind.as_deref() == Some("vfat") { FAT } else { u64::MAX },
        })
    }

    fn write(&self, file: &mut File, bytes: &[u8]) -> Result<()> {
        file.write_all(bytes)
    }

    fn sync(&self, file: &File) -> Result<()> {
        file.sync_all()
    }

    fn settle(&self, folder: &Path) -> Result<()> {
        Ok(rustix::fs::syncfs(File::open(folder)?)?)
    }

    fn read_again(&self, path: &Path, piece: usize, each: &mut dyn FnMut(&[u8]) -> bool) -> Result<()> {
        let straight = OpenOptions::new().read(true).custom_flags(OFlags::DIRECT.bits() as i32).open(path);
        let mut buffer = Buffer::new(piece);
        if let Ok(mut file) = straight {
            match read_pieces(&mut file, &mut buffer, each) {
                // Some disks open it and refuse only the reading
                Err(e) if e.kind() == ErrorKind::InvalidInput => {}
                result => return result,
            }
        }
        let mut file = File::open(path)?;
        file.sync_all()?;
        fadvise(&file, 0, None, Advice::DontNeed)?;
        read_pieces(&mut file, &mut buffer, each)
    }
}

/// Memory that begins at a whole block.
struct Buffer {
    bytes: Vec<u8>,
    start: usize,
    length: usize,
}

impl Buffer {
    fn new(length: usize) -> Self {
        let length = length.next_multiple_of(BLOCK);
        let bytes = vec![0; length + BLOCK];
        let start = bytes.as_ptr().align_offset(BLOCK).min(BLOCK);
        Buffer { bytes, start, length }
    }
}

/// Every piece but the last one is whole. An error before the first piece leaves everything to the caller.
fn read_pieces(file: &mut File, buffer: &mut Buffer, each: &mut dyn FnMut(&[u8]) -> bool) -> Result<()> {
    let mut is_first = true;
    file.seek(SeekFrom::Start(0))?;
    loop {
        let piece = &mut buffer.bytes[buffer.start..][..buffer.length];
        let mut have = 0;
        // A read that is not whole is the end of the file, or goes on at a whole block
        while have < piece.len() {
            match file.read(&mut piece[have..]) {
                Ok(0) => break,
                Ok(n) => {
                    have += n;
                    if !n.is_multiple_of(BLOCK) {
                        break;
                    }
                }
                Err(e) if e.kind() == ErrorKind::Interrupted => {}
                Err(e) if e.kind() == ErrorKind::InvalidInput && !is_first => return Err(Error::other(e)),
                Err(e) => return Err(e),
            }
        }
        is_first = false;
        if have == 0 || !each(&piece[..have]) || have < piece.len() {
            return Ok(());
        }
    }
}

/// Where a copy grows before it gets its name. On the same disk, so that the name comes at once.
pub fn part_folder(target: &Path) -> PathBuf {
    target.join(".margib-part")
}
