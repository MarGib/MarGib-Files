//! The list of the user's projects in the sidebar. An entry of a kind that this version does not know stays in the file.

use crate::store::{read_text, write_lines};
use crate::www::site::Website;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use tinyjson::JsonValue;

const FILE: &str = "projects.json";
/// A folder with a Git repository
pub const GIT: &str = "git";
/// A folder and the one on a server that belongs to it
pub const WEBSITE: &str = "www";

pub type Fields = HashMap<String, JsonValue>;

#[derive(Clone, Debug, PartialEq)]
pub struct Project {
    pub path: PathBuf,
    pub name: String,
}

pub struct Projects {
    entries: Vec<JsonValue>,
}

fn read_site(entry: &JsonValue) -> Option<Website> {
    let fields: &Fields = entry.get()?;
    (fields.get("kind")?.get::<String>()? == WEBSITE).then_some(())?;
    Website::read(fields)
}

fn read(entry: &JsonValue) -> Option<Project> {
    let fields: &Fields = entry.get()?;
    let text = |name: &str| fields.get(name)?.get::<String>().filter(|t| !t.is_empty());
    (text("kind")? == GIT).then_some(())?;
    let path = PathBuf::from(text("path")?);
    let name = text("name").cloned().unwrap_or_else(|| crate::names::display_name(&path));
    path.is_absolute().then_some(Project { path, name })
}

impl Projects {
    pub fn load() -> Self {
        Self::parse(&read_text(FILE))
    }

    fn parse(text: &str) -> Self {
        Projects { entries: text.parse::<JsonValue>().ok().and_then(|list| list.try_into().ok()).unwrap_or_default() }
    }

    fn lines(&self) -> Vec<String> {
        let last = self.entries.len();
        let entries = self.entries.iter().enumerate().filter_map(|(n, e)| Some(format!("{}{}", e.stringify().ok()?, if n + 1 < last { "," } else { "" })));
        ["[".to_string()].into_iter().chain(entries).chain(["]".to_string()]).collect()
    }

    /// Repositories, in the order in which they came.
    pub fn list(&self) -> Vec<Project> {
        self.entries.iter().filter_map(read).collect()
    }

    pub fn has(&self, path: &Path) -> bool {
        self.entries.iter().filter_map(read).any(|p| p.path == path)
    }

    /// Whether it was not there yet.
    pub fn add(&mut self, path: &Path) -> bool {
        let Some(text) = path.to_str().filter(|_| !self.has(path)) else { return false };
        let fields = [("kind", GIT.to_string()), ("path", text.into()), ("name", crate::names::display_name(path))];
        self.entries.push(JsonValue::from(fields.into_iter().map(|(key, value)| (key.to_string(), JsonValue::from(value))).collect::<HashMap<_, _>>()));
        write_lines(FILE, self.lines());
        true
    }

    pub fn websites(&self) -> Vec<Website> {
        self.entries.iter().filter_map(read_site).collect()
    }

    /// Puts it in the place of the one with the same id, or at the end.
    pub fn put_website(&mut self, site: &Website) {
        let entry = JsonValue::from(site.write());
        match self.entries.iter().position(|e| read_site(e).is_some_and(|s| s.id == site.id)) {
            Some(at) => self.entries[at] = entry,
            None => self.entries.push(entry),
        }
        write_lines(FILE, self.lines());
    }

    pub fn remove_website(&mut self, id: &str) {
        self.entries.retain(|e| read_site(e).is_none_or(|s| s.id != id));
        write_lines(FILE, self.lines());
    }

    /// Only from the list; the files stay.
    pub fn remove(&mut self, path: &Path) {
        self.entries.retain(|e| read(e).is_none_or(|p| p.path != path));
        write_lines(FILE, self.lines());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sites::Site;

    #[test]
    fn websites_are_read_as_written() {
        let server = Site { protocol: "SFTP".into(), host: "example.org".into(), port: 2222, user: "jan".into(), folder: "/public_html".into(), ..Default::default() };
        let site = Website { address: "https://example.org/".into(), at_once: true, ..Website::new("blog", Path::new("/home/jan/blog"), server) };
        let entry = JsonValue::from(site.write());
        let projects = Projects::parse(&format!("[{}]", entry.stringify().unwrap()));
        assert_eq!(projects.websites(), [site.clone()]);
        assert!(projects.list().is_empty());
        let address = |path: &str| site.address_of(Path::new(path)).unwrap();
        assert_eq!(
            [address("a b/ż#.html"), address("index.html"), address("posts/index.php"), address("")].join(" "),
            "https://example.org/a%20b/%C5%BC%23.html https://example.org/ https://example.org/posts/ https://example.org/"
        );
        assert!(Website { address: "javascript:alert(1)".into(), ..site.clone() }.address_of(Path::new("")).is_none());
        assert!(Website { here: "blog".into(), ..site }.write().get("path").is_some());
    }

    #[test]
    fn unknown_kinds_are_kept() {
        let text = r#"[{"kind":"git","path":"/a/blog","name":"blog"},{"kind":"later","server":"x"},{"kind":"git","path":"/b"}]"#;
        let mut projects = Projects::parse(text);
        assert_eq!(projects.list(), [("/a/blog", "blog"), ("/b", "b")].map(|(path, name)| Project { path: path.into(), name: name.into() }));
        projects.entries.retain(|e| read(e).is_none());
        let again = Projects::parse(&projects.lines().join("\n"));
        assert!(again.list().is_empty() && again.entries.len() == 1);
        assert!(Projects::parse("nonsense").entries.is_empty());
    }
}
