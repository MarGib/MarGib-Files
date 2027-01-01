//! Pictures and pages of PDF files, read in the background and no larger than they are shown.

use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{cairo, gdk, gdk_pixbuf, gio, glib, graphene, gsk};
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, MutexGuard, PoisonError, mpsc};

/// Every point of a large picture takes three or four bytes while it is read. A JPEG is made smaller on the way.
#[derive(Default)]
struct Turns {
    /// Pictures that the user waits for
    waited: usize,
    /// The one that is read in advance
    aside: Option<gio::Cancellable>,
}

static TURNS: Mutex<Turns> = Mutex::new(Turns { waited: 0, aside: None });
static FREE: Condvar = Condvar::new();

fn turns() -> MutexGuard<'static, Turns> {
    TURNS.lock().unwrap_or_else(PoisonError::into_inner)
}

struct Waited;

impl Waited {
    fn new() -> Waited {
        let mut turns = turns();
        turns.waited += 1;
        if let Some(aside) = &turns.aside {
            aside.cancel();
        }
        Waited
    }
}

impl Drop for Waited {
    fn drop(&mut self) {
        turns().waited -= 1;
        FREE.notify_all();
    }
}

fn is_large(path: &Path) -> bool {
    const MANY: i64 = 4_000_000;
    gdk_pixbuf::Pixbuf::file_info(path).is_some_and(|(kind, w, h)| i64::from(w) * i64::from(h) > MANY && kind.name().as_deref() != Some("jpeg"))
}

/// The picture as the camera was held, with its full size. None when it is damaged or nothing on this computer reads it.
pub fn load(path: &Path, largest: i32) -> Option<(gdk::Texture, i32, i32)> {
    let _first = is_large(path).then(Waited::new);
    read(path, largest, None)
}

/// A picture that nobody waits for yet. Only one large one is read at a time, and it gives way to those that are waited for.
pub fn load_aside(path: &Path, largest: i32) -> Option<(gdk::Texture, i32, i32)> {
    if !is_large(path) {
        return read(path, largest, None);
    }
    loop {
        let stop = gio::Cancellable::new();
        let mut turns = FREE.wait_while(turns(), |t| t.waited > 0 || t.aside.is_some()).unwrap_or_else(PoisonError::into_inner);
        turns.aside = Some(stop.clone());
        drop(turns);
        let picture = read(path, largest, Some(&stop));
        self::turns().aside = None;
        FREE.notify_all();
        if picture.is_some() || !stop.is_cancelled() {
            return picture;
        }
    }
}

fn read(path: &Path, largest: i32, stop: Option<&gio::Cancellable>) -> Option<(gdk::Texture, i32, i32)> {
    let size = gdk_pixbuf::Pixbuf::file_info(path);
    let picture = match size {
        Some((_, width, height)) if width > largest || height > largest => {
            let file = gio::File::for_path(path).read(stop).ok()?;
            gdk_pixbuf::Pixbuf::from_stream_at_scale(&file, largest, largest, true, stop)
        }
        _ => gdk_pixbuf::Pixbuf::from_file(path),
    };
    let picture = picture.ok()?;
    let turned = picture.apply_embedded_orientation().unwrap_or_else(|| picture.clone());
    let (_, width, height) = size.unwrap_or((gdk_pixbuf::Pixbuf::formats().into_iter().next()?, picture.width(), picture.height()));
    let is_on_side = (turned.width() > turned.height()) != (picture.width() > picture.height());
    let (width, height) = if is_on_side { (height, width) } else { (width, height) };
    Some((texture(&turned), width, height))
}

pub fn texture(picture: &gdk_pixbuf::Pixbuf) -> gdk::Texture {
    let format = if picture.has_alpha() { gdk::MemoryFormat::R8g8b8a8 } else { gdk::MemoryFormat::R8g8b8 };
    gdk::MemoryTexture::new(picture.width(), picture.height(), format, &picture.read_pixel_bytes(), picture.rowstride() as usize).upcast()
}

/// The picture for the clipboard, in its full size up to 50 million points.
pub fn whole(path: &Path) -> Option<gdk::Texture> {
    const MOST: f64 = 50e6;
    let (_, width, height) = gdk_pixbuf::Pixbuf::file_info(path)?;
    let points = f64::from(width) * f64::from(height);
    let largest = if points > MOST { (f64::from(width.max(height)) * (MOST / points).sqrt()) as i32 } else { i32::MAX };
    load(path, largest).map(|p| p.0)
}

/// The same for a picture that is not a file. The library reads the size only from a file, so it becomes one for a moment.
pub fn load_bytes(bytes: &[u8], largest: i32) -> Option<(gdk::Texture, i32, i32)> {
    let (file, path) = glib::file_open_tmp(Some("margib-XXXXXX")).ok()?;
    drop(file);
    let picture = std::fs::write(&path, bytes).ok().and_then(|()| load(&path, largest));
    let _ = std::fs::remove_file(&path);
    picture
}

/// The middle of a picture, filling a place with round corners.
pub fn fill(picture: &gdk::Texture, width: i32, height: i32, corner: f32) -> Option<gdk::Paintable> {
    let (width, height) = (width as f32, height as f32);
    let scale = (width / picture.width() as f32).max(height / picture.height() as f32);
    let (wide, high) = (picture.width() as f32 * scale, picture.height() as f32 * scale);
    let snapshot = gtk::Snapshot::new();
    snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(graphene::Rect::new(0.0, 0.0, width, height), corner));
    snapshot.append_scaled_texture(picture, gsk::ScalingFilter::Trilinear, &graphene::Rect::new((width - wide) / 2.0, (height - high) / 2.0, wide, high));
    snapshot.pop();
    snapshot.to_paintable(Some(&graphene::Size::new(width, height)))
}

struct Request {
    page: i32,
    width: i32,
    answer: oneshot::Sender<Option<gdk::Texture>>,
}

/// Why a PDF file cannot be shown.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum NoPdf {
    /// Or without a single page
    Damaged,
    NeedsPassword,
}

/// An open PDF file. It lives in a thread of its own, because a large page takes a while to draw.
pub struct Pdf {
    pub pages: i32,
    requests: mpsc::Sender<Request>,
}

impl Pdf {
    pub async fn open(path: PathBuf) -> Result<Pdf, NoPdf> {
        let (requests, receiver) = mpsc::channel::<Request>();
        let (opened, count) = oneshot::channel();
        std::thread::spawn(move || {
            let uri = glib::filename_to_uri(&path, None).unwrap_or_default();
            let document = match poppler::Document::from_file(&uri, None) {
                Ok(document) => document,
                Err(e) => {
                    let _ = opened.send(Err(if e.matches(poppler::Error::Encrypted) { NoPdf::NeedsPassword } else { NoPdf::Damaged }));
                    return;
                }
            };
            if opened.send(Ok(document.n_pages())).is_err() {
                return;
            }
            while let Ok(request) = receiver.recv() {
                // Nobody waits any more for a page that has left the screen
                if !request.answer.is_canceled() {
                    let _ = request.answer.send(draw(&document, request.page, request.width));
                }
            }
        });
        match count.await.unwrap_or(Err(NoPdf::Damaged))? {
            pages @ 1.. => Ok(Pdf { pages, requests }),
            _ => Err(NoPdf::Damaged),
        }
    }

    pub async fn draw(&self, page: i32, width: i32) -> Option<gdk::Texture> {
        let (answer, picture) = oneshot::channel();
        self.requests.send(Request { page, width, answer }).ok()?;
        picture.await.ok()?
    }
}

fn draw(document: &poppler::Document, page: i32, width: i32) -> Option<gdk::Texture> {
    let page = document.page(page)?;
    let (wide, high) = page.size();
    let scale = width as f64 / wide;
    let height = (high * scale).round().clamp(1.0, 16_000.0) as i32;
    let mut surface = cairo::ImageSurface::create(cairo::Format::Rgb24, width, height).ok()?;
    {
        let context = cairo::Context::new(&surface).ok()?;
        context.set_source_rgb(1.0, 1.0, 1.0);
        context.paint().ok()?;
        context.scale(scale, scale);
        page.render(&context);
    }
    let row = surface.stride() as usize;
    let bytes = glib::Bytes::from(&*surface.data().ok()?);
    // Cairo writes whole numbers in the order of the processor
    let format = if cfg!(target_endian = "little") { gdk::MemoryFormat::B8g8r8x8 } else { gdk::MemoryFormat::X8r8g8b8 };
    Some(gdk::MemoryTexture::new(width, height, format, &bytes, row).upcast())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pdf_that_does_not_open_says_why() {
        let file = std::env::temp_dir().join(format!("margib-pdf-{}.pdf", std::process::id()));
        let page = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n\
            3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 99 99]>>endobj\n";
        // No password makes these sums
        let sum = "0".repeat(64);
        let lock = format!("4 0 obj<</Filter/Standard/V 1/R 2/P -4/O<{sum}>/U<{sum}>>>endobj\n");
        let cases = [
            (format!("{page}trailer<</Root 1 0 R>>\n%%EOF"), Ok(1)),
            (format!("{page}{lock}trailer<</Root 1 0 R/Encrypt 4 0 R/ID[<00><00>]>>\n%%EOF"), Err(NoPdf::NeedsPassword)),
            ("%PDF-1.4\nnothing more".into(), Err(NoPdf::Damaged)),
            (String::new(), Err(NoPdf::Damaged)),
        ];
        for (content, expected) in cases {
            std::fs::write(&file, &content).unwrap();
            let opened = glib::MainContext::new().block_on(Pdf::open(file.clone()));
            assert_eq!(opened.map(|pdf| pdf.pages), expected, "{content}");
        }
        std::fs::remove_file(file).unwrap();
    }
}
