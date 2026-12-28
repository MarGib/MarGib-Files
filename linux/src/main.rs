//! MarGib Files: a fast file manager with two panels.

mod ui;

use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::store::Settings;
use margib_core::text;

pub const APP_ID: &str = "io.github.margib.MarGibFiles";

/// Chinese, Japanese and Korean share characters that each of them writes in its own way. The way comes from the
/// language of the system, so another language chosen in the program has to be told before the first text is drawn.
fn choose_characters() {
    let settings = Settings::load();
    let Some(code) = settings.text("lang").filter(|l| ["ja", "zh-Hans", "ko"].contains(l) && *l != text::system_language()) else { return };
    let code = if code == "zh-Hans" { "zh-cn" } else { code };
    #[allow(unsafe_code)]
    // SAFETY: nothing else runs yet, so no other thread can be reading the environment
    unsafe {
        std::env::set_var("PANGO_LANGUAGE", code);
    }
}

fn main() -> glib::ExitCode {
    ui::memory::start();
    choose_characters();
    gio::resources_register_include!("margib.gresource").expect("The resources are part of the program");
    glib::set_application_name("MarGib Files");
    text::set_language("");
    let app = gtk::Application::builder().application_id(APP_ID).flags(gio::ApplicationFlags::HANDLES_OPEN).build();
    app.connect_startup(|_| ui::style::start());
    app.connect_activate(|app| ui::App::show(app, &[]));
    app.connect_open(|app, files, _| {
        let folder = |f: &gio::File| f.path().map(|p| if p.is_dir() { p } else { p.parent().unwrap_or(&p).to_path_buf() });
        ui::App::show(app, &files.iter().filter_map(folder).collect::<Vec<_>>());
    });
    let code = app.run();
    ui::App::finish();
    code
}
