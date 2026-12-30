//! A website as the user has saved it, and what the program remembers about it.

use super::compare::{Row, Theirs};
use super::kept::Kept;
use super::record::{Record, There};
use super::skip::Skip;
use crate::Result;
use crate::projects::{Entry, Fields};
use crate::sites::Site;
use gtk::glib;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tinyjson::JsonValue;

#[derive(Clone, Debug, PartialEq)]
pub struct Website {
    /// Names its files in the folder of the program
    pub id: String,
    pub name: String,
    pub here: PathBuf,
    /// Without the folder and never with a password
    pub server: Site,
    pub there: PathBuf,
    /// Where visitors find it
    pub address: String,
    pub skip: Skip,
    pub at_once: bool,
    pub together: bool,
    /// The user agreed that files are written where they are, because this server cannot replace them in one step
    pub direct: bool,
    /// The fingerprint of a certificate that the user has accepted
    pub certificate: String,
}

impl Entry for Website {
    const KIND: &str = "www";

    fn id(&self) -> &str {
        &self.id
    }

    fn read(fields: &Fields) -> Option<Website> {
        let text = |name: &str| fields.get(name).and_then(|f| f.get::<String>()).cloned().unwrap_or_default();
        let flag = |name: &str| fields.get(name).and_then(|f| f.get::<bool>()).copied().unwrap_or(false);
        let rules: Vec<String> = fields.get("skip")?.get::<Vec<JsonValue>>()?.iter().filter_map(|r| r.get::<String>().cloned()).collect();
        let id = text("id");
        let is_known = !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric());
        let server = Site { protocol: text("protocol"), host: text("host"), port: text("port").parse().ok()?, user: text("user"), ..Default::default() };
        let site = Website {
            id,
            name: text("name"),
            here: text("path").into(),
            server,
            there: text("folder").into(),
            address: text("address"),
            skip: Skip::new(rules),
            at_once: flag("atOnce"),
            together: flag("together"),
            direct: flag("direct"),
            certificate: text("certificate"),
        };
        (is_known && site.here.is_absolute() && site.there.is_absolute()).then_some(site)
    }

    fn write(&self) -> Fields {
        let text = |t: &str| JsonValue::from(t.to_string());
        let rules: Vec<JsonValue> = self.skip.rules().iter().map(|r| text(r)).collect();
        let fields = [
            ("id", text(&self.id)),
            ("name", text(&self.name)),
            ("path", text(&self.here.to_string_lossy())),
            ("protocol", text(&self.server.protocol)),
            ("host", text(&self.server.host)),
            ("port", text(&self.server.port.to_string())),
            ("user", text(&self.server.user)),
            ("folder", text(&self.there.to_string_lossy())),
            ("address", text(&self.address)),
            ("skip", rules.into()),
            ("atOnce", self.at_once.into()),
            ("together", self.together.into()),
            ("direct", self.direct.into()),
            ("certificate", text(&self.certificate)),
        ];
        fields.into_iter().map(|(key, value)| (key.to_string(), value)).collect()
    }
}

impl Website {
    pub fn new(name: &str, here: &Path, server: Site) -> Website {
        Website {
            id: super::ask::random_name(),
            name: name.into(),
            here: here.into(),
            there: PathBuf::from(&server.folder),
            server: Site { folder: String::new(), ..server },
            address: String::new(),
            skip: Skip::usual(),
            at_once: false,
            together: true,
            direct: false,
            certificate: String::new(),
        }
    }

    /// The address of a file for visitors. A page that stands for its folder is the folder.
    pub fn address_of(&self, path: &Path) -> Option<String> {
        let top = self.address.trim().trim_end_matches('/');
        let is_web = ["http://", "https://"].iter().any(|s| top.len() > s.len() && top.get(..s.len()).is_some_and(|start| start.eq_ignore_ascii_case(s)));
        let is_index = path.file_stem().is_some_and(|s| s == "index") && path.extension().is_some();
        let path = if is_index { path.parent().unwrap_or(path) } else { path };
        let end = if is_index && !path.as_os_str().is_empty() { "/" } else { "" };
        is_web.then(|| format!("{top}/{}{end}", glib::Uri::escape_bytes(path.as_os_str().as_encoded_bytes(), Some("/"))))
    }

    fn folder(&self) -> PathBuf {
        glib::user_data_dir().join("margib-files/websites").join(&self.id)
    }

    /// Forgets everything about it. Neither side loses a file.
    pub fn erase(&self) {
        let _ = std::fs::remove_dir_all(self.folder());
    }
}

/// The record and the earlier versions of one website, open for all who work with it.
pub struct Books {
    pub record: Mutex<Record>,
    pub kept: Kept,
    /// None before the first look at the server
    pub theirs: Mutex<Option<Theirs>>,
}

impl Books {
    pub fn open(site: &Website) -> Result<Books> {
        Self::open_at(&site.folder())
    }

    pub fn open_at(folder: &Path) -> Result<Books> {
        let kept = Kept::new(folder)?;
        let record = Record::open(&folder.join("record"));
        kept.tidy(&record);
        Ok(Books { record: Mutex::new(record), kept, theirs: Mutex::default() })
    }

    pub fn record(&self) -> std::sync::MutexGuard<'_, Record> {
        self.record.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn theirs(&self) -> std::sync::MutexGuard<'_, Option<Theirs>> {
        self.theirs.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// What this program has just done on the server or seen there.
    pub fn now_there(&self, row: &Row, there: Option<There>) {
        if let Some(theirs) = &mut *self.theirs() {
            match there {
                Some(there) => drop(theirs.files.insert(row.path.clone(), (row.there_path.clone(), there))),
                None => drop(theirs.files.remove(&row.path)),
            }
        }
    }
}
