//! The Trash as described by freedesktop.org, shared with the other programs of the system.

use crate::disks::{Mount, mount_of};
use crate::files::{rename, rename_new};
use crate::names::{exists, readable};
use crate::text::t;
use crate::{Error, Result, fail};
use gtk::glib;
use rustix::io::Errno;
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

/// Folders that belong to the system have no Trash of their own.
const SYSTEM: [&str; 9] = ["/boot", "/usr", "/var", "/tmp", "/run", "/dev", "/etc", "/proc", "/sys"];

struct Bin {
    folder: PathBuf,
    /// Paths inside are written from here; nothing for the Trash in the home folder
    top: Option<PathBuf>,
}

fn private_folder(path: &Path) -> std::io::Result<()> {
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(path)
}

fn find(path: &Path) -> Option<Bin> {
    let folder = path.parent()?;
    let disk = folder.metadata().ok()?.dev();
    if disk == glib::home_dir().metadata().ok()?.dev() {
        return Some(Bin { folder: glib::user_data_dir().join("Trash"), top: None });
    }
    // Servers keep no Trash
    let Mount { point, kind, read_only, .. } = mount_of(folder)?;
    let system = SYSTEM.iter().any(|s| point.starts_with(s)) && !point.starts_with("/run/media");
    let server = kind.starts_with("fuse.") || kind.starts_with("nfs") || kind == "cifs" || kind == "smb3";
    if read_only || system || server {
        return None;
    }
    let user = rustix::process::getuid().as_raw();
    let shared = point.join(".Trash");
    if shared.symlink_metadata().is_ok_and(|m| m.is_dir() && m.permissions().mode() & 0o1000 != 0) {
        let own = shared.join(user.to_string());
        if private_folder(&own).is_ok() {
            return Some(Bin { folder: own, top: Some(point) });
        }
    }
    let own = point.join(format!(".Trash-{user}"));
    private_folder(&own).ok()?;
    Some(Bin { folder: own, top: Some(point) })
}

pub fn is_available(path: &Path) -> bool {
    find(path).is_some()
}

/// Gives back the place in the Trash, which [`restore`] takes.
pub fn put(path: &Path) -> Result<PathBuf> {
    let Some(bin) = find(path) else { return fail("This disk has no Trash.") };
    if path.starts_with(&bin.folder) || bin.folder.starts_with(path) {
        return Err(Errno::BUSY.into());
    }
    let (files, info) = (bin.folder.join("files"), bin.folder.join("info"));
    private_folder(&files)?;
    private_folder(&info)?;

    let whole = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
    let name = &whole[..whole.floor_char_boundary(200)]; // room for the ending
    // The note goes first; its name can be taken only once, so two programs never get the same place
    let mut number = 1;
    let (place, note, mut out) = loop {
        let own = if number == 1 { name.to_string() } else { format!("{name}.{number}") };
        number += 1;
        let (place, note) = (files.join(&own), info.join(own + ".trashinfo"));
        if exists(&place) {
            continue;
        }
        match std::fs::File::options().write(true).create_new(true).mode(0o600).open(&note) {
            Ok(file) => break (place, note, file),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    };
    let relative = bin.top.as_deref().and_then(|top| path.strip_prefix(top).ok()).unwrap_or(path);
    let address = glib::Uri::escape_bytes(relative.as_os_str().as_bytes(), Some("/"));
    let date = glib::DateTime::now_local().and_then(|d| d.format("%Y-%m-%dT%H:%M:%S")).unwrap_or_default();
    let written = write!(out, "[Trash Info]\nPath={address}\nDeletionDate={date}\n").map_err(Error::from);
    match written.and_then(|()| Ok(rename_new(path, &place)?)) {
        Ok(()) => Ok(place),
        Err(e) => {
            let _ = std::fs::remove_file(note);
            Err(e)
        }
    }
}

pub fn restore(place: &Path, path: &Path) -> Result<()> {
    if !exists(place) {
        return fail("It is no longer in the Trash.");
    }
    if exists(path) {
        return Err(Error::Text(format!("{}: {}", t("Something with this name is already there."), readable(path))));
    }
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    rename(place, path)?;
    if let (Some(bin), Some(name)) = (place.ancestors().nth(2), place.file_name()) {
        let mut note = name.to_os_string();
        note.push(".trashinfo");
        let _ = std::fs::remove_file(bin.join("info").join(note));
    }
    Ok(())
}
