//! The window of the problem log. What it shows is exactly what is copied and saved.

use super::App;
use super::dialogs;
use super::style::{background, spawn};
use super::tools::{button, wide_frame};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::log;
use margib_core::text::t;
use std::cell::RefCell;
use std::rc::Rc;
use std::time::Duration;

/// Called when the start has found traces of a crash.
fn tell_of_crash() {
    let text = t("MarGib Files closed unexpectedly the last time. What is known is in the Help menu, “Problem Log”.");
    App::running().iter().for_each(|app| app.toast_for(Duration::from_secs(10), text));
}

pub fn set_on(is_on: bool) {
    log::set_on(is_on, tell_of_crash);
}

/// About the program and the system, in English like the entries. Without the names of the computer and the user.
fn head(app: &App) -> String {
    let time = glib::DateTime::now_local().and_then(|n| n.format("%Y-%m-%d %H:%M %:z")).unwrap_or_default();
    let system = glib::os_info("PRETTY_NAME").unwrap_or_default();
    let kernel = std::fs::read_to_string("/proc/sys/kernel/osrelease").unwrap_or_default();
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let display = gtk::prelude::WidgetExt::display(&app.window);
    let kind = if display.type_().name().contains("Wayland") { "wayland" } else { "x11" };
    let monitors = display.monitors();
    let screens = monitors.iter::<gdk::Monitor>().flatten().map(|m| {
        let (size, scale) = (m.geometry(), m.scale());
        let real = |n: i32| (f64::from(n) * scale).round();
        format!("{}x{}, {}%", real(size.width()), real(size.height()), (scale * 100.0).round())
    });
    let screens: Vec<String> = screens.collect();
    let options = app.options();
    format!(
        "{}, problem log saved {time}\nSystem: {system}, {}, {}, GTK {}.{}.{}, {kind}, {desktop}\nLanguage: {}; theme: {}; screens: {} ({})\n\n",
        margib_core::update::name(),
        kernel.trim(),
        std::env::consts::ARCH,
        gtk::major_version(),
        gtk::minor_version(),
        gtk::micro_version(),
        margib_core::text::language(),
        options.theme,
        screens.len(),
        screens.join("; ")
    )
}

pub fn show(app: &Rc<App>) {
    let (window, content) = wide_frame(app, t("Problem Log"), 820, 560);
    content.append(&dialogs::text(t("It stays on this computer. It holds names of files and error messages, never passwords or the contents of files.")));
    let view = gtk::TextView::builder().editable(false).cursor_visible(false).monospace(true).wrap_mode(gtk::WrapMode::WordChar).css_classes(["message", "output"]).build();
    view.update_property(&[gtk::accessible::Property::Label(t("Problem Log"))]);
    let scroll = gtk::ScrolledWindow::builder().child(&view).vexpand(true).css_classes(["card"]).overflow(gtk::Overflow::Hidden).build();
    content.append(&scroll);

    let boxes = gtk::Box::builder().spacing(24).build();
    let records = gtk::CheckButton::builder().label(t("Record problems")).active(app.options().problem_log).build();
    let hides = gtk::CheckButton::builder().label(t("Hide names")).build();
    boxes.append(&records);
    boxes.append(&hides);
    content.append(&boxes);

    let log: Rc<RefCell<String>> = Rc::default();
    let start = head(app);
    let fill = {
        let (view, hides, log) = (view.downgrade(), hides.downgrade(), log.clone());
        move || {
            let (Some(view), Some(hides)) = (view.upgrade(), hides.upgrade()) else { return };
            let log = log.borrow();
            let text = if hides.is_active() { log::hide(&log) } else { log.clone() };
            view.buffer().set_text(&format!("{start}{}", if text.is_empty() { t("No problems have been recorded.") } else { text.trim_end() }));
            // Once the lines have their heights
            glib::idle_add_local_once(move || {
                view.scroll_to_iter(&mut view.buffer().end_iter(), 0.0, false, 0.0, 1.0);
            });
        }
    };
    let own = fill.clone();
    hides.connect_toggled(move |_| own());
    let own = Rc::downgrade(app);
    records.connect_toggled(move |records| own.upgrade().iter().for_each(|app| app.change(|o| o.problem_log = records.is_active())));

    let shown = {
        let view = view.downgrade();
        move || view.upgrade().map(|v| v.buffer().text(&v.buffer().start_iter(), &v.buffer().end_iter(), false).to_string() + "\n").unwrap_or_default()
    };
    let (own, all) = (fill.clone(), log.clone());
    let delete = button(t("Delete Log"), "button", move || {
        let (fill, log) = (own.clone(), all.clone());
        spawn(async move {
            background(log::delete).await;
            log.borrow_mut().clear();
            fill();
        });
    });
    let (own, text) = (window.downgrade(), shown.clone());
    let copy = button(t("Copy"), "button", move || own.upgrade().iter().for_each(|w| w.clipboard().set_text(&text())));
    let own = window.downgrade();
    let save = button(t("Save As…"), "primary", move || {
        if let Some(window) = own.upgrade() {
            spawn(save_as(window, shown()));
        }
    });
    let line = gtk::Box::builder().spacing(8).build();
    delete.set_halign(gtk::Align::Start);
    delete.set_hexpand(true);
    [&delete, &copy, &save].into_iter().for_each(|b| line.append(b));
    content.append(&line);
    window.present();
    view.grab_focus();
    spawn(async move {
        log.replace(background(log::read).await);
        fill();
    });
}

async fn save_as(window: gtk::Window, text: String) {
    let time = glib::DateTime::now_local().and_then(|n| n.format("%Y-%m-%d-%H%M")).unwrap_or_default();
    let dialog = gtk::FileDialog::builder().title(t("Save As…")).initial_name(format!("MarGib-Files-log-{time}.txt")).build();
    if let Some(folder) = glib::user_special_dir(glib::UserDirectory::Downloads) {
        dialog.set_initial_folder(Some(&gio::File::for_path(folder)));
    }
    let Some(path) = dialog.save_future(Some(&window)).await.ok().and_then(|f| f.path()) else { return };
    if let Err(e) = background(move || std::fs::write(path, text)).await {
        dialogs::info(&window, t("Problem Log"), &margib_core::Error::from(e).to_string());
    }
}
