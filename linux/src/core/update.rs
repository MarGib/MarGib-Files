//! Finds a newer version among those that are published on GitHub.

use std::cmp::Ordering;
use tinyjson::JsonValue;

/// The version of the package. Trial packages have an ending: "3.2.1~beta4".
pub const VERSION: &str = match option_env!("MARGIB_VERSION") {
    Some(version) => version,
    None => env!("CARGO_PKG_VERSION"),
};
pub const FILE: &str = "MarGibFiles-Ubuntu-amd64.deb";
pub const FEED: &str = "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30";
const FILES: &str = "https://github.com/MarGib/MarGib-Files/releases/";

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    /// Addresses of the package, of its signature, and of the page about the version
    pub file: String,
    pub signature: String,
    pub page: String,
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

/// The newest version after the given one that has a package and a signature. Not every version has something new for Ubuntu.
/// Files come only from the page of the program, or from a folder that stands in for it in a trial.
pub fn newest(answer: &str, after: &str, folder: Option<&str>) -> Option<Release> {
    let answer: JsonValue = answer.parse().ok()?;
    let text = |of: &JsonValue, key: &str| -> Option<String> { of.get::<std::collections::HashMap<_, _>>()?.get(key)?.get::<String>().cloned() };
    let is = |of: &JsonValue, key: &str| of.get::<std::collections::HashMap<_, _>>().and_then(|m| m.get(key)?.get::<bool>().copied()).unwrap_or(false);
    let mut best: Option<Release> = None;
    for one in answer.get::<Vec<_>>()? {
        let Some(tag) = text(one, "tag_name").filter(|_| !is(one, "draft") && !is(one, "prerelease")) else { continue };
        let version = tag.strip_prefix('v').unwrap_or(&tag);
        if compare(version, best.as_ref().map_or(after, |b| &b.version)) != Some(Ordering::Greater) {
            continue;
        }
        let assets = one.get::<std::collections::HashMap<_, _>>().and_then(|m| m.get("assets")?.get::<Vec<_>>());
        let address = |name: &str| {
            let asset = assets?.iter().find(|a| text(a, "name").as_deref() == Some(name))?;
            match folder {
                Some(folder) => Some(format!("{folder}/{version}/{name}")),
                None => text(asset, "browser_download_url").filter(|a| a.starts_with(FILES)),
            }
        };
        if let (Some(file), Some(signature)) = (address(FILE), address(&format!("{FILE}.sig"))) {
            let page = text(one, "html_url").filter(|a| a.starts_with(FILES)).unwrap_or_default();
            best = Some(Release { version: version.to_string(), file, signature, page });
        }
    }
    best
}
