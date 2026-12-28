//! Folders that belong to a Git repository. What a folder is can be told without running Git at all; everything else
//! is asked from the Git of the system, and only after its settings were looked at. See [`trust`].

pub mod address;
pub mod blame;
pub mod branches;
pub mod changes;
pub mod clone;
pub mod compare;
pub mod config;
pub mod conflict;
pub mod guard;
pub mod history;
pub mod join;
pub mod lanes;
pub mod losses;
pub mod parts;
pub mod past;
pub mod point;
pub mod run;
pub mod screen;
pub mod search;
pub mod server;
pub mod setup;
pub mod shelf;
pub mod status;
pub mod suggest;
pub mod trust;
pub mod typed;
pub mod undo;

pub use run::{Access, Git, Problem, Reason, Result};

use crate::disks;
use address::Address;
use config::Config;
use run::Call;
use std::ffi::OsStr;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use trust::Found;

/// Files of a repository that are larger than this are not read by the program itself.
const LARGEST: u64 = 1 << 20;

/// Where a repository is.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Place {
    /// The folder with the files
    pub root: PathBuf,
    /// Its own data: the branch, what is prepared
    pub own: PathBuf,
    /// Data shared with other working folders of the same repository: settings, history, hooks
    pub common: PathBuf,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Head {
    Branch(String),
    /// Seven signs of the commit that is checked out without a branch
    Commit(String),
    /// Kept in a way that only Git reads
    Unknown,
}

/// What can be shown at once, before Git is asked.
#[derive(Clone, Debug, PartialEq)]
pub struct Glance {
    pub head: Head,
    pub address: Address,
}

/// Something that was begun in another program and has to be finished there.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Unfinished {
    Merge,
    Rebase,
    CherryPick,
    Revert,
    Bisect,
}

fn read(path: &Path) -> Option<Vec<u8>> {
    // Asked first, because opening a pipe would wait for its other end
    let info = path.metadata().ok().filter(|m| m.is_file() && m.len() <= LARGEST)?;
    let mut bytes = Vec::with_capacity(info.len() as usize);
    std::fs::File::open(path).ok()?.take(LARGEST + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as u64 <= LARGEST).then_some(bytes)
}

fn one_line(bytes: &[u8]) -> &[u8] {
    let end = bytes.iter().rposition(|b| !matches!(b, b'\n' | b'\r')).map_or(0, |n| n + 1);
    &bytes[..end]
}

/// The repository that a folder is in. Nothing for servers, for other disks and for the insides of `.git`.
pub fn find(folder: &Path) -> Option<Place> {
    if !disks::is_near(folder) {
        return None;
    }
    let folder = folder.canonicalize().ok().filter(|f| disks::is_near(f))?;
    if folder.components().any(|c| c.as_os_str() == ".git") {
        return None;
    }
    let disk = folder.metadata().ok()?.dev();
    folder.ancestors().take_while(|f| f.metadata().is_ok_and(|m| m.dev() == disk)).find_map(place)
}

fn place(root: &Path) -> Option<Place> {
    let entry = root.join(".git");
    let own = if entry.is_dir() { entry } else { root.join(OsStr::from_bytes(one_line(&read(&entry)?).strip_prefix(b"gitdir: ")?)) };
    let common = read(&own.join("commondir")).map_or_else(|| own.clone(), |line| own.join(OsStr::from_bytes(one_line(&line))));
    whole(Place { root: root.to_path_buf(), own, common })
}

/// A repository without files of its own, as on a server.
fn bare(folder: &Path) -> Option<Place> {
    whole(Place { root: folder.into(), own: folder.into(), common: folder.into() })
}

/// The same signs by which Git knows its folder. It passes over a broken one and goes on to the folders above.
fn whole(place: Place) -> Option<Place> {
    let has_head = read(&place.own.join("HEAD")).is_some_and(|text| text.starts_with(b"ref: refs/") || matches!(head(&text), Head::Commit(_)));
    (has_head && place.common.join("objects").is_dir() && place.common.join("refs").is_dir()).then_some(place)
}

impl Place {
    pub fn head(&self) -> Head {
        let text = read(&self.own.join("HEAD")).unwrap_or_default();
        head(&text)
    }

    pub fn glance(&self) -> Glance {
        let head = self.head();
        let config = self.config();
        let branch = if let Head::Branch(name) = &head { name } else { "" };
        Glance { address: config.address_for(branch), head }
    }

    /// The settings as far as the program understands them.
    pub fn config(&self) -> Config {
        read(&self.common.join("config")).map_or_else(Config::unreadable, |text| Config::parse(&text))
    }

    pub fn unfinished(&self) -> Option<Unfinished> {
        use Unfinished::*;
        const SIGNS: [(&str, Unfinished); 6] =
            [("rebase-merge", Rebase), ("rebase-apply", Rebase), ("MERGE_HEAD", Merge), ("CHERRY_PICK_HEAD", CherryPick), ("REVERT_HEAD", Revert), ("BISECT_LOG", Bisect)];
        SIGNS.iter().find(|(file, _)| self.own.join(file).exists()).map(|s| s.1)
    }

    /// When the server was asked for the last time, in seconds since 1970.
    pub fn last_fetch(&self) -> Option<i64> {
        self.own.join("FETCH_HEAD").metadata().ok().map(|m| m.mtime())
    }

    /// The path as Git writes it, from the folder of the repository. The file itself may be missing.
    pub fn relative(&self, path: &Path) -> Option<PathBuf> {
        if path.canonicalize().is_ok_and(|p| p == self.root) {
            return Some(PathBuf::new());
        }
        let whole = path.parent()?.canonicalize().ok()?.join(path.file_name()?);
        whole.strip_prefix(&self.root).ok().map(Path::to_path_buf)
    }

    /// Files that change when something is done with the repository, also by another program.
    pub fn watched(&self) -> [PathBuf; 4] {
        [self.own.join("HEAD"), self.own.join("index"), self.common.join("refs"), self.common.join("packed-refs")]
    }
}

pub fn head(text: &[u8]) -> Head {
    let Ok(line) = std::str::from_utf8(one_line(text)) else { return Head::Unknown };
    if let Some(name) = line.strip_prefix("ref: refs/heads/") {
        // A name that cannot exist stands there when branches are kept in the newer way
        return if name == ".invalid" || name.is_empty() { Head::Unknown } else { Head::Branch(name.to_string()) };
    }
    if matches!(line.len(), 40 | 64) && line.bytes().all(|b| b.is_ascii_hexdigit()) { Head::Commit(line[..7].to_string()) } else { Head::Unknown }
}

/// A repository together with the program that works on it. Before every call its settings are looked at again.
#[derive(Clone)]
pub struct Repository {
    pub place: Place,
    git: Git,
    trusted: trust::Trusted,
}

impl Repository {
    pub fn new(place: Place, git: Git, trusted: trust::Trusted) -> Self {
        Repository { place, git, trusted }
    }

    /// Reads and leaves no trace, so it never stands in the way of another program.
    fn ask<S: AsRef<OsStr>>(&self, arguments: impl IntoIterator<Item = S>) -> Call<'_> {
        Call::new(self, &self.place.root, Access::Look, arguments)
    }

    /// Changes something, or speaks with the server.
    fn act<S: AsRef<OsStr>>(&self, arguments: impl IntoIterator<Item = S>) -> Call<'_> {
        Call::new(self, &self.place.root, Access::Change, arguments)
    }

    /// In a folder inside of the repository, where the names of files mean what they mean in a terminal.
    fn within<S: AsRef<OsStr>>(&self, folder: &Path, access: Access, arguments: impl IntoIterator<Item = S>) -> Call<'_> {
        let above = self.place.root.parent().unwrap_or(Path::new("/"));
        Call::new(self, folder, access, arguments).not_literal().env("GIT_CEILING_DIRECTORIES", above)
    }

    /// Fails with what was found when Git may not be run here before the user agrees.
    pub fn check(&self, access: Access) -> Result<()> {
        let agreed = |found: Vec<Found>| if found.is_empty() || self.trusted.has(&self.place, &found) { Ok(found) } else { Err(Problem::NotTrusted(found)) };
        let mut found = agreed(trust::look(&self.place))?;
        if access == Access::Change {
            let settings = found.len();
            found.extend(trust::hooks(&self.place));
            for near in self.near()? {
                found.extend(trust::look_near(&near));
            }
            if found.len() > settings {
                agreed(found)?;
            }
        }
        Ok(())
    }

    /// After a yes to what [`Self::check`] has found.
    pub fn trust(&self, found: &[Found]) -> crate::Result<()> {
        self.trusted.add(&self.place, found)
    }

    /// Repositories inside of this one, and those on this computer that stand in for a server. A change can make Git
    /// work in them as well, and run programs from their settings.
    fn near(&self) -> Result<Vec<Place>> {
        let folder = |url: &str| if let Address::Folder(path) = Address::new(url) { Some(self.place.root.join(path)) } else { None };
        let servers = self.place.config().addresses.iter().filter_map(|url| folder(url)).filter_map(|f| place(&f).or_else(|| bare(&f))).collect::<Vec<_>>();
        let mut all = Vec::new();
        let mut waiting = self.links(&self.place.root)?;
        while let Some(next) = waiting.pop() {
            // Inside of an unusual one nothing is run, and it will be asked about anyway
            if trust::look(&next).is_empty() && !all.contains(&next) {
                waiting.extend(self.links(&next.root)?);
            }
            if !all.contains(&next) {
                all.push(next);
            }
        }
        all.extend(servers);
        Ok(all)
    }

    fn links(&self, root: &Path) -> Result<Vec<Place>> {
        let list = Call::new(self, root, Access::Look, ["ls-files", "--stage", "-z"]).run_unchecked()?;
        let link = |line: &[u8]| line.starts_with(b"160000 ").then(|| line.iter().position(|b| *b == b'\t').map(|at| root.join(OsStr::from_bytes(&line[at + 1..])))).flatten();
        Ok(list.out.split(|b| *b == 0).filter_map(link).filter_map(|folder| place(&folder)).collect())
    }

    /// Nothing may be recorded or switched in the middle of a merge that another program has begun.
    fn check_finished(&self) -> Result<()> {
        self.place.unfinished().map_or(Ok(()), |what| Err(Problem::Unfinished(what)))
    }
}
