//! The pane on the right that shows the selected file. Files are read in the background, and only as much as is shown.

use super::App;
use super::pictures::{self, Pdf};
use super::style::spawn;
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::documents::Rtf;
use margib_core::folder::kind_of;
use margib_core::names::{date_text, readable, size_text};
use margib_core::text::t;
use margib_core::textfile;
use margib_core::theme::Kind;
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

const WIDTH: i32 = 300;
const LARGEST_PICTURE: i32 = 560;
const TEXT_BYTES: u64 = 16 << 10;

pub struct Preview {
    pub root: gtk::Box,
    title: gtk::Label,
    about: gtk::Label,
    picture: gtk::Picture,
    text: gtk::Label,
    scroll: gtk::ScrolledWindow,
    load: Cell<u32>,
}

impl Default for Preview {
    fn default() -> Self {
        let wrapped = |class| gtk::Label::builder().xalign(0.0).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).css_classes([class]).build();
        let text = gtk::Label::builder().xalign(0.0).yalign(0.0).selectable(false).css_classes(["previewtext"]).build();
        let preview = Preview {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "preview"]).spacing(6).margin_start(7).build(),
            title: wrapped("name"),
            about: wrapped("small"),
            picture: gtk::Picture::builder().content_fit(gtk::ContentFit::ScaleDown).valign(gtk::Align::Start).build(),
            scroll: gtk::ScrolledWindow::builder().vexpand(true).child(&text).build(),
            text,
            load: Cell::new(0),
        };
        for part in [preview.title.upcast_ref::<gtk::Widget>(), preview.about.upcast_ref(), preview.picture.upcast_ref(), preview.scroll.upcast_ref()] {
            preview.root.append(part);
        }
        preview.root.set_width_request(WIDTH);
        for label in [&preview.title, &preview.about] {
            // Long names wrap instead of making the pane wider
            label.set_max_width_chars(1);
            label.set_hexpand(false);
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
            preview.title.set_text("");
            preview.about.set_text("");
            return preview.show(None, t("Nothing selected"));
        };
        let item = &folder.items[n as usize];
        let path = folder.path_of(item);
        preview.title.set_text(&path.file_name().unwrap_or_default().to_string_lossy());
        preview.about.set_text(&format!("{} • {}\n{}", size_text(item.size().max(0)), date_text(item.modified), readable(&path)));
        let is_folder = item.is_folder;
        let app = self.clone();
        spawn(async move {
            glib::timeout_future(Duration::from_millis(60)).await;
            if app.preview.load.get() != load {
                return;
            }
            let (picture, text) = if is_folder {
                (None, None)
            } else {
                match app.local_file(&folder, n, false).await {
                    Some(path) => read(&path).await,
                    None => (None, None),
                }
            };
            if app.preview.load.get() == load {
                let hint = t(if is_folder { "Press Space to see what is inside." } else { "Press Space for Quick Look." });
                // Lines of a file stay as they are
                app.preview.text.set_wrap(text.is_none());
                let text = text.as_deref().unwrap_or(if picture.is_some() { "" } else { hint });
                app.preview.show(picture.as_ref(), text);
            }
        });
    }
}

async fn read(path: &Path) -> (Option<gdk::Texture>, Option<String>) {
    let own: PathBuf = path.into();
    match kind_of(path) {
        Kind::Img => (gio::spawn_blocking(move || pictures::load(&own, LARGEST_PICTURE)).await.ok().flatten().map(|p| p.0), None),
        Kind::Pdf => match Pdf::open(own).await {
            Some(pdf) => (pdf.draw(0, LARGEST_PICTURE).await, None),
            None => (None, None),
        },
        Kind::Video | Kind::Audio | Kind::Zip => (None, None),
        _ => {
            if path.extension().is_some_and(|e| e.eq_ignore_ascii_case("rtf")) {
                let read = move || std::fs::read(&own).ok().and_then(|bytes| Rtf::read(&bytes));
                return (None, gio::spawn_blocking(read).await.ok().flatten().map(|rtf| rtf.text.chars().take(TEXT_BYTES as usize).collect()));
            }
            let file = gio::spawn_blocking(move || textfile::read(&own, TEXT_BYTES, None)).await.ok().and_then(Result::ok);
            (None, file.map(|f| if f.is_cut { f.text + "\n…" } else { f.text }))
        }
    }
}

impl Preview {
    fn show(&self, picture: Option<&gdk::Texture>, text: &str) {
        self.picture.set_paintable(picture);
        self.picture.set_visible(picture.is_some());
        self.text.set_text(text);
        self.scroll.vadjustment().set_value(0.0);
    }
}
