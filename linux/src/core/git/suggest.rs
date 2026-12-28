//! What can come next in a command that is being typed.

use super::branches::{Branch, Refs};
use super::typed::{COMMON, Names, Typing, Wanted, quoted, typing};
use super::{Access, Repository, Result};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

/// So many are shown.
pub const MOST: usize = 8;

/// What the window knows already.
#[derive(Clone, Default)]
pub struct Known {
    pub names: Arc<Names>,
    pub refs: Arc<Refs>,
    /// Changed files, from the folder of the repository
    pub changed: Arc<Vec<PathBuf>>,
    /// Descriptions of changes put aside, the newest first
    pub shelf: Arc<Vec<String>>,
    /// How often the user has typed a command
    pub counts: Arc<HashMap<String, usize>>,
    /// Git needs a moment for these in a large repository, so they are asked for once
    pub kept: Arc<Kept>,
}

#[derive(Default)]
pub struct Kept {
    options: Mutex<HashMap<String, Arc<Vec<String>>>>,
    /// All files under a folder, with a zero byte after each
    files: Mutex<Option<(PathBuf, Arc<Vec<u8>>)>>,
}

impl Kept {
    /// The files may be others now.
    pub fn forget_files(&self) {
        self.files.lock().unwrap().take();
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum About {
    /// The key of a text that says what it is for
    Words(&'static str),
    /// Who made the last commit, and when
    Person(String, i64),
    /// As it is
    Text(String),
    Nothing,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    Command,
    Option,
    Branch,
    ServerBranch,
    Tag,
    Server,
    Shelved,
    File,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Suggestion {
    pub kind: Kind,
    /// What is shown
    pub name: String,
    pub about: About,
    /// Where the typed text was found in the name, in bytes
    pub found: (usize, usize),
    /// The whole line after it was taken
    pub line: String,
}

/// What the most used commands are for.
const COMMANDS: [&str; COMMON.len()] = [
    "show what has changed|git",
    "show the history|git",
    "show the differences line by line|git",
    "choose files for the next commit|git",
    "record the chosen changes|git",
    "send commits to the server|git",
    "get commits and take them over|git",
    "look what is new on the server|git",
    "change to another branch|git",
    "list, create or delete branches|git",
    "change to a branch or bring files back|git",
    "take over the work of a branch|git",
    "bring back files as they were|git",
    "put changes aside for later|git",
    "show a commit or a file in a version|git",
    "move commits onto another branch|git",
    "move the branch to another commit|git",
    "undo a commit with a new one|git",
    "mark a version|git",
    "show who changed each line|git",
    "take over single commits|git",
    "list or change servers|git",
    "delete files that Git does not know|git",
    "delete files, also from Git|git",
    "rename or move a file|git",
    "search in the files of the repository|git",
    "show where branches have been|git",
    "find the commit that broke something|git",
    "read or change settings|git",
    "more working folders for one repository|git",
];

/// The most used options.
const OPTIONS: [(&str, &str, &str); 60] = [
    ("status", "--short", "only one line for each file|git"),
    ("status", "--branch", "with the branch and its distance|git"),
    ("status", "--ignored", "with ignored files|git"),
    ("log", "--oneline", "one line for each commit|git"),
    ("log", "--graph", "with lines for the branches|git"),
    ("log", "--all", "of all branches|git"),
    ("log", "--stat", "with changed files|git"),
    ("log", "--patch", "with all differences|git"),
    ("log", "--author=", "only of one person|git"),
    ("log", "--since=", "only from a date on|git"),
    ("log", "--grep=", "with a word in the description|git"),
    ("log", "--follow", "also from before a file was renamed|git"),
    ("show", "--stat", "with changed files|git"),
    ("show", "--name-only", "only names of files|git"),
    ("diff", "--staged", "of what is prepared for the commit|git"),
    ("diff", "--stat", "with changed files|git"),
    ("diff", "--name-only", "only names of files|git"),
    ("diff", "--word-diff", "word by word|git"),
    ("diff", "--ignore-all-space", "without differences in spaces|git"),
    ("add", "--all", "all changes, also deleted files|git"),
    ("add", "--update", "only files that Git knows|git"),
    ("add", "--dry-run", "only show what would happen|git"),
    ("commit", "--message=", "with this description|git"),
    ("commit", "--all", "all changes in known files|git"),
    ("commit", "--amend", "correct the last commit|git"),
    ("commit", "--no-edit", "keep the description|git"),
    ("push", "--set-upstream", "remember the branch of the server|git"),
    ("push", "--force-with-lease", "write over, unless there is something new|git"),
    ("push", "--force", "write over whatever is there|git"),
    ("push", "--tags", "with all tags|git"),
    ("push", "--delete", "delete a branch on the server|git"),
    ("pull", "--rebase", "own commits on top|git"),
    ("pull", "--ff-only", "only if there is nothing to join|git"),
    ("fetch", "--all", "from all servers|git"),
    ("fetch", "--prune", "forget branches that were deleted there|git"),
    ("fetch", "--tags", "with all tags|git"),
    ("switch", "--create", "create a branch and change to it|git"),
    ("switch", "--detach", "look at a version without a branch|git"),
    ("switch", "--discard-changes", "throw changes away|git"),
    ("checkout", "--force", "throw changes away|git"),
    ("branch", "--all", "with branches of the server|git"),
    ("branch", "--delete", "delete a branch that is taken over|git"),
    ("branch", "--move", "rename a branch|git"),
    ("branch", "--merged", "only those that are taken over|git"),
    ("merge", "--no-ff", "always with a commit of its own|git"),
    ("merge", "--squash", "as one change that is not recorded yet|git"),
    ("merge", "--abort", "go back to where it began|git"),
    ("rebase", "--continue", "go on after solving conflicts|git"),
    ("rebase", "--abort", "go back to where it began|git"),
    ("rebase", "--onto", "onto another commit|git"),
    ("restore", "--staged", "take out of the next commit|git"),
    ("restore", "--source=", "from another version|git"),
    ("reset", "--soft", "keep files and what is prepared|git"),
    ("reset", "--mixed", "keep files|git"),
    ("reset", "--hard", "throw changes away|git"),
    ("stash", "--include-untracked", "with new files|git"),
    ("tag", "--delete", "delete a tag|git"),
    ("tag", "--list", "only show|git"),
    ("clean", "--dry-run", "only show what would happen|git"),
    ("rm", "--cached", "only from Git, the file stays|git"),
];

/// Every text that this list needs, for the test of the languages.
pub fn texts() -> impl Iterator<Item = &'static str> {
    COMMANDS.into_iter().chain(OPTIONS.map(|o| o.2))
}

/// Collects what fits. Hits at the beginning of a name come first, otherwise the order stays.
struct List<'a> {
    text: &'a str,
    typing: &'a Typing,
    word: String,
    first: Vec<Suggestion>,
    others: Vec<Suggestion>,
}

impl List<'_> {
    fn add(&mut self, kind: Kind, name: &str, about: About) {
        self.add_as(kind, name, name, about);
    }

    /// Something that is written in another way than it is shown.
    fn add_as(&mut self, kind: Kind, name: &str, written: &str, about: About) {
        // More would never be seen
        if self.first.len() >= MOST {
            return;
        }
        let Some(found) = position(name, &self.word) else { return };
        // The very same thing helps nobody
        if name == self.typing.word && kind != Kind::Command {
            return;
        }
        let dashes = if kind == Kind::File && written.starts_with('-') && !self.typing.is_after_dashes { "-- " } else { "" };
        let end = if written.ends_with('=') { "" } else { " " };
        let line = format!("{}{dashes}{}{end}", &self.text[..self.typing.start], quoted(written));
        let list = if found.0 == 0 { &mut self.first } else { &mut self.others };
        if list.len() < MOST && !list.iter().any(|s| s.line == line) {
            list.push(Suggestion { kind, name: name.into(), about, found, line });
        }
    }

    fn finish(self) -> Vec<Suggestion> {
        self.first.into_iter().chain(self.others).take(MOST).collect()
    }
}

/// Where a text stands in a name, no matter how large the letters are. The text is in small letters.
fn position(name: &str, text: &str) -> Option<(usize, usize)> {
    if text.is_empty() {
        return Some((0, 0));
    }
    name.char_indices().find_map(|(at, _)| {
        let mut rest = name[at..].char_indices();
        let mut wanted = text.chars();
        let mut next = wanted.next();
        while next.is_some() {
            let (_, own) = rest.next()?;
            for small in own.to_lowercase() {
                if next != Some(small) {
                    return None;
                }
                next = wanted.next();
            }
        }
        Some((at, rest.next().map_or(name.len(), |(n, _)| at + n)))
    })
}

fn person(last: &super::branches::Last) -> About {
    About::Person(last.author.clone(), last.time)
}

/// A path as it is typed in a folder.
fn from_folder(root: &Path, folder: &Path, path: &Path) -> String {
    let within = folder.strip_prefix(root).unwrap_or(Path::new(""));
    let shared = within.components().zip(path.components()).take_while(|(a, b)| a == b).count();
    let mut out = PathBuf::new();
    (shared..within.components().count()).for_each(|_| out.push(".."));
    out.extend(path.components().skip(shared));
    out.to_string_lossy().into_owned()
}

impl Repository {
    /// The best few. Everything but options and files is known already, so this takes only moments.
    pub fn suggest(&self, folder: &Path, text: &str, known: &Known) -> Result<Vec<Suggestion>> {
        let typing = typing(text);
        let mut list = List { text, word: typing.word.to_lowercase(), typing: &typing, first: Vec::new(), others: Vec::new() };
        let command = typing.command.as_str();
        let branch = |list: &mut List, b: &Branch| match &b.remote {
            None => list.add(Kind::Branch, &b.name, person(&b.last)),
            Some(remote) => list.add(Kind::ServerBranch, &format!("{remote}/{}", b.name), person(&b.last)),
        };
        match typing.wanted {
            Wanted::Nothing => {}
            Wanted::Command => {
                let count = |name: &str| known.counts.get(name).copied().unwrap_or(0);
                let mut all: Vec<(&str, About)> = COMMON.iter().zip(COMMANDS).map(|(name, words)| (*name, About::Words(words))).collect();
                let rest = known.names.aliases.iter().chain(&known.names.shown).chain(&known.names.others);
                all.extend(rest.map(String::as_str).filter(|n| !COMMON.contains(n)).map(|n| (n, About::Nothing)));
                all.sort_by_key(|(name, _)| std::cmp::Reverse(count(name)));
                all.into_iter().for_each(|(name, about)| list.add(Kind::Command, name, about));
            }
            Wanted::Option => {
                let own = OPTIONS.iter().filter(|o| o.0 == command);
                own.for_each(|(_, name, words)| list.add(Kind::Option, name, About::Words(words)));
                if list.first.len() < MOST {
                    let is_no = typing.word.starts_with("--no");
                    for name in self.options_kept(command, known)?.iter().filter(|o| is_no || !o.starts_with("--no-")) {
                        list.add(Kind::Option, name, About::Nothing);
                    }
                }
            }
            Wanted::Branch | Wanted::Version => {
                known.refs.here.iter().for_each(|b| branch(&mut list, b));
                for b in &known.refs.server {
                    // Git finds a branch of the server by its name alone when it is changed to
                    let is_here = known.refs.here.iter().any(|h| h.name == b.name);
                    if matches!(command, "switch" | "checkout") && !is_here { list.add(Kind::ServerBranch, &b.name, person(&b.last)) } else { branch(&mut list, b) }
                }
                if typing.wanted == Wanted::Version {
                    known.refs.tags.iter().for_each(|t| list.add(Kind::Tag, &t.name, person(&t.last)));
                    if matches!(command, "checkout" | "log" | "diff" | "show") && !typing.word.is_empty() {
                        self.add_files(&mut list, folder, known)?;
                    }
                }
                return Ok(with_options(list, command));
            }
            Wanted::Server => {
                self.place.config().remotes.iter().for_each(|r| list.add(Kind::Server, &r.name, About::Text(super::address::cleaned(&r.url))));
            }
            Wanted::ServerBranch if command == "push" => known.refs.here.iter().for_each(|b| branch(&mut list, b)),
            Wanted::ServerBranch => known.refs.server.iter().for_each(|b| list.add(Kind::ServerBranch, &b.name, person(&b.last))),
            Wanted::Shelved => {
                for (n, words) in known.shelf.iter().enumerate() {
                    list.add(Kind::Shelved, &format!("stash@{{{n}}}"), About::Text(words.clone()));
                }
            }
            Wanted::File => self.add_files(&mut list, folder, known)?,
        }
        Ok(list.finish())
    }

    fn add_files(&self, list: &mut List, folder: &Path, known: &Known) -> Result<()> {
        for path in known.changed.iter() {
            list.add(Kind::File, &from_folder(&self.place.root, folder, path), About::Words("changed|git"));
        }
        if list.first.len() < MOST {
            let all = self.files_kept(folder, known)?;
            for name in all.split(|b| *b == 0).filter(|n| !n.is_empty()) {
                if list.first.len() >= MOST {
                    break;
                }
                list.add(Kind::File, &String::from_utf8_lossy(name), About::Nothing);
            }
        }
        Ok(())
    }

    /// All files that Git knows under a folder, by the names that they have from there.
    pub fn files_kept(&self, folder: &Path, known: &Known) -> Result<Arc<Vec<u8>>> {
        let mut kept = known.kept.files.lock().unwrap();
        if let Some((_, list)) = kept.as_ref().filter(|k| k.0 == folder) {
            return Ok(list.clone());
        }
        let list = Arc::new(self.within(folder, Access::Look, ["ls-files", "-z"]).run()?);
        *kept = Some((folder.into(), list.clone()));
        Ok(list)
    }

    fn options_kept(&self, command: &str, known: &Known) -> Result<Arc<Vec<String>>> {
        if let Some(list) = known.kept.options.lock().unwrap().get(command) {
            return Ok(list.clone());
        }
        let list = Arc::new(self.options_of(command, &known.names)?);
        known.kept.options.lock().unwrap().insert(command.into(), list.clone());
        Ok(list)
    }
}

/// After the few branches that fit there is room for the most used options, which come before the word.
fn with_options(list: List, command: &str) -> Vec<Suggestion> {
    let (text, start) = (list.text, list.typing.start);
    let word = &text[start..];
    let mut all = list.finish();
    for (_, name, words) in OPTIONS.iter().filter(|o| o.0 == command) {
        if all.len() >= MOST / 2 || text[..start].contains(name) {
            break;
        }
        all.push(Suggestion { kind: Kind::Option, name: (*name).into(), about: About::Words(words), found: (0, 0), line: format!("{}{name} {word}", &text[..start]) });
    }
    all
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn places_in_names() {
        assert_eq!(position("stare-zdjecia", "zd"), Some((6, 8)));
        assert_eq!(position("Żółw", "żół"), Some((0, 6)));
        assert_eq!(position("abc", "x"), None);
        assert_eq!(position("aab", "ab"), Some((1, 3)));
    }

    #[test]
    fn paths_as_they_are_typed() {
        let from = |folder: &str, path: &str| from_folder(Path::new("/r"), Path::new(folder), Path::new(path));
        assert_eq!(from("/r", "a/b"), "a/b");
        assert_eq!(from("/r/a", "a/b"), "b");
        assert_eq!(from("/r/a/c", "a/b"), "../b");
        assert_eq!(from("/r/x", "b"), "../b");
    }
}
