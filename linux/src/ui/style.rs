//! The theme on the screen: colors for the style sheet and for everything that is drawn by hand.

use gtk::prelude::*;
use gtk::{gdk, gio, glib, pango};
use margib_core::text;
use margib_core::theme::{Color, Theme};
use std::borrow::Cow;
use std::cell::RefCell;
use std::pin::Pin;
use std::rc::Rc;
use std::sync::{Arc, Mutex};

/// How the icons of the toolbar are colored; the last ones share one color.
pub const ICON_STYLES: [(&str, &str, u32); 9] = [
    ("Black or white", "mono", 0),
    ("Color of the theme", "accent", 0),
    ("Each its own color", "color", 0),
    ("Blue|icons", "blue", 0x0a84ff),
    ("Green|icons", "green", 0x30d158),
    ("Orange|icons", "orange", 0xff9f0a),
    ("Red|icons", "red", 0xff453a),
    ("Pink|icons", "pink", 0xff5ca8),
    ("Purple|icons", "purple", 0xbf5af2),
];

struct Style {
    provider: gtk::CssProvider,
    code: gtk::CssProvider,
    theme: RefCell<Rc<Theme>>,
    chosen: RefCell<String>,
    /// Around a book, which has its own colors
    room: gtk::CssProvider,
    room_theme: RefCell<Rc<Theme>>,
    desktop: Option<gio::Settings>,
}

thread_local! {
    static STYLE: Style = Style {
        provider: gtk::CssProvider::new(),
        code: gtk::CssProvider::new(),
        theme: RefCell::new(Rc::new(Theme::build("light"))),
        chosen: RefCell::new("system".into()),
        room: gtk::CssProvider::new(),
        room_theme: RefCell::default(),
        desktop: desktop_settings(),
    };
}

/// Not every desktop has the settings of GNOME.
fn desktop_settings() -> Option<gio::Settings> {
    const ID: &str = "org.gnome.desktop.interface";
    let schema = gio::SettingsSchemaSource::default()?.lookup(ID, true)?;
    schema.has_key("color-scheme").then(|| gio::Settings::new(ID))
}

/// Once, before the first window.
pub fn start() {
    let Some(display) = gdk::Display::default() else { return };
    // The program brings its own look, so it is the same with every theme of the system
    if let Some(settings) = gtk::Settings::default() {
        settings.set_gtk_theme_name(Some("Default"));
    }
    STYLE.with(|s| {
        gtk::style_context_add_provider_for_display(&display, &s.provider, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
        gtk::style_context_add_provider_for_display(&display, &s.room, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
        gtk::style_context_add_provider_for_display(&display, &s.code, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
        if let Some(desktop) = &s.desktop {
            desktop.connect_changed(Some("color-scheme"), |_, _| {
                if chosen() == "system" {
                    apply("system");
                }
            });
        }
    });
}

pub fn theme() -> Rc<Theme> {
    STYLE.with(|s| s.theme.borrow().clone())
}

/// The theme where the widget is: a window with a book has that of its page.
pub fn theme_at(widget: &impl IsA<gtk::Widget>) -> Rc<Theme> {
    if widget.root().is_some_and(|r| r.has_css_class("room")) { STYLE.with(|s| s.room_theme.borrow().clone()) } else { theme() }
}

/// Gives the windows with the class "room" the colors of a page. The rest of the program keeps its own.
pub fn set_room(theme: Theme) {
    STYLE.with(|s| {
        if s.room_theme.borrow().color.bg == theme.color.bg {
            return;
        }
        let css = names(&theme, "room_") + &in_room(&letters(text::resource("style.css")));
        *s.room_theme.borrow_mut() = Rc::new(theme);
        s.room.load_from_string(&css);
    });
    for window in gtk::Window::list_toplevels().iter().filter(|w| w.has_css_class("room")) {
        redraw(window);
    }
}

/// The same style sheet for the inside of such a window, with its colors.
fn in_room(css: &str) -> String {
    let css = css.replace('@', "@room_");
    let mut result = String::with_capacity(css.len() * 3 / 2);
    for rule in css.split_inclusive('}') {
        let Some((head, body)) = rule.split_once('{') else { continue };
        let head = head.rsplit("*/").next().unwrap_or(head);
        for (n, place) in head.split(',').map(str::trim).enumerate() {
            result += if n > 0 { ", " } else { "" };
            // The window itself has the class, everything else is in it
            result += &match place.strip_prefix("window") {
                Some(rest) => format!("window.room{rest}"),
                None if place.starts_with(".viewer") => format!(".room{place}"),
                None => format!(".room {place}"),
            };
        }
        result += " {";
        result += body;
    }
    result
}

/// The theme that was chosen, which may be "system".
pub fn chosen() -> String {
    STYLE.with(|s| s.chosen.borrow().clone())
}

/// What "like the system" means now.
pub fn system_theme() -> &'static str {
    let dark = STYLE.with(|s| s.desktop.as_ref().is_some_and(|d| d.string("color-scheme") == "prefer-dark"));
    if dark { "dark" } else { "light" }
}

pub fn apply(id: &str) {
    let theme = Rc::new(Theme::build(if id == "system" { system_theme() } else { id }));
    if let Some(settings) = gtk::Settings::default() {
        settings.set_gtk_application_prefer_dark_theme(theme.dark);
    }
    STYLE.with(|s| {
        let css = names(&theme, "") + &letters(text::resource("style.css"));
        *s.theme.borrow_mut() = theme;
        *s.chosen.borrow_mut() = id.to_string();
        s.provider.load_from_string(&css);
    });
    // Icons and lists are drawn by hand and have no style that would tell them
    for window in gtk::Window::list_toplevels() {
        redraw(&window);
    }
}

/// The colors of a theme under the names that the style sheet uses.
fn names(theme: &Theme, before: &str) -> String {
    let c = &theme.color;
    let mixed = [("picked", c.line(c.accent)), ("found", c.found()), ("past", theme.past()), ("past_bg", c.bg.mix(theme.past(), 0.12))];
    let all = c.named().into_iter().chain(mixed).map(|(name, color)| (name.to_string(), color)).chain((0..6).map(|n| (format!("lane{n}"), theme.lane(n))));
    all.map(|(name, color)| format!("@define-color {before}{name} {};\n", color.css())).collect()
}

/// Chinese, Japanese and Korean share characters that each of them writes in its own way. Without a named font the
/// system could take them, and above all their commas and full stops, from the font of another one.
fn letters(css: &str) -> Cow<'_, str> {
    let own = match text::language() {
        "ja" => "JP",
        "zh-Hans" => "SC",
        "ko" => "KR",
        _ => return css.into(),
    };
    let system = gtk::Settings::default().and_then(|s| s.gtk_font_name()).and_then(|name| pango::FontDescription::from_string(&name).family());
    let system = system.as_deref().unwrap_or("sans");
    let css = css.replace("\", monospace", &format!("\", \"Noto Sans Mono CJK {own}\", monospace"));
    format!("window, popover, tooltip {{ font-family: \"{system}\", \"Noto Sans CJK {own}\"; }}\n{css}").into()
}

fn redraw(widget: &gtk::Widget) {
    widget.queue_draw();
    let mut child = widget.first_child();
    while let Some(c) = child {
        redraw(&c);
        child = c.next_sibling();
    }
}

/// The size of texts in the preview and the editor.
pub fn set_code_size(size: f64) {
    STYLE.with(|s| s.code.load_from_string(&format!(".code {{ font-size: {size}px; }}")));
}

pub fn rgba(color: Color) -> gdk::RGBA {
    gdk::RGBA::new(color.r as f32 / 255.0, color.g as f32 / 255.0, color.b as f32 / 255.0, 1.0)
}

/// The color of an icon in the toolbar; nothing means the color of the text.
pub fn icon_color(style: &str, own: u32) -> Option<gdk::RGBA> {
    let theme = theme();
    match style {
        "mono" => None,
        "accent" => Some(rgba(theme.color.accent)),
        "color" => Some(rgba(theme.icon(Color::hex(own)))),
        _ => ICON_STYLES.iter().find(|s| s.1 == style).map(|s| rgba(theme.icon(Color::hex(s.2)))),
    }
}

/// Runs something in the main loop without waiting for it.
pub fn spawn(work: impl Future<Output = ()> + 'static) {
    task(work);
}

/// The same for work that can be given up.
pub fn task(work: impl Future<Output = ()> + 'static) -> glib::JoinHandle<()> {
    // In a box all work is one kind of work, otherwise the program holds the same code hundreds of times
    glib::spawn_future_local(Box::pin(work) as Pin<Box<dyn Future<Output = ()>>>)
}

/// Says a text to those who use a screen reader.
pub fn announce(widget: &impl IsA<gtk::Accessible>, text: &str) {
    // Where the system has no service for that, GTK 4.14 takes this stand-in, which cannot speak: the whole program would end
    if glib::Type::from_name("GtkTestATContext").is_none() {
        widget.announce(text, gtk::AccessibleAnnouncementPriority::Medium);
    }
}

/// Waits for something that may take long without stopping the windows. Everything that asks a disk goes this way,
/// because a server that has become silent answers only after minutes.
pub async fn background<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> T {
    blocking(work).await.unwrap_or_else(|panic| std::panic::resume_unwind(panic))
}

/// The same for work that begins at once, also when nobody waits for it yet.
pub fn blocking<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> impl Future<Output = std::thread::Result<T>> {
    let place = Arc::new(Mutex::new(None));
    let result = place.clone();
    let work: Box<dyn FnOnce() + Send> = Box::new(move || {
        let done = work();
        *place.lock().unwrap() = Some(done);
    });
    let running = gio::spawn_blocking(work);
    async move { running.await.map(|()| result.lock().unwrap().take().expect("The work is done")) }
}

/// The symbol at the beginning of a field for searching.
pub fn lens() -> super::icons::Icon {
    let lens = super::icons::Icon::new("search", 13);
    lens.set_halign(gtk::Align::Start);
    lens.set_valign(gtk::Align::Center);
    lens.set_margin_start(9);
    lens.set_can_target(false);
    lens.add_css_class("lens");
    lens
}

#[cfg(test)]
mod tests {
    /// Two parts of the program with one name for different looks spoil each other.
    #[test]
    fn every_look_has_a_name_of_its_own() {
        let mut names: Vec<_> = include_str!("../../data/resources/style.css").lines().filter(|l| l.starts_with('.')).filter_map(|l| l.split_once(" {")).map(|l| l.0).collect();
        let count = names.len();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), count);
    }
}
