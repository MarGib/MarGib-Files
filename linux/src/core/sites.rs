//! Servers that the user has saved, and the addresses made from them.

use crate::store::{read_lines, write_lines};
use gtk::glib;

const FILE: &str = "sites.ini";
pub const PROTOCOLS: [&str; 3] = ["SFTP", "FTPS", "FTP"];

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Site {
    pub name: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    pub user: String,
    pub folder: String,
    /// The password is in the keyring of the system, never here
    pub keeps_password: bool,
}

pub fn usual_port(protocol: &str) -> u16 {
    if protocol == "SFTP" { 22 } else { 21 }
}

/// Only what may stand in the address of a computer, with or without its scheme in front.
pub fn clean_host(text: &str) -> Option<String> {
    let text = text.trim();
    let host = text.split_once("://").map_or(text, |(_, rest)| rest).trim_end_matches('/');
    let fits = |c: char| c.is_alphanumeric() || matches!(c, '.' | '-' | '_' | ':' | '[' | ']');
    (!host.is_empty() && !host.starts_with('-') && host.chars().all(fits)).then(|| host.to_string())
}

impl Site {
    /// The address of the server without a folder; it names the connection.
    pub fn address(&self) -> String {
        let scheme = match (self.protocol.as_str(), self.port) {
            ("SFTP", _) => "sftp",
            // Encrypted from the first byte, and not only after a greeting
            ("FTPS", 990) => "ftpis",
            ("FTPS", _) => "ftps",
            _ => "ftp",
        };
        let host = if self.host.contains(':') && !self.host.starts_with('[') { format!("[{}]", self.host) } else { self.host.clone() };
        let user = if self.is_anonymous() { String::new() } else { format!("{}@", glib::Uri::escape_string(&self.user, None, false)) };
        let port = if self.port == usual_port(&self.protocol) { String::new() } else { format!(":{}", self.port) };
        format!("{scheme}://{user}{host}{port}")
    }

    pub fn uri(&self) -> String {
        self.address() + &glib::Uri::escape_string(&self.folder, Some("/"), false)
    }

    pub fn is_anonymous(&self) -> bool {
        self.user.is_empty() || self.user == "anonymous"
    }
}

pub fn load() -> Vec<Site> {
    let read = |line: &String| {
        let mut parts = line.split('\t').map(str::to_string);
        let mut next = || parts.next();
        Some(Site { name: next()?, protocol: next()?, host: next()?, port: next()?.parse().ok()?, user: next()?, folder: next()?, keeps_password: next()? == "1" })
    };
    let mut sites: Vec<_> = read_lines(FILE).iter().filter_map(read).filter(|s| PROTOCOLS.contains(&s.protocol.as_str())).collect();
    sites.sort_by_key(|s| s.name.to_lowercase());
    sites
}

pub fn save(sites: &[Site]) {
    let line = |s: &Site| {
        let port = s.port.to_string();
        let parts = [s.name.as_str(), &s.protocol, &s.host, &port, &s.user, &s.folder, if s.keeps_password { "1" } else { "0" }].map(|p| p.replace('\t', " "));
        parts.join("\t")
    };
    write_lines(FILE, sites.iter().map(line));
}

/// The address of a shared folder of Windows, written in any of the usual ways.
pub fn share_address(text: &str) -> Option<String> {
    let text = text.trim().replace('\\', "/");
    let rest = text.strip_prefix("smb:").unwrap_or(&text).trim_start_matches('/');
    let (host, path) = rest.split_once('/').unwrap_or((rest, ""));
    let host = clean_host(host)?;
    Some(format!("smb://{host}/{}", glib::Uri::escape_string(path.trim_end_matches('/'), Some("/"), false)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses() {
        let site = Site { protocol: "SFTP".into(), host: "example.org".into(), port: 22, user: "jan kowalski".into(), folder: "/zdjęcia 1".into(), ..Default::default() };
        assert_eq!(site.uri(), "sftp://jan%20kowalski@example.org/zdj%C4%99cia%201");
        let site = Site { protocol: "FTPS".into(), port: 2121, user: String::new(), folder: "/".into(), ..site };
        assert_eq!(site.uri(), "ftps://example.org:2121/");
        assert_eq!(Site { host: "::1".into(), port: 990, ..site }.uri(), "ftpis://[::1]:990/");
        assert_eq!(clean_host(" ftp://example.org/ ").as_deref(), Some("example.org"));
        assert!(clean_host("a b").is_none() && clean_host("-oProxy").is_none() && clean_host("x@y").is_none() && clean_host("").is_none());
        assert_eq!(share_address(r"\\server\My files").as_deref(), Some("smb://server/My%20files"));
        assert_eq!(share_address("smb://nas/a/b/").as_deref(), Some("smb://nas/a/b"));
        assert_eq!(share_address("nas").as_deref(), Some("smb://nas/"));
        assert!(share_address(r"\\").is_none());
    }
}
