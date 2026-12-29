//! Text files: read in the encoding they were written in, and written back in the same one.

use crate::files::replace_whole;
use crate::{Result, fail};
use gtk::glib;
use std::path::Path;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum Encoding {
    #[default]
    Utf8,
    Utf8Mark,
    Utf16Le,
    Utf16Be,
    Windows1250,
    Iso8859_2,
}

pub const ENCODINGS: [Encoding; 6] = [Encoding::Utf8, Encoding::Utf8Mark, Encoding::Utf16Le, Encoding::Utf16Be, Encoding::Windows1250, Encoding::Iso8859_2];

impl Encoding {
    pub fn name(self) -> &'static str {
        match self {
            Encoding::Utf8 => "UTF-8",
            Encoding::Utf8Mark => "UTF-8 BOM",
            Encoding::Utf16Le => "UTF-16 LE",
            Encoding::Utf16Be => "UTF-16 BE",
            Encoding::Windows1250 => "Windows-1250",
            Encoding::Iso8859_2 => "ISO-8859-2",
        }
    }

    fn mark(self) -> &'static [u8] {
        match self {
            Encoding::Utf8Mark => b"\xEF\xBB\xBF",
            Encoding::Utf16Le => b"\xFF\xFE",
            Encoding::Utf16Be => b"\xFE\xFF",
            _ => b"",
        }
    }

    fn charset(self) -> &'static str {
        if self == Encoding::Windows1250 { "WINDOWS-1250" } else { "ISO-8859-2" }
    }

    /// The bytes of a text, or None when a character has no place in this encoding.
    pub fn encode(self, text: &str) -> Option<Vec<u8>> {
        let mut out = self.mark().to_vec();
        match self {
            Encoding::Utf8 | Encoding::Utf8Mark => out.extend_from_slice(text.as_bytes()),
            Encoding::Utf16Le => out.extend(text.encode_utf16().flat_map(u16::to_le_bytes)),
            Encoding::Utf16Be => out.extend(text.encode_utf16().flat_map(u16::to_be_bytes)),
            _ => out.extend_from_slice(&glib::convert(text.as_bytes(), self.charset(), "UTF-8").ok()?.0),
        }
        Some(out)
    }

    /// The first character that this encoding does not have, and its line.
    pub fn first_missing(self, text: &str) -> Option<(char, usize)> {
        let known = |c: char| c.is_ascii() || self.encode(c.encode_utf8(&mut [0; 4])).is_some();
        let mut checked = std::collections::HashSet::new();
        let (at, sign) = text.char_indices().find(|(_, c)| !c.is_ascii() && checked.insert(*c) && !known(*c))?;
        Some((sign, text[..at].matches('\n').count() + 1))
    }

    /// Damaged characters become question marks in a frame.
    pub fn decode(self, bytes: &[u8]) -> String {
        let bytes = bytes.strip_prefix(self.mark()).unwrap_or(bytes);
        let wide = |read: fn([u8; 2]) -> u16| char::decode_utf16(bytes.as_chunks::<2>().0.iter().map(|b| read(*b))).map(|c| c.unwrap_or('\u{FFFD}')).collect();
        match self {
            Encoding::Utf8 | Encoding::Utf8Mark => String::from_utf8_lossy(bytes).into_owned(),
            Encoding::Utf16Le => wide(u16::from_le_bytes),
            Encoding::Utf16Be => wide(u16::from_be_bytes),
            _ => {
                // A few places of the older encodings are empty
                let known = |b: &u8| glib::convert(&[*b], "UTF-8", self.charset()).ok().and_then(|c| String::from_utf8(c.0.to_vec()).ok()).unwrap_or("\u{FFFD}".into());
                match glib::convert(bytes, "UTF-8", self.charset()) {
                    Ok((all, _)) => String::from_utf8_lossy(&all).into_owned(),
                    Err(_) => {
                        let table: Vec<String> = (0..=255).map(|b| known(&b)).collect();
                        bytes.iter().map(|b| table[*b as usize].as_str()).collect()
                    }
                }
            }
        }
    }
}

/// How the lines of a file end. The text in memory always has the simple ends.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum LineEnd {
    #[default]
    Lf,
    CrLf,
}

impl LineEnd {
    pub fn name(self) -> &'static str {
        if self == LineEnd::Lf { "LF" } else { "CRLF" }
    }
}

/// Some servers know the time only to the minute, so the size counts as well
pub type Stamp = (std::time::SystemTime, u64);

#[derive(Clone, Debug, Default)]
pub struct TextFile {
    pub text: String,
    pub encoding: Encoding,
    pub line_end: LineEnd,
    /// Only the beginning was read
    pub is_cut: bool,
    /// The moment of the last change and the size, to notice when another program changes the file
    pub modified: Option<Stamp>,
}

/// Text has no zero bytes, except in UTF-16, which begins with a mark.
pub fn looks_like_text(bytes: &[u8]) -> bool {
    bytes.starts_with(b"\xFF\xFE") || bytes.starts_with(b"\xFE\xFF") || !bytes[..bytes.len().min(1 << 16)].contains(&0)
}

/// The encoding that the bytes show. What is not Unicode was most likely written on an older Windows.
fn guess(bytes: &[u8], is_cut: bool) -> Encoding {
    if let Some(marked) = [Encoding::Utf8Mark, Encoding::Utf16Le, Encoding::Utf16Be].into_iter().find(|e| bytes.starts_with(e.mark())) {
        return marked;
    }
    match std::str::from_utf8(bytes) {
        Ok(_) => Encoding::Utf8,
        // The end of what was read may fall in the middle of a character
        Err(e) if is_cut && e.error_len().is_none() => Encoding::Utf8,
        // ą, ś and ź have other places there; Windows-1250 has signs where ISO-8859-2 has nothing
        Err(_) => {
            let count = |set: &[u8]| bytes.iter().take(1 << 20).filter(|b| set.contains(b)).count();
            if count(&[0xB1, 0xB6, 0xBC, 0xA1, 0xA6, 0xAC]) > count(&[0xB9, 0x9C, 0x9F, 0xA5, 0x8C, 0x8F]) && !bytes.iter().any(|b| (0x80..0xA0).contains(b)) {
                Encoding::Iso8859_2
            } else {
                Encoding::Windows1250
            }
        }
    }
}

/// The text of a whole file, in the encoding that its bytes show.
pub fn decode_any(bytes: Vec<u8>) -> String {
    match guess(&bytes, false) {
        Encoding::Utf8 => String::from_utf8(bytes).unwrap_or_default(),
        encoding => encoding.decode(&bytes),
    }
}

/// Reads at most `limit` bytes. `encoding` is the one chosen by the user.
pub fn read(path: &Path, limit: u64, encoding: Option<Encoding>) -> Result<TextFile> {
    use std::io::Read;
    let file = std::fs::File::open(path)?;
    let info = file.metadata()?;
    let mut bytes = Vec::with_capacity(info.len().min(limit) as usize + 1);
    file.take(limit + 1).read_to_end(&mut bytes)?;
    let is_cut = bytes.len() as u64 > limit;
    bytes.truncate(limit as usize);
    if !looks_like_text(&bytes) {
        return fail("This is not a text file.");
    }
    let encoding = encoding.unwrap_or_else(|| guess(&bytes, is_cut));
    let mut text = encoding.decode(&bytes);
    if is_cut && text.ends_with('\u{FFFD}') {
        text.truncate(text.trim_end_matches('\u{FFFD}').len());
    }
    let line_end = if text.contains("\r\n") { LineEnd::CrLf } else { LineEnd::Lf };
    if text.contains('\r') {
        text = text.replace("\r\n", "\n").replace('\r', "\n");
    }
    if text.contains('\0') {
        text = text.replace('\0', "\u{FFFD}");
    }
    Ok(TextFile { text, encoding, line_end, is_cut, modified: stamp(&info) })
}

/// The bytes of a file with this text.
pub fn bytes(text: &str, encoding: Encoding, line_end: LineEnd) -> Result<Vec<u8>> {
    let ends;
    let text = if line_end == LineEnd::CrLf {
        ends = text.replace('\n', "\r\n");
        &ends
    } else {
        text
    };
    encoding.encode(text).map_or_else(|| fail("Some characters do not exist in this encoding."), Ok)
}

/// Writes next to the file and swaps the two at the end, so a full disk or a power cut leaves the old text.
/// Returns the time of the new file.
pub fn save(path: &Path, text: &str, encoding: Encoding, line_end: LineEnd) -> Result<Option<Stamp>> {
    replace_whole(path, &bytes(text, encoding, line_end)?)?;
    Ok(modified(path))
}

pub fn modified(path: &Path) -> Option<Stamp> {
    stamp(&std::fs::metadata(path).ok()?)
}

fn stamp(info: &std::fs::Metadata) -> Option<Stamp> {
    Some((info.modified().ok()?, info.len()))
}
