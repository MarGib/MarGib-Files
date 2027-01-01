//! The text of a page with the place of each letter: for marking and copying, for what is found, and for links.

use super::pages::{Form, Page, Pages, Piece, Press, run_at};
use super::{BlockKind, Book, Place, Target, flags};
use crate::names::strip_diacritics;
use gtk::pango;
use std::ops::Range;

/// Left, top, width and height in units of the page
pub type Rect = [f32; 4];

#[derive(Default, Debug)]
pub struct PageText {
    pub letters: Vec<char>,
    /// One for each letter. Those without a width, such as an end of a line, belong to the one before.
    pub places: Vec<Rect>,
    /// From which letter on a place in the book begins
    pub starts: Vec<(u32, Place)>,
    pub links: Vec<(Rect, Target)>,
}

impl PageText {
    pub fn text(&self, part: Range<usize>) -> String {
        self.letters.get(part.start.min(self.letters.len())..part.end.min(self.letters.len())).unwrap_or_default().iter().collect()
    }

    /// The letter nearest to a point; the second half of a letter counts for the next one.
    pub fn nearest(&self, x: f32, y: f32) -> usize {
        let far = |r: &Rect| {
            let down = (r[1] - y).max(y - r[1] - r[3]).max(0.0);
            let aside = (r[0] - x).max(x - r[0] - r[2]).max(0.0);
            // A line beside is nearer than one above
            down * 1000.0 + aside
        };
        let real = self.places.iter().enumerate().filter(|(_, r)| r[2] > 0.0);
        real.min_by(|a, b| far(a.1).total_cmp(&far(b.1))).map_or(0, |(n, r)| n + usize::from(x > r[0] + r[2] / 2.0))
    }

    /// Whether there is a letter at the point.
    pub fn has(&self, x: f32, y: f32) -> bool {
        self.places.iter().any(|r| x >= r[0] - 2.0 && x <= r[0] + r[2] + 2.0 && y >= r[1] && y <= r[1] + r[3])
    }

    /// The link at a point, and its words.
    pub fn link(&self, x: f32, y: f32) -> Option<(Target, String)> {
        let is_in = |r: &Rect, x: f32, y: f32| x >= r[0] && x <= r[0] + r[2] && y >= r[1] && y <= r[1] + r[3];
        let (place, target) = self.links.iter().find(|(r, _)| is_in(r, x, y))?;
        let words = self.letters.iter().zip(&self.places).filter(|(_, r)| r[2] > 0.0 && is_in(place, r[0] + r[2] / 2.0, r[1] + r[3] / 2.0)).map(|(c, _)| c);
        Some((target.clone(), words.collect()))
    }

    /// The word around a letter.
    pub fn word(&self, at: usize) -> Range<usize> {
        let is_word = |n: &usize| self.letters.get(*n).is_some_and(|c| c.is_alphanumeric() || matches!(c, '\'' | '’'));
        let start = (0..at).rev().take_while(|n| is_word(n)).last().unwrap_or(at);
        let end = (at..self.letters.len()).take_while(|n| is_word(n)).last().map_or(at, |n| n + 1);
        start..end
    }

    /// The letters from one place in the book on.
    pub fn letter_at(&self, place: Place) -> Option<usize> {
        let (first, start) = self.starts.iter().rev().find(|s| s.1 <= place && s.1.block == place.block)?;
        let mut bytes = place.offset - start.offset;
        let rest = self.letters[*first as usize..].iter().take_while(|c| {
            let goes_on = bytes > 0;
            bytes = bytes.saturating_sub(c.len_utf8() as u32);
            goes_on
        });
        Some(*first as usize + rest.count())
    }

    /// Where a letter stands in the book.
    pub fn place(&self, letter: usize) -> Option<Place> {
        let (first, start) = self.starts.iter().rev().find(|s| s.0 as usize <= letter)?;
        let before: usize = self.letters[*first as usize..letter.min(self.letters.len())].iter().map(|c| c.len_utf8()).sum();
        Some(Place { block: start.block, offset: start.offset + before as u32 })
    }

    /// Rectangles of letters beside each other, one for each line.
    pub fn bands(&self, part: Range<usize>) -> Vec<Rect> {
        let mut bands: Vec<Rect> = Vec::new();
        for r in self.places.get(part.start.min(self.places.len())..part.end.min(self.places.len())).unwrap_or_default().iter().filter(|r| r[2] > 0.0) {
            match bands.last_mut() {
                // Also to the left: Arabic and Hebrew
                Some(last) if (last[1] - r[1]).abs() < r[3] * 0.4 && r[0] - last[0] - last[2] < r[3] * 2.0 && last[0] - r[0] - r[2] < r[3] * 2.0 => {
                    let (right, bottom) = ((last[0] + last[2]).max(r[0] + r[2]), (last[1] + last[3]).max(r[1] + r[3]));
                    (last[0], last[1]) = (last[0].min(r[0]), last[1].min(r[1]));
                    (last[2], last[3]) = (right - last[0], bottom - last[1]);
                }
                _ => bands.push(*r),
            }
        }
        bands
    }

    /// Everywhere the words are on this page.
    pub fn find(&self, words: &[char]) -> Vec<Range<usize>> {
        let own: Vec<char> = self.letters.iter().map(|c| plain(*c)).collect();
        found(&own, words)
    }
}

fn found(text: &[char], words: &[char]) -> Vec<Range<usize>> {
    let mut all = Vec::new();
    let mut at = 0;
    while !words.is_empty() && at + words.len() <= text.len() {
        if text[at] == words[0] && text[at..at + words.len()] == *words {
            all.push(at..at + words.len());
            at += words.len();
        } else {
            at += 1;
        }
    }
    all
}

/// Small, and without signs above and below, so "zolw" finds "żółw".
pub fn plain(c: char) -> char {
    match c {
        '\0'..='\u{7f}' if c.is_ascii_whitespace() => ' ',
        '\0'..='\u{7f}' => c.to_ascii_lowercase(),
        '\u{a0}' | '\u{2007}' | '\u{202f}' => ' ',
        '’' | '‘' => '\'',
        '\u{c0}'..='\u{24f}' | '\u{1e00}'..='\u{1eff}' => strip_diacritics(c.encode_utf8(&mut [0; 4])).chars().next().unwrap_or(c).to_lowercase().next().unwrap_or(c),
        _ => c.to_lowercase().next().unwrap_or(c),
    }
}

/// What is looked for, ready for [`PageText::find`] and [`search`].
pub fn words(text: &str) -> Vec<char> {
    text.trim().chars().map(plain).collect()
}

/// A place where the words were found, with some of the text around it
#[derive(Debug, Clone)]
pub struct Hit {
    pub place: Place,
    pub before: String,
    pub words: String,
    pub after: String,
}

const AROUND: usize = 32;

/// All places in one text. `block` is its number.
pub fn search(text: &str, block: u32, words: &[char], hits: &mut Vec<Hit>) {
    let own: Vec<char> = text.chars().collect();
    let small: Vec<char> = own.iter().map(|c| plain(*c)).collect();
    for range in found(&small, words) {
        let offset = own[..range.start].iter().map(|c| c.len_utf8()).sum::<usize>() as u32;
        let part = |r: Range<usize>| own[r].iter().map(|c| if c.is_whitespace() { ' ' } else { *c }).collect::<String>();
        let from = range.start.saturating_sub(AROUND);
        // Whole words look better than halves
        let from = if from == 0 { 0 } else { (from..range.start).find(|n| own[*n].is_whitespace()).map_or(from, |n| n + 1) };
        let to = (range.end + 2 * AROUND).min(own.len());
        hits.push(Hit {
            place: Place { block, offset },
            before: if from > 0 { format!("…{}", part(from..range.start)) } else { part(0..range.start) },
            words: part(range.clone()),
            after: part(range.end..to) + if to < own.len() { "…" } else { "" },
        });
    }
}

const SCALE: f32 = pango::SCALE as f32;

impl Pages {
    pub fn text(&self, press: &mut Press, book: &Book, page: &Page) -> PageText {
        let mut all = PageText::default();
        for piece in &page.pieces {
            let Piece::Lines { block: number, lines, x, y, width } = piece else { continue };
            let block = &book.blocks[*number as usize];
            let form = Form::new(&self.look, block, number.checked_sub(1).map(|b| &book.blocks[b as usize]));
            let (layout, added) = press.lay(&self.look, block, &form, Some(*width), &book.pictures, None);
            let base = form.base(press, &self.look);
            let mut back = added.back();
            // Letters in the order of the text, each with its place
            let mut own: Vec<(u32, Rect)> = Vec::new();
            let mut top = *y as f32;
            let mut iter = layout.iter();
            let mut n = 0;
            loop {
                if let Some(line) = iter.line_readonly() {
                    let height = (line.height() as f32 / SCALE).max(form.step as f32);
                    let height = if height > form.step as f32 * 1.3 { height } else { form.step as f32 };
                    if lines.contains(&n) {
                        let (_, place) = iter.line_extents();
                        let end = (line.start_index() + line.length()) as u32;
                        let letter_top = top + height - form.step as f32 + base.1 as f32;
                        loop {
                            let index = iter.index() as u32;
                            if index < end || end == line.start_index() as u32 {
                                let (_, cluster) = iter.cluster_extents();
                                let left = *x as f32 + cluster.x() as f32 / SCALE;
                                own.push((index, [left, letter_top, cluster.width() as f32 / SCALE, base.2 as f32]));
                            }
                            // The next cluster may be on the next line
                            let (_, now) = iter.line_extents();
                            if now.y() != place.y() || !iter.next_cluster() {
                                break;
                            }
                            if iter.line_extents().1.y() != place.y() {
                                break;
                            }
                        }
                        top += height;
                        n += 1;
                        if iter.at_last_line() && iter.line_readonly().is_some_and(|l| l.start_index() == line.start_index()) {
                            break;
                        }
                        continue;
                    }
                    if n >= lines.end {
                        break;
                    }
                    n += 1;
                }
                if !iter.next_line() {
                    break;
                }
            }
            own.sort_by_key(|o| o.0);
            own.dedup_by_key(|o| o.0);
            let mut signs: Vec<(u32, Rect)> = own.into_iter().filter_map(|(index, place)| Some((back(index)?, place))).collect();
            signs.dedup_by_key(|o| o.0);
            if let Some((first, _)) = signs.first() {
                all.starts.push((all.letters.len() as u32, Place { block: *number, offset: *first }));
            }
            let end_of_lines = lines.end >= layout.line_count() as u32;
            for (k, (from, place)) in signs.iter().enumerate() {
                let to = signs.get(k + 1).map_or_else(
                    || if end_of_lines { block.text.len() } else { *from as usize + block.text[*from as usize..].chars().next().map_or(0, char::len_utf8) },
                    |s| s.0 as usize,
                );
                let link = run_at(block, *from).filter(|r| r.number > 0 && r.style & super::styles::PICTURE == 0).and_then(|r| book.links.get(r.number as usize - 1));
                if let Some(target) = link {
                    match all.links.last_mut() {
                        Some((last, _))
                            if k > 0
                                && (last[1] - place[1]).abs() < 1.0
                                && (place[0] - last[0] - last[2]).abs() < place[3]
                                && run_at(block, signs[k - 1].0) == run_at(block, *from) =>
                        {
                            last[2] = place[0] + place[2] - last[0];
                        }
                        _ => all.links.push((*place, target.clone())),
                    }
                }
                // Several letters drawn as one share its place
                let letters: Vec<char> = block.text.get(*from as usize..to).unwrap_or_default().chars().filter(|c| *c != '\u{ad}').collect();
                let wide = place[2] / letters.len().max(1) as f32;
                for (i, letter) in letters.into_iter().enumerate() {
                    all.letters.push(letter);
                    all.places.push([place[0] + wide * i as f32, place[1], wide, place[3]]);
                }
            }
            if end_of_lines {
                let next = book.blocks.get(*number as usize + 1);
                let is_beside = matches!(block.kind, BlockKind::Cell(..)) && next.is_some_and(|b| matches!(b.kind, BlockKind::Cell(..)) && !b.has(flags::ROW_START));
                all.letters.push(if is_beside { '\t' } else { '\n' });
                all.places.push(Rect::default());
            }
        }
        all
    }
}
