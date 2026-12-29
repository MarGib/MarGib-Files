//! Helps with what Git needs: its package, and logging in to GitHub in the browser. Everything begins with a click, the
//! system itself asks for the password of the administrator, and `gh` keeps what GitHub gives it.

use super::App;
use super::dialogs;
use super::git::details_of;
use super::style::{background, spawn};
use super::update::is_system_free;
use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::git::run::OLDEST;
use margib_core::git::setup;
use margib_core::names::size_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::ffi::OsStr;
use std::path::Path;
use std::pin::pin;
use std::rc::Rc;
use std::task::Poll;
use std::time::Duration;

/// The code comes in half a second; after this time it will not come any more.
const PATIENCE: Duration = Duration::from_secs(10);

/// One window that changes with every step. It answers with the number of the button, or with nothing when it is closed.
struct Guide {
    window: gtk::Window,
    text: gtk::Label,
    code: gtk::Label,
    bar: gtk::ProgressBar,
    note: gtk::Label,
    details: gtk::Box,
    line: gtk::Box,
    /// The title of the button that installs. The size comes to it a moment later.
    install: RefCell<String>,
    answer: RefCell<Option<oneshot::Sender<Option<usize>>>>,
    is_closed: Cell<bool>,
}

impl Guide {
    fn new(parent: &gtk::Window, title: &str) -> Rc<Self> {
        let (window, content) = dialogs::frame(parent, title, 540);
        window.set_modal(true);
        let guide = Rc::new(Guide {
            window,
            text: dialogs::text(""),
            code: gtk::Label::builder().css_classes(["onetime"]).selectable(true).visible(false).build(),
            bar: gtk::ProgressBar::builder().visible(false).build(),
            note: dialogs::text(""),
            details: gtk::Box::new(gtk::Orientation::Vertical, 0),
            line: gtk::Box::builder().spacing(8).halign(gtk::Align::End).margin_top(4).build(),
            install: Default::default(),
            answer: Default::default(),
            is_closed: Default::default(),
        });
        guide.note.set_visible(false);
        for part in
            [guide.text.upcast_ref::<gtk::Widget>(), guide.code.upcast_ref(), guide.bar.upcast_ref(), guide.note.upcast_ref(), guide.details.upcast_ref(), guide.line.upcast_ref()]
        {
            content.append(part);
        }
        let own = Rc::downgrade(&guide);
        guide.window.connect_close_request(move |_| {
            if let Some(guide) = own.upgrade() {
                guide.is_closed.set(true);
                guide.give(None);
            }
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(&guide);
        glib::timeout_add_local(Duration::from_millis(80), move || {
            let Some(guide) = own.upgrade().filter(|g| !g.is_closed.get()) else { return glib::ControlFlow::Break };
            if guide.bar.is_visible() {
                guide.bar.pulse();
            }
            glib::ControlFlow::Continue
        });
        guide
    }

    fn give(&self, answer: Option<usize>) {
        if let Some(sender) = self.answer.take() {
            let _ = sender.send(answer);
        }
    }

    /// The buttons from left to right; the last one but the first of the list is the one that Enter presses.
    fn offer(self: &Rc<Self>, buttons: &[String]) -> impl Future<Output = Option<usize>> + use<> {
        while let Some(old) = self.line.first_child() {
            self.line.remove(&old);
        }
        for (n, title) in buttons.iter().enumerate().rev() {
            let made = gtk::Button::builder().label(title).css_classes([if n == 0 { "primary" } else { "button" }]).build();
            let own = Rc::downgrade(self);
            made.connect_clicked(move |_| {
                if let Some(guide) = own.upgrade() {
                    guide.give(Some(n));
                }
            });
            self.line.append(&made);
            if n == 0 {
                self.window.set_default_widget(Some(&made));
                made.grab_focus();
            }
        }
        let (sender, answer) = oneshot::channel();
        self.answer.replace(Some(sender));
        if self.is_closed.get() {
            self.give(None);
        }
        async move { answer.await.ok().flatten() }
    }

    fn name_install(self: &Rc<Self>, title: &str, package: &'static str) {
        self.install.replace(title.into());
        let guide = self.clone();
        spawn(async move {
            let Some(size) = background(move || setup::download_size(package)).await else { return };
            let title = guide.install.borrow().clone();
            let full = format!("{title} ({})", size_text(size as i64));
            if let Some(button) = guide.line.last_child().and_downcast::<gtk::Button>().filter(|b| b.label().is_some_and(|l| l == title)) {
                button.set_label(&full);
            }
            guide.install.replace(full);
        });
    }

    fn work(&self, text: Option<&str>) {
        self.bar.set_visible(text.is_some());
        self.tell(text.unwrap_or_default(), "");
    }

    fn tell(&self, note: &str, details: &str) {
        self.note.set_text(note);
        self.note.set_visible(!note.is_empty());
        while let Some(old) = self.details.first_child() {
            self.details.remove(&old);
        }
        if !details.trim().is_empty() {
            self.details.append(&gtk::Expander::builder().label(t("Show details")).child(&details_of(details.trim())).build());
        }
    }

    /// Installs a package. True when it is there.
    async fn install(self: &Rc<Self>, package: &'static str) -> bool {
        drop(self.offer(&[]));
        let tell = |sentence: &str| {
            self.work(Some(sentence));
            !self.is_closed.get()
        };
        if !is_system_free(tell).await || self.is_closed.get() {
            return false;
        }
        self.work(Some(t("Installing. The system asks for the password of the administrator.")));
        let command = setup::install_command(package).map(OsStr::new);
        let flags = gio::SubprocessFlags::STDOUT_SILENCE | gio::SubprocessFlags::STDERR_PIPE;
        let result = match gio::Subprocess::newv(&command, flags) {
            Ok(program) => program.communicate_utf8_future(None).await.map(|(_, words)| (program.exit_status(), words.unwrap_or_default().to_string())),
            Err(e) => Err(e),
        };
        self.work(None);
        match result {
            Ok((0, _)) => return true,
            // The user closed the question, or the password was not right
            Ok((126 | 127, _)) => self.tell(t("Nothing was installed, because the system did not get the password."), ""),
            Ok((_, words)) => self.tell(t("It could not be installed."), &words),
            Err(e) => self.tell(t("It could not be installed."), e.message()),
        }
        false
    }
}

/// The first of two answers.
async fn either<A, B>(a: impl Future<Output = A>, b: impl Future<Output = B>) -> Result<A, B> {
    let (mut a, mut b) = (pin!(a), pin!(b));
    std::future::poll_fn(|task| {
        if let Poll::Ready(a) = a.as_mut().poll(task) {
            return Poll::Ready(Ok(a));
        }
        b.as_mut().poll(task).map(Err)
    })
    .await
}

enum Login {
    Done,
    /// The user has closed the window
    Left,
    /// The words of `gh`
    Failed(String),
    /// No code came
    Silent,
}

/// Logs in with `gh`, which waits for the browser and then keeps what GitHub gives it.
async fn log_in(app: &Rc<App>, guide: &Rc<Guide>, gh: &OsStr) -> Login {
    let run = |arguments: &[&str]| {
        let launcher = gio::SubprocessLauncher::new(gio::SubprocessFlags::STDOUT_SILENCE | gio::SubprocessFlags::STDERR_PIPE);
        // The browser opens only with the button
        launcher.setenv("GH_BROWSER", "true", true);
        launcher.setenv("NO_COLOR", "1", true);
        launcher.spawn(&std::iter::once(gh).chain(arguments.iter().map(OsStr::new)).collect::<Vec<_>>())
    };
    let program = match run(&setup::LOGIN) {
        Ok(program) => program,
        Err(e) => return Login::Failed(e.message().into()),
    };
    let words = Rc::new(RefCell::new(String::new()));
    let (send, code) = oneshot::channel();
    if let Some(output) = program.stderr_pipe() {
        let words = words.clone();
        spawn(async move {
            let mut send = Some(send);
            let lines = gio::DataInputStream::new(&output);
            while let Ok(Some(line)) = lines.read_line_utf8_future(glib::Priority::DEFAULT).await {
                if let Some(code) = setup::login_code(&line)
                    && let Some(send) = send.take()
                {
                    let _ = send.send(code.to_string());
                }
                *words.borrow_mut() += &format!("{line}\n");
            }
        });
    }
    let code = async { either(code, glib::timeout_future(PATIENCE)).await.ok().and_then(Result::ok) };
    guide.work(Some(t("Asking GitHub for a code…")));
    let Ok(code) = either(code, guide.offer(&[])).await else {
        program.force_exit();
        return Login::Left;
    };
    guide.work(None);
    let Some(code) = code else {
        let is_over = program.has_exited();
        program.force_exit();
        let words = words.take();
        return if is_over || !words.trim().is_empty() { Login::Failed(words) } else { Login::Silent };
    };

    guide.text.set_text(t("GitHub will ask for this code in the browser:"));
    guide.code.set_text(&code);
    guide.code.set_visible(true);
    let over = program.wait_future();
    let mut over = pin!(over);
    let result = loop {
        match either(over.as_mut(), guide.offer(&[t("Copy the Code and Open the Browser").into(), t("Cancel").into()])).await {
            Ok(_) if program.is_successful() => break Login::Done,
            Ok(_) => break Login::Failed(words.take()),
            Err(Some(0)) => {
                guide.window.clipboard().set_text(&code);
                app.open_link(setup::DEVICE_PAGE);
                guide.work(Some(t("The code is copied. Waiting until you finish in the browser…")));
            }
            Err(_) => {
                program.force_exit();
                break Login::Left;
            }
        }
    };
    guide.code.set_visible(false);
    guide.work(None);
    if !matches!(result, Login::Done) {
        return result;
    }
    match run(&setup::LET_GIT_USE_IT) {
        Ok(program) if program.wait_future().await.is_ok() && program.is_successful() => Login::Done,
        Ok(_) => Login::Failed(String::new()),
        Err(e) => Login::Failed(e.message().into()),
    }
}

impl App {
    /// Git is missing or too old.
    pub fn offer_git(self: &Rc<Self>, parent: &gtk::Window) {
        let (app, guide) = (self.clone(), Guide::new(parent, "Git"));
        spawn(async move {
            guide.text.set_text(&match app.old_git() {
                Some((a, b)) => tf("The installed Git ({0}) is too old. Version {1} or newer is needed.", &[&format!("{a}.{b}"), &format!("{}.{}", OLDEST.0, OLDEST.1)]),
                None => t("This folder is a Git repository. To show branches and changes, the program Git is needed. It is free.").into(),
            });
            guide.window.present();
            guide.name_install(t("Install Git"), "git");
            loop {
                let install = guide.install.borrow().clone();
                match guide.offer(&[install, t("Terminal").into(), t("Close").into()]).await {
                    Some(0) => {
                        if guide.install("git").await {
                            app.find_git_program();
                            break;
                        }
                    }
                    Some(1) => {
                        app.terminal("sudo apt install git");
                        // The window looks again when the user comes back
                        let _ = guide.offer(&[t("Check Again").into()]).await;
                        app.find_git_program();
                        break;
                    }
                    _ => break,
                }
            }
            guide.window.close();
        });
    }

    /// GitHub has refused. True when the user has logged in, so what was refused can be tried again.
    pub async fn log_in_to_github(self: &Rc<Self>, parent: &gtk::Window, folder: &Path) -> bool {
        let guide = Guide::new(parent, t("GitHub did not let Git in"));
        guide.window.present();
        let find = || background(|| glib::find_program_in_path("gh"));
        let mut gh = find().await;
        if gh.is_none() {
            guide.name_install(t("Install and Log In"), "gh");
        }
        let is_done = loop {
            let own_key = t("I Have an SSH Key").to_string();
            let (text, first) = match &gh {
                None => (t("To log in with the browser, a small free program of GitHub is needed. Its name is gh.").to_string(), guide.install.borrow().clone()),
                Some(_) => (
                    t("You can log in with the browser. The program gh keeps the login and writes in the settings of Git that it helps with GitHub.").to_string(),
                    t("Log In with the Browser").into(),
                ),
            };
            guide.text.set_text(&text);
            match guide.offer(&[first, own_key, t("Close").into()]).await {
                Some(0) if gh.is_none() => {
                    if !guide.install("gh").await {
                        continue;
                    }
                    gh = find().await;
                }
                Some(0) => {}
                Some(1) => {
                    super::help::show(self, Some("git"));
                    break false;
                }
                _ => break false,
            }
            let Some(program) = &gh else { continue };
            match log_in(self, &guide, program.as_os_str()).await {
                Login::Done => break true,
                Login::Left => break false,
                Login::Failed(words) => guide.tell(t("Logging in did not work."), &words),
                Login::Silent => {
                    guide.text.set_text(t("The code did not come. The same can be done in the terminal:"));
                    if guide.offer(&[t("Terminal").into(), t("Close").into()]).await == Some(0) {
                        self.terminal_in(folder, setup::LOGIN_COMMAND);
                    }
                    break false;
                }
            }
        };
        guide.window.close();
        is_done
    }
}
