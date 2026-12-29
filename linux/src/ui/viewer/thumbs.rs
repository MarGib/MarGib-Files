//! Small pictures for the list of files. Only rows on the screen ask for them, and few are kept.

use super::super::media;
use super::super::style::{background, spawn};
use super::super::{frames, pictures};
use gtk::prelude::*;
use gtk::{gdk, gdk_pixbuf, glib, graphene, gsk};
use margib_core::theme::Kind;
use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

pub const WIDTH: i32 = 66;
pub const HEIGHT: i32 = 44;
/// Sharp also on a screen with small points
const READ: i32 = 2 * WIDTH;
const KEPT: usize = 200;
/// A disk that needs longer for one picture shows only icons
const SLOW: Duration = Duration::from_secs(2);

#[derive(Clone, Default)]
pub struct Thumb {
    pub picture: Option<gdk::Texture>,
    /// Of a film or a track, in seconds
    pub length: f64,
}

struct Ask {
    id: u32,
    path: PathBuf,
    kind: Kind,
    modified: i64,
}

pub struct Thumbs {
    waiting: RefCell<VecDeque<Ask>>,
    running: Cell<usize>,
    known: RefCell<VecDeque<(u32, Thumb)>>,
    is_off: Cell<bool>,
    ready: Box<dyn Fn(u32)>,
}

impl Thumbs {
    /// `ready` is told when a picture is there. Without `is_on` there are only icons.
    pub fn new(is_on: bool, ready: impl Fn(u32) + 'static) -> Rc<Thumbs> {
        Rc::new(Thumbs { waiting: RefCell::default(), running: Cell::default(), known: RefCell::default(), is_off: Cell::new(!is_on), ready: Box::new(ready) })
    }

    pub fn get(&self, id: u32) -> Option<Thumb> {
        self.known.borrow().iter().find(|k| k.0 == id).map(|k| k.1.clone())
    }

    pub fn forget_empty(&self) {
        self.known.borrow_mut().retain(|k| k.1.picture.is_some());
    }

    pub fn add(&self, id: u32, thumb: Thumb) {
        let mut known = self.known.borrow_mut();
        known.retain(|k| k.0 != id);
        known.push_back((id, thumb));
        if known.len() > KEPT {
            known.pop_front();
        }
    }

    /// The row has come to the screen. The last ones that came are the ones that are looked at, so they go first.
    pub fn ask(self: &Rc<Self>, id: u32, path: &Path, kind: Kind, modified: i64) {
        if self.is_off.get() || self.waiting.borrow().iter().any(|a| a.id == id) {
            return;
        }
        self.waiting.borrow_mut().push_back(Ask { id, path: path.to_path_buf(), kind, modified });
        // Two photos at once, but only one film
        if self.running.get() < if kind == Kind::Img { 2 } else { 1 } {
            self.running.set(self.running.get() + 1);
            let own = Rc::downgrade(self);
            spawn(async move { work(own).await });
        }
    }

    /// The row has left the screen.
    pub fn forget(&self, id: u32) {
        self.waiting.borrow_mut().retain(|a| a.id != id);
    }
}

async fn work(own: Weak<Thumbs>) {
    // A list that only flies by reads nothing
    glib::timeout_future(Duration::from_millis(60)).await;
    loop {
        let Some(ask) = own.upgrade().and_then(|t| t.waiting.borrow_mut().pop_back()) else { break };
        let begun = Instant::now();
        let id = ask.id;
        let thumb = background(move || read(&ask.path, ask.kind, ask.modified)).await;
        let Some(thumbs) = own.upgrade() else { return };
        if begun.elapsed() > SLOW && !thumbs.is_off.replace(true) {
            thumbs.waiting.borrow_mut().clear();
        }
        thumbs.add(id, thumb);
        (thumbs.ready)(id);
    }
    if let Some(thumbs) = own.upgrade() {
        thumbs.running.set(thumbs.running.get() - 1);
    }
}

fn read(path: &Path, kind: Kind, modified: i64) -> Thumb {
    match kind {
        Kind::Img => Thumb { picture: of_system(path, modified).or_else(|| pictures::load(path, READ).map(|p| p.0)), length: 0.0 },
        Kind::Video => frames::look(path, READ).map_or(Thumb::default(), |l| Thumb { picture: Some(l.picture), length: l.length }),
        _ => Thumb { picture: None, length: media::probe(path).map_or(0.0, |a| a.length) },
    }
}

/// The picture that the system has made before, when it is of this very version of the file.
fn of_system(path: &Path, modified: i64) -> Option<gdk::Texture> {
    let address = glib::filename_to_uri(path, None).ok()?;
    let name = glib::compute_checksum_for_string(glib::ChecksumType::Md5, &address)?;
    let folder = glib::user_cache_dir().join("thumbnails");
    let file = ["normal", "large"].iter().map(|size| folder.join(size).join(format!("{name}.png"))).find(|p| p.exists())?;
    let picture = gdk_pixbuf::Pixbuf::from_file(&file).ok()?;
    if picture.option("tEXt::Thumb::MTime")?.parse::<i64>().ok()? != modified {
        return None;
    }
    let part = (f64::from(READ) / f64::from(picture.width().max(picture.height()))).min(1.0);
    let (wide, high) = ((f64::from(picture.width()) * part) as i32, (f64::from(picture.height()) * part) as i32);
    let small = picture.scale_simple(wide.max(1), high.max(1), gdk_pixbuf::InterpType::Bilinear)?;
    Some(pictures::texture(&small))
}

/// The middle of a picture, filling the whole place.
pub fn fill(picture: &gdk::Texture) -> Option<gdk::Paintable> {
    let (width, height) = (WIDTH as f32, HEIGHT as f32);
    let scale = (width / picture.width() as f32).max(height / picture.height() as f32);
    let (wide, high) = (picture.width() as f32 * scale, picture.height() as f32 * scale);
    let snapshot = gtk::Snapshot::new();
    let place = graphene::Rect::new(0.0, 0.0, width, height);
    snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(place, 4.0));
    snapshot.append_scaled_texture(picture, gsk::ScalingFilter::Trilinear, &graphene::Rect::new((width - wide) / 2.0, (height - high) / 2.0, wide, high));
    snapshot.pop();
    snapshot.to_paintable(Some(&graphene::Size::new(width, height)))
}
