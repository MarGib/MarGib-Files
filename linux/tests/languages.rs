//! Every text of the program exists in every language, and nothing is left over.

use margib_core::manual::{Line, Piece, pieces, topics};
use margib_core::text::{LANGUAGES, RESOURCES};
use std::collections::BTreeSet;
use std::path::Path;

fn keys(code: &str) -> Vec<(String, String)> {
    let text = std::fs::read_to_string(format!("Languages/{code}.strings")).unwrap();
    let pair = |l: &str| l.strip_prefix('"')?.strip_suffix("\";").and_then(|l| l.split_once("\" = \"")).map(|(a, b)| (a.to_string(), b.to_string()));
    text.lines().filter_map(pair).collect()
}

fn sources(folder: &Path, out: &mut String) {
    for entry in std::fs::read_dir(folder).unwrap().flatten() {
        if entry.path().is_dir() { sources(&entry.path(), out) } else { *out += &std::fs::read_to_string(entry.path()).unwrap() }
    }
}

/// Keys written directly in a call that takes one.
fn used(code: &str) -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    for call in ["t(\"", "tf(\"", "plain(\"", "fail(\"", "K(\""] {
        for (at, _) in code.match_indices(call) {
            let before = code[..at].chars().next_back().unwrap_or(' ');
            let rest = &code[at + call.len()..];
            if !before.is_alphanumeric()
                && before != '_'
                && let Some(end) = rest.find('"')
            {
                found.insert(rest[..end].to_string());
            }
        }
    }
    found
}

#[test]
fn languages_have_the_same_keys() {
    let english: Vec<_> = keys("en").into_iter().map(|(k, _)| k).collect();
    assert!(english.len() > 400 && !RESOURCES.is_empty());
    for (code, _) in LANGUAGES.iter().copied() {
        let list = keys(code);
        assert_eq!(list.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>(), english, "{code}");
        for (key, text) in list {
            for hole in ["{0}", "{1}", "{2}", "{3}"] {
                assert_eq!(key.contains(hole), text.contains(hole), "{code}: {key}");
            }
        }
    }
}

#[test]
fn used_texts_exist() {
    let mut code = String::new();
    sources(Path::new("src"), &mut code);
    let known: BTreeSet<_> = keys("en").into_iter().map(|(k, _)| k).collect();
    let more = margib_core::git::suggest::texts().map(String::from);
    let missing: Vec<_> = used(&code).into_iter().chain(more).filter(|k| !known.contains(k)).collect();
    assert!(missing.is_empty(), "{missing:#?}");
}

/// Whole sentences go through several hands before they are shown, so they are looked for wherever they are written.
#[test]
fn every_sentence_is_translated() {
    let mut code = String::new();
    sources(Path::new("src"), &mut code);
    let known: BTreeSet<_> = keys("en").into_iter().map(|(k, _)| k).collect();
    let code: String = code.lines().filter(|l| !l.trim_start().starts_with("//")).map(|l| format!("{l}\n")).collect();
    let is_sentence = |s: &&str| s.starts_with(|c: char| c.is_ascii_uppercase()) && s.contains(' ') && s.ends_with('.') && !s.contains(['\n', '\\']);
    let missing: Vec<_> = code.split('"').filter(is_sentence).filter(|s| !known.contains(*s)).collect();
    assert!(missing.is_empty(), "{missing:#?}");
}

/// The manual says the same in every language, and names only texts that the program has.
#[test]
fn manuals_have_the_same_parts() {
    fn texts(line: &Line) -> Vec<&'static str> {
        match line {
            Line::Text(a) | Line::Tip(a) | Line::Item(_, a) | Line::Command(_, a) => vec![a],
            Line::Row(a, b) => vec![a, b],
            Line::AllKeys | Line::About => Vec::new(),
        }
    }
    fn shape(line: &Line) -> String {
        let special: Vec<_> = texts(line).into_iter().flat_map(pieces).filter(|p| matches!(p, Piece::Label(_) | Piece::KeysOf(_))).map(|p| format!("{p:?}")).collect();
        let kind = match line {
            Line::Text(_) => "text",
            Line::Tip(_) => "tip",
            Line::Item(mark, _) => mark,
            Line::Row(..) => "row",
            Line::Command(id, _) => id,
            Line::AllKeys => "keys",
            Line::About => "about",
        };
        let mut special = special;
        special.sort();
        format!("{kind} {}", special.join(" "))
    }
    let known: BTreeSet<_> = keys("en").into_iter().map(|(k, _)| k).collect();
    let mut english = Vec::new();
    for (code, _) in LANGUAGES.iter().copied() {
        let text: &'static str = std::fs::read_to_string(format!("Help/{code}.txt")).unwrap().leak();
        let list = topics(text);
        // The Help promises only what the program does
        assert_eq!(text.matches("@deletes ").count(), 2, "{code}");
        let speaks_of_it = |l: &Line| texts(l).iter().any(|t| t.contains("@deletes") || t.contains("[Delete files with a verified copy from the phone]"));
        assert_eq!(list.iter().flat_map(|t| &t.lines).filter(|l| speaks_of_it(l)).count(), usize::from(margib_core::phone::DELETES), "{code}");
        for topic in &list {
            for piece in topic.lines.iter().flat_map(texts).flat_map(pieces) {
                if let Piece::Label(key) = piece {
                    assert!(known.contains(key), "{code}, {}: {key}", topic.id);
                }
            }
        }
        let shapes: Vec<_> = list.iter().map(|t| (t.id, t.lines.iter().map(shape).collect::<Vec<_>>())).collect();
        if code == "en" {
            assert!(shapes.len() > 25);
            english = shapes;
        } else {
            for (a, b) in english.iter().zip(&shapes) {
                assert_eq!(a, b, "{code}");
            }
            assert_eq!(english.len(), shapes.len());
        }
    }
}
