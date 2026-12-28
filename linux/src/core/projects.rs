//! The list of the user's projects in the sidebar. An entry of a kind that this version does not know stays in the file.

use crate::store::{config_path, write_lines};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use tinyjson::JsonValue;

const FILE: &str = "projects.json";
/// A folder with a Git repository
pub const GIT: &str = "git";

#[derive(Clone, Debug, PartialEq)]
pub struct Project {
    pub path: PathBuf,
    pub name: String,
}

pub struct Projects {
    entries: Vec<JsonValue>,
}

fn read(entry: &JsonValue) -> Option<Project> {
    let fields: &HashMap<String, JsonValue> = entry.get()?;
    let text = |name: &str| fields.get(name)?.get::<String>().filter(|t| !t.is_empty());
    (text("kind")? == GIT).then_some(())?;
    let path = PathBuf::from(text("path")?);
    let name = text("name").cloned().unwrap_or_else(|| crate::names::display_name(&path));
    path.is_absolute().then_some(Project { path, name })
}

impl Projects {
    pub fn load() -> Self {
        Self::parse(&std::fs::read_to_string(config_path(FILE)).unwrap_or_default())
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

    /// Only from the list; the files stay.
    pub fn remove(&mut self, path: &Path) {
        self.entries.retain(|e| read(e).is_none_or(|p| p.path != path));
        write_lines(FILE, self.lines());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_kinds_are_kept() {
        let text = r#"[{"kind":"git","path":"/a/blog","name":"blog"},{"kind":"www","server":"x"},{"kind":"git","path":"/b"}]"#;
        let mut projects = Projects::parse(text);
        assert_eq!(projects.list(), [("/a/blog", "blog"), ("/b", "b")].map(|(path, name)| Project { path: path.into(), name: name.into() }));
        projects.entries.retain(|e| read(e).is_none());
        let again = Projects::parse(&projects.lines().join("\n"));
        assert!(again.list().is_empty() && again.entries.len() == 1);
        assert!(Projects::parse("nonsense").entries.is_empty());
    }
}
