//! The files that a preview goes through: all of one kind, in the order of the panel. The order is made once, so a file
//! that gets another name stays where it was, and "next" never leaves anything out.

use crate::folder::{Folder, Item, SharedFolder};
use crate::names::display_name;
use crate::theme::Kind;
use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};

/// Kinds that are looked through one after another. The other files have no list.
pub fn is_media(kind: Kind) -> bool {
    matches!(kind, Kind::Img | Kind::Video | Kind::Audio | Kind::Book | Kind::Pdf)
}

pub struct Entry {
    /// Stays the same as long as the preview is open
    pub id: u32,
    pub path: PathBuf,
    /// Its place in the folder that the album was made of. A file that came later has none.
    pub item: Option<u32>,
    pub size: i64,
    pub modified: i64,
    /// Somebody else has removed it while it was shown
    pub is_gone: bool,
}

pub struct Album {
    pub folder: SharedFolder,
    /// None: every file
    pub kind: Option<Kind>,
    entries: Vec<Entry>,
    now: usize,
    /// All of this kind, when only the selected ones are in the album
    rest: Option<Vec<u32>>,
    /// Everything that was ever seen in the folder. What is not among it is new.
    known: HashSet<OsString>,
    last_id: u32,
}

impl Album {
    /// `rows` are the files as the panel shows them, `selected` those that are selected in it, `current` the opened one.
    pub fn new(folder: SharedFolder, rows: &[u32], selected: &[u32], current: u32) -> Album {
        let kind = Some(folder.items[current as usize].kind).filter(|k| is_media(*k));
        let mut rows: Vec<u32> = rows.iter().copied().filter(|n| belongs(kind, &folder.items[*n as usize])).collect();
        let chosen: Vec<u32> = selected.iter().copied().filter(|n| belongs(kind, &folder.items[*n as usize])).collect();
        let is_part = kind.is_some() && chosen.len() > 1 && chosen.contains(&current);
        if !is_part && !rows.contains(&current) {
            rows = vec![current];
        }
        let known = if folder.place.is_none() { folder.items.iter().map(|i| folder.raw_name(i).to_os_string()).collect() } else { HashSet::new() };
        let mut album = Album { folder, kind, entries: Vec::new(), now: 0, rest: None, known, last_id: 0 };
        album.entries = if is_part { &chosen } else { &rows }.iter().map(|n| album.entry_of(*n)).collect();
        album.rest = is_part.then_some(rows);
        album.renumber();
        album.now = album.entries.iter().position(|e| e.item == Some(current)).unwrap_or(0);
        album
    }

    fn entry_of(&self, n: u32) -> Entry {
        let item = &self.folder.items[n as usize];
        Entry { id: 0, path: self.folder.path_of(item), item: Some(n), size: item.size(), modified: item.modified, is_gone: false }
    }

    fn renumber(&mut self) {
        for entry in self.entries.iter_mut().filter(|e| e.id == 0) {
            self.last_id += 1;
            entry.id = self.last_id;
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn now(&self) -> usize {
        self.now
    }

    pub fn current(&self) -> Option<&Entry> {
        self.entries.get(self.now)
    }

    pub fn get(&self, n: usize) -> Option<&Entry> {
        self.entries.get(n)
    }

    pub fn find(&self, path: &Path) -> Option<usize> {
        self.entries.iter().position(|e| e.path == path)
    }

    /// Only the selected files are in it.
    pub fn is_part(&self) -> bool {
        self.rest.is_some()
    }

    /// The place after or before the current one. There is nothing after the end.
    pub fn beside(&self, forward: bool) -> Option<usize> {
        if forward { Some(self.now + 1).filter(|n| *n < self.entries.len()) } else { self.now.checked_sub(1) }
    }

    pub fn go(&mut self, n: usize) {
        self.now = n.min(self.entries.len().saturating_sub(1));
    }

    /// From the selected files to all of them. Those with a new name keep it.
    pub fn show_all(&mut self) {
        let Some(rows) = self.rest.take() else { return };
        let id = self.current().map(|e| e.id);
        let mut old = std::mem::take(&mut self.entries);
        let mut all = Vec::with_capacity(rows.len());
        for n in rows {
            match old.iter().position(|e| e.item == Some(n)) {
                Some(at) => all.push(old.remove(at)),
                None => all.push(self.entry_of(n)),
            }
        }
        all.append(&mut old);
        self.entries = all;
        self.renumber();
        self.now = self.entries.iter().position(|e| Some(e.id) == id).unwrap_or(0);
    }

    /// The file keeps its place under its new name.
    pub fn rename(&mut self, from: &Path, to: &Path) -> Option<usize> {
        let n = self.find(from)?;
        self.entries[n].path = to.to_path_buf();
        self.entries[n].is_gone = false;
        if let Some(name) = self.name_of(to) {
            self.known.insert(name.to_os_string());
        }
        Some(n)
    }

    /// Takes a file out. The next one is current then, or the one before it at the end.
    pub fn remove(&mut self, n: usize) -> Option<Entry> {
        if n >= self.entries.len() {
            return None;
        }
        let entry = self.entries.remove(n);
        if n < self.now || self.now == self.entries.len() {
            self.now = self.now.saturating_sub(1);
        }
        Some(entry)
    }

    /// Puts a file back that was taken out.
    pub fn put_back(&mut self, n: usize, entry: Entry) -> usize {
        let n = n.min(self.entries.len());
        self.entries.insert(n, entry);
        self.now = n;
        n
    }

    /// The name of a file as its folder in the panel has it.
    pub fn name_of<'a>(&self, path: &'a Path) -> Option<&'a OsStr> {
        path.strip_prefix(&self.folder.path).ok().map(Path::as_os_str)
    }

    /// The panel has read the folder again: files that are gone leave, new ones come to the end. True when anything changed.
    pub fn update(&mut self, folder: &Folder, rows: &[u32]) -> bool {
        if folder.path != self.folder.path || folder.is_list != self.folder.is_list || folder.place.is_some() || folder.error.is_some() {
            return false;
        }
        let there: HashSet<&OsStr> = folder.items.iter().map(|i| folder.raw_name(i)).collect();
        let id = self.current().map(|e| e.id);
        let root = self.folder.path.clone();
        let (before, mut is_new) = (self.entries.len(), false);
        self.entries.retain_mut(|e| {
            let is_there = e.path.strip_prefix(&root).is_ok_and(|n| there.contains(n.as_os_str()));
            is_new |= e.is_gone == is_there;
            e.is_gone = !is_there;
            is_there || Some(e.id) == id
        });
        for n in rows {
            let item = &folder.items[*n as usize];
            if self.known.insert(folder.raw_name(item).to_os_string()) && self.rest.is_none() && belongs(self.kind, item) {
                self.entries.push(Entry { id: 0, path: folder.path_of(item), item: None, size: item.size(), modified: item.modified, is_gone: false });
                is_new = true;
            }
        }
        self.renumber();
        self.now = self.entries.iter().position(|e| Some(e.id) == id).unwrap_or(0);
        is_new || before != self.entries.len()
    }

    /// The name for the list, and the subfolder it lies in when the files come from many folders.
    pub fn title(&self, n: usize) -> (String, String) {
        let Some(entry) = self.entries.get(n) else { return Default::default() };
        let folder = self.name_of(&entry.path).map(Path::new).and_then(Path::parent).filter(|_| self.folder.is_list);
        (display_name(&entry.path), folder.map(|f| f.to_string_lossy().into_owned()).unwrap_or_default())
    }
}

fn belongs(kind: Option<Kind>, item: &Item) -> bool {
    !item.is_folder && !item.is_parent && kind.is_none_or(|k| k == item.kind)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Cancel;
    use crate::folder::{By, Sort};
    use std::fs;

    const SORT: Sort = Sort { by: By::Name, descending: false, folders_first: true };

    struct Place(PathBuf);

    impl Place {
        fn new(name: &str, files: &[&str]) -> Place {
            let place = Place(std::env::temp_dir().join(format!("margib-album-{name}-{}", std::process::id())));
            let _ = fs::remove_dir_all(&place.0);
            fs::create_dir_all(&place.0).unwrap();
            files.iter().for_each(|f| fs::write(place.0.join(f), f).unwrap());
            place
        }

        fn read(&self) -> (SharedFolder, Vec<u32>) {
            let folder = Folder::read(&self.0, false, &Cancel::default());
            let rows = folder.order(SORT);
            (folder.into(), rows)
        }

        fn album(&self, current: &str, selected: &[&str]) -> Album {
            let (folder, rows) = self.read();
            let find = |name: &str| folder.find(OsStr::new(name)).unwrap() as u32;
            let selected: Vec<u32> = selected.iter().map(|s| find(s)).collect();
            let current = find(current);
            Album::new(folder, &rows, &selected, current)
        }
    }

    impl Drop for Place {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn names(album: &Album) -> Vec<String> {
        (0..album.len()).map(|n| album.title(n).0).collect()
    }

    #[test]
    fn goes_only_through_one_kind_and_stops_at_the_end() {
        let place = Place::new("kinds", &["a.jpg", "b.mp4", "c.png", "d.txt", "e.heic"]);
        let mut album = place.album("c.png", &["c.png"]);
        assert_eq!(names(&album), ["a.jpg", "c.png", "e.heic"]);
        assert_eq!((album.now(), album.beside(true), album.beside(false)), (1, Some(2), Some(0)));
        album.go(2);
        assert_eq!(album.beside(true), None);
        assert_eq!(names(&place.album("d.txt", &[])).len(), 5);
    }

    #[test]
    fn thirty_new_names_leave_nothing_out() {
        let files: Vec<String> = (0..30).map(|n| format!("IMG_{n:02}.jpg")).collect();
        let place = Place::new("names", &files.iter().map(String::as_str).collect::<Vec<_>>());
        let mut album = place.album("IMG_00.jpg", &[]);
        let mut seen = Vec::new();
        for n in 0..30 {
            let old = album.current().unwrap().path.clone();
            seen.push(display_name(&old));
            // Names that would go to the other end of the sorted folder
            let new = place.0.join(format!("{}.jpg", 99 - n));
            fs::rename(&old, &new).unwrap();
            album.rename(&old, &new);
            let (folder, rows) = place.read();
            album.update(&folder, &rows);
            album.go(album.beside(true).unwrap_or(n));
        }
        assert_eq!(seen, files);
        assert_eq!(album.len(), 30);
    }

    #[test]
    fn new_files_come_last_and_lost_ones_leave() {
        let place = Place::new("update", &["b.jpg", "c.jpg", "d.jpg"]);
        let mut album = place.album("c.jpg", &[]);
        fs::write(place.0.join("a.jpg"), "a").unwrap();
        fs::remove_file(place.0.join("b.jpg")).unwrap();
        fs::remove_file(place.0.join("c.jpg")).unwrap();
        let (folder, rows) = place.read();
        assert!(album.update(&folder, &rows));
        // The shown one keeps its place, so there is a way on from it
        assert_eq!(names(&album), ["c.jpg", "d.jpg", "a.jpg"]);
        assert!(album.current().unwrap().is_gone);
        assert!(!album.update(&folder, &rows));
    }

    #[test]
    fn selected_files_and_all_of_them() {
        let place = Place::new("part", &["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.mp4"]);
        let mut album = place.album("d.jpg", &["b.jpg", "d.jpg", "e.mp4"]);
        assert_eq!(names(&album), ["b.jpg", "d.jpg"]);
        let to = place.0.join("z.jpg");
        album.rename(&place.0.join("b.jpg"), &to);
        album.show_all();
        assert_eq!(names(&album), ["a.jpg", "z.jpg", "c.jpg", "d.jpg"]);
        assert_eq!(album.now(), 3);
        // The cursor outside of the selected ones means all
        assert_eq!(place.album("a.jpg", &["b.jpg", "d.jpg"]).len(), 4);
    }

    #[test]
    fn a_file_taken_out_comes_back_to_its_place() {
        let place = Place::new("trash", &["a.jpg", "b.jpg", "c.jpg"]);
        let mut album = place.album("c.jpg", &[]);
        let entry = album.remove(2).unwrap();
        assert_eq!((album.now(), album.len()), (1, 2));
        album.put_back(2, entry);
        assert_eq!((names(&album), album.now()), (vec!["a.jpg".to_string(), "b.jpg".into(), "c.jpg".into()], 2));
    }
}
