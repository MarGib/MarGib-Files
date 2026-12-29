//! ZIP archives: packing, looking inside, unpacking.

use crate::codepage::CodePage;
use crate::disks::space;
use crate::files::write_whole;
use crate::folder::{open_dir, with_path};
use crate::names::{exists, free_path, size_text, sort_key};
use crate::text::{language, system_language, tf};
use crate::{Cancel, Error, Result, fail, links, sizes};
use gtk::glib;
use rustix::fs::FileType;
use rustix::io::Errno;
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::fs::{File, Metadata};
use std::io::{BufReader, BufWriter, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf};
use zip::result::ZipError;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, DateTime, System, ZipArchive, ZipWriter};

const CHUNK: usize = 1 << 18;

fn error_of(e: ZipError) -> Error {
    match e {
        ZipError::Io(e) => Error::Io(e),
        e => Error::Text(e.to_string()),
    }
}

/// The nearest folder that holds everything on the list.
pub fn common_folder(paths: &[PathBuf]) -> PathBuf {
    let mut folders = paths.iter().map(|p| p.parent().unwrap_or(p));
    let mut common = folders.next().unwrap_or(Path::new("/"));
    for folder in folders {
        while !folder.starts_with(common) {
            common = common.parent().unwrap_or(Path::new("/"));
        }
    }
    common.to_path_buf()
}

// ── Packing ──

struct Packing<'a> {
    zip: ZipWriter<BufWriter<&'a mut File>>,
    /// Disk and number of the archive itself, which may grow inside of a packed folder
    own: (u64, u64),
    skipped: Vec<String>,
    cancel: &'a Cancel,
    buffer: Vec<u8>,
}

/// Packs files and folders, also from different places. They lie side by side in the archive; those that share
/// a name keep their folders. Gives back what had to be left out, with the reason.
pub fn pack(paths: &[PathBuf], target: &Path, cancel: &Cancel) -> Result<Vec<String>> {
    // The same file can be listed twice, once by itself and once inside a chosen folder
    let all: HashSet<&Path> = paths.iter().map(PathBuf::as_path).collect();
    let mut seen = HashSet::new();
    let chosen: Vec<PathBuf> = paths.iter().filter(|p| !p.ancestors().skip(1).any(|up| all.contains(up)) && seen.insert(p.as_path())).cloned().collect();
    let common = common_folder(&chosen);
    let mut count: HashMap<&OsStr, usize> = HashMap::new();
    for path in &chosen {
        *count.entry(path.file_name().unwrap_or_default()).or_default() += 1;
    }
    let mut size = 0;
    for path in &chosen {
        match sizes::of_tree(path, cancel) {
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            // It counts what is in folders, and nothing for a file
            tree => size += tree.unwrap_or(0) as u64 + path.symlink_metadata().map_or(0, |m| if m.is_file() { m.len() } else { 0 }),
        }
    }
    cancel.expect(size);
    let mut skipped = Vec::new();
    write_whole(target, |file| {
        let info = file.metadata()?;
        let zip = ZipWriter::new(BufWriter::with_capacity(CHUNK, file)).set_auto_large_file();
        let mut work = Packing { zip, own: (info.dev(), info.ino()), skipped: Vec::new(), cancel, buffer: vec![0; CHUNK] };
        for path in &chosen {
            let name = path.file_name().unwrap_or_default();
            let name = if count[name] > 1 { path.strip_prefix(&common).unwrap_or(path) } else { Path::new(name) };
            work.add(path, &name.to_string_lossy(), true)?;
        }
        skipped = work.skipped;
        Ok(work.zip.finish().map_err(error_of)?.flush()?)
    })?;
    Ok(skipped)
}

/// Files that are compressed already would only take time.
fn is_compressed(name: &str) -> bool {
    const ENDINGS: &[&str] = &[
        "zip", "7z", "rar", "gz", "tgz", "xz", "txz", "bz2", "zst", "deb", "rpm", "jar", "apk", "jpg", "jpeg", "png", "gif", "webp", "heic", "avif", "mp3", "m4a", "aac", "ogg",
        "opus", "flac", "mp4", "m4v", "mov", "mkv", "webm", "avi", "docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "mgenc", "ncenc",
    ];
    name.rsplit_once('.').is_some_and(|(_, end)| ENDINGS.iter().any(|e| end.eq_ignore_ascii_case(e)))
}

/// ZIP keeps the local time, from the year 1980 on.
fn time_of(seconds: i64) -> DateTime {
    let time = glib::DateTime::from_unix_local(seconds).ok();
    time.and_then(|t| DateTime::from_date_and_time(t.year() as u16, t.month() as u8, t.day_of_month() as u8, t.hour() as u8, t.minute() as u8, t.second() as u8).ok())
        .unwrap_or_default()
}

impl Packing<'_> {
    /// Leaves one file out and goes on.
    fn skip(&mut self, path: &Path, why: Error) -> Result<()> {
        self.skipped.push(with_path(path, why));
        Ok(())
    }

    /// An error ends the packing; a file that cannot be read is only left out.
    fn add(&mut self, path: &Path, name: &str, may_be_link: bool) -> Result<()> {
        self.cancel.check()?;
        let info = match path.symlink_metadata() {
            Ok(info) => info,
            Err(e) => return self.skip(path, e.into()),
        };
        if (info.dev(), info.ino()) == self.own {
            return Ok(());
        }
        let options = SimpleFileOptions::default().last_modified_time(time_of(info.mtime())).unix_permissions(info.mode() & 0o777).system(System::Unix);
        // A link of a server looks like a folder
        let link = if may_be_link { links::target(path) } else { Ok(None) };
        let link = match link {
            Ok(link) => link.filter(|_| !info.is_file()),
            Err(e) => return self.skip(path, e),
        };
        if info.is_dir() && link.is_none() {
            return self.add_folder(path, name, options);
        }
        if let Some(link) = link.map(Ok).or_else(|| info.is_symlink().then(|| std::fs::read_link(path).map_err(Error::from))) {
            let result = link.and_then(|to| self.zip.add_symlink(name, to.to_string_lossy(), options).map_err(error_of));
            return self.note(path, result);
        }
        if !info.is_file() {
            return self.skip(path, Errno::OPNOTSUPP.into());
        }
        self.add_file(path, name, options, &info)
    }

    /// What the disk of the archive refuses ends everything, the rest concerns one file.
    fn note(&mut self, path: &Path, result: Result<()>) -> Result<()> {
        match result {
            Err(Error::Text(why)) => self.skip(path, Error::Text(why)),
            result => result,
        }
    }

    fn add_folder(&mut self, path: &Path, name: &str, options: SimpleFileOptions) -> Result<()> {
        let result = self.zip.add_directory(name, options).map_err(error_of);
        self.note(path, result)?;
        let mut inside: Vec<_> = match open_dir(path).and_then(|mut dir| links::inside(path, &mut dir).into_iter().collect::<Result<Vec<_>>>()) {
            Ok(names) => names.into_iter().map(|(n, kind)| (OsStr::from_bytes(n.to_bytes()).to_os_string(), Vec::new(), kind)).collect(),
            Err(e) => return self.skip(path, e),
        };
        inside.iter_mut().for_each(|(name, key, _)| sort_key(&name.to_string_lossy(), key));
        inside.sort_by(|a, b| a.1.cmp(&b.1));
        for (child, _, kind) in inside {
            self.add(&path.join(&child), &format!("{name}/{}", child.to_string_lossy()), kind == FileType::Symlink)?;
        }
        Ok(())
    }

    fn add_file(&mut self, path: &Path, name: &str, options: SimpleFileOptions, info: &Metadata) -> Result<()> {
        let mut source = match File::open(path) {
            Ok(file) => file,
            Err(e) => return self.skip(path, e.into()),
        };
        let method = if is_compressed(name) { CompressionMethod::Stored } else { CompressionMethod::Deflated };
        // The large form of the entry has to be chosen before the size is known for sure
        let options = options.compression_method(method).large_file(info.size() > 0xf000_0000);
        let started = self.zip.start_file(name, options).map_err(error_of);
        if started.is_err() {
            return self.note(path, started);
        }
        loop {
            self.cancel.check()?;
            match source.read(&mut self.buffer) {
                Ok(0) => return Ok(()),
                Ok(n) => {
                    self.zip.write_all(&self.buffer[..n])?;
                    self.cancel.advance(n);
                }
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                // Half of a file must not look like the whole
                Err(e) => {
                    self.zip.abort_file().map_err(error_of)?;
                    return self.skip(path, e.into());
                }
            }
        }
    }
}

// ── Reading ──

pub struct Entry {
    pub index: usize,
    pub name: String,
    pub size: i64,
    pub packed: i64,
    pub is_folder: bool,
}

#[derive(Default)]
pub struct Unpacked {
    /// What was not there before; not what lies in a folder that is in it already
    pub made: HashSet<PathBuf>,
    /// Why something was left out
    pub skipped: Vec<String>,
}

impl Unpacked {
    fn make_folders(&mut self, folder: &Path) -> Result<()> {
        let first = folder.ancestors().take_while(|f| !exists(f)).last().map(Path::to_path_buf);
        std::fs::create_dir_all(folder)?;
        first.into_iter().for_each(|f| self.add(f));
        Ok(())
    }

    fn add(&mut self, place: PathBuf) {
        if !place.ancestors().any(|a| self.made.contains(a)) {
            self.made.insert(place);
        }
    }
}

pub struct Archive {
    zip: ZipArchive<BufReader<File>>,
    names: Vec<String>,
}

/// The names of all entries. Those without the mark of Unicode are read in one code page for the whole archive.
fn names_of(zip: &ZipArchive<BufReader<File>>) -> Vec<String> {
    let entries: Vec<_> = (0..zip.len()).map(|i| zip.by_index_data(i).ok()).collect();
    let mut names = Vec::with_capacity(entries.len());
    let mut old = Vec::new();
    for entry in &entries {
        let Some(entry) = entry else {
            names.push(String::new());
            continue;
        };
        let raw = entry.name_raw();
        let name = entry.name().map_or_else(|_| String::from_utf8_lossy(raw).into_owned(), |n| n.into_owned());
        // Many programs write Unicode and forget to mark it
        names.push(match std::str::from_utf8(raw) {
            _ if raw.is_ascii() || !CodePage::is_last(&name, raw) => name,
            Ok(unicode) => unicode.into(),
            Err(_) => {
                old.push((names.len(), raw));
                name
            }
        });
    }
    if !old.is_empty() {
        let raw: Vec<_> = old.iter().map(|o| o.1).collect();
        let page = CodePage::of(&raw, &[system_language(), language()]);
        old.iter().for_each(|(at, raw)| names[*at] = page.read(raw));
    }
    // Some programs for Windows write their own separator
    for (name, entry) in names.iter_mut().zip(&entries) {
        if name.contains('\\') && entry.as_ref().is_some_and(|e| e.system() != System::Unix) {
            *name = name.replace('\\', "/");
        }
    }
    names
}

/// The path below the folder of unpacking, or None for one that leads out of it, a known trick of harmful archives.
fn safe_path(name: &str) -> Option<PathBuf> {
    let mut path = PathBuf::new();
    for part in name.split('/') {
        match part {
            "" | "." => {}
            ".." => return None,
            _ if part.contains('\0') => return None,
            _ => path.push(part),
        }
    }
    (path != Path::new("")).then_some(path)
}

/// Whether a link lying at `at` stays inside the folder of unpacking.
fn stays_inside(at: &Path, target: &Path) -> bool {
    let mut depth = at.components().count() as i64 - 1;
    target.components().all(|part| {
        match part {
            Component::Normal(_) => depth += 1,
            Component::ParentDir => depth -= 1,
            Component::CurDir => {}
            _ => return false,
        }
        depth >= 0
    })
}

impl Archive {
    pub fn open(path: &Path) -> Result<Self> {
        let file = File::open(path)?;
        match ZipArchive::new(BufReader::with_capacity(CHUNK, file)) {
            Ok(zip) => Ok(Archive { names: names_of(&zip), zip }),
            Err(ZipError::Io(e)) if e.raw_os_error().is_some() => Err(e.into()),
            Err(_) => fail("This is not a ZIP archive."),
        }
    }

    /// Everything inside, in the order of names.
    pub fn entries(&self) -> Vec<Entry> {
        let mut list: Vec<(Vec<u8>, Entry)> = (0..self.zip.len())
            .filter_map(|index| {
                let e = self.zip.by_index_data(index).ok()?;
                let name = self.names[index].clone();
                let mut key = Vec::new();
                sort_key(&name, &mut key);
                let is_folder = name.ends_with('/');
                Some((key, Entry { index, name, size: e.size() as i64, packed: e.compressed_size() as i64, is_folder }))
            })
            .collect();
        list.sort_by(|a, b| a.0.cmp(&b.0));
        list.into_iter().map(|(_, e)| e).collect()
    }

    /// Unpacks everything or only some entries. Existing files stay: new ones get a free name next to them.
    /// Gives back what had to be left out, with the reason.
    pub fn unpack(&mut self, folder: &Path, only: Option<&HashSet<usize>>, cancel: &Cancel) -> Result<Unpacked> {
        let chosen: Vec<usize> = (0..self.zip.len()).filter(|i| only.is_none_or(|o| o.contains(i))).collect();
        let needed = chosen.iter().filter_map(|i| self.zip.by_index_data(*i).ok()).fold(0u64, |all, e| all.saturating_add(e.size()));
        cancel.expect(needed);
        let mut done = Unpacked::default();
        done.make_folders(folder)?;
        if let Some(space) = space(folder).filter(|s| (s.free as u64) < needed) {
            let _ = std::fs::remove_dir(folder); // only when it is empty
            return Err(Error::Text(tf("Not enough space: {0} needed, {1} free.", &[&size_text(needed.min(i64::MAX as u64) as i64), &size_text(space.free)])));
        }
        let mut links = Vec::new();
        let mut buffer = vec![0; CHUNK];
        for index in chosen {
            cancel.check()?;
            let name = self.names[index].clone();
            let Some(inside) = safe_path(&name) else {
                done.skipped.push(tf("Skipped, because it leads out of the folder: {0}", &[&name]));
                continue;
            };
            match self.unpack_one(index, &name, &inside, folder, &mut done, &mut links, &mut buffer, cancel) {
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                Err(e) => done.skipped.push(format!("{name}: {e}")),
                Ok(()) => {}
            }
        }
        // Links come last, so that nothing can be written through them
        for (inside, target) in links {
            let place = free_path(folder.join(&inside));
            if !stays_inside(&inside, &target) {
                let link = format!("{} → {}", inside.display(), target.display());
                done.skipped.push(tf("Skipped, because it leads out of the folder: {0}", &[&link]));
            } else if let Err(e) = std::os::unix::fs::symlink(&target, &place) {
                done.skipped.push(with_path(&place, e.into()));
            } else {
                done.add(place);
            }
        }
        Ok(done)
    }

    #[allow(clippy::too_many_arguments)]
    fn unpack_one(
        &mut self,
        index: usize,
        name: &str,
        inside: &Path,
        folder: &Path,
        unpacked: &mut Unpacked,
        links: &mut Vec<(PathBuf, PathBuf)>,
        buffer: &mut [u8],
        cancel: &Cancel,
    ) -> Result<()> {
        let place = folder.join(inside);
        if name.ends_with('/') {
            return unpacked.make_folders(&place);
        }
        if let Some(parent) = place.parent() {
            unpacked.make_folders(parent)?;
        }
        let mut entry = self.zip.by_index(index).map_err(error_of)?;
        let size = entry.size();
        if entry.is_symlink() {
            let mut target = Vec::new();
            entry.by_ref().take(4096).read_to_end(&mut target)?;
            links.push((inside.to_path_buf(), OsStr::from_bytes(&target).into()));
            return Ok(());
        }
        let place = free_path(place);
        let mode = entry.unix_mode().map_or(0o666, |m| m & 0o777 | 0o600);
        let mut file = File::options().write(true).create_new(true).mode(mode).open(&place)?;
        let mut done = 0;
        let mut write = || -> Result<()> {
            loop {
                cancel.check()?;
                let n = entry.read(buffer)?;
                done += n as u64;
                if done > size || n == 0 && done < size {
                    return fail("The archive is damaged.");
                }
                if n == 0 {
                    return Ok(());
                }
                file.write_all(&buffer[..n])?;
                cancel.advance(n);
            }
        };
        let result = write();
        if result.is_err() {
            let _ = std::fs::remove_file(&place);
            return result;
        }
        let local = |d: DateTime| glib::DateTime::from_local(d.year().into(), d.month().into(), d.day().into(), d.hour().into(), d.minute().into(), d.second().into()).ok();
        if let Some(time) = entry.last_modified().filter(|_| result.is_ok()).and_then(local) {
            let _ = file.set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(time.to_unix().max(0) as u64));
        }
        unpacked.add(place);
        Ok(())
    }
}

/// The name of the folder for what is unpacked: "photos.zip" gives "photos".
pub fn stem(path: &Path) -> &OsStr {
    path.file_stem().unwrap_or(OsStr::new("ZIP"))
}
