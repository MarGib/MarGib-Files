//! Reads books: EPUB, MOBI and AZW3. The same small program does it as for archives; what it sends is described in
//! shared/archives/README.md, "Reading a book".

use super::reader::Reader;
use crate::book::{Align, Block, BlockKind, Book, Chapter, Place, Run, Target, flags, styles};
use crate::text::t;
use crate::{Cancel, Error, Result};
use std::collections::HashMap;
use std::path::Path;

const NONE: u32 = u32::MAX;
/// Pages that hold a part of a block lay out all of it, so a block of a megabyte becomes several
const LONGEST: usize = 24_000;

fn damaged() -> Error {
    Error::Text(t("This book is damaged and cannot be read.").into())
}

/// The numbers and words of a frame, one after another.
struct Fields<'a>(&'a [u8]);

impl<'a> Fields<'a> {
    fn take(&mut self, count: usize) -> Result<&'a [u8]> {
        let (own, rest) = self.0.split_at_checked(count).ok_or_else(damaged)?;
        self.0 = rest;
        Ok(own)
    }

    fn byte(&mut self) -> Result<u8> {
        Ok(self.take(1)?[0])
    }

    fn number(&mut self) -> Result<u32> {
        self.take(4)?.try_into().map(u32::from_le_bytes).map_err(|_| damaged())
    }

    /// Until a zero
    fn words(&mut self) -> String {
        let end = self.0.iter().position(|b| *b == 0).unwrap_or(self.0.len());
        let own = String::from_utf8_lossy(&self.0[..end]).trim().to_string();
        self.0 = self.0.get(end + 1..).unwrap_or_default();
        own
    }
}

fn start(command: &str, path: &Path, numbers: Option<&[u32]>, cancel: &Cancel) -> Result<Reader> {
    Reader::start(command, &[path.to_path_buf()], None, numbers, cancel)
}

/// Name, authors and cover. Few milliseconds also for a large book.
pub fn cover(path: &Path, cancel: &Cancel) -> Result<Book> {
    read("cover", path, cancel)
}

/// The whole book but its pictures.
pub fn read_book(path: &Path, cancel: &Cancel) -> Result<Book> {
    read("book", path, cancel)
}

fn read(command: &str, path: &Path, cancel: &Cancel) -> Result<Book> {
    let mut reader = start(command, path, None, cancel)?;
    let mut book = Book::default();
    let mut cover = Vec::new();
    // Blocks that were cut shift the numbers of all that come after them
    let mut firsts: Vec<u32> = Vec::new();
    loop {
        let (kind, body) = match reader.frame() {
            Ok(frame) => frame,
            Err(e @ Error::Cancelled) => return Err(e),
            Err(_) => return Err(damaged()),
        };
        let mut body = Fields(body);
        let place = |block: u32| firsts.get(block as usize).map(|n| Place { block: *n, offset: 0 });
        match kind {
            b'I' => {
                body.byte()?;
                let about = body.byte()?;
                (book.is_locked, book.is_fixed) = (about & 1 != 0, about & 2 != 0);
                body.number()?;
                book.title = body.words();
                book.authors = body.words();
                book.language = body.words();
                book.publisher = body.words();
                book.year = body.words();
            }
            b'M' => {
                let (number, width, height) = (body.number()?, body.number()?, body.number()?);
                book.pictures.insert(number, (width, height));
            }
            b'D' => cover.extend_from_slice(body.0),
            b'Z' => {
                body.number()?;
                book.cover = Some(std::mem::take(&mut cover)).filter(|c| !c.is_empty() && body.0.first() == Some(&0));
            }
            b'B' => {
                firsts.push(book.blocks.len() as u32);
                add_block(&mut book.blocks, body)?;
            }
            b'H' => {
                let (block, level) = (body.number()?, body.byte()?);
                if let Some(place) = place(block) {
                    book.chapters.push(Chapter { title: body.words(), level: level.max(1), place });
                }
            }
            b'L' => {
                let (number, block, _) = (body.number()? as usize, body.number()?, body.byte()?);
                let address = body.words();
                if number == book.links.len() + 1 {
                    book.links.push(match place(block).filter(|_| block != NONE) {
                        Some(place) => Target::Place(place),
                        None if address.is_empty() => Target::Nowhere,
                        None => Target::Address(address),
                    });
                }
            }
            b'Q' => break,
            b'X' => match body.byte()? {
                3 => {
                    book.is_locked = true;
                    break;
                }
                1 | 5 => return Err(Error::Text(t("There is no preview for this kind of file.").into())),
                _ => return Err(damaged()),
            },
            _ => {}
        }
    }
    book.complete();
    Ok(book)
}

fn add_block(blocks: &mut Vec<Block>, mut body: Fields) -> Result<()> {
    body.number()?;
    let value = body.number()?;
    let (kind, level, align, about) = (body.byte()?, body.byte()?, body.byte()?, body.byte()?);
    let kind = match kind {
        1 => BlockKind::Heading(level.clamp(1, 6)),
        2 => BlockKind::Item(level.max(1), Some(value).filter(|v| *v != NONE)),
        3 => BlockKind::Quote(level.max(1)),
        4 => BlockKind::Code,
        5 => BlockKind::Cell((value as u16).max(1), ((value >> 16) as u16).max(1)),
        6 => BlockKind::Caption,
        7 => BlockKind::Picture,
        8 => BlockKind::Rule,
        _ => BlockKind::Paragraph,
    };
    let align = match align {
        1 => Align::Left,
        2 => Align::Middle,
        3 => Align::Right,
        _ => Align::Own,
    };
    let mut block = Block { kind, align, flags: about & !flags::GOES_ON, text: String::new(), runs: Vec::new() };
    while !body.0.is_empty() {
        let (style, link, size) = (body.byte()?, body.number()?, body.number()? as usize);
        let words = body.take(size)?;
        let start = block.text.len() as u32;
        if style & styles::PICTURE != 0 {
            let number = Fields(words).number()?;
            block.runs.push(Run { start, style: styles::PICTURE, number });
            block.text.push('\u{fffc}');
        } else {
            block.runs.push(Run { start, style, number: link });
            block.text.push_str(&String::from_utf8_lossy(words));
        }
    }
    while block.text.len() > LONGEST && !matches!(block.kind, BlockKind::Cell(..)) {
        let rest = cut(&mut block);
        blocks.push(std::mem::replace(&mut block, rest));
    }
    block.text.shrink_to_fit();
    blocks.push(block);
    Ok(())
}

/// Cuts a block after a space and returns what follows.
fn cut(block: &mut Block) -> Block {
    let most = block.text.floor_char_boundary(LONGEST);
    let sign = if block.kind == BlockKind::Code { '\n' } else { ' ' };
    let at = block.text[..most].rfind(sign).map_or(most, |n| n + 1);
    let text = block.text.split_off(at);
    let next = block.runs.partition_point(|r| r.start as usize <= at);
    let mut runs: Vec<Run> = block.runs.split_off(next).into_iter().map(|r| Run { start: r.start - at as u32, ..r }).collect();
    if let Some(last) = block.runs.last() {
        runs.insert(0, Run { start: 0, ..*last });
    }
    Block { text, runs, flags: flags::GOES_ON, kind: if let BlockKind::Item(level, _) = block.kind { BlockKind::Item(level, None) } else { block.kind }, ..*block }
}

/// The content of some pictures, by their numbers.
pub fn pictures(path: &Path, numbers: &[u32], cancel: &Cancel) -> Result<HashMap<u32, Vec<u8>>> {
    let mut reader = start("book", path, Some(numbers), cancel)?;
    let (mut found, mut picture) = (HashMap::new(), Vec::new());
    loop {
        let (kind, body) = reader.frame()?;
        let mut body = Fields(body);
        match kind {
            b'D' => picture.extend_from_slice(body.0),
            b'Z' => {
                let (number, code) = (body.number()?, body.byte()?);
                let whole = std::mem::take(&mut picture);
                if code == 0 {
                    found.insert(number, whole);
                }
            }
            b'Q' | b'X' => return Ok(found),
            _ => {}
        }
    }
}
