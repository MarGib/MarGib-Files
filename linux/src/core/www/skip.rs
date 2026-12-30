//! Files of a website that stay where they are.

use crate::patterns::fits;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

pub const USUAL: [&str; 26] = [
    ".git",
    ".svn",
    ".hg",
    "node_modules",
    ".env*",
    "*.pem",
    "*.key",
    "*.p12",
    "*.pfx",
    "id_rsa*",
    "id_ed25519*",
    ".DS_Store",
    "._*",
    "Thumbs.db",
    "desktop.ini",
    ".idea",
    ".vscode",
    "*.swp",
    "*.swo",
    "*~",
    ".#*",
    "*.tmp",
    "*.part",
    "*.mgpart",
    ".mg-*.part",
    ".mg-*.old",
];

/// Anybody could read passwords from these if they were on the server.
const SECRET: [&str; 7] = [".env*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*", "id_ed25519*"];

/// A rule without a slash fits a name in any folder, one with a slash in front only at the top.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Skip(Vec<String>);

impl Skip {
    pub fn new<S: AsRef<str>>(rules: impl IntoIterator<Item = S>) -> Self {
        Skip(rules.into_iter().map(|r| r.as_ref().trim().trim_end_matches('/').to_string()).filter(|r| !r.is_empty()).collect())
    }

    pub fn usual() -> Self {
        Self::new(USUAL)
    }

    pub fn rules(&self) -> &[String] {
        &self.0
    }

    /// Whether this file or folder is left out, by its path from the folder of the website. The folders above were asked before.
    pub fn has(&self, path: &Path) -> bool {
        let name = path.file_name().unwrap_or_default().as_bytes();
        // What this program leaves behind for a moment is never a part of the website
        is_own(path)
            || self.0.iter().any(|rule| match rule.strip_prefix('/') {
                Some(top) => fits(top.as_bytes(), path.as_os_str().as_bytes()),
                None => fits(rule.as_bytes(), name),
            })
    }

    /// The same with the folders above.
    pub fn has_within(&self, path: &Path) -> bool {
        path.ancestors().filter(|p| !p.as_os_str().is_empty()).any(|p| self.has(p))
    }
}

/// A file of this program that is only on its way.
pub fn is_own(path: &Path) -> bool {
    let name = path.file_name().unwrap_or_default().as_bytes();
    name.starts_with(b".mg-") && (name.ends_with(b".part") || name.ends_with(b".old"))
}

pub fn is_secret(rule: &str) -> bool {
    SECRET.contains(&rule)
}

/// A file that usually holds passwords.
pub fn holds_secrets(path: &Path) -> bool {
    let name = path.file_name().unwrap_or_default().as_bytes();
    SECRET.iter().any(|rule| fits(rule.as_bytes(), name))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rules() {
        let skip = Skip::new(["/stats", "node_modules/", "*.log", "/img/raw*"]);
        for (path, is_left) in
            [("stats", true), ("a/stats", false), ("a/node_modules", true), ("x.log", true), ("a/b.LOG", false), ("img/raw 1", true), ("a/img/raw", false), (".mg-12.part", true)]
        {
            assert_eq!(skip.has(Path::new(path)), is_left, "{path}");
        }
        assert!(skip.has_within(Path::new("a/node_modules/x/y.js")) && !skip.has_within(Path::new("a/x/y.js")));
        let usual = Skip::usual();
        assert!(usual.has(Path::new("a/.env.local")) && !usual.has(Path::new(".htaccess")) && !usual.has(Path::new(".well-known")) && !usual.has(Path::new("vendor")));
        assert!(holds_secrets(Path::new("a/.env")) && !holds_secrets(Path::new("a/env")));
    }
}
