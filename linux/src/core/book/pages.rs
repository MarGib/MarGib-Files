//! Puts a book on pages. A page always has the same size, so the numbers of pages do not depend on the window; only another
//! size or kind of letters makes them anew.
//!
//! Pango breaks each block into lines. That is nearly all of the work and every block is on its own, so several threads share it.
//! Then the lines are put on pages one after another.

use super::hyphens::Hyphens;
use super::{Align, Block, BlockKind, Book, COVER, Place, Run, flags, styles};
use gtk::pango::prelude::*;
use gtk::{cairo, pango};
use std::collections::HashMap;
use std::ops::Range;
use std::sync::atomic::{AtomicUsize, Ordering};

pub const WIDTH: f64 = 520.0;
pub const HEIGHT: f64 = 780.0;
const SIDE: f64 = 57.0;
pub(super) const TOP: f64 = 66.0;
const TEXT_WIDTH: f64 = WIDTH - 2.0 * SIDE;
const TEXT_HEIGHT: f64 = HEIGHT - TOP - 66.0;
const CELL_GAP: f64 = 6.0;
const SCALE: f64 = pango::SCALE as f64;
/// Divides a word, and a hyphen appears only when the line ends there
const SOFT_HYPHEN: &str = "\u{ad}";
/// Keeps a short word with the next one
const JOINER: &str = "\u{2060}";

/// What the reader has chosen about letters.
#[derive(Clone, Debug, PartialEq)]
pub struct Look {
    pub size: f64,
    /// Families, the best one first
    pub font: String,
    pub is_justified: bool,
}

/// Something on a page. Places and sizes are in its units.
#[derive(Clone, Debug)]
pub enum Piece {
    /// Lines of a block
    Lines {
        block: u32,
        lines: Range<u32>,
        x: f64,
        y: f64,
        width: f64,
    },
    /// Behind typed text
    Back {
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    },
    Rule {
        x: f64,
        y: f64,
        width: f64,
    },
    Picture {
        block: u32,
        number: u32,
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    },
    /// The sign or the number of an item; it ends at `x`
    Sign {
        block: u32,
        x: f64,
        y: f64,
    },
}

#[derive(Clone, Debug, Default)]
pub struct Page {
    pub place: Place,
    pub pieces: Vec<Piece>,
}

/// How a kind of block looks.
pub(super) struct Form {
    pub size: f64,
    /// From line to line
    pub step: f64,
    left: f64,
    right: f64,
    indent: f64,
    before: f64,
    after: f64,
    weight: pango::Weight,
    is_typed: bool,
    align: pango::Alignment,
    pub is_justified: bool,
    has_hyphens: bool,
}

impl Form {
    pub fn new(look: &Look, block: &Block, before: Option<&Block>) -> Form {
        let size = look.size;
        let step = (size * 1.55).round();
        let mut form = Form {
            size,
            step,
            left: 0.0,
            right: 0.0,
            indent: 0.0,
            before: if block.has(flags::SPACE_BEFORE) { step * 0.8 } else { 0.0 },
            after: 0.0,
            weight: pango::Weight::Normal,
            is_typed: false,
            align: match block.align {
                Align::Own | Align::Left => pango::Alignment::Left,
                Align::Middle => pango::Alignment::Center,
                Align::Right => pango::Alignment::Right,
            },
            is_justified: look.is_justified && block.align == Align::Own,
            has_hyphens: look.is_justified && matches!(block.align, Align::Own | Align::Left),
        };
        let same = |other: fn(&BlockKind) -> bool| before.is_some_and(|b| other(&b.kind));
        match block.kind {
            BlockKind::Paragraph => {
                let follows = same(|k| matches!(k, BlockKind::Paragraph));
                if block.align == Align::Own && follows && !block.has(flags::SPACE_BEFORE) {
                    form.indent = size * 1.3;
                }
            }
            BlockKind::Heading(level) => {
                let by = [1.45, 1.25, 1.12][usize::from(level - 1).min(2)];
                form.size = size * by;
                form.step = (form.size * 1.28).round();
                form.weight = pango::Weight::Semibold;
                form.before = step * if level == 1 { 1.5 } else { 1.0 };
                form.after = step * if level == 1 { 1.1 } else { 0.5 };
                (form.is_justified, form.has_hyphens) = (false, false);
                // A title in several lines is one title
                if same(|k| matches!(k, BlockKind::Heading(_))) {
                    form.before = step * 0.2;
                }
            }
            BlockKind::Item(level, _) => {
                form.left = size * 1.5 * f64::from(level.min(6));
                form.before += step * 0.12;
                if !same(|k| matches!(k, BlockKind::Item(..))) {
                    form.before += step * 0.25;
                }
            }
            BlockKind::Quote(level) => {
                form.left = size * 1.5 * f64::from(level.min(4));
                form.right = size * 1.5;
                if !same(|k| matches!(k, BlockKind::Quote(_))) {
                    form.before = form.before.max(step * 0.5);
                }
            }
            BlockKind::Code => {
                form.size = size * 0.78;
                form.step = (size * 1.22).round();
                form.is_typed = true;
                form.before = step * 0.4;
                form.after = step * 0.4;
                (form.is_justified, form.has_hyphens) = (false, false);
            }
            BlockKind::Cell(..) => {
                form.size = size * 0.84;
                form.step = (size * 1.25).round();
                form.is_justified = false;
                form.has_hyphens = true;
                if block.has(flags::HEAD_CELL) {
                    form.weight = pango::Weight::Semibold;
                }
            }
            BlockKind::Caption => {
                form.size = size * 0.84;
                form.step = (size * 1.25).round();
                form.align = pango::Alignment::Center;
                form.before = step * 0.25;
                form.after = step * 0.6;
                (form.is_justified, form.has_hyphens) = (false, false);
            }
            BlockKind::Picture => (form.before, form.after) = (step * 0.4, step * 0.4),
            BlockKind::Rule => {}
        }
        if let Some(BlockKind::Code | BlockKind::Quote(_) | BlockKind::Item(..) | BlockKind::Cell(..)) = before.map(|b| b.kind)
            && matches!(block.kind, BlockKind::Paragraph)
        {
            form.before = form.before.max(step * 0.5);
        }
        if block.has(flags::GOES_ON) {
            (form.before, form.indent) = (0.0, 0.0);
        }
        form
    }

    fn width(&self) -> f64 {
        TEXT_WIDTH - self.left - self.right
    }
}

/// Signs that were put into the text of a block for its lines: where, and how many bytes.
#[derive(Default)]
pub(super) struct Added(Vec<(u32, u32)>);

impl Added {
    /// From a place in the block to one in the layout
    pub fn inside(&self, at: u32) -> u32 {
        at + self.0.iter().take_while(|a| a.0 <= at).map(|a| a.1).sum::<u32>()
    }

    /// Back again, for places that only grow
    pub fn back(&self) -> impl FnMut(u32) -> Option<u32> + '_ {
        let (mut next, mut before) = (0, 0);
        move |at| {
            while let Some((own, size)) = self.0.get(next).filter(|a| a.0 + before < at) {
                // In the middle of such a sign
                if own + before + size > at {
                    return None;
                }
                (next, before) = (next + 1, before + size);
            }
            // The sign itself
            if self.0.get(next).is_some_and(|a| a.0 + before == at) { None } else { Some(at - before) }
        }
    }
}

/// Everything that lays out text. Each thread has its own.
pub struct Press {
    pub(super) context: pango::Context,
    hyphens: Option<Hyphens>,
    joins_short_words: bool,
    cuts: Vec<u32>,
}

impl Press {
    pub fn new(language: &str) -> Press {
        let context = pangocairo::FontMap::new().create_context();
        // The same lines at every zoom: nothing is rounded to points of the screen
        context.set_round_glyph_positions(false);
        if let Ok(mut options) = cairo::FontOptions::new() {
            options.set_hint_metrics(cairo::HintMetrics::Off);
            options.set_hint_style(cairo::HintStyle::Slight);
            options.set_antialias(cairo::Antialias::Gray);
            pangocairo::functions::context_set_font_options(&context, Some(&options));
        }
        if !language.is_empty() {
            context.set_language(Some(&pango::Language::from_string(language)));
        }
        let joins_short_words = ["pl", "cs", "sk"].iter().any(|own| language.to_ascii_lowercase().starts_with(own));
        Press { context, hyphens: Hyphens::of(language), joins_short_words, cuts: Vec::new() }
    }

    pub(super) fn font(look: &Look, form: &Form) -> pango::FontDescription {
        let mut font = pango::FontDescription::new();
        font.set_family(if form.is_typed { "Ubuntu Mono, Ubuntu Sans Mono, DejaVu Sans Mono, monospace" } else { &look.font });
        font.set_absolute_size(form.size * SCALE);
        font.set_weight(form.weight);
        font
    }

    /// The signs that help to end lines well.
    fn add(&mut self, form: &Form, text: &str) -> Added {
        let mut added = Vec::new();
        if form.has_hyphens
            && let Some(hyphens) = &mut self.hyphens
            && !text.contains(SOFT_HYPHEN)
        {
            self.cuts.clear();
            hyphens.find(text, &mut self.cuts);
            added.extend(self.cuts.iter().map(|at| (*at, SOFT_HYPHEN.len() as u32)));
        }
        if self.joins_short_words && !form.is_typed {
            let count = added.len();
            let bytes = text.as_bytes();
            let is_start = |at: usize| at == 0 || matches!(bytes[at - 1], b' ' | b'\n' | b'(');
            let short = bytes
                .windows(2)
                .enumerate()
                .filter(|(at, w)| matches!(w[0], b'a' | b'i' | b'o' | b'u' | b'w' | b'z' | b'A' | b'I' | b'O' | b'U' | b'W' | b'Z') && w[1] == b' ' && is_start(*at));
            added.extend(short.map(|(at, _)| (at as u32 + 2, JOINER.len() as u32)));
            if added.len() > count && count > 0 {
                added.sort_unstable();
            }
        }
        Added(added)
    }

    /// The lines of a block. The colour of links does not change them.
    pub(super) fn lay(
        &mut self,
        look: &Look,
        block: &Block,
        form: &Form,
        width: Option<f64>,
        pictures: &HashMap<u32, super::Size>,
        links: Option<(u16, u16, u16)>,
    ) -> (pango::Layout, Added) {
        let added = self.add(form, &block.text);
        let layout = pango::Layout::new(&self.context);
        layout.set_font_description(Some(&Self::font(look, form)));
        if added.0.is_empty() {
            layout.set_text(&block.text);
        } else {
            let mut text = String::with_capacity(block.text.len() + added.0.len() * 3);
            let mut from = 0;
            for (at, size) in &added.0 {
                text.push_str(&block.text[from..*at as usize]);
                text.push_str(if *size == SOFT_HYPHEN.len() as u32 { SOFT_HYPHEN } else { JOINER });
                from = *at as usize;
            }
            text.push_str(&block.text[from..]);
            layout.set_text(&text);
        }
        if let Some(width) = width {
            layout.set_width((width * SCALE) as i32);
            layout.set_wrap(pango::WrapMode::WordChar);
            layout.set_alignment(form.align);
            layout.set_justify(form.is_justified);
            layout.set_indent((form.indent * SCALE) as i32);
        }
        if block.runs.iter().any(|r| r.style != 0 || r.number != 0) {
            layout.set_attributes(Some(&attributes(block, form, &added, pictures, links)));
        }
        (layout, added)
    }
}

/// The size on a page of a picture that stands among letters.
pub(super) fn small(size: super::Size) -> (f64, f64) {
    let (wide, high) = (f64::from(size.0.max(1)), f64::from(size.1.max(1)));
    let by = (TEXT_WIDTH / wide).min(TEXT_HEIGHT / 3.0 / high).min(1.0);
    (wide * by, high * by)
}

fn attributes(block: &Block, form: &Form, added: &Added, pictures: &HashMap<u32, super::Size>, links: Option<(u16, u16, u16)>) -> pango::AttrList {
    let list = pango::AttrList::new();
    let ends = block.runs.iter().skip(1).map(|r| r.start).chain([block.text.len() as u32]);
    for (run, end) in block.runs.iter().zip(ends) {
        let (from, to) = (added.inside(run.start), added.inside(end));
        let insert = |mut own: pango::Attribute| {
            own.set_start_index(from);
            own.set_end_index(to);
            list.insert(own);
        };
        let has = |style: u8| run.style & style != 0;
        if has(styles::PICTURE) {
            let (wide, high) = small(pictures.get(&run.number).copied().unwrap_or((16, 16)));
            let place = pango::Rectangle::new(0, (-high * SCALE) as i32, (wide * SCALE) as i32, (high * SCALE) as i32);
            insert(pango::AttrShape::new(&place, &place).into());
            continue;
        }
        if has(styles::BOLD) {
            insert(pango::AttrInt::new_weight(pango::Weight::Bold).into());
        }
        if has(styles::ITALIC) {
            insert(pango::AttrInt::new_style(pango::Style::Italic).into());
        }
        if has(styles::UNDERLINED) {
            insert(pango::AttrInt::new_underline(pango::Underline::Single).into());
        }
        if has(styles::STRUCK) {
            insert(pango::AttrInt::new_strikethrough(true).into());
        }
        if has(styles::RAISED | styles::LOWERED) {
            let by = if has(styles::RAISED) { 0.34 } else { -0.14 };
            insert(pango::AttrFloat::new_scale(0.7).into());
            insert(pango::AttrInt::new_rise((form.size * by * SCALE) as i32).into());
        }
        if has(styles::TYPED) && !form.is_typed {
            insert(pango::AttrString::new_family("Ubuntu Mono, Ubuntu Sans Mono, DejaVu Sans Mono, monospace").into());
            insert(pango::AttrFloat::new_scale(0.92).into());
        }
        if let (Some((red, green, blue)), true) = (links, run.number > 0) {
            insert(pango::AttrColor::new_foreground(red, green, blue).into());
        }
    }
    list
}

/// A line of a block: where its text starts, and its height
#[derive(Clone, Copy)]
struct Line {
    start: u32,
    height: f32,
}

/// The lines of one block, or of a cell and its widest line.
#[derive(Default, Clone)]
struct Laid {
    lines: Vec<Line>,
    natural: f32,
}

fn lines_of(layout: &pango::Layout, added: &Added, step: f64) -> Vec<Line> {
    let mut back = added.back();
    let mut lines = Vec::with_capacity(layout.line_count() as usize);
    let mut all = layout.iter();
    loop {
        if let Some(line) = all.line_readonly() {
            let own = f64::from(line.height()) / SCALE;
            // Letters of another font are often a little higher; only a picture makes room for itself
            let height = if own > step * 1.3 { own } else { step };
            let start = line.start_index() as u32;
            lines.push(Line { start: back(start).or_else(|| back(start + 2)).or_else(|| back(start + 3)).unwrap_or(0), height: height as f32 });
        }
        if !all.next_line() {
            return lines;
        }
    }
}

/// A book on pages.
pub struct Pages {
    pub look: Look,
    /// Where these pages begin when they are only a part of the book
    pub part: Option<usize>,
    pub pages: Vec<Page>,
}

impl Pages {
    /// None when `is_stopped` says so.
    pub fn new(book: &Book, look: Look, is_stopped: &(dyn Fn() -> bool + Sync)) -> Option<Pages> {
        Pages::part(book, look, 0..book.blocks.len(), is_stopped)
    }

    /// The blocks around a place, which can be laid out at once: from the page break before it, as the pages look the same
    /// then. None when this would be most of the book.
    pub fn around(book: &Book, place: Place) -> Option<Range<usize>> {
        const ENOUGH: usize = 15_000;
        const WORTH: usize = 150_000;
        let at = (place.block as usize).min(book.blocks.len());
        let from = book.blocks[..at].iter().rposition(|b| b.has(flags::NEW_PAGE)).unwrap_or(0);
        let from = if book.blocks.get(at).is_some_and(|b| b.has(flags::NEW_PAGE)) { at } else { from };
        let letters = |blocks: &[Block]| blocks.iter().map(|b| b.text.len()).sum::<usize>();
        let mut seen = 0;
        let end = at + book.blocks[at..].iter().take_while(|b| (seen < ENOUGH, seen += b.text.len()).0).count();
        (letters(&book.blocks[from..end]) < WORTH / 3 && letters(&book.blocks) > WORTH).then_some(from..end)
    }

    /// The cover and the pages of some blocks. Without the other ones their numbers are not right.
    pub fn part(book: &Book, look: Look, blocks: Range<usize>, is_stopped: &(dyn Fn() -> bool + Sync)) -> Option<Pages> {
        let laid = lay_all(book, &look, blocks.clone(), is_stopped)?;
        let mut maker = Maker { book, look: &look, laid: &laid, first: blocks.start, pages: vec![Page { place: COVER, pieces: Vec::new() }], y: f64::INFINITY };
        let part = (blocks.len() < book.blocks.len()).then_some(blocks.start);
        maker.run(blocks);
        let pages = maker.pages;
        Some(Pages { look, part, pages })
    }

    /// The page on which a place is, from 0.
    pub fn page_of(pages: &[Place], place: Place) -> usize {
        // The cover and the first page of the text have the same place, and the text is meant
        pages.iter().rposition(|p| *p <= place).unwrap_or(0)
    }
}

/// Breaks all blocks into lines, in several threads.
fn lay_all(book: &Book, look: &Look, blocks: Range<usize>, is_stopped: &(dyn Fn() -> bool + Sync)) -> Option<Vec<Laid>> {
    const PART: usize = 64;
    let end = blocks.end;
    let next = AtomicUsize::new(blocks.start);
    let work = || {
        let mut press = Press::new(&book.language);
        let mut done = Vec::new();
        loop {
            let from = next.fetch_add(PART, Ordering::Relaxed);
            if from >= end || is_stopped() {
                return done;
            }
            let part = (from..(from + PART).min(end)).map(|n| lay_one(&mut press, book, look, n)).collect::<Vec<_>>();
            done.push((from, part));
        }
    };
    let letters: usize = book.blocks[blocks.clone()].iter().map(|b| b.text.len()).sum();
    // A thread has to read the fonts first, which a short book does not pay back
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get()).min(4).min(1 + letters / 60_000);
    let mut parts: Vec<(usize, Vec<Laid>)> = std::thread::scope(|scope| {
        let others: Vec<_> = (1..threads).map(|_| scope.spawn(work)).collect();
        let mut parts = work();
        others.into_iter().for_each(|o| parts.extend(o.join().unwrap_or_default()));
        parts
    });
    if is_stopped() {
        return None;
    }
    parts.sort_unstable_by_key(|p| p.0);
    let laid: Vec<Laid> = parts.into_iter().flat_map(|p| p.1).collect();
    (laid.len() == blocks.len()).then_some(laid)
}

fn lay_one(press: &mut Press, book: &Book, look: &Look, n: usize) -> Laid {
    let block = &book.blocks[n];
    let form = Form::new(look, block, n.checked_sub(1).map(|b| &book.blocks[b]));
    match block.kind {
        BlockKind::Picture | BlockKind::Rule => Laid::default(),
        // The width of a column is known only when all its cells are
        BlockKind::Cell(..) => {
            let (layout, _) = press.lay(look, block, &form, None, &book.pictures, None);
            Laid { lines: Vec::new(), natural: (f64::from(layout.size().0) / SCALE) as f32 + 1.0 }
        }
        _ => {
            let (layout, added) = press.lay(look, block, &form, Some(form.width()), &book.pictures, None);
            Laid { lines: lines_of(&layout, &added, form.step), natural: 0.0 }
        }
    }
}

struct Maker<'a> {
    book: &'a Book,
    look: &'a Look,
    /// From the first block on
    laid: &'a [Laid],
    first: usize,
    pages: Vec<Page>,
    /// Below what is on the page already
    y: f64,
}

impl Maker<'_> {
    fn run(&mut self, part: Range<usize>) {
        let blocks = &self.book.blocks[..part.end];
        let mut press = None;
        let mut n = part.start;
        while n < blocks.len() {
            let block = &blocks[n];
            let form = Form::new(self.look, block, n.checked_sub(1).map(|b| &blocks[b]));
            if block.has(flags::NEW_PAGE) && self.y > 0.0 {
                self.y = f64::INFINITY;
            }
            match block.kind {
                BlockKind::Cell(..) => {
                    let is_end = |b: &Block| !matches!(b.kind, BlockKind::Cell(..)) || b.has(flags::TABLE_START);
                    let end = blocks[n + 1..].iter().position(is_end).map_or(blocks.len(), |count| n + 1 + count);
                    self.table(press.get_or_insert_with(|| Press::new(&self.book.language)), n..end);
                    n = end;
                    continue;
                }
                BlockKind::Picture => self.picture(n, &form),
                BlockKind::Rule => {
                    self.room(form.step * 1.6, n, 0);
                    let y = TOP + self.y + form.step * 0.8;
                    self.put(Piece::Rule { x: WIDTH / 2.0 - 40.0, y, width: 80.0 });
                    self.y += form.step * 1.6;
                }
                _ => self.text(n, &form),
            }
            n += 1;
        }
    }

    fn put(&mut self, piece: Piece) {
        if let Some(page) = self.pages.last_mut() {
            page.pieces.push(piece);
        }
    }

    fn new_page(&mut self, block: usize, offset: u32) {
        self.pages.push(Page { place: Place { block: block as u32, offset }, pieces: Vec::new() });
        self.y = 0.0;
    }

    /// A new page when this one has no such room.
    fn room(&mut self, height: f64, block: usize, offset: u32) {
        if self.y > 0.0 && self.y + height > TEXT_HEIGHT {
            self.new_page(block, offset);
        }
    }

    /// The height that the beginning of a block needs: two of its lines, or all of a short one.
    /// The block after this one, unless it is not laid out.
    fn after(&self, n: usize) -> Option<&Block> {
        self.book.blocks[..self.first + self.laid.len()].get(n + 1)
    }

    fn beginning(&self, n: usize) -> f64 {
        let Some(block) = self.book.blocks[..self.first + self.laid.len()].get(n) else { return 0.0 };
        if block.has(flags::NEW_PAGE) {
            return 0.0;
        }
        let form = Form::new(self.look, block, n.checked_sub(1).map(|b| &self.book.blocks[b]));
        let lines = &self.laid[n - self.first].lines;
        let count = if lines.len() == 3 { 3 } else { 2 };
        let own: f64 = lines.iter().take(count).map(|l| f64::from(l.height)).sum();
        form.before
            + match block.kind {
                BlockKind::Heading(_) => own + form.after + form.step,
                BlockKind::Picture => self.picture_size(n).map_or(0.0, |s| s.1.min(TEXT_HEIGHT * 0.5)),
                BlockKind::Cell(..) => form.step * 2.0,
                _ => own,
            }
    }

    fn text(&mut self, n: usize, form: &Form) {
        let lines = &self.laid[n - self.first].lines;
        let heights = |range: Range<usize>| lines[range].iter().map(|l| f64::from(l.height)).sum::<f64>();
        let is_heading = matches!(self.book.blocks[n].kind, BlockKind::Heading(_));
        let is_code = self.book.blocks[n].kind == BlockKind::Code;
        if is_heading {
            // It does not stay at the bottom of a page without its text, and its lines stay together
            let whole = form.before + heights(0..lines.len()) + form.after + self.beginning(n + 1);
            self.room(whole.min(TEXT_HEIGHT), n, 0);
        }
        let mut from = 0;
        let mut before = form.before;
        while from < lines.len() {
            let start = lines[from].start;
            if self.y.is_infinite() {
                self.new_page(n, start);
            }
            if self.y == 0.0 {
                // A chapter begins a little lower, everything else at the top
                before = if is_heading && (self.book.blocks[n].has(flags::NEW_PAGE) || self.book.blocks[n].kind == BlockKind::Heading(1)) { HEIGHT * 0.06 } else { 0.0 };
            }
            let (mut count, mut height) = (0, before);
            while let Some(line) = lines.get(from + count)
                && self.y + height + f64::from(line.height) <= TEXT_HEIGHT + 0.01
            {
                height += f64::from(line.height);
                count += 1;
            }
            let rest = lines.len() - from - count;
            // No line of a paragraph stands alone, neither at the bottom of a page nor at the top of the next one
            if rest == 1 && count > 1 && !is_code {
                count -= 1;
            }
            if from == 0 && count == 1 && rest > 0 && self.y > 0.0 {
                count = 0;
            }
            if count == 0 && self.y == 0.0 {
                // Higher than a page
                count = 1;
            }
            if count == 0 {
                self.y = f64::INFINITY;
                continue;
            }
            self.y += before;
            let own = heights(from..from + count);
            if is_code {
                self.put(Piece::Back { x: SIDE - 6.0, y: TOP + self.y - 5.0, width: TEXT_WIDTH + 12.0, height: own + 10.0 });
            }
            if let (0, BlockKind::Item(_, Some(_))) = (from, self.book.blocks[n].kind) {
                self.put(Piece::Sign { block: n as u32, x: SIDE + form.left - form.size * 0.45, y: TOP + self.y });
            }
            self.put(Piece::Lines { block: n as u32, lines: from as u32..(from + count) as u32, x: SIDE + form.left, y: TOP + self.y, width: form.width() });
            self.y += own;
            from += count;
            before = 0.0;
            if from < lines.len() {
                self.y = f64::INFINITY;
            }
        }
        if self.y.is_finite() {
            self.y += form.after;
        }
    }

    fn picture_size(&self, n: usize) -> Option<(u32, f64, f64)> {
        let number = self.book.blocks[n].runs.iter().find(|r| r.style & styles::PICTURE != 0)?.number;
        let (wide, high) = self.book.pictures.get(&number).map(|s| (f64::from(s.0.max(1)), f64::from(s.1.max(1))))?;
        // Its words stay with it
        let words = match self.after(n) {
            Some(next) if next.kind == BlockKind::Caption => self.laid[n + 1 - self.first].lines.iter().take(6).map(|l| f64::from(l.height)).sum::<f64>() + self.look.size,
            _ => 0.0,
        };
        let by = (TEXT_WIDTH / wide).min((TEXT_HEIGHT - words) / high).min(1.0);
        Some((number, wide * by, high * by))
    }

    fn picture(&mut self, n: usize, form: &Form) {
        let Some((number, width, height)) = self.picture_size(n) else { return };
        let words = self.after(n).filter(|b| b.kind == BlockKind::Caption).map_or(0.0, |_| self.beginning(n + 1));
        self.room((form.before + height + words).min(TEXT_HEIGHT), n, 0);
        if self.y.is_infinite() {
            self.new_page(n, 0);
        }
        if self.y > 0.0 {
            self.y += form.before;
        }
        self.put(Piece::Picture { block: n as u32, number, x: (WIDTH - width) / 2.0, y: TOP + self.y, width, height });
        self.y += height + form.after;
    }

    /// Columns share the width by what is in them. A row goes to the next page as a whole when it fits there.
    fn table(&mut self, press: &mut Press, cells: Range<usize>) {
        let blocks = &self.book.blocks;
        // Where each cell stands: its row, its first column and how many it takes
        let mut places: Vec<(usize, usize, usize)> = Vec::with_capacity(cells.len());
        let mut taken: Vec<u16> = Vec::new();
        let (mut row, mut column) = (0, 0);
        for n in cells.clone() {
            let BlockKind::Cell(wide, high) = blocks[n].kind else { continue };
            if blocks[n].has(flags::ROW_START) && n > cells.start {
                (row, column) = (row + 1, 0);
                taken.iter_mut().for_each(|t| *t = t.saturating_sub(1));
            }
            while taken.get(column).is_some_and(|t| *t > 0) {
                column += 1;
            }
            let wide = usize::from(wide).min(64);
            places.push((row, column, wide));
            taken.resize(taken.len().max(column + wide), 0);
            taken[column..column + wide].fill(high);
            column += wide;
        }
        let widths = widths(&places, &self.laid[cells.start - self.first..cells.end - self.first], taken.len());
        let lefts: Vec<f64> = widths.iter().scan(0.0, |x, w| Some(std::mem::replace(x, *x + w))).collect();
        let mut at = 0;
        let step = (self.look.size * 1.55).round();
        if self.y > 0.0 && self.y.is_finite() {
            self.y += step * 0.3;
        }
        while at < places.len() {
            let end = at + places[at..].iter().take_while(|p| p.0 == places[at].0).count();
            let own: Vec<_> = (at..end)
                .map(|c| {
                    let (_, column, wide) = places[c];
                    let (block, form) = (&blocks[cells.start + c], Form::new(self.look, &blocks[cells.start + c], None));
                    let width = (widths[column..column + wide].iter().sum::<f64>() - 2.0 * CELL_GAP).max(10.0);
                    let (layout, added) = press.lay(self.look, block, &form, Some(width), &self.book.pictures, None);
                    (cells.start + c, lefts[column], width, lines_of(&layout, &added, form.step))
                })
                .collect();
            self.row(&own);
            at = end;
        }
        self.y += step * 0.6;
    }

    fn row(&mut self, cells: &[(usize, f64, f64, Vec<Line>)]) {
        let first = cells.first().map_or(0, |c| c.0);
        let height = |lines: &[Line]| lines.iter().map(|l| f64::from(l.height)).sum::<f64>();
        let whole = cells.iter().map(|c| height(&c.3)).fold(0.0, f64::max) + 2.0 * CELL_GAP;
        if whole <= TEXT_HEIGHT {
            self.room(whole, first, 0);
        }
        let mut done = vec![0; cells.len()];
        loop {
            if self.y.is_infinite() || self.y + 3.0 * self.look.size > TEXT_HEIGHT {
                self.new_page(first, cells.first().and_then(|c| c.3.get(done[0])).map_or(0, |l| l.start));
            }
            let room = TEXT_HEIGHT - self.y - 2.0 * CELL_GAP;
            let mut highest: f64 = 0.0;
            for ((block, x, width, lines), done) in cells.iter().zip(&mut done) {
                let (mut own, from) = (0.0, *done);
                while let Some(line) = lines.get(*done)
                    && (own + f64::from(line.height) <= room + 0.01 || *done == from && self.y == 0.0)
                {
                    own += f64::from(line.height);
                    *done += 1;
                }
                if *done > from {
                    self.put(Piece::Lines { block: *block as u32, lines: from as u32..*done as u32, x: SIDE + x + CELL_GAP, y: TOP + self.y + CELL_GAP, width: *width });
                }
                highest = highest.max(own);
            }
            self.y += highest + 2.0 * CELL_GAP;
            let is_over = cells.iter().zip(&done).all(|(c, done)| *done >= c.3.len());
            if is_over {
                self.put(Piece::Rule { x: SIDE, y: TOP + self.y, width: TEXT_WIDTH });
                return;
            }
            self.y = f64::INFINITY;
        }
    }
}

/// Columns with little in them get what they need, and the others share the rest.
fn widths(places: &[(usize, usize, usize)], laid: &[Laid], count: usize) -> Vec<f64> {
    let mut wanted = vec![3.0 * CELL_GAP; count];
    for ((_, column, wide), cell) in places.iter().zip(laid).filter(|(p, _)| p.2 == 1) {
        debug_assert_eq!(*wide, 1);
        wanted[*column] = f64::max(wanted[*column], f64::from(cell.natural) + 2.0 * CELL_GAP);
    }
    let all: f64 = wanted.iter().sum();
    if all <= TEXT_WIDTH {
        let more = TEXT_WIDTH / all;
        return wanted.iter().map(|w| w * more).collect();
    }
    let mut widths = vec![0.0; count];
    let (mut room, mut open) = (TEXT_WIDTH, count);
    while open > 0 {
        let share = room / open as f64;
        let small: Vec<usize> = (0..count).filter(|c| widths[*c] == 0.0 && wanted[*c] <= share).collect();
        if small.is_empty() {
            // The wider ones get a little more
            let roots = |c: usize| wanted[c].sqrt();
            let sum: f64 = (0..count).filter(|c| widths[*c] == 0.0).map(roots).sum();
            for c in 0..count {
                if widths[c] == 0.0 {
                    widths[c] = room * roots(c) / sum;
                }
            }
            break;
        }
        for c in small {
            widths[c] = wanted[c];
            room -= wanted[c];
            open -= 1;
        }
    }
    widths
}

/// The run in which a place is.
pub(super) fn run_at(block: &Block, offset: u32) -> Option<&Run> {
    block.runs[..block.runs.partition_point(|r| r.start <= offset)].last()
}
