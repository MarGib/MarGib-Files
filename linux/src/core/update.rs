//! Finds a newer version among those that are published on the server of the author or on GitHub.

use gtk::glib;
use std::cmp::Ordering;
use std::collections::HashMap;
use std::net::IpAddr;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Command, Stdio};
use tinyjson::JsonValue;

/// The version of the package. Trial packages have an ending: "3.2.1~beta4".
pub const VERSION: &str = match option_env!("MARGIB_VERSION") {
    Some(version) => version,
    None => env!("CARGO_PKG_VERSION"),
};

/// "MarGib Files 3.2.1"
pub fn name() -> String {
    format!("MarGib Files {VERSION}")
}

pub const FILE: &str = "MarGibFiles-Ubuntu-amd64.deb";
/// The author's own server. This is the only place in the program with its address.
const SERVER: &str = "https://files.margib.smallhost.pl";
const GITHUB: &str = "https://github.com/MarGib/MarGib-Files/releases";

/// A place with published versions. A list of them never says where the files are, so it cannot send the program elsewhere.
#[derive(Clone, Debug, PartialEq)]
pub enum Source {
    /// A copy that somebody keeps for themselves: an address or a folder, see [`own_place`]
    Own(String),
    Server,
    GitHub,
}

impl Source {
    pub fn list(&self) -> String {
        match self {
            Source::Own(root) => format!("{root}/releases.json"),
            Source::Server => format!("{SERVER}/releases.json"),
            Source::GitHub => "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30".into(),
        }
    }

    pub fn file(&self, version: &str, name: &str) -> String {
        match self {
            Source::Own(root) => format!("{root}/{version}/{name}"),
            Source::Server => format!("{SERVER}/{version}/{name}"),
            Source::GitHub => format!("{GITHUB}/download/v{version}/{name}"),
        }
    }

    /// The page about a version. A copy may have only the files.
    pub fn page(&self, version: &str) -> String {
        if *self == Source::GitHub { format!("{GITHUB}/tag/v{version}") } else { format!("{SERVER}/{version}/") }
    }
}

/// The address or the folder of a copy as it was typed, without what the program adds by itself. None when it cannot be one.
pub fn own_place(typed: &str) -> Option<String> {
    let place = typed.trim();
    let place = place.strip_suffix("/releases.json").unwrap_or(place).trim_end_matches('/');
    if place.starts_with('/') {
        return Some(place.into());
    }
    let address = glib::Uri::parse(place, glib::UriFlags::NONE).ok()?;
    let is_plain = address.userinfo().is_none() && address.query().is_none() && address.fragment().is_none() && address.host().is_some_and(|h| !h.is_empty());
    (is_plain && is_allowed(place)).then(|| place.into())
}

/// Encrypted, or in the local network, where few servers have a certificate. The signature protects the files there as well.
pub fn is_allowed(address: &str) -> bool {
    let Ok(address) = glib::Uri::parse(address, glib::UriFlags::ENCODED) else { return false };
    match address.scheme().as_str() {
        "https" => true,
        "http" => address.host().is_some_and(|h| is_local(&h.to_ascii_lowercase())),
        _ => false,
    }
}

fn is_local(host: &str) -> bool {
    match host.parse() {
        Ok(IpAddr::V4(ip)) => ip.is_private() || ip.is_link_local() || ip.is_loopback(),
        Ok(IpAddr::V6(ip)) => ip.is_unique_local() || ip.is_unicast_link_local() || ip.is_loopback(),
        Err(_) => !host.is_empty() && (!host.contains(['.', ':']) || [".local", ".lan", ".internal", ".home.arpa"].iter().any(|end| host.ends_with(end))),
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    /// Where it is, the first place first
    pub from: Vec<Source>,
}

/// Numbers of a version, and the number of a trial one, which comes before the version itself.
fn parts(version: &str) -> Option<(Vec<u32>, u32)> {
    let (numbers, trial) = match version.split_once("~beta") {
        Some((numbers, trial)) => (numbers, trial.parse().ok()?),
        None => (version, u32::MAX),
    };
    let mut numbers = numbers.split('.').map(|n| n.parse().ok().filter(|_| n.len() < 5 && !n.starts_with('+'))).collect::<Option<Vec<u32>>>()?;
    if numbers.len() < 2 || numbers.len() > 4 {
        return None;
    }
    numbers.resize(4, 0);
    Some((numbers, trial))
}

/// None when one of them is not a version.
pub fn compare(a: &str, b: &str) -> Option<Ordering> {
    Some(parts(a)?.cmp(&parts(b)?))
}

/// The number in the name of a published version. It becomes a part of addresses, so it is three numbers and nothing else.
fn published(tag: &str) -> Option<&str> {
    let version = tag.strip_prefix('v').unwrap_or(tag);
    let is_number = |n: &str| (1..=4).contains(&n.len()) && n.bytes().all(|b| b.is_ascii_digit());
    (version.split('.').count() == 3 && version.split('.').all(is_number)).then_some(version)
}

/// The newest version after the given one that has a package and a signature. Not every version has something new for Ubuntu.
/// None when the answer is no list of versions.
pub fn newest(answer: &str, after: &str) -> Option<Option<String>> {
    let answer: JsonValue = answer.parse().ok()?;
    let text = |of: &JsonValue, key: &str| -> Option<String> { of.get::<HashMap<_, _>>()?.get(key)?.get::<String>().cloned() };
    let is = |of: &JsonValue, key: &str| of.get::<HashMap<_, _>>().and_then(|m| m.get(key)?.get::<bool>().copied()).unwrap_or(false);
    let mut best: Option<String> = None;
    for one in answer.get::<Vec<_>>()? {
        let Some(tag) = text(one, "tag_name").filter(|_| !is(one, "draft") && !is(one, "prerelease")) else { continue };
        let Some(version) = published(&tag) else { continue };
        let has = |name: &str| {
            let assets = one.get::<HashMap<_, _>>().and_then(|m| m.get("assets")?.get::<Vec<_>>());
            assets.is_some_and(|all| all.iter().any(|a| text(a, "name").as_deref() == Some(name)))
        };
        if compare(version, best.as_deref().unwrap_or(after)) == Some(Ordering::Greater) && has(FILE) && has(&format!("{FILE}.sig")) {
            best = Some(version.to_string());
        }
    }
    Some(best)
}

/// The highest version that the places have, and which of them have it.
pub fn choose(found: Vec<(Source, String)>) -> Option<Release> {
    let version = found.iter().map(|f| &f.1).max_by(|a, b| compare(a, b).unwrap_or(Ordering::Equal))?.clone();
    let from = found.into_iter().filter(|f| f.1 == version).map(|f| f.0).collect();
    Some(Release { version, from })
}

/// The version inside of a package. An old one with a right signature could be offered under a new number.
pub fn version_of(package: &Path) -> Option<String> {
    let output = Command::new("dpkg-deb").arg("--field").arg(package).arg("Version").stderr(Stdio::null()).output().ok()?;
    Some(String::from_utf8(output.stdout).ok()?.trim().to_string())
}

/// What the programs that install software hold for all of their work.
const LOCKS: [&str; 3] = ["/var/lib/dpkg/lock-frontend", "/var/lib/dpkg/lock", "/var/cache/apt/archives/lock"];

/// Whether the system is just installing something, by itself or for the user. Only the administrator may open its locks,
/// but everybody may read the list of those that are held.
pub fn is_system_installing() -> bool {
    let numbers: Vec<u64> = LOCKS.iter().filter_map(|l| Some(std::fs::metadata(l).ok()?.ino())).collect();
    std::fs::read_to_string("/proc/locks").is_ok_and(|held| is_held(&held, &numbers))
}

/// Looks for whole files with these numbers. A line is "1: POSIX  ADVISORY  WRITE 812 08:02:2662593 0 EOF"; one of a
/// program that still waits has "->" after its number.
pub fn is_held(locks: &str, numbers: &[u64]) -> bool {
    locks.lines().any(|line| {
        let words: Vec<&str> = line.split_whitespace().collect();
        let [_, "POSIX", _, "WRITE", _, file, "0", "EOF"] = words[..] else { return false };
        file.rsplit(':').next().and_then(|n| n.parse().ok()).is_some_and(|n| numbers.contains(&n))
    })
}
