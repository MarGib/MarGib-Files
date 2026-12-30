//! MarGib Files: a fast file manager with two panels.

mod ui;

use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::text;

pub const APP_ID: &str = "io.github.margib.MarGibFiles";

fn main() -> glib::ExitCode {
    if let Some(is_answered) = margib_core::www::ask::help() {
        return if is_answered { glib::ExitCode::SUCCESS } else { glib::ExitCode::FAILURE };
    }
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
