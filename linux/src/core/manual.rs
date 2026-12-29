//! Reads the manual. Its text is one file per language, in the same format as on macOS and Windows:
//! `== Group`, `# id Title`, `- point`, `1. step`, `> tip`, `| keys | meaning`, and `^command: | meaning`,
//! where the program fills in the name and the keys of the command, so they are always right.
//! Lines after `@deletes` are shown only when the program deletes files from phones.

use crate::phone::DELETES;

pub struct Topic {
    pub id: &'static str,
    pub title: &'static str,
    pub group: &'static str,
    pub lines: Vec<Line>,
}

#[derive(Debug, PartialEq)]
pub enum Line {
    Text(&'static str),
    Tip(&'static str),
    /// The mark in front and the text
    Item(&'static str, &'static str),
    /// Two columns
    Row(&'static str, &'static str),
    /// The id of a command and what it does
    Command(&'static str, &'static str),
    AllKeys,
    About,
}

/// A part of a line that looks different from the others.
#[derive(Debug, PartialEq)]
pub enum Piece {
    Text(&'static str),
    Bold(&'static str),
    Keys(&'static str),
    /// A text of the program, which is the same in the window
    Label(&'static str),
    /// The keys of a command
    KeysOf(&'static str),
}

/// In front of a line that is about deleting files from a phone
const DELETING: &str = "@deletes ";

pub fn topics(text: &'static str) -> Vec<Topic> {
    let (mut topics, mut group): (Vec<Topic>, _) = (Vec::new(), "");
    for line in text.lines().filter(|l| !l.is_empty()) {
        if let Some(name) = line.strip_prefix("== ") {
            group = name;
        } else if let Some(head) = line.strip_prefix("# ") {
            let (id, title) = head.split_once(' ').unwrap_or((head, head));
            topics.push(Topic { id, title, group, lines: Vec::new() });
        } else if let Some(topic) = topics.last_mut() {
            match line.strip_prefix(DELETING) {
                None => topic.lines.push(read(line)),
                Some(line) if DELETES => topic.lines.push(read(line)),
                Some(_) => {}
            }
        }
    }
    topics
}

fn read(line: &'static str) -> Line {
    let row = |text: &'static str| text.split_once(" | ");
    if let Some((id, meaning)) = line.strip_prefix('^').and_then(|l| l.split_once(": | ")) {
        return Line::Command(id, meaning);
    }
    if let Some((left, right)) = line.strip_prefix("| ").and_then(row) {
        return Line::Row(left, right);
    }
    if let Some(tip) = line.strip_prefix("> ") {
        return Line::Tip(tip);
    }
    match line {
        "@keys" => return Line::AllKeys,
        "@about" => return Line::About,
        _ => {}
    }
    match line.split_once(' ') {
        Some(("-", text)) => Line::Item("•", text),
        Some((mark, text)) if mark.strip_suffix('.').is_some_and(|n| n.parse::<u8>().is_ok()) => Line::Item(mark, text),
        _ => Line::Text(line),
    }
}

/// `keys`, **bold**, [text of the program] and {command:} inside a line.
pub fn pieces(line: &'static str) -> Vec<Piece> {
    type Make = fn(&'static str) -> Piece;
    const MARKS: [(&str, &str, Make); 4] = [("`", "`", Piece::Keys), ("**", "**", Piece::Bold), ("[", "]", Piece::Label), ("{", "}", |id| Piece::KeysOf(id.trim_end_matches(':')))];
    let (mut list, mut rest) = (Vec::new(), line);
    loop {
        let next = MARKS.iter().filter_map(|m| Some((rest.find(m.0)?, m))).min_by_key(|f| f.0);
        let found = next.and_then(|(at, (open, close, make))| {
            let inside = &rest[at + open.len()..];
            Some((at, make, inside.split_once(close)?))
        });
        let Some((at, make, (inside, after))) = found else { break };
        if at > 0 {
            list.push(Piece::Text(&rest[..at]));
        }
        list.push(make(inside));
        rest = after;
    }
    if !rest.is_empty() {
        list.push(Piece::Text(rest));
    }
    list
}
