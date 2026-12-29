//! The pane on the right that shows the selected file. Files are read in the background, and only as much as is shown.

use super::commands::look_key;
use super::pictures::{self, Pdf};
use super::player::clock;
use super::style::{blocking, spawn};
use super::{App, addons, frames, label, memory};
use gtk::prelude::*;
use gtk::{gdk, gdk_pixbuf, gio, glib};
use margib_core::disks::is_near;
use margib_core::documents::Rtf;
use margib_core::folder::kind_of;
use margib_core::names::{date_text, readable, size_text};
use margib_core::text::{language, t, tf};
use margib_core::textfile;
use margib_core::theme::Kind;
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

const LARGEST_PICTURE: i32 = 560;
/// Larger pictures of a server are fetched only with Space
const LARGEST_FROM_SERVER: i64 = 5 << 20;
const TEXT_BYTES: u64 = 16 << 10;

/// What the table says about a file. A fact that is not known takes its line away.
const FACTS: [&str; 6] = ["Kind", "Size", "Dimensions", "Duration", "Created", "Modified"];
type Facts = [Option<String>; FACTS.len()];

pub struct Preview {
    pub root: gtk::Box,
    title: gtk::Label,
    facts: gtk::Grid,
    picture: gtk::Picture,
    text: gtk::Label,
    scroll: gtk::ScrolledWindow,
    load: Cell<u32>,
}

impl Default for Preview {
    fn default() -> Self {
        let title = gtk::Label::builder().xalign(0.0).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).css_classes(["filename"]).build();
        // Long names wrap instead of making the pane wider
        title.set_max_width_chars(1);
        let text = gtk::Label::builder().xalign(0.0).yalign(0.0).selectable(false).css_classes(["previewtext"]).build();
        let facts = gtk::Grid::builder().column_spacing(12).row_spacing(4).build();
        for row in 0..FACTS.len() as i32 {
            facts.attach(&label("", "small"), 0, row, 1, 1);
            facts.attach(&label("", "value"), 1, row, 1, 1);
        }
        let preview = Preview {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "preview"]).spacing(8).build(),
            title,
            facts,
            picture: gtk::Picture::builder().content_fit(gtk::ContentFit::ScaleDown).valign(gtk::Align::Start).build(),
            scroll: gtk::ScrolledWindow::builder().vexpand(true).child(&text).build(),
            text,
            load: Cell::new(0),
        };
        for part in [preview.title.upcast_ref::<gtk::Widget>(), preview.facts.upcast_ref(), preview.picture.upcast_ref(), preview.scroll.upcast_ref()] {
            preview.root.append(part);
        }
        preview
    }
}

impl App {
    /// The file under the cursor of the active panel. Holding an arrow key does not read every file on the way.
    pub fn show_preview(self: &Rc<Self>) {
        let preview = &self.preview;
        let load = preview.load.get().wrapping_add(1);
        preview.load.set(load);
        if !self.options().preview {
            return;
        }
        let folder = self.list().folder();
        let Some(n) = self.list().current().filter(|i| !folder.items[*i as usize].is_parent) else {
            preview.title.set_visible(false);
            preview.show_facts(&Facts::default());
            return preview.show(None, t("Nothing selected"));
        };
        let item = &folder.items[n as usize];
        let path = folder.path_of(item);
        preview.title.set_visible(true);
        preview.title.set_text(&path.file_name().unwrap_or_default().to_string_lossy());
        preview.title.set_tooltip_text(Some(&readable(&path)));
        let is_folder = item.is_folder;
        let is_far = folder.place.is_some();
        let bytes = item.size();
        let size = (item.size() >= 0).then(|| size_text(item.size()));
        let mut facts = [kind_text(&path, is_folder), size, None, None, None, Some(date_text(item.modified))];
        preview.show_facts(&facts);
        let app = self.clone();
        spawn(async move {
            glib::timeout_future(Duration::from_millis(60)).await;
            if app.preview.load.get() != load {
                return;
            }
            let own = path.clone();
            let on_server = !is_far && !blocking(move || is_near(&own)).await.unwrap_or(true);
            if on_server {
                // Servers are asked only about the file where the cursor rests
                glib::timeout_future(Duration::from_millis(240)).await;
                if app.preview.load.get() != load {
                    return;
                }
            }
            if !is_far {
                let own = path.clone();
                [facts[2], facts[4]] = blocking(move || look_into(&own)).await.unwrap_or_default();
                if app.preview.load.get() != load {
                    return;
                }
                app.preview.show_facts(&facts);
            }
            if kind_of(&path) == Kind::Video {
                // A film is more work, so it waits until the cursor rests
                glib::timeout_future(Duration::from_millis(150)).await;
                if app.preview.load.get() != load {
                    return;
                }
            }
            let mut found = Found::default();
            let is_heavy = on_server && bytes > LARGEST_FROM_SERVER && matches!(kind_of(&path), Kind::Img | Kind::Pdf);
            if !is_folder
                && !is_heavy
                && let Some(path) = app.local_file(&folder, n, false).await
            {
                found = read(&path, app.preview.sharp()).await;
            }
            if app.preview.load.get() == load {
                let Found { picture, text, size, length } = found;
                if size.is_some() || length > 0.0 {
                    facts[2] = size.map(|(width, height)| format!("{width} × {height}"));
                    facts[3] = (length > 0.0).then(|| clock(length));
                    app.preview.show_facts(&facts);
                }
                let hint = if is_folder {
                    &tf("Press {0} to see what is inside.", &[&look_key()])
                } else if kind_of(&path) == Kind::Img && picture.is_none() && !addons::missing_for(&path, Kind::Img).is_empty() {
                    &tf("This file needs an addition from Ubuntu. Press {0} to add it.", &[&look_key()])
                } else {
                    &tf("Press {0} for Quick Look.", &[&look_key()])
                };
                // Lines of a file stay as they are
                app.preview.text.set_wrap(text.is_none());
                let text = text.as_deref().unwrap_or(if picture.is_some() { "" } else { hint });
                app.preview.show(picture.as_ref(), text);
                memory::tidy_soon();
            }
        });
    }
}

/// The size of a picture in points, and when the file was created. Only the beginning of a picture is read.
fn look_into(path: &Path) -> [Option<String>; 2] {
    let size = (kind_of(path) == Kind::Img).then(|| gdk_pixbuf::Pixbuf::file_info(path)).flatten();
    let created = path.metadata().and_then(|m| m.created()).ok().and_then(|c| c.duration_since(std::time::UNIX_EPOCH).ok());
    [size.map(|(_, width, height)| format!("{width} × {height}")), created.map(|c| date_text(c.as_secs() as i64))]
}

/// In the words of the system, such as "JPEG image", when the program speaks its language.
fn kind_text(path: &Path, is_folder: bool) -> Option<String> {
    if is_folder {
        return Some(t("folder").into());
    }
    let ending = path.extension()?.to_string_lossy().to_uppercase();
    let (kind, is_unsure) = gio::content_type_guess(Some(path), None::<&[u8]>);
    let system = glib::language_names().first().map_or("en".into(), |l| l.split(['_', '.', '@']).next().unwrap_or("").replace('C', "en"));
    let words = (!is_unsure && system == language()).then(|| gio::content_type_get_description(&kind).into());
    Some(words.unwrap_or(ending))
}

/// What is shown below the facts, and what a film adds to them.
#[derive(Default)]
struct Found {
    picture: Option<gdk::Texture>,
    text: Option<String>,
    size: Option<(i32, i32)>,
    length: f64,
}

async fn read(path: &Path, largest: i32) -> Found {
    let own: PathBuf = path.into();
    if kind_of(path) == Kind::Video {
        let look = blocking(move || is_near(&own).then(|| frames::look(&own, largest)).flatten()).await.ok().flatten();
        return look.map_or(Found::default(), |l| Found { picture: Some(l.picture), size: l.size, length: l.length, ..Found::default() });
    }
    let (picture, text) = match kind_of(path) {
        Kind::Img => (blocking(move || pictures::load(&own, largest)).await.ok().flatten().map(|p| p.0), None),
        Kind::Pdf => match Pdf::open(own).await {
            Some(pdf) => (pdf.draw(0, largest).await, None),
            None => (None, None),
        },
        Kind::Audio | Kind::Zip | Kind::Video => (None, None),
        _ => {
            if path.extension().is_some_and(|e| e.eq_ignore_ascii_case("rtf")) {
                let read = move || std::fs::read(&own).ok().and_then(|bytes| Rtf::read(&bytes));
                (None, blocking(read).await.ok().flatten().map(|rtf| rtf.text.chars().take(TEXT_BYTES as usize).collect()))
            } else {
                let file = blocking(move || textfile::read(&own, TEXT_BYTES, None)).await.ok().and_then(Result::ok);
                (None, file.map(|f| if f.is_cut { f.text + "\n…" } else { f.text }))
            }
        }
    };
    Found { picture, text, ..Found::default() }
}

impl Preview {
    /// Enough points for the width that a picture has now.
    fn sharp(&self) -> i32 {
        (self.root.width() * self.root.scale_factor()).max(LARGEST_PICTURE)
    }

    fn show_facts(&self, facts: &Facts) {
        for (row, (name, fact)) in (0..).zip(FACTS.iter().zip(facts)) {
            for (column, text) in [Some(t(name)), fact.as_deref()].into_iter().enumerate() {
                if let Some(label) = self.facts.child_at(column as i32, row).and_downcast::<gtk::Label>() {
                    label.set_text(text.unwrap_or_default());
                    label.set_visible(fact.is_some());
                }
            }
        }
    }

    fn show(&self, picture: Option<&gdk::Texture>, text: &str) {
        self.picture.set_paintable(picture);
        self.picture.set_visible(picture.is_some());
        self.text.set_text(text);
        self.scroll.vadjustment().set_value(0.0);
    }
}
