//! "*.jpg; *.png; !copy*; >10MB; <7d": which files are meant.

use crate::folder::Item;
use crate::names::folded;
use gtk::glib;
use std::borrow::Cow;

enum Name {
    Part(String),
    Glob(String),
}

struct Limit {
    of_size: bool,
    /// Larger or older than the value, otherwise smaller or younger
    above: bool,
    /// Bytes or seconds
    value: i64,
}

/// Each rule stands next to whether it excludes.
#[derive(Default)]
pub struct Patterns {
    names: Vec<(bool, Name)>,
    limits: Vec<(bool, Limit)>,
    is_filter: bool,
    now: i64,
}

impl Patterns {
    /// For selecting, where the whole name has to fit. A piece that makes no sense comes back as the error.
    pub fn new(text: &str, now: i64) -> Result<Self, String> {
        let mut all = Patterns { now, ..Default::default() };
        for piece in pieces(text) {
            if !all.add(&piece) {
                return Err(piece.text);
            }
        }
        Ok(all)
    }

    /// For the filter of a list, where a part of the name is enough. What is still being typed does not count.
    pub fn filter(text: &str, now: i64) -> Self {
        let mut all = Patterns { is_filter: true, now, ..Default::default() };
        for piece in pieces(text) {
            all.add(&piece);
        }
        all
    }

    fn add(&mut self, piece: &Piece) -> bool {
        let text = &piece.text;
        if !piece.quoted && text.starts_with(['<', '>']) {
            let Some((of_size, value)) = limit(&text[1..]) else { return false };
            self.limits.push((piece.excludes, Limit { of_size, above: text.starts_with('>'), value }));
            return true;
        }
        let name = if self.is_filter && !text.contains(['*', '?']) {
            Name::Part(fold(text).into_owned())
        } else {
            // As in other commanders it means everything, also names without a dot
            Name::Glob(if text == "*.*" { "*".into() } else { fold(text).into_owned() })
        };
        self.names.push((piece.excludes, name));
        true
    }

    pub fn is_empty(&self) -> bool {
        self.names.is_empty() && self.limits.is_empty()
    }

    /// One of the names, all of the limits and none of the exclusions. A size or date that is not known fits no limit.
    pub fn matches(&self, name: &str, size: Option<i64>, modified: Option<i64>) -> bool {
        if self.is_empty() { self.is_filter } else { self.names_fit(name) && self.limits_fit(size, modified) }
    }

    /// The size of a folder counts only when it is known.
    pub fn fit(&self, name: &str, item: &Item) -> bool {
        self.matches(name, Some(item.size()).filter(|s| *s >= 0), Some(item.modified))
    }

    /// Whether names alone do not decide.
    pub fn has_limits(&self) -> bool {
        !self.limits.is_empty()
    }

    pub fn limits_fit(&self, size: Option<i64>, modified: Option<i64>) -> bool {
        let is_in = |limit: &Limit| {
            let value = if limit.of_size { size } else { modified.map(|m| self.now - m) };
            value.is_some_and(|v| if limit.above { v > limit.value } else { v < limit.value })
        };
        !self.limits.iter().any(|(excludes, limit)| is_in(limit) == *excludes)
    }

    pub fn names_fit(&self, name: &str) -> bool {
        if self.names.is_empty() {
            return true;
        }
        let name = fold(name);
        let is_named = |rule: &Name| match rule {
            Name::Part(part) => name.contains(part.as_str()),
            Name::Glob(glob) => fits(glob.as_bytes(), name.as_bytes()),
        };
        let mut wanted = self.names.iter().filter(|n| !n.0).peekable();
        (wanted.peek().is_none() || wanted.any(|n| is_named(&n.1))) && !self.names.iter().any(|n| n.0 && is_named(&n.1))
    }
}

struct Piece {
    text: String,
    excludes: bool,
    quoted: bool,
}

/// The text between semicolons. Quotes take the meaning away from ; ! < and >
fn pieces(text: &str) -> Vec<Piece> {
    let mut all = Vec::new();
    let mut piece = Piece { text: String::new(), excludes: false, quoted: false };
    let mut inside = false;
    for c in text.chars().chain([';']) {
        match c {
            '"' => {
                inside = !inside;
                piece.quoted = true;
            }
            ';' if !inside => {
                piece.text.truncate(piece.text.trim_end().len());
                if !piece.text.is_empty() {
                    all.push(std::mem::replace(&mut piece, Piece { text: String::new(), excludes: false, quoted: false }));
                }
                (piece.excludes, piece.quoted) = (false, false);
            }
            '!' if !piece.quoted && !piece.excludes && piece.text.is_empty() => piece.excludes = true,
            c if c.is_whitespace() && piece.text.is_empty() => {}
            c => piece.text.push(c),
        }
    }
    // A quote that is not closed yet
    if inside && !piece.text.is_empty() {
        piece.text.pop();
        all.push(piece);
    }
    all
}

/// "10MB", "1,5 gb" and "300" are sizes, "7d" is an age. True for a size.
fn limit(text: &str) -> Option<(bool, i64)> {
    let text = text.trim();
    let end = text.find(|c: char| !c.is_ascii_digit() && c != '.' && c != ',').unwrap_or(text.len());
    let (number, unit) = text.split_at(end);
    let number = number.replace(',', ".");
    if !number.starts_with(|c: char| c.is_ascii_digit()) || !number.ends_with(|c: char| c.is_ascii_digit()) {
        return None;
    }
    const DAY: i64 = 86400;
    let (of_size, one) = match unit.trim().to_ascii_uppercase().as_str() {
        "" | "B" => (true, 1),
        "K" | "KB" => (true, 1 << 10),
        "M" | "MB" => (true, 1 << 20),
        "G" | "GB" => (true, 1 << 30),
        "T" | "TB" => (true, 1 << 40),
        "H" => (false, 3600),
        "D" => (false, DAY),
        "W" => (false, 7 * DAY),
        "Y" => (false, 365 * DAY),
        _ => return None,
    };
    Some((of_size, (number.parse::<f64>().ok()? * one as f64) as i64))
}

/// Small letters, and one form for letters that a Mac writes in two parts.
fn fold(name: &str) -> Cow<'_, str> {
    match name.is_ascii() {
        true if name.bytes().any(|b| b.is_ascii_uppercase()) => name.to_ascii_lowercase().into(),
        true => name.into(),
        false => folded(&glib::normalize(name, glib::NormalizeMode::DefaultCompose)).into(),
    }
}

/// How many bytes the letter takes that begins here.
fn width(name: &[u8], at: usize) -> usize {
    1 + name[at + 1..].iter().take_while(|b| **b & 0xC0 == 0x80).count()
}

/// Goes back only to the last star, so the time does not explode.
pub(crate) fn fits(glob: &[u8], name: &[u8]) -> bool {
    let (mut g, mut n, mut star) = (0, 0, None);
    while n < name.len() {
        match glob.get(g) {
            Some(b'*') => {
                star = Some((g, n));
                g += 1;
            }
            Some(b'?') => {
                g += 1;
                n += width(name, n);
            }
            Some(b) if *b == name[n] => {
                g += 1;
                n += 1;
            }
            _ => {
                let Some((at, taken)) = star else { return false };
                n = taken + width(name, taken);
                star = Some((at, n));
                g = at + 1;
            }
        }
    }
    glob[g..].iter().all(|b| *b == b'*')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn letters_and_marks() {
        let fits = |pattern: &str, name: &str| Patterns::new(pattern, 0).unwrap().matches(name, None, None);
        assert!(fits("zdj?cie", "ZDJĘCIE") && fits("*ę?ie", "zdjęcie") && !fits("zdj??cie", "zdjęcie"));
        assert!(fits("plaża*", "plaz\u{307}a.jpg"), "a name from a Mac");
        assert!(fits("*a*b*c", "aXbXbXc") && !fits("*a*b", "ba"));
        assert!(!fits("*ż", "ź"), "the same first byte");
        assert!(fits("a!b", "a!b") && fits("! !b; a*", "a!b"));
        assert!(Patterns::filter("\"a;", 0).matches("xa;x", None, None), "a quote that is still open");
        for wrong in [">", "<.5", ">1.2.3", ">5.", ">5x", "< MB"] {
            assert!(Patterns::new(wrong, 0).is_err(), "{wrong}");
        }
        assert!(!fits(&("a*".repeat(200) + "b"), &"a".repeat(30_000)), "in no time");
    }
}
