//! Hands the copies over: to the clipboard, a mail program, Bluetooth, or a place where the user pastes them.

use super::super::actions::{file_content, has_browser};
use super::super::dialogs::{self, Answer, buttons, frame};
use super::super::style::background;
use super::super::tools::left_out;
use super::card::Card;
use super::{Share, name_of};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::folder::kind_of;
use margib_core::share::places::Place;
use margib_core::share::{self, Body, Ready, Wish};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use margib_core::{Cancel, Error, Result};
use std::ffi::OsString;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::Duration;

const BLUETOOTH: &str = "/usr/bin/bluetooth-sendto";
/// Most mailboxes take messages of 25 MB, and an attachment grows by a third on its way
const MAIL: u64 = 18 << 20;
/// A copy that is ready sooner needs no window
const SOON: Duration = Duration::from_millis(300);

pub const MAIL_PAGES: [(&str, &str, &str); 2] =
    [("gmail", "Gmail", "https://mail.google.com/mail/?view=cm&fs=1"), ("outlook", "Outlook.com", "https://outlook.live.com/mail/0/deeplink/compose")];

#[derive(Clone)]
pub enum Way {
    Copy,
    Mail,
    Bluetooth,
    Place(Place),
}

/// What happens when the copies are ready.
enum Goal {
    Clipboard,
    /// Gets the files by itself
    Program(Vec<OsString>),
    /// The address to open, and whether it is a page
    Paste(String, bool),
}

/// What opens a place: its program, its page, or nothing that is here.
enum Opens<'a> {
    Program(&'a str),
    Page(&'a str),
    Missing,
}

fn opens(place: &Place) -> Opens<'_> {
    let has = |scheme: &str| gio::AppInfo::default_for_uri_scheme(scheme.trim_end_matches(':')).is_some();
    match place.page.as_str() {
        _ if !place.program.is_empty() && has(&place.program) => Opens::Program(&place.program),
        "" => Opens::Missing,
        path if path.starts_with('/') => Opens::Program(path),
        page => Opens::Page(page),
    }
}

pub fn can_open(place: &Place) -> bool {
    !matches!(opens(place), Opens::Missing)
}

pub fn word_for(place: &Place) -> &'static str {
    match opens(place) {
        Opens::Program(_) => t("program"),
        Opens::Page(_) => t("page|web"),
        Opens::Missing => t("not installed"),
    }
}

/// The program that sends files, and a device in the computer.
pub fn has_bluetooth() -> bool {
    Path::new(BLUETOOTH).exists() && Path::new("/sys/class/bluetooth").read_dir().is_ok_and(|mut d| d.next().is_some())
}

/// What opens for a new message.
enum Mail {
    /// The program with everything in front of the address, so it can get attachments
    Thunderbird(Vec<OsString>),
    Program,
    Page(String),
    /// Nothing is set, or only the browser
    Unknown,
}

fn mail(choice: Option<&str>) -> Mail {
    if let Some(page) = choice.and_then(|c| MAIL_PAGES.iter().find(|p| p.0 == c).map(|p| p.2).or(Some(c).filter(|c| c.starts_with("https://")))) {
        return Mail::Page(page.into());
    }
    let program = gio::AppInfo::default_for_uri_scheme("mailto");
    let browser = gio::AppInfo::default_for_uri_scheme("https");
    let is_browser = |p: &gio::AppInfo| browser.as_ref().is_some_and(|b| b.equal(p));
    let Some(program) = program.filter(|p| choice.is_some() || !is_browser(p)) else { return Mail::Unknown };
    let words = program.commandline().and_then(|c| glib::shell_parse_argv(c).ok()).unwrap_or_default();
    let Some(at) = words.iter().position(|w| w.as_bytes().split(|b| *b == b'/').next_back() == Some(b"thunderbird")) else { return Mail::Program };
    Mail::Thunderbird(words[..=at].to_vec())
}

/// Thunderbird takes a list in quotes, so signs that would end it are written in another way.
fn attachments(files: &[PathBuf]) -> String {
    let address = |p: &PathBuf| glib::filename_to_uri(p, None).unwrap_or_default().replace('\'', "%27").replace(',', "%2C");
    format!("attachment='{}'", files.iter().map(address).collect::<Vec<_>>().join(","))
}

impl Share {
    fn is_heavy(&self, wish: Wish) -> bool {
        let known = self.work.borrow().as_ref().filter(|w| w.is_done() && w.wish == wish).map(|w| w.sum().0);
        // Photos that are made smaller are small enough
        let rest = if wish.is_small && self.photos == self.paths.len() { 0 } else { self.size.get() };
        known.unwrap_or(rest) > MAIL
    }

    /// False when the user would rather not.
    async fn may_be_heavy(self: &Rc<Self>) -> bool {
        if !self.is_heavy(self.wish.get()) {
            return true;
        }
        let (window, content) = frame(&self.window, t("This message may not arrive"), 460);
        window.set_modal(true);
        content.append(&dialogs::text(t("Mailboxes usually take up to 25 MB, and an attachment grows by a third on its way.")));
        let (answer, receiver) = Answer::new(&window);
        let mut list = vec![(t("Cancel"), "button", None), (t("Send Anyway"), "button", Some(false))];
        if self.photos > 0 && !self.wish.get().is_small {
            list.push((t("Make Smaller"), "primary", Some(true)));
        }
        buttons(&content, &answer, &list);
        window.present();
        let Ok(is_smaller) = receiver.await else { return false };
        if is_smaller {
            self.wish.set(Wish { is_small: true, ..self.wish.get() });
            self.prepare();
        }
        true
    }

    /// None when the user cancels a question.
    async fn goal(self: &Rc<Self>, way: &Way) -> Option<Goal> {
        Some(match way {
            Way::Copy => Goal::Clipboard,
            Way::Bluetooth => Goal::Program(vec![BLUETOOTH.into()]),
            Way::Place(place) => match opens(place) {
                Opens::Program(address) => Goal::Paste(address.into(), false),
                Opens::Page(address) => Goal::Paste(address.into(), true),
                Opens::Missing => return None,
            },
            Way::Mail => {
                if !self.may_be_heavy().await {
                    return None;
                }
                let choice = || self.app.settings.borrow().text("mail").map(str::to_string);
                let mut found = mail(choice().as_deref());
                if matches!(found, Mail::Unknown) {
                    super::places::ask_mail(&self.app, &self.window).await?;
                    found = mail(choice().as_deref());
                }
                match found {
                    Mail::Thunderbird(command) => Goal::Program(command),
                    Mail::Program => Goal::Paste("mailto:".into(), false),
                    Mail::Page(page) => Goal::Paste(page, true),
                    Mail::Unknown => {
                        dialogs::info(&self.window, t("E-mail"), t("There is no mail program on this computer. Choose a page in “More Places…”."));
                        return None;
                    }
                }
            }
        })
    }

    /// All of it: waits for the copies, writes them and opens what was chosen.
    pub async fn give(self: &Rc<Self>, way: Way) {
        Card::close_last();
        let Some(goal) = self.goal(&way).await else { return };
        if matches!(goal, Goal::Paste(_, true)) && !has_browser() {
            return dialogs::info(&self.window, t("Share"), t("There is no web browser on this computer."));
        }
        if let Way::Place(place) = &way
            && !margib_core::share::places::Places::load().is_chosen(&place.id)
        {
            self.app.settings.borrow_mut().set("lastPlace", place.id.as_str());
            self.app.save_soon();
        }
        let cancel = Cancel::default();
        let card = Card::new(&self.app);
        let waits = card.wait_from(SOON, self, &cancel);
        let (own, all) = (self.clone(), cancel.clone());
        card.when_cancelled(move || {
            all.cancel();
            own.stop();
        });
        let files = self.files(&cancel).await;
        waits.set(false);
        let (files, has_place) = match files {
            Ok(done) => done,
            Err(e) => {
                card.close();
                if !matches!(e, Error::Cancelled) {
                    dialogs::info(&self.window, t("Share"), &e.to_string());
                }
                return;
            }
        };
        if cancel.is_set() {
            return card.close();
        }
        let failed = |e: glib::Error| dialogs::info(&self.window, t("Share"), &format!("{}\n{}", t("The program could not be opened."), e.message()));
        match goal {
            Goal::Clipboard => {
                card.close();
                let done = self.window.clipboard().set_content(Some(&file_content(&files, false)));
                (self.tell)(&done.map_or_else(|e| e.to_string(), |()| tf("Copied. Paste with {0}", &[&"Ctrl+V"])));
            }
            Goal::Program(mut command) => {
                card.close();
                if command[0] == BLUETOOTH {
                    command.extend(files.iter().map(|f| f.clone().into_os_string()));
                } else {
                    command.extend(["-compose".into(), attachments(&files).into()]);
                }
                let command: Vec<_> = command.iter().map(OsString::as_os_str).collect();
                if let Err(e) = gio::Subprocess::newv(&command, gio::SubprocessFlags::NONE) {
                    failed(e);
                }
            }
            Goal::Paste(address, is_page) => {
                // First the clipboard, then the page: whoever is quick finds the copy already there
                if let Err(e) = self.window.clipboard().set_content(Some(&file_content(&files, false))) {
                    card.close();
                    return dialogs::info(&self.window, t("Share"), &e.to_string());
                }
                let name = if let Way::Place(place) = &way { name_of(place).to_string() } else { t("E-mail").into() };
                let is_clean = self.photos > 0 && !has_place && self.wish.get().is_clean && !self.is_packed;
                card.show(self, files, &name, is_page, is_clean, has_place);
                let opened = if address.starts_with('/') {
                    gio::Subprocess::newv(&[address.as_ref()], gio::SubprocessFlags::NONE).map(drop)
                } else {
                    gtk::UriLauncher::new(&address).launch_future(Some(&self.window)).await
                };
                if let Err(e) = opened {
                    failed(e);
                }
            }
        }
    }

    /// The paths of the copies, and whether a place is written in one of them.
    async fn files(&self, cancel: &Cancel) -> Result<(Vec<PathBuf>, bool)> {
        if self.is_packed {
            return self.packed(cancel).await;
        }
        let Some(work) = self.work.borrow().clone() else { return Err(Error::Cancelled) };
        let Some(made) = work.all().await else { return Err(Error::Cancelled) };
        let bad: Vec<PathBuf> = made.iter().zip(self.paths.iter()).filter(|(m, _)| m.is_none()).map(|(_, p)| p.clone()).collect();
        let ready: Vec<Arc<Ready>> = made.into_iter().flatten().collect();
        self.may_skip(&bad, ready.is_empty()).await?;
        let has_place = ready.iter().any(|r| r.has_place) || self.has_film_place();
        cancel.expect(ready.iter().filter(|r| !matches!(&r.body, Body::Same(p) if share::is_seen_by_all(p))).map(|r| r.size).sum());
        let cancel = cancel.clone();
        let written = background(move || {
            let mut folder = None;
            let mut done = Vec::new();
            for one in &ready {
                match write(one, &mut folder, &cancel) {
                    Ok(path) => done.push(path),
                    Err(e) => {
                        folder.into_iter().for_each(|f| share::discard(&f, &done));
                        return Err(e);
                    }
                }
            }
            Ok(done)
        });
        Ok((written.await?, has_place))
    }

    /// Never sends the file itself in place of a copy that could not be made.
    async fn may_skip(&self, bad: &[PathBuf], is_all: bool) -> Result<()> {
        if bad.is_empty() {
            return Ok(());
        }
        let names = bad.iter().take(10).map(|p| margib_core::names::display_name(p)).collect::<Vec<_>>().join(", ");
        let text = tf("Could not remove the data from {0}", &[&names]);
        if is_all {
            dialogs::info(&self.window, t("Share"), &format!("{text}.\n{}", t("Nothing was shared. Without “Remove place and camera data” the file itself is taken.")));
            return Err(Error::Cancelled);
        }
        self.skip(&format!("{text}.")).await
    }

    /// Asks whether the copy may go without something.
    async fn skip(&self, text: &str) -> Result<()> {
        self.is_asking.set(true);
        let yes = dialogs::confirm(&self.window, t("Share"), text, t("Skip"), false).await;
        self.is_asking.set(false);
        if yes { Ok(()) } else { Err(Error::Cancelled) }
    }

    async fn packed(&self, cancel: &Cancel) -> Result<(Vec<PathBuf>, bool)> {
        let (paths, wish, photos) = (self.paths.clone(), self.wish.get(), self.photos);
        let paths: Vec<PathBuf> = paths.to_vec();
        let name = match &paths[..] {
            [one] => margib_core::names::display_name(one),
            all if photos == all.len() => t("Photos").into(),
            _ => t("Files").into(),
        };
        let own = cancel.clone();
        let (result, bad, skipped) = background(move || pack(&paths, wish, photos > 0, &name, &own)).await?;
        self.may_skip(&bad, false).await?;
        if !skipped.is_empty() {
            self.skip(&left_out(&skipped)).await?;
        }
        // Nobody looked into the folders
        Ok((vec![result], photos > 0 && !wish.is_clean))
    }

    fn has_film_place(&self) -> bool {
        self.pin.is_visible() && self.photos == 0
    }
}

/// Photos become copies first; other files go into the ZIP as they are.
fn pack(paths: &[PathBuf], wish: Wish, has_photos: bool, name: &str, cancel: &Cancel) -> Result<(PathBuf, Vec<PathBuf>, Vec<String>)> {
    let folder = share::new_folder()?;
    let mut made = Vec::new();
    let result = pack_in(&folder, paths, wish, has_photos, name, cancel, &mut made);
    if result.is_err() {
        share::discard(&folder, &made);
    } else {
        made.iter().for_each(|copy| drop(std::fs::remove_file(copy)));
    }
    result
}

fn pack_in(folder: &Path, paths: &[PathBuf], wish: Wish, has_photos: bool, name: &str, cancel: &Cancel, made: &mut Vec<PathBuf>) -> Result<(PathBuf, Vec<PathBuf>, Vec<String>)> {
    let (mut inside, mut bad) = (Vec::new(), Vec::new());
    for path in paths {
        cancel.check()?;
        if !has_photos || !share::is_photo(path) {
            inside.push(path.clone());
            continue;
        }
        match share::prepare(path, wish) {
            None => bad.push(path.clone()),
            Some(ready) if matches!(ready.body, Body::Same(_)) => inside.push(path.clone()),
            Some(ready) => {
                let copy = share::write(&ready, folder, &Cancel::default())?;
                made.push(copy.clone());
                inside.push(copy);
            }
        }
    }
    let (path, skipped) = share::write_zip(&inside, folder, name, cancel)?;
    Ok((path, bad, skipped))
}

/// The folder is made only when something has to lie in it.
fn write(ready: &Ready, folder: &mut Option<PathBuf>, cancel: &Cancel) -> Result<PathBuf> {
    cancel.check()?;
    if let Body::Same(path) = &ready.body
        && share::is_seen_by_all(path)
    {
        return Ok(path.clone());
    }
    let folder = match folder {
        Some(folder) => folder,
        None => folder.insert(share::new_folder()?),
    };
    share::write(ready, folder, cancel)
}

/// What the picture on the card shows.
pub fn has_film(files: &[PathBuf]) -> bool {
    files.iter().any(|f| kind_of(f) == Kind::Video)
}
