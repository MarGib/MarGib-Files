//! Draws a page into a picture, in any size.

use super::pages::{Form, HEIGHT, Page, Pages, Piece, Press, WIDTH, small};
use super::{Block, BlockKind, Book, styles};
use crate::theme::Color;
use gtk::gdk_pixbuf::Pixbuf;

use gtk::{cairo, gio, glib, pango};
use std::collections::HashMap;

const SCALE: f64 = pango::SCALE as f64;

/// Colors of a page
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Paper {
    /// Its name in the settings
    pub id: &'static str,
    pub back: Color,
    pub text: Color,
    /// Numbers of pages and words below pictures
    pub dim: Color,
    pub link: Color,
    pub has_grain: bool,
}

const fn paper(id: &'static str, [back, text, dim, link]: [u32; 4]) -> Paper {
    Paper { id, back: Color::hex(back), text: Color::hex(text), dim: Color::hex(dim), link: Color::hex(link), has_grain: false }
}

/// From the brightest to the darkest, the same on macOS and Windows
pub const PAPERS: [Paper; 6] = [
    paper("white", [0xffffff, 0x14181f, 0x5b6472, 0x0b5c97]),
    Paper { has_grain: true, ..paper("paper", [0xf2efe7, 0x2f2c28, 0x625d54, 0x1f5a85]) },
    paper("sepia", [0xf0e0c0, 0x3a2a18, 0x6a5537, 0x8a3a0e]),
    paper("green", [0xdbe7d3, 0x1d2b1f, 0x465a48, 0x17594d]),
    paper("evening", [0x2c2119, 0xecd9bf, 0xb89f82, 0xf0ad68]),
    paper("night", [0x0e0e10, 0xf0f0f2, 0x9d9da6, 0x8cbcf0]),
];

/// Of the page that is drawn when the book has no cover
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Binding {
    pub back: Color,
    pub text: Color,
}

/// Pictures of the book that are ready. Only those of the last pages are kept.
#[derive(Default)]
pub struct Shelf {
    known: HashMap<u32, Option<cairo::ImageSurface>>,
    order: Vec<u32>,
}

impl Shelf {
    const KEPT: usize = 12;

    pub fn missing(&self, page: &Page, book: &Book) -> Vec<u32> {
        let mut all = Vec::new();
        for piece in &page.pieces {
            match piece {
                Piece::Picture { number, .. } => all.push(*number),
                Piece::Lines { block, .. } => all.extend(book.blocks[*block as usize].runs.iter().filter(|r| r.style & styles::PICTURE != 0).map(|r| r.number)),
                _ => {}
            }
        }
        all.sort_unstable();
        all.dedup();
        all.retain(|n| !self.known.contains_key(n));
        all
    }

    /// `largest` is how many points of the screen it can take.
    pub fn add(&mut self, number: u32, content: Option<&[u8]>, largest: (i32, i32)) {
        self.known.insert(number, content.and_then(|c| picture(c, largest)));
        self.order.push(number);
        while self.order.len() > Self::KEPT {
            self.known.remove(&self.order.remove(0));
        }
    }

    pub fn clear(&mut self) {
        *self = Shelf::default();
    }
}

/// Reads a picture no larger than it is needed.
pub fn picture(content: &[u8], largest: (i32, i32)) -> Option<cairo::ImageSurface> {
    let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from(content));
    let whole = Pixbuf::from_stream(&stream, None::<&gio::Cancellable>).ok()?;
    let whole = whole.apply_embedded_orientation().unwrap_or(whole);
    let by = (f64::from(largest.0) / f64::from(whole.width())).min(f64::from(largest.1) / f64::from(whole.height()));
    let picture = if by < 1.0 {
        let size = |own: i32| ((f64::from(own) * by).round() as i32).max(1);
        whole.scale_simple(size(whole.width()), size(whole.height()), gtk::gdk_pixbuf::InterpType::Bilinear)?
    } else {
        whole
    };
    let (width, height, count) = (picture.width() as usize, picture.height() as usize, picture.n_channels() as usize);
    let (bytes, row) = (picture.read_pixel_bytes(), picture.rowstride() as usize);
    let stride = cairo::Format::ARgb32.stride_for_width(width as u32).ok()? as usize;
    let mut points = vec![0u8; stride * height];
    for (from, to) in bytes.chunks(row).zip(points.chunks_exact_mut(stride)) {
        for (from, to) in from.chunks_exact(count).take(width).zip(to.chunks_exact_mut(4)) {
            let alpha = if count == 4 { u32::from(from[3]) } else { 255 };
            let part = |own: u8| (u32::from(own) * alpha + 127) / 255;
            to.copy_from_slice(&(alpha << 24 | part(from[0]) << 16 | part(from[1]) << 8 | part(from[2])).to_ne_bytes());
        }
    }
    cairo::ImageSurface::create_for_data(points, cairo::Format::ARgb32, width as i32, height as i32, stride as i32).ok()
}

fn set_color(to: &cairo::Context, color: Color) {
    to.set_source_rgb(f64::from(color.r) / 255.0, f64::from(color.g) / 255.0, f64::from(color.b) / 255.0);
}

fn set_faint(to: &cairo::Context, color: Color, part: f64) {
    to.set_source_rgba(f64::from(color.r) / 255.0, f64::from(color.g) / 255.0, f64::from(color.b) / 255.0, part);
}

/// The nearest height at which letters stand on a whole row of points. Between two rows their thin parts, such as the dots
/// over i and j, get lost in small letters, and lines of the same text would differ.
fn on_row(to: &cairo::Context, y: f64) -> f64 {
    let scale = to.matrix().yy();
    (y * scale).round() / scale
}

/// Shows a text whose top is at `y`, or a little beside it.
fn show_text(to: &cairo::Context, layout: &pango::Layout, x: f64, y: f64) {
    let base = f64::from(layout.baseline()) / SCALE;
    to.move_to(x, on_row(to, y + base) - base);
    pangocairo::functions::show_layout(to, layout);
}

impl Form {
    /// From the top of a line to the line on which letters stand; then the top and the height of letters.
    pub(super) fn base(&self, press: &Press, look: &super::pages::Look) -> (f64, f64, f64) {
        let metrics = press.context.metrics(Some(&Press::font(look, self)), None);
        let (up, down) = (f64::from(metrics.ascent()) / SCALE, f64::from(metrics.descent()) / SCALE);
        let top = (self.step - up - down) / 2.0;
        (top + up, top, up + down)
    }
}

impl Pages {
    /// The picture of a page that is `width` points wide. `title` stands above the text.
    pub fn draw(&self, press: &mut Press, book: &Book, shelf: &Shelf, number: usize, title: &str, width: i32, paper: &Paper) -> Result<cairo::ImageSurface, cairo::Error> {
        let scale = f64::from(width) / WIDTH;
        let surface = cairo::ImageSurface::create(cairo::Format::Rgb24, width, (HEIGHT * scale).round() as i32)?;
        let to = cairo::Context::new(&surface)?;
        set_color(&to, paper.back);
        to.paint()?;
        if paper.has_grain {
            to.set_source(grain(paper.back)?)?;
            to.paint()?;
        }
        to.scale(scale, scale);
        let Some(page) = self.pages.get(number) else { return Ok(surface) };
        for piece in &page.pieces {
            match piece {
                Piece::Back { x, y, width, height } => {
                    set_faint(&to, paper.text, 0.07);
                    round(&to, *x, *y, *width, *height, 5.0);
                    to.fill()?;
                }
                Piece::Rule { x, y, width } => {
                    set_faint(&to, paper.text, 0.2);
                    to.rectangle(*x, *y - 0.5, *width, 1.0);
                    to.fill()?;
                }
                Piece::Picture { number, x, y, width, height, block } => match shelf.known.get(number).and_then(Option::as_ref) {
                    Some(picture) => show(&to, picture, *x, *y, *width, *height)?,
                    // Its words stand where the picture cannot be shown
                    None => self.alternative(&to, press, &book.blocks[*block as usize], paper, (*x, *y, *width, *height))?,
                },
                Piece::Sign { block, x, y } => self.sign(&to, press, book, *block, (*x, *y), paper),
                Piece::Lines { block, lines, x, y, width } => self.lines(&to, press, book, shelf, *block, lines, (*x, *y, *width), paper)?,
            }
        }
        // The numbers are known only from the beginning of the book on
        if number > 0 && self.part.unwrap_or(0) == 0 {
            set_color(&to, paper.dim);
            let layout = pango::Layout::new(&press.context);
            let mut font = pango::FontDescription::new();
            font.set_family(&self.look.font);
            font.set_absolute_size(12.5 * SCALE);
            layout.set_font_description(Some(&font));
            layout.set_alignment(pango::Alignment::Center);
            layout.set_width((WIDTH * 0.7 * SCALE) as i32);
            layout.set_ellipsize(pango::EllipsizeMode::End);
            layout.set_height(-1);
            for (text, y) in [(title, HEIGHT * 0.036), (&(number + 1).to_string(), HEIGHT * 0.95)] {
                layout.set_text(text);
                show_text(&to, &layout, WIDTH * 0.15, y);
            }
        }
        drop(to);
        Ok(surface)
    }

    #[allow(clippy::too_many_arguments)]
    fn lines(
        &self,
        to: &cairo::Context,
        press: &mut Press,
        book: &Book,
        shelf: &Shelf,
        number: u32,
        lines: &std::ops::Range<u32>,
        (x, y, width): (f64, f64, f64),
        paper: &Paper,
    ) -> Result<(), cairo::Error> {
        let block = &book.blocks[number as usize];
        let form = Form::new(&self.look, block, number.checked_sub(1).map(|b| &book.blocks[b as usize]));
        let part = |own: u8| u16::from(own) * 257;
        let links = (part(paper.link.r), part(paper.link.g), part(paper.link.b));
        let (layout, added) = press.lay(&self.look, block, &form, Some(width), &book.pictures, Some(links));
        let base = form.base(press, &self.look);
        set_color(to, if block.kind == BlockKind::Caption { paper.dim } else { paper.text });
        let mut top = y;
        let mut all = layout.iter();
        for n in 0..lines.end {
            if n >= lines.start
                && let Some(line) = all.line_readonly()
            {
                let own = f64::from(line.height()) / SCALE;
                let height = if own > form.step * 1.3 { own } else { form.step };
                let (_, place) = all.line_extents();
                let stand = on_row(to, top + height - form.step + base.0);
                let (left, wide) = (x + f64::from(place.x()) / SCALE, f64::from(place.width()) / SCALE);
                to.move_to(left, stand);
                // Pango lets a hyphen at the end stand out. The line gets narrower by the little that it is.
                if form.is_justified && wide > width && left >= x - 0.5 {
                    to.save()?;
                    to.translate(x, 0.0);
                    to.scale(width / (left - x + wide), 1.0);
                    to.move_to(left - x, stand);
                    pangocairo::functions::show_layout_line(to, &line);
                    to.restore()?;
                } else {
                    pangocairo::functions::show_layout_line(to, &line);
                }
                for run in block.runs.iter().filter(|r| r.style & styles::PICTURE != 0) {
                    let at = added.inside(run.start) as i32;
                    if (line.start_index()..line.start_index() + line.length()).contains(&at)
                        && let Some(picture) = shelf.known.get(&run.number).and_then(Option::as_ref)
                    {
                        let (wide, high) = small(book.pictures.get(&run.number).copied().unwrap_or((16, 16)));
                        show(to, picture, x + f64::from(place.x() + line.index_to_x(at, false)) / SCALE, stand - high, wide, high)?;
                        set_color(to, paper.text);
                    }
                }
                top += height;
            }
            if !all.next_line() {
                break;
            }
        }
        Ok(())
    }

    fn sign(&self, to: &cairo::Context, press: &mut Press, book: &Book, number: u32, (x, y): (f64, f64), paper: &Paper) {
        let block = &book.blocks[number as usize];
        let BlockKind::Item(level, Some(value)) = block.kind else { return };
        let form = Form::new(&self.look, block, None);
        let layout = pango::Layout::new(&press.context);
        layout.set_font_description(Some(&Press::font(&self.look, &form)));
        layout.set_text(&if value > 0 { format!("{value}.") } else { if level % 2 == 1 { "•" } else { "◦" }.to_string() });
        set_color(to, paper.text);
        to.move_to(x - f64::from(layout.size().0) / SCALE, on_row(to, y + form.base(press, &self.look).0));
        if let Some(line) = layout.line_readonly(0) {
            pangocairo::functions::show_layout_line(to, &line);
        }
    }

    fn alternative(&self, to: &cairo::Context, press: &Press, block: &Block, paper: &Paper, (x, y, width, height): (f64, f64, f64, f64)) -> Result<(), cairo::Error> {
        set_faint(to, paper.text, 0.07);
        round(to, x, y, width, height, 5.0);
        to.fill()?;
        let words = block.text.trim_matches('\u{fffc}').trim();
        if !words.is_empty() {
            to.save()?;
            to.rectangle(x, y, width, height);
            to.clip();
            set_color(to, paper.dim);
            let layout = pango::Layout::new(&press.context);
            let mut font = pango::FontDescription::new();
            font.set_family(&self.look.font);
            font.set_absolute_size(13.0 * SCALE);
            layout.set_font_description(Some(&font));
            layout.set_width(((width - 16.0).max(1.0) * SCALE) as i32);
            layout.set_wrap(pango::WrapMode::WordChar);
            layout.set_text(words);
            show_text(to, &layout, x + 8.0, y + 8.0);
            to.restore()?;
        }
        Ok(())
    }
}

fn round(to: &cairo::Context, x: f64, y: f64, width: f64, height: f64, corner: f64) {
    use std::f64::consts::FRAC_PI_2;
    to.new_sub_path();
    for (n, (cx, cy)) in
        [(x + width - corner, y + corner), (x + width - corner, y + height - corner), (x + corner, y + height - corner), (x + corner, y + corner)].into_iter().enumerate()
    {
        let from = FRAC_PI_2 * (n as f64 - 1.0);
        to.arc(cx, cy, corner, from, from + FRAC_PI_2);
    }
    to.close_path();
}

fn show(to: &cairo::Context, picture: &cairo::ImageSurface, x: f64, y: f64, width: f64, height: f64) -> Result<(), cairo::Error> {
    to.save()?;
    to.translate(x, y);
    to.scale(width / f64::from(picture.width()), height / f64::from(picture.height()));
    to.set_source_surface(picture, 0.0, 0.0)?;
    to.source().set_filter(cairo::Filter::Good);
    to.source().set_extend(cairo::Extend::Pad);
    to.rectangle(0.0, 0.0, f64::from(picture.width()), f64::from(picture.height()));
    to.fill()?;
    to.restore()
}

/// The fibers of real paper, a few steps lighter and darker. Each point of it is one of the screen, below the letters.
fn grain(back: Color) -> Result<cairo::SurfacePattern, cairo::Error> {
    const SIDE: usize = 128;
    const SPOT: usize = 4;
    let mut state = 0x2545_f491_u32;
    let mut step = |most: u32| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        (state % (2 * most + 1)) as i32 - most as i32
    };
    let spots: Vec<i32> = (0..(SIDE / SPOT).pow(2)).map(|_| step(2)).collect();
    let mut data = Vec::with_capacity(SIDE * SIDE * 4);
    for n in 0..SIDE * SIDE {
        let by = spots[n / SIDE / SPOT * (SIDE / SPOT) + n % SIDE / SPOT] + step(3);
        let part = |c: u8| u32::from((i32::from(c) + by).clamp(0, 255) as u8);
        data.extend((part(back.r) << 16 | part(back.g) << 8 | part(back.b)).to_ne_bytes());
    }
    let side = SIDE as i32;
    let pattern = cairo::SurfacePattern::create(cairo::ImageSurface::create_for_data(data, cairo::Format::Rgb24, side, side, side * 4)?);
    pattern.set_extend(cairo::Extend::Repeat);
    pattern.set_filter(cairo::Filter::Nearest);
    Ok(pattern)
}

/// The first page: the cover, or the title and the authors when the book has none.
pub fn cover(press: &Press, book: &Book, width: i32, paper: &Paper, binding: &Binding) -> Result<cairo::ImageSurface, cairo::Error> {
    let scale = f64::from(width) / WIDTH;
    let height = (HEIGHT * scale).round() as i32;
    let surface = cairo::ImageSurface::create(cairo::Format::Rgb24, width, height)?;
    let to = cairo::Context::new(&surface)?;
    if let Some(picture) = book.cover.as_deref().and_then(|c| picture(c, (width, height))) {
        set_color(&to, paper.back);
        to.paint()?;
        to.scale(scale, scale);
        let (wide, high) = (f64::from(picture.width()), f64::from(picture.height()));
        let by = (WIDTH / wide).min(HEIGHT / high);
        // Nearly the same shape fills the page
        let (x, y) = ((WIDTH - wide * by) / 2.0, (HEIGHT - high * by) / 2.0);
        show(&to, &picture, x, y, wide * by, high * by)?;
        drop(to);
        return Ok(surface);
    }
    set_color(&to, binding.back);
    to.paint()?;
    to.scale(scale, scale);
    set_faint(&to, binding.text, 0.18);
    to.rectangle(0.0, 0.0, 16.0, HEIGHT);
    to.fill()?;
    set_color(&to, binding.text);
    let layout = pango::Layout::new(&press.context);
    layout.set_width(((WIDTH - 130.0) * SCALE) as i32);
    layout.set_wrap(pango::WrapMode::WordChar);
    layout.set_alignment(pango::Alignment::Center);
    let mut y = HEIGHT * 0.26;
    for (text, size, weight) in [(&book.title, if book.title.chars().count() > 60 { 30.0 } else { 42.0 }, pango::Weight::Bold), (&book.authors, 21.0, pango::Weight::Normal)] {
        let mut font = pango::FontDescription::new();
        font.set_family("Georgia, Noto Serif, Liberation Serif, serif");
        font.set_absolute_size(size * SCALE);
        font.set_weight(weight);
        layout.set_font_description(Some(&font));
        layout.set_height((HEIGHT * 0.45 * SCALE) as i32);
        layout.set_ellipsize(pango::EllipsizeMode::End);
        layout.set_text(text);
        show_text(&to, &layout, 73.0, y);
        y += f64::from(layout.size().1) / SCALE + 34.0;
    }
    drop(to);
    Ok(surface)
}
