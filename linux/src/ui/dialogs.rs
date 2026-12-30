//! Small windows that ask or tell something.

use super::App;
use super::icons::Icon;
use super::style::{background, spawn};
use super::{icon_button, label, set_tip};
use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::text::{plain, t};
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// The question that waits for an answer, the last one when one was asked from another.
pub fn asking() -> Option<gtk::Window> {
    let all = || gtk::Window::list_toplevels().into_iter().filter_map(|w| w.downcast::<gtk::Window>().ok()).filter(|w| w.is_visible() && w.is_modal());
    all().find(|w| !all().any(|other| other.transient_for().as_ref() == Some(w)))
}

/// Gives a window a place of its own beside the main one, but one that was opened from a question stays with it.
pub fn stand_alone(window: &gtk::Window) {
    if !window.is_modal() {
        window.set_transient_for(None::<&gtk::Window>);
    }
}

/// A window in the look of the program: a title, room for its contents, and Escape that closes it. When a question is open,
/// the new window belongs to it and the keyboard comes back to the question, never to a panel under it.
pub fn frame(parent: &impl IsA<gtk::Window>, title: &str, width: i32) -> (gtk::Window, gtk::Box) {
    let window = gtk::Window::builder().transient_for(parent).title(title).default_width(width).resizable(false).css_classes(["dialog"]).build();
    if let Some(question) = asking() {
        window.set_transient_for(Some(&question));
        window.set_modal(true);
    }
    let bar = gtk::CenterBox::builder().css_classes(["dialogbar"]).build();
    let name = label(title, "dialogtitle");
    window.bind_property("title", &name, "label").build();
    bar.set_center_widget(Some(&name));
    let close = icon_button("close", 15, "small");
    set_tip(&close, t("Close"));
    bar.set_end_widget(Some(&close));
    window.set_titlebar(Some(&gtk::WindowHandle::builder().child(&bar).build()));
    // Weak, because a window that its own buttons keep is never freed
    let own = window.downgrade();
    close.connect_clicked(move |_| {
        if let Some(window) = own.upgrade() {
            window.close();
        }
    });
    let keys = gtk::EventControllerKey::new();
    let own = window.downgrade();
    keys.connect_key_pressed(move |_, key, _, _| {
        let Some(window) = own.upgrade().filter(|_| key == gdk::Key::Escape) else { return glib::Propagation::Proceed };
        window.close();
        glib::Propagation::Stop
    });
    window.add_controller(keys);
    super::keys::watch(&window);
    let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(12).css_classes(["dialogbody"]).build();
    window.set_child(Some(&content));
    (window, content)
}

pub fn text(text: &str) -> gtk::Label {
    gtk::Label::builder().label(text).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).xalign(0.0).max_width_chars(64).selectable(false).build()
}

/// One question at a time: the answer is given once, by a button or by closing the window.
pub struct Answer<T> {
    sender: RefCell<Option<oneshot::Sender<T>>>,
    window: glib::WeakRef<gtk::Window>,
}

impl<T: 'static> Answer<T> {
    pub fn close(&self) {
        if let Some(window) = self.window.upgrade() {
            window.close();
        }
    }

    pub fn new(window: &gtk::Window) -> (Rc<Self>, oneshot::Receiver<T>) {
        let (sender, receiver) = oneshot::channel();
        let answer = Rc::new(Answer { sender: RefCell::new(Some(sender)), window: window.downgrade() });
        let own = answer.clone();
        window.connect_close_request(move |_| {
            own.sender.take();
            glib::Propagation::Proceed
        });
        (answer, receiver)
    }

    pub fn give(&self, value: T) {
        if let Some(sender) = self.sender.take() {
            let _ = sender.send(value);
        }
        self.close();
    }
}

/// Buttons at the bottom right; the last one is the one that Enter presses.
pub fn buttons<T: Clone + 'static>(content: &gtk::Box, answer: &Rc<Answer<T>>, list: &[(&str, &str, Option<T>)]) -> Vec<gtk::Button> {
    let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).margin_top(4).build();
    let made: Vec<_> = list
        .iter()
        .map(|(title, class, value)| {
            let button = gtk::Button::builder().label(*title).css_classes([*class]).build();
            let (answer, value) = (answer.clone(), value.clone());
            button.connect_clicked(move |_| match &value {
                Some(value) => answer.give(value.clone()),
                None => answer.close(),
            });
            line.append(&button);
            button
        })
        .collect();
    content.append(&line);
    if let Some(last) = made.last()
        && let Some(window) = answer.window.upgrade()
    {
        window.set_default_widget(Some(last));
    }
    made
}

pub async fn confirm(parent: &impl IsA<gtk::Window>, title: &str, message: &str, yes: &str, dangerous: bool) -> bool {
    question(parent, title, message, yes, dangerous, true).await
}

/// The same for something that is seldom meant: Enter cancels.
pub async fn confirm_unlikely(parent: &impl IsA<gtk::Window>, title: &str, message: &str, yes: &str) -> bool {
    question(parent, title, message, yes, true, false).await
}

async fn question(parent: &impl IsA<gtk::Window>, title: &str, message: &str, yes: &str, dangerous: bool, enter_accepts: bool) -> bool {
    let (window, content) = frame(parent, title, 440);
    window.set_modal(true);
    content.append(&text(message));
    let (answer, receiver) = Answer::new(&window);
    let made = buttons(&content, &answer, &[(t("Cancel"), "button", None), (yes, if dangerous { "danger" } else { "primary" }, Some(()))]);
    let first = &made[usize::from(enter_accepts)];
    window.set_default_widget(Some(first));
    window.present();
    first.grab_focus();
    receiver.await.is_ok()
}

/// Tells something that needs more room than a note in the corner.
pub fn info(parent: &impl IsA<gtk::Window>, title: &str, message: &str) {
    let (window, content) = frame(parent, title, 520);
    let body = text(message);
    body.set_selectable(true);
    body.set_focusable(false);
    content.append(&gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(420).child(&body).build());
    let (answer, _) = Answer::<()>::new(&window);
    buttons(&content, &answer, &[(t("Close"), "primary", None)]);
    window.present();
}

/// Asks for a text. `check` tells what is wrong with it; the first `select` characters are selected.
pub async fn ask(
    parent: &impl IsA<gtk::Window>,
    title: &str,
    prompt: &str,
    suggestion: &str,
    yes: &str,
    select: i32,
    check: impl Fn(&str) -> Option<String> + 'static,
) -> Option<String> {
    let (window, content) = frame(parent, title, 460);
    window.set_modal(true);
    if !prompt.is_empty() {
        content.append(&text(prompt));
    }
    let field = gtk::Entry::builder().text(suggestion).css_classes(["field"]).build();
    field.update_property(&[gtk::accessible::Property::Label(if prompt.is_empty() { title } else { prompt })]);
    content.append(&field);
    let problem = label("", "problem");
    problem.set_visible(false);
    content.append(&problem);
    let (answer, receiver) = Answer::new(&window);
    let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).margin_top(4).build();
    let cancel = gtk::Button::builder().label(t("Cancel")).css_classes(["button"]).build();
    let own = window.clone();
    cancel.connect_clicked(move |_| own.close());
    let accept = gtk::Button::builder().label(yes).css_classes(["primary"]).build();
    line.append(&cancel);
    line.append(&accept);
    content.append(&line);
    let give = {
        let field = field.clone();
        Rc::new(move || {
            let text = field.text().trim().to_string();
            match check(&text) {
                Some(why) => {
                    problem.set_text(&why);
                    problem.set_visible(true);
                }
                None => answer.give(text),
            }
        })
    };
    let own = give.clone();
    accept.connect_clicked(move |_| own());
    field.connect_activate(move |_| give());
    window.present();
    field.grab_focus();
    field.select_region(0, select);
    receiver.await.ok()
}

/// The window that has the keyboard now, or the one given when another program has it.
pub fn front(main: &impl IsA<gtk::Window>) -> gtk::Window {
    let windows = gtk::Window::list_toplevels().into_iter().filter_map(|w| w.downcast::<gtk::Window>().ok());
    windows.into_iter().find(|w| w.is_active()).unwrap_or_else(|| main.clone().upcast())
}

/// Asks for a password, for a new one twice. `wrong` tells what was not right with the one before.
pub async fn password(parent: &impl IsA<gtk::Window>, title: &str, prompt: &str, yes: &str, is_new: bool, wrong: &str) -> Option<String> {
    let (window, content) = frame(parent, title, 460);
    window.set_modal(true);
    let (answer, receiver) = Answer::new(&window);
    let problem = label(wrong, "problem");
    problem.set_visible(!wrong.is_empty());
    let prompts = [prompt, t("Repeat the password")];
    let fields: Vec<gtk::PasswordEntry> = prompts[..if is_new { 2 } else { 1 }]
        .iter()
        .map(|prompt| {
            let field = gtk::PasswordEntry::builder().show_peek_icon(true).activates_default(true).css_classes(["field"]).build();
            field.update_property(&[gtk::accessible::Property::Label(prompt)]);
            let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
            column.append(&text(prompt));
            column.append(&field);
            content.append(&column);
            field
        })
        .collect();
    content.append(&problem);
    let made = buttons(&content, &answer, &[(t("Cancel"), "button", None::<String>)]);
    let accept = gtk::Button::builder().label(yes).css_classes(["primary"]).sensitive(false).build();
    if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
        line.append(&accept);
    }
    window.set_default_widget(Some(&accept));
    let (own, first) = (accept.clone(), fields[0].clone());
    for field in &fields {
        let (accept, first, problem) = (own.clone(), first.clone(), problem.clone());
        field.connect_changed(move |_| {
            accept.set_sensitive(!first.text().is_empty());
            problem.set_visible(false);
        });
    }
    accept.connect_clicked(move |_| {
        let typed = fields[0].text();
        if fields.iter().all(|f| f.text() == typed) {
            return answer.give(typed.into());
        }
        problem.set_text(t("The passwords differ."));
        problem.set_visible(true);
        if let Some(last) = fields.last() {
            last.grab_focus();
        }
    });
    window.present();
    first.grab_focus();
    receiver.await.ok()
}

pub fn about(app: &Rc<App>) {
    let (window, content) = frame(&app.window, t("Author and License"), 480);
    content.append(&author(app));
    window.present();
}

/// The name, the version, the license and where to find more.
pub fn author(app: &Rc<App>) -> gtk::Box {
    let content = gtk::Box::new(gtk::Orientation::Vertical, 12);
    let head = gtk::Box::new(gtk::Orientation::Horizontal, 16);
    head.append(&gtk::Image::builder().icon_name(crate::APP_ID).pixel_size(72).build());
    let names = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).valign(gtk::Align::Center).build();
    names.append(&label("MarGib Files", "big"));
    names.append(&label(margib_core::update::VERSION, "small"));
    names.append(&label(&format!("{}: Mariusz Gibki", plain("Author")), "name"));
    head.append(&names);
    content.append(&head);
    content.append(&text(&format!(
        "{}\n\n{}",
        t("GPL-3.0 License"),
        t("Free software: you may use it for any purpose, look into its code, change it and pass it on under the same license. There is no warranty.")
    )));
    let link = |symbol, title: &str, run: Box<dyn Fn()>| {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        line.append(&Icon::new(symbol, 16));
        line.append(&label(title, "name"));
        let button = gtk::Button::builder().child(&line).css_classes(["link"]).halign(gtk::Align::Start).build();
        button.connect_clicked(move |_| run());
        content.append(&button);
    };
    for (symbol, title, address) in [
        ("homePage", "MarGib Files: files.margib.smallhost.pl", margib_core::update::SERVER),
        ("blog", "Blog: margib.blogspot.com", "https://margib.blogspot.com"),
        ("linkedin", "LinkedIn: Mariusz Gibki", "https://www.linkedin.com/in/mariuszgibki"),
    ] {
        let app = app.clone();
        link(symbol, title, Box::new(move || app.open_link(address)));
    }
    if Path::new(LIBRARIES).exists() {
        let app = app.clone();
        link("license", t("Libraries and Their Licenses"), Box::new(move || app.show_libraries()));
    }
    content
}

/// Comes with the package.
const LIBRARIES: &str = "/usr/share/doc/margib-files/libraries.gz";

impl App {
    fn show_libraries(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            let shown = background(|| -> Result<PathBuf, glib::Error> {
                let packed = gio::File::for_path(LIBRARIES).read(gio::Cancellable::NONE)?;
                let plain = gio::ConverterInputStream::new(&packed, &gio::ZlibDecompressor::new(gio::ZlibCompressorFormat::Gzip));
                let folder = glib::user_cache_dir().join("margib-files");
                let _ = std::fs::create_dir_all(&folder);
                let file = gio::File::for_path(folder.join("libraries.txt"));
                let out = file.replace(None, false, gio::FileCreateFlags::REPLACE_DESTINATION, gio::Cancellable::NONE)?;
                out.splice(&plain, gio::OutputStreamSpliceFlags::CLOSE_TARGET, gio::Cancellable::NONE)?;
                Ok(folder.join("libraries.txt"))
            });
            match shown.await {
                Ok(file) => app.view_file(&file, false),
                Err(e) => app.toast(e.message()),
            }
        });
    }
}
