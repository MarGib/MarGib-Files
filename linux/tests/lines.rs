//! Checks of the tools of the text editor.

use margib_core::lines::{Tool, apply, count, indent, step_of, toggle_comment};
use margib_core::syntax::{CommentWith, language};

fn run(tool: Tool, text: &str) -> String {
    apply(tool, text, 4).unwrap_or_else(|e| e.to_string())
}

#[test]
fn lines_are_tidied() {
    assert_eq!(run(Tool::SortUp, "b10\nb9\na\n"), "a\nb9\nb10\n");
    assert_eq!(run(Tool::SortDown, "b10\nb9\na"), "b10\nb9\na");
    assert_eq!(run(Tool::Unique, "a\nb\na\n"), "a\nb\n");
    assert_eq!(run(Tool::NoEmpty, "a\n\n  \nb"), "a\nb");
    assert_eq!(run(Tool::TrimEnds, "a \t\nb"), "a\nb");
    assert_eq!(run(Tool::Title, "ŻÓŁTY kot, l’été"), "Żółty Kot, L’été");
    assert_eq!(run(Tool::Join, "a\n  b\n\nc\n"), "a b c\n");
    assert_eq!(run(Tool::TabsToSpaces, "\ta\tb"), "    a   b");
    assert_eq!(run(Tool::SpacesToTabs, "      a    b"), "\t  a    b");
    assert_eq!(count("ab c\nd"), (6, 3, 2));
}

#[test]
fn json_is_checked_and_formatted() {
    let short = r#"{"b":[1.50,{}, -2e3],"a":"x\"[","c":null}"#;
    let wide = "{\n    \"b\": [\n        1.50,\n        {},\n        -2e3\n    ],\n    \"a\": \"x\\\"[\",\n    \"c\": null\n}\n";
    assert_eq!(run(Tool::FormatJson, short), wide);
    assert_eq!(run(Tool::ShrinkJson, wide), short.replace(", ", ","));
    for bad in ["{\"a\" 1}", "[1,]", "[01]", "{a:1}", "\"open", "[1] 2", "", "[1.]", "\"a\\"] {
        assert!(apply(Tool::FormatJson, bad, 4).is_err(), "{bad}");
    }
    assert!(run(Tool::FormatJson, "[1,\n  x]").ends_with("2, column 3"));
    assert!(apply(Tool::FormatJson, &"[".repeat(100_000), 4).is_err());
}

#[test]
fn xml_is_checked_and_formatted() {
    let short = "<?xml version=\"1.0\"?><a><b x=\"1>2\"/><c>one <i>two</i> </c><d></d><!-- n --></a>";
    let wide = "<?xml version=\"1.0\"?>\n<a>\n  <b x=\"1>2\"/>\n  <c>one <i>two</i> </c>\n  <d></d>\n  <!-- n -->\n</a>\n";
    assert_eq!(run(Tool::FormatXml, short), wide);
    assert_eq!(run(Tool::ShrinkXml, wide), short);
    for bad in ["<a><b></a>", "<a", "text", "<a>x", "</a>", ""] {
        assert!(apply(Tool::FormatXml, bad, 4).is_err(), "{bad}");
    }
}

#[test]
fn comments_and_indents() {
    let line = CommentWith::Line("//");
    let code = "  a();\n\n    b();";
    assert_eq!(toggle_comment(code, &line), "  // a();\n\n  //   b();");
    assert_eq!(toggle_comment(&toggle_comment(code, &line), &line), code);
    let block = CommentWith::Block("<!--", "-->");
    assert_eq!(toggle_comment("  <b/>\n", &block), "  <!-- <b/> -->\n");
    assert_eq!(toggle_comment("  <!-- <b/> -->\n", &block), "  <b/>\n");
    assert!(matches!(language("batch").unwrap().comment_with(), Some(CommentWith::Line("rem "))));
    assert_eq!(indent("a\n\nb", "  ", 2, true), "  a\n\n  b");
    assert_eq!(indent("   a\n\tb", "  ", 2, false), " a\nb");
    assert_eq!(step_of("a\n  b\n    c\n  d\n"), Some("  ".into()));
    assert_eq!(step_of("a\n\tb\n\tc"), Some("\t".into()));
    assert_eq!(step_of("a\nb"), None);
}
