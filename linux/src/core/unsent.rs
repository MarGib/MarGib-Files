//! Changes of files on servers that wait in this computer until the server has them.

use crate::textfile::Stamp;
use crate::{Result, connection, files, names};
use gtk::glib;
use std::ffi::OsString;
use std::fs;
use std::io::Write;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

/// The new contents of one file on a server. They stay until [`Draft::discard`], also when the program ends.
#[derive(Debug)]
pub struct Draft {
    folder: PathBuf,
    /// Where the file belongs
    pub path: PathBuf,
    /// What the server had when the file was opened
    pub before: Option<Stamp>,
}

fn all() -> PathBuf {
    glib::user_data_dir().join("margib-files/unsent")
}

fn new_file(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut file = fs::File::options().write(true).create_new(true).mode(0o600).open(path)?;
    file.write_all(bytes)?;
    Ok(file.sync_all()?)
}

impl Draft {
    /// Nobody else on this computer can read it.
    pub fn new(path: &Path, bytes: &[u8], before: Option<Stamp>) -> Result<Draft> {
        let folder = names::free_path(all().join(std::process::id().to_string()));
        fs::DirBuilder::new().recursive(true).mode(0o700).create(folder.join("file"))?;
        let draft = Draft { folder, path: path.into(), before };
        let (seconds, part, size) = before.and_then(|(time, size)| time.duration_since(UNIX_EPOCH).ok().map(|t| (t.as_secs(), t.subsec_nanos(), size))).unwrap_or_default();
        // The path is last, because it can hold anything
        let about = [format!("{seconds} {part} {size}\n").as_bytes(), path.as_os_str().as_bytes()].concat();
        // Without the second file the first one is not a draft yet
        let write = || new_file(&draft.file(), bytes).and_then(|()| new_file(&draft.folder.join("about"), &about));
        match write() {
            Ok(()) => Ok(draft),
            Err(e) => {
                draft.discard();
                Err(e)
            }
        }
    }

    /// In a folder of its own, so that it keeps its name.
    pub fn file(&self) -> PathBuf {
        self.folder.join("file").join(self.path.file_name().unwrap_or_default())
    }

    /// Whether the server has these contents already.
    pub fn is_there(&self) -> bool {
        let size = |path: &Path| fs::metadata(path).map(|m| m.len()).ok();
        size(&self.path).is_some_and(|there| size(&self.file()) == Some(there)) && fs::read(&self.path).is_ok_and(|there| fs::read(self.file()).is_ok_and(|here| here == there))
    }

    /// Sends it to the server under this path.
    pub fn send(&self, to: &Path) -> Result<()> {
        files::replace_whole(to, &fs::read(self.file())?).map_err(|e| connection::reason(to, e))
    }

    pub fn discard(&self) {
        let _ = fs::remove_dir_all(&self.folder);
    }

    fn read(folder: PathBuf) -> Option<Draft> {
        let about = fs::read(folder.join("about")).ok()?;
        let end = about.iter().position(|b| *b == b'\n')?;
        let mut numbers = std::str::from_utf8(&about[..end]).ok()?.split(' ').map(|n| n.parse::<u64>().ok());
        let (seconds, part, size) = (numbers.next()??, numbers.next()??, numbers.next()??);
        let before = (seconds > 0).then(|| (UNIX_EPOCH + Duration::new(seconds, part as u32), size));
        let draft = Draft { folder, path: OsString::from_vec(about[end + 1..].to_vec()).into(), before };
        draft.file().is_file().then_some(draft)
    }
}

/// What earlier runs of the program have left. The user may have deleted some of it.
pub fn left() -> Vec<Draft> {
    let folders = fs::read_dir(all()).into_iter().flatten().flatten().map(|e| e.path());
    folders
        .filter_map(|folder| {
            let draft = Draft::read(folder.clone());
            if draft.is_none() {
                let _ = fs::remove_dir_all(folder);
            }
            draft
        })
        .collect()
}
