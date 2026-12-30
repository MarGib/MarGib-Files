//! What the user wants to have copied, where and when.

use crate::crypt::Salt;
use crate::projects::{Entry, Fields};
use crate::text::t;
use crate::www::skip::{Skip, USUAL, is_secret};
use crate::{Error, Result, disks, names};
use gtk::glib;
use std::io::Write;
use std::path::{Path, PathBuf};
use tinyjson::JsonValue;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum When {
    ByHand,
    #[default]
    Daily,
    AfterChanges,
}

const TIMES: [(&str, When); 3] = [("hand", When::ByHand), ("daily", When::Daily), ("changes", When::AfterChanges)];

/// A folder of the user, and its name in the copy.
#[derive(Clone, Debug, PartialEq)]
pub struct Source {
    pub path: PathBuf,
    pub name: String,
}

/// The folder of a cloud.
#[derive(Clone, Debug, PartialEq)]
pub struct Target {
    /// Names its record
    pub id: String,
    /// As the sidebar has it
    pub name: String,
    pub service: String,
    pub path: PathBuf,
    /// Attached like a disk: reading a file there loads it from the account
    pub is_disk: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Backup {
    pub id: String,
    pub name: String,
    pub sources: Vec<Source>,
    pub targets: Vec<Target>,
    /// In each of the clouds: "Backups/Computer/Name". It stays when the computer or the language changes.
    pub folder: PathBuf,
    /// The folder of the earlier versions inside of it
    pub versions: String,
    pub when: When,
    pub skip: Skip,
    /// Files that may hold passwords: None until the user was asked
    pub copies_secrets: Option<bool>,
    /// Encrypted files have the salt of their backup
    pub salt: Option<Salt>,
    /// The user has seen what is copied. Before that nothing starts by itself.
    pub is_approved: bool,
    pub is_paused: bool,
}

/// Files with passwords are no reason to leave them out without a word: the user is asked.
pub fn usual_skip() -> Skip {
    Skip::new(USUAL.into_iter().filter(|rule| !is_secret(rule)))
}

/// A name for a folder that every cloud takes.
pub fn folder_name(name: &str) -> String {
    let fit: String = name.trim().chars().map(|c| if c.is_control() || "\"*:<>?/\\|".contains(c) { '-' } else { c }).collect();
    let fit = fit.trim_end_matches(['.', ' ']).trim_start_matches('.').trim();
    if fit.is_empty() { t("Backup").into() } else { fit.into() }
}

impl Backup {
    pub fn new(name: &str, sources: &[PathBuf]) -> Backup {
        let mut backup = Backup {
            id: crate::www::ask::random_name(),
            name: name.trim().into(),
            sources: Vec::new(),
            targets: Vec::new(),
            folder: [t("Backups"), &folder_name(&glib::host_name()), &folder_name(name)].iter().collect(),
            versions: t("Earlier versions").into(),
            when: When::default(),
            skip: usual_skip(),
            copies_secrets: None,
            salt: None,
            is_approved: false,
            is_paused: false,
        };
        for source in sources {
            backup.add(source);
        }
        backup
    }

    /// The second folder of the same name gets the one above in brackets.
    pub fn add(&mut self, path: &Path) -> bool {
        if self.sources.iter().any(|s| path.starts_with(&s.path) || s.path.starts_with(path)) {
            return false;
        }
        let own = folder_name(&path.file_name().map_or("/".into(), |n| n.to_string_lossy()));
        let is_taken = |name: &str| names::folded(name) == names::folded(&self.versions) || self.sources.iter().any(|s| names::folded(&s.name) == names::folded(name));
        let above = path.parent().and_then(|p| p.file_name()).map(|n| folder_name(&n.to_string_lossy()));
        let others = above.map(|a| format!("{own} ({a})")).into_iter().chain((2..).map(|n| format!("{own} ({n})")));
        let name = std::iter::once(own.clone()).chain(others).find(|n| !is_taken(n)).unwrap_or(own);
        self.sources.push(Source { path: path.into(), name });
        true
    }

    /// Where a file of the copy is on this computer.
    pub fn here(&self, path: &Path) -> Option<PathBuf> {
        let mut parts = path.components();
        let first = parts.next()?;
        let source = self.sources.iter().find(|s| *s.name == *first.as_os_str())?;
        Some(source.path.join(parts.as_path()))
    }

    pub fn base(&self, target: &Target) -> PathBuf {
        target.path.join(&self.folder)
    }

    /// Finds a folder that nothing is in and that no backup has ever had, and writes it down among the old ones.
    /// Files that can be read and encrypted ones, or two passwords, never lie together. Only a new copy that is not
    /// encrypted goes on in the folder that is there: its files can be compared. `others` are the folders in use.
    pub fn take_folder(&mut self, list: &Path, others: &[PathBuf], is_new: bool) -> Result<()> {
        let old = match std::fs::read_to_string(list) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
            old => old.unwrap_or_default(),
        };
        // A new copy that can be read minds only the encrypted ones
        let may_go_on = is_new && self.salt.is_none();
        let same = |path: &str| names::folded(path);
        let written = old.lines().filter_map(|l| l.split_once(' ')).filter(|(kind, _)| !may_go_on || *kind == "encrypted").map(|(_, folder)| same(folder));
        let used: Vec<String> = others.iter().map(|o| same(&o.to_string_lossy())).chain(written).collect();
        let is_free = |folder: &Path| {
            let holds = |target: &Target| if may_go_on { super::look::holds_coded(&target.path.join(folder)) } else { names::exists(&target.path.join(folder)) };
            !used.contains(&same(&folder.to_string_lossy())) && !self.targets.iter().any(holds)
        };
        let name = folder_name(&self.name);
        let names = std::iter::once(name.clone()).chain((2..).map(|n| format!("{name} ({n})")));
        let Some(folder) = names.map(|n| self.folder.with_file_name(n)).find(|f| is_free(f)) else { return Ok(()) };
        self.folder = folder;
        // A cloud that is away now, or a copy that never began, does not make the folder free again
        std::fs::create_dir_all(list.parent().unwrap_or(Path::new("/")))?;
        let mut file = std::fs::File::options().create(true).append(true).open(list)?;
        let kind = if self.salt.is_some() { "encrypted" } else { "plain" };
        file.write_all(format!("{kind} {}\n", self.folder.display()).as_bytes())?;
        file.sync_all()?;
        Ok(())
    }

    pub fn there(&self, target: &Target, path: &Path) -> PathBuf {
        self.base(target).join(self.name_there(path))
    }

    /// Encrypted files have one more ending.
    pub fn name_there(&self, path: &Path) -> PathBuf {
        if self.salt.is_none() {
            return path.into();
        }
        let mut name = path.as_os_str().to_os_string();
        name.push(crate::crypt::EXTENSION);
        name.into()
    }

    pub fn is_encrypted(&self) -> bool {
        self.salt.is_some()
    }

    /// Everything that the program remembers about it.
    pub fn memory(&self) -> PathBuf {
        glib::user_data_dir().join("margib-files/backups").join(&self.id)
    }

    /// Where the folders of all backups are written down, also of those that the program has forgotten.
    pub fn folder_list() -> PathBuf {
        glib::user_data_dir().join("margib-files/backups/folders")
    }

    /// Why these folders cannot be copied there.
    pub fn problem(&self) -> Option<Error> {
        let say = |text: String| Some(Error::Text(text));
        if self.sources.is_empty() {
            return say(t("Choose a folder to copy.").into());
        }
        if self.targets.is_empty() {
            return say(t("Choose at least one cloud.").into());
        }
        for source in &self.sources {
            let own = source.path.canonicalize().unwrap_or(source.path.clone());
            if !own.is_dir() {
                return say(crate::text::tf("The folder “{0}” cannot be read.", &[&source.name]));
            }
            if crate::clouds::around(&own) == Some(true) || !disks::is_near(&own) {
                return say(crate::text::tf("“{0}” is not on this computer. Copy it here first, then it can be backed up.", &[&source.name]));
            }
            for target in &self.targets {
                let cloud = if disks::is_near(&target.path) { target.path.canonicalize().unwrap_or(target.path.clone()) } else { target.path.clone() };
                if cloud.join(&self.folder).starts_with(&own) || own.starts_with(cloud.join(&self.folder)) {
                    return say(crate::text::tf("The copy in “{0}” would be inside of “{1}”, and would copy itself. Choose another folder.", &[&target.name, &source.name]));
                }
            }
        }
        None
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn salt(text: &str) -> Option<Salt> {
    let bytes: Vec<u8> = (0..text.len() / 2).filter_map(|n| u8::from_str_radix(text.get(2 * n..2 * n + 2)?, 16).ok()).collect();
    bytes.try_into().ok()
}

impl Entry for Backup {
    const KIND: &str = "backup";

    fn id(&self) -> &str {
        &self.id
    }

    fn read(fields: &Fields) -> Option<Backup> {
        fn text(fields: &Fields, name: &str) -> String {
            fields.get(name).and_then(|f| f.get::<String>()).cloned().unwrap_or_default()
        }
        let flag = |fields: &Fields, name: &str| fields.get(name).and_then(|f| f.get::<bool>()).copied();
        let list = |name: &str| fields.get(name).and_then(|f| f.get::<Vec<JsonValue>>()).cloned().unwrap_or_default();
        let is_id = |id: &str| !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric());
        // Never above the folder of a cloud
        let is_inside = |path: &Path| path.components().next().is_some() && path.components().all(|c| matches!(c, std::path::Component::Normal(_)));
        let sources: Vec<Source> = list("sources").iter().filter_map(|s| s.get::<Fields>()).map(|s| Source { path: text(s, "path").into(), name: text(s, "name") }).collect();
        let target =
            |t: &Fields| Target { id: text(t, "id"), name: text(t, "name"), service: text(t, "service"), path: text(t, "path").into(), is_disk: flag(t, "disk") == Some(true) };
        let targets: Vec<Target> = list("clouds").iter().filter_map(|t| t.get::<Fields>()).map(target).collect();
        let salt = salt(&text(fields, "salt"));
        let backup = Backup {
            id: text(fields, "id"),
            name: text(fields, "name"),
            sources,
            targets,
            folder: text(fields, "folder").into(),
            versions: text(fields, "versions"),
            when: TIMES.iter().find(|w| w.0 == text(fields, "when")).map_or(When::ByHand, |w| w.1),
            skip: Skip::new(list("skip").iter().filter_map(|r| r.get::<String>())),
            copies_secrets: flag(fields, "secrets"),
            salt,
            is_approved: flag(fields, "approved") == Some(true),
            is_paused: flag(fields, "paused") == Some(true),
        };
        let is_whole = is_id(&backup.id)
            && is_inside(&backup.folder)
            && is_inside(Path::new(&backup.versions))
            && backup.sources.iter().all(|s| s.path.is_absolute() && is_inside(Path::new(&s.name)))
            && backup.targets.iter().all(|t| t.path.is_absolute() && is_id(&t.id))
            // A broken entry must never put readable files where encrypted ones were wanted
            && flag(fields, "encrypted") == Some(salt.is_some());
        is_whole.then_some(backup)
    }

    fn write(&self) -> Fields {
        let text = |t: &str| JsonValue::from(t.to_string());
        let path = |p: &Path| text(&p.to_string_lossy());
        let fields = |list: Vec<(&str, JsonValue)>| list.into_iter().map(|(key, value)| (key.to_string(), value)).collect::<Fields>();
        let sources: Vec<JsonValue> = self.sources.iter().map(|s| fields(vec![("path", path(&s.path)), ("name", text(&s.name))]).into()).collect();
        let target =
            |t: &Target| fields(vec![("id", text(&t.id)), ("name", text(&t.name)), ("service", text(&t.service)), ("path", path(&t.path)), ("disk", t.is_disk.into())]).into();
        let mut all = fields(vec![
            ("id", text(&self.id)),
            ("name", text(&self.name)),
            ("sources", sources.into()),
            ("clouds", self.targets.iter().map(target).collect::<Vec<JsonValue>>().into()),
            ("folder", path(&self.folder)),
            ("versions", text(&self.versions)),
            ("when", text(TIMES.iter().find(|w| w.1 == self.when).map_or("", |w| w.0))),
            ("skip", self.skip.rules().iter().map(|r| text(r)).collect::<Vec<JsonValue>>().into()),
            ("encrypted", self.salt.is_some().into()),
            ("salt", text(&self.salt.map(|s| hex(&s)).unwrap_or_default())),
            ("approved", self.is_approved.into()),
            ("paused", self.is_paused.into()),
        ]);
        if let Some(copies) = self.copies_secrets {
            all.insert("secrets".into(), copies.into());
        }
        all
    }
}

/// The password can open what it has closed. It also keeps a small file that tells a wrong password later.
pub fn try_password(memory: &Path, key: &crate::crypt::Key, password: &str) -> Result<()> {
    use crate::crypt::{decrypt, encrypt_into};
    let cancel = crate::Cancel::default();
    std::fs::create_dir_all(memory)?;
    let (plain, coded, back) = (memory.join("trial"), memory.join("trial.mgenc"), memory.join("trial.back"));
    let clear = || [&plain, &coded, &back].iter().for_each(|f| drop(std::fs::remove_file(f)));
    clear();
    let trial = || -> Result<()> {
        std::fs::write(&plain, "MarGib Files")?;
        encrypt_into(&mut std::fs::File::open(&plain)?, &mut std::fs::File::create_new(&coded)?, key, &cancel, &mut |_| {})?;
        decrypt(&coded, &back, password, &cancel)?;
        if std::fs::read(&back)? != b"MarGib Files" {
            return crate::fail("The encrypted file could not be opened again.");
        }
        Ok(std::fs::rename(&coded, memory.join("check.mgenc"))?)
    };
    let result = trial();
    clear();
    result
}

/// Whether this is the password of the backup. A file in one of the clouds tells it when this computer does not know.
/// False when there is none, then it has to be given like a new one.
pub fn fits_password(backup: &Backup, memory: &Path, password: &str) -> Result<bool> {
    let back = memory.join("check.back");
    let own = Some(memory.join("check.mgenc")).filter(|f| crate::crypt::salt_of(f).is_some_and(|salt| backup.salt == Some(salt)));
    let Some(check) = own.or_else(|| super::look::smallest_coded(backup)) else { return Ok(false) };
    std::fs::create_dir_all(memory)?;
    let _ = std::fs::remove_file(&back);
    let result = crate::crypt::decrypt(&check, &back, password, &crate::Cancel::default());
    let _ = std::fs::remove_file(&back);
    result.map(|()| true)
}
