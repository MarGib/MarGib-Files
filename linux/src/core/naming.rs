//! New names from the preview: a file together with those that belong to it, and ideas for a name.

use crate::files;
use crate::folder::kind_of;
use crate::history::{self, Step};
use crate::names::{display_name, split_name};
use crate::subtitles;
use crate::text::t;
use crate::theme::Kind;
use crate::{Error, Result, positions, sizes, store};
use std::ffi::OsString;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};

const RAW: [&str; 10] = ["dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "raw", "srw"];
const PHOTO: [&str; 4] = ["jpg", "jpeg", "heic", "heif"];
/// What programs and phones write next to a photo about it
const NOTES: [&str; 2] = ["aae", "xmp"];

/// Files that belong to this one and lose their meaning when only it gets another name: subtitles of a film, changes
/// made on a phone, the photo from the same shot as a raw one, and the film of a live photo.
pub fn companions(path: &Path) -> Vec<PathBuf> {
    let ending = ending(path);
    let kind = kind_of(path);
    let mut found = if kind == Kind::Video { subtitles::beside(path) } else { Vec::new() };
    let is = |list: &[&str], e: &str| list.contains(&e);
    let wanted: Vec<&str> = match ending.as_str() {
        "mov" => [&PHOTO[..], &NOTES].concat(),
        e if is(&RAW, e) => [&PHOTO[..], &NOTES].concat(),
        e if is(&PHOTO, e) => [&RAW[..], &NOTES, &["mov"]].concat(),
        _ if kind == Kind::Img => NOTES.to_vec(),
        _ => return found,
    };
    let (Some(folder), Some(stem)) = (path.parent(), path.file_stem()) else { return found };
    let mut others: Vec<PathBuf> =
        std::fs::read_dir(folder).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.file_stem() == Some(stem) && wanted.contains(&self::ending(p).as_str())).collect();
    others.sort();
    // A film without a photo next to it has no notes either
    if ending == "mov" && !others.iter().any(|p| is(&PHOTO, &self::ending(p))) {
        others.clear();
    }
    found.extend(others);
    found
}

fn ending(path: &Path) -> String {
    path.extension().unwrap_or_default().to_string_lossy().to_lowercase()
}

/// The same file under another stem. What follows the old stem stays, such as ".pl.srt".
pub fn with_stem(path: &Path, old_stem: &str, stem: &str) -> PathBuf {
    let name = path.file_name().unwrap_or_default().as_bytes();
    let mut new = OsString::from(stem).into_vec();
    new.extend_from_slice(name.get(old_stem.len()..).unwrap_or_default());
    path.with_file_name(OsString::from_vec(new))
}

/// What is typed, without spaces around it and without the ending that stands beside the field.
pub fn clean(typed: &str, ending: &str) -> String {
    let typed = typed.trim();
    let long = ending.len();
    let has_it = long > 1 && typed.len() > long && typed.is_char_boundary(typed.len() - long) && typed[typed.len() - long..].eq_ignore_ascii_case(ending);
    if has_it { typed[..typed.len() - long].trim_end().to_string() } else { typed.to_string() }
}

pub struct Given {
    /// To undo it in the preview
    pub number: u64,
    pub to: PathBuf,
}

/// Gives a file and its companions another stem in one step of undo. When one name is taken, nothing changes.
pub fn rename(path: &Path, stem: &str, companions: &[PathBuf]) -> Result<Given> {
    let name = display_name(path);
    let old = split_name(&name).0.to_string();
    let plan: Vec<(PathBuf, PathBuf)> = std::iter::once(path).chain(companions.iter().map(PathBuf::as_path)).map(|p| (p.to_path_buf(), with_stem(p, &old, stem))).collect();
    if plan.iter().any(|(from, to)| crate::names::exists(to) && !files::is_same_file(from, to)) {
        return Err(taken());
    }
    let mut done: Vec<(PathBuf, PathBuf)> = Vec::new();
    for (from, to) in plan {
        // The system itself refuses a name that was taken in this very moment
        if let Err(e) = files::rename(&from, &to) {
            for (from, to) in done.iter().rev() {
                let _ = files::rename(to, from);
            }
            return Err(e);
        }
        done.push((from, to));
    }
    done.iter().for_each(|(from, to)| moved(from, to));
    let to = done[0].1.clone();
    let steps = done.into_iter().map(|(from, to)| Step::Moved { from, to }).collect();
    Ok(Given { number: history::record(format!("{}: {name}", t("Rename")), steps), to })
}

fn taken() -> Error {
    std::io::Error::from(rustix::io::Errno::EXIST).into()
}

pub fn is_taken(e: &Error) -> bool {
    matches!(e, Error::Io(e) if e.kind() == std::io::ErrorKind::AlreadyExists)
}

/// What the program remembers by the path follows the file.
pub fn moved(from: &Path, to: &Path) {
    store::move_tags(from, to);
    positions::moved(from, to);
    sizes::forget_in(from);
}

/// What is known about a file for a new name.
#[derive(Default, Clone, Debug)]
pub struct Known {
    pub title: String,
    pub artist: String,
    pub track: u32,
    /// "2026-07-14"
    pub day: String,
}

/// At most three ideas. `before` is the name given last.
pub fn ideas(kind: Kind, known: &Known, before: &str, now: &str) -> Vec<String> {
    let mut list = Vec::new();
    if matches!(kind, Kind::Audio | Kind::Book) {
        if !known.title.is_empty() && !known.artist.is_empty() {
            list.push(format!("{} - {}", known.artist, known.title));
        }
        if !known.title.is_empty() && known.track > 0 {
            list.push(format!("{:02} {}", known.track, known.title));
        }
    } else {
        list.extend(following(before));
        list.push(known.day.clone());
    }
    let mut list: Vec<String> = list.into_iter().map(|n| safe(&n)).filter(|n| !n.is_empty() && n != now).collect();
    list.dedup();
    list.truncate(3);
    list
}

/// "Kreta 01" after "Kreta", and "Kreta 02" after "Kreta 01". The number keeps its zeros.
pub fn following(name: &str) -> Option<String> {
    if name.is_empty() {
        return None;
    }
    let digits = name.bytes().rev().take_while(u8::is_ascii_digit).count();
    let (stem, number) = name.split_at(name.len() - digits);
    if digits == 0 || digits > 9 {
        return Some(format!("{name} 01"));
    }
    let next = number.parse::<u64>().ok()? + 1;
    Some(format!("{stem}{next:0digits$}"))
}

/// Signs that some disks do not take become a dash.
fn safe(name: &str) -> String {
    let name: String = name.chars().map(|c| if c.is_control() || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') { '-' } else { c }).collect();
    name.trim_matches([' ', '.']).chars().take(120).collect()
}

/// A free name that begins like the wanted one: "Kreta 2".
pub fn free_stem(path: &Path, stem: &str, companions: &[PathBuf]) -> String {
    let name = display_name(path);
    let old = split_name(&name).0;
    let is_free = |stem: &str| std::iter::once(path).chain(companions.iter().map(PathBuf::as_path)).all(|p| !crate::names::exists(&with_stem(p, old, stem)));
    (2..10_000).map(|n| format!("{stem} {n}")).find(|s| is_free(s)).unwrap_or_else(|| stem.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::history::Direction;
    use std::fs;

    fn place(name: &str, files: &[&str]) -> PathBuf {
        let at = std::env::temp_dir().join(format!("margib-naming-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        files.iter().for_each(|f| fs::write(at.join(f), f).unwrap());
        at
    }

    fn list(at: &Path) -> Vec<String> {
        let mut names: Vec<String> = fs::read_dir(at).unwrap().flatten().map(|e| e.file_name().into_string().unwrap()).collect();
        names.sort();
        names
    }

    fn names(paths: &[PathBuf]) -> Vec<String> {
        paths.iter().map(|p| display_name(p)).collect()
    }

    #[test]
    fn what_belongs_together() {
        let at = place("pairs", &["1.jpg", "1.mp3", "2.mov", "2.srt", "3.dng", "3.JPG", "3.xmp", "3b.jpg", "4.heic", "4.mov", "4.aae", "5.mp4", "5.pl.srt", "5.srt", "5x.srt"]);
        assert!(companions(&at.join("1.jpg")).is_empty());
        assert_eq!(names(&companions(&at.join("2.mov"))), ["2.srt"]);
        assert_eq!(names(&companions(&at.join("3.dng"))), ["3.JPG", "3.xmp"]);
        assert_eq!(names(&companions(&at.join("4.heic"))), ["4.aae", "4.mov"]);
        assert_eq!(names(&companions(&at.join("4.mov"))), ["4.aae", "4.heic"]);
        assert_eq!(names(&companions(&at.join("5.mp4"))), ["5.srt", "5.pl.srt"]);
        fs::remove_dir_all(at).unwrap();
    }

    #[test]
    fn renames_together_and_comes_back_in_one_step() {
        let at = place("together", &["a.dng", "a.jpg", "film.mp4", "film.pl.srt", "taken.srt"]);
        let photo = at.join("a.dng");
        let given = rename(&photo, "Zażółć 🌊", &companions(&photo)).unwrap();
        assert_eq!(list(&at), ["Zażółć 🌊.dng", "Zażółć 🌊.jpg", "film.mp4", "film.pl.srt", "taken.srt"]);
        assert_eq!(history::last(Direction::Undo), Some(given.number));
        assert!(history::run(Direction::Undo).1);
        assert_eq!(list(&at), ["a.dng", "a.jpg", "film.mp4", "film.pl.srt", "taken.srt"]);
        assert_eq!(history::last(Direction::Redo), Some(given.number));

        // One taken name stops all of them
        fs::write(at.join("b.pl.srt"), "other").unwrap();
        let film = at.join("film.mp4");
        assert!(is_taken(&rename(&film, "b", &companions(&film)).err().unwrap()));
        assert_eq!(fs::read_to_string(at.join("b.pl.srt")).unwrap(), "other");
        assert_eq!(free_stem(&film, "b", &companions(&film)), "b 2");
        assert!(film.exists());
        // Only the size of a letter
        rename(&film, "Film", &companions(&film)).unwrap();
        assert!(at.join("Film.pl.srt").exists());
        fs::remove_dir_all(at).unwrap();
    }

    #[test]
    fn ideas_for_names() {
        assert_eq!(following("Kreta").as_deref(), Some("Kreta 01"));
        assert_eq!(following("Kreta 09").as_deref(), Some("Kreta 10"));
        assert_eq!(following("IMG_0999").as_deref(), Some("IMG_1000"));
        let song = Known { title: "Nocny prom".into(), artist: "AC/DC".into(), track: 7, day: String::new() };
        assert_eq!(ideas(Kind::Audio, &song, "x 1", "track_07"), ["AC-DC - Nocny prom", "07 Nocny prom"]);
        let photo = Known { day: "2026-07-14".into(), ..Known::default() };
        assert_eq!(ideas(Kind::Img, &photo, "Kreta 01", "IMG_1"), ["Kreta 02", "2026-07-14"]);
        assert!(ideas(Kind::Img, &Known::default(), "", "IMG_1").is_empty());
        assert_eq!(clean(" Kreta.MP4 ", ".mp4"), "Kreta");
        assert_eq!(clean("Kreta.jpg", ".mp4"), "Kreta.jpg");
        assert_eq!(clean(".mp4", ".mp4"), ".mp4");
    }
}
