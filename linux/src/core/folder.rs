//! Folders: fast reading, the rows of a panel and their order.

use crate::log::{self, Area};
use crate::names::{folder_above, readable, sort_key};
use crate::place::{self, Likeness, Place};
use crate::sizes;
use crate::store::tags_in;
use crate::theme::Kind;
use crate::{Cancel, Error, Result, links};
use rustix::fs::{AtFlags, Dir, FileType, Mode, OFlags, Statx, StatxFlags, statx};
use std::borrow::Cow;
use std::cmp::Ordering;
use std::collections::HashMap;
use std::ffi::OsStr;
use std::ops::Range;
use std::os::fd::{AsFd, BorrowedFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicI64, AtomicU8, Ordering::Relaxed};
use std::sync::{Arc, LazyLock};

/// Files from many folders are listed only up to this number.
pub const LIST_LIMIT: usize = 200_000;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[repr(u8)]
pub enum Compared {
    Same,
    OnlyHere,
    Newer,
    Different,
    /// The same text, but with other line ends
    LineEnds,
}

/// What Git says about a file.
#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
#[repr(u8)]
pub enum Mark {
    #[default]
    None,
    Changed,
    New,
    Renamed,
    Conflict,
    /// A folder with changes inside
    Inside,
    Ignored,
}

/// What has to go between this computer and the server of a website.
#[derive(Clone, Copy, PartialEq, Eq, Default, Debug, PartialOrd, Ord)]
#[repr(u8)]
pub enum Way {
    #[default]
    None,
    Down,
    Up,
    /// The user has to decide
    Both,
    /// Never sent
    Skipped,
}

/// One file or folder. Its texts are kept by the folder it was read with.
pub struct Item {
    name: Range<u32>,
    key: Range<u32>,
    /// Where the extension begins in the name, 0 when there is none
    extension: u16,
    /// For files from many folders: which one it is, counted from 1
    place: u32,
    size: AtomicI64,
    pub modified: i64,
    pub mode: u32,
    pub kind: Kind,
    tag: AtomicU8,
    compared: AtomicU8,
    mark: AtomicU8,
    way: AtomicU8,
    /// A copy of it is on a disk, and it was compared
    pub has_copy: bool,
    pub is_folder: bool,
    pub is_link: bool,
    pub is_hidden: bool,
    pub is_parent: bool,
}

impl Item {
    /// Of a folder: below 0 until its contents are counted.
    pub fn size(&self) -> i64 {
        self.size.load(Relaxed)
    }
    pub fn set_size(&self, size: i64) {
        self.size.store(size, Relaxed);
    }
    pub fn tag(&self) -> u8 {
        self.tag.load(Relaxed)
    }
    pub fn set_tag(&self, tag: u8) {
        self.tag.store(tag, Relaxed);
    }
    pub fn mark(&self) -> Mark {
        [Mark::None, Mark::Changed, Mark::New, Mark::Renamed, Mark::Conflict, Mark::Inside, Mark::Ignored][self.mark.load(Relaxed) as usize]
    }
    pub fn set_mark(&self, mark: Mark) {
        self.mark.store(mark as u8, Relaxed);
    }
    pub fn way(&self) -> Way {
        [Way::None, Way::Down, Way::Up, Way::Both, Way::Skipped][self.way.load(Relaxed) as usize]
    }
    pub fn set_way(&self, way: Way) {
        self.way.store(way as u8, Relaxed);
    }
    pub fn compared(&self) -> Compared {
        [Compared::Same, Compared::OnlyHere, Compared::Newer, Compared::Different, Compared::LineEnds][self.compared.load(Relaxed) as usize]
    }
    pub fn set_compared(&self, compared: Compared) {
        self.compared.store(compared as u8, Relaxed);
    }
}

/// What a panel shows. Only sizes and marks change after it was read, so threads can share it.
#[derive(Default)]
pub struct Folder {
    pub path: PathBuf,
    /// Why it could not be read
    pub error: Option<String>,
    pub items: Vec<Item>,
    /// Files from many folders
    pub is_list: bool,
    /// What it is a part of, when it is on no disk
    pub place: Option<Arc<dyn Place>>,
    /// Trying again after a while may help
    pub asks_again: bool,
    texts: Vec<u8>,
    places: Vec<PathBuf>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum By {
    Name,
    Extension,
    Size,
    Modified,
    Kind,
    Mode,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Sort {
    pub by: By,
    pub descending: bool,
    pub folders_first: bool,
}

const LETTERS: [(By, &str); 6] = [(By::Name, "n"), (By::Extension, "e"), (By::Size, "s"), (By::Modified, "m"), (By::Kind, "k"), (By::Mode, "a")];

impl Sort {
    /// As the settings have it: a letter, and a minus when the order is descending.
    pub fn write(self) -> String {
        let letter = LETTERS.iter().find(|l| l.0 == self.by).map_or("", |l| l.1);
        letter.to_string() + if self.descending { "-" } else { "" }
    }

    pub fn read(text: &str, folders_first: bool) -> Option<Sort> {
        let letter = text.trim_end_matches('-');
        let by = LETTERS.iter().find(|l| l.1 == letter)?.0;
        Some(Sort { by, descending: letter != text, folders_first })
    }
}

impl Folder {
    fn new(path: &Path) -> Self {
        Folder { path: path.to_path_buf(), ..Default::default() }
    }

    /// An empty list for files from many folders.
    pub fn new_list(path: &Path) -> Self {
        let mut list = Folder { is_list: true, ..Folder::new(path) };
        list.add_parent();
        list
    }

    /// An empty folder of a place that is on no disk.
    pub fn in_place(path: &Path, has_parent: bool) -> Self {
        let mut folder = Folder { place: place::of(path), ..Folder::new(path) };
        if has_parent {
            folder.add_parent();
        }
        folder
    }

    /// The name as it is on the disk. In a list of subfolders it is the path from the folder of the list.
    pub fn raw_name(&self, item: &Item) -> &OsStr {
        OsStr::from_bytes(&self.texts[item.name.start as usize..item.name.end as usize])
    }

    pub fn name(&self, item: &Item) -> Cow<'_, str> {
        let name = self.raw_name(item);
        self.place.as_ref().map_or_else(|| name.to_string_lossy(), |p| p.title(name))
    }

    pub fn extension(&self, item: &Item) -> &str {
        let bytes = &self.texts[item.name.start as usize + item.extension as usize..item.name.end as usize];
        if item.extension == 0 { "" } else { std::str::from_utf8(bytes).unwrap_or("") }
    }

    fn key(&self, item: &Item) -> &[u8] {
        &self.texts[item.key.start as usize..item.key.end as usize]
    }

    pub fn path_of(&self, item: &Item) -> PathBuf {
        if item.is_parent {
            return if self.is_list { self.path.clone() } else { self.path.parent().unwrap_or(&self.path).to_path_buf() };
        }
        let place = if item.place == 0 { &self.path } else { &self.places[item.place as usize - 1] };
        place.join(self.raw_name(item))
    }

    /// The largest size, to which the bars are drawn.
    pub fn biggest(&self) -> i64 {
        self.items.iter().map(Item::size).max().unwrap_or(0).max(1)
    }

    pub fn find(&self, name: &OsStr) -> Option<usize> {
        self.items.iter().position(|i| self.raw_name(i) == name)
    }

    pub fn is_empty(&self) -> bool {
        self.items.iter().all(|i| i.is_parent)
    }

    fn add_name(&mut self, name: &[u8]) -> Item {
        let start = self.texts.len() as u32;
        self.texts.extend_from_slice(name);
        let end = self.texts.len() as u32;
        sort_key(&String::from_utf8_lossy(name), &mut self.texts);
        let base = name.rsplit(|b| *b == b'/').next().unwrap_or(name);
        Item {
            name: start..end,
            key: end..self.texts.len() as u32,
            extension: 0,
            place: 0,
            size: AtomicI64::new(-1),
            modified: 0,
            mode: 0,
            kind: Kind::Other,
            tag: AtomicU8::new(0),
            compared: AtomicU8::new(0),
            mark: Default::default(),
            way: Default::default(),
            has_copy: false,
            is_folder: false,
            is_link: false,
            is_hidden: base.first() == Some(&b'.'),
            is_parent: false,
        }
    }

    fn add_parent(&mut self) {
        let mut up = self.add_name(b"..");
        (up.is_parent, up.is_folder, up.is_hidden, up.kind) = (true, true, false, Kind::Dir);
        self.items.push(up);
    }

    /// Adds a file to a list. Files of one folder come one after another and share its path.
    pub fn add(&mut self, folder: &Path, name: &OsStr, info: &Info) {
        if self.places.last().is_none_or(|p| p != folder) {
            self.places.push(folder.to_path_buf());
        }
        let mut item = self.add_name(name.as_bytes());
        item.place = self.places.len() as u32;
        describe(&mut item, &self.texts, info);
        self.items.push(item);
    }

    /// Something that is only named, because what is in it is elsewhere.
    pub fn fade_last(&mut self) {
        self.items.iter_mut().last().into_iter().for_each(|i| i.is_hidden = true);
    }

    pub fn mark_last_copied(&mut self) {
        self.items.iter_mut().last().into_iter().for_each(|i| i.has_copy = true);
    }

    /// The same rows, with nothing that a user would see changed.
    pub fn same_as(&self, other: &Folder) -> bool {
        let row = |f: &Folder, i: &Item| (i.modified, i.mode, i.tag(), i.is_link, i.has_copy, if i.is_folder { 0 } else { i.size() }, f.raw_name(i).to_os_string());
        self.items.len() == other.items.len() && self.error == other.error && {
            let mut names: HashMap<_, _> = self.items.iter().map(|i| (self.raw_name(i), i)).collect();
            other.items.iter().all(|i| names.remove(other.raw_name(i)).is_some_and(|mine| row(self, mine) == row(other, i)))
        }
    }

    fn compare(&self, sort: Sort, a: &Item, b: &Item) -> Ordering {
        if a.is_parent != b.is_parent {
            return b.is_parent.cmp(&a.is_parent);
        }
        if a.is_folder != b.is_folder && (sort.folders_first || matches!(sort.by, By::Name | By::Extension)) {
            return b.is_folder.cmp(&a.is_folder);
        }
        let turn = |o: Ordering| if sort.descending { o.reverse() } else { o };
        let by_name = || self.key(a).cmp(self.key(b)).then_with(|| self.raw_name(a).cmp(self.raw_name(b)));
        let main = match sort.by {
            By::Name => return turn(by_name()),
            By::Size => a.size().cmp(&b.size()),
            By::Modified => a.modified.cmp(&b.modified),
            By::Extension => {
                let (x, y) = (self.extension(a), self.extension(b));
                x.bytes().map(|c| c.to_ascii_lowercase()).cmp(y.bytes().map(|c| c.to_ascii_lowercase()))
            }
            By::Kind => a.kind.cmp(&b.kind),
            By::Mode => (a.mode & 0o7777).cmp(&(b.mode & 0o7777)),
        };
        turn(main).then_with(by_name)
    }

    /// Numbers of the rows in the given order.
    pub fn order(&self, sort: Sort) -> Vec<u32> {
        let mut rows: Vec<u32> = (0..self.items.len() as u32).collect();
        // Sizes may change while they are counted, and sorting needs them to stand still
        if sort.by == By::Size {
            let sizes: Vec<i64> = self.items.iter().map(Item::size).collect();
            let by_name = Sort { by: By::Name, descending: false, ..sort };
            rows.sort_unstable_by(|a, b| {
                let (x, y) = (&self.items[*a as usize], &self.items[*b as usize]);
                if x.is_parent != y.is_parent || (sort.folders_first && x.is_folder != y.is_folder) {
                    return self.compare(by_name, x, y);
                }
                let c = sizes[*a as usize].cmp(&sizes[*b as usize]);
                let c = if sort.descending { c.reverse() } else { c };
                c.then_with(|| self.key(x).cmp(self.key(y))).then_with(|| self.raw_name(x).cmp(self.raw_name(y)))
            });
        } else {
            rows.sort_unstable_by(|a, b| self.compare(sort, &self.items[*a as usize], &self.items[*b as usize]));
        }
        rows
    }
}

// ── Reading ──

/// What the disk tells about a file.
#[derive(Clone, Copy, Default)]
pub struct Info {
    pub mode: u32,
    pub size: i64,
    pub modified: i64,
    pub is_link: bool,
}

impl Info {
    pub fn is_folder(&self) -> bool {
        FileType::from_raw_mode(self.mode) == FileType::Directory
    }
}

/// The kernel tells everything about a file in one call; a link takes a second one for what it points to.
pub fn look(folder: BorrowedFd, name: impl rustix::path::Arg + Copy) -> Result<Info> {
    let what = StatxFlags::TYPE | StatxFlags::MODE | StatxFlags::SIZE | StatxFlags::MTIME;
    let quick = AtFlags::STATX_DONT_SYNC | AtFlags::NO_AUTOMOUNT;
    let mut x: Statx = statx(folder, name, quick | AtFlags::SYMLINK_NOFOLLOW, what)?;
    let is_link = FileType::from_raw_mode(x.stx_mode.into()) == FileType::Symlink;
    if is_link && let Ok(target) = statx(folder, name, quick, what) {
        x = target;
    }
    Ok(Info { mode: x.stx_mode.into(), size: x.stx_size as i64, modified: x.stx_mtime.tv_sec, is_link })
}

fn describe(item: &mut Item, texts: &[u8], info: &Info) {
    item.is_link = info.is_link;
    item.mode = info.mode;
    item.modified = info.modified;
    item.is_folder = info.is_folder();
    if item.is_folder {
        item.kind = Kind::Dir;
        return;
    }
    let name = &texts[item.name.start as usize..item.name.end as usize];
    let base = name.iter().rposition(|b| *b == b'/').map_or(0, |at| at + 1);
    if let Some(dot) = name[base..].iter().rposition(|b| *b == b'.')
        && dot > 0
        && base + dot + 1 < name.len()
    {
        item.extension = (base + dot + 1).min(u16::MAX.into()) as u16;
        item.kind = std::str::from_utf8(&name[base + dot + 1..]).map_or(Kind::Other, kind_of_extension);
    } else if info.mode & 0o111 != 0 && FileType::from_raw_mode(info.mode) == FileType::RegularFile {
        item.kind = Kind::Exe;
    }
    item.set_size(info.size);
}

pub fn kind_of(path: &Path) -> Kind {
    path.extension().and_then(OsStr::to_str).map_or(Kind::Other, kind_of_extension)
}

fn kind_of_extension(extension: &str) -> Kind {
    if extension.len() > 12 {
        return Kind::Other;
    }
    match extension.to_ascii_lowercase().as_str() {
        "exe" | "msi" | "bat" | "cmd" | "ps1" | "com" | "sh" | "bash" | "run" | "appimage" | "deb" | "rpm" | "snap" | "flatpak" | "flatpakref" | "bin" | "apk" => Kind::Exe,
        "jpg" | "jpeg" | "png" | "bmp" | "gif" | "webp" | "ico" | "svg" | "tif" | "tiff" | "heic" | "heif" | "avif" | "jfif" | "xcf" | "raw" | "cr2" | "cr3" | "nef" | "arw"
        | "dng" | "orf" | "rw2" | "raf" | "psd" | "icns" => Kind::Img,
        "pdf" => Kind::Pdf,
        "doc" | "docx" | "odt" | "rtf" => Kind::Doc,
        "epub" | "mobi" | "prc" | "azw" | "azw3" => Kind::Book,
        "xls" | "xlsx" | "csv" | "ods" | "ppt" | "pptx" | "odp" => Kind::Sheet,
        "zip" | "rar" | "7z" | "tar" | "gz" | "bz2" | "xz" | "zst" | "lz" | "lzma" | "tgz" | "tbz" | "tbz2" | "txz" | "tzst" | "iso" | "cab" | "lha" | "lzh" | "cpio" | "dmg" => {
            Kind::Zip
        }
        "mp3" | "flac" | "wav" | "ogg" | "oga" | "opus" | "m4a" | "aac" | "wma" | "aiff" | "aif" | "caf" => Kind::Audio,
        "mp4" | "mkv" | "avi" | "mov" | "webm" | "wmv" | "m4v" | "3gp" | "mts" | "m2ts" | "mpg" | "mpeg" | "ogv" => Kind::Video,
        "c" | "cc" | "cs" | "py" | "js" | "ts" | "jsx" | "tsx" | "json" | "xml" | "html" | "css" | "sql" | "yml" | "yaml" | "cpp" | "h" | "hpp" | "java" | "go" | "rs" | "rb"
        | "php" | "lua" | "pl" | "vue" | "kt" | "swift" | "m" => Kind::Code,
        "txt" | "md" | "ini" | "log" | "cfg" | "conf" | "env" | "toml" | "srt" | "vtt" | "ass" | "ssa" | "sub" => Kind::Text,
        "lnk" | "url" | "desktop" => Kind::Link,
        _ => Kind::Other,
    }
}

/// Opens a folder for reading its entries.
pub fn open_dir(path: &Path) -> Result<Dir> {
    let fd = rustix::fs::open(path, OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty())?;
    Ok(Dir::new(fd)?)
}

/// Entries of a folder without "." and "..", with their type.
pub fn entries(dir: &mut Dir) -> impl Iterator<Item = Result<(std::ffi::CString, FileType)>> + '_ {
    // Some file systems leave the type to stat, so it is asked for there
    let mut unknown = Vec::new();
    std::iter::from_fn(move || {
        loop {
            match dir.read() {
                Some(Ok(e)) if matches!(e.file_name().to_bytes(), b"." | b"..") => {}
                Some(Ok(e)) if e.file_type() == FileType::Unknown => unknown.push(e.file_name().to_owned()),
                Some(Ok(e)) => return Some(Ok((e.file_name().to_owned(), e.file_type()))),
                Some(Err(e)) => return Some(Err(e.into())),
                None => {
                    let name = unknown.pop()?;
                    let stat = dir.fd().and_then(|fd| rustix::fs::statat(fd, &name, AtFlags::SYMLINK_NOFOLLOW));
                    let kind = stat.map_or(FileType::Unknown, |s| FileType::from_raw_mode(s.st_mode));
                    return Some(Ok((name, kind)));
                }
            }
        }
    })
}

/// Large folders are described by several threads, because most of the time goes to asking about each file.
const SHARE: usize = 2000;
/// Asking the system for this number reads several files, so it is done once.
static THREADS: LazyLock<usize> = LazyLock::new(|| std::thread::available_parallelism().map_or(1, |n| n.get().min(4)));

fn describe_all(items: &mut [Item], texts: &[u8], fd: BorrowedFd, cancel: &Cancel) {
    let work = |part: &mut [Item]| {
        for (n, item) in part.iter_mut().enumerate() {
            if n % 256 == 0 && cancel.is_set() {
                return;
            }
            let name = OsStr::from_bytes(&texts[item.name.start as usize..item.name.end as usize]);
            // A file that is gone meanwhile stays as a name without a date
            describe(item, texts, &look(fd, name).unwrap_or_default());
        }
    };
    let threads = (items.len() / SHARE + 1).min(*THREADS);
    let share = items.len().div_ceil(threads).max(1);
    std::thread::scope(|scope| {
        let mut parts = items.chunks_mut(share);
        let own = parts.next();
        for part in parts {
            scope.spawn(move || work(part));
        }
        if let Some(own) = own {
            work(own);
        }
    });
}

impl Folder {
    /// Reads a folder. An error is kept in it, and the way up is there also when nothing can be read.
    pub fn read(path: &Path, hidden: bool, cancel: &Cancel) -> Folder {
        let mut folder = Folder::new(path);
        if folder_above(path).is_some() {
            folder.add_parent();
        }
        if let Err(e) = folder.fill(hidden, cancel) {
            unread(path, &e);
            folder.error = Some(e.to_string());
        }
        folder
    }

    fn fill(&mut self, hidden: bool, cancel: &Cancel) -> Result<()> {
        let mut dir = open_dir(&self.path)?;
        let first = self.items.len();
        let is_shown = |name: &[u8]| hidden && !matches!(name, b"." | b"..") || name[0] != b'.';
        if let Some(list) = links::list(&self.path, dir.fd()?, cancel) {
            for (name, info) in list.iter().filter(|(name, _)| is_shown(name.to_bytes())) {
                let mut item = self.add_name(name.to_bytes());
                describe(&mut item, &self.texts, info);
                self.items.push(item);
            }
        } else {
            while let Some(entry) = dir.read() {
                let entry = entry?;
                let name = entry.file_name().to_bytes();
                if is_shown(name) && !cancel.is_set() {
                    let item = self.add_name(name);
                    self.items.push(item);
                }
            }
            describe_all(&mut self.items[first..], &self.texts, dir.fd()?, cancel);
        }
        self.add_tags();
        sizes::add_known(self);
        Ok(())
    }

    pub fn add_tags(&self) {
        let tags = tags_in(&self.path);
        if !tags.is_empty() {
            for item in &self.items {
                item.set_tag(tags.get(&self.path_of(item)).copied().unwrap_or(0));
            }
        }
    }

    /// Chosen files from many folders in one list, by their paths from the folder. Those that are missing are left out.
    pub fn of_files<P: AsRef<Path>>(path: &Path, files: impl IntoIterator<Item = P>) -> Folder {
        let mut list = Folder::new_list(path);
        for file in files {
            if let Ok(info) = look(rustix::fs::CWD, &path.join(&file)) {
                list.add(path, file.as_ref().as_os_str(), &info);
            }
        }
        list.add_tags();
        list
    }

    /// All files of a folder and its subfolders in one list. Links to folders are neither followed nor listed.
    pub fn read_flat(path: &Path, hidden: bool, cancel: &Cancel) -> Folder {
        let mut list = Folder::new_list(path);
        let mut folders = std::collections::VecDeque::from([PathBuf::new()]);
        while let Some(at) = folders.pop_front() {
            let mut dir = match open_dir(&path.join(&at)) {
                Ok(dir) => dir,
                Err(e) => {
                    if at.as_os_str().is_empty() {
                        unread(path, &e);
                        list.error = Some(e.to_string());
                    }
                    continue;
                }
            };
            let names: Vec<_> = links::inside(&path.join(&at), &mut dir).into_iter().flatten().filter(|(n, _)| hidden || n.to_bytes()[0] != b'.').collect();
            let Ok(fd) = dir.fd() else { continue };
            for (name, kind) in names {
                if cancel.is_set() || list.items.len() > LIST_LIMIT {
                    return list;
                }
                let relative = at.join(OsStr::from_bytes(name.to_bytes()));
                if kind == FileType::Directory {
                    folders.push_back(relative);
                    continue;
                }
                let info = look(fd.as_fd(), &name).unwrap_or_default();
                if !info.is_folder() {
                    let mut item = list.add_name(relative.as_os_str().as_bytes());
                    describe(&mut item, &list.texts, &info);
                    list.items.push(item);
                }
            }
        }
        list.add_tags();
        list
    }
}

/// How the files of two folders differ.
#[derive(Default, PartialEq, Debug)]
pub struct Differences {
    pub only_left: usize,
    pub only_right: usize,
    pub different: usize,
    /// Files that only their content tells apart, by their numbers
    pub open: Vec<(u32, u32)>,
    /// Folders that are on both sides; what is in them was not compared
    pub folders: usize,
    /// A part of an archive has no sums of its files, so only their sizes and times were compared
    pub by_time: bool,
}

impl Differences {
    pub fn is_none(&self) -> bool {
        self.only_left + self.only_right + self.different == 0
    }
}

/// Marks what differs between two folders.
pub fn compare(left: &Folder, right: &Folder) -> Differences {
    clear_compared(left);
    clear_compared(right);
    let mut count = Differences::default();
    let mut there: HashMap<&OsStr, (usize, &Item)> = right.items.iter().enumerate().filter(|(_, i)| !i.is_parent).map(|(n, i)| (right.raw_name(i), (n, i))).collect();
    let has_mark = |folder: &Folder, item: &Item| folder.place.as_ref().is_some_and(|p| p.mark_of(&folder.path_of(item)).is_some());
    let is_on_disk = |folder: &Folder| folder.place.is_none();
    for (n, a) in left.items.iter().enumerate().filter(|(_, i)| !i.is_parent) {
        let Some((m, b)) = there.remove(left.raw_name(a)) else {
            a.set_compared(Compared::OnlyHere);
            count.only_left += 1;
            continue;
        };
        if a.is_folder && b.is_folder {
            count.folders += 1;
            continue;
        }
        let marks = [has_mark(left, a), has_mark(right, b)];
        if !a.is_folder && !b.is_folder && (marks[0] || is_on_disk(left)) && (marks[1] || is_on_disk(right)) && marks != [false; 2] {
            count.open.push((n as u32, m as u32));
            continue;
        }
        let is_one_kind = a.is_folder == b.is_folder;
        let has_place = !is_on_disk(left) || !is_on_disk(right);
        count.by_time |= has_place && is_one_kind;
        // Archives keep the time of a clock and not where it was, so an hour more or less is only summer
        let is_shifted = has_place && a.size() == b.size() && same_time((a.modified - b.modified).abs(), 3600);
        if is_one_kind && (is_shifted || same_time_and_size(a.modified, a.size(), b.modified, b.size())) {
            continue;
        }
        let is_newer = |this: &Item, other: &Item| is_one_kind && this.modified > other.modified && !same_time(this.modified, other.modified);
        let mark = |this: &Item, other: &Item| this.set_compared(if is_newer(this, other) { Compared::Newer } else { Compared::Different });
        mark(a, b);
        mark(b, a);
        count.different += 1;
    }
    there.values().for_each(|(_, i)| i.set_compared(Compared::OnlyHere));
    count.only_right = there.len();
    count
}

/// Compares the files that `compare` has left open by what is in them. A file that cannot be read counts as different.
pub fn compare_contents(left: &Folder, right: &Folder, open: &[(u32, u32)], cancel: &Cancel) -> Vec<Likeness> {
    let look = |(a, b): &(u32, u32)| {
        let [a, b] = [left.path_of(&left.items[*a as usize]), right.path_of(&right.items[*b as usize])];
        let mark = |folder: &Folder, path: &Path| folder.place.as_ref().and_then(|p| p.mark_of(path));
        match (mark(left, &a), mark(right, &b)) {
            (Some(x), Some(y)) => Ok(if x == y { Likeness::Same } else { Likeness::Different }),
            (Some(_), None) => left.place.as_ref().map_or(Ok(Likeness::Different), |p| p.compare(&a, &b, cancel)),
            _ => right.place.as_ref().map_or(Ok(Likeness::Different), |p| p.compare(&b, &a, cancel)),
        }
    };
    open.iter().take_while(|_| !cancel.is_set()).map(|pair| look(pair).unwrap_or(Likeness::Different)).collect()
}

pub fn clear_compared(folder: &Folder) {
    folder.items.iter().for_each(|i| i.set_compared(Compared::Same));
}

/// FAT keeps time in steps of 2 seconds.
pub fn same_time(a: i64, b: i64) -> bool {
    a.abs_diff(b) <= 2
}

pub fn same_time_and_size(time_a: i64, size_a: i64, time_b: i64, size_b: i64) -> bool {
    size_a == size_b && same_time(time_a, time_b)
}

/// "rwxr-xr--"
pub fn mode_text(mode: u32) -> String {
    let mut text: Vec<u8> = (0..9).map(|i| if mode & (0o400 >> i) != 0 { b"rwxrwxrwx"[i] } else { b'-' }).collect();
    for (bit, at, letter) in [(0o4000, 2, b's'), (0o2000, 5, b's'), (0o1000, 8, b't')] {
        if mode & bit != 0 {
            text[at] = if text[at] == b'x' { letter } else { letter.to_ascii_uppercase() };
        }
    }
    String::from_utf8(text).unwrap_or_default()
}

/// Shared between the panel and the threads that count sizes.
pub type SharedFolder = Arc<Folder>;

/// That a folder is not there any more, the panel says itself.
fn unread(path: &Path, why: &Error) {
    if !matches!(why, Error::Io(e) if e.kind() == std::io::ErrorKind::NotFound) {
        log::problem(Area::Other, Some(path), None, why);
    }
}

/// For errors that belong to a file: its path and the reason. They go into the problem log too.
pub fn with_path(path: &Path, error: Error) -> String {
    with_paths(path, None, error)
}

/// With the place where the file should have come to.
pub fn with_paths(path: &Path, to: Option<&Path>, error: Error) -> String {
    log::file(path, to, &error);
    format!("{}\n{error}", readable(path))
}
