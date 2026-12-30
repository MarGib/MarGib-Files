//! Folders that a cloud looks after. Found by what its programs say about themselves, without signing in anywhere.

use crate::disks::{self, Mount, Space};
use crate::store;
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Read};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;
use tinyjson::JsonValue;

/// The services that a folder can be said to belong to. The first ones stand first in the sidebar.
pub const SERVICES: [&str; 10] = ["iCloud Drive", "Google Drive", "OneDrive", "Dropbox", "Box", "MEGA", "Nextcloud", "ownCloud", "pCloud", "Proton Drive"];
const FIRST: usize = 4;
/// Folders with these names in the home folder are believed without anything else.
const KNOWN: [(&str, &str); 7] =
    [("OneDrive", "OneDrive"), ("Google Drive", "Google Drive"), ("Dropbox", "Dropbox"), ("Nextcloud", "Nextcloud"), ("MEGA", "MEGA"), ("MEGASync", "MEGA"), ("MEGAsync", "MEGA")];
/// The disk of pCloud. Without its program an empty folder stays there, and what lies in it goes nowhere.
const PCLOUD: &str = "pCloudDrive";
/// Where the program of MEGA keeps its things: from its package, and from Flatpak
const MEGA: [&str; 2] = [".local/share/data/Mega Limited/MEGAsync", ".var/app/nz.mega.MEGAsync/data/data/Mega Limited/MEGAsync"];
/// How long a running program may take to name its folders
const PATIENCE: Duration = Duration::from_millis(200);
/// Settings of other programs that are larger are not read
const MOST: u64 = 1 << 20;
/// What rclone says when the service does not tell its size
const UNKNOWN: i64 = 1 << 50;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Cloud {
    pub service: String,
    /// An address, the name of a company or of a server; empty when nothing says it
    pub account: String,
    /// None for an account that is not attached yet, and for a program whose folder was not found
    pub path: Option<PathBuf>,
    /// Attached like a disk, so its size is that of the account. Elsewhere the size is that of this computer.
    pub is_disk: bool,
    /// The user has shown the folder
    pub is_own: bool,
}

/// All clouds of a user. The disk is asked, so not for the window itself.
pub fn find(home: &Path, config: &Path, mounts: &[Mount], own: &[(String, PathBuf)]) -> Vec<Cloud> {
    let folder = |service: &str, account: String, path: PathBuf| Cloud { service: service.into(), account, path: Some(path), ..Default::default() };
    let mut found: Vec<Cloud> = mounts.iter().filter_map(mounted).collect();
    found.extend(dropbox(home).into_iter().map(|(account, path)| folder("Dropbox", account, path)));
    for (service, file) in [("Nextcloud", "Nextcloud/nextcloud.cfg"), ("ownCloud", "ownCloud/owncloud.cfg")] {
        found.extend(sync_folders(&read(&config.join(file))).into_iter().map(|(account, path)| folder(service, account, path)));
    }
    found.extend(onedrive(home, config).map(|path| folder("OneDrive", String::new(), path)));
    found.extend(mega(home).into_iter().map(|path| folder("MEGA", String::new(), path)));
    for entry in std::fs::read_dir(home).into_iter().flatten().flatten() {
        found.extend(entry.file_name().to_str().and_then(known).map(|(service, account)| folder(service, account.into(), entry.path())));
    }
    let own = own.iter().filter(|(_, path)| !path.ends_with(PCLOUD) || mounts.iter().any(|m| m.point == *path));
    found.extend(own.map(|(service, path)| Cloud { is_own: true, ..folder(service, String::new(), path.clone()) }));
    // The same folder can be named by its program, by a link in the home folder and by the user
    let mut seen = HashSet::new();
    found.retain(|c| c.path.as_ref().is_some_and(|p| p.is_absolute() && (c.is_disk || disks::is_folder(p)) && seen.insert(real(p))));
    let lost: Vec<_> = SERVICES.into_iter().filter(|s| is_installed(s, home) && found.iter().all(|c| c.service != *s)).collect();
    found.extend(lost.into_iter().map(|service| Cloud { service: service.into(), ..Default::default() }));
    found
}

/// Where a path leads. Servers are not asked.
fn real(path: &Path) -> PathBuf {
    if disks::is_near(path) { path.canonicalize().unwrap_or_else(|_| path.into()) } else { path.components().collect() }
}

/// "OneDrive - Firma" and "Dropbox (Firma)" are second accounts.
fn known(name: &str) -> Option<(&'static str, &str)> {
    KNOWN.iter().find_map(|(folder, service)| {
        let rest = name.strip_prefix(folder)?;
        let account = rest.strip_prefix(" - ").or_else(|| rest.strip_prefix(" (")?.strip_suffix(')'));
        if rest.is_empty() { Some((*service, "")) } else { Some((*service, account?)) }
    })
}

/// Whether the program of a service was ever set up here, for those that leave a known folder with settings.
pub fn has_program(service: &str, home: &Path, config: &Path) -> bool {
    match service {
        "Dropbox" => home.join(".dropbox").is_dir(),
        "OneDrive" => config.join("onedrive").is_dir(),
        "Nextcloud" => config.join("Nextcloud").is_dir(),
        "ownCloud" => config.join("ownCloud").is_dir(),
        "MEGA" => MEGA.iter().any(|place| home.join(place).is_dir()) || home.join(".megaCmd").is_dir(),
        "pCloud" => home.join(".pcloud").is_dir(),
        _ => true,
    }
}

/// Whether the program is here now, so that its folder can be expected.
fn is_installed(service: &str, home: &Path) -> bool {
    let program = match service {
        "Dropbox" => "dropbox",
        "MEGA" => "megasync",
        "Nextcloud" => "nextcloud",
        "ownCloud" => "owncloud",
        // One file that can lie anywhere
        "pCloud" => return home.join(".pcloud").is_dir(),
        _ => return false,
    };
    gtk::glib::find_program_in_path(program).is_some()
}

/// The folders of MEGA. Its settings are closed, but the running program names them to everyone who shows signs at files:
/// a line `A/home/alex/MEGA` for each, or `A.` when there is none.
fn mega(home: &Path) -> Vec<PathBuf> {
    let ask = |place: &str| -> std::io::Result<Vec<PathBuf>> {
        let line = UnixStream::connect(home.join(place).join("notify.socket"))?;
        line.set_read_timeout(Some(PATIENCE))?;
        // It keeps the line open, so silence is the end
        let lines = BufReader::new(line.take(MOST)).split(b'\n').map_while(Result::ok);
        Ok(lines.filter_map(|l| String::from_utf8(l).ok()?.strip_prefix('A').map(PathBuf::from)).filter(|p| p.is_absolute()).collect())
    };
    MEGA.iter().filter_map(|place| ask(place).ok()).flatten().collect()
}

fn mounted(mount: &Mount) -> Option<Cloud> {
    let kind = mount.kind.strip_prefix("fuse.")?.to_lowercase();
    let service = if kind == "rclone" {
        // Its own name for the service. What stands behind it is in a file with passwords, which stays closed.
        mount.source.to_str()?.split(':').next().filter(|n| !n.is_empty())?.to_string()
    } else if kind.starts_with("pcloud") {
        "pCloud".into()
    } else if kind == "google-drive-ocamlfuse" {
        "Google Drive".into()
    } else {
        return None;
    };
    Some(Cloud { service, path: Some(mount.point.clone()), is_disk: true, ..Default::default() })
}

/// The cloud behind an address of the system: accounts from the settings of Ubuntu.
pub fn of_address(address: &str) -> Option<Cloud> {
    let (scheme, rest) = address.split_once("://")?;
    let place = rest.split('/').next()?;
    let (user, host) = place.rsplit_once('@').unwrap_or(("", place));
    let (service, account) = match scheme {
        "google-drive" => ("Google Drive", place.to_string()),
        "onedrive" => ("OneDrive", place.to_string()),
        "dav" | "davs" if rest.contains("/remote.php/") => ("Nextcloud", if user.is_empty() { host.to_string() } else { format!("{user}@{host}") }),
        _ => return None,
    };
    let account = gtk::glib::Uri::unescape_string(&account, None).map_or(account, |a| a.to_string());
    Some(Cloud { service: service.into(), account, is_disk: true, ..Default::default() })
}

fn read(file: &Path) -> String {
    let is_small = file.metadata().is_ok_and(|m| m.is_file() && m.len() <= MOST);
    if is_small { std::fs::read(file).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default() } else { String::new() }
}

/// `{"personal": {"path": "/home/alex/Dropbox"}, "business": {"path": …}}`
fn dropbox(home: &Path) -> Vec<(String, PathBuf)> {
    let Ok(JsonValue::Object(accounts)) = read(&home.join(".dropbox/info.json")).parse::<JsonValue>() else { return Vec::new() };
    let path = |kind: &str| match accounts.get(kind)? {
        JsonValue::Object(a) => a.get("path")?.get::<String>().map(PathBuf::from),
        _ => None,
    };
    let personal = path("personal").map(|p| (String::new(), p));
    // The folder has the name of the company: "Dropbox (Firma)"
    let business = path("business").map(|p| {
        let account = p.file_name().and_then(|n| known(n.to_str()?)).map_or(String::new(), |k| k.1.into());
        (account, p)
    });
    personal.into_iter().chain(business).collect()
}

/// `sync_dir = "~/OneDrive"` of the program "onedrive"
fn onedrive(home: &Path, config: &Path) -> Option<PathBuf> {
    let folder = config.join("onedrive");
    folder.is_dir().then(|| {
        let text = read(&folder.join("config"));
        let chosen = text.lines().filter_map(|l| l.split_once('=')).find(|(key, _)| key.trim() == "sync_dir").map(|(_, v)| v.trim().trim_matches('"'));
        let chosen = chosen.unwrap_or("~/OneDrive");
        chosen.strip_prefix("~/").map_or_else(|| chosen.into(), |inside| home.join(inside))
    })
}

/// The folders of Nextcloud and ownCloud with their servers: `0\Folders\1\localPath=/home/alex/Nextcloud/` and `0\url=https://…`
fn sync_folders(text: &str) -> Vec<(String, PathBuf)> {
    let (mut servers, mut folders) = (HashMap::new(), Vec::new());
    let accounts = text.lines().skip_while(|l| l.trim() != "[Accounts]").skip(1).take_while(|l| !l.starts_with('['));
    for (key, value) in accounts.filter_map(|l| l.split_once('=')) {
        let parts: Vec<&str> = key.split('\\').collect();
        match parts[..] {
            [account, "url"] => {
                let address = unescaped(value);
                let host = address.split("://").last().and_then(|a| a.split('/').next()).unwrap_or_default();
                servers.insert(account, host.rsplit('@').next().unwrap_or_default().to_string());
            }
            [account, kind, _, "localPath"] if kind.starts_with("Folders") => folders.push((account, Path::new(&unescaped(value)).components().collect())),
            _ => {}
        }
    }
    folders.into_iter().map(|(account, path)| (servers.get(account).cloned().unwrap_or_default(), path)).collect()
}

/// A text as Qt writes it: maybe in quotes, `\\` for one of them and `\x142` for "ł".
fn unescaped(value: &str) -> String {
    let value = value.trim();
    let value = value.strip_prefix('"').and_then(|v| v.strip_suffix('"')).unwrap_or(value);
    let mut rest = value.chars().peekable();
    let mut units: Vec<u16> = Vec::with_capacity(value.len());
    while let Some(c) = rest.next() {
        let c = match (c, if c == '\\' { rest.next() } else { None }) {
            ('\\', Some('x')) => {
                let mut code = 0;
                while let Some(digit) = rest.peek().and_then(|d| d.to_digit(16)) {
                    code = (code << 4) | digit as u16;
                    rest.next();
                }
                units.push(code);
                continue;
            }
            ('\\', Some(other)) => other,
            _ => c,
        };
        units.extend(c.encode_utf16(&mut [0; 2]).iter());
    }
    String::from_utf16_lossy(&units)
}

/// In the order of the sidebar, always the same.
pub fn sort(clouds: &mut [Cloud]) {
    clouds.sort_by_cached_key(|c| {
        let place = SERVICES[..FIRST].iter().position(|s| *s == c.service).unwrap_or(FIRST);
        (place, c.service.to_lowercase(), c.account.to_lowercase(), c.path.clone())
    });
}

/// The names for the sidebar. The account stands there only when one service has several, and without the rest of an address.
pub fn names(clouds: &[Cloud]) -> Vec<String> {
    let with_account = |c: &Cloud| {
        let is_only = clouds.iter().filter(|o| o.service == c.service).count() == 1;
        let account = c.account.split_once('@').map_or(c.account.clone(), |(user, _)| format!("{user}@…"));
        if is_only || account.is_empty() { c.service.clone() } else { format!("{}, {account}", c.service) }
    };
    let names: Vec<String> = clouds.iter().map(with_account).collect();
    let is_double = |name: &String| names.iter().filter(|n| *n == name).count() > 1;
    let folder = |c: &Cloud| c.path.as_ref().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().into_owned()).filter(|n| *n != c.service);
    clouds.iter().zip(&names).map(|(c, name)| if is_double(name) { folder(c).map_or(name.clone(), |f| format!("{name}, {f}")) } else { name.clone() }).collect()
}

/// The room in the account of a cloud that is attached like a disk.
pub fn space(path: &Path) -> Option<Space> {
    let of_computer = |s: &Space| ["/".into(), gtk::glib::home_dir()].iter().any(|own| disks::space(own).is_some_and(|o| o.total == s.total));
    disks::space(path).filter(|s| s.total != UNKNOWN && !of_computer(s))
}

// ── What is known to the whole program ──

/// Every folder, also as the place where it really is, and whether its size is that of the account
static FOUND: Mutex<Vec<(PathBuf, bool)>> = Mutex::new(Vec::new());

pub fn set_found(clouds: &[Cloud]) {
    let both = |c: &Cloud| c.path.clone().map(|p| [(real(&p), c.is_disk), (p, c.is_disk)]);
    *FOUND.lock().unwrap() = clouds.iter().filter_map(both).flatten().collect();
}

/// Whether a path is in a cloud, and whether the size of its disk is that of the account.
pub fn around(path: &Path) -> Option<bool> {
    FOUND.lock().unwrap().iter().find(|(p, _)| path.starts_with(p)).map(|f| f.1)
}

/// Whether a cloud looks after the path, by all that is known and by the names alone.
pub fn is_cloud(path: &Path) -> bool {
    let has = |name: &str| KNOWN.iter().map(|k| k.0).chain(["pCloud", PCLOUD]).any(|c| name.strip_prefix(c).is_some_and(|rest| !rest.starts_with(char::is_alphabetic)));
    around(path).is_some() || path.components().any(|c| c.as_os_str().to_str().is_some_and(has))
}

// ── What the user has changed ──

/// Folders that the user has shown, and those that the sidebar does not show. In a file: `own|MEGA|/data/mega` and `hidden|/home/alex/Dropbox`.
#[derive(Clone, Default)]
pub struct Choices {
    pub own: Vec<(String, PathBuf)>,
    pub hidden: Vec<String>,
}

impl Choices {
    pub fn load() -> Self {
        let mut choices = Choices::default();
        for line in store::read_lines("clouds.ini") {
            match line.split_once('|') {
                Some(("own", rest)) => choices.own.extend(rest.split_once('|').map(|(service, path)| (service.into(), path.into()))),
                Some(("hidden", key)) => choices.hidden.push(key.into()),
                _ => {}
            }
        }
        choices
    }

    pub fn save(&self) {
        let own = self.own.iter().map(|(service, path)| format!("own|{service}|{}", path.display()));
        store::write_lines("clouds.ini", own.chain(self.hidden.iter().map(|key| format!("hidden|{key}"))));
    }

    pub fn hides(&self, cloud: &Cloud) -> bool {
        self.hidden.contains(&cloud.key())
    }

    /// Takes back what the user has added, and hides what was found.
    pub fn leave_out(&mut self, cloud: &Cloud) {
        if cloud.is_own { self.own.retain(|own| Some(&own.1) != cloud.path.as_ref()) } else { self.set_hidden(cloud, true) }
    }

    pub fn set_hidden(&mut self, cloud: &Cloud, is_hidden: bool) {
        self.hidden.retain(|key| *key != cloud.key());
        if is_hidden {
            self.hidden.push(cloud.key());
        }
    }
}

impl Cloud {
    /// Its program is here, and its folder was not found.
    pub fn is_lost(&self) -> bool {
        self.path.is_none() && !self.is_disk
    }

    /// What stays the same between two starts. An account of the system has no folder until it is attached.
    fn key(&self) -> String {
        if self.is_disk && !self.account.is_empty() {
            return format!("{}|{}", self.service, self.account);
        }
        self.path.as_ref().map_or_else(|| format!("{}|", self.service), |p| p.display().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mount(line: (&str, &str, &str)) -> Mount {
        Mount { kind: line.0.into(), source: line.1.into(), point: line.2.into(), read_only: false }
    }

    #[test]
    fn programs_say_where_their_folders_are() {
        let home = std::env::temp_dir().join(format!("margib-clouds-{}", std::process::id()));
        let config = home.join(".config");
        for folder in
            ["Dropbox", "Moved/Firma", "Chmura żółta", "Second", "Big/OneDrive", "MEGA", "Dropbox (Dom)", "Nextcloudy", ".dropbox", ".config/Nextcloud", ".config/onedrive"]
        {
            std::fs::create_dir_all(home.join(folder)).unwrap();
        }
        std::os::unix::fs::symlink(home.join("Big/OneDrive"), home.join("OneDrive")).unwrap();
        let at = home.display();
        std::fs::write(home.join(".dropbox/info.json"), format!(r#"{{"personal":{{"path":"{at}/Dropbox","is_team":false}},"business":{{"path":"{at}/Moved/Firma"}}}}"#)).unwrap();
        let cfg = format!(
            "[General]\n0\\Folders\\9\\localPath=/no\n[Accounts]\n0\\Folders\\1\\localPath=\"{at}/Chmura \\x17c\\xf3\\x142ta/\"\n0\\url=https://cloud.firma.pl/x\n0\\user=\"secret\"\n1\\FoldersWithPlaceholders\\2\\localPath={at}/Second\n1\\url=https://dom.pl\n2\\Folders\\1\\localPath={at}/gone\n[Other]\n"
        );
        std::fs::write(home.join(".config/Nextcloud/nextcloud.cfg"), cfg).unwrap();
        std::fs::write(home.join(".config/onedrive/config"), "# sync_dir = \"/no\"\nsync_dir = \"~/Big/OneDrive\"\n").unwrap();
        let mounts = [mount(("fuse.rclone", "zdjecia:2024", "/mnt/zdjecia")), mount(("fuse.pCloud.fs", "pCloud.fs", "/home/alex/pCloudDrive")), mount(("ext4", "/dev/sda1", "/"))];
        let mut found = find(&home, &config, &mounts, &[("MEGA".into(), home.join("MEGA")), ("Box".into(), home.join("Second/none"))]);
        sort(&mut found);
        let short = |c: &Cloud| c.path.as_ref().unwrap().display().to_string().replace(&format!("{at}/"), "");
        let all: Vec<_> = found.iter().map(|c| (c.service.as_str(), c.account.as_str(), short(c))).collect();
        let expected = [
            ("OneDrive", "", "Big/OneDrive"),
            ("Dropbox", "", "Dropbox"),
            ("Dropbox", "", "Moved/Firma"),
            ("Dropbox", "Dom", "Dropbox (Dom)"),
            ("MEGA", "", "MEGA"),
            ("Nextcloud", "cloud.firma.pl", "Chmura żółta"),
            ("Nextcloud", "dom.pl", "Second"),
            ("pCloud", "", "/home/alex/pCloudDrive"),
            ("zdjecia", "", "/mnt/zdjecia"),
        ];
        assert_eq!(all, expected.map(|(a, b, c)| (a, b, c.to_string())));
        assert_eq!(names(&found)[..4], ["OneDrive", "Dropbox", "Dropbox, Firma", "Dropbox, Dom"].map(String::from));
        assert_eq!(names(&found)[5], "Nextcloud, cloud.firma.pl");
        set_found(&found);
        assert_eq!(around(&home.join("OneDrive")), None);
        assert_eq!(around(&home.join("Big/OneDrive/a")), Some(false));
        assert_eq!(around(Path::new("/mnt/zdjecia/x")), Some(true));
        assert!(is_cloud(&home.join("Moved/Firma/a.jpg")) && !is_cloud(Path::new("/data/Firma")));
        // Broken files are left alone
        std::fs::write(home.join(".dropbox/info.json"), "{\"personal\":[").unwrap();
        std::fs::write(home.join(".config/Nextcloud/nextcloud.cfg"), [0xff, b'\\', b'x']).unwrap();
        assert_eq!(find(&home, &config, &[], &[]).len(), 4);
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn mega_and_pcloud() {
        use std::io::Write;
        let home = std::env::temp_dir().join(format!("margib-mega-{}", std::process::id()));
        for folder in ["Praca/zdjęcia", "MEGA", PCLOUD, ".pcloud", MEGA[0]] {
            std::fs::create_dir_all(home.join(folder)).unwrap();
        }
        let server = std::os::unix::net::UnixListener::bind(home.join(MEGA[0]).join("notify.socket")).unwrap();
        let text = format!("A{0}/MEGA\nA{0}/Praca/zdjęcia\nA{0}/gone\nA.\nD{0}/x\n", home.display());
        // The line stays open, as in the real program
        std::thread::spawn(move || {
            let mut open = Vec::new();
            for line in server.incoming() {
                let mut line = line.unwrap();
                line.write_all(text.as_bytes()).unwrap();
                open.push(line);
            }
        });
        let disk = home.join(PCLOUD);
        let own = [("pCloud".to_string(), disk.clone())];
        let short = |clouds: Vec<Cloud>| {
            clouds.into_iter().map(|c| (c.service.clone(), c.path.as_ref().map(|p| p.strip_prefix(&home).unwrap().display().to_string()), c.is_disk)).collect::<Vec<_>>()
        };
        let mega = [("MEGA".to_string(), Some("MEGA".to_string()), false), ("MEGA".into(), Some("Praca/zdjęcia".into()), false)];
        // Its program does not work: the empty folder is not a cloud, also when the user has shown it
        let found = find(&home, &home, &[], &own);
        assert!(found[2].is_lost());
        assert_eq!(names(&found), ["MEGA", "MEGA, zdjęcia", "pCloud"]);
        let mut choices = Choices::default();
        choices.leave_out(&found[2]);
        assert_eq!((choices.hidden[0].as_str(), choices.hides(&found[2]), choices.hides(&found[0])), ("pCloud|", true, false));
        assert_eq!(short(found), [&mega[..], &[("pCloud".into(), None, false)]].concat());
        // It works: one disk with the size of the account
        for kind in ["fuse.pcloud", "fuse.pCloud.fs"] {
            let found = find(&home, &home, &[mount((kind, "pCloud.fs", disk.to_str().unwrap()))], &own);
            assert_eq!(short(found), [&[("pCloud".into(), Some(PCLOUD.into()), true)], &mega[..]].concat());
        }
        assert!(["MEGA", "pCloud"].iter().all(|s| has_program(s, &home, &home) && !has_program(s, &home.join("none"), &home)));
        assert_eq!(["MEGASync", "MEGAsync", "MEGA", "MEGA Downloads", "MEGAsync Downloads"].map(|n| known(n).map(|k| k.0)), [Some("MEGA"), Some("MEGA"), Some("MEGA"), None, None]);
        assert!(is_cloud(Path::new("/x/MEGASync/a")) && is_cloud(&disk.join("a")) && is_cloud(Path::new("/x/pCloud Drive/a")) && !is_cloud(Path::new("/x/pCloudy/a")));
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn accounts_of_the_system_are_clouds() {
        let of = |a| of_address(a).map(|c| (c.service, c.account));
        assert_eq!(of("google-drive://alex%40example.com/"), Some(("Google Drive".into(), "alex@example.com".into())));
        assert_eq!(of("davs://alex@cloud.example.com/remote.php/webdav"), Some(("Nextcloud".into(), "alex@cloud.example.com".into())));
        assert_eq!(of("davs://example.com/files"), None);
        assert_eq!(of("sftp://praca/"), None);
        let two = ["alex@a.pl", "biuro@b.pl"].map(|a| Cloud { service: "Google Drive".into(), account: a.into(), ..Default::default() });
        assert_eq!(names(&two), ["Google Drive, alex@…", "Google Drive, biuro@…"]);
        assert_eq!(names(&two[..1]), ["Google Drive"]);
    }
}
