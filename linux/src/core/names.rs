//! Names, sizes, dates and patterns.

use crate::text::{self, t};
use crate::{place, sites};
use gtk::glib;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::sync::RwLock;

/// "340.5 KB", or "340,5 KB" where the language of the program has a comma
pub fn size_text(bytes: i64) -> String {
    decimal(plain_size(bytes))
}

/// The room on a disk, "390 GB" or "7.4 GB": never four digits, and a decimal only where it says something.
/// With the whole disk given it is the number alone, in the unit of the whole.
pub fn space_text(bytes: i64, whole: Option<i64>) -> String {
    const UNITS: [&str; 5] = ["KB", "MB", "GB", "TB", "PB"];
    let (mut size, mut value, mut unit) = (whole.unwrap_or(bytes) as f64 / 1024.0, bytes as f64 / 1024.0, 0);
    while size >= 1000.0 && unit < UNITS.len() - 1 {
        (size, value, unit) = (size / 1024.0, value / 1024.0, unit + 1);
    }
    let digits = usize::from(size < 99.5);
    let text = decimal(format!("{value:.digits$}"));
    if whole.is_some() { text } else { format!("{text} {}", UNITS[unit]) }
}

/// The number as people write it in the language of the program.
pub fn decimal(number: String) -> String {
    if matches!(text::language(), "en" | "ja" | "zh-Hans" | "ko") { number } else { number.replace('.', ",") }
}

/// Always with a dot, for lists that other programs read.
pub fn plain_size(bytes: i64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let (mut value, mut unit) = (bytes as f64, 0);
    while value >= 1024.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    match unit {
        0 => format!("{bytes} B"),
        1 | 2 => format!("{value:.1} {}", UNITS[unit]),
        _ => format!("{value:.2} {}", UNITS[unit]),
    }
}

/// "12 345 678"
pub fn grouped(number: i64) -> String {
    let digits = number.to_string();
    let mut out = String::new();
    for (i, d) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push('\u{a0}');
        }
        out.push(d);
    }
    out
}

fn date(seconds: i64, format: &str) -> String {
    let time = glib::DateTime::from_unix_local(seconds).and_then(|d| d.format(format));
    time.map(|d| d.to_string()).unwrap_or_default()
}

/// "2026-06-24 15:20" in local time
pub fn date_text(seconds: i64) -> String {
    if seconds > 0 { date(seconds, "%Y-%m-%d %H:%M") } else { String::new() }
}

pub fn date_text_long(seconds: i64) -> String {
    date(seconds, "%Y-%m-%d %H:%M:%S")
}

/// "2026-06", the name of a folder for a month
pub fn month_text(seconds: i64) -> String {
    date(seconds, "%Y-%m")
}

/// "1:02:03" or "2:03"
pub fn duration_text(seconds: f64) -> String {
    let s = seconds.max(0.0) as u64;
    if s >= 3600 { format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60) } else { format!("{}:{:02}", s / 60, s % 60) }
}

/// The Latin letter below a mark: "ą" gives "a". Letters that Unicode does not take apart are listed.
fn base_letter(c: char) -> char {
    match c {
        'ł' => 'l',
        'Ł' => 'L',
        'ø' => 'o',
        'Ø' => 'O',
        'đ' => 'd',
        'Đ' => 'D',
        'ı' => 'i',
        _ => glib::normalize(c.encode_utf8(&mut [0; 4]), glib::NormalizeMode::Default).chars().next().unwrap_or(c),
    }
}

/// Adds a key by which plain bytes sort names the way people do: "file2" before "file10", "ą" after "a".
pub fn sort_key(name: &str, out: &mut Vec<u8>) {
    let bytes = name.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_digit() {
            // The length of a number goes first, so a longer one is always bigger
            let run = i + bytes[i..].iter().take_while(|b| b.is_ascii_digit()).count();
            let zeros = bytes[i..run - 1].iter().take_while(|b| **b == b'0').count();
            let digits = &bytes[i + zeros..run];
            out.extend([b'0', 1 + digits.len().min(250) as u8]);
            out.extend(digits);
            if zeros > 0 {
                out.push(1);
            }
            i = run;
        } else if b.is_ascii() {
            out.push(b.to_ascii_lowercase());
            i += 1;
        } else {
            let letter = name[i..].chars().next().unwrap_or(' ');
            i += letter.len_utf8();
            let low = letter.to_lowercase().next().unwrap_or(letter);
            let base = base_letter(low);
            out.extend(base.encode_utf8(&mut [0; 4]).as_bytes());
            if base != low {
                out.push(0xFE); // behind every word that goes on with the plain letter
            }
        }
    }
}

/// The order of files from many folders: first the ones above, then folder by folder, each by name.
pub fn path_key(path: &Path) -> (Vec<u8>, Vec<u8>) {
    let (mut folder, mut name) = (Vec::new(), Vec::new());
    for part in path.parent().into_iter().flat_map(Path::iter) {
        sort_key(&part.to_string_lossy(), &mut folder);
        folder.push(0);
    }
    sort_key(&path.file_name().unwrap_or_default().to_string_lossy(), &mut name);
    (folder, name)
}

pub fn strip_diacritics(text: &str) -> String {
    let normal = glib::normalize(text, glib::NormalizeMode::DefaultCompose);
    // й and ї are letters of their own, so only the Latin alphabet is changed
    let latin = |c: char| matches!(c, '\u{c0}'..='\u{24f}' | '\u{1e00}'..='\u{1eff}');
    normal.chars().filter(|c| !matches!(c, '\u{300}'..='\u{36f}')).map(|c| if latin(c) { base_letter(c) } else { c }).collect()
}

static PLACES: RwLock<Vec<(PathBuf, String)>> = RwLock::new(Vec::new());

/// Folders that have better names than those on the disk, such as servers that are attached.
pub fn set_places(places: Vec<(PathBuf, String)>) {
    *PLACES.write().unwrap() = places;
}

pub fn is_place(path: &Path) -> bool {
    PLACES.read().unwrap().iter().any(|p| p.0 == path)
}

pub fn add_place(path: PathBuf, name: String) {
    if !is_place(&path) {
        PLACES.write().unwrap().push((path, name));
    }
}

/// The folder above, unless this one is the top of a server.
pub fn folder_above(path: &Path) -> Option<PathBuf> {
    match place::of(path) {
        Some(place) => place.above(path),
        None => path.parent().filter(|_| !is_place(path)).map(Path::to_path_buf),
    }
}

/// The name shown for a path: its last part, or the whole path when there is none.
pub fn display_name(path: &Path) -> String {
    if let Some((_, name)) = PLACES.read().unwrap().iter().find(|p| p.0 == path) {
        return name.clone();
    }
    if let Some(place) = place::of(path) {
        let is_top = path == Path::new(place.key());
        return if is_top { place.name() } else { place.title(path.file_name().unwrap_or_default()).into_owned() };
    }
    // The top of a server that is not attached now
    if path.parent().is_some_and(|p| p.ends_with("gvfs"))
        && let Some(address) = sites::address_of(path)
    {
        return sites::host_of(&address).into();
    }
    path.file_name().map_or_else(|| path.display().to_string(), |n| n.to_string_lossy().into_owned())
}

/// A path for people: places have names instead of keys, and servers their addresses.
pub fn readable(path: &Path) -> String {
    if place::of(path).is_none() {
        let Some(address) = sites::address_of(path) else { return path.display().to_string() };
        return glib::Uri::unescape_string(&address, None).map_or(address, Into::into);
    }
    let mut parts: Vec<String> = path.ancestors().filter(|p| !p.as_os_str().is_empty()).map(display_name).collect();
    parts.reverse();
    parts.join(" › ")
}

pub fn exists(path: &Path) -> bool {
    path.symlink_metadata().is_ok()
}

/// "report.pdf" gives "report" and ".pdf", "photos.tar.gz" keeps both endings together.
pub fn split_name(name: &str) -> (&str, &str) {
    let dot = match name.rfind('.') {
        Some(0) | None => return (name, ""),
        Some(dot) => dot,
    };
    match name[..dot].strip_suffix(".tar") {
        Some(stem) if !stem.is_empty() => name.split_at(stem.len()),
        _ => name.split_at(dot),
    }
}

/// "report.pdf" becomes "report (1).pdf", "report (2).pdf" and so on.
pub fn numbered(path: &Path) -> impl Iterator<Item = PathBuf> + '_ {
    let name = path.file_name().unwrap_or_default();
    (1..).map(move |n: u32| {
        let numbered: OsString = match name.to_str() {
            Some(text) => {
                let (stem, ending) = split_name(text);
                format!("{stem} ({n}){ending}").into()
            }
            None => {
                let mut raw = name.to_os_string();
                raw.push(format!(" ({n})"));
                raw
            }
        };
        path.with_file_name(numbered)
    })
}

/// The next number that is free.
pub fn free_name(path: &Path) -> PathBuf {
    numbered(path).find(|p| !exists(p)).unwrap_or_default()
}

/// The path itself when it is free, otherwise the next free name.
pub fn free_path(path: PathBuf) -> PathBuf {
    if exists(&path) { free_name(&path) } else { path }
}

/// What is wrong with a name, if anything.
pub fn name_problem(name: &str) -> Option<&'static str> {
    match name {
        _ if name.contains('/') => Some(t("A name cannot contain “/”.")),
        "" | "." | ".." => Some(t("Invalid name.")),
        _ if name.contains('\0') => Some(t("Invalid name.")),
        _ if name.len() > 255 => Some(t("The name is too long.")),
        _ => None,
    }
}

/// Lower case for searching. Most names are plain ASCII and take the quick way.
pub fn folded(text: &str) -> String {
    if text.is_ascii() { text.to_ascii_lowercase() } else { glib::casefold(text).to_string() }
}

/// "*.jpg", "photo?.png", ">10MB", "<50KB", or a part of a name.
pub enum Pattern {
    Nothing,
    Bigger(i64),
    Smaller(i64),
    Part(String),
    Glob(Vec<char>),
}

impl Pattern {
    /// Filters look for a part of the name, selecting needs the whole.
    pub fn new(text: &str, part_of_name: bool) -> Self {
        let text = text.trim();
        match text.chars().next() {
            None => Pattern::Nothing,
            Some('>') => size_of(&text[1..]).map_or(Pattern::Nothing, Pattern::Bigger),
            Some('<') => size_of(&text[1..]).map_or(Pattern::Nothing, Pattern::Smaller),
            _ if part_of_name && !text.contains(['*', '?']) => Pattern::Part(folded(text)),
            _ => Pattern::Glob(folded(text).chars().collect()),
        }
    }

    pub fn matches(&self, name: &str, size: i64) -> bool {
        match self {
            Pattern::Nothing => false,
            Pattern::Bigger(limit) => size > *limit,
            Pattern::Smaller(limit) => size < *limit,
            Pattern::Part(part) => folded(name).contains(part.as_str()),
            Pattern::Glob(glob) => fits(glob, &folded(name).chars().collect::<Vec<_>>()),
        }
    }
}

/// "10MB", "1,5 GB", "300"
fn size_of(text: &str) -> Option<i64> {
    let text = text.trim().replace(',', ".").to_ascii_uppercase();
    let end = text.find(|c: char| !c.is_ascii_digit() && c != '.').unwrap_or(text.len());
    let number: f64 = text[..end].parse().ok()?;
    let power = match text[end..].trim() {
        "" | "B" => 0,
        "K" | "KB" => 1,
        "M" | "MB" => 2,
        "G" | "GB" => 3,
        "T" | "TB" => 4,
        _ => return None,
    };
    Some((number * 1024f64.powi(power)) as i64)
}

/// Goes back only to the last star, so the time does not explode.
fn fits(glob: &[char], name: &[char]) -> bool {
    let (mut g, mut n, mut star) = (0, 0, None);
    while n < name.len() {
        match glob.get(g) {
            Some('*') => {
                star = Some((g, n));
                g += 1;
            }
            Some(c) if *c == '?' || *c == name[n] => {
                g += 1;
                n += 1;
            }
            _ => match star {
                Some((at, taken)) => {
                    star = Some((at, taken + 1));
                    g = at + 1;
                    n = taken + 1;
                }
                None => return false,
            },
        }
    }
    glob[g..].iter().all(|c| *c == '*')
}
