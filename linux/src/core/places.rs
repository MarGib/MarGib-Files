//! Folders that were visited lately, names and letters of bookmarks, and paths completed with Tab.

use crate::folder::{entries, open_dir};
use crate::store::{config_path, is_bookmark, read_lines, write_lines};
use crate::{Cancel, Result};
use gtk::glib;
use rustix::fs::FileType;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex, MutexGuard};

// ── Visited folders ──

const KEPT: usize = 200;
const FILE: &str = "places.ini";

#[derive(Clone, Debug, PartialEq)]
pub struct Visit {
    pub path: PathBuf,
    pub count: u32,
    /// In seconds since 1970
    pub last: i64,
}

#[derive(Default)]
struct Visits {
    /// The last one first
    list: Vec<Visit>,
    changed: bool,
}

static VISITS: LazyLock<Mutex<Visits>> = LazyLock::new(|| {
    let read = |line: &String| {
        let mut parts = line.splitn(3, '\t');
        Some(Visit { last: parts.next()?.parse().ok()?, count: parts.next()?.parse().ok()?, path: parts.next().filter(|p| p.starts_with('/'))?.into() })
    };
    Mutex::new(Visits { list: read_lines(FILE).iter().filter_map(read).collect(), changed: false })
});

fn visited() -> MutexGuard<'static, Visits> {
    VISITS.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn visits() -> Vec<Visit> {
    visited().list.clone()
}

/// Remembers a folder in which the user has stayed or done something. [`save`] writes it.
pub fn visit(path: &Path, now: i64) {
    // The file has one path in a line
    if path.to_str().is_none_or(|p| p.contains('\n')) {
        return;
    }
    let mut visits = visited();
    let before = visits.list.iter().position(|v| v.path == path).map(|at| visits.list.remove(at));
    let count = before.map_or(0, |v| v.count).saturating_add(1);
    visits.list.insert(0, Visit { path: path.to_path_buf(), count, last: now });
    visits.list.truncate(KEPT);
    visits.changed = true;
}

pub fn forget(path: &Path) {
    let mut visits = visited();
    let before = visits.list.len();
    visits.list.retain(|v| v.path != path);
    visits.changed |= visits.list.len() != before;
}

/// Also when the user does not want folders to be remembered.
pub fn forget_all() {
    *visited() = Visits::default();
    let _ = std::fs::remove_file(config_path(FILE));
}

/// Writes what has changed. Waits for the disk, so it belongs in the background.
pub fn save() {
    let mut visits = visited();
    if std::mem::take(&mut visits.changed) {
        let lines: Vec<_> = visits.list.iter().map(|v| format!("{}\t{}\t{}", v.last, v.count, v.path.display())).collect();
        // Nobody waits for the disk to look at the list
        drop(visits);
        write_lines(FILE, lines);
        let _ = std::fs::set_permissions(config_path(FILE), std::fs::Permissions::from_mode(0o600));
    }
}

/// A visit counts less the longer ago the last one was.
pub fn often(visit: &Visit, now: i64) -> u32 {
    let weight = match (now - visit.last) / 86400 {
        ..=1 => 8,
        2..=7 => 4,
        8..=30 => 2,
        _ => 1,
    };
    visit.count.saturating_mul(weight)
}

// ── Bookmarks ──

/// Next to bookmarks.ini, which stays as older versions know it.
const LABELS: &str = "bookmark-names.ini";

#[derive(Clone, Debug, PartialEq)]
pub struct Label {
    pub path: PathBuf,
    /// Empty for the name of the folder
    pub name: String,
    pub letter: Option<char>,
}

static KNOWN: LazyLock<Mutex<Vec<Label>>> = LazyLock::new(|| {
    let read = |line: &String| {
        let mut parts = line.split('\t');
        Some(Label { path: parts.next()?.into(), name: parts.next()?.into(), letter: parts.next()?.chars().next() })
    };
    Mutex::new(read_lines(LABELS).iter().filter_map(read).collect())
});

pub fn labels() -> Vec<Label> {
    KNOWN.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

pub fn letter_of(labels: &[Label], path: &Path) -> Option<char> {
    labels.iter().find(|l| l.path == path).and_then(|l| l.letter)
}

/// Gives the bookmarks names and letters. A letter that another bookmark has moves over.
pub fn set_labels(fresh: Vec<Label>) {
    let mut all = labels();
    for mut label in fresh {
        label.letter = label.letter.map(capital);
        for other in all.iter_mut().filter(|o| label.letter.is_some() && o.letter == label.letter) {
            other.letter = None;
        }
        all.retain(|o| o.path != label.path);
        all.push(label);
    }
    let is_worth = |l: &&Label| (!l.name.is_empty() || l.letter.is_some()) && is_bookmark(&l.path) && l.path.to_str().is_some_and(|p| !p.contains(['\t', '\n']));
    let line = |l: &Label| format!("{}\t{}\t{}", l.path.display(), l.name.replace('\t', " "), l.letter.map(String::from).unwrap_or_default());
    all.retain(|l| is_worth(&l));
    write_lines(LABELS, all.iter().map(line).collect::<Vec<_>>());
    *KNOWN.lock().unwrap_or_else(|e| e.into_inner()) = all;
}

pub fn capital(letter: char) -> char {
    let mut all = letter.to_uppercase();
    // "ß" would become two letters
    all.next().filter(|_| all.next().is_none()).unwrap_or(letter)
}

// ── Paths that are typed ──

/// Whether the text is a path and not something to look for.
pub fn is_path(text: &str) -> bool {
    text.starts_with('/') || text == "~" || text.starts_with("~/")
}

/// "~/x" from the home folder, "x" from the folder that is open.
pub fn full_path(text: &str, here: &Path) -> PathBuf {
    let path = match text.strip_prefix('~') {
        Some(rest) if is_path(text) => glib::home_dir().join(rest.trim_start_matches('/')),
        _ => here.join(text),
    };
    // Without "." and slashes at the end
    path.components().collect()
}

/// The part of a path that Tab does not change.
pub fn folder_part(text: &str) -> &str {
    &text[..text.rfind('/').map_or(0, |at| at + 1)]
}

/// The text after Tab, and the folders to choose from. `folder` is what its first part leads to. Reads the disk.
pub fn complete(text: &str, folder: &Path, cancel: &Cancel) -> Result<(String, Vec<String>)> {
    let (above, typed) = text.split_at(folder_part(text).len());
    if above.is_empty() && typed == "~" {
        return Ok(("~/".into(), Vec::new()));
    }
    let mut names = Vec::new();
    for entry in entries(&mut open_dir(folder)?) {
        cancel.check()?;
        let (name, kind) = entry?;
        let Ok(name) = name.into_string() else { continue };
        // Links are followed only when their names fit, because each one may lead to a server
        if begins(&name, typed) && (kind == FileType::Directory || kind == FileType::Symlink && folder.join(&name).is_dir()) {
            names.push(name);
        }
    }
    let (typed, names) = agree(typed, names);
    let end = if names.len() == 1 { "/" } else { "" };
    Ok((format!("{above}{typed}{end}"), names))
}

fn same(a: char, b: char) -> bool {
    a == b || a.to_lowercase().eq(b.to_lowercase())
}

/// Hidden folders only after a dot.
fn begins(name: &str, typed: &str) -> bool {
    let mut letters = name.chars();
    name.starts_with('.') <= typed.starts_with('.') && typed.chars().all(|t| letters.next().is_some_and(|l| same(l, t)))
}

/// Goes as far as all names that fit are the same, in the letters of the disk.
pub fn agree(typed: &str, mut names: Vec<String>) -> (String, Vec<String>) {
    names.retain(|n| begins(n, typed));
    names.sort_by_cached_key(|n| n.to_lowercase());
    let text = match &names[..] {
        [] => typed.to_string(),
        [one] => one.clone(),
        [first, rest @ ..] => {
            let common = |other: &String| first.chars().zip(other.chars()).take_while(|(a, b)| same(*a, *b)).count();
            let common = rest.iter().map(common).min().unwrap_or(0);
            if common > typed.chars().count() { first.chars().take(common).collect() } else { typed.to_string() }
        }
    };
    (text, names)
}
