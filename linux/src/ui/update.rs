//! Looks for new versions on GitHub, tells about them in a bar above the panels, and installs one after a single click.

use super::icons::Icon;
use super::style::{background, blocking, spawn};
use super::{App, dialogs};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::signature;
use margib_core::store::{read_lines, write_lines};
use margib_core::text::{t, tf};
use margib_core::update::{self, FEED, FILE, Release, VERSION, is_system_installing};
use soup::prelude::*;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

const INSTALLER: &str = "/usr/libexec/margib-files/install-update";
const PROGRAM: &str = "/usr/bin/margib-files";
/// What the new version finds at its first start: the number it should have.
const NOTE: &str = "update.ini";
/// The version that the user asked for, until it is installed. The next start of the program goes on with it.
const WANTED: &str = "update-wanted.ini";
/// Between two looks whether the other installation has ended, and after how many of them nobody expects a restart.
const BUSY: Duration = Duration::from_secs(3);
const LATE: u32 = 20;
const EVERY: Duration = Duration::from_secs(4 * 3600);
/// Often enough to notice soon that the computer is online again; GitHub is only asked when it is time.
const RETRY: u32 = 600;
const LARGEST: usize = 100 << 20;

#[derive(Clone, Copy, Default, PartialEq, PartialOrd)]
enum State {
    #[default]
    None,
    Available,
    Loading,
    Checking,
    /// For the end of the work that a restart would interrupt
    Waiting,
    /// For the end of another installation, which may take an hour
    Busy,
    Installing,
    Ready,
    /// After a long wait: the new version opens the next time, or with the button
    Installed,
}

#[derive(Default)]
pub struct Updates {
    pub bar: gtk::Box,
    text: gtk::Label,
    progress: gtk::ProgressBar,
    news: gtk::Button,
    go: gtk::Button,
    cancel: gtk::Button,
    state: Cell<State>,
    found: RefCell<Option<Release>>,
    /// Goes up with every cancel, so late answers are recognised
    attempt: Cell<u32>,
    checked: Cell<Option<Instant>>,
    is_asking: Cell<bool>,
    restarts: Cell<bool>,
    /// The user asked for the update long ago, so the program does not restart by itself
    is_late: Cell<bool>,
}

fn unreachable() -> String {
    t("GitHub cannot be reached. Try again later.").to_string()
}

fn untrusted() -> String {
    t("The downloaded file is damaged or does not come from the author. Nothing was changed.").to_string()
}

/// A folder that stands in for GitHub in a trial, with releases.json and a folder for each version. Packages from it need
/// the signature of the author all the same.
fn trial_folder() -> Option<String> {
    std::env::var("MARGIB_UPDATE_FOLDER").ok().filter(|f| Path::new(f).is_absolute())
}

fn session() -> soup::Session {
    soup::Session::builder().user_agent("MarGibFiles").timeout(30).build()
}

/// The whole answer. `progress` gets the part that is there, from 0 to 1, and says whether to go on.
async fn fetch(address: &str, largest: usize, progress: impl Fn(f64) -> bool) -> Result<Vec<u8>, String> {
    if address.starts_with('/') {
        let path = PathBuf::from(address);
        let read = blocking(move || std::fs::read(path)).await;
        return read.ok().and_then(Result::ok).ok_or_else(unreachable);
    }
    let message = soup::Message::new("GET", address).map_err(|_| unreachable())?;
    if let Some(headers) = message.request_headers() {
        headers.append("Accept", "application/vnd.github+json, */*");
    }
    let stream = session().send_future(&message, glib::Priority::DEFAULT).await.map_err(|_| unreachable())?;
    if message.status() != soup::Status::Ok {
        return Err(unreachable());
    }
    let size = message.response_headers().map_or(0, |h| h.content_length()) as usize;
    let mut all = Vec::with_capacity(size.min(largest));
    loop {
        let part = stream.read_bytes_future(1 << 16, glib::Priority::DEFAULT).await.map_err(|_| unreachable())?;
        if part.is_empty() {
            return Ok(all);
        }
        all.extend_from_slice(&part);
        if all.len() > largest {
            return Err(untrusted());
        }
        if !progress(if size > 0 { all.len() as f64 / size as f64 } else { 0.0 }) {
            return Err(String::new());
        }
    }
}

fn is_half_installed() -> bool {
    let output = std::process::Command::new("dpkg-query").args(["--show", "--showformat=${db:Status-Status}", "margib-files"]).output();
    let status = output.map(|o| o.stdout).unwrap_or_default();
    [&b"half-installed"[..], b"unpacked", b"half-configured", b"triggers-awaited", b"triggers-pending"].contains(&status.as_slice())
}

/// Waits for the end of another installation, before asking for a password that could not be used yet. `tell` shows
/// the sentence and says whether anybody still wants to wait. True when the system is free.
pub async fn is_system_free(tell: impl Fn(&str) -> bool) -> bool {
    while background(is_system_installing).await {
        if !tell(t("The system is installing something now. The installation follows by itself.")) {
            return false;
        }
        glib::timeout_future(BUSY).await;
    }
    true
}

impl App {
    pub fn build_update_bar(self: &Rc<Self>) {
        let own = &self.updates;
        own.bar.set_css_classes(&["updatebar"]);
        own.bar.set_spacing(10);
        own.bar.set_visible(false);
        own.bar.append(&Icon::new("checkForUpdates", 18));
        own.text.set_hexpand(true);
        own.text.set_xalign(0.0);
        own.text.set_ellipsize(gtk::pango::EllipsizeMode::End);
        own.bar.append(&own.text);
        own.progress.set_valign(gtk::Align::Center);
        own.progress.set_size_request(140, -1);
        own.bar.append(&own.progress);
        own.go.add_css_class("primary");
        own.news.add_css_class("button");
        own.cancel.add_css_class("button");
        for button in [&own.news, &own.go, &own.cancel] {
            button.set_focusable(false);
            button.set_valign(gtk::Align::Center);
            own.bar.append(button);
        }
        let app = Rc::downgrade(self);
        own.go.connect_clicked(move |_| {
            if let Some(app) = app.upgrade() {
                app.start_update();
            }
        });
        let app = Rc::downgrade(self);
        own.cancel.connect_clicked(move |_| {
            if let Some(app) = app.upgrade() {
                app.stop_update();
            }
        });
        let app = Rc::downgrade(self);
        own.news.connect_clicked(move |_| {
            let Some(app) = app.upgrade() else { return };
            let page = app.updates.found.borrow().as_ref().map(|f| f.page.clone()).unwrap_or_default();
            gtk::UriLauncher::new(&page).launch(Some(&app.window), gio::Cancellable::NONE, |_| {});
        });
    }

    pub fn start_updates(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move { app.welcome().await });
        // A copy that the system did not install cannot be replaced by it
        if !Path::new(INSTALLER).exists() {
            return;
        }
        if self.options().check_updates || read_lines(WANTED).is_empty() {
            self.look_if_due();
        } else {
            let app = self.clone();
            spawn(async move { app.look().await.unwrap_or_default() });
        }
        let app = Rc::downgrade(self);
        glib::timeout_add_seconds_local(RETRY, move || match app.upgrade() {
            Some(app) => {
                app.look_if_due();
                glib::ControlFlow::Continue
            }
            None => glib::ControlFlow::Break,
        });
    }

    /// After an update: how it went. After a power cut in the middle of one: what to do.
    async fn welcome(self: Rc<Self>) {
        // Opened during an installation, it would take that for an interrupted one
        let mut quiet = 0;
        let is_broken = loop {
            match blocking(|| is_half_installed().then(is_system_installing)).await.unwrap_or(None) {
                None => break false,
                Some(false) if quiet == 3 => break true,
                Some(is_working) => quiet = if is_working { 0 } else { quiet + 1 },
            }
            glib::timeout_future_seconds(3).await;
        };
        let note = read_lines(NOTE).first().cloned();
        if note.is_some() {
            write_lines(NOTE, []);
        }
        if is_broken {
            let how = t("The last installation was interrupted. To finish it, open Terminal and enter this command:");
            dialogs::info(&self.window, t("MarGib Files was not updated."), &format!("{how}\n\nsudo dpkg --configure -a && sudo apt --fix-broken install"));
        } else if let Some(wanted) = note {
            if wanted == VERSION {
                self.toast(&tf("MarGib Files is now version {0}.", &[&VERSION]));
            } else {
                dialogs::info(&self.window, t("MarGib Files was not updated."), &tf("You have version {0}. Folders, tabs, theme and settings stay.", &[&VERSION]));
            }
        }
    }

    // Looking

    fn look_if_due(self: &Rc<Self>) {
        let own = &self.updates;
        let is_early = own.checked.get().is_some_and(|c| c.elapsed() < EVERY);
        if self.options().check_updates && own.state.get() <= State::Available && !is_early {
            let app = self.clone();
            spawn(async move { app.look().await.unwrap_or_default() });
        }
    }

    async fn look(self: &Rc<Self>) -> Result<(), String> {
        let folder = trial_folder();
        let feed = folder.as_ref().map_or(FEED.to_string(), |f| format!("{f}/releases.json"));
        let answer = fetch(&feed, 8 << 20, |_| true).await?;
        let own = &self.updates;
        own.checked.set(Some(Instant::now()));
        if own.state.get() <= State::Available {
            let found = update::newest(&String::from_utf8_lossy(&answer), VERSION, folder.as_deref());
            let state = if found.is_some() { State::Available } else { State::None };
            own.found.replace(found);
            self.set_update_state(state);
            if !read_lines(WANTED).is_empty() {
                if state == State::None { write_lines(WANTED, []) } else { self.start_update() }
            }
        }
        Ok(())
    }

    /// Asked by hand, so there is always an answer. The bar goes on by itself.
    pub fn check_for_updates(self: &Rc<Self>) {
        let own = &self.updates;
        if own.state.get() > State::Available {
            return self.toast(&own.text.text());
        }
        if own.is_asking.replace(true) {
            return;
        }
        let app = self.clone();
        spawn(async move {
            let note = app.show_note(t("Looking for a new version…"));
            let answer = app.look().await;
            app.hide_note(note);
            app.updates.is_asking.set(false);
            if app.updates.state.get() > State::Available {
                return;
            }
            let found = app.updates.found.borrow().as_ref().map(|f| f.version.clone());
            match (answer, found) {
                (Err(why), _) => dialogs::info(&app.window, &why, t("Check the internet connection.")),
                (_, None) => dialogs::info(&app.window, "MarGib Files", &tf("You have the newest version, {0}.", &[&VERSION])),
                (_, Some(version)) => {
                    let stay = tf("You have version {0}. Folders, tabs, theme and settings stay.", &[&VERSION]);
                    if dialogs::confirm(&app.window, &tf("MarGib Files {0} is available.", &[&version]), &stay, t("Update and Restart"), false).await {
                        app.start_update();
                    }
                }
            }
        });
    }

    // Installing

    fn start_update(self: &Rc<Self>) {
        let own = &self.updates;
        if own.state.get() == State::Installed {
            self.set_update_state(State::Ready);
            return self.restart_when_idle();
        }
        let Some(found) = own.found.borrow().clone().filter(|_| own.state.get() == State::Available) else { return };
        // Left from before the program was closed
        own.is_late.set(!read_lines(WANTED).is_empty());
        write_lines(WANTED, [found.version.clone()]);
        let attempt = own.attempt.get() + 1;
        own.attempt.set(attempt);
        own.progress.set_fraction(0.0);
        self.set_update_state(State::Loading);
        let app = self.clone();
        spawn(async move {
            match app.install_update(&found, attempt).await {
                Ok(()) => {}
                // Cancelled in the meantime
                Err(_) if app.updates.attempt.get() != attempt => {}
                Err(why) => {
                    write_lines(WANTED, []);
                    app.set_update_state(State::Available);
                    dialogs::info(&app.window, t("MarGib Files was not updated."), &why);
                }
            }
        });
    }

    fn stop_update(&self) {
        let own = &self.updates;
        if (State::Loading..State::Installing).contains(&own.state.get()) {
            own.attempt.set(own.attempt.get() + 1);
            write_lines(WANTED, []);
            self.set_update_state(State::Available);
        }
    }

    async fn install_update(self: &Rc<Self>, found: &Release, attempt: u32) -> Result<(), String> {
        let own = &self.updates;
        let go_on = || if own.attempt.get() == attempt { Ok(()) } else { Err(String::new()) };
        if !Path::new(INSTALLER).exists() {
            return Err(t("This copy was not installed from the package, so the system cannot replace it.").to_string());
        }
        let folder = glib::user_cache_dir().join("margib-files").join("update");
        let files = [folder.join(FILE), folder.join(format!("{FILE}.sig"))];
        let mark = fetch(&found.signature, 1 << 10, |_| true).await?;
        // It may be there from an attempt that the system had no time for
        let (place, [file, sign], own_mark) = (folder.clone(), files.clone(), mark.clone());
        let kept = move || std::fs::read(file).is_ok_and(|package| signature::is_signed(&package, &own_mark));
        let mut package = None;
        if !blocking(kept).await.unwrap_or(false) {
            let progress = |part| {
                own.progress.set_fraction(part);
                go_on().is_ok()
            };
            package = Some(fetch(&found.file, LARGEST, progress).await?);
        }
        go_on()?;
        self.set_update_state(State::Checking);
        let file = files[0].clone();
        let keep = move || {
            if package.as_ref().is_some_and(|p| !signature::is_signed(p, &mark)) {
                return Err(untrusted());
            }
            let write = || {
                std::fs::create_dir_all(place)?;
                package.map_or(Ok(()), |p| std::fs::write(file, p))?;
                std::fs::write(sign, mark)
            };
            write().map_err(|e: std::io::Error| e.to_string())
        };
        blocking(keep).await.map_err(|_| untrusted())??;

        let mut rounds = 0;
        loop {
            go_on()?;
            if !self.is_idle() {
                self.set_update_state(State::Waiting);
                glib::timeout_future(Duration::from_millis(500)).await;
                continue;
            }
            let is_busy = blocking(is_system_installing).await.unwrap_or(false);
            go_on()?;
            if !is_busy {
                self.set_update_state(State::Installing);
                let flags = gio::SubprocessFlags::STDERR_PIPE | gio::SubprocessFlags::STDOUT_SILENCE;
                let command = ["/usr/bin/pkexec".as_ref(), INSTALLER.as_ref(), files[0].as_os_str(), files[1].as_os_str()];
                let program = gio::Subprocess::newv(&command, flags).map_err(|e| e.message().to_string())?;
                let (_, errors) = program.communicate_utf8_future(None).await.map_err(|e| e.message().to_string())?;
                match if program.has_exited() { program.exit_status() } else { -1 } {
                    // The system has this version or a newer one already, and only a restart is missing
                    0 | 3 => break,
                    2 => return Err(untrusted()),
                    // Another installation was faster
                    4 => {}
                    126 | 127 => return Err(t("The system did not give permission to install the new version.").to_string()),
                    _ => return Err(format!("{}\n\n{}", t("The system could not install the new version."), errors.unwrap_or_default().trim()).trim().to_string()),
                }
            }
            self.set_update_state(State::Busy);
            glib::timeout_future(BUSY).await;
            rounds += 1;
            own.is_late.set(own.is_late.get() || rounds == LATE);
        }
        let _ = std::fs::remove_dir_all(&folder);
        write_lines(WANTED, []);
        write_lines(NOTE, [found.version.clone()]);
        if own.is_late.get() {
            self.set_update_state(State::Installed);
        } else {
            self.set_update_state(State::Ready);
            self.restart_when_idle();
        }
        Ok(())
    }

    /// Nothing is running that a restart would interrupt, and no question is open.
    fn is_idle(&self) -> bool {
        let asks = gtk::Window::list_toplevels().into_iter().filter_map(|w| w.downcast::<gtk::Window>().ok()).any(|w| w.is_visible() && w.is_modal());
        !self.queue.is_working() && !self.has_works() && !asks && !self.viewers.borrow().iter().any(|v| v.is_changed())
    }

    fn restart_when_idle(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            while !app.is_idle() {
                glib::timeout_future(Duration::from_millis(500)).await;
            }
            app.updates.restarts.set(true);
            app.window.close();
        });
    }

    fn set_update_state(&self, state: State) {
        self.updates.state.set(state);
        self.show_update();
    }

    /// Also after a change of the language.
    pub fn show_update(&self) {
        let own = &self.updates;
        let state = own.state.get();
        own.bar.set_visible(state != State::None);
        let found = own.found.borrow();
        let Some(found) = found.as_ref() else { return };
        let key = match state {
            State::Loading => "Downloading MarGib Files {0}…",
            State::Checking => "Checking MarGib Files {0}…",
            State::Waiting | State::Ready => "MarGib Files {0} starts as soon as the current work is finished.",
            State::Busy => "The system is installing something now. MarGib Files {0} will follow by itself.",
            State::Installed => "MarGib Files {0} is installed and opens the next time.",
            State::Installing => "Installing MarGib Files {0}…",
            State::None | State::Available => "MarGib Files {0} is available.",
        };
        own.text.set_text(&tf(key, &[&found.version]));
        own.news.set_label(t("What’s New"));
        let is_busy = state == State::Busy;
        own.text.set_tooltip_text(
            is_busy.then(|| t("It can take an hour or longer. You can go on working, only do not turn the computer off. The new version is already downloaded.")),
        );
        own.go.set_label(t(if state == State::Installed { "Restart Now" } else { "Update and Restart" }));
        own.cancel.set_label(t(if is_busy { "Later" } else { "Cancel" }));
        own.progress.set_visible(state == State::Loading);
        own.news.set_visible(state == State::Available && !found.page.is_empty());
        own.go.set_visible(matches!(state, State::Available | State::Installed));
        own.cancel.set_visible((State::Loading..State::Installing).contains(&state));
    }

    /// The new version takes the place of this process, so the desktop sees one program all the time.
    pub fn restart_if_updated(&self) {
        use std::os::unix::process::CommandExt;
        if self.updates.restarts.get() {
            let error = std::process::Command::new(PROGRAM).exec();
            eprintln!("{PROGRAM}: {error}");
        }
    }
}
