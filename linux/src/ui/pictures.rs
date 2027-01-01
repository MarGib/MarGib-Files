//! Pictures, read in the background and no larger than they are shown.

use gtk::prelude::*;
use gtk::{gdk, gdk_pixbuf, gio, glib, graphene, gsk};
use std::path::Path;
use std::sync::{Condvar, Mutex, MutexGuard, PoisonError};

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
