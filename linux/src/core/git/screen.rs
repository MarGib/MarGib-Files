//! What Git prints for a terminal, as text with colors. Only the signs for colors are read. All others are left out, so
//! that the words of a commit can neither pretend to be a part of the window nor change anything in it.

use super::address::cleaned;
use std::collections::VecDeque;

/// So many bytes of an output are kept, the last ones.
pub const MOST: usize = 5 << 20;
/// Longer lines stop here, because no text field shows them without a delay.
const LONGEST: usize = 4000;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct Look {
    /// 0 to 7 as in a terminal: black, red, green, yellow, blue, magenta, cyan, white
    pub color: Option<u8>,
    pub is_bold: bool,
    pub is_dim: bool,
    pub is_reversed: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Piece {
    pub text: String,
    pub look: Look,
}

/// Makes text of the output as it comes, line by line.
#[derive(Default)]
pub struct Reader {
    line: Vec<u8>,
    look: Look,
    pieces: Vec<Piece>,
}

/// The text that waits to be shown. Nothing slow happens in here, because the window takes from it while more is coming.
#[derive(Default)]
pub struct Screen {
    pieces: VecDeque<Piece>,
    size: usize,
    /// Something at the beginning was thrown away since the last [`Screen::take`]
    is_cut: bool,
}

impl Screen {
    pub fn add(&mut self, pieces: Vec<Piece>) {
        self.size += pieces.iter().map(|p| p.text.len()).sum::<usize>();
        self.pieces.extend(pieces);
        while self.size > MOST {
            let Some(old) = self.pieces.pop_front() else { break };
            self.size -= old.text.len();
            self.is_cut = true;
        }
    }

    /// About so many bytes, and whether everything before them was lost.
    pub fn take(&mut self, most: usize) -> (Vec<Piece>, bool) {
        let mut pieces = Vec::new();
        let mut size = 0;
        while size < most
            && let Some(piece) = self.pieces.pop_front()
        {
            size += piece.text.len();
            pieces.push(piece);
        }
        self.size -= size;
        (pieces, std::mem::take(&mut self.is_cut))
    }

    /// So many bytes wait to be taken.
    pub fn size(&self) -> usize {
        self.size
    }
}

impl Reader {
    pub fn add(&mut self, bytes: &[u8]) -> Vec<Piece> {
        for part in bytes.split_inclusive(|b| *b == b'\n') {
            let room = (LONGEST * 8).saturating_sub(self.line.len());
            self.line.extend_from_slice(&part[..part.len().min(room)]);
            if part.ends_with(b"\n") {
                let line = std::mem::take(&mut self.line);
                self.read(&line);
                // An end of a line has no color, and in the piece before it a long output needs far fewer of them
                let look = self.pieces.last().map(|p| p.look).filter(|l| !l.is_reversed).unwrap_or_default();
                self.push("\n", look);
            }
        }
        std::mem::take(&mut self.pieces)
    }

    /// The last line may have no end.
    pub fn finish(mut self) -> Vec<Piece> {
        let line = std::mem::take(&mut self.line);
        self.read(&line);
        self.pieces
    }

    fn push(&mut self, text: &str, look: Look) {
        if text.is_empty() {
            return;
        }
        match self.pieces.last_mut().filter(|p| p.look == look && p.text.len() < 1 << 12) {
            Some(last) => last.text.push_str(text),
            None => self.pieces.push(Piece { text: text.into(), look }),
        }
    }

    fn read(&mut self, line: &[u8]) {
        let text = String::from_utf8_lossy(line);
        let text = text.trim_end_matches(['\n', '\r']);
        // Only what a terminal would show in the end
        let text = text.rsplit_once('\r').map_or(text, |t| t.1);
        let text = cleaned(text);
        let mut letters = text.chars().peekable();
        let mut plain = String::new();
        let mut count = 0;
        while let Some(letter) = letters.next() {
            match letter {
                '\u{1b}' | '\u{9b}' => {
                    let kind = if letter == '\u{9b}' { Some('[') } else { letters.next() };
                    match kind {
                        Some('[') => {
                            let mut numbers = String::new();
                            let end = loop {
                                match letters.next() {
                                    Some(c @ '\u{20}'..='\u{3f}') => numbers.push(c),
                                    end => break end,
                                }
                            };
                            if end == Some('m') {
                                self.push(&std::mem::take(&mut plain), self.look);
                                self.set_look(&numbers);
                            }
                        }
                        // Titles, links and whole programs for a terminal, up to their end
                        Some(']' | 'P' | 'X' | '^' | '_') => {
                            while let Some(c) = letters.next() {
                                if c == '\u{7}' || c == '\u{9c}' || c == '\u{1b}' && letters.next_if_eq(&'\\').is_some() {
                                    break;
                                }
                            }
                        }
                        // One more letter belongs to these
                        Some('\u{20}'..='\u{2f}') => drop(letters.next()),
                        _ => {}
                    }
                }
                '\t' => {
                    plain.push('\t');
                    count += 1;
                }
                // Signs that turn the direction of the text or cannot be seen
                c if c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}') => {}
                c if count < LONGEST => {
                    plain.push(c);
                    count += 1;
                    if count == LONGEST {
                        plain.push('…');
                    }
                }
                _ => {}
            }
        }
        self.push(&plain, self.look);
    }

    fn set_look(&mut self, numbers: &str) {
        let mut numbers = numbers.split([';', ':']).map(|n| if n.is_empty() { 0 } else { n.parse::<u16>().unwrap_or(u16::MAX) });
        while let Some(number) = numbers.next() {
            match number {
                0 => self.look = Look::default(),
                1 => self.look.is_bold = true,
                2 => self.look.is_dim = true,
                7 => self.look.is_reversed = true,
                22 => (self.look.is_bold, self.look.is_dim) = (false, false),
                27 => self.look.is_reversed = false,
                30..=37 => self.look.color = Some((number - 30) as u8),
                90..=97 => self.look.color = Some((number - 90) as u8),
                39 => self.look.color = None,
                38 | 48 => {
                    let color = match numbers.next() {
                        Some(5) => numbers.next().and_then(nearest),
                        Some(2) => {
                            let mut part = || numbers.next().unwrap_or(0).min(255) as u8;
                            of_light(part(), part(), part())
                        }
                        _ => None,
                    };
                    if number == 38 {
                        self.look.color = color;
                    }
                }
                _ => {}
            }
        }
    }
}

/// One of the 256 colors as one of the eight, so that it fits every theme.
fn nearest(number: u16) -> Option<u8> {
    match number {
        0..=15 => Some((number % 8) as u8),
        16..=231 => {
            let n = number - 16;
            let part = |p: u16| (p * 51) as u8;
            of_light(part(n / 36), part(n / 6 % 6), part(n % 6))
        }
        _ => None,
    }
}

fn of_light(red: u8, green: u8, blue: u8) -> Option<u8> {
    let (most, least) = (red.max(green).max(blue), red.min(green).min(blue));
    // Grey is written as any other text
    if most - least < 40 {
        return None;
    }
    let is_there = |part: u8| u8::from(u16::from(part - least) * 2 > u16::from(most - least));
    Some(is_there(red) + 2 * is_there(green) + 4 * is_there(blue))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(parts: &[&[u8]]) -> Vec<(String, Look)> {
        let (mut reader, mut screen) = (Reader::default(), Screen::default());
        parts.iter().for_each(|p| screen.add(reader.add(p)));
        screen.add(reader.finish());
        screen.take(usize::MAX).0.into_iter().map(|p| (p.text, p.look)).collect()
    }

    fn text(line: &str) -> String {
        read(&[line.as_bytes()]).into_iter().map(|p| p.0).collect()
    }

    #[test]
    fn colors_are_read() {
        let yellow = Look { color: Some(3), ..Look::default() };
        let bold = Look { color: Some(2), is_bold: true, ..Look::default() };
        assert_eq!(read(&[b"\x1b[33mab", b"c\x1b[m d\x1b[1;32me\x1b[0m\n"]), [("abc".into(), yellow), (" d".into(), Look::default()), ("e\n".into(), bold)]);
        assert_eq!(
            read(&[b"\x1b[38;5;196mx\x1b[38;2;10;200;10my\x1b[48;5;1mz"]),
            [("x".into(), Look { color: Some(1), ..Look::default() }), ("yz".into(), Look { color: Some(2), ..Look::default() })]
        );
    }

    #[test]
    fn other_signs_do_nothing() {
        assert_eq!(text("a\x1b]0;title\x07b\x1b]8;;http://x\x1b\\c\x1b[2Jd\x1b[10;10He\x1bcf\x1b(Bg\u{8}\u{9b}31mh\u{202e}i"), "abcdefghi");
        assert_eq!(text("a\x1bP1;2|evil\x1b\\b\x1b]0;never ends"), "ab");
        assert_eq!(text("10%\r50%\rdone\r\nnext"), "done\nnext");
        assert_eq!(text("To https://user:secret@example.com/x.git"), "To https://example.com/x.git");
        assert_eq!(text("ż\tó"), "ż\tó");
        assert!(text(&"x".repeat(100_000)).chars().count() == LONGEST + 1);
    }

    #[test]
    fn only_the_end_is_kept() {
        let (mut reader, mut screen) = (Reader::default(), Screen::default());
        for n in 0..200_000 {
            screen.add(reader.add(format!("line {n} with some more words in it\n").as_bytes()));
        }
        assert!(screen.size <= MOST);
        let (pieces, is_cut) = screen.take(usize::MAX);
        assert!(is_cut && screen.size == 0 && screen.pieces.is_empty());
        assert!(pieces.last().unwrap().text.ends_with("line 199999 with some more words in it\n"));
    }
}
