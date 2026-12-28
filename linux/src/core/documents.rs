//! Reads documents that are shown and not edited: tables of values and RTF.

use gtk::glib;
use std::collections::HashMap;

/// Rows of a file with values divided by commas, semicolons, tabs or bars.
pub fn table(text: &str) -> Vec<Vec<String>> {
    let divider = divider(text);
    let (mut rows, mut row, mut value) = (Vec::new(), Vec::new(), String::new());
    let mut quoted = false;
    let mut letters = text.chars().peekable();
    while let Some(c) = letters.next() {
        match c {
            '"' if quoted && letters.peek() == Some(&'"') => {
                letters.next();
                value.push('"');
            }
            '"' if quoted => quoted = false,
            '"' if value.is_empty() => quoted = true,
            '\n' if !quoted => {
                row.push(std::mem::take(&mut value));
                rows.push(std::mem::take(&mut row));
            }
            c if c == divider && !quoted => row.push(std::mem::take(&mut value)),
            c => value.push(c),
        }
    }
    if !value.is_empty() || !row.is_empty() {
        row.push(value);
        rows.push(row);
    }
    rows.retain(|r: &Vec<String>| r.iter().any(|v| !v.is_empty()));
    rows
}

/// The sign that divides the first lines into the same number of parts, and into the most of them.
fn divider(text: &str) -> char {
    let parts = |sign: char| {
        let mut counts = text.lines().filter(|l| !l.is_empty()).take(10).map(|line| {
            let mut quoted = false;
            line.chars()
                .filter(|c| {
                    quoted ^= *c == '"';
                    *c == sign && !quoted
                })
                .count()
        });
        let first = counts.next().unwrap_or(0);
        (counts.all(|n| n == first), first)
    };
    [',', '\t', '|', ';'].into_iter().filter(|s| parts(*s).1 > 0).max_by_key(|s| parts(*s)).unwrap_or(',')
}

/// How a part of a document looks. Numbers point to the tables of the document.
#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub struct Look {
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
    pub strike: bool,
    /// In half points; zero means the usual 12 points
    pub size: i32,
    pub font: i32,
    pub color: usize,
    pub align: Align,
}

#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub enum Align {
    #[default]
    Left,
    Middle,
    Right,
}

/// An RTF document.
#[derive(Default, Debug)]
pub struct Rtf {
    pub text: String,
    /// Where each look begins, in characters
    pub looks: Vec<(usize, Look)>,
    pub fonts: HashMap<i32, String>,
    /// The first one is the usual color
    pub colors: Vec<Option<[u8; 3]>>,
}

#[derive(Clone, Copy, PartialEq)]
enum Inside {
    Text,
    Fonts,
    Colors,
    /// Something that is not shown
    Other,
}

#[derive(Clone, Copy)]
struct Group {
    inside: Inside,
    look: Look,
    /// How many signs stand in for a Unicode one
    stand_ins: usize,
}

impl Rtf {
    pub fn read(bytes: &[u8]) -> Option<Rtf> {
        if !bytes.starts_with(b"{\\rtf") {
            return None;
        }
        let mut reader = Reader { rtf: Rtf::default(), raw: Vec::new(), high: None, page: "WINDOWS-1252".into(), length: 0, font: 0, color: None };
        reader.read(bytes)?;
        Some(reader.rtf)
    }
}

struct Reader {
    rtf: Rtf,
    /// Signs that wait for being turned into letters
    raw: Vec<u8>,
    /// The first half of a sign that comes as two words
    high: Option<u16>,
    page: String,
    /// Characters so far
    length: usize,
    /// The font and the color that the tables describe now
    font: i32,
    color: Option<[u8; 3]>,
}

impl Reader {
    fn read(&mut self, bytes: &[u8]) -> Option<()> {
        let mut groups = vec![Group { inside: Inside::Text, look: Look::default(), stand_ins: 1 }];
        let mut skip = 0usize;
        let mut at = 0;
        while at < bytes.len() {
            let byte = bytes[at];
            at += 1;
            let group = *groups.last()?;
            match byte {
                b'{' => groups.push(group),
                b'}' => {
                    self.flush(&group);
                    groups.pop();
                    if groups.len() <= 1 {
                        break;
                    }
                }
                b'\r' | b'\n' => {}
                b'\\' => {
                    let next = *bytes.get(at)?;
                    if next.is_ascii_alphabetic() {
                        let end = |from: usize, fits: fn(&u8) -> bool| bytes[from..].iter().position(|b| !fits(b)).map_or(bytes.len(), |n| from + n);
                        let word_end = end(at, u8::is_ascii_alphabetic);
                        let word = std::str::from_utf8(&bytes[at..word_end]).ok()?;
                        let sign = usize::from(bytes.get(word_end) == Some(&b'-'));
                        let number_end = end(word_end + sign, u8::is_ascii_digit);
                        let number = std::str::from_utf8(&bytes[word_end..number_end]).ok()?.parse::<i32>().ok();
                        at = number_end + usize::from(bytes.get(number_end) == Some(&b' '));
                        if word == "u" && group.inside == Inside::Text {
                            self.flush(&group);
                            self.add_half(number.unwrap_or(0) as u16, &group.look);
                            skip = group.stand_ins;
                        } else {
                            self.word(word, number, groups.last_mut()?);
                        }
                        continue;
                    }
                    at += 1;
                    let sign = match next {
                        b'\'' => {
                            let code = bytes.get(at..at + 2).and_then(|h| u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok());
                            at += 2;
                            code?
                        }
                        b'*' => {
                            groups.last_mut()?.inside = Inside::Other;
                            continue;
                        }
                        b'~' => b' ',
                        b'_' => b'-',
                        b'\n' | b'\r' => b'\n',
                        b'\\' | b'{' | b'}' => next,
                        _ => continue,
                    };
                    if skip > 0 {
                        skip -= 1;
                    } else {
                        self.sign(sign, &group);
                    }
                }
                _ if skip > 0 => skip -= 1,
                _ => self.sign(byte, &group),
            }
        }
        let last = *groups.last()?;
        self.flush(&last);
        Some(())
    }

    fn word(&mut self, word: &str, number: Option<i32>, group: &mut Group) {
        let is_on = number != Some(0);
        match (group.inside, word) {
            (_, "ansicpg") => self.page = format!("CP{}", number.unwrap_or(1252)),
            (_, "uc") => group.stand_ins = number.unwrap_or(1).max(0) as usize,
            (_, "fonttbl") => group.inside = Inside::Fonts,
            (_, "colortbl") => group.inside = Inside::Colors,
            (
                _,
                "stylesheet" | "info" | "pict" | "object" | "header" | "footer" | "headerl" | "headerr" | "footerl" | "footerr" | "listtable" | "themedata" | "falt" | "panose",
            ) => group.inside = Inside::Other,
            (Inside::Fonts, "f") => self.font = number.unwrap_or(0),
            (Inside::Colors, "red" | "green" | "blue") => {
                let place = ["red", "green", "blue"].iter().position(|w| *w == word).unwrap_or(0);
                self.color.get_or_insert_default()[place] = number.unwrap_or(0).clamp(0, 255) as u8;
            }
            (Inside::Text, _) => {
                let text: &[u8] = match word {
                    "par" | "line" | "row" | "sect" | "page" => b"\n",
                    "tab" | "cell" => b"\t",
                    "emdash" => b" - ",
                    "endash" => b"-",
                    "lquote" | "rquote" => b"'",
                    "ldblquote" | "rdblquote" => b"\"",
                    "bullet" => b"*",
                    _ => b"",
                };
                self.raw.extend(text);
                let mut look = group.look;
                match word {
                    "plain" => look = Look { align: look.align, ..Look::default() },
                    "pard" | "ql" | "qj" => look.align = Align::Left,
                    "qc" => look.align = Align::Middle,
                    "qr" => look.align = Align::Right,
                    "b" => look.bold = is_on,
                    "i" => look.italic = is_on,
                    "ul" | "uldb" | "ulw" | "uld" => look.underline = is_on,
                    "ulnone" => look.underline = false,
                    "strike" => look.strike = is_on,
                    "fs" => look.size = number.unwrap_or(0).clamp(0, 400),
                    "f" => look.font = number.unwrap_or(0),
                    "cf" => look.color = number.unwrap_or(0).max(0) as usize,
                    _ => {}
                }
                if look != group.look {
                    self.flush(group);
                    group.look = look;
                }
            }
            _ => {}
        }
    }

    fn sign(&mut self, sign: u8, group: &Group) {
        match (group.inside, sign) {
            (Inside::Other, _) => {}
            (Inside::Colors, b';') => self.rtf.colors.push(self.color.take()),
            (Inside::Colors, _) => {}
            (Inside::Fonts, b';') => {
                let name = String::from_utf8_lossy(&self.raw).trim().to_string();
                self.raw.clear();
                self.rtf.fonts.insert(self.font, name);
            }
            _ => self.raw.push(sign),
        }
    }

    /// Ends a part with one look.
    fn flush(&mut self, group: &Group) {
        if self.raw.is_empty() || group.inside != Inside::Text {
            return;
        }
        let text = match glib::convert(&self.raw, "UTF-8", self.page.as_str()) {
            Ok((text, _)) => String::from_utf8_lossy(&text).into_owned(),
            Err(_) => String::from_utf8_lossy(&self.raw).into_owned(),
        };
        self.raw.clear();
        self.add(&text, &group.look);
    }

    fn add(&mut self, text: &str, look: &Look) {
        if self.rtf.looks.last().is_none_or(|last| last.1 != *look) {
            self.rtf.looks.push((self.length, *look));
        }
        self.length += text.chars().count();
        self.rtf.text += text;
    }

    fn add_half(&mut self, half: u16, look: &Look) {
        let halves = [self.high.take(), Some(half)];
        if (0xD800..0xDC00).contains(&half) {
            self.high = Some(half);
            return;
        }
        for sign in char::decode_utf16(halves.into_iter().flatten()) {
            self.add(sign.unwrap_or('\u{FFFD}').encode_utf8(&mut [0; 4]), look);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tables_are_divided() {
        let rows = table("Name;Size;Note\n\"a;b\";12;\"say \"\"hi\"\"\nthere\"\n\nc;3;1,5\n");
        assert_eq!(rows, [vec!["Name", "Size", "Note"], vec!["a;b", "12", "say \"hi\"\nthere"], vec!["c", "3", "1,5"]]);
        assert_eq!(table("a\tb\n1\t2"), [["a", "b"], ["1", "2"]]);
        assert_eq!(table("one\ntwo\n").len(), 2);
    }

    #[test]
    fn rtf_has_text_and_look() {
        let file = br"{\rtf1\ansi\ansicpg1250\uc1{\fonttbl{\f0\fswiss Arial;}{\f1 Times;}}{\colortbl;\red255\green0\blue16;}{\*\generator X;}\f0\b Za\'bf\'f3\'b3\'e6\b0  g\u281?\'9cl\u261 a\par\pard\qc\fs48\cf1 Two\tab \{x\}\par\u-10179?\u-8704?}";
        let rtf = Rtf::read(file).unwrap();
        assert_eq!(rtf.text, "Zażółć gęślą\nTwo\t{x}\n😀");
        assert_eq!((rtf.fonts[&0].as_str(), rtf.fonts[&1].as_str()), ("Arial", "Times"));
        assert_eq!(rtf.colors, [None, Some([255, 0, 16])]);
        assert_eq!(rtf.looks[0], (0, Look { bold: true, ..Look::default() }));
        assert_eq!(rtf.looks[1], (6, Look::default()));
        assert_eq!(*rtf.looks.last().unwrap(), (13, Look { size: 48, color: 1, align: Align::Middle, ..Look::default() }));
        assert!(Rtf::read(b"text").is_none());
        assert!(Rtf::read(b"{\\rtf1 cut \\").is_none() && Rtf::read(b"{\\rtf1 cut {").is_some());
    }
}
