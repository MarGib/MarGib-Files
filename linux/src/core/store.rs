//! What the program remembers: settings, bookmarks, color tags, own commands and servers.

use crate::names::exists;
use gtk::glib;
use std::collections::{BTreeMap, HashMap};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};

pub fn config_path(file: &str) -> PathBuf {
    glib::user_config_dir().join("margib-files").join(file)
}

/// Lines of a small file; none when it is not there.
pub fn read_lines(file: &str) -> Vec<String> {
    std::fs::read_to_string(config_path(file)).map(|t| t.lines().map(str::to_string).collect()).unwrap_or_default()
}

/// Written next to the old file and renamed, so a power cut leaves one of the two.
pub fn write_lines(file: &str, lines: impl IntoIterator<Item = String>) {
    let path = config_path(file);
    let text: String = lines.into_iter().map(|l| l.replace('\n', " ") + "\n").collect();
    let write = || -> std::io::Result<()> {
        if let Some(folder) = path.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let fresh = path.with_extension("new");
        let mut out = std::fs::File::create(&fresh)?;
        out.write_all(text.as_bytes())?;
        out.sync_all()?;
        std::fs::rename(&fresh, &path)
    };
    if let Err(e) = write() {
        eprintln!("{}: {e}", path.display());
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

pub fn toggle_bookmark(path: &Path) {
    let mut list = BOOKMARKS.lock().unwrap();
    match list.iter().position(|p| p == path) {
        Some(at) => drop(list.remove(at)),
        None => list.push(path.to_path_buf()),
    }
    write_lines("bookmarks.ini", list.iter().map(|p| p.display().to_string()));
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

#[derive(Clone, Default, PartialEq, Debug)]
pub struct Site {
    pub name: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    pub user: String,
    pub folder: String,
}

impl Site {
    /// The address in the form that the system opens.
    pub fn address(&self) -> String {
        let (scheme, usual) = match self.protocol.as_str() {
            "SFTP" => ("sftp", 22),
            "FTPS" => ("ftps", 990),
            _ => ("ftp", 21),
        };
        // FTP with encryption that starts on the usual port is another scheme
        let scheme = if scheme == "ftps" && self.port != 990 { "ftpes" } else { scheme };
        let usual = if scheme == "ftpes" { 21 } else { usual };
        let user = if self.user.is_empty() { String::new() } else { format!("{}@", glib::Uri::escape_string(&self.user, None::<&str>, false)) };
        let port = if self.port == usual { String::new() } else { format!(":{}", self.port) };
        format!("{scheme}://{user}{}{port}/", self.host)
    }
}

pub fn sites() -> Vec<Site> {
    let site = |line: String| {
        let p: Vec<&str> = line.splitn(6, '|').collect();
        let [name, protocol, host, port, user, folder] = p.try_into().ok()?;
        Some(Site { name: name.into(), protocol: protocol.into(), host: host.into(), port: port.parse().ok()?, user: user.into(), folder: folder.into() })
    };
    read_lines("sites.ini").into_iter().filter_map(site).collect()
}

pub fn save_sites(sites: &[Site]) {
    let clean = |s: &str| s.replace('|', " ");
    write_lines("sites.ini", sites.iter().map(|s| format!("{}|{}|{}|{}|{}|{}", clean(&s.name), s.protocol, clean(&s.host), s.port, clean(&s.user), s.folder)));
}

/// Files that this program keeps for itself but can lose without harm.
pub fn state_path(file: &str) -> PathBuf {
    let folder = glib::user_data_dir().join("margib-files");
    if !exists(&folder) {
        let _ = std::fs::create_dir_all(&folder);
    }
    folder.join(file)
}
