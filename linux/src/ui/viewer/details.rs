//! What a photo, a film or a track tells about itself: one line for the bar, and all of it for the column beside.

use super::super::media::About;
use super::super::player::clock;
use super::super::tools::{bottom, close_button};
use super::super::{App, dialogs, label, media};
use gtk::gdk;
use gtk::prelude::*;
use margib_core::folder::kind_of;
use margib_core::metadata::{self, Rows, place_text};
use margib_core::names::{date_text, display_name, readable, size_text};
use margib_core::naming::Known;
use margib_core::store::{self, TAGS};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::rc::Rc;

#[derive(Default)]
pub struct Facts {
    /// For the bar, without what is not known
    pub line: String,
    pub rows: Rows,
    /// The same for every kind of file
    pub file: Rows,
    pub cover: Option<gdk::Texture>,
    pub place: Option<(f64, f64)>,
    /// What a new name can be made of
    pub known: Known,
}

fn line(parts: &[String]) -> String {
    parts.iter().filter(|p| !p.is_empty()).map(String::as_str).collect::<Vec<_>>().join("  •  ")
}

fn ending(path: &Path) -> String {
    path.extension().unwrap_or_default().to_string_lossy().to_uppercase()
}

/// Without seconds
fn minutes(time: &str) -> String {
    time.chars().take(16).collect()
}

/// Size, time of the change, and the rows about the file itself.
fn file(path: &Path) -> (i64, String, Rows) {
    let (size, changed) = path.metadata().map_or((0, 0), |m| (m.len() as i64, m.mtime()));
    let mut rows = metadata::file(path).unwrap_or_default();
    rows.retain(|r| r.0 != t("Permissions"));
    let folder = path.parent().unwrap_or(path);
    if let Some(tag) = store::tags_in(folder).get(path) {
        rows.push((t("Color tag").into(), t(TAGS[*tag as usize].0).into()));
    }
    rows.push((t("Folder").into(), readable(folder)));
    let changed = date_text(changed);
    (size, if changed.is_empty() { changed } else { tf("modified {0}", &[&changed]) }, rows)
}

/// Reads the disk, so it belongs in the background. `shown` is the size of the picture on the screen.
pub fn of_photo(path: &Path, shown: Option<(i32, i32)>) -> Facts {
    let (size, changed, file) = file(path);
    let photo = metadata::photo(path).unwrap_or_default();
    let (wide, high) = shown.unwrap_or(photo.size);
    let format = if photo.format.is_empty() { ending(path) } else { photo.format.clone() };
    let taken = minutes(&photo.taken);
    let sides = if wide > 0 { format!("{wide} × {high}") } else { String::new() };
    let mut rows = photo.rows;
    if wide > 0 {
        let millions = (f64::from(wide) * f64::from(high) / 1e5).round() / 10.0;
        let millions = margib_core::names::decimal(format!("{millions}"));
        rows.insert(0, (t("Dimensions").into(), if millions == "0" { sides.clone() } else { format!("{sides}, {millions} MP") }));
    }
    let time = if taken.is_empty() { changed } else { tf("taken {0}", &[&taken]) };
    let day = taken.get(..10).unwrap_or_default().to_string();
    Facts { line: line(&[sides, format, size_text(size), time]), rows, file, place: photo.place, known: Known { day, ..Known::default() }, cover: None }
}

/// The same for a film or a track that a player has open.
pub fn of_media(path: &Path, about: &About, is_audio: bool) -> Facts {
    let (size, changed, file) = file(path);
    let length = if about.length > 0.0 { clock(about.length) } else { String::new() };
    let all = |parts: &[&str]| parts.iter().filter(|p| !p.is_empty()).copied().collect::<Vec<_>>().join(", ");
    let flow = about.flow(size);
    let hertz = if about.hertz > 0 { margib_core::names::decimal(format!("{} kHz", f64::from(about.hertz) / 1000.0)) } else { String::new() };
    let codec = if about.audio.is_empty() { ending(path) } else { about.audio.clone() };
    let quality = all(&[&codec, &flow]);
    let track = if about.track > 0 { about.track.to_string() } else { String::new() };
    let (list, line) = if is_audio {
        let list = vec![
            ("Title", about.title.clone()),
            ("Artist", about.artist.clone()),
            ("Album", about.album.clone()),
            ("Year", about.year.clone()),
            ("Track", track),
            ("Genre", about.genre.clone()),
            ("Length", length.clone()),
            ("Quality", quality.clone()),
            ("Frequency", hertz),
        ];
        (list, line(&[about.artist_and_title(), length, quality, size_text(size)]))
    } else {
        let list = vec![
            ("Title", about.title.clone()),
            ("Dimensions", about.dimensions()),
            ("Length", length.clone()),
            ("Frames", about.pictures_per_second()),
            ("Video codec", about.video.clone()),
            ("Sound", all(&[&about.audio, &hertz])),
            ("Data rate", flow),
            ("Recorded", about.recorded.clone()),
            ("Camera or phone", about.camera.clone()),
            ("Languages of the sound", about.voices.join(", ")),
            ("Subtitles inside", about.subtitles.join(", ")),
        ];
        let kind = [ending(path), about.video.clone()].into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join(" ");
        let time = if about.recorded.is_empty() { changed } else { tf("recorded {0}", &[&about.recorded]) };
        (list, line(&[about.dimensions(), length, kind, size_text(size), time]))
    };
    let rows = list.into_iter().filter(|r| !r.1.is_empty()).map(|(name, value)| (t(name).to_string(), value)).collect();
    let known = Known { title: about.title.clone(), artist: about.artist.clone(), track: about.track, day: about.recorded.get(..10).unwrap_or_default().to_string() };
    Facts { line, rows, file, cover: about.cover(), place: about.place, known }
}

/// Of a book or a PDF file with its title, its authors, and how many pages it has when it is open.
pub fn of_book(path: &Path, title: &str, authors: &str, pages: usize) -> Facts {
    let (size, changed, file) = file(path);
    let pages = if pages > 0 { pages.to_string() } else { String::new() };
    let rows = [("Title", title), ("Author", authors), ("Pages|count", &pages)];
    let rows = rows.into_iter().filter(|r| !r.1.is_empty()).map(|(name, value)| (t(name).to_string(), value.to_string())).collect();
    let known = Known { title: title.into(), artist: authors.into(), ..Known::default() };
    Facts { line: line(&[ending(path), size_text(size), changed]), rows, file, known, ..Facts::default() }
}

/// Without a player. None when the file says nothing.
pub fn of(path: &Path) -> Facts {
    match kind_of(path) {
        Kind::Img => of_photo(path, None),
        kind @ (Kind::Video | Kind::Audio) => match media::probe(path) {
            Some(about) => of_media(path, &about, kind == Kind::Audio),
            None => Facts { file: file(path).2, ..Facts::default() },
        },
        _ => Facts { file: file(path).2, ..Facts::default() },
    }
}

fn grid(rows: &Rows, width: i32) -> gtk::Grid {
    let grid = gtk::Grid::builder().column_spacing(10).row_spacing(7).build();
    for (row, (name, value)) in rows.iter().enumerate() {
        let left = label(name, "small");
        left.set_ellipsize(gtk::pango::EllipsizeMode::None);
        left.set_wrap(true);
        left.set_valign(gtk::Align::Start);
        left.set_width_request(84);
        let right = dialogs::text(value);
        right.set_selectable(true);
        right.set_focusable(false);
        right.set_hexpand(true);
        // A width of its own, or the window takes the height that the narrowest text needs
        right.set_width_request(width);
        grid.attach(&left, 0, row as i32, 1, 1);
        grid.attach(&right, 1, row as i32, 1, 1);
    }
    grid
}

/// The place is shown only when somebody asks for it: the screen may be shared with others.
fn place_row(app: &Rc<App>, place: (f64, f64)) -> gtk::Box {
    let row = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).build();
    row.append(&label(t("Location"), "small"));
    let value = label(t("saved in the file"), "");
    row.append(&value);
    let button = gtk::Button::builder().label(t("Show")).css_classes(["button"]).halign(gtk::Align::Start).focus_on_click(false).build();
    let (app, is_shown) = (app.clone(), std::cell::Cell::new(false));
    button.connect_clicked(move |button| {
        let text = place_text(place);
        if is_shown.replace(true) {
            app.window.clipboard().set_text(&text);
            return button.set_label(t("Copied"));
        }
        value.set_text(&text);
        value.set_selectable(true);
        button.set_label(t("Copy"));
    });
    row.append(&button);
    row
}

/// The contents of the column.
pub fn column(app: &Rc<App>, facts: &Facts) -> gtk::Box {
    let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(12).css_classes(["datapage"]).build();
    if let Some(cover) = &facts.cover {
        all.append(&gtk::Image::builder().paintable(cover).pixel_size(150).halign(gtk::Align::Start).build());
    }
    if !facts.rows.is_empty() {
        all.append(&grid(&facts.rows, 128));
    }
    if let Some(place) = facts.place {
        all.append(&place_row(app, place));
    }
    if !facts.file.is_empty() {
        all.append(&label(t("File"), "strong"));
        all.append(&grid(&facts.file, 128));
    }
    all
}

impl App {
    /// The window "Metadata and EXIF".
    pub async fn show_details(self: &Rc<Self>, parent: &gtk::Window, path: &Path) {
        let title = t("Metadata and EXIF…").trim_end_matches('…');
        let (name, own) = (display_name(path), path.to_path_buf());
        let read = self.work(title, t("Reading…"), move |_| own.metadata().map(|_| of(&own)).map_err(Into::into)).await;
        let Some(mut facts) = read else { return };
        let mut rows = vec![(t("Name").to_string(), name.clone())];
        rows.append(&mut facts.file);
        rows.append(&mut facts.rows);
        let (window, content) = dialogs::frame(parent, &format!("{title} — {name}"), 620);
        content.append(&grid(&rows, 430));
        if let Some(place) = facts.place {
            content.append(&place_row(self, place));
        }
        let close = close_button(&window);
        close.set_css_classes(&["primary"]);
        content.append(&bottom(&label("", "small"), &[&close]));
        // Before the window appears, or the first text is selected
        close.grab_focus();
        window.present();
    }
}
