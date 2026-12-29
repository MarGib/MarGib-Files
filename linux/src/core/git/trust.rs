//! Git runs programs that are named in the settings of a repository, some of them for as little as a look at what has
//! changed. A folder from a ZIP file or a USB stick can bring such settings along. So Git is started without a question
//! only where all settings are known as harmless; elsewhere the user is shown what was found and asked once.

use super::config::Config;
use super::{Place, read};
use crate::{Result, store};
use openssl::sha::Sha256;
use std::fmt::Write;
use std::fs::File;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

#[derive(Clone, Debug, PartialEq)]
pub struct Found {
    /// A line of the settings, or the name of a hook
    pub what: String,
    pub hook: Option<PathBuf>,
    /// The folder of another repository that has it
    pub within: Option<PathBuf>,
}

/// Unusual settings. Only Git knows if they are of any use, so all of them are found.
pub fn look(place: &Place) -> Vec<Found> {
    let shared = place.config();
    let is_elsewhere = |folder: &String| !place.own.join(folder).canonicalize().is_ok_and(|f| place.root.canonicalize().is_ok_and(|root| f == root));
    let elsewhere = shared.worktree.clone().filter(is_elsewhere).map(|folder| format!("core.worktree = {folder}"));
    let bare = (shared.is_bare && place.own != place.root).then(|| "core.bare = true".to_string());
    let mut unusual = shared.unusual;
    unusual.extend(elsewhere.into_iter().chain(bare));
    let own = place.own.join("config.worktree");
    if own.symlink_metadata().is_ok() {
        let config = read(&own).map_or_else(Config::unreadable, |text| Config::parse(&text));
        unusual.extend(config.worktree.map(|folder| format!("core.worktree = {folder}")));
        unusual.extend(config.unusual);
    }
    unusual.into_iter().map(|what| Found { what, hook: None, within: None }).collect()
}

/// Programs that Git runs before or after its work.
pub fn hooks(place: &Place) -> Vec<Found> {
    let Ok(list) = place.common.join("hooks").read_dir() else { return Vec::new() };
    let is_active = |path: &PathBuf| path.extension().is_none_or(|e| e != "sample") && path.metadata().is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    let mut found: Vec<_> = list.flatten().map(|e| e.path()).filter(is_active).collect();
    found.sort();
    found.into_iter().map(|path| Found { what: path.file_name().unwrap_or_default().to_string_lossy().into_owned(), hook: Some(path), within: None }).collect()
}

/// Both for another repository that Git may enter on its way.
pub fn look_near(place: &Place) -> Vec<Found> {
    let mut found = look(place);
    found.extend(hooks(place));
    found.iter_mut().for_each(|f| f.within = Some(place.root.clone()));
    found
}

/// Repositories that the user trusts, with what was found in them at that time. Something new means a new question.
#[derive(Clone, Default)]
pub struct Trusted {
    /// The name of the list among the settings of the program; an empty one is not kept
    file: &'static str,
    list: Arc<Mutex<Vec<(String, String)>>>,
}

impl Trusted {
    pub fn load(file: &'static str) -> Self {
        let list = store::read_lines(file).iter().filter_map(|l| l.split_once('\t')).map(|(sum, path)| (sum.into(), path.into())).collect();
        Trusted { file, list: Arc::new(Mutex::new(list)) }
    }

    pub fn has(&self, place: &Place, found: &[Found]) -> bool {
        sum(place, found).is_ok_and(|sum| self.list.lock().unwrap().iter().any(|(s, _)| *s == sum))
    }

    pub fn add(&self, place: &Place, found: &[Found]) -> Result<()> {
        let entry = (sum(place, found)?, place.root.to_string_lossy().replace(['\n', '\t'], " "));
        let mut list = self.list.lock().unwrap();
        if !list.contains(&entry) {
            list.push(entry);
        }
        self.save(&list);
        Ok(())
    }

    /// Folders for the list in the settings.
    pub fn folders(&self) -> Vec<String> {
        let mut folders: Vec<_> = self.list.lock().unwrap().iter().map(|(_, path)| path.clone()).collect();
        folders.sort();
        folders.dedup();
        folders
    }

    pub fn remove(&self, folder: &str) {
        let mut list = self.list.lock().unwrap();
        list.retain(|(_, path)| path != folder);
        self.save(&list);
    }

    fn save(&self, list: &[(String, String)]) {
        if !self.file.is_empty() {
            store::write_lines(self.file, list.iter().map(|(sum, path)| format!("{sum}\t{path}")));
        }
    }
}

/// Stands for the place, for the settings and for the contents of the hooks.
fn sum(place: &Place, found: &[Found]) -> Result<String> {
    let mut sum = Sha256::new();
    let mut add = |bytes: &[u8]| {
        sum.update(&(bytes.len() as u64).to_le_bytes());
        sum.update(bytes);
    };
    add(place.root.as_os_str().as_bytes());
    add(place.common.as_os_str().as_bytes());
    for one in found {
        add(one.within.as_deref().unwrap_or(Path::new("")).as_os_str().as_bytes());
        add(one.what.as_bytes());
        if let Some(path) = &one.hook {
            const LARGEST_HOOK: u64 = 64 << 20;
            let mut bytes = Vec::new();
            File::open(path)?.take(LARGEST_HOOK).read_to_end(&mut bytes)?;
            add(&bytes);
        }
    }
    Ok(sum.finish().iter().fold(String::new(), |mut text, byte| {
        let _ = write!(text, "{byte:02x}");
        text
    }))
}
