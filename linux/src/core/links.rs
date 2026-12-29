//! Links to folders on servers. The system shows them in its folder for servers as if they were the folders themselves, so
//! whoever goes through a tree of folders would leave it through them. Only the service for servers tells what they are.

use crate::disks::{is_near, mount_of, server_of};
use crate::folder::{Info, entries, look};
use crate::{Cancel, Error, Result, fail};
use gtk::{gio, glib, prelude::*};
use rustix::fs::{Dir, FileType};
use rustix::io::Errno;
use std::ffi::CString;
use std::os::fd::BorrowedFd;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};

const ASKED: &str = "standard::name,standard::type,standard::is-symlink,standard::symlink-target,unix::inode";
const NOTHING: Option<&gio::Cancellable> = None;

fn error(e: glib::Error) -> Error {
    if e.matches(gio::IOErrorEnum::PermissionDenied) { Errno::ACCESS.into() } else { Error::Text(e.message().into()) }
}

/// The same for a change of a file. FTP servers give no reason, and the words for that tell nothing.
fn refusal(file: &gio::File, e: glib::Error) -> Error {
    if e.matches(gio::IOErrorEnum::Failed) && file.uri().starts_with("ftp") { Errno::IO.into() } else { error(e) }
}

/// The file as the service for servers knows it. Nothing on a disk, and on a phone, which has no links.
fn on_server(path: &Path) -> Result<Option<gio::File>> {
    let mut parts = path.components().skip_while(|c| c.as_os_str() != "gvfs").skip(1);
    let kind = parts.next().map(|c| c.as_os_str().to_string_lossy()).unwrap_or_default();
    if !kind.contains(':') || ["mtp:", "gphoto2:", "afc:"].iter().any(|p| kind.starts_with(p)) || mount_of(path).is_none_or(|m| m.kind != "fuse.gvfsd-fuse") {
        return Ok(None);
    }
    let file = gio::File::for_path(path);
    if file.is_native() {
        return fail("The system does not tell which folders of this server are links, so nothing was done.");
    }
    Ok(Some(file))
}

/// The links themselves are asked for: about what they lead to SFTP answers without a word on the link.
const OWN: gio::FileQueryInfoFlags = gio::FileQueryInfoFlags::NOFOLLOW_SYMLINKS;

fn is_link(info: &gio::FileInfo) -> bool {
    info.has_attribute("standard::is-symlink") && info.is_symlink()
}

/// Where a link of a server leads. Links on disks need no question.
pub fn target(path: &Path) -> Result<Option<PathBuf>> {
    let Some(file) = on_server(path)? else { return Ok(None) };
    let info = file.query_info(ASKED, OWN, NOTHING).map_err(error)?;
    Ok(is_link(&info).then(|| info.symlink_target().unwrap_or_default()))
}

/// The file that a link leads to in the end, on a disk and on a server.
pub fn real(path: &Path) -> PathBuf {
    let mut path = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    for _ in 0..8 {
        let Ok(Some(target)) = target(&path) else { break };
        let folder = if target.is_absolute() { server_of(&path) } else { path.parent().map(Into::into) };
        path = folder.unwrap_or_default().join(target.strip_prefix("/").unwrap_or(&target));
    }
    path
}

/// Asks the server itself, because the system remembers its files for a moment. It asks anew when a file is opened.
pub fn is_there(path: &Path) -> Result<bool> {
    let Some(file) = on_server(path)? else {
        let is_file = path.symlink_metadata().map(|info| info.is_file());
        let is_gone = |e: std::io::Error| matches!(Errno::from_io_error(&e), Some(Errno::NOENT | Errno::STALE));
        return Ok(is_file.is_ok_and(|is_file| !is_file || !std::fs::File::open(path).is_err_and(is_gone)));
    };
    match file.query_info("standard::name", OWN, NOTHING) {
        Err(e) if e.matches(gio::IOErrorEnum::NotFound) => Ok(false),
        answer => answer.map(|_| true).map_err(error),
    }
}

/// Everything in a folder of a server, in one answer of the server. The system would ask it about every file, and would
/// show links to folders as folders.
pub fn list(folder: &Path, fd: BorrowedFd, cancel: &Cancel) -> Option<Vec<(CString, Info)>> {
    let file = on_server(folder).ok()??;
    let asked = format!("{ASKED},standard::size,time::modified,unix::mode");
    let mut all = Vec::new();
    for info in file.enumerate_children(&asked, OWN, NOTHING).ok()? {
        let info = info.ok()?;
        if cancel.is_set() {
            break;
        }
        let name = CString::new(info.name().into_os_string().into_vec()).ok()?;
        let is_link = is_link(&info);
        let told = if is_link { look(fd, &name).unwrap_or_default() } else { of_server(&info) };
        all.push((name, Info { is_link, ..told }));
    }
    Some(all)
}

fn of_server(info: &gio::FileInfo) -> Info {
    let kind = if info.file_type() == gio::FileType::Directory { FileType::Directory } else { FileType::RegularFile };
    // Servers of Windows know no rights
    let mode = Some(info.attribute_uint32("unix::mode")).filter(|m| *m != 0).unwrap_or(kind.as_raw_mode() | 0o700);
    Info { mode, size: info.size(), modified: info.attribute_uint64("time::modified") as i64, is_link: false }
}

/// The names in an open folder with their types. A link is always a link here.
pub fn inside(folder: &Path, dir: &mut Dir) -> Vec<Result<(CString, FileType)>> {
    let list = |file: gio::File| Ok(file.enumerate_children(ASKED, OWN, NOTHING).map_err(error)?.map(|info| named(info.map_err(error)?)).collect());
    match on_server(folder) {
        Ok(None) => entries(dir).collect(),
        Ok(Some(file)) => list(file).unwrap_or_else(|e| vec![Err(e)]),
        Err(e) => vec![Err(e)],
    }
}

fn named(info: gio::FileInfo) -> Result<(CString, FileType)> {
    let kind = match info.file_type() {
        _ if is_link(&info) => FileType::Symlink,
        gio::FileType::Directory => FileType::Directory,
        gio::FileType::Regular => FileType::RegularFile,
        _ => FileType::Unknown,
    };
    Ok((CString::new(info.name().into_os_string().into_vec()).map_err(|_| Errno::INVAL)?, kind))
}

/// Makes a link. On a server the system would report an error for one to a folder, although it is made.
pub fn make(target: &Path, link: &Path) -> Result<()> {
    match on_server(link)? {
        Some(file) => file.make_symbolic_link(target, NOTHING).map_err(error),
        None => Ok(std::os::unix::fs::symlink(target, link)?),
    }
}

/// A new path on the same server for a link itself. The system would look for what it leads to.
pub fn rename(from: &Path, to: &Path, replace: bool) -> Result<()> {
    let (Some(from), Some(to)) = (on_server(from)?, on_server(to)?) else { return Err(Errno::XDEV.into()) };
    let how = gio::FileCopyFlags::NOFOLLOW_SYMLINKS | gio::FileCopyFlags::NO_FALLBACK_FOR_MOVE;
    let how = if replace { how | gio::FileCopyFlags::OVERWRITE } else { how };
    from.move_(&to, how, NOTHING, None).map_err(|e| refusal(&from, e))
}

/// Whether the server of a path may show a link as if it were a folder, but at least deletes nothing more than the link.
pub fn may_be_hidden(path: &Path) -> bool {
    path.components().any(|c| ["ftp:", "ftps:", "ftpis:"].iter().any(|kind| c.as_os_str().to_string_lossy().starts_with(kind))) && !is_near(path)
}

/// Deletes a link or an empty folder on a server, and nothing when there is something in the folder.
pub fn delete_alone(path: &Path) -> bool {
    on_server(path).is_ok_and(|file| file.is_some_and(|f| f.delete(NOTHING).is_ok()))
}

/// Whether the server of a path does not tell links from folders, as those of Windows do. Nobody can check then where a
/// folder leads, so the user has to know it before the folder is deleted.
pub fn is_silent(path: &Path) -> bool {
    path.components().any(|c| c.as_os_str().to_string_lossy().starts_with("smb-share:")) && !is_near(path)
}

/// Whether a link never looks like the file that it leads to. That is so on disks and on servers with SFTP.
pub fn are_known(path: &Path) -> bool {
    path.components().any(|c| c.as_os_str().to_string_lossy().starts_with("sftp:")) || is_near(path)
}

/// Deletes something on a server, and tells whether the path was on one. A link is removed itself.
pub fn delete(path: &Path, cancel: &Cancel) -> Result<bool> {
    let Some(file) = on_server(path)? else { return Ok(false) };
    let info = file.query_info(ASKED, OWN, NOTHING).map_err(error)?;
    let mut above = Vec::new();
    if is_silent(path) {
        let mut next = file.parent();
        while let Some(folder) = next {
            above.extend(folder.query_info(ASKED, OWN, NOTHING).map(|i| number(&i)));
            next = folder.parent();
        }
    }
    delete_file(&file, &info, &mut above, cancel)?;
    Ok(true)
}

fn number(info: &gio::FileInfo) -> u64 {
    info.attribute_uint64("unix::inode")
}

fn delete_file(file: &gio::File, info: &gio::FileInfo, above: &mut Vec<u64>, cancel: &Cancel) -> Result<()> {
    cancel.check()?;
    // A server refuses to delete a folder with something in it, but it does delete a link, also one that it has not called so
    let first = file.delete(NOTHING);
    // A folder that is inside itself is a link as well
    let is_round = number(info) != 0 && above.contains(&number(info));
    if first.is_ok() || is_link(info) || is_round || info.file_type() != gio::FileType::Directory {
        return first.map_err(|e| refusal(file, e));
    }
    let list: std::result::Result<Vec<_>, _> = file.enumerate_children(ASKED, OWN, NOTHING).map_err(error)?.collect();
    above.push(number(info));
    for info in list.map_err(error)? {
        delete_file(&file.child(info.name()), &info, above, cancel)?;
    }
    above.pop();
    file.delete(NOTHING).map_err(|e| refusal(file, e))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_is_deleted_and_what_it_leads_to_stays() {
        let folder = std::env::temp_dir().join(format!("margib-links-{}", std::process::id()));
        let (far, tree) = (folder.join("far"), folder.join("tree"));
        std::fs::create_dir_all(&far).unwrap();
        std::fs::create_dir_all(tree.join("a/b")).unwrap();
        std::fs::write(far.join("precious"), "1").unwrap();
        std::fs::write(tree.join("a/file"), "2").unwrap();
        for (target, link) in [(far.as_path(), "a/b/far"), (Path::new("."), "round"), (Path::new("nowhere"), "broken")] {
            std::os::unix::fs::symlink(target, tree.join(link)).unwrap();
        }
        let file = gio::File::for_path(&tree);
        let info = file.query_info(ASKED, OWN, NOTHING).unwrap();
        delete_file(&file, &info, &mut Vec::new(), &Cancel::default()).unwrap();
        assert!(!tree.exists() && far.join("precious").exists());
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn without_the_service_for_servers_nothing_is_done() {
        assert!(on_server(Path::new("/home/jan/gvfs/a:b")).unwrap().is_none());
        assert!(on_server(Path::new("/tmp")).unwrap().is_none());
    }
}
