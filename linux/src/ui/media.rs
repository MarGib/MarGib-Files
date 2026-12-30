//! What a film or a track tells about itself: sizes, codecs, and what somebody has written into it.

use super::playback::prepare;
use gst::prelude::*;
use gst::tags;
use gtk::prelude::TextureExt;
use gtk::{gdk, glib};
use margib_core::metadata::clean;
use margib_core::text::{LANGUAGES, tf};
use std::path::Path;

const LARGEST_COVER: usize = 10 << 20;

#[derive(Default, Clone)]
pub struct About {
    pub length: f64,
    pub size: (i32, i32),
    /// Pictures in a second
    pub rate: f64,
    pub video: String,
    pub audio: String,
    /// Bits in a second, as the file says
    pub bits: u32,
    pub hertz: i32,
    pub channels: i32,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub year: String,
    pub track: u32,
    pub genre: String,
    /// "2026-07-14 20:31", on the clock that the file has
    pub recorded: String,
    pub camera: String,
    pub place: Option<(f64, f64)>,
    pub voices: Vec<String>,
    pub subtitles: Vec<String>,
    pub cover: Option<glib::Bytes>,
}

fn text<'a, T: tags::Tag<'a, TagType = &'a str>>(list: &'a gst::TagListRef) -> String {
    list.get::<T>().map(|v| clean(v.get())).unwrap_or_default()
}

/// The names that people know, instead of the long ones of the system.
fn codec(name: &str) -> String {
    const KNOWN: [(&str, &str); 17] = [
        ("H.265", "HEVC"),
        ("HEVC", "HEVC"),
        ("H.264", "H.264"),
        ("AVC", "H.264"),
        ("VP9", "VP9"),
        ("VP8", "VP8"),
        ("AV1", "AV1"),
        ("Layer 3", "MP3"),
        ("MP3", "MP3"),
        ("AAC", "AAC"),
        ("FLAC", "FLAC"),
        ("Vorbis", "Vorbis"),
        ("Opus", "Opus"),
        ("Apple Lossless", "ALAC"),
        ("Windows Media Audio", "WMA"),
        ("PCM", "PCM"),
        ("ProRes", "ProRes"),
    ];
    KNOWN.iter().find(|k| name.contains(k.0)).map_or_else(|| clean(name.split(" (").next().unwrap_or(name)), |k| k.1.to_string())
}

fn stream(film: &gst::Element, kind: &str, n: i32) -> Option<gst::TagList> {
    film.emit_by_name::<Option<gst::TagList>>(&format!("get-{kind}-tags"), &[&n])
}

fn languages(film: &gst::Element, kind: &str) -> Vec<String> {
    let mut found: Vec<String> = (0..film.property::<i32>(&format!("n-{kind}")))
        .filter_map(|n| Some(stream(film, kind, n)?.get::<tags::LanguageCode>()?.get().to_string()))
        .filter(|code| !code.is_empty() && code != "und")
        .map(|code| LANGUAGES.iter().find(|l| code.starts_with(l.0)).map_or_else(|| code.to_uppercase(), |l| l.1.to_string()))
        .collect();
    found.dedup();
    found
}

fn shape(film: &gst::Element, kind: &str) -> Option<gst::Structure> {
    let pad = film.emit_by_name::<Option<gst::Pad>>(&format!("get-{kind}-pad"), &[&0i32])?;
    pad.current_caps()?.structure(0).map(|s| s.to_owned())
}

/// From a player that has the file open. `all` is what it has told until now.
pub fn read(film: &gst::Element, all: &gst::TagListRef, length: f64) -> About {
    let mut about = About { length, voices: languages(film, "audio"), subtitles: languages(film, "text"), ..About::default() };
    if let Some(shape) = shape(film, "video") {
        let part = |name: &str| shape.get::<i32>(name).unwrap_or(0);
        about.size = (part("width"), part("height"));
        if let Ok(ratio) = shape.get::<gst::Fraction>("pixel-aspect-ratio").map(|r| f64::from(r.numer()) / f64::from(r.denom().max(1)))
            && ratio > 0.0
        {
            about.size.0 = (f64::from(about.size.0) * ratio).round() as i32;
        }
        about.rate = shape.get::<gst::Fraction>("framerate").map_or(0.0, |r| f64::from(r.numer()) / f64::from(r.denom().max(1)));
    }
    if let Some(shape) = shape(film, "audio") {
        (about.hertz, about.channels) = (shape.get("rate").unwrap_or(0), shape.get("channels").unwrap_or(0));
    }
    let own: Vec<gst::TagList> = ["video", "audio"].iter().filter_map(|kind| stream(film, kind, 0)).collect();
    for list in own.iter().map(|l| &**l).chain([all]) {
        let take = |place: &mut String, found: String| {
            if place.is_empty() {
                *place = found;
            }
        };
        take(&mut about.video, codec(&text::<tags::VideoCodec>(list)));
        take(&mut about.audio, codec(&text::<tags::AudioCodec>(list)));
        take(&mut about.title, text::<tags::Title>(list));
        take(&mut about.artist, text::<tags::Artist>(list));
        take(&mut about.album, text::<tags::Album>(list));
        take(&mut about.genre, text::<tags::Genre>(list));
        let camera = [text::<tags::DeviceManufacturer>(list), text::<tags::DeviceModel>(list)];
        // Many models begin with the name of their maker
        take(&mut about.camera, if camera[1].starts_with(&camera[0]) { camera[1].clone() } else { camera.join(" ").trim().to_string() });
        if let Some(time) = list.get::<tags::DateTime>().map(|v| v.get()) {
            let (year, month, day) = (time.year(), time.month(), time.day());
            take(&mut about.year, year.to_string());
            if let (Some(month), Some(day), Some(hour), Some(minute)) = (month, day, time.hour(), time.minute()) {
                take(&mut about.recorded, format!("{year}-{month:02}-{day:02} {hour:02}:{minute:02}"));
            }
        }
        if about.track == 0 {
            about.track = list.get::<tags::TrackNumber>().map_or(0, |v| v.get());
        }
        if about.cover.is_none() {
            let picture = list.get::<tags::Image>().and_then(|v| v.get().buffer_owned());
            let bytes = picture.filter(|b| b.size() < LARGEST_COVER).and_then(|b| b.into_mapped_buffer_readable().ok());
            about.cover = bytes.map(|b| glib::Bytes::from(b.as_slice()));
        }
        if about.place.is_none()
            && let (Some(north), Some(east)) = (list.get::<tags::GeoLocationLatitude>(), list.get::<tags::GeoLocationLongitude>())
        {
            about.place = Some((north.get(), east.get()));
        }
        if let Some(turn) = list.generic("image-orientation").and_then(|v| v.get::<String>().ok())
            && (turn.ends_with("90") || turn.ends_with("270"))
            && about.size.0 > about.size.1
        {
            about.size = (about.size.1, about.size.0);
        }
    }
    let bits = |list: &gst::TagList| list.get::<tags::Bitrate>().map(|v| v.get()).or_else(|| list.get::<tags::NominalBitrate>().map(|v| v.get())).unwrap_or(0);
    about.bits = own.iter().map(bits).sum();
    about
}

/// Opens a file only to read what it is. Waits for the disk, so it belongs in the background.
pub fn probe(path: &Path) -> Option<About> {
    const WAIT: gst::ClockTime = gst::ClockTime::from_seconds(5);
    prepare().ok()?;
    let film = gst::ElementFactory::make("playbin").build().ok()?;
    film.set_property("uri", glib::filename_to_uri(path, None).ok()?);
    for sink in ["video-sink", "audio-sink"] {
        film.set_property(sink, gst::ElementFactory::make("fakesink").build().ok()?);
    }
    film.set_property_from_str("flags", "video+audio+force-sw-decoders");
    let mut all = gst::TagList::new();
    let is_open = film.set_state(gst::State::Paused).is_ok() && {
        let bus = film.bus()?;
        let wanted = [gst::MessageType::AsyncDone, gst::MessageType::Error, gst::MessageType::Tag];
        loop {
            match bus.timed_pop_filtered(WAIT, &wanted) {
                Some(message) => match message.view() {
                    gst::MessageView::Tag(tag) => all = all.merge(&tag.tags(), gst::TagMergeMode::Append),
                    gst::MessageView::AsyncDone(_) => break true,
                    _ => break false,
                },
                None => break false,
            }
        }
    };
    let about = is_open.then(|| read(&film, &all, film.query_duration::<gst::ClockTime>().map_or(0.0, |t| t.seconds_f64())));
    let _ = film.set_state(gst::State::Null);
    about
}

impl About {
    /// "1920 × 1080"
    pub fn dimensions(&self) -> String {
        if self.size.0 > 0 { format!("{} × {}", self.size.0, self.size.1) } else { String::new() }
    }

    /// Bits in a second. When the file does not say it, they follow from its size.
    pub fn flow(&self, bytes: i64) -> String {
        let bits = if self.bits > 0 { f64::from(self.bits) } else { bytes as f64 * 8.0 / self.length.max(1.0) };
        if self.length <= 0.0 && self.bits == 0 {
            String::new()
        } else if bits >= 1e6 {
            margib_core::names::decimal(format!("{:.1} Mb/s", bits / 1e6))
        } else {
            format!("{:.0} kb/s", bits / 1e3)
        }
    }

    pub fn artist_and_title(&self) -> String {
        [&self.artist, &self.title].into_iter().filter(|p| !p.is_empty()).cloned().collect::<Vec<_>>().join(" – ")
    }

    pub fn cover(&self) -> Option<gdk::Texture> {
        gdk::Texture::from_bytes(self.cover.as_ref()?).ok().filter(|t| t.width() <= 8000 && t.height() <= 8000)
    }

    pub fn pictures_per_second(&self) -> String {
        if self.rate <= 0.0 { String::new() } else { tf("{0} per second", &[&margib_core::names::decimal(format!("{}", (self.rate * 100.0).round() / 100.0))]) }
    }
}
