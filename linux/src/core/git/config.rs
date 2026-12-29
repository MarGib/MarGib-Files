//! A careful reader of the settings of a repository. It understands only the plain form that Git itself writes for
//! ordinary settings. Whatever else is there makes the repository an unusual one, so a difference between
//! this reader and Git can lead to a needless question, never to a program that starts unasked.

use super::address::{Address, is_plain};
use std::collections::BTreeMap;

/// Settings that never start a program. `*` stands for any name in quotes.
const HARMLESS: &[(&str, &[&str])] = &[
    (
        "core",
        &[
            "repositoryformatversion",
            "filemode",
            "bare",
            "logallrefupdates",
            "ignorecase",
            "precomposeunicode",
            "symlinks",
            "autocrlf",
            "eol",
            "safecrlf",
            "longpaths",
            "quotepath",
            "worktree",
        ],
    ),
    ("extensions", &["objectformat", "refstorage", "worktreeconfig"]),
    ("remote *", &["url", "pushurl", "fetch", "tagopt", "prune", "gh-resolved"]),
    ("branch *", &["remote", "merge", "rebase", "description", "vscode-merge-base"]),
    ("submodule *", &["url", "active"]),
    ("user", &["name", "email"]),
    ("pull", &["rebase", "ff"]),
    ("push", &["default", "autosetupremote"]),
    ("fetch", &["prune"]),
    ("init", &["defaultbranch"]),
    ("lfs", &["repositoryformatversion"]),
];

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Remote {
    pub name: String,
    pub url: String,
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Config {
    /// In the order of the file
    pub remotes: Vec<Remote>,
    /// All addresses, also the second one of a remote and those only for sending
    pub addresses: Vec<String>,
    /// The remote of each branch, and the name of the branch there
    branches: BTreeMap<String, (String, String)>,
    /// Settings that the program does not know as harmless, as they are written
    pub unusual: Vec<String>,
    /// A repository without files, which is unusual only where there are files
    pub is_bare: bool,
    /// The folder with the files, which a repository inside of another one names
    pub worktree: Option<String>,
}

/// `[core]` or `[remote "origin"]`
fn section(line: &str) -> Option<(String, String)> {
    let inside = line.strip_prefix('[')?.strip_suffix(']')?;
    let (kind, name) = match inside.split_once(' ') {
        Some((kind, name)) => (kind, name.strip_prefix('"')?.strip_suffix('"')?),
        None => (inside, ""),
    };
    let is_plain = !kind.is_empty() && kind.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') && !name.contains(['"', '\\']);
    is_plain.then(|| (kind.to_ascii_lowercase(), name.to_string()))
}

/// `key = value`
fn setting(line: &str) -> Option<(String, &str)> {
    let (key, value) = line.split_once('=')?;
    let key = key.trim_matches([' ', '\t']);
    let is_name = key.starts_with(|c: char| c.is_ascii_alphabetic()) && key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
    let value = value.trim_matches([' ', '\t']);
    (is_name && !value.contains(['"', '\\', '#', ';'])).then(|| (key.to_ascii_lowercase(), value))
}

impl Config {
    /// Too large, or not a file that can be read.
    pub fn unreadable() -> Self {
        Config { unusual: vec!["config".into()], ..Self::default() }
    }

    pub fn parse(text: &[u8]) -> Self {
        let mut config = Config::default();
        let Ok(text) = std::str::from_utf8(text) else { return Self::unreadable() };
        let mut now: Option<(String, String)> = None;
        for line in text.split('\n') {
            let line = line.strip_suffix('\r').unwrap_or(line).trim_matches([' ', '\t']);
            if line.is_empty() || line.starts_with(['#', ';']) {
                continue;
            }
            if line.chars().any(|c| c.is_control() && c != '\t') {
                config.unusual.push(line.escape_debug().to_string());
            } else if line.starts_with('[') {
                now = section(line);
                if now.is_none() {
                    config.unusual.push(line.to_string());
                }
            } else {
                let known = now.as_ref().zip(setting(line)).filter(|((kind, name), (key, value))| config.take(kind, name, key, value));
                if known.is_none() {
                    let of = now.as_ref().map_or(String::new(), |(kind, name)| if name.is_empty() { format!("{kind}.") } else { format!("{kind}.{name}.") });
                    config.unusual.push(of + line);
                }
            }
        }
        // A branch can name an address in place of a remote
        let strange = |remote: &&String| *remote != "." && !config.remotes.iter().any(|r| r.name == **remote) && !remote.is_empty();
        let strange: Vec<_> = config.branches.values().map(|(remote, _)| remote).filter(strange).filter(|r| !is_word(r)).cloned().collect();
        config.unusual.extend(strange);
        config
    }

    /// Whether the setting is a harmless one.
    fn take(&mut self, kind: &str, name: &str, key: &str, value: &str) -> bool {
        let section = if name.is_empty() { kind.to_string() } else { format!("{kind} *") };
        // Only signing starts a program
        if key == "gpgsign" && ["commit", "tag"].contains(&kind) {
            return value.eq_ignore_ascii_case("false");
        }
        if !HARMLESS.iter().any(|(s, keys)| *s == section && keys.contains(&key)) {
            return false;
        }
        match (kind, key) {
            ("core", "bare") => {
                self.is_bare = value.eq_ignore_ascii_case("true");
                self.is_bare || value.eq_ignore_ascii_case("false")
            }
            ("core", "worktree") => {
                self.worktree = Some(value.into());
                true
            }
            ("remote", "url") => {
                if !self.remotes.iter().any(|r| r.name == name) {
                    self.remotes.push(Remote { name: name.into(), url: value.into() });
                }
                self.addresses.push(value.into());
                is_plain(value) && !name.starts_with('-')
            }
            ("remote", "pushurl") => {
                self.addresses.push(value.into());
                is_plain(value)
            }
            ("submodule", "url") => is_plain(value),
            ("branch", "remote") => {
                self.branches.entry(name.into()).or_default().0 = value.into();
                true
            }
            ("branch", "merge") => {
                self.branches.entry(name.into()).or_default().1 = value.into();
                true
            }
            _ => true,
        }
    }

    /// The remote that belongs to a branch, then the usual one, then any.
    pub fn remote_for(&self, branch: &str) -> Option<&Remote> {
        let named = |name: &str| self.remotes.iter().find(|r| r.name == name);
        self.branches.get(branch).and_then(|(remote, _)| named(remote)).or_else(|| named("origin")).or(self.remotes.first())
    }

    /// The branch of the server that a branch follows.
    pub fn upstream(&self, branch: &str) -> Option<(&str, &str)> {
        let (remote, merge) = self.branches.get(branch)?;
        self.remotes.iter().any(|r| r.name == *remote).then_some((remote, merge.strip_prefix("refs/heads/")?))
    }

    pub fn address_for(&self, branch: &str) -> Address {
        self.remote_for(branch).map_or(Address::OnlyHere, |r| Address::new(&r.url))
    }
}

/// A name of a remote that is only not there any more.
fn is_word(name: &str) -> bool {
    !name.starts_with('-') && name.chars().all(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.'))
}
