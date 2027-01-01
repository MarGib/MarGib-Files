//! Books as the reader of archives gives them, and their pages. Nothing here knows about windows.

pub mod draw;
pub mod hyphens;
pub mod pages;
pub mod places;
pub mod text;

/// Where something is in a book: a block, and a byte of its text. Stays the same with every size of letters.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug, Default)]
pub struct Place {
    pub block: u32,
    pub offset: u32,
}

/// The place of the page with the cover, before everything else
pub const COVER: Place = Place { block: 0, offset: 0 };

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum BlockKind {
    Paragraph,
    /// From 1 to 6
    Heading(u8),
    /// Level from 1, and its number: 0 for a bullet, None when it only goes on
    Item(u8, Option<u32>),
    Quote(u8),
    Code,
    /// Columns and rows that it takes
    Cell(u16, u16),
    Caption,
    Picture,
    Rule,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Align {
    /// As the reader likes
    Own,
    Left,
    Middle,
    Right,
}

/// What is said about a block besides its kind
pub mod flags {
    pub const NEW_PAGE: u8 = 1;
    pub const SPACE_BEFORE: u8 = 2;
    pub const ROW_START: u8 = 4;
    pub const HEAD_CELL: u8 = 8;
    pub const TABLE_START: u8 = 16;
    /// A very long block is cut into pieces, and this one is not the first of them
    pub const GOES_ON: u8 = 128;
}

/// Looks of letters, which add up
pub mod styles {
    pub const BOLD: u8 = 1;
    pub const ITALIC: u8 = 2;
    pub const UNDERLINED: u8 = 4;
    pub const STRUCK: u8 = 8;
    pub const RAISED: u8 = 16;
    pub const LOWERED: u8 = 32;
    pub const TYPED: u8 = 64;
    pub const PICTURE: u8 = 128;
}

/// Letters of one look. It ends where the next one starts.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Run {
    pub start: u32,
    pub style: u8,
    /// Of a link, from 1; or of a picture
    pub number: u32,
}

#[derive(Clone, Debug)]
pub struct Block {
    pub kind: BlockKind,
    pub align: Align,
    pub flags: u8,
    /// A picture is one sign, U+FFFC
    pub text: String,
    pub runs: Vec<Run>,
}

impl Block {
    pub fn has(&self, flag: u8) -> bool {
        self.flags & flag != 0
    }
}

/// A line of the contents
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Chapter {
    pub title: String,
    pub level: u8,
    pub place: Place,
}

#[derive(Clone, Debug)]
pub enum Target {
    Place(Place),
    Address(String),
    Nowhere,
}

/// A picture before it is read: width and height
pub type Size = (u32, u32);

#[derive(Default, Debug)]
pub struct Book {
    pub title: String,
    pub authors: String,
    pub language: String,
    pub publisher: String,
    pub year: String,
    /// Sold in a way that only the program of the shop opens
    pub is_locked: bool,
    /// Every page was made for one look, which does not come out here
    pub is_fixed: bool,
    pub cover: Option<Vec<u8>>,
    pub blocks: Vec<Block>,
    pub chapters: Vec<Chapter>,
    /// By their numbers, from 1
    pub links: Vec<Target>,
    pub pictures: std::collections::HashMap<u32, Size>,
}

impl Book {
    /// A book without contents gets them from its headings.
    pub fn complete(&mut self) {
        if self.chapters.is_empty() {
            let headings = self.blocks.iter().zip(0..).filter_map(|(b, n)| match b.kind {
                BlockKind::Heading(level @ 1..=3) => Some(Chapter { title: b.text.replace('\n', " "), level, place: Place { block: n, offset: 0 } }),
                _ => None,
            });
            self.chapters = headings.filter(|c| !c.title.trim().is_empty()).collect();
        }
        self.chapters.sort_by_key(|c| c.place);
    }
}

/// Files that the program reads as books.
pub fn is_book_ending(extension: &str) -> bool {
    matches!(extension, "epub" | "mobi" | "prc" | "azw" | "azw3")
}
