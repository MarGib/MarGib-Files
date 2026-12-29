//! Addresses of servers. Names and passwords inside of them are never shown and never leave this file.

use std::fmt::Write;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

#[derive(Clone, Debug, PartialEq)]
pub enum Address {
    OnlyHere,
    /// Owner and name of the repository
    GitHub(String, String),
    /// The name of the server, and the page of the repository when it is likely to have one
    Server(String, Option<String>),
    /// A folder on a disk
    Folder(String),
}

const SCHEMES: [&str; 5] = ["https", "http", "ssh", "git", "file"];

/// Whether Git only connects to an address. `ext::command` would run a program, and a dash would be an option.
pub fn is_plain(url: &str) -> bool {
    let scheme = url.split_once("://").map(|(scheme, _)| scheme);
    !url.is_empty() && !url.starts_with('-') && !url.contains("::") && !url.chars().any(char::is_control) && scheme.is_none_or(|s| SCHEMES.contains(&s))
}

impl Address {
    pub fn new(url: &str) -> Self {
        let (scheme, rest) = match url.split_once("://") {
            Some(("file", path)) => return Address::Folder(path.into()),
            Some((scheme, rest)) => (scheme, rest.split_once('/').unwrap_or((rest, ""))),
            // `git@github.com:owner/name`, but `./a:b` is a folder
            None => match url.split_once(':') {
                Some((host, path)) if !host.contains('/') => ("ssh", (host, path)),
                _ => return Address::Folder(url.into()),
            },
        };
        let (host, path) = rest;
        let host = host.rsplit_once('@').map_or(host, |(_, host)| host);
        let bare = if host.starts_with('[') { host.split_inclusive(']').next().unwrap_or(host) } else { host.split(':').next().unwrap_or(host) };
        let bare = bare.to_ascii_lowercase();
        let path = path.split(['?', '#']).next().unwrap_or("").trim_matches('/');
        let path = path.strip_suffix(".git").unwrap_or(path);
        if matches!(bare.as_str(), "github.com" | "www.github.com" | "ssh.github.com")
            && let Some((owner, name)) = path.split_once('/')
            && !name.contains('/')
        {
            return Address::GitHub(owner.into(), name.into());
        }
        let page = (scheme == "https" && !path.is_empty()).then(|| format!("https://{}/{path}", host.to_ascii_lowercase()));
        Address::Server(bare, page)
    }

    pub fn page(&self) -> Option<String> {
        match self {
            Address::GitHub(owner, name) => Some(format!("https://github.com/{}/{}", escaped(owner), escaped(name))),
            Address::Server(_, page) => page.clone(),
            _ => None,
        }
    }

    /// The page of a file or a folder at a commit or on a branch. Only for GitHub, others have pages of their own form.
    pub fn page_of(&self, version: &str, path: &Path, is_folder: bool) -> Option<String> {
        let Address::GitHub(..) = self else { return None };
        let kind = if is_folder { "tree" } else { "blob" };
        let page = format!("{}/{kind}/{}", self.page()?, escaped(version));
        Some(if path.as_os_str().is_empty() { page } else { format!("{page}/{}", escaped_bytes(path.as_os_str().as_bytes())) })
    }
}

fn escaped(text: &str) -> String {
    escaped_bytes(text.as_bytes())
}

fn escaped_bytes(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut out, b| {
        if b.is_ascii_alphanumeric() || b"-._~/".contains(b) {
            out.push(*b as char);
        } else {
            let _ = write!(out, "%{b:02X}");
        }
        out
    })
}

/// A message of Git without names and passwords in addresses.
pub fn cleaned(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(at) = rest.find("://") {
        let (before, after) = rest.split_at(at + 3);
        out.push_str(before);
        let end = after.find(|c: char| c == '/' || c.is_whitespace() || matches!(c, '\'' | '"')).unwrap_or(after.len());
        let host = after[..end].rsplit_once('@').map_or(0, |(secret, _)| secret.len() + 1);
        rest = &after[host..];
    }
    out + rest
}
