//! A folder as it was at some commit, for a panel. It is bound to the commit and not to the name of a branch or a tag,
//! so what is shown never changes; the name is only for people.

use super::history::{Commit, FIELDS, parse};
use super::run::{Problem, Stream};
use super::trust::Trusted;
use super::{Git, Repository, find};
use crate::disks::Space;
use crate::folder::{Folder, Info};
use crate::log::{self, Area};
use crate::names::{date_text, display_name};
use crate::place::{Likeness, Place, Wish};
use crate::text::t;
use crate::theme::Kind;
use crate::{Cancel, Error, Result, fail};
use gtk::glib;
use openssl::hash::{Hasher, MessageDigest};
use std::collections::HashMap;
use std::ffi::OsStr;
use std::fs::File;
use std::io::{BufRead, Cursor, Read};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

const START: &str = "git:";
/// Larger files are copied with F5
const LARGEST: i64 = 500 << 20;
/// As many paths fit in one call
const AT_ONCE: usize = 500;
/// How the content that Git LFS keeps on a server is described in the repository
const LFS: &[u8] = b"version https://git-lfs.github.com/spec/v1";

const FOLDER: u32 = 0o040000;
const LINK: u32 = 0o120000;
const SUBMODULE: u32 = 0o160000;

/// A line of `git ls-tree -l -z`.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Entry {
    pub mode: u32,
    id: String,
    pub size: i64,
    pub name: PathBuf,
}

pub(super) fn entry(line: &[u8]) -> Option<Entry> {
    let at = line.iter().position(|b| *b == b'\t')?;
    let mut words = std::str::from_utf8(&line[..at]).ok()?.split_ascii_whitespace();
    let mode = u32::from_str_radix(words.next()?, 8).ok()?;
    let id = words.nth(1)?.to_string();
    Some(Entry { mode, id, size: words.next()?.parse().unwrap_or(0), name: OsStr::from_bytes(&line[at + 1..]).into() })
}

/// Git itself refuses to write them to a disk.
fn is_allowed(path: &Path) -> bool {
    path.components().all(|c| matches!(c, std::path::Component::Normal(n) if !n.eq_ignore_ascii_case(".git")))
}

pub struct PastPlace {
    key: String,
    root: PathBuf,
    id: String,
    /// "v2.1", or the beginning of the identifier
    label: String,
    repository: OnceLock<Repository>,
    commit: OnceLock<Commit>,
    /// What was listed so far, by its path in the repository
    known: Mutex<HashMap<PathBuf, Entry>>,
}

/// Something that cannot be read, and why.
struct Closed(&'static str);

impl Read for Closed {
    fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> {
        Err(std::io::Error::other(t(self.0)))
    }
}

fn error(problem: Problem) -> Error {
    match problem {
        Problem::Cancelled => Error::Cancelled,
        Problem::Other(e) => e,
        Problem::NotTrusted(_) => Error::Text(t("Git needs your consent in this repository first. Open its folder and any command from the Git menu.").into()),
        Problem::Git(_, text) => Error::Text(text),
        _ => Error::Text(t("Git did not answer.").into()),
    }
}

fn escaped(text: &OsStr) -> String {
    glib::Uri::escape_bytes(text.as_bytes(), None).into()
}

/// Which version a path of a panel leads to.
#[derive(Clone, Debug, PartialEq)]
pub struct Seen {
    pub root: PathBuf,
    /// The whole identifier of the commit
    pub id: String,
    pub label: String,
    /// The path in the repository
    pub inside: PathBuf,
}

pub fn seen(path: &Path) -> Option<Seen> {
    let mut rest = path.components();
    let (root, id, label) = parts(rest.next()?.as_os_str().to_str()?)?;
    Some(Seen { root, id, label, inside: rest.as_path().into() })
}

fn parts(key: &str) -> Option<(PathBuf, String, String)> {
    let mut parts = key.strip_prefix(START)?.split(':');
    let mut next = || Some(glib::Uri::unescape_bytes(parts.next()?, None).ok()?.to_vec());
    let (root, id, label) = (next()?, String::from_utf8(next()?).ok()?, String::from_utf8(next()?).ok()?);
    let is_id = matches!(id.len(), 40 | 64) && id.bytes().all(|b| b.is_ascii_hexdigit());
    is_id.then(|| (std::ffi::OsString::from_vec(root).into(), id, label))
}

fn key_of(root: &Path, id: &str, label: &str) -> String {
    format!("{START}{}:{id}:{}", escaped(root.as_os_str()), escaped(label.as_ref()))
}

/// The path for a panel. The folder of the repository, the whole identifier of the commit, a name for people, and the
/// folder inside. The place itself is made when somebody goes there.
pub fn path(root: &Path, id: &str, label: &str, folder: &Path) -> PathBuf {
    Path::new(&key_of(root, id, label)).components().chain(folder.components()).collect()
}

/// Makes a place from its key alone, also for tabs of an earlier time. The disk is not asked yet.
pub fn from_key(key: &str) -> Option<Arc<dyn Place>> {
    let (root, id, label) = parts(key)?;
    Some(Arc::new(PastPlace { key: key.into(), root, id, label, repository: OnceLock::new(), commit: OnceLock::new(), known: Mutex::default() }))
}

impl PastPlace {
    fn repository(&self) -> Result<&Repository> {
        if self.repository.get().is_none() {
            let place = find(&self.root).filter(|p| p.root == self.root);
            let Some((place, git)) = place.zip(Git::find().ok()) else { return fail("The repository of this version is not there any more.") };
            let _ = self.repository.set(Repository::new(place, git, Trusted::load("git-trusted.ini")));
        }
        self.repository.get().ok_or(Error::Cancelled)
    }

    fn commit(&self) -> Result<&Commit> {
        if self.commit.get().is_none() {
            let repository = self.repository()?;
            let out = repository.ask(["log", "--max-count=1", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z", FIELDS, &self.id, "--"]).run();
            let found = out.map_err(error).ok().and_then(|out| parse(&out).pop());
            let Some(commit) = found else { return fail("This version is not in the repository any more.") };
            let _ = self.commit.set(commit);
        }
        self.commit.get().ok_or(Error::Cancelled)
    }

    /// The path in the repository.
    fn inside<'a>(&self, path: &'a Path) -> &'a Path {
        path.strip_prefix(&self.key).unwrap_or(path)
    }

    fn info(&self, entry: &Entry) -> Info {
        let time = self.commit().map_or(0, |c| c.time);
        match entry.mode {
            // Nobody knows when a folder was changed
            FOLDER | SUBMODULE => Info { mode: FOLDER | 0o755, ..Info::default() },
            _ => Info { mode: entry.mode, size: entry.size, modified: time, is_link: entry.mode == LINK },
        }
    }

    fn list(&self, arguments: &[&OsStr], paths: &[&Path], cancel: &Cancel) -> Result<Vec<Entry>> {
        let repository = self.repository()?;
        let call = repository.ask(["ls-tree", "-l", "-z", "--full-tree"].map(OsStr::new).iter().chain(arguments)).cancel(cancel);
        let out = if paths.is_empty() { call.run() } else { call.paths(paths).run() }.map_err(error)?;
        Ok(out.split(|b| *b == 0).filter_map(entry).collect())
    }

    fn fill(&self, folder: &mut Folder, hidden: bool, cancel: &Cancel) -> Result<()> {
        self.commit()?;
        let at = folder.path.clone();
        let inside = self.inside(&at);
        let mut tree = std::ffi::OsString::from(format!("{}:", self.id));
        tree.push(inside);
        let mut known = Vec::new();
        let entries = self.list(&[&tree], &[], cancel).map_err(|e| match e {
            Error::Text(_) if !inside.as_os_str().is_empty() => Error::Text(t("This folder was not in this version.").into()),
            e => e,
        });
        for entry in entries? {
            // A name like `..` would lead somewhere else
            if entry.name.components().count() != 1 || !is_allowed(&entry.name) || !hidden && entry.name.as_os_str().as_bytes()[0] == b'.' {
                continue;
            }
            folder.add(&at, entry.name.as_os_str(), &self.info(&entry));
            if entry.mode == SUBMODULE {
                folder.fade_last();
            }
            known.push((inside.join(&entry.name), entry));
        }
        self.known.lock().unwrap().extend(known);
        Ok(())
    }

    /// The numbers in the list, with what Git knows about the files.
    fn objects(&self, folder: &Folder, items: &[u32], cancel: &Cancel) -> Result<Vec<(u32, u32, String)>> {
        let paths: Vec<PathBuf> = items.iter().map(|n| folder.path_of(&folder.items[*n as usize])).collect();
        let missing: Vec<PathBuf> = {
            let known = self.known.lock().unwrap();
            paths.iter().filter(|p| !known.contains_key(self.inside(p))).cloned().collect()
        };
        if !missing.is_empty() {
            self.everything(&missing, cancel)?;
        }
        let known = self.known.lock().unwrap();
        Ok(items.iter().zip(&paths).filter_map(|(n, p)| known.get(self.inside(p)).map(|e| (*n, e.mode, e.id.clone()))).collect())
    }

    /// The mark of a content, as Git counts it. The length has to be known at the beginning.
    fn mark(&self, length: u64, from: &mut dyn Read, turns: bool, cancel: &Cancel) -> Result<String> {
        let kind = if self.id.len() == 64 { MessageDigest::sha256() } else { MessageDigest::sha1() };
        let mut hash = Hasher::new(kind).map_err(|e| Error::Text(e.to_string()))?;
        let _ = hash.update(format!("blob {length}\0").as_bytes());
        read_all(from, turns, cancel, &mut |bytes| drop(hash.update(bytes)))?;
        let sum = hash.finish().map_err(|e| Error::Text(e.to_string()))?;
        Ok(sum.iter().map(|b| format!("{b:02x}")).collect())
    }
}

/// Reads to the end. With `turns` each CR LF becomes LF. Gives back how many bytes went on.
fn read_all(from: &mut dyn Read, turns: bool, cancel: &Cancel, take: &mut dyn FnMut(&[u8])) -> Result<u64> {
    let mut buffer = vec![0; 1 << 16];
    let (mut waits, mut length) = (false, 0);
    let mut take = |bytes: &[u8]| {
        length += bytes.len() as u64;
        take(bytes);
    };
    loop {
        cancel.check()?;
        let count = from.read(&mut buffer)?;
        let mut rest = &buffer[..count];
        if waits && rest.first() != Some(&b'\n') {
            take(b"\r");
        }
        waits = false;
        if count == 0 {
            return Ok(length);
        }
        while let Some(at) = rest.iter().position(|b| turns && *b == b'\r') {
            take(&rest[..at]);
            match rest.get(at + 1) {
                Some(b'\n') => {}
                Some(_) => take(b"\r"),
                None => waits = true,
            }
            rest = &rest[at + 1..];
        }
        take(rest);
    }
}

/// The next object from `git cat-file --batch`: how long it is, or nothing when it is missing.
fn next_object(stream: &mut Stream) -> Result<Option<u64>> {
    let mut line = String::new();
    stream.raw().read_line(&mut line)?;
    let mut words = line.trim_end().rsplit(' ');
    match (words.next().map(str::parse), words.next()) {
        (Some(Ok(length)), Some("blob")) => Ok(Some(length)),
        _ if line.is_empty() => fail("Git did not answer."),
        _ => Ok(None),
    }
}

impl Place for PastPlace {
    fn key(&self) -> &str {
        &self.key
    }

    fn name(&self) -> String {
        format!("{} @ {}", display_name(&self.root), self.label)
    }

    fn above(&self, path: &Path) -> Option<PathBuf> {
        let inside = self.inside(path);
        if inside.as_os_str().is_empty() { Some(self.root.clone()) } else { path.parent().map(Path::to_path_buf) }
    }

    fn read(&self, path: &Path, hidden: bool, cancel: &Cancel, _done: &dyn Fn(usize)) -> Folder {
        let mut folder = Folder::in_place(path, true);
        if let Err(e) = self.fill(&mut folder, hidden, cancel) {
            log::problem(Area::Git, Some(path), None, &e);
            folder.error = Some(e.to_string());
        }
        folder
    }

    fn everything(&self, paths: &[PathBuf], cancel: &Cancel) -> Result<Folder> {
        self.commit()?;
        let mut list = Folder::new_list(Path::new(&self.key));
        let mut known = Vec::new();
        for part in paths.chunks(AT_ONCE) {
            let asked: Vec<&Path> = part.iter().map(|p| self.inside(p)).collect();
            // The whole version has no path of its own
            let all = asked.iter().any(|p| p.as_os_str().is_empty());
            let asked = if all { Vec::new() } else { asked };
            let wanted: std::collections::HashSet<&Path> = asked.iter().copied().collect();
            for entry in self.list(&["-r", "-t", &self.id].map(OsStr::new), &asked, cancel)? {
                // What is below a name that is refused goes with it, and folders on the way are listed too
                if entry.name.parent().is_some_and(|p| !is_allowed(p)) {
                    continue;
                }
                if !all && !entry.name.ancestors().any(|a| wanted.contains(a)) {
                    continue;
                }
                let info = self.info(&entry);
                // As a file it is told that its content cannot be had
                let info = if entry.mode == SUBMODULE || !is_allowed(&entry.name) { Info { mode: 0, ..info } } else { info };
                let at = Path::new(&self.key).join(entry.name.parent().unwrap_or(Path::new("")));
                list.add(&at, entry.name.file_name().unwrap_or(entry.name.as_os_str()), &info);
                known.push((entry.name.clone(), entry));
            }
        }
        self.known.lock().unwrap().extend(known);
        Ok(list)
    }

    fn contents(&self, folder: &Folder, items: &[u32], cancel: &Cancel, each: &mut dyn FnMut(u32, &mut dyn Read) -> Result<()>) -> Result<()> {
        let mut objects = self.objects(folder, items, cancel)?;
        // What cannot be read is told first, and what can comes from one program
        let mut closed = Vec::new();
        objects.retain(|(n, mode, _)| {
            let path = folder.path_of(&folder.items[*n as usize]);
            let why = match mode {
                _ if !is_allowed(self.inside(&path)) => Some("Git does not write files with this name."),
                &SUBMODULE => Some("This folder is a repository of its own, so its files are not in this version."),
                _ => None,
            };
            closed.extend(why.map(|why| (*n, why)));
            why.is_none()
        });
        for (n, why) in closed {
            each(n, &mut Closed(why))?;
        }
        if objects.is_empty() {
            return Ok(());
        }
        let ids: String = objects.iter().map(|o| format!("{}\n", o.2)).collect();
        let mut stream = self.repository()?.ask(["cat-file", "--batch"]).send(ids.as_bytes()).stream().map_err(error)?;
        for (n, mode, _) in &objects {
            cancel.check()?;
            let Some(length) = next_object(&mut stream)? else {
                each(*n, &mut Closed("The content is not in this repository."))?;
                continue;
            };
            let mut content = stream.raw().take(length);
            if length < 1024 && *mode != LINK {
                let mut whole = Vec::new();
                content.read_to_end(&mut whole)?;
                if whole.starts_with(LFS) {
                    each(*n, &mut Closed("The content is on the LFS server and not in the repository."))?;
                } else {
                    each(*n, &mut Cursor::new(whole))?;
                }
            } else {
                each(*n, &mut content)?;
            }
            std::io::copy(&mut content, &mut std::io::sink())?;
            stream.raw().read_exact(&mut [0])?;
        }
        Ok(())
    }

    fn refuses(&self, wish: Wish) -> Option<&'static str> {
        Some(t(if wish == Wish::RealPath { "This works only with files on a disk. Copy them first (F5)." } else { "A version from the past can only be read." }))
    }

    fn size(&self, path: &Path, cancel: &Cancel) -> Result<i64> {
        let list = self.everything(&[path.to_path_buf()], cancel)?;
        Ok(list.items.iter().filter(|i| !i.is_folder).map(|i| i.size().max(0)).sum())
    }

    fn space(&self, _: &Path, _: &Cancel) -> Option<Space> {
        None
    }

    fn is_quick(&self, _: &Path, size: i64, _: Kind) -> bool {
        size <= LARGEST
    }

    fn is_near(&self) -> bool {
        true
    }

    /// "New layout of the page", "Alex · 2026-12-12. F5 copies…"
    fn note(&self) -> Option<(String, String)> {
        let commit = self.commit.get()?;
        let day = date_text(commit.time);
        let day = day.split(' ').next().unwrap_or_default();
        Some((commit.subject.clone(), format!("{} · {day}. {}", commit.author, t("F5 copies the old version to the other panel."))))
    }

    fn mark_of(&self, path: &Path) -> Option<String> {
        self.known.lock().unwrap().get(self.inside(path)).filter(|e| !matches!(e.mode, FOLDER | SUBMODULE)).map(|e| e.id.clone())
    }

    fn compare(&self, path: &Path, file: &Path, cancel: &Cancel) -> Result<Likeness> {
        let known = self.known.lock().unwrap().get(self.inside(path)).cloned();
        let info = file.symlink_metadata()?;
        let Some(entry) = known.filter(|e| (e.mode == LINK) == info.is_symlink() && (info.is_file() || info.is_symlink())) else { return Ok(Likeness::Different) };
        if info.is_symlink() {
            let target = file.read_link()?.into_os_string().into_vec();
            let is_same = self.mark(target.len() as u64, &mut Cursor::new(target), false, cancel)? == entry.id;
            return Ok(if is_same { Likeness::Same } else { Likeness::Different });
        }
        let size = entry.size as u64;
        if info.len() == size && self.mark(size, &mut File::open(file)?, false, cancel)? == entry.id {
            return Ok(Likeness::Same);
        }
        // Git may have stored a text with other line ends than the ones on the disk
        let could_be = info.len() > size && read_all(&mut File::open(file)?, true, cancel, &mut |_| {})? == size;
        Ok(if could_be && self.mark(size, &mut File::open(file)?, true, cancel)? == entry.id { Likeness::LineEnds } else { Likeness::Different })
    }

    fn instead(&self, path: &Path) -> Option<PathBuf> {
        self.commit.get().is_none().then(|| self.root.join(self.inside(path)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_lines() {
        let id = "3f2a1c9".repeat(6)[..40].to_string();
        let key = key_of(Path::new("/home/a b/x:y|z"), &id, "feature/one");
        assert!(!key[4..].contains(['/', '|', ' ']) && key.matches(':').count() == 3);
        let place = from_key(&key).unwrap();
        assert_eq!(place.above(Path::new(&key)), Some("/home/a b/x:y|z".into()));
        assert!(place.name().ends_with("@ feature/one") && from_key("git:%2Fx:abc:v").is_none());
        let line = entry(b"100755 blob 3f2a1c9      12\tposts/a\nb.sh").unwrap();
        assert_eq!((line.mode, line.size, line.name), (0o100755, 12, "posts/a\nb.sh".into()));
        assert!(!is_allowed(Path::new("a/.GIT/config")) && !is_allowed(Path::new("../a")) && is_allowed(Path::new("a/.github")));
    }

    #[test]
    fn line_ends() {
        let turned = |parts: &'static [&'static [u8]]| {
            let mut all = Vec::new();
            let mut from: Box<dyn Read> = Box::new(std::io::empty());
            for part in parts {
                from = Box::new(from.chain(*part));
            }
            read_all(&mut from, true, &Cancel::default(), &mut |b| all.extend_from_slice(b)).unwrap();
            all
        };
        assert_eq!(turned(&[b"a\r\nb\rc\r\r\nd\r"]), b"a\nb\rc\r\nd\r");
        assert_eq!(turned(&[b"a\r", b"\nb\r", b"c"]), b"a\nb\rc");
    }
}
