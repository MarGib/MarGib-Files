//! What the program remembers: settings, bookmarks, color tags and own commands.

use crate::log::{self, Area};
use crate::names::exists;
use gtk::glib;
use std::collections::{BTreeMap, HashMap};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, LazyLock, Mutex, MutexGuard};

pub fn config_path(file: &str) -> PathBuf {
    glib::user_config_dir().join("margib-files").join(file)
}

/// Texts on their way to the disk, by the names of their files
static ON_THE_WAY: Mutex<Waiting> = Mutex::new(Waiting { texts: BTreeMap::new(), is_writing: false });
static ALL_WRITTEN: Condvar = Condvar::new();

struct Waiting {
    texts: BTreeMap<String, String>,
    is_writing: bool,
}

fn on_the_way() -> MutexGuard<'static, Waiting> {
    ON_THE_WAY.lock().unwrap_or_else(|e| e.into_inner())
}

/// A small file as it is or as it will be in a moment; empty when it is not there.
pub fn read_text(file: &str) -> String {
    let waiting = on_the_way().texts.get(file).cloned();
    waiting.unwrap_or_else(|| std::fs::read_to_string(config_path(file)).unwrap_or_default())
}

pub fn read_lines(file: &str) -> Vec<String> {
    read_text(file).lines().map(str::to_string).collect()
}

/// Returns at once: while a large file is being copied, a disk may need a second to take even a small one.
pub fn write_lines(file: &str, lines: impl IntoIterator<Item = String>) {
    let text: String = lines.into_iter().map(|l| l.replace('\n', " ") + "\n").collect();
    let mut waiting = on_the_way();
    waiting.texts.insert(file.to_string(), text);
    if !waiting.is_writing {
        waiting.is_writing = std::thread::Builder::new().name("settings".into()).spawn(write_waiting).is_ok();
        if !waiting.is_writing {
            drop(waiting);
            write_waiting();
        }
    }
}

fn write_waiting() {
    let mut waiting = on_the_way();
    while let Some((file, text)) = waiting.texts.first_key_value().map(|(f, t)| (f.clone(), t.clone())) {
        drop(waiting);
        write(&config_path(&file), &text);
        waiting = on_the_way();
        // It stays to be read until it is written, and a newer one goes the same way
        if waiting.texts.get(&file) == Some(&text) {
            waiting.texts.remove(&file);
        }
    }
    waiting.is_writing = false;
    ALL_WRITTEN.notify_all();
}

/// Waits until everything is on the disk, before the program ends.
pub fn finish() {
    drop(ALL_WRITTEN.wait_while(on_the_way(), |w| w.is_writing));
}

/// Written next to the old file and renamed, so a power cut leaves one of the two. Nothing to write means no file.
/// Only the user may read it: it tells where they have been.
fn write(path: &Path, text: &str) {
    let write = || -> std::io::Result<()> {
        if text.is_empty() {
            return std::fs::remove_file(path).or_else(|e| if e.kind() == std::io::ErrorKind::NotFound { Ok(()) } else { Err(e) });
        }
        if let Some(folder) = path.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let fresh = path.with_extension("new");
        let mut out = std::fs::File::options().write(true).create(true).truncate(true).mode(0o600).open(&fresh)?;
        out.write_all(text.as_bytes())?;
        out.sync_all()?;
        std::fs::rename(&fresh, path)
    };
    if let Err(e) = write() {
        log::problem(Area::App, Some(path), None, &e.into());
    }
}

/// `key=value`, with the same keys as on Windows.
#[derive(Default)]
pub struct Settings {
    values: BTreeMap<String, String>,
    changed: bool,
}

impl Settings {
    pub fn load() -> Self {
        let values = read_lines("settings.ini").iter().filter_map(|l| l.split_once('=')).map(|(k, v)| (k.to_string(), v.to_string())).collect();
        Settings { values, changed: false }
    }

    pub fn text(&self, key: &str) -> Option<&str> {
        self.values.get(key).map(String::as_str).filter(|v| !v.is_empty())
    }

    pub fn flag(&self, key: &str, otherwise: bool) -> bool {
        self.text(key).map_or(otherwise, |v| v == "1")
    }

    pub fn number(&self, key: &str, otherwise: f64, min: f64, max: f64) -> f64 {
        self.text(key).and_then(|v| v.parse().ok()).filter(|n| (min..=max).contains(n)).unwrap_or(otherwise)
    }

    pub fn set(&mut self, key: &str, value: impl Into<String>) {
        let value = value.into();
        if self.values.get(key) != Some(&value) {
            self.values.insert(key.to_string(), value);
            self.changed = true;
        }
    }

    pub fn set_flag(&mut self, key: &str, value: bool) {
        self.set(key, if value { "1" } else { "0" });
    }

    pub fn save(&mut self) {
        if std::mem::take(&mut self.changed) {
            write_lines("settings.ini", self.values.iter().map(|(k, v)| format!("{k}={v}")));
        }
    }
}

// ── Bookmarks ──

static BOOKMARKS: LazyLock<Mutex<Vec<PathBuf>>> = LazyLock::new(|| {
    let mut list: Vec<PathBuf> = Vec::new();
    for line in read_lines("bookmarks.ini").into_iter().filter(|l| !l.is_empty()).map(PathBuf::from) {
        if !list.contains(&line) {
            list.push(line);
        }
    }
    Mutex::new(list)
});

pub fn bookmarks() -> Vec<PathBuf> {
    BOOKMARKS.lock().unwrap().clone()
}

pub fn is_bookmark(path: &Path) -> bool {
    BOOKMARKS.lock().unwrap().iter().any(|p| p == path)
}

pub fn set_bookmarks(list: Vec<PathBuf>) {
    let mut own = BOOKMARKS.lock().unwrap();
    write_lines("bookmarks.ini", list.iter().map(|p| p.display().to_string()));
    *own = list;
}

pub fn toggle_bookmark(path: &Path) {
    let mut list = bookmarks();
    match list.iter().position(|p| p == path) {
        Some(at) => drop(list.remove(at)),
        None => list.push(path.to_path_buf()),
    }
    set_bookmarks(list);
}

// ── Color tags ──

/// The names in the file and in the menu. The first one means no tag.
pub const TAGS: [(&str, u32); 6] = [("None|tag", 0), ("Red", 0xef4444), ("Orange", 0xf59e0b), ("Green", 0x22c55e), ("Blue", 0x3b82f6), ("Purple", 0xa855f7)];

static TAGGED: LazyLock<Mutex<HashMap<PathBuf, u8>>> = LazyLock::new(|| {
    let tag = |line: String| {
        let (path, name) = line.rsplit_once('|')?;
        let at = TAGS.iter().skip(1).position(|t| t.0 == name)?;
        Some((PathBuf::from(path), at as u8 + 1))
    };
    Mutex::new(read_lines("tags.ini").into_iter().filter_map(tag).collect())
});

fn save_tags(tags: &HashMap<PathBuf, u8>) {
    write_lines("tags.ini", tags.iter().map(|(path, tag)| format!("{}|{}", path.display(), TAGS[*tag as usize].0)));
}

/// Tags of files in a folder and below it.
pub fn tags_in(folder: &Path) -> HashMap<PathBuf, u8> {
    TAGGED.lock().unwrap().iter().filter(|(p, _)| p.starts_with(folder)).map(|(p, t)| (p.clone(), *t)).collect()
}

pub fn set_tags(paths: impl IntoIterator<Item = PathBuf>, tag: u8) {
    let mut tags = TAGGED.lock().unwrap();
    for path in paths {
        if tag == 0 {
            tags.remove(&path)
        } else {
            tags.insert(path, tag)
        };
    }
    save_tags(&tags);
}

/// Tags follow files that are renamed or moved.
pub fn move_tags(from: &Path, to: &Path) {
    let mut tags = TAGGED.lock().unwrap();
    let moved: Vec<_> = tags.keys().filter(|p| p.starts_with(from)).cloned().collect();
    for old in &moved {
        if let (Some(tag), Ok(rest)) = (tags.remove(old), old.strip_prefix(from)) {
            tags.insert(if rest.as_os_str().is_empty() { to.to_path_buf() } else { to.join(rest) }, tag);
        }
    }
    if !moved.is_empty() {
        save_tags(&tags);
    }
}

// ── Own commands and servers ──

pub fn macros() -> Vec<(String, String)> {
    read_lines("macros.ini").iter().filter_map(|l| l.split_once('|')).map(|(a, b)| (a.trim().into(), b.trim().into())).collect()
}

pub fn save_macros(list: &[(String, String)]) {
    write_lines("macros.ini", list.iter().map(|(name, command)| format!("{}|{command}", name.replace('|', " "))));
}

/// Files that this program keeps for itself but can lose without harm.
pub fn state_path(file: &str) -> PathBuf {
    let folder = glib::user_data_dir().join("margib-files");
    if !exists(&folder) {
        let _ = std::fs::create_dir_all(&folder);
    }
    folder.join(file)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_was_written_is_read_at_once() {
        let file = format!("margib-test-{}.ini", std::process::id());
        for n in 0..200 {
            write_lines(&file, [n.to_string()]);
            assert_eq!(read_lines(&file), [n.to_string()]);
        }
        finish();
        assert_eq!(std::fs::read_to_string(config_path(&file)).unwrap(), "199\n");
        std::fs::remove_file(config_path(&file)).unwrap();
    }
}
