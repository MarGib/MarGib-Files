//! Tools of the text editor. They take whole lines and give them back changed; none of them knows about a window.

use crate::names::sort_key;
use crate::syntax::CommentWith;
use crate::text::{t, tf};
use crate::{Error, Result};
use std::collections::HashSet;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tool {
    SortUp,
    SortDown,
    Unique,
    NoEmpty,
    TrimEnds,
    Upper,
    Lower,
    Title,
    Join,
    TabsToSpaces,
    SpacesToTabs,
    FormatJson,
    ShrinkJson,
    FormatXml,
    ShrinkXml,
}

impl Tool {
    /// Letters can be changed in a part of a line, everything else needs lines as a whole.
    pub fn takes_part_of_line(self) -> bool {
        matches!(self, Tool::Upper | Tool::Lower | Tool::Title)
    }
}

/// `tab` is the width of a tabulator.
pub fn apply(tool: Tool, text: &str, tab: usize) -> Result<String> {
    // The end of the last line is not a line of its own
    let (body, end) = text.strip_suffix('\n').map_or((text, ""), |body| (body, "\n"));
    let lines = || body.split('\n');
    let done = |lines: Vec<&str>| lines.join("\n") + end;
    Ok(match tool {
        Tool::SortUp | Tool::SortDown => {
            let mut all: Vec<_> = lines().collect();
            all.sort_by_cached_key(|l| {
                let mut key = Vec::new();
                sort_key(l, &mut key);
                key
            });
            if tool == Tool::SortDown {
                all.reverse();
            }
            done(all)
        }
        Tool::Unique => {
            let mut seen = HashSet::new();
            done(lines().filter(|l| seen.insert(*l)).collect())
        }
        Tool::NoEmpty => done(lines().filter(|l| !l.trim().is_empty()).collect()),
        Tool::TrimEnds => done(lines().map(str::trim_end).collect()),
        Tool::Upper => text.to_uppercase(),
        Tool::Lower => text.to_lowercase(),
        Tool::Title => title(text),
        Tool::Join => lines().map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ") + end,
        Tool::TabsToSpaces => lines().map(|l| expand(l, tab)).collect::<Vec<_>>().join("\n") + end,
        Tool::SpacesToTabs => lines().map(|l| shrink(l, tab)).collect::<Vec<_>>().join("\n") + end,
        Tool::FormatJson => json(text, Some(if tab == 0 { 2 } else { tab }))? + "\n",
        Tool::ShrinkJson => json(text, None)?,
        Tool::FormatXml => xml(text, true)? + "\n",
        Tool::ShrinkXml => xml(text, false)?,
    })
}

fn title(text: &str) -> String {
    let mut inside = false;
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if inside {
            out.extend(c.to_lowercase())
        } else {
            out.extend(c.to_uppercase())
        }
        inside = c.is_alphanumeric() || inside && (c == '\'' || c == '’');
    }
    out
}

fn expand(line: &str, tab: usize) -> String {
    let (mut out, mut column) = (String::with_capacity(line.len()), 0);
    for c in line.chars() {
        let width = if c == '\t' { tab - column % tab } else { 1 };
        if c == '\t' {
            out.extend(std::iter::repeat_n(' ', width))
        } else {
            out.push(c)
        }
        column += width;
    }
    out
}

/// Only the indent: tabulators inside a line would change what the text says.
fn shrink(line: &str, tab: usize) -> String {
    let rest = line.trim_start_matches([' ', '\t']);
    let indent = expand(&line[..line.len() - rest.len()], tab).len();
    "\t".repeat(indent / tab) + &" ".repeat(indent % tab) + rest
}

// ── Comments and indents ──

/// Makes the lines a comment, or takes the comment away when all of them already are one.
pub fn toggle_comment(text: &str, with: &CommentWith) -> String {
    match with {
        CommentWith::Block(open, close) => {
            let inside = text.trim();
            let at = text.len() - text.trim_start().len();
            let (before, after) = (&text[..at], &text[at + inside.len()..]);
            match inside.strip_prefix(open).and_then(|i| i.strip_suffix(close)) {
                Some(free) => format!("{before}{}{after}", free.strip_prefix(' ').unwrap_or(free).strip_suffix(' ').unwrap_or(free.trim())),
                None => format!("{before}{open} {inside} {close}{after}"),
            }
        }
        CommentWith::Line(sign) => {
            let bare = sign.trim_end();
            let full = |l: &&str| !l.trim().is_empty();
            let indent = |l: &str| l.len() - l.trim_start().len();
            // "rem" is a comment, "remove" is not
            let is_word = bare.ends_with(char::is_alphanumeric);
            let is_comment = |l: &str| l.trim_start().strip_prefix(bare).is_some_and(|rest| !(is_word && rest.starts_with(char::is_alphanumeric)));
            let all = text.split('\n').filter(full).all(is_comment);
            let left = text.split('\n').filter(full).map(indent).min().unwrap_or(0);
            let change = |l: &str| match l {
                l if !full(&l) => l.to_string(),
                l if all => {
                    let (space, rest) = l.split_at(indent(l));
                    let rest = &rest[bare.len()..];
                    format!("{space}{}", rest.strip_prefix(' ').unwrap_or(rest))
                }
                l => format!("{}{bare} {}", &l[..left], &l[left..]),
            };
            text.split('\n').map(change).collect::<Vec<_>>().join("\n")
        }
    }
}

/// Moves the lines by one step to the right or to the left.
pub fn indent(text: &str, step: &str, tab: usize, right: bool) -> String {
    let change = |l: &str| match l {
        "" => String::new(),
        l if right => format!("{step}{l}"),
        l if l.starts_with('\t') => l[1..].to_string(),
        l => l[l.bytes().take(tab).take_while(|b| *b == b' ').count()..].to_string(),
    };
    text.split('\n').map(change).collect::<Vec<_>>().join("\n")
}

/// What the file uses for one step: a tabulator, or the most common number of spaces.
pub fn step_of(text: &str) -> Option<String> {
    let (mut tabs, mut steps, mut before) = (0, [0; 9], 0);
    for line in text.lines().take(5000).filter(|l| !l.trim().is_empty()) {
        if line.starts_with('\t') {
            tabs += 1;
            continue;
        }
        let spaces = line.bytes().take_while(|b| *b == b' ').count();
        if spaces > before && spaces - before <= 8 && spaces - before > 1 {
            steps[spaces - before] += 1;
        }
        before = spaces;
    }
    let (width, count) = steps.iter().enumerate().max_by_key(|(width, count)| (**count, std::cmp::Reverse(*width)))?;
    match (tabs, *count) {
        (0, 0) => None,
        (tabs, count) if tabs > count => Some("\t".into()),
        _ => Some(" ".repeat(width)),
    }
}

/// Characters, words and lines.
pub fn count(text: &str) -> (usize, usize, usize) {
    (text.chars().count(), text.split_whitespace().count(), text.split('\n').count())
}

// ── JSON ──

fn wrong(text: &str, at: usize) -> Error {
    let before = &text[..at.min(text.len())];
    let line = before.matches('\n').count() + 1;
    let column = before.rsplit('\n').next().unwrap_or("").chars().count() + 1;
    Error::Text(format!("{}\n{}", t("This text is not correct."), tf("Line {0}, column {1}", &[&line, &column])))
}

/// Writes JSON anew without touching names, numbers or their order.
struct Json<'a> {
    text: &'a str,
    at: usize,
    out: String,
    /// Spaces for one level; None for a text without any
    step: Option<usize>,
    level: usize,
}

fn json(text: &str, step: Option<usize>) -> Result<String> {
    let mut json = Json { text, at: 0, out: String::with_capacity(text.len()), step, level: 0 };
    json.space();
    json.value()?;
    json.space();
    if json.at < text.len() { Err(wrong(text, json.at)) } else { Ok(json.out) }
}

impl Json<'_> {
    fn peek(&self) -> u8 {
        self.text.as_bytes().get(self.at).copied().unwrap_or(0)
    }

    fn space(&mut self) {
        self.at += self.text[self.at..].len() - self.text[self.at..].trim_start().len();
    }

    fn line(&mut self) {
        if let Some(step) = self.step {
            self.out.push('\n');
            self.out.extend(std::iter::repeat_n(' ', step * self.level));
        }
    }

    fn string(&mut self) -> Result<()> {
        let start = self.at;
        self.at += 1;
        loop {
            match self.peek() {
                b'"' => break,
                b'\\' => self.at += 2,
                0..0x20 => return Err(wrong(self.text, self.at)),
                _ => self.at += 1,
            }
        }
        self.at += 1;
        self.out += &self.text[start..self.at];
        Ok(())
    }

    fn value(&mut self) -> Result<()> {
        // Deeper than any real file; a damaged one must not use up the stack
        if self.level > 500 {
            return Err(wrong(self.text, self.at));
        }
        match self.peek() {
            b'"' => self.string(),
            b'{' => self.group(b'}', true),
            b'[' => self.group(b']', false),
            _ => {
                let rest = &self.text[self.at..];
                let word = &rest[..rest.find(|c: char| !(c.is_ascii_alphanumeric() || "+-.".contains(c))).unwrap_or(rest.len())];
                if !(matches!(word, "true" | "false" | "null") || is_number(word)) {
                    return Err(wrong(self.text, self.at));
                }
                self.out += word;
                self.at += word.len();
                Ok(())
            }
        }
    }

    fn group(&mut self, close: u8, named: bool) -> Result<()> {
        self.out.push(self.peek() as char);
        self.at += 1;
        self.space();
        if self.peek() == close {
            self.out.push(close as char);
            self.at += 1;
            return Ok(());
        }
        self.level += 1;
        loop {
            self.line();
            if named {
                if self.peek() != b'"' {
                    return Err(wrong(self.text, self.at));
                }
                self.string()?;
                self.space();
                if self.peek() != b':' {
                    return Err(wrong(self.text, self.at));
                }
                self.at += 1;
                self.out += if self.step.is_some() { ": " } else { ":" };
                self.space();
            }
            self.value()?;
            self.space();
            match self.peek() {
                b',' => self.out.push(','),
                sign if sign == close => break,
                _ => return Err(wrong(self.text, self.at)),
            }
            self.at += 1;
            self.space();
        }
        self.level -= 1;
        self.line();
        self.out.push(close as char);
        self.at += 1;
        Ok(())
    }
}

fn is_number(word: &str) -> bool {
    let digits = word.strip_prefix('-').unwrap_or(word);
    let whole = digits.split(['.', 'e', 'E']).next().unwrap_or("");
    !whole.is_empty()
        && whole.bytes().all(|b| b.is_ascii_digit())
        && !(whole.len() > 1 && whole.starts_with('0'))
        && !digits.ends_with(['.', '+', '-', 'e', 'E'])
        && !digits.contains(".e")
        && !digits.contains(".E")
        && word.parse::<f64>().is_ok()
}

// ── XML ──

enum Part<'a> {
    Open(&'a str),
    Close(&'a str),
    /// A tag that closes itself, a comment, CDATA or an instruction
    Alone(&'a str),
    Text(&'a str),
}

/// Places every element on a line of its own, except inside those that hold text, where a space can matter.
fn xml(text: &str, wide: bool) -> Result<String> {
    let parts = xml_parts(text)?;
    let mut out = String::with_capacity(text.len());
    let mut level = 0usize;
    // The number of elements that are open since one with text began
    let mut verbatim = 0usize;
    for (n, part) in parts.iter().enumerate() {
        let line = |out: &mut String, level: usize| {
            if wide && !out.is_empty() {
                out.push('\n');
                out.extend(std::iter::repeat_n("  ", level));
            }
        };
        match part {
            Part::Text(t) if verbatim > 0 => out += t,
            Part::Text(t) if t.trim().is_empty() => {}
            Part::Text(t) => {
                line(&mut out, level);
                out += t.trim();
            }
            Part::Open(tag) => {
                if verbatim == 0 {
                    line(&mut out, level);
                }
                out += tag;
                if verbatim > 0 || holds_text(&parts[n + 1..]) {
                    verbatim += 1;
                }
                level += 1;
            }
            Part::Close(tag) => {
                level = level.saturating_sub(1);
                if verbatim > 0 {
                    verbatim -= 1;
                } else if !matches!(parts.get(n.wrapping_sub(1)), Some(Part::Open(_))) {
                    line(&mut out, level);
                }
                out += tag;
            }
            Part::Alone(tag) => {
                if verbatim == 0 {
                    line(&mut out, level);
                }
                out += tag;
            }
        }
    }
    Ok(out)
}

/// Whether the element that begins here has words directly in it, or nothing but spaces.
fn holds_text(inside: &[Part]) -> bool {
    let mut depth = 0;
    let mut only_space = true;
    for part in inside {
        match part {
            Part::Open(_) => (depth, only_space) = (depth + 1, false),
            Part::Close(_) if depth == 0 => return only_space,
            Part::Close(_) => depth -= 1,
            Part::Alone(tag) => only_space &= tag.starts_with("<![CDATA["),
            Part::Text(t) if depth == 0 && !t.trim().is_empty() => return true,
            Part::Text(_) => {}
        }
    }
    false
}

fn xml_parts(text: &str) -> Result<Vec<Part<'_>>> {
    let mut parts = Vec::new();
    let mut open: Vec<&str> = Vec::new();
    let mut at = 0;
    while at < text.len() {
        let rest = &text[at..];
        let until = |end: &str| rest.find(end).map(|n| n + end.len()).ok_or_else(|| wrong(text, at));
        if !rest.starts_with('<') {
            let end = rest.find('<').unwrap_or(rest.len());
            if open.is_empty() && !rest[..end].trim().is_empty() {
                return Err(wrong(text, at + rest.len() - rest.trim_start().len()));
            }
            parts.push(Part::Text(&rest[..end]));
            at += end;
            continue;
        }
        let end = if rest.starts_with("<!--") {
            until("-->")?
        } else if rest.starts_with("<![CDATA[") {
            until("]]>")?
        } else if rest.starts_with("<?") {
            until("?>")?
        } else {
            tag_end(rest).ok_or_else(|| wrong(text, at))?
        };
        let tag = &rest[..end];
        let name = |from: usize| tag[from..].split(|c: char| c.is_whitespace() || c == '>' || c == '/').next().unwrap_or("");
        if tag.starts_with("<!") || tag.starts_with("<?") || tag.ends_with("/>") {
            parts.push(Part::Alone(tag));
        } else if tag.starts_with("</") {
            if open.pop() != Some(name(2)) {
                return Err(wrong(text, at));
            }
            parts.push(Part::Close(tag));
        } else if name(1).is_empty() {
            return Err(wrong(text, at));
        } else {
            open.push(name(1));
            parts.push(Part::Open(tag));
        }
        at += end;
    }
    if open.is_empty() && parts.iter().any(|p| matches!(p, Part::Alone(_) | Part::Open(_))) { Ok(parts) } else { Err(wrong(text, text.len())) }
}

/// The end of a tag; ">" in the value of an attribute does not end it, and a DOCTYPE may hold brackets.
fn tag_end(text: &str) -> Option<usize> {
    let (mut quote, mut brackets) = (None, 0);
    for (at, c) in text.char_indices().skip(1) {
        match (quote, c) {
            (Some(q), c) if q == c => quote = None,
            (Some(_), _) => {}
            (None, '"' | '\'') => quote = Some(c),
            (None, '[') => brackets += 1,
            (None, ']') => brackets -= 1,
            (None, '>') if brackets <= 0 => return Some(at + 1),
            (None, '<') if brackets <= 0 => return None,
            _ => {}
        }
    }
    None
}
