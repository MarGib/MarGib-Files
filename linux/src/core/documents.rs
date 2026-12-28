//! Reads documents that are shown and not edited: tables of values and RTF.

use gtk::glib;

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

/// The text of an RTF document without its look.
pub fn rtf(bytes: &[u8]) -> Option<String> {
    /// Groups with something else than text
    const HIDDEN: [&str; 14] =
        ["fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer", "headerl", "headerr", "footerl", "footerr", "listtable", "themedata"];
    if !bytes.starts_with(b"{\\rtf") {
        return None;
    }
    let mut out = String::new();
    let mut raw = Vec::new();
    let mut page = "WINDOWS-1252".to_string();
    // For each open group: whether it is hidden, and how many signs stand in for a Unicode one
    let mut groups = vec![(false, 1usize)];
    let mut skip = 0usize;
    let mut at = 0;
    let decode = |raw: &mut Vec<u8>, out: &mut String, page: &str| {
        if !raw.is_empty() {
            match glib::convert(raw, "UTF-8", page) {
                Ok((text, _)) => *out += &String::from_utf8_lossy(&text),
                Err(_) => *out += &String::from_utf8_lossy(raw),
            }
            raw.clear();
        }
    };
    while at < bytes.len() {
        let byte = bytes[at];
        at += 1;
        let (hidden, stand_ins) = *groups.last()?;
        match byte {
            b'{' => groups.push((hidden, stand_ins)),
            b'}' => {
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
                    if HIDDEN.contains(&word) {
                        groups.last_mut()?.0 = true;
                    }
                    match word {
                        "ansicpg" => page = format!("CP{}", number.unwrap_or(1252)),
                        "uc" => groups.last_mut()?.1 = number.unwrap_or(1).max(0) as usize,
                        _ if hidden => {}
                        "u" => {
                            decode(&mut raw, &mut out, &page);
                            // Two halves of one sign come as two words
                            out.push(char::from_u32((number.unwrap_or(0) & 0xffff) as u32).unwrap_or('\u{FFFD}'));
                            skip = stand_ins;
                        }
                        "par" | "line" | "row" | "sect" | "page" => raw.push(b'\n'),
                        "tab" | "cell" => raw.push(b'\t'),
                        "emdash" => raw.extend(b" - "),
                        "endash" => raw.push(b'-'),
                        "lquote" | "rquote" => raw.push(b'\''),
                        "ldblquote" | "rdblquote" => raw.push(b'"'),
                        "bullet" => raw.push(b'*'),
                        _ => {}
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
                        groups.last_mut()?.0 = true;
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
                } else if !hidden {
                    raw.push(sign);
                }
            }
            _ if hidden => {}
            _ if skip > 0 => skip -= 1,
            _ => raw.push(byte),
        }
        if byte != b'\\' && raw.len() > 4096 {
            decode(&mut raw, &mut out, &page);
        }
    }
    decode(&mut raw, &mut out, &page);
    Some(out)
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
    fn rtf_is_only_text() {
        let file = br"{\rtf1\ansi\ansicpg1250\uc1{\fonttbl{\f0 Arial;}}{\*\generator X;}\f0\b Za\'bf\'f3\'b3\'e6\b0  g\u281?\'9cl\u261 a\par Two\tab \{x\}\par}";
        assert_eq!(rtf(file).unwrap(), "Zażółć gęślą\nTwo\t{x}\n");
        assert!(rtf(b"text").is_none());
        assert!(rtf(b"{\\rtf1 cut \\").is_none() && rtf(b"{\\rtf1 cut {").is_some());
    }
}
