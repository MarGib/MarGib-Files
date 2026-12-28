//! Single pictures of a film: for the preview, and above the time slider of the player.

use super::label;
use super::playback::prepare;
use super::player::clock;
use gst::prelude::*;
use gtk::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::Cancel;
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// A film that is only looked into. Everything here waits for the file, so it belongs in the background.
struct Frames {
    film: gst::Element,
    way: gst::Bin,
    sink: gst::Element,
}

impl Frames {
    const WAIT: gst::ClockTime = gst::ClockTime::from_seconds(5);

    fn open(path: &Path, width: i32) -> Option<Frames> {
        prepare().ok()?;
        // As the camera was held, and without the graphics card, which the player may need for itself
        let way =
            format!("videoconvert ! videoflip video-direction=auto ! videoscale ! appsink name=frame sync=false caps=video/x-raw,format=RGB,width={width},pixel-aspect-ratio=1/1");
        let way = gst::parse::bin_from_description(&way, true).ok()?;
        let sink = way.by_name("frame")?;
        let film = gst::ElementFactory::make("playbin").build().ok()?;
        film.set_property("uri", glib::filename_to_uri(path, None).ok()?);
        film.set_property("video-sink", &way);
        film.set_property_from_str("flags", "video+force-sw-decoders");
        // Decoders with many threads take in many pictures before they give one, and here only one is wanted
        film.connect("deep-element-added", false, |values| {
            let element = values.get(2)?.get::<gst::Element>().ok()?;
            if element.find_property("max-threads").is_some() {
                element.set_property_from_str("max-threads", "1");
            }
            None
        });
        let frames = Frames { film, way, sink };
        frames.film.set_state(gst::State::Paused).ok()?;
        frames.wait().then_some(frames)
    }

    fn wait(&self) -> bool {
        let answer = self.film.bus().and_then(|b| b.timed_pop_filtered(Self::WAIT, &[gst::MessageType::AsyncDone, gst::MessageType::Error]));
        answer.is_some_and(|m| m.type_() == gst::MessageType::AsyncDone)
    }

    fn length(&self) -> f64 {
        self.film.query_duration::<gst::ClockTime>().map_or(0.0, |t| t.seconds_f64())
    }

    /// How large the pictures of the film are, turned as the shown one is.
    fn size(&self, shown: &gdk::Texture) -> Option<(i32, i32)> {
        let caps = self.way.static_pad("sink")?.current_caps()?;
        let shape = caps.structure(0)?;
        let (width, height) = (shape.get::<i32>("width").ok()?, shape.get::<i32>("height").ok()?);
        let is_turned = (width > height) != (shown.width() > shown.height()) && width != height;
        Some(if is_turned { (height, width) } else { (width, height) })
    }

    /// The nearest picture that can be shown without decoding those before it.
    fn at(&self, seconds: f64) -> Option<gdk::Texture> {
        let how = gst::SeekFlags::FLUSH | gst::SeekFlags::KEY_UNIT | gst::SeekFlags::SNAP_NEAREST | gst::SeekFlags::TRICKMODE | gst::SeekFlags::TRICKMODE_KEY_UNITS;
        // A film that cannot be sought still has its first picture
        if seconds > 0.0 && self.film.seek_simple(how, gst::ClockTime::from_seconds_f64(seconds)).is_ok() && !self.wait() {
            return None;
        }
        let sample = self.sink.property::<Option<gst::Sample>>("last-sample")?;
        let shape = sample.caps()?.structure(0)?;
        let (width, height) = (shape.get::<i32>("width").ok()?, shape.get::<i32>("height").ok()?);
        let bytes = glib::Bytes::from(sample.buffer()?.map_readable().ok()?.as_slice());
        let row = (width as usize * 3).next_multiple_of(4);
        (bytes.len() >= row * height as usize).then(|| gdk::MemoryTexture::new(width, height, gdk::MemoryFormat::R8g8b8, &bytes, row).upcast())
    }
}

impl Drop for Frames {
    fn drop(&mut self) {
        let _ = self.film.set_state(gst::State::Null);
    }
}

/// What the preview shows of a film.
pub struct Look {
    pub picture: gdk::Texture,
    pub size: Option<(i32, i32)>,
    /// In seconds, 0 when nobody knows
    pub length: f64,
}

/// A picture that tells what the film is about: not from its beginning, which is often black.
pub fn look(path: &Path, width: i32) -> Option<Look> {
    let film = Frames::open(path, width)?;
    let length = film.length();
    let picture = film.at((length * 0.1).min(60.0))?;
    Some(Look { size: film.size(&picture), picture, length })
}

/// The picture above the time slider. It shows itself when it is ready, so the pointer never waits for it.
pub struct Still {
    pub root: gtk::Box,
    picture: gtk::Picture,
    time: gtk::Label,
    /// To the thread that reads the film, while the pointer is over the slider
    asks: RefCell<Option<(mpsc::Sender<f64>, Cancel)>>,
}

/// The whole picture in the middle of a box, sharp also on a screen with small points.
fn in_box(frame: &gdk::Texture, width: f32, height: f32) -> Option<gdk::Paintable> {
    let (own_width, own_height) = (frame.width() as f32, frame.height() as f32);
    let scale = (width / own_width).min(height / own_height);
    let (wide, high) = (own_width * scale, own_height * scale);
    let snapshot = gtk::Snapshot::new();
    snapshot.append_scaled_texture(frame, gsk::ScalingFilter::Trilinear, &graphene::Rect::new((width - wide) / 2.0, (height - high) / 2.0, wide, high));
    snapshot.to_paintable(Some(&graphene::Size::new(width, height)))
}

impl Still {
    /// Pictures that follow each other faster than this only heat the processor
    const PACE: Duration = Duration::from_millis(50);
    const WIDTH: i32 = 176;
    const HEIGHT: i32 = 99;

    pub fn new() -> Self {
        let root = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["still"]).halign(gtk::Align::Start).valign(gtk::Align::End);
        let still = Still {
            root: root.can_target(false).visible(false).build(),
            picture: gtk::Picture::builder().content_fit(gtk::ContentFit::Contain).width_request(Self::WIDTH).height_request(Self::HEIGHT).build(),
            time: label("", "clock"),
            asks: RefCell::default(),
        };
        still.time.set_halign(gtk::Align::Center);
        still.root.append(&still.picture);
        still.root.append(&still.time);
        still
    }

    /// `middle` is the place of the pointer in what the picture lies on, `room` how wide that is.
    pub fn show(&self, path: &Path, seconds: f64, middle: f64, room: i32) {
        self.time.set_text(&clock(seconds));
        let wide = Self::WIDTH + 12;
        self.root.set_margin_start((middle as i32 - wide / 2).min(room - wide - 4).max(4));
        let mut asks = self.asks.borrow_mut();
        let _ = asks.get_or_insert_with(|| self.read(path.to_path_buf())).0.send(seconds);
    }

    pub fn hide(&self) {
        // The thread ends with it, and so does the film
        if let Some((_, left)) = self.asks.take() {
            left.cancel();
        }
        self.root.set_visible(false);
        self.picture.set_paintable(None::<&gdk::Paintable>);
    }

    fn read(&self, path: PathBuf) -> (mpsc::Sender<f64>, Cancel) {
        let (asks, waiting) = mpsc::channel::<f64>();
        let left = Cancel::default();
        let own = left.clone();
        let (root, picture) = (glib::SendWeakRef::from(self.root.downgrade()), glib::SendWeakRef::from(self.picture.downgrade()));
        std::thread::spawn(move || {
            let Some(film) = Frames::open(&path, Self::WIDTH * 2) else { return };
            let mut last = Instant::now() - Self::PACE;
            while let Ok(first) = waiting.recv() {
                std::thread::sleep(Self::PACE.saturating_sub(last.elapsed()));
                last = Instant::now();
                // Places the pointer has already left are not worth the work
                let seconds = waiting.try_iter().last().unwrap_or(first);
                let Some(frame) = Some(seconds).filter(|_| !left.is_set()).and_then(|s| film.at(s)) else { continue };
                let (root, picture, left) = (root.clone(), picture.clone(), left.clone());
                glib::MainContext::default().invoke(move || {
                    if let (Some(root), Some(picture), false) = (root.upgrade(), picture.upgrade(), left.is_set()) {
                        picture.set_paintable(in_box(&frame, Self::WIDTH as f32, Self::HEIGHT as f32).as_ref());
                        root.set_visible(true);
                    }
                });
            }
        });
        (asks, own)
    }
}
