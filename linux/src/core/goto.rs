//! One field that finds every place and command by a few letters.

use crate::names::{folded, strip_diacritics};
use std::collections::HashMap;
use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub enum Kind {
    Bookmark,
    Tab,
    Folder,
    Disk,
    Cloud,
    Server,
    Project,
    Command,
}

pub struct Entry {
    pub kind: Kind,
    pub name: String,
    /// Empty for commands
    pub path: String,
    pub letter: Option<char>,
    /// How often it is visited, from [`crate::places::often`]
    pub often: u32,
    /// When it was visited last, 0 for never
    pub last: i64,
    plain_name: String,
    plain_path: String,
}

impl Entry {
    pub fn new(kind: Kind, name: String, path: String) -> Self {
        let (plain_name, plain_path) = (plain(&name), plain(&path));
        Entry { kind, name, path, letter: None, often: 0, last: 0, plain_name, plain_path }
    }
}

/// Small letters without marks: "Łódź" is "lodz".
fn plain(text: &str) -> String {
    if text.is_ascii() { text.to_ascii_lowercase() } else { folded(&strip_diacritics(text)) }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum View {
    All,
    /// Visited folders, the last one first
    Recent,
    Bookmarks,
}

/// How many bookmarks stand above the visited folders before anything is typed.
const FIRST: usize = 10;

pub struct Finder {
    pub entries: Vec<Entry>,
}

impl Finder {
    /// A place that comes from several sources stays once: as a bookmark, a tab, a visited folder, or the rest.
    pub fn new(entries: Vec<Entry>) -> Self {
        let mut best: HashMap<&str, usize> = HashMap::new();
        let mut heirs: Vec<(usize, usize)> = Vec::new();
        let mut stays = vec![true; entries.len()];
        for (n, entry) in entries.iter().enumerate().filter(|e| !e.1.path.is_empty()) {
            let Some(other) = best.get_mut(entry.path.as_str()) else {
                best.insert(&entry.path, n);
                continue;
            };
            let (keep, drop) = if entry.kind < entries[*other].kind { (n, *other) } else { (*other, n) };
            stays[drop] = false;
            heirs.push((keep, drop));
            *other = keep;
        }
        let mut entries = entries;
        for (keep, drop) in heirs {
            entries[keep].often = entries[keep].often.max(entries[drop].often);
            entries[keep].last = entries[keep].last.max(entries[drop].last);
        }
        let mut stays = stays.into_iter();
        entries.retain(|_| stays.next().unwrap_or(true));
        Finder { entries }
    }

    /// What to show for the text, the best first, as places in `entries`.
    pub fn find(&self, text: &str, view: View) -> Vec<usize> {
        let text = plain(text);
        let words: Vec<&str> = text.split_whitespace().collect();
        let seen = |e: &Entry| match view {
            View::All => true,
            View::Recent => e.last > 0,
            View::Bookmarks => e.kind == Kind::Bookmark,
        };
        let all = self.entries.iter().enumerate().filter(|(_, e)| seen(e));
        if words.is_empty() && view == View::All {
            let mut first: Vec<usize> = all.filter(|(_, e)| e.kind == Kind::Bookmark).map(|(n, _)| n).take(FIRST).collect();
            let recent = self.find("", View::Recent);
            let more: Vec<usize> = recent.into_iter().filter(|n| !first.contains(n)).collect();
            first.extend(more);
            return first;
        }
        // Plain numbers are sorted by much less code than places with rules, and as fast
        let mut found: Vec<[i64; 6]> = Vec::new();
        for (n, entry) in all {
            let Some((worst, sum)) = grade(&words, entry) else { continue };
            let group = (entry.kind != Kind::Bookmark) as i64 + (entry.kind == Kind::Command) as i64;
            found.push(match view {
                View::Recent => [-entry.last, 0, 0, 0, 0, n as i64],
                View::Bookmarks if words.is_empty() => [0, 0, 0, 0, 0, n as i64],
                _ => [worst, sum, group, -i64::from(entry.often), entry.path.chars().count() as i64, n as i64],
            });
        }
        found.sort_unstable();
        found.into_iter().map(|f| f[5] as usize).collect()
    }

    /// The bookmark that a letter opens at once.
    pub fn by_letter(&self, letter: char) -> Option<usize> {
        let letter = plain(letter.encode_utf8(&mut [0; 4]));
        self.entries.iter().position(|e| is_letter(e, &letter))
    }
}

fn is_letter(entry: &Entry, letter: &str) -> bool {
    entry.letter.is_some_and(|l| plain(l.encode_utf8(&mut [0; 4])) == letter)
}

/// The grade of the worst word and the sum of all, 0 is the best. Nothing when a word is not there.
fn grade(words: &[&str], entry: &Entry) -> Option<(i64, i64)> {
    if let [word] = words
        && is_letter(entry, word)
    {
        return Some((-1, -1));
    }
    words.iter().try_fold((0, 0), |(worst, sum), word| {
        let grade = grade_word(word, entry)?;
        Some((worst.max(grade), sum + grade))
    })
}

fn grade_word(word: &str, entry: &Entry) -> Option<i64> {
    let name = &entry.plain_name;
    let Some(first) = name.find(word) else { return entry.plain_path.contains(word).then_some(4) };
    if first == 0 {
        return Some((name.len() != word.len()) as i64);
    }
    let is_gap = |c: char| c.is_whitespace() || matches!(c, '.' | '_' | '-' | '(' | ')' | '/' | '\\');
    let begins = name.match_indices(word).any(|(at, _)| name[..at].ends_with(is_gap));
    Some(if begins { 2 } else { 3 })
}

/// The parts of a name to mark, for rows that are on the screen.
pub fn marks(name: &str, text: &str) -> Vec<Range<usize>> {
    let (mut all, mut from) = (String::new(), Vec::new());
    for (n, c) in name.chars().enumerate() {
        all.push_str(&plain(c.encode_utf8(&mut [0; 4])));
        from.resize(all.len(), n);
    }
    let mut is_marked = vec![false; name.chars().count()];
    for word in plain(text).split_whitespace() {
        if let Some(at) = all.find(word) {
            is_marked[from[at]..=from[at + word.len() - 1]].fill(true);
        }
    }
    let mut marks: Vec<Range<usize>> = Vec::new();
    for (at, c) in name.char_indices().zip(is_marked).filter(|c| c.1).map(|c| c.0) {
        match marks.last_mut() {
            Some(last) if last.end == at => last.end += c.len_utf8(),
            _ => marks.push(at..at + c.len_utf8()),
        }
    }
    marks
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(kind: Kind, path: &str, last: i64) -> Entry {
        Entry { last, often: last as u32, ..Entry::new(kind, path.rsplit('/').next().unwrap().into(), path.into()) }
    }

    #[test]
    fn once_and_in_order() {
        let mut list =
            vec![entry(Kind::Folder, "/a/x", 5), entry(Kind::Tab, "/a/x", 0), entry(Kind::Disk, "/", 0), entry(Kind::Folder, "/a/y", 9), entry(Kind::Bookmark, "/a/x", 0)];
        list.push(entry(Kind::Bookmark, "/a/z", 0));
        list.push(Entry::new(Kind::Command, "Copy".into(), String::new()));
        list.push(Entry::new(Kind::Command, "Move".into(), String::new()));
        list[5].letter = Some('Ż');
        let finder = Finder::new(list);
        let names = |text, view| finder.find(text, view).into_iter().map(|n| finder.entries[n].name.as_str()).collect::<Vec<_>>();
        assert_eq!(finder.entries.len(), 6);
        assert_eq!(names("", View::All), ["x", "z", "y"]);
        assert_eq!(names("", View::Recent), ["y", "x"]);
        assert_eq!(names("A", View::Recent), ["y", "x"]);
        assert_eq!(names("", View::Bookmarks), ["x", "z"]);
        assert_eq!(names("y", View::Bookmarks), [""; 0]);
        assert_eq!(finder.by_letter('ż').map(|n| finder.entries[n].name.as_str()), Some("z"));
        assert!(finder.by_letter('q').is_none());
    }

    #[test]
    fn marked_parts() {
        let marked = |name: &str, text| marks(name, text).into_iter().map(|m| name[m].to_string()).collect::<Vec<_>>();
        assert_eq!(marked("Łódź 2026", "LOD 26"), ["Łód", "26"]);
        assert_eq!(marked("zdje\u{328}cia", "zdjęc"), ["zdje\u{328}c"]);
        assert_eq!(marked("kopia", "opi pia"), ["opia"]);
        assert_eq!(marked("kopia", "/dom"), [""; 0]);
    }
}
