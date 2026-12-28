//! The same examples are passed on macOS and Windows, so a file has the same colors everywhere.

use margib_core::syntax::{State, color, detect, language, languages};
use tinyjson::JsonValue;

#[test]
fn examples_have_the_right_colors() {
    let tests: JsonValue = include_str!("data/syntax-tests.json").parse().unwrap();
    let mut wrong = Vec::new();
    for test in tests.get::<Vec<JsonValue>>().unwrap() {
        let id: &String = test["language"].get().unwrap();
        let mut state = State::None;
        for line in test["lines"].get::<Vec<JsonValue>>().unwrap() {
            let parts: Vec<&String> = line.get::<Vec<JsonValue>>().unwrap().iter().map(|p| p.get().unwrap()).collect();
            let text = parts[0].as_str();
            let mut pieces = Vec::new();
            state = color(language(id).unwrap(), text, state, &mut pieces);
            let chars = |at: usize| text[..at].chars().count();
            let got: Vec<String> = pieces.iter().map(|p| format!("{},{},{}", chars(p.start), chars(p.end) - chars(p.start), p.role.name())).collect();
            if !got.iter().eq(parts[1..].iter().copied()) {
                wrong.push(format!("{id}: {text}\n  want {:?}\n  got  {got:?}", &parts[1..]));
            }
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

#[test]
fn languages_are_recognized() {
    let id = |name: &str, line: &str| detect(name, line).map(|l| l.id.as_str());
    assert_eq!(id("main.rs", ""), Some("rust"));
    assert_eq!(id("Makefile", ""), Some("makefile"));
    assert_eq!(id("run", "#!/usr/bin/env python3.12"), Some("python"));
    assert_eq!(id("feed", "<?xml version=\"1.0\"?>"), Some("xml"));
    assert_eq!(id(".bashrc", ""), id(".bashrc", "x"));
    assert_eq!(id("notes", "Hello"), None);
    assert_eq!(languages().len(), 29);
}
