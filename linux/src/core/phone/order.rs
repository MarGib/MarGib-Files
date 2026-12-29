//! Where copies go: folders by date or as on the phone, and names that are safe on the computer.

use super::Item;
use super::choice::{Kind, kind_of};
use super::date;
use gtk::glib;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Folders {
    /// 2026/2026-07
    #[default]
    YearAndMonth,
    /// 2026-07
    Month,
    Year,
    AsOnPhone,
    None,
    /// As on the phone, from the folder in `base` on; for files copied from a panel
    Below,
}

/// Those that the window offers, with their names in the journal
pub const FOLDERS: [(Folders, &str); 5] =
    [(Folders::YearAndMonth, "year-month"), (Folders::Month, "month"), (Folders::Year, "year"), (Folders::AsOnPhone, "phone"), (Folders::None, "none")];

/// The order in the folder with the copies. The names of its folders are chosen once, in the language of that day.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct Order {
    pub folders: Folders,
    /// Names of the folders for photos and for films, when they are kept apart
    pub apart: Option<(String, String)>,
    /// For files without a date that can be believed
    pub no_date: String,
    pub base: String,
    /// Files with a taken name that go to the Trash when the new one is here, as the user has said
    pub replaces: bool,
}

impl Order {
    /// For the journal: the work goes on in the same order.
    pub fn to_text(&self) -> String {
        if self.folders == Folders::Below {
            return ["below", &self.base, if self.replaces { "replace" } else { "" }].join("\t");
        }
        let folders = FOLDERS.iter().find(|f| f.0 == self.folders).map_or("", |f| f.1);
        let (photos, films) = self.apart.as_ref().map_or(("", ""), |(p, f)| (p, f));
        [folders, &self.no_date, photos, films].join("\t")
    }

    pub fn from_text(text: &str) -> Self {
        let mut words = text.split('\t');
        if let Some(rest) = text.strip_prefix("below\t") {
            let (base, replaces) = rest.split_once('\t').unwrap_or((rest, ""));
            return Order::below(base, replaces == "replace");
        }
        let folders = words.next().and_then(|w| FOLDERS.iter().find(|f| f.1 == w)).map(|f| f.0).unwrap_or_default();
        let mut word = || words.next().unwrap_or_default().to_string();
        let no_date = word();
        let apart = Some((word(), word())).filter(|(p, f)| !p.is_empty() && !f.is_empty());
        Order { folders, apart, no_date, ..Default::default() }
    }

    pub fn below(base: &str, replaces: bool) -> Self {
        Order { folders: Folders::Below, base: base.into(), replaces, ..Default::default() }
    }

    /// The folder of a copy. `date` is known only when the whole file is here.
    pub fn folder(&self, item: &Item, date: Option<i64>, belongs_to_film: bool) -> PathBuf {
        let mut path = PathBuf::new();
        if let Some((photos, films)) = &self.apart {
            path.push(if belongs_to_film { films } else { photos });
        }
        let formats: &[&str] = match self.folders {
            Folders::YearAndMonth => &["%Y", "%Y-%m"],
            Folders::Month => &["%Y-%m"],
            Folders::Year => &["%Y"],
            Folders::None => return path,
            // All photos together have no folders
            Folders::Below if self.base == super::place::MEDIA => return path,
            Folders::AsOnPhone | Folders::Below => {
                let folder = item.folder();
                path.extend(folder.strip_prefix(&self.base).unwrap_or(folder).split('/').filter(|n| !n.is_empty()).map(safe_name));
                return path;
            }
        };
        match date.and_then(|d| glib::DateTime::from_unix_local(d).ok()) {
            Some(date) => path.extend(formats.iter().filter_map(|f| date.format(f).ok())),
            None => path.push(&self.no_date),
        }
        path
    }

    /// The folder for films in a target that was used before. Each version of the program and each language had its own name.
    pub fn films_in(target: &Path) -> Option<&'static str> {
        ["Filmy", "Videos", "Wideo", "Films"].into_iter().find(|name| target.join(name).is_dir())
    }

    /// A folder that was used before keeps its order: the older version made only months.
    pub fn found_in(target: &Path) -> Option<Folders> {
        let is_month = |n: &str| n.len() == 7 && n.as_bytes()[4] == b'-' && n[..4].parse::<u32>().is_ok() && n[5..].parse::<u32>().is_ok();
        let is_year = |n: &str| n.len() == 4 && n.parse::<u32>().is_ok_and(|y| (1990..2200).contains(&y));
        let names: Vec<String> = std::fs::read_dir(target).ok()?.flatten().filter_map(|e| e.file_name().into_string().ok()).collect();
        if names.iter().any(|n| n.is_ascii() && is_month(n)) {
            return Some(Folders::Month);
        }
        let year = names.iter().find(|n| is_year(n))?;
        let has_months = std::fs::read_dir(target.join(year)).ok()?.flatten().any(|e| e.file_name().to_str().is_some_and(|n| n.is_ascii() && is_month(n)));
        Some(if has_months { Folders::YearAndMonth } else { Folders::Year })
    }
}

/// The first date that can be believed: written by the camera, in the name, of the file.
pub fn date_of(item: &Item, content: Option<i64>) -> Option<i64> {
    content.or_else(|| date::of_name(item.name())).or_else(|| Some(item.modified).filter(|d| date::is_likely(*d)))
}

/// A name from another device is only a name, never a way to another folder. Disks for Windows know fewer signs.
pub fn safe_name(name: &str) -> String {
    let name: String = name.chars().map(|c| if c.is_control() || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') { '_' } else { c }).collect();
    let name = name.trim_end_matches(['.', ' ']);
    if name.is_empty() { "_".into() } else { name.into() }
}

/// Whether a file is a film by itself. What belongs to a photo goes with the photo.
pub fn is_film(item: &Item, unit: &[&Item]) -> bool {
    kind_of(item.name()) != Some(Kind::Photo) && !unit.iter().any(|i| kind_of(i.name()) == Some(Kind::Photo))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_and_names() {
        let item = Item { path: "Internal storage/DCIM/Camera/../a:b.jpg".into(), size: 1, modified: 0 };
        let july = glib::DateTime::from_local(2026, 7, 14, 10, 0, 0.0).unwrap().to_unix();
        let order = |folders| Order { folders, no_date: "No date".into(), ..Default::default() };
        for (folders, path) in [(Folders::YearAndMonth, "2026/2026-07"), (Folders::Month, "2026-07"), (Folders::Year, "2026"), (Folders::None, "")] {
            assert_eq!(order(folders).folder(&item, Some(july), false), PathBuf::from(path));
        }
        assert_eq!(order(Folders::Year).folder(&item, None, false), PathBuf::from("No date"));
        assert_eq!(order(Folders::AsOnPhone).folder(&item, None, false), PathBuf::from("Internal storage/DCIM/Camera/_"));
        let apart = Order { apart: Some(("Photos".into(), "Videos".into())), ..order(Folders::Year) };
        assert_eq!(apart.folder(&item, Some(july), true), PathBuf::from("Videos/2026"));
        assert_eq!(Order::from_text(&apart.to_text()), apart);
        let below = Order::below("Internal storage/DCIM", true);
        assert_eq!(below.folder(&item, None, false), PathBuf::from("Camera/_"));
        assert_eq!(Order::from_text(&below.to_text()), below);
        assert_eq!(["a:b.jpg", "..", "x. ", "\u{1}"].map(safe_name), ["a_b.jpg", "_", "x", "_"]);
    }

    #[test]
    fn a_folder_for_films_in_another_language_is_used() {
        let target = std::env::temp_dir().join(format!("margib-films-{}", std::process::id()));
        std::fs::create_dir_all(target.join("Photos")).unwrap();
        assert_eq!(Order::films_in(&target), None);
        std::fs::create_dir(target.join("Wideo")).unwrap();
        assert_eq!(Order::films_in(&target), Some("Wideo"));
        std::fs::remove_dir_all(&target).unwrap();
    }
}
