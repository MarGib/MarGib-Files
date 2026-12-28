//! Phones and cameras: which ones are there, the only way to each of them, and the copying that goes on.

mod erase;
pub mod look;
mod report;
mod window;

use super::App;
use super::style::{background, spawn};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::phone::gvfs::Device;
use margib_core::phone::journal::{self, Head, Journal};
use margib_core::phone::line::{Line, Patience};
use margib_core::phone::place::PhonePlace;
use margib_core::phone::target::{Disk, RealDisk};
use margib_core::phone::task::Task;
use margib_core::phone::{self, Item};
use margib_core::place::{self, Place};
use margib_core::store::Settings;
use margib_core::text::t;
use margib_core::transfer::Work;
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};

/// A phone, or a folder with photos.
#[derive(Clone, PartialEq, Debug)]
pub struct Source {
    pub title: String,
    pub address: String,
    pub is_phone: bool,
}

/// A task that the user ended, or that waits for its phone.
#[derive(Clone)]
pub struct Unfinished {
    pub journal: PathBuf,
    pub is_stopped: bool,
    pub phone: String,
    pub name: String,
    pub target: PathBuf,
    pub volume: String,
}

#[derive(Default)]
pub struct Phones {
    lines: RefCell<HashMap<String, (Arc<Line>, Arc<AtomicU32>)>>,
    places: RefCell<Vec<Arc<PhonePlace>>>,
    pub tasks: RefCell<Vec<Arc<Task>>>,
    /// Tasks of F6
    moves: RefCell<Vec<Arc<Task>>>,
    pub unfinished: RefCell<Vec<Unfinished>>,
    /// Counts how often a cable was connected or came loose
    cables: Cell<u32>,
    window: RefCell<Option<Rc<window::Window>>>,
    pub fetched: RefCell<look::Fetched>,
}

/// The address of a phone or a camera, as the system offers it.
pub fn address_of(volume: &gio::Volume) -> Option<String> {
    let address = volume.activation_root()?.uri().to_string();
    is_phone(&address).then_some(address)
}

pub fn is_phone(address: &str) -> bool {
    // An iPhone offers also the documents of its programs, at another port
    ["gphoto2://", "mtp://", "afc://"].iter().any(|s| address.starts_with(s)) && !address.trim_end_matches('/').ends_with(":3")
}

fn phones_in(volumes: &gio::VolumeMonitor) -> Vec<Source> {
    let mut found: Vec<Source> = volumes.volumes().iter().filter_map(|v| Some(Source { title: v.name().into(), address: address_of(v)?, is_phone: true })).collect();
    // The system finds an iPhone in two ways, and as a camera it gives converted photos
    if found.iter().any(|s| s.address.starts_with("afc://")) {
        found.retain(|s| !(s.address.starts_with("gphoto2://") && s.address.contains("Apple")));
    }
    found
}

impl Phones {
    /// Everybody who wants something from a phone goes through the same line.
    fn line_to(&self, source: &Source) -> Arc<Line> {
        if let Some((line, _)) = self.lines.borrow().get(&source.address) {
            return line.clone();
        }
        let cable = Arc::new(AtomicU32::new(1));
        let device = Device { address: source.address.clone(), is_phone: source.is_phone, cable: cable.clone() };
        let line = Arc::new(Line::new(Arc::new(device), Patience::default()));
        self.lines.borrow_mut().insert(source.address.clone(), (line.clone(), cable));
        if source.is_phone {
            let place = Arc::new(PhonePlace::new(&source.address, &source.title, line.clone()));
            place::add(place.clone());
            self.places.borrow_mut().push(place);
        }
        line
    }

    /// The phone that a path of a panel leads into.
    fn place(&self, path: &Path) -> Option<Arc<PhonePlace>> {
        self.places.borrow().iter().find(|p| path.starts_with(p.key())).cloned()
    }

    /// Phones that were opened before keep their tabs, also while they are not here.
    pub fn restore(&self, settings: &Settings) {
        for (key, title) in settings.text("phones").unwrap_or("").split('|').filter_map(|p| p.split_once('\t')) {
            if let Some(address) = phone::place::address_of(key) {
                self.line_to(&Source { title: title.into(), address: address.clone(), is_phone: true });
                self.lines.borrow()[&address].1.store(0, Ordering::Relaxed);
            }
        }
    }

    pub fn save(&self, settings: &mut Settings) {
        settings.set("phones", self.places.borrow().iter().map(|p| format!("{}\t{}", p.key(), p.name().replace(['|', '\t'], " "))).collect::<Vec<_>>().join("|"));
    }
}

impl App {
    fn line_to(&self, source: &Source) -> Arc<Line> {
        self.phones.line_to(source)
    }

    /// The top folder of a phone.
    pub fn phone_folder(&self, title: &str, address: &str) -> PathBuf {
        self.line_to(&Source { title: title.into(), address: address.into(), is_phone: true });
        phone::place::key_of(address).into()
    }

    /// Called whenever something was plugged in or out.
    pub fn phones_changed(self: &Rc<Self>, volumes: &gio::VolumeMonitor) {
        let found = phones_in(volumes);
        let mut changed = Vec::new();
        for (address, (_, cable)) in self.phones.lines.borrow().iter().filter(|l| is_phone(l.0)) {
            let is_there = found.iter().any(|s| s.address == *address);
            if is_there != (cable.load(Ordering::Relaxed) > 0) {
                self.phones.cables.set(self.phones.cables.get() + 1);
                cable.store(if is_there { self.phones.cables.get() + 1 } else { 0 }, Ordering::Relaxed);
                changed.push(phone::place::key_of(address));
            }
        }
        (0..2).filter(|side| changed.iter().any(|key| self.panel(*side).path().starts_with(key))).for_each(|side| self.reload(side));
        self.phones.tasks.borrow().iter().for_each(|t| t.control.nudge());
        if let Some(window) = self.phones.window.borrow().as_ref() {
            window.look_around();
        }
        self.go_on(&found);
    }

    pub fn import_photos(self: &Rc<Self>, phone: Option<&str>) {
        let window = self.phones.window.borrow().clone();
        match window {
            Some(window) => window.show(phone),
            None => {
                let window = window::Window::new(self, phone);
                *self.phones.window.borrow_mut() = Some(window);
            }
        }
    }

    // ── Tasks ──

    /// Copies files with the choices of the window.
    fn copy_from_phone(self: &Rc<Self>, source: &Source, target: PathBuf, items: Vec<Item>, memo: String) -> Arc<Task> {
        let task = Task::new(self.line_to(source), &source.address, &source.title, &target);
        let head = Head { phone: source.address.clone(), phone_name: source.title.clone(), target, memo, ..Default::default() };
        self.start_task(task.clone(), move || {
            std::fs::create_dir_all(&head.target)?;
            let volume = RealDisk.volume(&head.target).ok_or(std::io::ErrorKind::NotFound)?;
            Journal::create(&journal::folder(), Head { volume, ..head }, &items)
        });
        task
    }

    /// Goes on with a task that did not come to its end.
    fn finish_task(self: &Rc<Self>, unfinished: &Unfinished) -> Arc<Task> {
        let Unfinished { phone, name, target, journal, .. } = unfinished.clone();
        self.phones.unfinished.borrow_mut().retain(|u| u.journal != journal);
        let source = Source { title: name, is_phone: is_phone(&phone), address: phone };
        let task = Task::new(self.line_to(&source), &source.address, &source.title, &target);
        self.start_task(task.clone(), move || {
            let mut journal = Journal::open(&journal).ok_or(std::io::ErrorKind::InvalidData)?;
            journal.stop(false)?;
            Ok(journal)
        });
        self.build_sidebar();
        task
    }

    fn start_task(self: &Rc<Self>, task: Arc<Task>, journal: impl FnOnce() -> std::io::Result<Journal> + Send + 'static) {
        self.phones.tasks.borrow_mut().push(task.clone());
        self.queue.add(task.clone());
        let app = self.clone();
        spawn(async move {
            let work = task.clone();
            background(move || work.run(journal())).await;
            app.phones.tasks.borrow_mut().retain(|t| !Arc::ptr_eq(t, &task));
            let is_failed = task.state().failed;
            app.queue.remove_later(task.clone(), is_failed);
            app.read_unfinished().await;
            app.refresh_both(app.active(), Default::default()).await;
            app.tell_end(&task).await;
        });
    }

    async fn read_unfinished(self: &Rc<Self>) {
        let list = background(|| {
            let read = |(path, is_stopped): (PathBuf, bool)| {
                let head = Journal::head_of(&path)?;
                Some(Unfinished { journal: path, is_stopped, phone: head.phone, name: head.phone_name, target: head.target, volume: head.volume })
            };
            journal::unfinished(&journal::folder()).into_iter().filter_map(read).collect::<Vec<_>>()
        })
        .await;
        let is_running = |u: &Unfinished| self.phones.tasks.borrow().iter().any(|t| t.phone == u.phone);
        let list: Vec<_> = list.into_iter().filter(|u| !is_running(u)).collect();
        if list.len() != self.phones.unfinished.borrow().len() {
            *self.phones.unfinished.borrow_mut() = list;
            self.build_sidebar();
        } else {
            *self.phones.unfinished.borrow_mut() = list;
        }
    }

    /// After the start of the program, when the windows are there.
    pub fn start_phones(self: &Rc<Self>) {
        gio::spawn_blocking(look::forget_fetched);
        let app = self.clone();
        glib::timeout_add_seconds_local_once(2, move || {
            spawn(async move {
                app.read_unfinished().await;
                app.phones_changed(&gio::VolumeMonitor::get());
            });
        });
    }

    /// Work that was interrupted goes on by itself as soon as its phone and its disk are there.
    fn go_on(self: &Rc<Self>, found: &[Source]) {
        let is_there = |u: &Unfinished| !is_phone(&u.phone) || found.iter().any(|s| s.address == u.phone);
        let ready: Vec<Unfinished> = self.phones.unfinished.borrow().iter().filter(|u| !u.is_stopped && is_there(u)).cloned().collect();
        for unfinished in ready {
            let app = self.clone();
            spawn(async move {
                let (target, volume) = (unfinished.target.clone(), unfinished.volume.clone());
                let has_disk = background(move || RealDisk.volume(&target).as_ref() == Some(&volume)).await;
                // Another change may have begun it meanwhile
                if has_disk && app.phones.unfinished.borrow().iter().any(|u| u.journal == unfinished.journal) {
                    app.finish_task(&unfinished);
                }
            });
        }
    }

    /// The text for the question before the program ends, when only phones are being copied.
    pub fn is_copying_a_phone(&self) -> Option<String> {
        let tasks = self.phones.tasks.borrow();
        tasks.first().map(|task| margib_core::text::tf("Copying from {0} is under way. It continues when you open the program again.", &[&task.phone_name]))
    }

    pub fn leave_phones(&self) {
        self.phones.tasks.borrow().iter().for_each(|t| t.leave());
    }

    /// Shows how a task is getting on.
    pub fn show_task(self: &Rc<Self>, unfinished: &Unfinished) {
        let task = self.finish_task(unfinished);
        self.import_photos(None);
        if let Some(window) = self.phones.window.borrow().as_ref() {
            window.follow(task);
        }
    }
}

/// The choices that are kept for each phone.
#[derive(Clone, Default, PartialEq)]
struct Kept {
    kinds: String,
    target: String,
    order: String,
    /// Empty when nothing was chosen yet
    groups: Vec<String>,
}

const KEPT: &str = "phones.ini";

fn kept(phone: &str) -> Option<Kept> {
    let line = margib_core::store::read_lines(KEPT).into_iter().find(|l| l.split('\t').next() == Some(phone))?;
    let mut words = line.split('\t').skip(1).map(str::to_string);
    let mut next = || words.next().unwrap_or_default();
    let (kinds, target, order) = (next(), next(), next().replace('\u{1f}', "\t"));
    Some(Kept { kinds, target, order, groups: words.collect() })
}

fn keep(phone: &str, kept: &Kept) {
    let clean = |s: &str| s.replace(['\t', '\n'], " ");
    let mut words = vec![phone.to_string(), kept.kinds.clone(), clean(&kept.target), kept.order.replace('\t', "\u{1f}")];
    words.extend(kept.groups.iter().map(|g| clean(g)));
    let others = margib_core::store::read_lines(KEPT).into_iter().filter(|l| l.split('\t').next() != Some(phone)).take(49);
    margib_core::store::write_lines(KEPT, std::iter::once(words.join("\t")).chain(others));
}

/// A name that people know instead of the name of a folder.
fn group_title(path: &str) -> String {
    let name = path.rsplit('/').next().unwrap_or(path);
    let known = match name.to_lowercase().as_str() {
        "camera" => t("Camera"),
        "screenshots" => t("Screenshots"),
        "movies" => t("Videos"),
        "pictures" => t("Pictures"),
        "download" => t("Downloads"),
        "com.whatsapp" => "WhatsApp",
        "com.whatsapp.w4b" => "WhatsApp Business",
        "org.telegram.messenger" => "Telegram",
        "" => t("In this folder"),
        _ => name,
    };
    known.to_string()
}
