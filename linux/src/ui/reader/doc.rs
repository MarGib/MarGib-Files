//! A book or a PDF file that is open. It lives in a thread of its own: pages are laid out, drawn and searched there, and
//! the window only shows what is ready.

use super::super::style::background;
use super::pdf::{Fault, Pdf};
use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{cairo, gdk, glib};
use margib_core::book::draw::{self, Binding, Paper, Shelf};
use margib_core::book::pages::{HEIGHT, Look, Pages, Press, WIDTH};
use margib_core::book::text::{Hit, PageText, search};
use margib_core::book::{BlockKind, Book, COVER, Chapter, Place, places};
use margib_core::folder::kind_of;
use margib_core::theme::{Color, Kind};
use margib_core::{Cancel, Error, archives};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

/// A page as points, for the screen or for the graphics card.
#[derive(Clone)]
pub struct Sheet {
    pub width: i32,
    pub height: i32,
    pub bytes: glib::Bytes,
}

impl Sheet {
    pub fn new(surface: cairo::ImageSurface) -> Option<Sheet> {
        let (width, height) = (surface.width(), surface.height());
        surface.flush();
        // Four bytes for a point leave no gap between the rows. The picture is not copied: a page of a large screen has 10 MB.
        let bytes = glib::Bytes::from_owned(surface.take_data().ok()?);
        Some(Sheet { width, height, bytes })
    }

    pub fn texture(&self) -> gdk::Texture {
        // Cairo writes whole numbers in the order of the processor
        let format = if cfg!(target_endian = "little") { gdk::MemoryFormat::B8g8r8x8 } else { gdk::MemoryFormat::X8r8g8b8 };
        gdk::MemoryTexture::new(self.width, self.height, format, &self.bytes, self.width as usize * 4).upcast()
    }
}

/// What the reader has chosen, as far as pages depend on it.
#[derive(Clone, PartialEq)]
pub struct Dress {
    pub look: Look,
    pub paper: Paper,
    pub binding: Binding,
    /// Quarters to the right, for PDF
    pub turned: i32,
}

#[derive(Default)]
pub struct Info {
    pub is_book: bool,
    /// Made for one look that does not come out here
    pub is_fixed: bool,
    /// Only the program of the shop opens it. There is one page, the cover.
    pub is_locked: bool,
    pub title: String,
    pub authors: String,
    /// For the place that is remembered
    pub key: String,
}

/// The pages: how large they are at 100%, where in the text they begin, and the contents.
#[derive(Default)]
pub struct Plan {
    pub sizes: Vec<(f64, f64)>,
    pub places: Vec<Place>,
    pub chapters: Vec<Chapter>,
    /// The other pages are still to come
    pub is_part: bool,
}

impl Plan {
    pub fn page_of(&self, place: Place) -> usize {
        Pages::page_of(&self.places, place)
    }

    /// The chapter in which a page is.
    pub fn chapter(&self, page: usize) -> Option<usize> {
        let next = self.places.get(page + 1)?;
        self.chapters.iter().rposition(|c| c.place < *next)
    }
}

type Answer<T> = oneshot::Sender<T>;

/// Words that stand out on a page, and the color behind them
pub type Marks = (Arc<[char]>, Color);

enum Ask {
    Dress(Dress, Answer<Dressed>),
    Laid(Box<Pages>, Dress, Answer<Plan>),
    Sheet(usize, i32, Option<Marks>, Answer<Option<Sheet>>),
    Text(usize, Answer<PageText>),
    Note(Place, Answer<String>),
    Find(Arc<[char]>, usize, Answer<(Vec<Hit>, Option<usize>)>),
}

enum Dressed {
    Ready(Plan),
    /// The lines change too, and a long book takes a while. Others do that, and pages are drawn meanwhile.
    Lay(Arc<Book>, Cancel),
}

pub struct Doc {
    asks: mpsc::Sender<Ask>,
    /// How often the look was changed. Only the last one counts.
    changes: Arc<AtomicU32>,
}

#[derive(Debug)]
pub enum Problem {
    /// A PDF file that needs a password
    Password,
    /// What the reader of books says
    Book(Error),
    Pdf,
}

impl Doc {
    /// Reads the file. `stop` ends it also while it is being read. Of a long book only the pages that are seen first may be
    /// ready; [`Doc::dress`] gives all of them. In an open book that goes on in the middle, left and right are not known then.
    pub async fn open(path: PathBuf, dress: Dress, is_open_book: bool, stop: Cancel) -> Result<(Doc, Info, Plan), Problem> {
        let (asks, receiver) = mpsc::channel();
        let (answer, opened) = oneshot::channel();
        std::thread::spawn(move || match Source::open(&path, &dress, is_open_book, &stop) {
            Ok((mut source, info)) => {
                if answer.send(Ok((info, source.plan()))).is_ok() {
                    source.serve(&receiver);
                }
            }
            Err(problem) => {
                let _ = answer.send(Err(problem));
            }
        });
        let (info, plan) = opened.await.unwrap_or(Err(Problem::Pdf))?;
        Ok((Doc { asks, changes: Arc::default() }, info, plan))
    }

    async fn ask<T>(&self, ask: impl FnOnce(Answer<T>) -> Ask) -> Option<T> {
        let (answer, result) = oneshot::channel();
        self.asks.send(ask(answer)).ok()?;
        result.await.ok()
    }

    /// None when the look was changed again meanwhile.
    pub async fn dress(&self, dress: Dress) -> Option<Plan> {
        let number = self.changes.fetch_add(1, Ordering::Relaxed) + 1;
        let (book, stop) = match self.ask(|answer| Ask::Dress(dress.clone(), answer)).await? {
            Dressed::Ready(plan) => return Some(plan),
            Dressed::Lay(book, stop) => (book, stop),
        };
        let (look, changes) = (dress.look.clone(), self.changes.clone());
        let is_old = move || stop.is_set() || changes.load(Ordering::Relaxed) != number;
        let pages = background(move || Pages::new(&book, look, &is_old)).await?;
        if self.changes.load(Ordering::Relaxed) != number {
            return None;
        }
        self.ask(|answer| Ask::Laid(Box::new(pages), dress, answer)).await
    }

    /// The picture of a page that is `width` points wide. Nobody draws it any more once the answer is not waited for.
    pub async fn sheet(&self, page: usize, width: i32, marks: Option<Marks>) -> Option<Sheet> {
        self.ask(|answer| Ask::Sheet(page, width, marks, answer)).await.flatten()
    }

    pub async fn text(&self, page: usize) -> PageText {
        self.ask(|answer| Ask::Text(page, answer)).await.unwrap_or_default()
    }

    /// The text at a place, for a note that is shown without going there.
    pub async fn note(&self, place: Place) -> String {
        self.ask(|answer| Ask::Note(place, answer)).await.unwrap_or_default()
    }

    /// Looks for the words from a part of the text on, and tells from which one to go on. Pages are drawn in between.
    pub async fn find(&self, words: Arc<[char]>, from: usize) -> (Vec<Hit>, Option<usize>) {
        self.ask(|answer| Ask::Find(words, from, answer)).await.unwrap_or_default()
    }
}

enum Source {
    Book(Box<Volume>),
    Pdf(Pdf),
}

struct Volume {
    path: PathBuf,
    book: Arc<Book>,
    pages: Pages,
    press: Press,
    shelf: Shelf,
    dress: Dress,
    stop: Cancel,
    /// The width for which the pictures were read
    drawn: i32,
}

impl Source {
    fn open(path: &Path, dress: &Dress, is_open_book: bool, stop: &Cancel) -> Result<(Source, Info), Problem> {
        if kind_of(path) == Kind::Pdf {
            let pdf = Pdf::open(path).map_err(|fault| match fault {
                Fault::Locked => Problem::Password,
                Fault::Damaged => Problem::Pdf,
            })?;
            let (title, authors) = pdf.names();
            let about = Book { title, authors, ..Book::default() };
            let key = places::key(&about, path);
            return Ok((Source::Pdf(pdf), Info { title: about.title, authors: about.authors, key, ..Info::default() }));
        }
        let mut book = archives::book::read_book(path, stop).map_err(Problem::Book)?;
        book.complete();
        let info =
            Info { is_book: true, is_fixed: book.is_fixed, is_locked: book.is_locked, title: book.title.clone(), authors: book.authors.clone(), key: places::key(&book, path) };
        let place = places::get(&info.key).place;
        let part = if is_open_book && place.is_some() { None } else { Pages::around(&book, place.unwrap_or(COVER)) };
        let blocks = part.unwrap_or(0..book.blocks.len());
        let pages = Pages::part(&book, dress.look.clone(), blocks, &|| stop.is_set()).ok_or(Problem::Book(Error::Cancelled))?;
        let press = Press::new(&book.language);
        Ok((Source::Book(Box::new(Volume { path: path.into(), book: book.into(), pages, press, shelf: Shelf::default(), dress: dress.clone(), stop: stop.clone(), drawn: 0 })), info))
    }

    fn plan(&self) -> Plan {
        match self {
            Source::Pdf(pdf) => pdf.plan(),
            Source::Book(own) => Plan {
                sizes: vec![(WIDTH, HEIGHT); own.pages.pages.len()],
                places: own.pages.pages.iter().map(|p| p.place).collect(),
                chapters: own.book.chapters.clone(),
                is_part: own.pages.part.is_some(),
            },
        }
    }

    fn serve(&mut self, asks: &mpsc::Receiver<Ask>) {
        while let Ok(ask) = asks.recv() {
            // Nobody waits any more for a page that has left the screen
            match ask {
                Ask::Dress(dress, answer) => {
                    let _ = answer.send(self.dress(dress));
                }
                Ask::Laid(pages, dress, answer) => {
                    if let Source::Book(own) = self {
                        own.pages = *pages;
                        own.dress = dress;
                    }
                    let _ = answer.send(self.plan());
                }
                Ask::Sheet(page, width, marks, answer) if !answer.is_canceled() => {
                    let _ = answer.send(self.sheet(page, width, marks));
                }
                Ask::Note(place, answer) => {
                    let _ = answer.send(self.note(place));
                }
                Ask::Text(page, answer) if !answer.is_canceled() => {
                    let _ = answer.send(self.text(page));
                }
                Ask::Find(words, from, answer) if !answer.is_canceled() => {
                    let _ = answer.send(self.find(&words, from));
                }
                _ => {}
            }
        }
    }

    fn dress(&mut self, dress: Dress) -> Dressed {
        match self {
            Source::Pdf(pdf) => pdf.turned = dress.turned,
            Source::Book(own) => {
                if own.pages.look != dress.look || own.pages.part.is_some() {
                    return Dressed::Lay(own.book.clone(), own.stop.clone());
                }
                own.dress = dress;
            }
        }
        Dressed::Ready(self.plan())
    }

    fn sheet(&mut self, page: usize, width: i32, marks: Option<Marks>) -> Option<Sheet> {
        let (surface, unit) = match self {
            Source::Pdf(pdf) => pdf.draw(page, width)?,
            Source::Book(own) => (own.draw(page, width).ok()?, f64::from(width) / WIDTH),
        };
        if let Some((words, color)) = marks {
            let text = self.text(page);
            let to = cairo::Context::new(&surface).ok()?;
            to.scale(unit, unit);
            to.set_source_rgba(f64::from(color.r) / 255.0, f64::from(color.g) / 255.0, f64::from(color.b) / 255.0, 0.4);
            for [x, y, width, height] in text.find(&words).into_iter().flat_map(|part| text.bands(part)) {
                to.rectangle(x.into(), y.into(), width.into(), height.into());
            }
            to.fill().ok()?;
        }
        Sheet::new(surface)
    }

    /// The block in which the place is, and those that go on after it.
    fn note(&self, place: Place) -> String {
        const LONGEST: usize = 900;
        let Source::Book(own) = self else { return String::new() };
        let blocks = own.book.blocks.get(place.block as usize..).unwrap_or_default();
        let mut text = blocks.first().map_or("", |b| b.text.get(place.offset as usize..).unwrap_or_default()).replace('\u{fffc}', "");
        // Only the number of the note, and its words come after it
        if let Some(next) = blocks.get(1).filter(|_| text.trim().chars().count() < 6) {
            text = format!("{} {}", text.trim(), next.text);
        }
        if let Some((end, _)) = text.char_indices().nth(LONGEST) {
            text.truncate(end);
            text.push('…');
        }
        text.trim().to_string()
    }

    fn text(&mut self, page: usize) -> PageText {
        match self {
            Source::Pdf(pdf) => pdf.text(page),
            Source::Book(own) => own.pages.pages.get(page).map_or(PageText::default(), |p| own.pages.text(&mut own.press, &own.book, p)),
        }
    }

    fn find(&self, words: &[char], from: usize) -> (Vec<Hit>, Option<usize>) {
        const LONGEST: Duration = Duration::from_millis(25);
        let begun = Instant::now();
        let (mut hits, mut n) = (Vec::new(), from);
        let count = match self {
            Source::Pdf(pdf) => pdf.count(),
            Source::Book(own) => own.book.blocks.len(),
        };
        while n < count && begun.elapsed() < LONGEST {
            match self {
                Source::Pdf(pdf) => search(&pdf.words(n), n as u32, words, &mut hits),
                Source::Book(own) => search(&own.book.blocks[n].text, n as u32, words, &mut hits),
            }
            n += 1;
        }
        (hits, (n < count).then_some(n))
    }
}

impl Volume {
    fn draw(&mut self, number: usize, width: i32) -> Result<cairo::ImageSurface, cairo::Error> {
        if number == 0 {
            return draw::cover(&self.press, &self.book, width, &self.dress.paper, &self.dress.binding);
        }
        // Pictures are read no larger than they are shown, so a larger page needs them again
        if width > self.drawn {
            self.shelf.clear();
            self.drawn = width;
        }
        if let Some(page) = self.pages.pages.get(number) {
            let missing = self.shelf.missing(page, &self.book);
            if !missing.is_empty() {
                let found = archives::book::pictures(&self.path, &missing, &self.stop).unwrap_or_default();
                let largest = (width, (f64::from(width) * HEIGHT / WIDTH) as i32);
                missing.iter().for_each(|n| self.shelf.add(*n, found.get(n).map(Vec::as_slice), largest));
            }
        }
        let title = self.title(number).replace('\n', " ");
        self.pages.draw(&mut self.press, &self.book, &self.shelf, number, &title, width, &self.dress.paper)
    }

    /// Above the text: the book on the left pages, its chapter on the right ones, and nothing above a chapter that begins.
    fn title(&self, number: usize) -> &str {
        let pages = &self.pages.pages;
        let begins = pages[number].place.offset == 0 && self.book.blocks.get(pages[number].place.block as usize).is_some_and(|b| matches!(b.kind, BlockKind::Heading(_)));
        if number % 2 == 1 || begins {
            return if begins && number.is_multiple_of(2) { "" } else { &self.book.title };
        }
        let next = pages.get(number + 1).map_or(Place { block: u32::MAX, offset: 0 }, |p| p.place);
        self.book.chapters.iter().rev().find(|c| c.place < next && c.level == 1).map_or("", |c| &c.title)
    }
}
