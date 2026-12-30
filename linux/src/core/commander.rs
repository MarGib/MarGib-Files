//! Favourite folders and servers from the settings of Total Commander. Its files are only read, and passwords are left out.

use crate::disks::mounts;
use crate::sites::{Site, clean_host, usual_port};
use crate::{Error, Result};
use gtk::glib;
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};

const LARGEST: u64 = 4 << 20;
const MOST: usize = 5000;

pub fn read(path: &Path) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    std::fs::File::open(path)?.take(LARGEST + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > LARGEST {
        return Err(Error::Io(std::io::ErrorKind::FileTooLarge.into()));
    }
    Ok(bytes)
}

/// What Windows uses for the language.
pub fn page_of(language: &str) -> &'static str {
    match language {
        "pl" | "cs" => "CP1250",
        "uk" => "CP1251",
        "ja" => "CP932",
        "zh-Hans" => "GB18030",
        "ko" => "CP949",
        _ => "CP1252",
    }
}

/// The mark of UTF-8. Total Commander puts it also in front of single values.
const UTF8: &[u8] = b"\xef\xbb\xbf";

pub fn text_of(bytes: &[u8], page: &str) -> String {
    let convert = |bytes: &[u8], page: &str| glib::convert(bytes, "UTF-8", page).ok().and_then(|(text, _)| String::from_utf8(text.to_vec()).ok());
    if bytes.starts_with(b"\xff\xfe") || bytes.starts_with(b"\xfe\xff") {
        return convert(bytes, "UTF-16").unwrap_or_default();
    }
    if let Some(text) = bytes.strip_prefix(UTF8).and_then(|rest| std::str::from_utf8(rest).ok()) {
        return text.to_string();
    }
    let read = |part: &[u8]| match part.strip_prefix(UTF8) {
        Some(rest) => String::from_utf8_lossy(rest).into_owned(),
        None if part.is_ascii() => String::from_utf8_lossy(part).into_owned(),
        None => convert(part, page).unwrap_or_else(|| String::from_utf8_lossy(part).into_owned()),
    };
    let mut text = String::with_capacity(bytes.len());
    for line in bytes.split_inclusive(|b| *b == b'\n') {
        let value = line.iter().position(|b| *b == b'=').map_or(0, |at| at + 1);
        text.push_str(&read(&line[..value]));
        text.push_str(&read(&line[value..]));
    }
    text
}

type Section<'a> = HashMap<String, &'a str>;

/// Sections and keys in small letters; of two with one name the first counts.
fn sections(text: &str) -> HashMap<String, Section<'_>> {
    let mut all: HashMap<String, Section> = HashMap::new();
    let mut now = None;
    for line in text.lines().map(str::trim) {
        if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            now = Some(name.to_lowercase());
            all.entry(name.to_lowercase()).or_default();
        } else if let (Some((key, value)), Some(section)) = (line.split_once('='), now.as_ref().and_then(|n| all.get_mut(n))) {
            let key = key.trim().to_lowercase();
            if !line.starts_with(';') && key != "password" {
                section.entry(key).or_insert(value.trim());
            }
        }
    }
    all
}

pub fn has(text: &str, section: &str) -> bool {
    sections(text).contains_key(section)
}

/// The other file that holds the section, as it is written there.
pub fn redirect(text: &str, section: &str) -> Option<String> {
    sections(text).get(section)?.get("redirectsection").map(|p| p.to_string())
}

// ── Folders ──

#[derive(Clone, Debug, PartialEq)]
pub struct Favourite {
    pub name: String,
    /// As in Windows
    pub path: String,
    pub letter: Option<char>,
}

/// Folders of the menu, and names of what is no folder: commands, programs, plugins and unknown variables.
pub fn favourites(text: &str, variables: &[(&str, &str)]) -> (Vec<Favourite>, Vec<String>) {
    let all = sections(text);
    let (mut taken, mut left_out) = (Vec::<Favourite>::new(), Vec::new());
    let Some(menu) = all.get("dirmenu") else { return (taken, left_out) };
    let mut numbers: Vec<u32> = menu.keys().filter_map(|k| k.strip_prefix("menu")?.parse().ok()).collect();
    numbers.sort_unstable();
    numbers.dedup();
    let mut above: Vec<String> = Vec::new();
    for number in numbers.into_iter().take(MOST) {
        let Some(title) = menu.get(&format!("menu{number}")) else { continue };
        match title.strip_prefix('-') {
            Some("") => continue,
            Some(rest) if rest.starts_with('-') => {
                above.pop();
                continue;
            }
            Some(submenu) => {
                above.push(name_and_letter(submenu).0);
                continue;
            }
            None => {}
        }
        let (name, letter) = name_and_letter(title);
        let Some(path) = menu.get(&format!("cmd{number}")).and_then(|c| folder_of(c, variables)) else {
            left_out.push(name);
            continue;
        };
        let letter = letter.filter(|l| above.is_empty() && taken.iter().all(|t| t.letter != Some(*l)));
        taken.push(Favourite { name: above.iter().map(String::as_str).chain([name.as_str()]).collect::<Vec<_>>().join(" › "), path, letter });
    }
    (taken, left_out)
}

/// "&Work" is "Work" with the letter W, "&&" is "&".
fn name_and_letter(title: &str) -> (String, Option<char>) {
    let (mut name, mut letter) = (String::new(), None);
    let mut rest = title.chars().peekable();
    while let Some(c) = rest.next() {
        match rest.peek() {
            Some(next) if c == '&' => {
                if *next != '&' && letter.is_none() {
                    letter = Some(crate::places::capital(*next));
                }
                name.push(*next);
                rest.next();
            }
            _ => name.push(c),
        }
    }
    (name, letter)
}

/// The folder of a command like `cd "D:\My files"`.
fn folder_of(command: &str, variables: &[(&str, &str)]) -> Option<String> {
    let (cd, rest) = command.split_once(char::is_whitespace)?;
    if !cd.eq_ignore_ascii_case("cd") {
        return None;
    }
    let mut path = String::new();
    for (n, part) in rest.trim().trim_matches('"').split('%').enumerate() {
        match variables.iter().find(|v| n % 2 == 1 && v.0.eq_ignore_ascii_case(part)) {
            Some((_, value)) => path.push_str(value),
            None if n % 2 == 1 => return None,
            None => path.push_str(part),
        }
    }
    let is_disk = path.starts_with(|c: char| c.is_ascii_alphabetic()) && path.get(1..3) == Some(":\\");
    let is_share = path.strip_prefix("\\\\").is_some_and(|rest| !rest.is_empty() && !rest.starts_with('\\'));
    if !is_disk && !is_share {
        return None;
    }
    if path.len() > 3 {
        path.truncate(path.trim_end_matches('\\').len().max(3));
    }
    Some(path)
}

/// Disks in a format of Windows that are attached now.
pub fn disks() -> Vec<PathBuf> {
    mounts().into_iter().filter(|m| matches!(m.kind.as_str(), "ntfs" | "ntfs3" | "fuseblk" | "exfat" | "vfat")).map(|m| m.point).collect()
}

/// The same folder on a disk of Windows that is attached here, when only one of them has it. Asks the disks.
pub fn attached(path: &str, disks: &[PathBuf]) -> Option<PathBuf> {
    let inside = path.get(3..).filter(|p| path.get(1..3) == Some(":\\") && !p.is_empty())?.replace('\\', "/");
    let mut found = disks.iter().map(|d| d.join(&inside)).filter(|p| p.is_dir());
    found.next().filter(|_| found.next().is_none())
}

// ── Servers ──

pub fn servers(text: &str) -> Vec<Site> {
    let all = sections(text);
    let Some(names) = all.get("connections") else { return Vec::new() };
    let mut numbers: Vec<(u32, &str)> = names.iter().filter_map(|(n, name)| Some((n.parse().ok()?, *name))).collect();
    numbers.sort_unstable();
    numbers.into_iter().take(MOST).filter_map(|(_, name)| server(name, all.get(&name.to_lowercase())?)).collect()
}

fn server(name: &str, section: &Section) -> Option<Site> {
    let get = |key: &str| section.get(key).copied().unwrap_or_default();
    let (scheme, rest) = get("host").split_once("://").unwrap_or(("ftp", get("host")));
    let protocol = match scheme.to_ascii_lowercase().as_str() {
        "sftp" => "SFTP",
        "ftps" | "ftpes" => "FTPS",
        "ftp" => "FTP",
        _ => return None,
    };
    let (address, inside) = rest.split_at(rest.find('/').unwrap_or(rest.len()));
    // An address of IPv6 has colons of its own
    let (host, port) = match address.rsplit_once(':') {
        Some((host, port)) if host.ends_with(']') || !host.contains(':') => (host, port.parse().ok().filter(|p| *p > 0)),
        _ => (address, None),
    };
    let folder = if get("directory").is_empty() { inside } else { get("directory") };
    Some(Site {
        name: name.to_string(),
        protocol: protocol.to_string(),
        host: clean_host(host)?,
        port: port.unwrap_or(usual_port(protocol)),
        user: if get("anonymous") == "1" { "anonymous" } else { get("username") }.to_string(),
        folder: if folder.is_empty() || folder.starts_with('/') { folder.to_string() } else { format!("/{folder}") },
        keeps_password: false,
    })
}

/// Adds servers that are not in the list yet, and tells how many. A name that is taken gets a number.
pub fn add_servers(sites: &mut Vec<Site>, fresh: Vec<Site>) -> usize {
    let before = sites.len();
    for mut site in fresh {
        let is_same = |s: &Site| (&s.protocol, &s.host, s.port, &s.user, &s.folder) == (&site.protocol, &site.host, site.port, &site.user, &site.folder);
        if sites.iter().any(is_same) {
            continue;
        }
        let is_taken = |name: &str| sites.iter().any(|s| s.name == name);
        if is_taken(&site.name) {
            site.name = (2..).map(|n| format!("{} ({n})", site.name)).find(|n| !is_taken(n)).unwrap_or_default();
        }
        sites.push(site);
    }
    sites.len() - before
}
