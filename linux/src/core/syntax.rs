//! Colors for the text of programs and settings. What the languages look like is described by shared/syntax.json,
//! which is the same on all systems; this file only reads it. Text is taken line by line: every line begins
//! with the state in which the one before it ended.

use gtk::glib::{self, GString, Regex, RegexCompileFlags, RegexMatchFlags};
use std::cell::OnceCell;
use std::collections::HashSet;
use tinyjson::JsonValue;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Role {
    Comment,
    Keyword,
    String,
    Number,
    Type,
    Function,
    Error,
}

pub const ROLES: [Role; 7] = [Role::Comment, Role::Keyword, Role::String, Role::Number, Role::Type, Role::Function, Role::Error];

impl Role {
    pub fn name(self) -> &'static str {
        ["comment", "keyword", "string", "number", "type", "function", "error"][self as usize]
    }

    fn from(name: &str) -> Option<Role> {
        ROLES.into_iter().find(|r| r.name() == name)
    }
}

/// A part of a line, in bytes.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Piece {
    pub start: usize,
    pub end: usize,
    pub role: Role,
}

/// What a line leaves open for the next one.
#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub enum State {
    #[default]
    None,
    Comment(usize, u32),
    String(usize),
    Heredoc(Box<str>),
    Tag(Box<str>),
    TagString(char, Box<str>),
    CData,
    Embed(Box<str>, Box<State>),
}

struct Rule {
    regex: Regex,
    /// One for every group of a line rule, only the first for the others
    roles: Vec<Role>,
    first: String,
    at_word: bool,
}

#[derive(Default)]
struct Pair {
    open: String,
    close: String,
    escape: String,
    multiline: bool,
    line_start: bool,
    is_char: bool,
}

#[derive(Default)]
pub struct Language {
    pub id: String,
    pub name: String,
    endings: Vec<String>,
    files: Vec<String>,
    programs: Vec<String>,
    line_comment: Vec<String>,
    block_comment: Vec<Pair>,
    strings: Vec<Pair>,
    line_rules: Vec<Rule>,
    inline: Vec<Rule>,
    prefixes: Vec<(String, Option<Role>)>,
    embed: Vec<(String, String)>,
    heredoc: Option<Regex>,
    constants: HashSet<String>,
    keywords: HashSet<String>,
    types: HashSet<String>,
    key: String,
    word_chars: String,
    word_end: String,
    comment_with: String,
    indent_after: String,
    comment_at_start: bool,
    comment_needs_space: bool,
    nested_comments: bool,
    ignores_case: bool,
    prefix_plain: bool,
    functions: bool,
    capital_types: bool,
    markup: bool,
    plain: bool,
    pub uses_tabs: bool,
}

/// How a line is made a comment.
pub enum CommentWith<'a> {
    Line(&'a str),
    Block(&'a str, &'a str),
}

struct Table {
    number: Regex,
    languages: Vec<Language>,
}

// ── Reading the table ──

/// The table means letters and digits of English by \w, \d, \s and \b, the library means those of all alphabets.
fn regex(pattern: &str, ignore_case: bool) -> Option<Regex> {
    const WORD: &str = "A-Za-z0-9_";
    let mut out = String::new();
    let (mut chars, mut in_set) = (pattern.chars(), false);
    while let Some(c) = chars.next() {
        match c {
            '\\' => match chars.next()? {
                'w' if in_set => out += WORD,
                'w' => out += &format!("[{WORD}]"),
                'W' if !in_set => out += &format!("[^{WORD}]"),
                'd' if in_set => out += "0-9",
                'd' => out += "[0-9]",
                's' if in_set => out += r" \t\n\r\f\x0B",
                's' => out += r"[ \t\n\r\f\x0B]",
                'S' if !in_set => out += r"[^ \t\n\r\f\x0B]",
                'b' if !in_set => out += &format!("(?:(?<![{WORD}])(?=[{WORD}])|(?<=[{WORD}])(?![{WORD}]))"),
                other => out.extend(['\\', other]),
            },
            '[' if !in_set => {
                in_set = true;
                out.push(c);
            }
            ']' => {
                in_set = false;
                out.push(c);
            }
            _ => out.push(c),
        }
    }
    let flags = RegexCompileFlags::OPTIMIZE | if ignore_case { RegexCompileFlags::CASELESS } else { RegexCompileFlags::empty() };
    Regex::new(&out, flags, RegexMatchFlags::empty()).ok().flatten()
}

type Object = std::collections::HashMap<String, JsonValue>;

fn text(o: &Object, key: &str) -> String {
    o.get(key).and_then(|v| v.get::<String>()).cloned().unwrap_or_default()
}

fn flag(o: &Object, key: &str) -> bool {
    o.get(key).and_then(|v| v.get::<bool>()).copied().unwrap_or(false)
}

fn list<'a>(o: &'a Object, key: &str) -> &'a [JsonValue] {
    o.get(key).and_then(|v| v.get::<Vec<JsonValue>>()).map_or(&[], |v| v)
}

fn texts<T: FromIterator<String>>(o: &Object, key: &str) -> T {
    list(o, key).iter().filter_map(|v| v.get::<String>().cloned()).collect()
}

fn pairs(o: &Object, key: &str) -> Vec<Pair> {
    let pair = |o: &Object| Pair {
        open: text(o, "open"),
        close: text(o, "close"),
        escape: text(o, "escape"),
        multiline: flag(o, "multiline"),
        line_start: flag(o, "lineStart"),
        is_char: flag(o, "char"),
    };
    list(o, key).iter().filter_map(|v| v.get::<Object>().map(pair)).collect()
}

/// Names with a value each, the longest ones first.
fn named(o: &Object, key: &str) -> Vec<(String, String)> {
    let map = o.get(key).and_then(|v| v.get::<Object>());
    let mut all: Vec<_> = map.into_iter().flatten().filter_map(|(k, v)| Some((k.clone(), v.get::<String>()?.clone()))).collect();
    all.sort_by_key(|(k, _)| std::cmp::Reverse(k.len()));
    all
}

impl Language {
    fn read(o: &Object) -> Language {
        let ignores_case = flag(o, "caseInsensitive");
        let words = |key: &str| texts::<Vec<String>>(o, key).into_iter().map(|w| if ignores_case { w.to_lowercase() } else { w }).collect();
        let rules = |key: &str| {
            let rule = |o: &Object| {
                let mut names: Vec<String> = texts(o, "roles");
                names.extend(Some(text(o, "role")).filter(|r| !r.is_empty()));
                Some(Rule {
                    regex: regex(&text(o, "match"), ignores_case)?,
                    roles: names.iter().filter_map(|n| Role::from(n)).collect(),
                    first: text(o, "first"),
                    at_word: flag(o, "atWord"),
                })
            };
            list(o, key).iter().filter_map(|v| v.get::<Object>().and_then(rule)).collect()
        };
        Language {
            id: text(o, "id"),
            name: text(o, "name"),
            endings: texts(o, "ext"),
            files: texts(o, "files"),
            programs: texts(o, "shebang"),
            line_comment: texts(o, "lineComment"),
            block_comment: pairs(o, "blockComment"),
            strings: pairs(o, "strings"),
            line_rules: rules("lineRules"),
            inline: rules("inline"),
            prefixes: named(o, "prefixes").into_iter().map(|(k, role)| (k, Role::from(&role))).collect(),
            embed: named(o, "embed"),
            heredoc: Some(text(o, "heredoc")).filter(|h| !h.is_empty()).and_then(|h| regex(&h, false)),
            constants: words("constants"),
            keywords: words("keywords"),
            types: words("types"),
            key: text(o, "key"),
            word_chars: text(o, "wordChars"),
            word_end: text(o, "wordEnd"),
            comment_with: text(o, "commentWith"),
            indent_after: text(o, "indentAfter"),
            comment_at_start: flag(o, "commentAtStart"),
            comment_needs_space: flag(o, "commentNeedsSpace"),
            nested_comments: flag(o, "nestedComments"),
            ignores_case,
            prefix_plain: flag(o, "prefixPlain"),
            functions: flag(o, "functions"),
            capital_types: flag(o, "capitalTypes"),
            markup: flag(o, "markup"),
            plain: flag(o, "plain"),
            uses_tabs: flag(o, "useTabs"),
        }
    }

    pub fn comment_with(&self) -> Option<CommentWith<'_>> {
        match (self.comment_with.as_str(), self.line_comment.first(), self.block_comment.first()) {
            ("", Some(line), _) => Some(CommentWith::Line(line)),
            ("", None, Some(block)) => Some(CommentWith::Block(&block.open, &block.close)),
            ("", None, None) => None,
            (own, ..) => Some(CommentWith::Line(own)),
        }
    }

    /// Whether the line after one with this end begins further to the right.
    pub fn indents_after(&self, line: &str) -> bool {
        line.trim_end().chars().next_back().is_some_and(|c| self.indent_after.contains(c))
    }
}

fn table() -> &'static Table {
    // Patterns belong to one thread. They are needed in that of the window, and in the one that compares versions.
    thread_local!(static TABLE: &'static Table = Box::leak(Box::new(Table::read())));
    TABLE.with(|t| *t)
}

impl Table {
    fn read() -> Table {
        let json: JsonValue = include_str!("../../../shared/syntax.json").parse().expect("The table of languages is part of the program");
        let root = json.get::<Object>().expect("The table is an object");
        Table {
            number: regex(&text(root, "number"), false).expect("Numbers are described"),
            languages: list(root, "languages").iter().filter_map(|l| l.get().map(Language::read)).collect(),
        }
    }
}

pub fn languages() -> &'static [Language] {
    &table().languages
}

pub fn language(id: &str) -> Option<&'static Language> {
    languages().iter().find(|l| l.id == id)
}

/// The language of a file, by its name, or by the program that its first line asks for.
pub fn detect(name: &str, first_line: &str) -> Option<&'static Language> {
    let by = |test: &dyn Fn(&&Language) -> bool| languages().iter().find(test);
    if let Some(found) = by(&|l| l.files.iter().any(|f| f == name)) {
        return Some(found);
    }
    let ending = name.rfind('.').filter(|at| *at > 0).map(|at| name[at + 1..].to_lowercase()).unwrap_or_default();
    if !ending.is_empty()
        && let Some(found) = by(&|l| l.endings.contains(&ending))
    {
        return Some(found);
    }
    if let Some(line) = first_line.strip_prefix("#!") {
        let mut words = line.split_whitespace().map(|w| w.rsplit('/').next().unwrap_or(w));
        let program = words.find(|w| *w != "env" && !w.starts_with('-'))?;
        let program = program.trim_end_matches(|c: char| c.is_ascii_digit() || c == '.');
        if let Some(found) = by(&|l| l.programs.iter().any(|p| p == program)) {
            return Some(found);
        }
    }
    if first_line.starts_with("<?xml") { language("xml") } else { None }
}

// ── Coloring ──

fn is_word(c: Option<char>, extra: &str) -> bool {
    c.is_some_and(|c| c == '_' || c.is_alphanumeric() || extra.contains(c))
}

fn char_at(line: &str, at: usize) -> Option<char> {
    line[at..].chars().next()
}

/// The first place after `from` whose character does not pass.
fn skip(line: &str, from: usize, passes: impl Fn(char) -> bool) -> usize {
    line[from..].find(|c| !passes(c)).map_or(line.len(), |n| from + n)
}

/// Where a string that is open at `at` ends, and whether it was closed.
fn string_end(line: &str, mut at: usize, s: &Pair) -> (usize, bool) {
    let doubled = s.escape.len() == 2;
    while let Some(c) = char_at(line, at) {
        let rest = &line[at..];
        if !s.escape.is_empty() && rest.starts_with(&s.escape) {
            at += if doubled { 2 } else { c.len_utf8() + char_at(line, at + c.len_utf8()).map_or(0, char::len_utf8) };
        } else if rest.starts_with(&s.close) {
            return (at + s.close.len(), true);
        } else {
            at += c.len_utf8();
        }
    }
    (line.len(), false)
}

/// Where a comment ends, and how many are still open there.
fn comment_end(line: &str, mut at: usize, c: &Pair, mut depth: u32, nested: bool) -> (usize, u32) {
    while let Some(letter) = char_at(line, at) {
        let rest = &line[at..];
        if rest.starts_with(&c.close) && !(c.line_start && at > 0) {
            depth -= 1;
            at += c.close.len();
            if depth == 0 {
                return (if c.line_start { line.len() } else { at }, 0);
            }
        } else if nested && rest.starts_with(&c.open) {
            depth += 1;
            at += c.open.len();
        } else {
            at += letter.len_utf8();
        }
    }
    (line.len(), depth)
}

/// Whether one character in apostrophes begins here: 'a', '\n', '\x41' or '\u{1F600}', and not a lifetime of Rust.
fn is_one_char(text: &str) -> bool {
    let Some(inside) = text.strip_prefix('\'') else { return false };
    let after = |s: &str, n: usize| s.char_indices().nth(n).is_some_and(|(at, _)| s[at..].starts_with('\''));
    match inside.strip_prefix('\\') {
        Some(code) if code.starts_with("u{") && code.find('}').is_some_and(|end| code[end + 1..].starts_with('\'')) => true,
        Some(code) => code.starts_with('x') && after(code, 3) || after(code, 1),
        None => !inside.starts_with('\'') && after(inside, 1),
    }
}

/// The line in the form that the library for patterns needs, made only when a pattern is used.
struct Subject<'a> {
    line: &'a str,
    copy: OnceCell<GString>,
}

impl<'a> Subject<'a> {
    fn new(line: &'a str) -> Self {
        Subject { line, copy: OnceCell::new() }
    }

    fn find(&self, regex: &Regex, from: usize, here: bool) -> Option<glib::MatchInfo<'_>> {
        let copy = self.copy.get_or_init(|| self.line.replace('\0', " ").into());
        let flags = if here { RegexMatchFlags::ANCHORED } else { RegexMatchFlags::empty() };
        regex.match_full(copy.as_gstr(), from as i32, flags).ok().filter(|m| m.matches())
    }

    fn end(&self, regex: &Regex, from: usize) -> Option<usize> {
        span(&self.find(regex, from, true)?, 0).map(|s| s.1).filter(|end| *end > from)
    }
}

fn span(m: &glib::MatchInfo, group: i32) -> Option<(usize, usize)> {
    m.fetch_pos(group).filter(|(start, end)| *start >= 0 && end > start).map(|(start, end)| (start as usize, end as usize))
}

/// The colored parts of a line, in order, and the state for the next one.
pub fn color(language: &Language, line: &str, state: State, out: &mut Vec<Piece>) -> State {
    if language.markup { markup(language, line, state, out) } else { code(language, line, state, out) }
}

fn code(l: &Language, line: &str, state: State, out: &mut Vec<Piece>) -> State {
    let mut put = |start: usize, end: usize, role: Role| {
        if end > start {
            out.push(Piece { start, end, role });
        }
    };
    let n = line.len();
    let mut i = 0;
    let begins_free = state == State::None;
    match &state {
        State::Heredoc(word) => {
            put(0, n, Role::String);
            let last = line.trim();
            return if last == &**word || last.trim_end_matches(';') == &**word { State::None } else { state };
        }
        State::Comment(which, depth) => {
            let (end, left) = comment_end(line, 0, &l.block_comment[*which], *depth, l.nested_comments);
            put(0, end, Role::Comment);
            if left > 0 {
                return State::Comment(*which, left);
            }
            i = end;
        }
        State::String(which) => {
            let (end, closed) = string_end(line, 0, &l.strings[*which]);
            put(0, end, Role::String);
            if !closed {
                return state;
            }
            i = end;
        }
        _ => {}
    }
    let subject = Subject::new(line);
    // What a rule for whole lines has colored already
    let mut ready: Vec<Piece> = Vec::new();
    if begins_free && let Some((rule, m)) = l.line_rules.iter().find_map(|r| subject.find(&r.regex, 0, false).map(|m| (r, m))) {
        ready = rule.roles.iter().enumerate().filter_map(|(g, role)| span(&m, g as i32 + 1).map(|(start, end)| Piece { start, end, role: *role })).collect();
    }
    let extra = l.word_chars.as_str();
    let mut after = State::None;
    let mut before: Option<char> = line[..i].chars().next_back();
    'line: while let Some(c) = char_at(line, i) {
        let start = i;
        let rest = &line[i..];
        let is_first = || line[..i].trim().is_empty();
        let next = 'found: {
            if let Some(piece) = ready.iter().find(|p| p.start == i) {
                put(i, piece.end, piece.role);
                break 'found piece.end;
            }
            for rule in l.inline.iter().filter(|r| r.first.contains(c) && !(r.at_word && is_word(before, ""))) {
                if let Some(end) = subject.end(&rule.regex, i) {
                    put(i, end, rule.roles[0]);
                    break 'found end;
                }
            }
            if let Some(which) = l.block_comment.iter().position(|b| rest.starts_with(&b.open) && !(b.line_start && i > 0)) {
                let block = &l.block_comment[which];
                let (end, depth) = comment_end(line, i + block.open.len(), block, 1, l.nested_comments);
                put(i, end, Role::Comment);
                if depth > 0 {
                    return State::Comment(which, depth);
                }
                break 'found end;
            }
            if l.line_comment.iter().any(|x| rest.starts_with(x.as_str()))
                && !(l.comment_at_start && !is_first())
                && !(l.comment_needs_space && before.is_some_and(|b| !b.is_whitespace()))
            {
                put(i, n, Role::Comment);
                break 'line;
            }
            if let Some(regex) = l.heredoc.as_ref().filter(|_| c == '<')
                && let Some(m) = subject.find(regex, i, true)
                && let (Some((_, end)), Some((a, b))) = (span(&m, 0), span(&m, 1))
            {
                after = State::Heredoc(line[a..b].into());
                put(i, end, Role::String);
                break 'found end;
            }
            if let Some(which) = l.strings.iter().position(|s| rest.starts_with(&s.open) && !(s.line_start && !is_first()) && !(s.is_char && !is_one_char(rest))) {
                let string = &l.strings[which];
                let (end, closed) = string_end(line, i + string.open.len(), string);
                let is_key = closed && !l.key.is_empty() && line[end..].trim_start().starts_with(&l.key);
                put(i, end, if is_key { Role::Function } else { Role::String });
                if !closed && string.multiline {
                    return State::String(which);
                }
                break 'found end;
            }
            if l.plain {
                break 'found i + c.len_utf8();
            }
            if c.is_ascii_digit()
                && !is_word(before, extra)
                && let Some(end) = subject.end(&table().number, i)
            {
                put(i, end, Role::Number);
                break 'found end;
            }
            if let Some((prefix, role)) = l.prefixes.iter().find(|(p, _)| rest.starts_with(p.as_str()))
                && before != prefix.chars().next_back()
            {
                let from = i + prefix.len();
                let next = char_at(line, from);
                if is_word(next, "") && !(prefix == "." && next.is_some_and(|c| c.is_numeric())) {
                    let end = skip(line, from, |c| is_word(Some(c), if l.prefix_plain { "" } else { extra }));
                    if l.has(&l.constants, &line[i..end]) {
                        put(i, end, Role::Number);
                    } else if let Some(role) = role {
                        put(i, end, *role);
                    }
                    break 'found end;
                }
            }
            if c.is_alphabetic() || c == '_' || extra.contains(c) && c != '-' {
                let mut end = skip(line, i + c.len_utf8(), |c| is_word(Some(c), extra));
                if let Some(last) = char_at(line, end).filter(|c| l.word_end.contains(*c))
                    && !line[end + last.len_utf8()..].starts_with('=')
                {
                    end += last.len_utf8();
                }
                if let Some(role) = l.role_of(&line[i..end], &line[end..]) {
                    put(i, end, role);
                }
                break 'found end;
            }
            i + c.len_utf8()
        };
        i = next;
        before = line[start..i].chars().next_back();
    }
    after
}

impl Language {
    fn has(&self, words: &HashSet<String>, word: &str) -> bool {
        if self.ignores_case { words.contains(&word.to_lowercase()) } else { words.contains(word) }
    }

    fn role_of(&self, word: &str, rest: &str) -> Option<Role> {
        if !self.key.is_empty() && rest.trim_start().starts_with(&self.key) {
            return Some(Role::Function);
        }
        if self.has(&self.constants, word) {
            Some(Role::Number)
        } else if self.has(&self.keywords, word) {
            Some(Role::Keyword)
        } else if self.has(&self.types, word) {
            Some(Role::Type)
        } else if self.functions && rest.starts_with('(') {
            Some(Role::Function)
        } else if self.capital_types && word.starts_with(char::is_uppercase) && word.contains(char::is_lowercase) {
            Some(Role::Type)
        } else {
            None
        }
    }
}

fn is_ascii_word(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

/// The end of "<name", "</name", "<!name" or "<?name" at the beginning of the text.
fn tag_end(text: &str) -> Option<usize> {
    let from = if text.starts_with("</") { 2 } else { 1 };
    text[from..].starts_with(|c: char| c.is_ascii_alphabetic() || "_?!".contains(c)).then(|| skip(text, from + 1, |c| is_ascii_word(c) || ":.-".contains(c)))
}

/// The end of "&name;" or "&#160;" at the beginning of the text.
fn entity_end(text: &str) -> Option<usize> {
    let from = if text.starts_with("&#") { 2 } else { 1 };
    let end = skip(text, from, is_ascii_word);
    (end > from && text[end..].starts_with(';')).then_some(end + 1)
}

/// "</script" without regard to case, and not "</scripts".
fn closing_tag(line: &str, from: usize, name: &str) -> Option<usize> {
    line[from..].match_indices("</").map(|(at, _)| from + at).find(|at| {
        let after = &line.as_bytes()[at + 2..];
        after.len() >= name.len() && after[..name.len()].eq_ignore_ascii_case(name.as_bytes()) && !after.get(name.len()).is_some_and(|c| is_ascii_word(*c as char))
    })
}

fn markup(l: &Language, line: &str, mut state: State, out: &mut Vec<Piece>) -> State {
    let n = line.len();
    let comment = &l.block_comment[0];
    let mut i = 0;
    let to = |text: &str, from: usize| line[from..].find(text).map(|at| from + at + text.len());
    while i < n || matches!(state, State::Embed(..)) {
        let mut put = |start: usize, end: usize, role: Role| {
            if end > start {
                out.push(Piece { start, end, role });
            }
            end
        };
        let rest = &line[i..];
        match std::mem::take(&mut state) {
            State::Embed(name, inner) => {
                let close = closing_tag(line, i, &name);
                let end = close.unwrap_or(n);
                let id = l.embed.iter().find(|e| e.0 == *name).map(|e| e.1.as_str());
                let mut after = *inner;
                if let Some(language) = id.and_then(language) {
                    let from = out.len();
                    after = color(language, &line[i..end], after, out);
                    out[from..].iter_mut().for_each(|p| (p.start, p.end) = (p.start + i, p.end + i));
                }
                if close.is_none() {
                    return State::Embed(name, Box::new(after));
                }
                i = end;
            }
            State::Comment(..) => {
                let (end, depth) = comment_end(line, i, comment, 1, false);
                i = put(i, end, Role::Comment);
                if depth > 0 {
                    state = State::Comment(0, 1);
                }
            }
            State::CData => {
                let end = to("]]>", i);
                i = put(i, end.unwrap_or(n), Role::String);
                if end.is_none() {
                    state = State::CData;
                }
            }
            State::TagString(quote, name) => {
                let end = to(quote.encode_utf8(&mut [0; 4]), i);
                i = put(i, end.unwrap_or(n), Role::String);
                state = if end.is_some() { State::Tag(name) } else { State::TagString(quote, name) };
            }
            State::Tag(name) => {
                let c = rest.chars().next().unwrap_or(' ');
                if c == '>' || rest.starts_with("/>") || rest.starts_with("?>") {
                    i = put(i, i + if c == '>' { 1 } else { 2 }, Role::Type);
                    if c == '>' && l.embed.iter().any(|e| e.0 == *name) {
                        state = State::Embed(name, Box::default());
                    }
                } else if c == '"' || c == '\'' {
                    let end = to(c.encode_utf8(&mut [0; 4]), i + 1);
                    i = put(i, end.unwrap_or(n), Role::String);
                    state = if end.is_some() { State::Tag(name) } else { State::TagString(c, name) };
                } else {
                    i = if is_word(Some(c), ":@") { put(i, skip(line, i, |c| is_word(Some(c), ":.@-")), Role::Function) } else { i + c.len_utf8() };
                    state = State::Tag(name);
                }
            }
            _ => {
                if rest.starts_with(&comment.open) {
                    let (end, depth) = comment_end(line, i + comment.open.len(), comment, 1, false);
                    i = put(i, end, Role::Comment);
                    if depth > 0 {
                        state = State::Comment(0, 1);
                    }
                } else if rest.starts_with("<![CDATA[") {
                    state = State::CData;
                } else if let Some(end) = rest.starts_with('<').then(|| tag_end(rest)).flatten() {
                    state = State::Tag(rest[..end].trim_start_matches('<').to_lowercase().into());
                    i = put(i, i + end, Role::Type);
                } else if let Some(end) = rest.starts_with('&').then(|| entity_end(rest)).flatten() {
                    i = put(i, i + end, Role::Number);
                } else {
                    i += rest.chars().next().map_or(1, char::len_utf8);
                }
            }
        }
    }
    state
}
