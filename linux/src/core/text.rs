//! Texts of the program in ten languages. The key is also the English text; a word after "|" only tells where it is used.

use gtk::{gio, glib};
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex, RwLock};

pub const RESOURCES: &str = "/io/github/margib/MarGibFiles/";

/// Codes and names of the languages, in the order of the lists.
pub const LANGUAGES: [(&str, &str); 10] = [
    ("en", "English"),
    ("pl", "Polski"),
    ("de", "Deutsch"),
    ("fr", "Français"),
    ("it", "Italiano"),
    ("es", "Español"),
    ("nl", "Nederlands"),
    ("pt", "Português (Brasil)"),
    ("cs", "Čeština"),
    ("uk", "Українська"),
];

type Texts = HashMap<&'static str, &'static str>;
static CURRENT: RwLock<Option<(&'static str, Texts)>> = RwLock::new(None);

/// The text in the current language. A key with a `{0}` is for [`tf`].
pub fn t(key: &'static str) -> &'static str {
    let current = CURRENT.read().unwrap();
    let found = current.as_ref().and_then(|(_, texts)| texts.get(key));
    found.copied().unwrap_or_else(|| key.split_once('|').map_or(key, |(text, _)| text))
}

/// The same with `{0}`, `{1}` and so on replaced.
pub fn tf(key: &'static str, values: &[&dyn std::fmt::Display]) -> String {
    let mut out = String::new();
    let mut rest = t(key);
    while let Some(at) = rest.find('{') {
        out.push_str(&rest[..at]);
        let inside = &rest[at + 1..];
        match inside.split_once('}').and_then(|(n, after)| Some((values.get(n.parse::<usize>().ok()?)?, after))) {
            Some((value, after)) => {
                out.push_str(&value.to_string());
                rest = after;
            }
            None => {
                out.push('{');
                rest = inside;
            }
        }
    }
    out + rest
}

/// A label without its colon or ellipsis.
pub fn plain(key: &'static str) -> &'static str {
    t(key).trim_end_matches([':', '…', ' ', '\u{a0}'])
}

pub fn language() -> &'static str {
    CURRENT.read().unwrap().as_ref().map_or("en", |(code, _)| code)
}

/// The first language of the user that the program knows.
pub fn system_language() -> &'static str {
    let known = |name: glib::GString| LANGUAGES.iter().map(|l| l.0).find(|code| name.split(['_', '.', '@']).next() == Some(code));
    glib::language_names().into_iter().find_map(known).unwrap_or("en")
}

/// An unknown code means the language of the system.
pub fn set_language(code: &str) {
    let code = LANGUAGES.iter().map(|l| l.0).find(|c| *c == code).unwrap_or_else(system_language);
    let texts = parse(resource(&format!("{code}.strings")));
    *CURRENT.write().unwrap() = Some((code, texts));
}

/// The manual in the current language.
pub fn manual() -> &'static str {
    resource(&format!("help/{}.txt", language()))
}

/// Every text is read once and stays for as long as the program runs, because windows hold on to it.
pub fn resource(name: &str) -> &'static str {
    static READ: LazyLock<Mutex<HashMap<String, &'static str>>> = LazyLock::new(Mutex::default);
    let mut read = READ.lock().unwrap();
    read.entry(name.to_string()).or_insert_with(|| {
        let bytes = gio::resources_lookup_data(&format!("{RESOURCES}{name}"), gio::ResourceLookupFlags::NONE);
        bytes.map_or("", |b| Box::leak(String::from_utf8_lossy(&b).into_owned().into_boxed_str()))
    })
}

fn parse(file: &'static str) -> Texts {
    file.lines().filter_map(pair).collect()
}

/// `"key" = "text";`
fn pair(line: &'static str) -> Option<(&'static str, &'static str)> {
    let (key, rest) = quoted(line.strip_prefix('"')?)?;
    let (text, _) = quoted(rest.trim_start_matches([' ', '=']).strip_prefix('"')?)?;
    Some((key, text))
}

/// The text before the closing quote, and what follows it.
fn quoted(line: &'static str) -> Option<(&'static str, &'static str)> {
    let mut slash = false;
    let end = line.bytes().position(|b| {
        let closes = b == b'"' && !slash;
        slash = b == b'\\' && !slash;
        closes
    })?;
    let raw = &line[..end];
    if !raw.contains('\\') {
        return Some((raw, &line[end + 1..]));
    }
    let mut text = String::new();
    let mut letters = raw.chars();
    while let Some(c) = letters.next() {
        match c {
            '\\' => match letters.next() {
                Some('n') => text.push('\n'),
                Some('t') => text.push('\t'),
                Some(other) => text.push(other),
                None => {}
            },
            _ => text.push(c),
        }
    }
    Some((Box::leak(text.into_boxed_str()), &line[end + 1..]))
}
