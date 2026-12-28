//! Texts of the program in thirteen languages. The key is also the English text; a word after "|" only tells where it is used.

use crate::store::config_path;
use gtk::{gio, glib};
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex, RwLock};

pub const RESOURCES: &str = "/io/github/margib/MarGibFiles/";

/// Codes and names of the built-in languages, in the order of the lists.
const BUILT_IN: [(&str, &str); 13] = [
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
    ("ja", "日本語"),
    ("zh-Hans", "简体中文"),
    ("ko", "한국어"),
];

/// The built-in languages and those that have a file of their own in ~/.config/margib-files/Languages.
pub static LANGUAGES: LazyLock<Vec<(&'static str, &'static str)>> = LazyLock::new(|| {
    let mut all = BUILT_IN.to_vec();
    let files = std::fs::read_dir(config_path(FOLDER)).into_iter().flatten().flatten();
    let mut codes: Vec<_> = files.filter_map(|f| Some(f.file_name().to_str()?.strip_suffix(".strings")?.to_string())).collect();
    codes.sort();
    for code in codes {
        if all.iter().all(|l| l.0 != code) {
            let code: &str = Box::leak(code.into_boxed_str());
            all.push((code, own_texts(code).get("Name of this language").unwrap_or(&code)));
        }
    }
    all
});
const FOLDER: &str = "Languages";

/// Texts of the user add a language or win over the built-in ones, without building anything.
fn own_texts(code: &str) -> Texts {
    std::fs::read_to_string(config_path(&format!("{FOLDER}/{code}.strings"))).map_or_else(|_| Texts::new(), |file| parse(file.leak()))
}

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
    t(key).trim_end_matches([':', '：', '…', ' ', '\u{a0}'])
}

pub fn language() -> &'static str {
    CURRENT.read().unwrap().as_ref().map_or("en", |(code, _)| code)
}

/// The first language of the user that the program knows.
pub fn system_language() -> &'static str {
    glib::language_names().iter().find_map(|name| known_language(name)).unwrap_or("en")
}

/// "de_AT.UTF-8" is "de". Chinese is written in two ways and only the simplified one is here; whoever uses
/// the traditional one gets the next language of the list.
fn known_language(name: &str) -> Option<&'static str> {
    let name = name.split(['.', '@']).next()?;
    let code = if matches!(name, "zh_CN" | "zh_SG") { "zh-Hans" } else { name.split('_').next()? };
    LANGUAGES.iter().map(|l| l.0).find(|l| *l == code)
}

/// An unknown code means the language of the system.
pub fn set_language(code: &str) {
    let code = LANGUAGES.iter().map(|l| l.0).find(|c| *c == code).unwrap_or_else(system_language);
    let mut texts = parse(resource(&format!("{code}.strings")));
    texts.extend(own_texts(code));
    *CURRENT.write().unwrap() = Some((code, texts));
}

/// The manual in the current language, or in English.
pub fn manual() -> &'static str {
    Some(resource(&format!("help/{}.txt", language()))).filter(|text| !text.is_empty()).unwrap_or_else(|| resource("help/en.txt"))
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

#[cfg(test)]
mod tests {
    use super::known_language;

    #[test]
    fn languages_of_the_system() {
        for (name, code) in [("ja_JP.UTF-8", "ja"), ("ko", "ko"), ("de_AT.UTF-8", "de"), ("zh_CN.UTF-8", "zh-Hans"), ("zh_SG", "zh-Hans")] {
            assert_eq!(known_language(name), Some(code), "{name}");
        }
        // After "zh_TW" the system also gives a plain "zh"
        for name in ["zh_TW.UTF-8", "zh_HK", "zh", "C", "tr_TR"] {
            assert_eq!(known_language(name), None, "{name}");
        }
    }
}
