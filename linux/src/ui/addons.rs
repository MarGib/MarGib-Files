//! Additions of Ubuntu that some files need: codecs for films, and two packages for photos of phones. The system gets them
//! together with the program, unless somebody installed it without them. The names are written here, never taken from a file.

use super::{playback, style::spawn, update::is_system_free};
use gtk::prelude::*;
use gtk::{gdk_pixbuf, gio};
use margib_core::git::setup::install_command;
use margib_core::text::t;
use margib_core::theme::Kind;
use std::ffi::OsStr;
use std::path::Path;
use std::rc::Rc;

/// Where the system keeps the list of its formats of pictures, below the folder of libraries.
const PICTURES: &str = "gdk-pixbuf-2.0/2.10.0";

/// The packages without which this file cannot be shown.
pub fn missing_for(path: &Path, kind: Kind) -> Vec<&'static str> {
    if matches!(kind, Kind::Video | Kind::Audio) {
        return playback::missing_packages();
    }
    let ending = path.extension().unwrap_or_default().to_ascii_lowercase();
    let is_phone = ending == "heic" || ending == "heif";
    let mut missing = Vec::new();
    if (is_phone || ending == "avif") && !gdk_pixbuf::Pixbuf::formats().iter().any(|f| f.name().is_some_and(|n| n.starts_with("heif"))) {
        missing.push("heif-gdk-pixbuf");
    }
    if is_phone && !libraries().any(|l| Path::new(&l).join("libheif/plugins/libheif-libde265.so").exists()) {
        missing.push("libheif-plugin-libde265");
    }
    missing
}

fn libraries() -> impl Iterator<Item = String> {
    ["x86_64", "aarch64"].into_iter().map(|a| format!("/usr/lib/{a}-linux-gnu"))
}

/// The system asks for the password. An error is a sentence and what the system said.
pub async fn install(packages: &[&'static str]) -> Result<(), (&'static str, String)> {
    let command = install_command(packages);
    let command: Vec<&OsStr> = command.iter().map(OsStr::new).collect();
    let flags = gio::SubprocessFlags::STDOUT_SILENCE | gio::SubprocessFlags::STDERR_PIPE;
    let failed = |e: gtk::glib::Error| (t("It could not be installed."), e.message().to_string());
    let program = gio::Subprocess::newv(&command, flags).map_err(failed)?;
    let (_, words) = program.communicate_utf8_future(None).await.map_err(failed)?;
    match program.exit_status() {
        0 => Ok(()),
        // The user closed the question, or the password was not right
        126 | 127 => Err((t("Nothing was installed, because the system did not get the password."), String::new())),
        _ => Err((t("It could not be installed."), words.unwrap_or_default().trim().to_string())),
    }
}

/// What was installed is found without starting the program again.
fn look_again(kind: Kind) {
    if matches!(kind, Kind::Video | Kind::Audio) {
        let _ = gst::Registry::update();
        return;
    }
    for folder in libraries().map(|l| format!("{l}/{PICTURES}")).filter(|f| Path::new(f).exists()) {
        let _ = gdk_pixbuf::Pixbuf::init_modules(&folder);
    }
}

/// The sentence and the button. The command for the terminal comes only when the button did not help.
pub fn offer(kind: Kind, packages: Vec<&'static str>, open_again: impl Fn() + 'static) -> gtk::Box {
    let line = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(10).build();
    let note = |text: &str| gtk::Label::builder().label(text).css_classes(["note"]).wrap(true).justify(gtk::Justification::Center).max_width_chars(60).build();
    let why = note(t("This file needs an addition from Ubuntu. It is free."));
    let command = note("");
    command.set_visible(false);
    command.set_selectable(true);
    command.set_focusable(false);
    let button = gtk::Button::builder().label(t("Install")).css_classes(["primary"]).halign(gtk::Align::Center).focusable(false).build();
    line.append(&why);
    line.append(&command);
    line.append(&button);
    let open_again = Rc::new(open_again);
    button.connect_clicked(move |button| {
        let (button, why, command) = (button.clone(), why.clone(), command.clone());
        let (packages, open_again) = (packages.clone(), open_again.clone());
        spawn(async move {
            button.set_sensitive(false);
            command.set_visible(false);
            let before = why.text();
            let tell = |sentence: &str| {
                why.set_text(sentence);
                why.is_mapped()
            };
            // Another file is shown now, or the window is closed
            if !is_system_free(tell).await || !why.is_mapped() {
                why.set_text(&before);
                return button.set_sensitive(true);
            }
            why.set_text(t("Installing. The system asks for the password of the administrator."));
            let result = install(&packages).await;
            button.set_sensitive(true);
            if let Err((note, words)) = result {
                why.set_text(note);
                command.set_text(format!("{words}\n\nsudo apt install {}", packages.join(" ")).trim());
                return command.set_visible(true);
            }
            look_again(kind);
            open_again();
        });
    });
    line
}
