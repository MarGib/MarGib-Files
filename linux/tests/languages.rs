//! Every text of the program exists in every language, and nothing is left over.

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
    for (code, _) in LANGUAGES {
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
    let missing: Vec<_> = used(&code).into_iter().filter(|k| !known.contains(k)).collect();
    assert!(missing.is_empty(), "{missing:#?}");
}
