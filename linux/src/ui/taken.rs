//! Files of an archive on the clipboard or under the mouse. In this program they are copied straight from the archive;
//! another program gets files on the disk, which are made when it asks for them.

use super::App;
use super::actions::{GNOME_FILES, addresses};
use super::style::blocking;
use gtk::subclass::prelude::*;
use gtk::{gdk, gio, glib, prelude::*};
use margib_core::place;
use margib_core::transfer::{Job, Source};
use std::cell::{Cell, OnceCell, RefCell};
use std::future::Future;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;

/// Addresses that only this program understands
const START: &str = "margib-place:";
const ADDRESSES: &str = "text/uri-list";

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Taken {
        pub paths: OnceCell<Vec<PathBuf>>,
        /// The files on the disk, once somebody has asked for them
        pub made: RefCell<Option<Vec<PathBuf>>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Taken {
        const NAME: &'static str = "MarGibTaken";
        type Type = super::Taken;
        type ParentType = gdk::ContentProvider;
    }

    impl ObjectImpl for Taken {}

    impl ContentProviderImpl for Taken {
        fn formats(&self) -> gdk::ContentFormats {
            gdk::ContentFormatsBuilder::new().add_type(gdk::FileList::static_type()).add_mime_type(ADDRESSES).add_mime_type(GNOME_FILES).build()
        }

        fn value(&self, wanted: glib::Type) -> Result<glib::Value, glib::Error> {
            if wanted != gdk::FileList::static_type() {
                return self.parent_value(wanted);
            }
            let address = |p: &PathBuf| gio::File::for_uri(&format!("{START}{}", glib::Uri::escape_bytes(p.as_os_str().as_encoded_bytes(), None)));
            let files: Vec<_> = self.paths.get().into_iter().flatten().map(address).collect();
            Ok(gdk::FileList::from_array(&files).to_value())
        }

        fn write_mime_type_future(&self, kind: &str, stream: &gio::OutputStream, priority: glib::Priority) -> Pin<Box<dyn Future<Output = Result<(), glib::Error>> + 'static>> {
            let (own, stream, is_gnome) = (self.obj().clone(), stream.clone(), kind == GNOME_FILES);
            Box::pin(async move {
                let list = addresses(&own.make().await);
                let text = if is_gnome { format!("copy\n{}", list.join("\n")) } else { list.iter().map(|a| format!("{a}\r\n")).collect() };
                stream.write_all_future(text.into_bytes(), priority).await.map(|_| ()).map_err(|(_, e)| e)
            })
        }
    }
}

glib::wrapper! {
    pub struct Taken(ObjectSubclass<imp::Taken>) @extends gdk::ContentProvider;
}

impl Taken {
    pub fn new(paths: Vec<PathBuf>) -> Self {
        let taken: Self = glib::Object::new();
        let _ = taken.imp().paths.set(paths);
        taken
    }

    pub fn paths(&self) -> Vec<PathBuf> {
        self.imp().paths.get().cloned().unwrap_or_default()
    }

    /// Copies the files to a temporary place, which is emptied when the program ends.
    async fn make(&self) -> Vec<PathBuf> {
        if let Some(made) = &*self.imp().made.borrow() {
            return made.clone();
        }
        let paths = self.paths();
        let (Some(app), Some(place)) = (App::running(), paths.first().and_then(|p| place::of(p))) else { return Vec::new() };
        thread_local!(static NUMBER: Cell<u32> = const { Cell::new(0) });
        let name = format!("taken-{}", NUMBER.replace(NUMBER.get() + 1));
        let folder = place::cache().join(&name);
        let made: Vec<PathBuf> = paths.iter().filter_map(|p| Some(folder.join(p.file_name()?))).collect();
        let sources = paths.into_iter().zip(made.clone()).map(|(from, to)| Source { from, to }).collect();
        let job = Arc::new(Job::from_place(place, sources, &folder, None));
        app.queue.add(job.clone());
        let work = job.clone();
        let errors = blocking(move || place::cache_folder(&name).map_or_else(|e| vec![e.to_string()], |_| work.run())).await.unwrap_or_default();
        app.queue.remove_later(job.clone(), !errors.is_empty());
        if !errors.is_empty() {
            super::dialogs::info(&app.window, &job.title, &errors.join("\n\n"));
        }
        let there: Vec<PathBuf> = made.into_iter().filter(|p| p.exists()).collect();
        self.imp().made.replace(Some(there.clone()));
        there
    }
}

/// The path of a file that was dropped or pasted, also in an archive.
pub fn path_of(file: &gio::File) -> Option<PathBuf> {
    let address = file.uri();
    match address.strip_prefix(START) {
        Some(rest) => glib::Uri::unescape_bytes(rest, None).ok().map(|b| Path::new(std::ffi::OsStr::from_bytes(&b)).into()),
        None => file.path(),
    }
}
