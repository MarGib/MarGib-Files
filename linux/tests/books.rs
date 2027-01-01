//! Books from the samples of the shared reader, on pages.

use margib_core::archives::book::read_book;
use margib_core::archives::set_reader;
use margib_core::book::pages::{Look, Pages, Press};
use margib_core::book::places::{self, Kept};
use margib_core::book::draw::{PAPERS, Shelf};
use margib_core::book::{Align, Block, BlockKind, Book, COVER, Place, text};
use margib_core::{Cancel, Error};
use std::path::Path;
use std::process::Command;

#[allow(unsafe_code)]
fn start() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let reader = std::env::var_os("MARGIB_READ_ARCHIVE").map_or_else(
            || {
                let own = Path::new(env!("CARGO_TARGET_TMPDIR")).join("read-archive-books");
                assert!(Command::new("sh").arg("../shared/archives/build.sh").arg(&own).status().unwrap().success());
                own
            },
            Into::into,
        );
        set_reader(&reader);
        // SAFETY: nothing of this program reads the environment yet
        unsafe { std::env::set_var("XDG_CONFIG_HOME", Path::new(env!("CARGO_TARGET_TMPDIR")).join("books-config")) };
    });
}

fn sample(name: &str) -> Result<Book, Error> {
    start();
    let mut book = read_book(&Path::new("../shared/archives/books").join(name), &Cancel::default())?;
    book.complete();
    Ok(book)
}

fn look(size: f64) -> Look {
    Look { size, font: "serif".into(), is_justified: true }
}

#[test]
fn every_letter_is_on_a_page_once() {
    for name in ["everything.epub", "old.epub", "plain.mobi", "fixed.epub"] {
        let book = sample(name).unwrap();
        let mut press = Press::new(&book.language);
        for size in [13.0, 18.0, 32.0] {
            let pages = Pages::new(&book, look(size), &|| false).unwrap();
            let solid = |text: &str| text.chars().filter(|c| !c.is_whitespace() && *c != '\u{fffc}').collect::<String>();
            let shown: String = pages.pages.iter().map(|p| solid(&pages.text(&mut press, &book, p).letters.iter().collect::<String>())).collect();
            let all: String = book.blocks.iter().map(|b| solid(&b.text)).collect();
            assert_eq!(shown.chars().count(), all.chars().count(), "{name}, letters of {size}");
            assert!(pages.pages.windows(2).all(|two| two[0].place <= two[1].place), "{name}");
        }
    }
}

#[test]
fn a_place_stays_with_another_size_of_letters() {
    let book = sample("everything.epub").unwrap();
    let mut press = Press::new(&book.language);
    let last = (0..).zip(&book.blocks).filter(|(_, b)| b.text.len() > 60).last().unwrap();
    let place = Place { block: last.0, offset: last.1.text.char_indices().nth(40).unwrap().0 as u32 };
    for size in [13.0, 18.0, 32.0] {
        let pages = Pages::new(&book, look(size), &|| false).unwrap();
        let places: Vec<Place> = pages.pages.iter().map(|p| p.place).collect();
        let page = pages.pages.get(Pages::page_of(&places, place)).unwrap();
        assert!(pages.text(&mut press, &book, page).letter_at(place).is_some(), "{size}");
    }
}

/// The pages around a place come first, and must not change when the whole book is there.
#[test]
fn a_part_has_the_pages_of_the_whole_book() {
    let mut book = sample("everything.epub").unwrap();
    assert!(Pages::around(&book, COVER).is_none(), "a short book is laid out at once");
    let chapter = book.blocks.clone();
    while book.blocks.iter().map(|b| b.text.len()).sum::<usize>() < 200_000 {
        book.blocks.extend(chapter.iter().cloned());
    }
    let whole = Pages::new(&book, look(18.0), &|| false).unwrap();
    for block in [0, book.blocks.len() / 2, book.blocks.len() - 1] {
        let blocks = Pages::around(&book, Place { block: block as u32, offset: 0 }).unwrap();
        assert!(blocks.contains(&block));
        let part = Pages::part(&book, look(18.0), blocks.clone(), &|| false).unwrap();
        let first = whole.pages.iter().skip(1).position(|p| p.place.block as usize == blocks.start).unwrap() + 1;
        // The last one may go on
        for (own, all) in part.pages[1..part.pages.len() - 1].iter().zip(&whole.pages[first..]) {
            assert_eq!(format!("{own:?}"), format!("{all:?}"));
        }
    }
}

/// Small letters lose the dots over i and j when a line stands between two rows of points.
#[test]
fn the_same_line_looks_the_same_everywhere_on_a_page() {
    let line = || Block { kind: BlockKind::Paragraph, align: Align::Left, flags: 0, text: "jiżiji".into(), runs: Vec::new() };
    let book = Book { blocks: (0..12).map(|_| line()).collect(), ..Book::default() };
    let (pages, mut press) = (Pages::new(&book, look(18.0), &|| false).unwrap(), Press::new(""));
    for width in [345, 362, 398, 453, 520, 801] {
        let mut picture = pages.draw(&mut press, &book, &Shelf::default(), 1, "", width, &PAPERS[0]).unwrap();
        let (row, rows) = (picture.stride() as usize, picture.height() as usize);
        let points = picture.data().unwrap();
        // Without the number of the page
        let rows: Vec<&[u8]> = points.chunks(row).take(rows * 9 / 10).collect();
        let is_empty = |row: &&[u8]| row.iter().all(|p| *p == row[0] || *p == 255);
        let mut lines: Vec<Vec<&[u8]>> = vec![Vec::new()];
        for row in rows {
            if !is_empty(&row) {
                lines.last_mut().unwrap().push(row);
            } else if !lines.last().unwrap().is_empty() {
                lines.push(Vec::new());
            }
        }
        lines.retain(|l| !l.is_empty());
        // Dots and letters can be separate pieces
        let pieces = lines.len() / 12;
        assert!(pieces > 0 && lines.len() == pieces * 12, "{width}: {}", lines.len());
        assert!(lines.chunks(pieces).all(|l| l == &lines[..pieces]), "{width}");
    }
}

#[test]
fn a_stopped_book_has_no_pages() {
    assert!(Pages::new(&sample("everything.epub").unwrap(), look(18.0), &|| true).is_none());
}

#[test]
fn locked_books_say_so_and_damaged_ones_are_refused() {
    for name in ["locked.epub", "locked.mobi"] {
        assert!(sample(name).unwrap().is_locked, "{name}");
    }
    assert!(!sample("locked-fonts-only.epub").unwrap().is_locked);
    assert!(sample("fixed.epub").unwrap().is_fixed);
    assert!(sample("not-a-book.epub").is_err());
}

#[test]
fn words_are_found_without_their_signs() {
    let mut hits = Vec::new();
    text::search("Zażółć gęślą jaźń, a potem ZAZOLC jeszcze raz.", 7, &text::words(" zazolc"), &mut hits);
    let found: Vec<_> = hits.iter().map(|h| (h.place.block, h.place.offset, h.words.as_str())).collect();
    assert_eq!(found, [(7, 0, "Zażółć"), (7, 36, "ZAZOLC")]);
    assert_eq!(hits[0].before, "");
}

#[test]
fn places_are_kept_by_what_is_in_the_book() {
    start();
    let own = std::env::temp_dir().join(format!("margib-books-{}.epub", std::process::id()));
    std::fs::copy("../shared/archives/books/everything.epub", &own).unwrap();
    let book = sample("everything.epub").unwrap();
    let key = places::key(&book, &own);
    assert_eq!(key, places::key(&book, Path::new("../shared/archives/books/everything.epub")));
    std::fs::remove_file(own).unwrap();
    let kept = Kept { place: Some(Place { block: 3, offset: 12 }), marks: vec![Place { block: 1, offset: 0 }, Place { block: 9, offset: 4 }] };
    places::set(&key, &kept);
    assert_eq!(places::get(&key), kept);
    places::set(&key, &Kept::default());
    assert_eq!(places::get(&key), Kept::default());
}
