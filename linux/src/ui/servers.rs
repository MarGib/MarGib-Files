//! Servers: the list of saved ones, and connecting. The system attaches them, so a panel shows them like any folder.

use super::panel::Cursor;
use super::style::{background, blocking, spawn};
use super::tools::field;
use super::{App, dialogs, label, set_name};
use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::connection::{self, Contact, server_with};
use margib_core::disks;
use margib_core::log::{self, Area};
use margib_core::names::add_place;
use margib_core::sites::{self, PROTOCOLS, Site, clean_host, share_address, usual_port};
use margib_core::text::{t, tf};
use margib_core::transfer::Refusal;
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

/// What the user typed for one connection.
#[derive(Clone)]
struct Login {
    user: String,
    password: String,
    keep: bool,
    is_anonymous: bool,
}

impl Login {
    fn of(site: &Site, password: &str) -> Self {
        Self { user: site.user.clone(), password: password.into(), keep: site.keeps_password, is_anonymous: site.is_anonymous() }
    }
}

/// Why a server is not connected, in words for the user.
enum Failure {
    /// The user knows already
    GaveUp,
    /// Only the user can help
    Refused(String),
    Silent(String),
}

/// Servers of this run of the program.
#[derive(Default)]
pub struct Servers {
    /// By their folders. None is one that the user has left
    logins: RefCell<HashMap<PathBuf, Option<Login>>>,
    /// When they answered last
    heard: RefCell<HashMap<PathBuf, Instant>>,
    /// Being connected right now
    busy: RefCell<HashSet<PathBuf>>,
}

/// A server that has just answered is not asked whether it is there
const FRESH: Duration = Duration::from_secs(60);

impl App {
    /// Makes sure that the server of a path is there, and connects it once more when it is not. Asks the user nothing
    /// unless `asks`. The error says why it is not there. Whatever is not on a server is there at once.
    pub async fn reach(self: &Rc<Self>, path: &Path, asks: bool) -> Result<(), Refusal> {
        let Some(server) = server_with(path) else { return Ok(()) };
        // An SFTP server disappears a moment after its connection, and another panel may have connected it again by then
        let mut failures = 0;
        loop {
            if self.servers.busy.borrow().contains(&server) {
                glib::timeout_future(Duration::from_millis(100)).await;
                continue;
            }
            if !disks::is_attached(&server) {
                break;
            }
            if self.servers.heard.borrow().get(&server).is_some_and(|when| when.elapsed() < FRESH) {
                return Ok(());
            }
            let own = server.clone();
            let contact = background(move || {
                let contact = connection::contact(&own);
                if contact == Contact::Silent {
                    connection::cut(&own);
                }
                contact
            });
            if contact.await == Contact::Here {
                self.hear(&server);
                return Ok(());
            }
            // The system keeps SMB and FTP servers attached, whether they answer or not
            failures += 1;
            if failures == 30 {
                log::error(Area::Server, "silent", &[("server", &sites::address_of(&server).unwrap_or_default())]);
                return Err(Refusal { why: silence().into(), is_final: false });
            }
            glib::timeout_future(Duration::from_millis(100)).await;
        }
        let address = sites::address_of(&server).unwrap_or_default();
        let site = site_of(&address);
        let login = match self.servers.logins.borrow().get(&server) {
            Some(None) if !asks => return Err(Refusal { why: t("Connection interrupted").into(), is_final: true }),
            Some(Some(login)) => Some(login.clone()),
            _ => site.as_ref().map(|s| Login::of(s, "")),
        };
        let name = site.map_or_else(|| sites::host_of(&address).to_string(), |s| s.name);
        self.servers.busy.borrow_mut().insert(server.clone());
        let mut result = self.attach(&address, &name, login.clone(), asks).await;
        // The password has been changed since then
        if asks
            && matches!(result, Err(Failure::Refused(_)))
            && let Some(old) = login.filter(|l| !l.password.is_empty())
        {
            self.servers.logins.borrow_mut().remove(&server);
            result = self.attach(&address, &name, Some(Login { password: String::new(), ..old }), asks).await;
        }
        self.servers.busy.borrow_mut().remove(&server);
        match result {
            Ok(_) => Ok(()),
            Err(Failure::Silent(why)) => Err(Refusal { why, is_final: false }),
            Err(Failure::Refused(why)) => Err(Refusal { why, is_final: true }),
            Err(Failure::GaveUp) => Err(Refusal { why: t("The server asks for a password or a code.").into(), is_final: true }),
        }
    }

    /// Work that may wait for the server of the path. When the server says nothing at all, it is cut off, so the work ends with an error.
    pub async fn work_at<T: Send + 'static>(self: &Rc<Self>, path: &Path, work: impl FnOnce() -> T + Send + 'static) -> T {
        const SILENCE: Duration = Duration::from_secs(10);
        let is_done = Rc::new(Cell::new(false));
        if let Some(server) = server_with(path) {
            let is_done = is_done.clone();
            spawn(async move {
                loop {
                    glib::timeout_future(SILENCE).await;
                    if is_done.get() {
                        return;
                    }
                    let own = server.clone();
                    background(move || {
                        if connection::contact(&own) == Contact::Silent {
                            connection::cut(&own);
                        }
                    })
                    .await;
                }
            });
        }
        let result = background(work).await;
        is_done.set(true);
        result
    }

    /// The server of the path has just answered.
    pub fn hear(&self, path: &Path) {
        if let Some(server) = server_with(path) {
            self.servers.heard.borrow_mut().insert(server, Instant::now());
        }
    }

    /// Something went wrong on the server of the path, so it is asked before the next thing.
    pub fn doubt(&self, path: &Path) {
        if let Some(server) = server_with(path) {
            self.servers.heard.borrow_mut().remove(&server);
        }
    }

    /// The user does not want this server any more, so nothing connects it by itself.
    pub fn forget_server(self: &Rc<Self>, path: &Path) {
        self.leave_webs_of(path);
        if let Some(server) = server_with(path) {
            self.servers.logins.borrow_mut().insert(server, None);
        }
    }

    /// Shows a folder. A server that is not attached any more is connected first.
    pub fn visit(self: &Rc<Self>, side: usize, path: &Path) {
        match sites::address_of(path).filter(|_| !disks::is_attached(path)) {
            Some(address) => self.open_server(side, address),
            None => self.navigate(side, path),
        }
    }

    /// Opens an address such as `sftp://jan@example.org/folder`, with what is saved about its server.
    pub fn open_server(self: &Rc<Self>, side: usize, address: String) {
        let site = site_of(&address);
        let name = site.as_ref().map_or_else(|| sites::host_of(&address).to_string(), |s| s.name.clone());
        let app = self.clone();
        spawn(async move {
            if let Err(why) = app.connect_to(side, &address, &name, site.map(|s| Login::of(&s, ""))).await {
                dialogs::info(&app.window, &name, &why);
            }
        });
    }

    pub fn show_sites(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            let mut failed = None;
            while let Some((site, password)) = choose(&app, failed.take()).await {
                match app.connect_to(app.active(), &site.uri(), &site.name, Some(Login::of(&site, &password))).await {
                    Ok(()) => break,
                    Err(why) => failed = Some(Failed { site, password, why }),
                }
            }
        });
    }

    pub fn connect_share(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move {
            let check = |text: &str| share_address(text).is_none().then(|| t("Enter the server and the share.").to_string());
            let title = t("Connect to a Windows share");
            let Some(typed) = dialogs::ask(&app.window, title, t("Enter the server and the share."), "smb://", t("Connect"), 0, check).await else { return };
            if let Some(address) = share_address(&typed)
                && let Err(why) = app.connect_to(app.active(), &address, &typed, None).await
            {
                dialogs::info(&app.window, &typed, &why);
            }
        });
    }

    /// Attaches the server when it is not there yet, and shows its folder in a panel.
    /// The error is for the user, who gets none after giving up.
    async fn connect_to(self: &Rc<Self>, side: usize, address: &str, name: &str, login: Option<Login>) -> Result<(), String> {
        match self.attach(address, name, login, true).await {
            Ok(path) => {
                // An address can also be the one of a file
                let own = path.clone();
                if let (true, Some(folder)) = (background(move || own.is_file()).await, path.parent()) {
                    self.navigate_to(side, folder, Cursor { name: path.file_name().map(Into::into), row: None });
                } else {
                    self.navigate(side, &path);
                }
                Ok(())
            }
            Err(Failure::GaveUp) => Ok(()),
            Err(Failure::Refused(why) | Failure::Silent(why)) => Err(why),
        }
    }

    /// Gives back the folder of the address. Without `asks` nobody is there to answer questions.
    async fn attach(self: &Rc<Self>, address: &str, name: &str, login: Option<Login>, asks: bool) -> Result<PathBuf, Failure> {
        let file = gio::File::for_uri(address);
        let note = asks.then(|| self.show_note(t("Connecting…")));
        let is_wrong = Rc::new(Cell::new(false));
        let used = Rc::new(RefCell::new(None));
        let operation = self.answers(address, name, login.clone(), asks, is_wrong.clone(), used.clone());
        let result = file.mount_enclosing_volume_future(gio::MountMountFlags::NONE, Some(&operation)).await;
        note.into_iter().for_each(|n| self.hide_note(n));
        let why = match result {
            Err(e) if !e.matches(gio::IOErrorEnum::AlreadyMounted) => e,
            _ => match file.path() {
                Some(path) => {
                    let address = address.to_string();
                    let top = move || gio::File::for_uri(&address).find_enclosing_mount(gio::Cancellable::NONE).ok()?.root().path();
                    if let Some(root) = blocking(top).await.ok().flatten() {
                        add_place(root, name.into());
                    }
                    if let Some(server) = server_with(&path) {
                        let login = used.take().or(login).unwrap_or_else(|| Login { user: String::new(), password: String::new(), keep: false, is_anonymous: false });
                        self.servers.logins.borrow_mut().insert(server, Some(login));
                    }
                    self.hear(&path);
                    return Ok(path);
                }
                None => glib::Error::new(gio::IOErrorEnum::NotMounted, ""),
            },
        };
        if is_wrong.get() {
            return Err(Failure::Refused(t("The server did not accept the user or the password.").into()));
        }
        if why.matches(gio::IOErrorEnum::FailedHandled) || why.matches(gio::IOErrorEnum::Cancelled) {
            return Err(Failure::GaveUp);
        }
        log::error(Area::Server, &format!("gio:{}", why.code()), &[("server", address), ("msg", why.message())]);
        // Ubuntu has these packages from the beginning, but they can be removed
        let is_unknown = !gio::Vfs::default().supported_uri_schemes().iter().any(|s| address.starts_with(&format!("{s}:")));
        if is_unknown || why.matches(gio::IOErrorEnum::NotMounted) {
            let command = "sudo apt install gvfs-backends gvfs-fuse";
            return Err(Failure::Refused(format!("{}\n\n{command}", t("To open servers, open Terminal and enter this command:"))));
        }
        // Before the login it is the answer to the wish for encryption. Some servers say that the login has to be first
        if address.starts_with("ftps:") && used.borrow().is_none() && (why.matches(gio::IOErrorEnum::NotSupported) || why.matches(gio::IOErrorEnum::PermissionDenied)) {
            return Err(Failure::Refused(
                t("The server does not offer encryption. No password was sent. If you want to connect without encryption, choose FTP instead of FTPS.").into(),
            ));
        }
        // Only the words tell that the key has changed: the error is the same as for a broken connection
        const REFUSED: &str = "Host key verification failed";
        if [REFUSED, &glib::dgettext(Some("gvfs"), REFUSED)].contains(&why.message()) {
            let text = tf(
                "The key of the server {0} is not the same as before. Somebody may be pretending to be the server, or the company has changed the key. Ask the company before you connect.",
                &[&sites::host_of(address)],
            );
            if !asks {
                return Err(Failure::Refused(text));
            }
            dialogs::info(&self.window, name, &text);
            return Err(Failure::GaveUp);
        }
        // The system does not say that SFTP is what is missing
        if asks && self.offer_shell(address, used.take().or(login).map(|l| l.password)).await {
            return Err(Failure::GaveUp);
        }
        Err(if why.matches(gio::IOErrorEnum::PermissionDenied) { Failure::Refused(no_answer(&why)) } else { Failure::Silent(no_answer(&why)) })
    }

    /// Gives the server what was typed, or asks for it, and lets the user decide about unknown servers.
    fn answers(self: &Rc<Self>, address: &str, name: &str, login: Option<Login>, asks: bool, is_wrong: Rc<Cell<bool>>, used: Rc<RefCell<Option<Login>>>) -> gio::MountOperation {
        let operation = gio::MountOperation::new();
        let (app, name, is_saved) = (self.clone(), name.to_string(), login.is_some());
        let (login, tried) = (RefCell::new(login), Cell::new(false));
        operation.connect_ask_password(move |operation, question, user, _, flags| {
            // Otherwise the default handler would refuse in the meantime
            operation.stop_signal_emission_by_name("ask-password");
            let is_key = is_one_of(question, &KEY);
            if is_key || is_one_of(question, &CODE) {
                if !asks {
                    return operation.reply(gio::MountOperationResult::Aborted);
                }
                // A password in the form is the one of the account. Without an answer the next key comes, and at last the account
                let is_left_out = is_key && login.borrow().as_ref().is_some_and(|l| !l.password.is_empty());
                let (app, operation, name) = (app.clone(), operation.clone(), name.clone());
                return spawn(async move {
                    let prompt = t(if is_key { "Password of the key:" } else { "One-time code:" });
                    let typed = if is_left_out { Some(String::new()) } else { dialogs::password(&app.window, &name, prompt, t("Connect"), false, "").await };
                    operation.set_password(typed.as_deref());
                    operation.set_password_save(gio::PasswordSave::Never);
                    operation.reply(if typed.is_some() { gio::MountOperationResult::Handled } else { gio::MountOperationResult::Aborted });
                });
            }
            let again = tried.replace(true);
            if again && is_saved {
                is_wrong.set(true);
                return operation.reply(gio::MountOperationResult::Aborted);
            }
            let is_known = login.borrow().as_ref().is_some_and(|l| !l.password.is_empty() || l.is_anonymous);
            if !asks && !is_known {
                return operation.reply(gio::MountOperationResult::Aborted);
            }
            let (app, operation, login, used) = (app.clone(), operation.clone(), login.take(), used.clone());
            let (name, user) = (name.clone(), user.to_string());
            spawn(async move {
                let login = match login {
                    Some(mut login) => {
                        if login.password.is_empty() && !login.is_anonymous && flags.contains(gio::AskPasswordFlags::NEED_PASSWORD) {
                            match dialogs::password(&app.window, if login.user.is_empty() { &name } else { &login.user }, t("Password:"), t("Connect"), false, "").await {
                                Some(typed) => login.password = typed,
                                None => return operation.reply(gio::MountOperationResult::Aborted),
                            }
                        }
                        login
                    }
                    None => match ask_login(&app, &name, &user, again).await {
                        Some(login) => login,
                        None => return operation.reply(gio::MountOperationResult::Aborted),
                    },
                };
                // Windows writes a user of a domain in this way
                let (domain, user) = login.user.split_once('\\').unwrap_or(("", &login.user));
                if !domain.is_empty() {
                    operation.set_domain(Some(domain));
                }
                operation.set_anonymous(login.is_anonymous && flags.contains(gio::AskPasswordFlags::ANONYMOUS_SUPPORTED));
                if login.is_anonymous || !user.is_empty() {
                    operation.set_username(Some(if login.is_anonymous { "anonymous" } else { user }));
                }
                operation.set_password(Some(&login.password));
                used.replace(Some(login.clone()));
                operation.set_password_save(if login.keep { gio::PasswordSave::Permanently } else { gio::PasswordSave::Never });
                operation.reply(gio::MountOperationResult::Handled);
            });
        });
        let (app, host) = (self.clone(), sites::host_of(address).to_string());
        operation.connect_local("ask-question", false, move |values| {
            let operation = values[0].get::<gio::MountOperation>().ok()?;
            operation.stop_signal_emission_by_name("ask-question");
            if !asks {
                operation.reply(gio::MountOperationResult::Aborted);
                return None;
            }
            let question = values[1].get::<String>().unwrap_or_default();
            let choices = values[2].get::<Vec<String>>().unwrap_or_default();
            let (app, host) = (app.clone(), host.clone());
            spawn(async move {
                // The system asks in long words, and names the server in them. Another name is of a server on the way there
                let key = sites::fingerprint(&question).filter(|_| question.contains(host.split(':').next().unwrap_or_default()));
                let answer = match key {
                    Some(key) => {
                        let text = tf("Fingerprint of the key: {0}\n\nCompare it with the one that the hosting company gives.", &[&key]);
                        dialogs::confirm_unlikely(&app.window, &tf("First connection to {0}", &[&host]), &text, t("Connect")).await.then_some(0)
                    }
                    None => ask(&app, &question, &choices).await,
                };
                match answer {
                    Some(choice) => {
                        operation.set_choice(choice);
                        operation.reply(gio::MountOperationResult::Handled);
                    }
                    None => operation.reply(gio::MountOperationResult::Aborted),
                }
            });
            None
        });
        operation
    }

    /// Leaves the server of the active panel, or the only one there is.
    pub fn disconnect(self: &Rc<Self>) {
        match self.server_to_leave() {
            Some(server) => self.eject(&server),
            None => self.toast(t("No server is connected.")),
        }
    }
}

/// The system asks for these with the same signal as for the password of an account, and only the words differ.
const KEY: [&str; 2] = ["Authentication Required\nEnter passphrase for secure key for “%s” on “%s”:", "Authentication Required\nEnter passphrase for secure key for “%s”:"];
const CODE: [&str; 2] = ["Enter verification code for %s on %s", "Enter verification code for %s"];

fn is_one_of(question: &str, texts: &[&str]) -> bool {
    let fits = |text: &str| {
        text.split('%')
            .enumerate()
            .all(|(n, part)| question.contains(if n == 0 { part } else { part.trim_start_matches(|c: char| c.is_ascii_digit() || c == '$').trim_start_matches('s') }))
    };
    texts.iter().any(|text| fits(text) || fits(&glib::dgettext(Some("gvfs"), *text)))
}

fn silence() -> &'static str {
    t("The server does not answer. Check the address, the port and the network.")
}

/// What is saved about the server of an address.
fn site_of(address: &str) -> Option<Site> {
    sites::load().into_iter().find(|s| address.strip_prefix(&s.address()).is_some_and(|rest| rest.is_empty() || rest.starts_with('/')))
}

/// Why a server was not reached. The words of the system are added when they say more than that.
fn no_answer(why: &glib::Error) -> String {
    use gio::IOErrorEnum::*;
    if [HostNotFound, ConnectionRefused, TimedOut, HostUnreachable, NetworkUnreachable].iter().any(|kind| why.matches(*kind)) || why.message() == "Connection failed" {
        return silence().into();
    }
    if why.matches(PermissionDenied) {
        return t("The server did not accept the user or the password.").into();
    }
    why.message().into()
}

/// Who connects to a Windows share. Nobody means a guest.
async fn ask_login(app: &Rc<App>, name: &str, user: &str, again: bool) -> Option<Login> {
    let (window, content) = dialogs::frame(&app.window, name, 460);
    window.set_modal(true);
    let user = entry(if user == "guest" { "" } else { user });
    let password = gtk::PasswordEntry::builder().show_peek_icon(true).activates_default(true).css_classes(["field"]).build();
    let keep = gtk::CheckButton::with_label(t("Remember in the keyring"));
    content.append(&field(t("User:"), &user));
    content.append(&titled(t("Password:"), &password));
    content.append(&keep);
    if again {
        content.append(&gtk::Label::builder().label(t("The server did not accept the user or the password.")).css_classes(["problem"]).xalign(0.0).wrap(true).build());
    }
    let (answer, receiver) = dialogs::Answer::new(&window);
    dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Connect"), "primary", Some(()))]);
    window.present();
    if user.text().is_empty() {
        user.grab_focus()
    } else {
        password.grab_focus()
    };
    receiver.await.ok()?;
    let user = user.text().trim().to_string();
    Some(Login { is_anonymous: user.is_empty(), user, password: password.text().into(), keep: keep.is_active() })
}

/// A question of the system, such as about a server that it does not know. Its answers are in the order in which it gives them.
async fn ask(app: &Rc<App>, question: &str, choices: &[String]) -> Option<i32> {
    let (title, more) = question.split_once('\n').unwrap_or((question, ""));
    let (window, content) = dialogs::frame(&app.window, title, 620);
    window.set_modal(true);
    let body = dialogs::text(more.trim());
    body.set_selectable(true);
    body.set_focusable(false);
    content.append(&body);
    let (answer, receiver) = dialogs::Answer::new(&window);
    let list: Vec<_> = choices.iter().enumerate().rev().map(|(n, title)| (title.as_str(), "button", Some(n as i32))).collect();
    dialogs::buttons(&content, &answer, &list);
    // Nobody accepts an unknown server by pressing Enter
    window.set_default_widget(None::<&gtk::Widget>);
    window.present();
    receiver.await.ok()
}

// ── The window with saved servers ──

/// What was typed for a connection that did not succeed.
struct Failed {
    site: Site,
    password: String,
    why: String,
}

struct Form {
    window: gtk::Window,
    sites: RefCell<Vec<Site>>,
    list: gtk::ListBox,
    none: gtk::Label,
    name: gtk::Entry,
    protocol: gtk::DropDown,
    host: gtk::Entry,
    port: gtk::Entry,
    user: gtk::Entry,
    password: gtk::PasswordEntry,
    keep: gtk::CheckButton,
    folder: gtk::Entry,
    /// About the password of the chosen protocol
    hint: gtk::Label,
    /// Why the last attempt did not succeed
    problem: gtk::Label,
    sender: RefCell<Option<oneshot::Sender<(Site, String)>>>,
}

fn entry(text: &str) -> gtk::Entry {
    gtk::Entry::builder().text(text).css_classes(["field"]).activates_default(true).hexpand(true).build()
}

pub fn titled(title: &str, widget: &(impl IsA<gtk::Widget> + IsA<gtk::Accessible>)) -> gtk::Box {
    let column = gtk::Box::new(gtk::Orientation::Vertical, 4);
    column.append(&label(title, "small"));
    column.append(widget);
    widget.update_property(&[gtk::accessible::Property::Label(title)]);
    column
}

async fn choose(app: &Rc<App>, failed: Option<Failed>) -> Option<(Site, String)> {
    let (window, content) = dialogs::frame(&app.window, t("FTP, FTPS and SFTP sites"), 740);
    window.set_modal(true);
    let (sender, receiver) = oneshot::channel();
    let list = gtk::ListBox::builder().css_classes(["sites"]).build();
    set_name(&list, t("FTP, FTPS and SFTP sites"));
    let form = Rc::new(Form {
        window: window.clone(),
        sites: RefCell::new(sites::load()),
        none: gtk::Label::builder().label(t("No saved sites yet")).css_classes(["note"]).wrap(true).margin_top(20).build(),
        list,
        name: entry(""),
        protocol: gtk::DropDown::from_strings(&PROTOCOLS),
        host: entry(""),
        port: entry("22"),
        user: entry(""),
        password: gtk::PasswordEntry::builder().show_peek_icon(true).activates_default(true).css_classes(["field"]).build(),
        keep: gtk::CheckButton::with_label(t("Remember in the keyring")),
        folder: entry("/"),
        hint: gtk::Label::builder().xalign(0.0).wrap(true).build(),
        problem: gtk::Label::builder().css_classes(["problem"]).xalign(0.0).wrap(true).visible(false).selectable(true).focusable(false).build(),
        sender: RefCell::new(Some(sender)),
    });
    form.port.set_max_width_chars(6);
    form.port.set_width_chars(6);

    let both = gtk::Box::new(gtk::Orientation::Horizontal, 18);
    both.append(
        &gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).overflow(gtk::Overflow::Hidden).width_request(210).child(&form.list).css_classes(["box"]).build(),
    );
    let fields = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(9).hexpand(true).build();
    fields.append(&field(t("Name:"), &form.name));
    let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
    line.append(&titled(t("Protocol:"), &form.protocol));
    line.append(&field(t("Server:"), &form.host));
    let port = field(t("Port:"), &form.port);
    port.set_hexpand(false);
    form.port.set_hexpand(false);
    line.append(&port);
    fields.append(&line);
    fields.append(&field(t("User:"), &form.user));
    fields.append(&titled(t("Password:"), &form.password));
    fields.append(&form.hint);
    fields.append(&form.keep);
    fields.append(&field(t("Folder:"), &form.folder));
    both.append(&fields);
    content.append(&both);
    content.append(&form.problem);

    let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).margin_top(4).build();
    let acts: [(_, _, fn(&Rc<Form>)); 4] =
        [("Remove", "button", |f| f.remove()), ("Save", "button", |f| f.save()), ("Cancel", "button", |f| f.window.close()), ("Connect", "primary", |f| f.connect())];
    for (title, class, act) in acts {
        let button = gtk::Button::builder().label(t(title)).css_classes([class]).build();
        let own = Rc::downgrade(&form);
        button.connect_clicked(move |_| {
            if let Some(form) = own.upgrade() {
                act(&form);
            }
        });
        line.append(&button);
        if title == "Connect" {
            window.set_default_widget(Some(&button));
        }
    }
    content.append(&line);

    let own = Rc::downgrade(&form);
    form.protocol.connect_selected_notify(move |_| {
        if let Some(form) = own.upgrade() {
            form.show_protocol();
        }
    });
    let own = Rc::downgrade(&form);
    form.list.connect_row_selected(move |_, row| {
        if let (Some(form), Some(row)) = (own.upgrade(), row) {
            let site = form.sites.borrow().get(row.index() as usize).cloned();
            site.iter().for_each(|s| form.fill(s));
            form.problem.set_visible(false);
        }
    });
    let own = Rc::downgrade(&form);
    form.list.set_activate_on_single_click(false);
    form.list.connect_row_activated(move |_, _| {
        if let Some(form) = own.upgrade() {
            form.connect();
        }
    });
    let own = form.clone();
    window.connect_close_request(move |_| {
        own.sender.take();
        glib::Propagation::Proceed
    });
    form.show_protocol();
    form.show_list(failed.as_ref().map(|f| f.site.name.as_str()));
    window.present();
    if let Some(Failed { site, password, why }) = failed {
        form.fill(&site);
        form.password.set_text(&password);
        form.problem.set_text(&why);
        form.problem.set_visible(true);
        form.password.grab_focus();
    } else if form.sites.borrow().is_empty() {
        form.host.grab_focus();
    } else if let Some(first) = form.list.row_at_index(0) {
        form.list.select_row(Some(&first));
        first.grab_focus();
    }
    receiver.await.ok()
}

impl Form {
    fn protocol(&self) -> &'static str {
        PROTOCOLS[(self.protocol.selected() as usize).min(PROTOCOLS.len() - 1)]
    }

    fn show_protocol(&self) {
        let (hint, class) = match self.protocol() {
            "SFTP" => (t("Leave empty if you log in with a key."), "note"),
            "FTP" => (t("Plain FTP sends passwords unencrypted."), "problem"),
            _ => ("", "note"),
        };
        self.hint.set_text(hint);
        self.hint.set_css_classes(&[class]);
        if matches!(self.port.text().as_str(), "" | "21" | "22") {
            self.port.set_text(&usual_port(self.protocol()).to_string());
        }
    }

    fn show_list(&self, selected: Option<&str>) {
        self.list.remove_all();
        // It goes away with the rows
        self.list.set_placeholder(Some(&self.none));
        for site in self.sites.borrow().iter() {
            let row = gtk::Box::new(gtk::Orientation::Vertical, 1);
            row.append(&label(&site.name, "name"));
            row.append(&label(&format!("{}  {}", site.protocol, site.host), "small"));
            super::add_row(&self.list, &row, &format!("{} {} {}", site.name, site.protocol, site.host));
        }
        let at = selected.and_then(|name| self.sites.borrow().iter().position(|s| s.name == name));
        if let Some(row) = at.and_then(|n| self.list.row_at_index(n as i32)) {
            self.list.select_row(Some(&row));
        }
    }

    fn fill(&self, site: &Site) {
        self.name.set_text(&site.name);
        self.protocol.set_selected(PROTOCOLS.iter().position(|p| *p == site.protocol).unwrap_or(0) as u32);
        self.host.set_text(&site.host);
        self.port.set_text(&site.port.to_string());
        self.user.set_text(&site.user);
        self.folder.set_text(&site.folder);
        // A saved password is taken from the keyring by the system and never shown here
        self.password.set_text("");
        self.keep.set_active(site.keeps_password);
    }

    fn read(&self) -> Option<Site> {
        let Some(host) = clean_host(&self.host.text()) else {
            self.host.grab_focus();
            return None;
        };
        let name = self.name.text().trim().to_string();
        let folder = self.folder.text().trim().to_string();
        Some(Site {
            name: if name.is_empty() { host.clone() } else { name },
            protocol: self.protocol().into(),
            host,
            port: self.port.text().trim().parse().ok().filter(|p| *p > 0).unwrap_or(usual_port(self.protocol())),
            user: self.user.text().trim().into(),
            folder: if folder.starts_with('/') { folder } else { format!("/{folder}") },
            keeps_password: self.keep.is_active(),
        })
    }

    /// A site with the same name is replaced. A password that shall not be kept any more leaves the keyring.
    fn put(&self, site: &Site) {
        let mut sites = self.sites.borrow_mut();
        let old = sites.iter().position(|s| s.name.to_lowercase() == site.name.to_lowercase()).map(|n| sites.remove(n));
        if let Some(old) = old.filter(|old| old.keeps_password && (!site.keeps_password || old.address() != site.address())) {
            forget_password(&old);
        }
        sites.push(site.clone());
        sites.sort_by_key(|s| s.name.to_lowercase());
        sites::save(&sites);
    }

    fn save(&self) {
        if let Some(site) = self.read() {
            self.put(&site);
            // It is for the connection, which puts it in the keyring if the user wants that
            let password = self.password.text();
            self.show_list(Some(&site.name));
            self.password.set_text(&password);
        }
    }

    fn remove(&self) {
        let Some(row) = self.list.selected_row() else { return };
        let site = self.sites.borrow_mut().remove(row.index() as usize);
        if site.keeps_password {
            forget_password(&site);
        }
        sites::save(&self.sites.borrow());
        self.show_list(None);
    }

    fn connect(&self) {
        let Some(site) = self.read() else { return };
        let is_known = self.sites.borrow().iter().any(|s| s.name.to_lowercase() == site.name.to_lowercase());
        // Whoever wants the password to be remembered wants to come back to the server
        if is_known || site.keeps_password {
            self.put(&site);
        }
        let password = self.password.text().to_string();
        if !password.is_empty() && site.keeps_password {
            // Otherwise the old one would be tried first
            forget_password(&site);
        }
        if let Some(sender) = self.sender.take() {
            let _ = sender.send((site, password));
        }
        self.window.close();
    }
}

impl Servers {
    /// What the user typed for a server in this run of the program.
    pub fn typed_password(&self, address: &str) -> Option<String> {
        let logins = self.logins.borrow();
        let own = logins.iter().find(|(path, _)| sites::address_of(path).is_some_and(|a| a == address))?;
        own.1.as_ref().map(|l| l.password.clone()).filter(|p| !p.is_empty())
    }
}

const KEYRING: &str = "org.freedesktop.secrets";
pub type Bus<'a> = &'a gio::DBusConnection;

pub fn call(bus: Bus, path: &str, interface: &str, method: &str, with: Option<&glib::Variant>) -> Option<glib::Variant> {
    let interface = format!("org.freedesktop.Secret.{interface}");
    bus.call_sync(Some(KEYRING), path, &interface, method, with, None, gio::DBusCallFlags::NONE, 3000, gio::Cancellable::NONE).ok()
}

/// Where the keyring has the passwords of a server. The system keeps them with these attributes.
fn kept_items(bus: Bus, site: &Site) -> Vec<String> {
    let address = site.address();
    let scheme = address.split("://").next().unwrap_or_default();
    let words = HashMap::from(
        [("xdg:schema", "org.gnome.keyring.NetworkPassword"), ("protocol", scheme), ("server", &site.host), ("user", &site.user)].map(|(k, v)| (k.to_string(), v.to_string())),
    );
    let found = call(bus, "/org/freedesktop/secrets", "Service", "SearchItems", Some(&(words,).to_variant()));
    found.iter().flat_map(|f| f.iter()).flat_map(|list| list.iter().collect::<Vec<_>>()).filter_map(|item| item.str().map(String::from)).collect()
}

/// The password that the user let the keyring remember. Without a question: a locked keyring stays locked.
pub fn kept_password(site: &Site) -> Option<String> {
    let bus = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok()?;
    let items = kept_items(&bus, site);
    let first = items.first()?;
    let session = call(&bus, "/org/freedesktop/secrets", "Service", "OpenSession", Some(&("plain", "".to_variant()).to_variant()))?.child_value(1);
    let secret = call(&bus, first, "Item", "GetSecret", Some(&glib::Variant::tuple_from_iter([&session])))?;
    call(&bus, session.str()?, "Session", "Close", None);
    String::from_utf8(secret.child_value(0).child_value(2).fixed_array::<u8>().ok()?.to_vec()).ok()
}

/// Takes the password of a server out of the keyring.
fn forget_password(site: &Site) {
    let Ok(bus) = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE) else { return };
    for item in kept_items(&bus, site) {
        call(&bus, &item, "Item", "Delete", None);
    }
}

/// The name of a disk, or the one that the user gave to a server.
pub fn mount_name(sites: &[Site], mount: &gio::Mount) -> String {
    let address = mount.root().uri();
    let address = address.trim_end_matches('/');
    let own = || sites.iter().find(|s| s.address() == address).map(|s| s.name.clone());
    // The system says "user on host" in English
    let of_server = || {
        let (scheme, host) = address.split_once("://")?;
        matches!(scheme, "sftp" | "ftp" | "ftps" | "ftpis").then(|| glib::Uri::unescape_string(host, None).map(Into::into)).flatten()
    };
    own().or_else(of_server).unwrap_or_else(|| mount.name().into())
}
