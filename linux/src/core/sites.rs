//! Servers that the user has saved, and the addresses made from them.

use crate::store::{read_lines, write_lines};
use gtk::glib;
use std::path::{Component, Path};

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
        let user = if self.user.is_empty() || self.is_anonymous() { String::new() } else { format!("{}@", glib::Uri::escape_string(&self.user, None, false)) };
        let port = if self.port == usual_port(&self.protocol) { String::new() } else { format!(":{}", self.port) };
        format!("{scheme}://{user}{host}{port}")
    }

    pub fn uri(&self) -> String {
        self.address() + &glib::Uri::escape_string(&self.folder, Some("/"), false)
    }

    /// The server of an address such as `sftp://jan@example.org:2222/folder`. None for what is no website.
    pub fn at(address: &str) -> Option<Site> {
        let (scheme, rest) = address.split_once("://")?;
        let (protocol, usual) = match scheme {
            "sftp" => ("SFTP", 22),
            "ftps" => ("FTPS", 21),
            "ftpis" => ("FTPS", 990),
            "ftp" => ("FTP", 21),
            _ => return None,
        };
        let (place, folder) = rest.find('/').map_or((rest, ""), |at| rest.split_at(at));
        let (user, host) = place.rsplit_once('@').unwrap_or(("", place));
        let (host, port) = match host.rsplit_once(':') {
            Some((host, port)) if !port.ends_with(']') => (host, port.parse().ok()?),
            _ => (host, usual),
        };
        let plain = |text: &str| glib::Uri::unescape_string(text, None).map(String::from);
        let host = clean_host(host.trim_start_matches('[').trim_end_matches(']'))?;
        Some(Site { name: host.clone(), protocol: protocol.into(), host, port, user: plain(user)?, folder: plain(folder)?, keeps_password: false })
    }

    /// SFTP has no guests: without a name, the settings of ssh or the name of the account decide.
    pub fn is_anonymous(&self) -> bool {
        self.protocol != "SFTP" && (self.user.is_empty() || self.user == "anonymous")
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

/// The address of a path on a server that the system shows as a folder: `sftp://jan@example.org/folder/file`. It never holds a password.
pub fn address_of(path: &Path) -> Option<String> {
    let mut parts = path.components().skip_while(|c| c.as_os_str() != "gvfs").skip(1);
    // "sftp:host=example.org,port=2222,user=jan", with the values written as in addresses
    let (kind, rest) = parts.next()?.as_os_str().to_str()?.split_once(':')?;
    let value = |key: &str| rest.split(',').find_map(|part| part.strip_prefix(key)?.strip_prefix('=')).filter(|v| !v.is_empty());
    let (scheme, host, share) = match kind {
        "sftp" | "ftp" | "ftps" | "ftpis" => (kind, value("host")?, String::new()),
        "smb-share" => ("smb", value("server")?, format!("/{}", value("share")?)),
        _ => return None,
    };
    let domain = value("domain").map(|d| format!("{d};")).unwrap_or_default();
    let user = value("user").filter(|u| *u != "anonymous").map(|u| format!("{domain}{u}@")).unwrap_or_default();
    let port = value("port").map(|p| format!(":{p}")).unwrap_or_default();
    let host = glib::Uri::unescape_string(host, None)?;
    let mut address = format!("{scheme}://{user}{host}{port}{share}");
    for part in parts {
        let Component::Normal(name) = part else { return None };
        address.push('/');
        address += &match name.to_str() {
            Some(name) => glib::Uri::escape_string(name, None, true),
            None => glib::Uri::escape_bytes(name.as_encoded_bytes(), None),
        };
    }
    Some(address)
}

/// The name of the computer in an address.
pub fn host_of(address: &str) -> &str {
    let rest = address.split_once("://").map_or(address, |(_, rest)| rest);
    let place = rest.split('/').next().unwrap_or(rest);
    place.rsplit_once('@').map_or(place, |(_, host)| host)
}

/// Whether the text is an address of a server that can be opened.
pub fn is_address(text: &str) -> bool {
    ["sftp://", "ftp://", "ftps://", "ftpis://", "smb://"].iter().any(|s| text.starts_with(s) && text.len() > s.len())
}

/// The fingerprint in a question about the key of a server.
pub fn fingerprint(question: &str) -> Option<&str> {
    let start = &question[question.find("SHA256:")?..];
    let end = start[7..].find(|c: char| !c.is_ascii_alphanumeric() && c != '+' && c != '/').map_or(start.len(), |n| n + 7);
    (end > 7).then(|| &start[..end])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn servers_of_addresses() {
        for address in ["sftp://jan@example.org", "ftp://example.org:2121", "ftps://a%40b@example.org", "ftpis://x@example.org:990", "sftp://jan@[::1]:22022"] {
            let site = Site::at(&format!("{address}/public%20html/a")).unwrap();
            assert_eq!((site.address().as_str(), site.folder.as_str()), (address, "/public html/a"));
        }
        assert_eq!(Site::at("smb://example.org/x"), None);
    }

    #[test]
    fn addresses_of_paths() {
        let of = |p: &str| address_of(Path::new(p));
        assert_eq!(of("/run/user/1000/gvfs/sftp:host=example.org,user=jan/www/zdjęcia 1/a#b").as_deref(), Some("sftp://jan@example.org/www/zdjęcia%201/a%23b"));
        assert_eq!(of("/run/user/1000/gvfs/ftp:host=%5B::1%5D,port=2121,user=anonymous").as_deref(), Some("ftp://[::1]:2121"));
        assert_eq!(of("/run/user/1000/gvfs/smb-share:domain=firm,server=nas,share=my%20files,user=jan/a").as_deref(), Some("smb://firm;jan@nas/my%20files/a"));
        assert!(of("/home/jan/gvfs").is_none() && of("/home/jan/gvfs/a").is_none() && of("/run/user/1000/gvfs/mtp:host=Pixel/DCIM").is_none());
        // People read it without the signs of addresses
        let shown = |p: &str| crate::names::readable(Path::new(p));
        assert_eq!(shown("/run/user/1000/gvfs/ftp:host=example.org,port=2121,user=jan/www/zdjęcia 1/50%.jpg"), "ftp://jan@example.org:2121/www/zdjęcia 1/50%.jpg");
        assert_eq!(shown("/home/jan/gvfs/a b"), "/home/jan/gvfs/a b");
        assert_eq!(host_of("sftp://jan@example.org:2222/a@b"), "example.org:2222");
        assert!(is_address("sftp://nas") && !is_address("sftp://") && !is_address("/sftp://nas"));
    }

    #[test]
    fn keys_of_servers() {
        assert_eq!(fingerprint("tożsamość to „ED25519 SHA256:wBZnPLRqi/dKu77+zhIRQDOk”. Jeśli"), Some("SHA256:wBZnPLRqi/dKu77+zhIRQDOk"));
        assert!(fingerprint("differs from the key for the IP address").is_none() && fingerprint("SHA256:").is_none());
    }

    #[test]
    fn addresses() {
        let site = Site { protocol: "SFTP".into(), host: "example.org".into(), port: 22, user: "jan kowalski".into(), folder: "/zdjęcia 1".into(), ..Default::default() };
        assert_eq!(site.uri(), "sftp://jan%20kowalski@example.org/zdj%C4%99cia%201");
        let site = Site { protocol: "FTPS".into(), port: 2121, user: String::new(), folder: "/".into(), ..site };
        assert_eq!(site.uri(), "ftps://example.org:2121/");
        assert_eq!(Site { host: "::1".into(), port: 990, ..site }.uri(), "ftpis://[::1]:990/");
        // Without a name ssh decides, so nothing is sent
        let own = Site { protocol: "SFTP".into(), host: "nas".into(), port: 22, folder: "/".into(), ..Default::default() };
        assert!(own.uri() == "sftp://nas/" && !own.is_anonymous());
        assert_eq!(clean_host(" ftp://example.org/ ").as_deref(), Some("example.org"));
        assert!(clean_host("a b").is_none() && clean_host("-oProxy").is_none() && clean_host("x@y").is_none() && clean_host("").is_none());
        assert_eq!(share_address(r"\\server\My files").as_deref(), Some("smb://server/My%20files"));
        assert_eq!(share_address("smb://nas/a/b/").as_deref(), Some("smb://nas/a/b"));
        assert_eq!(share_address("nas").as_deref(), Some("smb://nas/"));
        assert!(share_address(r"\\").is_none());
    }
}
