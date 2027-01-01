//! Where the reader has stopped in each book, and the bookmarks. A book is known by what is in it, so its place stays when
//! the file gets another name or another folder.

use super::{Book, Place};
use crate::store;
use std::path::Path;

const FILE: &str = "books.ini";
const KEPT: usize = 500;

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Kept {
    pub place: Option<Place>,
    pub marks: Vec<Place>,
}

/// From the names in the book and the size of its file, without telling what they are.
pub fn key(book: &Book, path: &Path) -> String {
    let size = path.metadata().map_or(0, |m| m.len());
    let all = [&book.title, &book.authors, &book.language, &book.publisher, &book.year].map(String::as_str).join("\0");
    openssl::sha::sha256(format!("{all}\0{size}").as_bytes())[..12].iter().map(|b| format!("{b:02X}")).collect()
}

fn write(place: &Place) -> String {
    format!("{}:{}", place.block, place.offset)
}

fn read(text: &str) -> Option<Place> {
    let (block, offset) = text.split_once(':')?;
    Some(Place { block: block.parse().ok()?, offset: offset.parse().ok()? })
}

pub fn get(key: &str) -> Kept {
    let lines = store::read_lines(FILE);
    let Some(line) = lines.iter().find_map(|l| l.strip_prefix(key)?.strip_prefix('=')) else { return Kept::default() };
    let mut parts = line.split(';');
    Kept { place: parts.next().and_then(read), marks: parts.filter_map(read).collect() }
}

/// The book goes to the top of the list. One without a place and marks leaves it.
pub fn set(key: &str, kept: &Kept) {
    let mut lines = store::read_lines(FILE);
    let before = lines.len();
    lines.retain(|l| l.strip_prefix(key).is_none_or(|rest| !rest.starts_with('=')));
    if *kept != Kept::default() {
        let parts = [kept.place.as_ref().map(write).unwrap_or_default()].into_iter().chain(kept.marks.iter().map(write));
        lines.insert(0, format!("{key}={}", parts.collect::<Vec<_>>().join(";")));
        lines.truncate(KEPT);
    } else if lines.len() == before {
        return;
    }
    store::write_lines(FILE, lines);
}

/// Forgets all books.
pub fn clear() {
    store::write_lines(FILE, []);
}
