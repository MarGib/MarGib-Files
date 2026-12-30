//! Plays a film or a sound with the codecs of the system (GStreamer).

use super::media::{self, About};
use gst::prelude::*;
use gtk::gdk;
use margib_core::spectrum::WINDOW;
use std::cell::{Cell, RefCell};
use std::path::Path;
use std::rc::Rc;
use std::sync::{Arc, Mutex, mpsc};

const FILM: &str = "video+audio+deinterlace";

pub enum Event {
    /// The file is open and its first picture is there.
    Ready,
    Ended,
    /// It cannot be played: a missing codec, if that is known, and what the system says about it.
    Failed {
        codec: String,
        /// Of the error, the same in every language
        code: String,
        reason: String,
    },
    /// A film without sound, because the named codec is missing.
    Silent(String),
}

/// The last samples that were heard, both sides together.
#[derive(Default)]
pub struct Heard {
    pub samples: Vec<f32>,
    pub rate: f32,
}

/// The name of the message with the length
const LENGTH: &str = "length";

type Act = Box<dyn FnOnce(&gst::Element) + Send>;

pub struct Playback {
    bin: gst::Element,
    /// The thread that does everything that may wait for the file
    acts: mpsc::Sender<Act>,
    volume: gst::Element,
    paintable: Option<gdk::Paintable>,
    pub heard: Arc<Mutex<Heard>>,
    watch: RefCell<Option<gst::bus::BusWatchGuard>>,
    is_audio: bool,
    is_ready: Cell<bool>,
    is_over: Cell<bool>,
    is_on: Cell<bool>,
    /// Without the graphics card, after it has failed
    is_software: Cell<bool>,
    has_text: Cell<bool>,
    length: Cell<f64>,
    speed: Cell<f64>,
    /// A place to go to that still waits, because the way to the previous one is not over
    wanted: Cell<Option<(f64, bool)>>,
    seeking: Cell<Option<f64>>,
    /// Quarters of a turn: from the file, and from the user
    turned: Cell<(i32, i32)>,
    is_mirrored: Cell<bool>,
    missing: RefCell<Vec<(bool, String)>>,
    /// All that the file has told about itself
    tags: RefCell<gst::TagList>,
    /// The address after a change of the name
    moved: RefCell<Option<gtk::glib::GString>>,
}

/// Slow the first time, when the system lists its codecs, so it is called in the background.
pub fn prepare() -> Result<(), gtk::glib::Error> {
    gst::init()
}

/// Packages of Ubuntu with codecs that are not installed.
pub fn missing_packages() -> Vec<&'static str> {
    const ALL: [(&str, &str); 7] = [
        ("playback", "gstreamer1.0-plugins-base"),
        ("isomp4", "gstreamer1.0-plugins-good"),
        ("videoparsersbad", "gstreamer1.0-plugins-bad"),
        ("asf", "gstreamer1.0-plugins-ugly"),
        ("libav", "gstreamer1.0-libav"),
        ("opengl", "gstreamer1.0-gl"),
        ("pango", "gstreamer1.0-x"),
    ];
    ALL.iter().filter(|(plugin, _)| gst::Registry::get().find_plugin(plugin).is_none()).map(|p| p.1).collect()
}

fn text_of(element: &gst::Element, signal: &str, index: i32) -> Option<gst::TagList> {
    element.emit_by_name::<Option<gst::TagList>>(signal, &[&index])
}

impl Playback {
    pub fn new(path: &Path, is_audio: bool, on_event: impl Fn(Event) + 'static) -> Result<Rc<Self>, gtk::glib::Error> {
        let failed = |e: gtk::glib::BoolError| gtk::glib::Error::new(gst::CoreError::MissingPlugin, &e.message);
        let make = |name: &str| gst::ElementFactory::make(name).build().map_err(failed);
        let bin = make("playbin")?;
        bin.set_property("uri", gtk::glib::filename_to_uri(path, None)?);

        // Sound also goes to the moving bars, before the volume is changed
        let bars = "tee name=all all. ! queue leaky=downstream ! audioconvert ! appsink name=bars caps=audio/x-raw,format=F32LE,channels=1 max-buffers=8 drop=true async=false all. ! queue !";
        let way = format!("audioconvert ! audioresample ! {} volume name=volume ! autoaudiosink", if is_audio { bars } else { "" });
        let sound = gst::parse::bin_from_description(&way, true)?;
        let volume = sound.by_name("volume").expect("It is in the description");
        let heard = Arc::<Mutex<Heard>>::default();
        if let Some(sink) = sound.by_name("bars").and_downcast::<gst_app::AppSink>() {
            let heard = heard.clone();
            let take = move |sink: &gst_app::AppSink| {
                let sample = sink.pull_sample().map_err(|_| gst::FlowError::Eos)?;
                let rate = sample.caps().and_then(|c| c.structure(0)?.get::<i32>("rate").ok()).unwrap_or(48_000);
                if let (Some(Ok(data)), Ok(mut heard)) = (sample.buffer().map(|b| b.map_readable()), heard.lock()) {
                    heard.rate = rate as f32;
                    heard.samples.extend(data.as_chunks().0.iter().map(|b| f32::from_le_bytes(*b)));
                    let extra = heard.samples.len().saturating_sub(WINDOW);
                    heard.samples.drain(..extra);
                }
                Ok(gst::FlowSuccess::Ok)
            };
            sink.set_callbacks(gst_app::AppSinkCallbacks::builder().new_sample(take).build());
        }
        bin.set_property("audio-sink", &sound);
        // Keeps the voices as they are when the speed changes
        bin.set_property("audio-filter", make("scaletempo")?);

        let mut paintable = None;
        if is_audio {
            bin.set_property_from_str("flags", "audio");
        } else {
            gstgtk4::plugin_register_static().map_err(failed)?;
            let sink = make("gtk4paintablesink")?;
            let picture = sink.property::<gdk::Paintable>("paintable");
            if picture.property::<Option<gdk::GLContext>>("gl-context").is_some() {
                bin.set_property("video-sink", gst::ElementFactory::make("glsinkbin").property("sink", &sink).build().map_err(failed)?);
            } else {
                bin.set_property("video-sink", &sink);
            }
            paintable = Some(picture);
            bin.set_property_from_str("flags", FILM);
        }

        let (acts, waiting) = mpsc::channel::<Act>();
        let own = bin.clone();
        std::thread::spawn(move || waiting.into_iter().for_each(|act| act(&own)));
        let playback = Rc::new(Playback {
            bin,
            acts,
            volume,
            paintable,
            heard,
            watch: RefCell::default(),
            is_audio,
            is_ready: Cell::new(false),
            is_over: Cell::new(false),
            is_on: Cell::default(),
            is_software: Cell::default(),
            has_text: Cell::default(),
            length: Cell::default(),
            speed: Cell::new(1.0),
            wanted: Cell::default(),
            seeking: Cell::default(),
            turned: Cell::default(),
            is_mirrored: Cell::default(),
            missing: RefCell::default(),
            tags: RefCell::new(gst::TagList::new()),
            moved: RefCell::default(),
        });
        let own = Rc::downgrade(&playback);
        let watch = playback.bin.bus().expect("A player has a bus").add_watch_local(move |_, message| {
            let Some(own) = own.upgrade() else { return gtk::glib::ControlFlow::Break };
            if let Some(event) = own.read(message) {
                on_event(event);
            }
            gtk::glib::ControlFlow::Continue
        });
        *playback.watch.borrow_mut() = watch.ok();
        playback.set_state(gst::State::Paused);
        Ok(playback)
    }

    /// Does something that may wait for the file, in the thread of the player and in the same order.
    /// In the window a server that has become silent would stop everything.
    fn act(&self, act: impl FnOnce(&gst::Element) + Send + 'static) {
        let _ = self.acts.send(Box::new(act));
    }

    /// The question goes down to the file. The answer comes back as a message.
    fn ask_length(&self) {
        self.act(|bin| {
            let length = bin.query_duration::<gst::ClockTime>().map_or(0.0, |t| t.seconds_f64());
            let answer = gst::Structure::builder(LENGTH).field("seconds", length).build();
            let _ = bin.post_message(gst::message::Application::builder(answer).src(bin).build());
        });
    }

    fn set_state(&self, state: gst::State) {
        self.act(move |bin| {
            // What went wrong comes with the messages
            let _ = bin.set_state(state);
        });
    }

    fn read(&self, message: &gst::Message) -> Option<Event> {
        use gst::MessageView;
        if self.is_over.get() {
            return None;
        }
        match message.view() {
            MessageView::Eos(_) => Some(Event::Ended),
            MessageView::Error(error) => {
                if self.can_do_without_card() {
                    return None;
                }
                let error = error.error();
                let code = format!("{}-{}", error.domain().as_str().trim_end_matches("-error-quark"), error.code());
                Some(self.fail(code, error.message().to_string()))
            }
            MessageView::Element(element) => {
                let missing = element.structure().filter(|s| s.name() == "missing-plugin")?;
                let is_sound = missing.get::<gst::Caps>("detail").is_ok_and(|c| c.structure(0).is_some_and(|s| s.name().starts_with("audio/")));
                self.missing.borrow_mut().push((is_sound, missing.get::<String>("name").unwrap_or_default().trim_end_matches(" decoder").to_string()));
                None
            }
            MessageView::Tag(tag) => {
                let tags = tag.tags();
                if let Some(turn) = tags.generic("image-orientation").and_then(|v| v.get::<String>().ok()) {
                    let quarters = turn.rsplit('-').next().and_then(|t| t.parse::<i32>().ok()).unwrap_or(0) / 90;
                    self.is_mirrored.set(turn.starts_with("flip"));
                    self.turned.set((quarters, self.turned.get().1));
                }
                let all = self.tags.borrow().merge(&tags, gst::TagMergeMode::Append);
                self.tags.replace(all);
                None
            }
            MessageView::DurationChanged(_) if self.is_ready.get() => {
                self.ask_length();
                None
            }
            // It is ready when the length is known too
            MessageView::AsyncDone(_) if !self.is_ready.get() => {
                self.ask_length();
                None
            }
            MessageView::Application(answer) => {
                self.length.set(answer.structure().filter(|s| s.name() == LENGTH)?.get("seconds").ok()?);
                if self.is_ready.replace(true) {
                    return None;
                }
                let missing = self.missing.borrow();
                let codec = |sound: bool| missing.iter().find(|m| m.0 == sound).map(|m| m.1.clone());
                if !self.is_audio && self.bin.property::<i32>("n-video") == 0 && codec(false).is_some() {
                    drop(missing);
                    return Some(self.fail(String::new(), String::new()));
                }
                let silent = codec(true).filter(|_| self.bin.property::<i32>("n-audio") == 0);
                Some(silent.map_or(Event::Ready, Event::Silent))
            }
            MessageView::AsyncDone(_) => {
                self.seeking.set(None);
                if let Some((seconds, exactly)) = self.wanted.take() {
                    self.go(seconds, exactly);
                }
                None
            }
            _ => None,
        }
    }

    /// A graphics card may refuse a film that the processor can still play. The film goes on from the same place.
    fn can_do_without_card(&self) -> bool {
        if self.is_audio || !self.missing.borrow().is_empty() || self.is_software.replace(true) {
            return false;
        }
        let place = self.position();
        let flags = self.flags();
        let moved = self.moved.take();
        self.act(move |bin| {
            let _ = bin.set_state(gst::State::Null);
            if let Some(address) = moved {
                bin.set_property("uri", address);
            }
            bin.set_property_from_str("flags", &flags);
        });
        self.seeking.set(None);
        self.wanted.set(self.is_ready.get().then_some((place, true)));
        self.set_state(if self.is_on.get() { gst::State::Playing } else { gst::State::Paused });
        true
    }

    fn flags(&self) -> String {
        let more = [(self.has_text.get(), "+text"), (self.is_software.get(), "+force-sw-decoders")];
        let more: String = more.iter().filter(|m| m.0).map(|m| m.1).collect();
        format!("{FILM}{more}")
    }

    fn fail(&self, code: String, reason: String) -> Event {
        self.is_over.set(true);
        self.set_state(gst::State::Null);
        let missing = self.missing.borrow();
        let codec = missing.iter().find(|m| m.0 == self.is_audio).or(missing.first()).map(|m| m.1.clone()).unwrap_or_default();
        Event::Failed { codec, code, reason }
    }

    pub fn about(&self) -> About {
        media::read(&self.bin, &self.tags.borrow(), self.length.get())
    }

    /// The open file goes on under its new name. It is needed only when the file has to be opened again: a player that
    /// gets an address while it plays would play it as the next one.
    pub fn set_path(&self, path: &Path) {
        self.moved.replace(gtk::glib::filename_to_uri(path, None).ok());
    }

    pub fn paintable(&self) -> Option<&gdk::Paintable> {
        self.paintable.as_ref()
    }

    pub fn is_ready(&self) -> bool {
        self.is_ready.get() && !self.is_over.get()
    }

    pub fn play(&self, on: bool) {
        if !self.is_over.get() {
            self.is_on.set(on);
            self.set_state(if on { gst::State::Playing } else { gst::State::Paused });
        }
    }

    /// In seconds; 0 until it is known.
    pub fn duration(&self) -> f64 {
        self.length.get()
    }

    /// In seconds. While the picture is still on its way to a new place, that place.
    pub fn position(&self) -> f64 {
        let going = self.wanted.get().map(|w| w.0).or(self.seeking.get());
        going.or_else(|| self.bin.query_position::<gst::ClockTime>().map(|t| t.seconds_f64())).unwrap_or(0.0)
    }

    /// Not exactly means: to the nearest picture that can be shown at once.
    pub fn go(&self, seconds: f64, exactly: bool) {
        if !self.is_ready() {
            return;
        }
        if self.seeking.get().is_some() {
            return self.wanted.set(Some((seconds, exactly)));
        }
        let how = if exactly || self.is_audio { gst::SeekFlags::ACCURATE } else { gst::SeekFlags::KEY_UNIT | gst::SeekFlags::SNAP_NEAREST };
        let to = gst::ClockTime::from_seconds_f64(seconds.max(0.0));
        let speed = self.speed.get();
        self.seeking.set(Some(seconds));
        self.act(move |bin| {
            if bin.seek(speed, gst::SeekFlags::FLUSH | how, gst::SeekType::Set, to, gst::SeekType::None, gst::ClockTime::NONE).is_err() {
                // Otherwise the player would wait for the end of it
                let _ = bin.post_message(gst::message::AsyncDone::builder().src(bin).build());
            }
        });
    }

    pub fn set_speed(&self, speed: f64) {
        if self.speed.replace(speed) != speed {
            self.go(self.position(), true);
        }
    }

    pub fn set_volume(&self, volume: f64, is_muted: bool) {
        self.volume.set_property("volume", volume);
        self.volume.set_property("mute", is_muted);
    }

    /// Turns the picture right by quarters.
    pub fn turn(&self, quarters: i32) {
        use gstgtk4::Orientation::*;
        let (own, more) = self.turned.get();
        self.turned.set((own, (more + quarters).rem_euclid(4)));
        let all = if self.is_mirrored.get() { [FlipRotate0, FlipRotate90, FlipRotate180, FlipRotate270] } else { [Rotate0, Rotate90, Rotate180, Rotate270] };
        if let Some(paintable) = &self.paintable {
            paintable.set_property("orientation", all[(own + more + quarters).rem_euclid(4) as usize]);
        }
    }

    /// Languages of the sound or, without `sound`, of the subtitles inside the film: code and title.
    pub fn languages(&self, sound: bool) -> Vec<(String, String)> {
        let (count, signal) = if sound { ("n-audio", "get-audio-tags") } else { ("n-text", "get-text-tags") };
        (0..self.bin.property::<i32>(count))
            .map(|i| {
                let tags = text_of(&self.bin, signal, i);
                let code = tags.as_ref().and_then(|t| Some(t.get::<gst::tags::LanguageCode>()?.get().to_string()));
                let title = tags.as_ref().and_then(|t| Some(t.get::<gst::tags::Title>()?.get().to_string()));
                (code.unwrap_or_default(), title.unwrap_or_default())
            })
            .collect()
    }

    pub fn voice(&self) -> i32 {
        self.bin.property("current-audio")
    }

    pub fn set_voice(&self, index: i32) {
        self.bin.set_property("current-audio", index);
    }

    /// Shows subtitles that are inside the film.
    pub fn show_inside(&self, index: Option<i32>) {
        if let Some(index) = index {
            self.bin.set_property("current-text", index);
        }
        self.has_text.set(index.is_some());
        self.bin.set_property_from_str("flags", &self.flags());
    }

    pub fn set_inside_look(&self, size: f64, later: f64) {
        self.bin.set_property("subtitle-font-desc", format!("Sans Semi-Bold {}", size * 0.6));
        self.bin.set_property("text-offset", (later * 1e9) as i64);
    }
}

impl Drop for Playback {
    fn drop(&mut self) {
        self.set_state(gst::State::Null);
    }
}
