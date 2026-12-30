//! The panel on the left: places, bookmarks, cloud folders and disks.

use super::goto::bookmark_name;
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{background, blocking, spawn};
use super::{App, fit, icon_button, label, memory, phone, servers, set_tip, split};
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use margib_core::clouds::{self, Choices, Cloud};
use margib_core::connection;
use margib_core::disks::{self, Space};
use margib_core::goto::Kind;
use margib_core::names::{is_place, readable, set_places, space_text};
use margib_core::phone::usb::{self, Maker};
use margib_core::places;
use margib_core::text::{t, tf};
use margib_core::update;
use margib_core::{Cancel, place, sites, store};
use std::cell::{Cell, OnceCell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// The sidebar and the preview: the setting, and the least, the first and the largest width
const EDGES: [(&str, [i32; 3]); 2] = [("sidebarWidth", [160, 204, 420]), ("previewWidth", [225, 300, 1200])];
/// The preview next to a folded panel. Without it the list stays as wide as it was.
const WIDE_PREVIEW: &str = "previewWide";
const NARROWEST_LIST: i32 = 320;
/// Between them and the panels
const GAP: i32 = 7;

/// The picture of phones, which have a part of the sidebar for themselves
const PHONE: &str = "photosFromPhone";

/// A disk, a stick or a server. One that is not attached yet has no path.
#[derive(Clone)]
pub(super) struct Disk {
    pub(super) name: String,
    path: Option<PathBuf>,
    symbol: &'static str,
    volume: Option<gio::Volume>,
    mount: Option<gio::Mount>,
    pub(super) space: Option<Space>,
    /// Of an account from the settings of the system
    cloud: Option<Cloud>,
}

/// A cloud with its row. Only one that is attached like a disk has the size of the account.
pub(super) struct CloudRow {
    pub cloud: Cloud,
    pub disk: Disk,
    /// The room on this computer, where the files of the others lie
    room_here: Option<i64>,
}

pub struct Sidebar {
    pub root: gtk::Box,
    /// The name and the version, always at the bottom
    pub version: gtk::Button,
    list: gtk::Box,
    rows: RefCell<Vec<(gtk::Button, PathBuf)>>,
    disks: RefCell<Vec<Disk>>,
    pub(super) clouds: RefCell<Vec<CloudRow>>,
    /// What the user has added and hidden
    pub(super) cloud_choices: RefCell<Option<Choices>>,
    /// Asked for only when the window is on the screen, because the system may take a while to begin with it
    volumes: OnceCell<gio::VolumeMonitor>,
    /// A phone on the cable that shares nothing
    charging: Cell<Option<Maker>>,
}

impl Default for Sidebar {
    fn default() -> Self {
        let list = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let scroll = gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).child(&list).build();
        let version = gtk::Button::builder().label(update::name()).css_classes(["version"]).halign(gtk::Align::Start).focusable(false).build();
        let root = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(false).css_classes(["card", "sidebar"]).build();
        root.append(&scroll);
        root.append(&version);
        Sidebar {
            root,
            version,
            list,
            rows: Default::default(),
            disks: RefCell::new(vec![Disk::system()]),
            clouds: Default::default(),
            cloud_choices: Default::default(),
            volumes: Default::default(),
            charging: Cell::default(),
        }
    }
}

/// Also an account of a cloud, which the system reaches like a server.
fn is_server(disk: &Disk) -> bool {
    disk.symbol == "network" || disk.cloud.is_some()
}

impl App {
    /// The gaps next to the sidebar and the preview move with the mouse; a double click brings the first width back.
    pub(super) fn let_sides_be_resized(self: &Rc<Self>, body: &fit::Fit, panels: &split::Split) {
        let sides = [self.sidebar.root.clone().upcast::<gtk::Widget>(), self.preview.root.clone().upcast()];
        sides[0].set_margin_end(GAP);
        sides[1].set_margin_start(GAP);
        for (side, (key, limits)) in sides.iter().zip(EDGES) {
            side.set_width_request(self.settings.borrow().number(key, limits[1].into(), limits[0].into(), limits[2].into()) as i32);
        }
        // Only the gap itself has no child under it
        let gaps = sides.each_ref().map(|s| s.downgrade());
        let own = gaps.clone();
        let gap_at = move |x: f64| {
            (0..2).find(|n| {
                let Some(side) = gaps[*n].upgrade().filter(|s| s.is_mapped() && s.is_child_visible()) else { return false };
                // With its padding, which its own width leaves out
                let Some(place) = side.parent().and_then(|p| side.compute_bounds(&p)) else { return false };
                let begin = f64::from(if *n == 0 { place.x() + place.width() } else { place.x() - GAP as f32 });
                (begin..=begin + f64::from(GAP)).contains(&x)
            })
        };
        let set = glib::clone!(
            #[weak(rename_to = app)]
            self,
            #[weak]
            body,
            #[weak]
            panels,
            move |edge: usize, width: i32| {
                let (key, limits) = EDGES[edge];
                // Too wide a side would leave the window
                let other = &sides[1 - edge];
                let taken = if other.is_mapped() && other.is_child_visible() { other.measure(gtk::Orientation::Horizontal, -1).0 } else { 0 };
                let room = body.width() - panels.measure(gtk::Orientation::Horizontal, -1).0 - taken - GAP;
                let width = width.min(room);
                let key = if edge == 1 && app.fold.side().is_some() {
                    // Next to a folded panel it has a width of its own, and no other limit
                    body.queue_allocate();
                    WIDE_PREVIEW
                } else {
                    sides[edge].set_width_request(width.clamp(limits[0], limits[2]));
                    key
                };
                app.settings.borrow_mut().set(key, width.max(limits[0]).to_string());
                app.save_soon();
            }
        );

        let motion = gtk::EventControllerMotion::new();
        let over = gap_at.clone();
        motion.connect_motion(move |motion, x, _| {
            if let Some(body) = motion.widget() {
                body.set_cursor(over(x).and_then(|_| gdk::Cursor::from_name("col-resize", None)).as_ref());
            }
        });
        body.add_controller(motion);

        let double = gtk::GestureClick::new();
        let (over, set_first, app) = (gap_at.clone(), set.clone(), Rc::downgrade(self));
        double.connect_pressed(move |_, times, x, _| {
            let Some(edge) = over(x).filter(|_| times == 2) else { return };
            if let Some(app) = app.upgrade().filter(|a| edge == 1 && a.fold.side().is_some()) {
                app.settings.borrow_mut().set(WIDE_PREVIEW, "");
                app.preview.root.queue_resize();
                app.save_soon();
            } else {
                set_first(edge, EDGES[edge].1[1]);
            }
        });
        body.add_controller(double);

        let drag = gtk::GestureDrag::new();
        let first = Rc::new(Cell::new((0, 0)));
        let begins = first.clone();
        drag.connect_drag_begin(move |drag, x, _| match gap_at(x) {
            Some(edge) => begins.set((edge, own[edge].upgrade().and_then(|s| s.compute_bounds(&s)).map_or(0, |b| b.width() as i32))),
            None => {
                drag.set_state(gtk::EventSequenceState::Denied);
            }
        });
        drag.connect_drag_update(move |_, by, _| {
            if by != 0.0 {
                let (edge, width) = first.get();
                set(edge, if edge == 0 { width + by as i32 } else { width - by as i32 });
            }
        });
        let app = Rc::downgrade(self);
        // Sharp also in its new size
        drag.connect_drag_end(move |_, by, _| {
            if let Some(app) = app.upgrade().filter(|a| by != 0.0 && a.options().preview) {
                app.show_preview();
            }
        });
        body.add_controller(drag);

        // What a folded panel leaves goes to the preview, and the list stays as wide as it was
        let (app, panels) = (Rc::downgrade(self), panels.clone());
        body.connect_share(move |both| {
            let app = app.upgrade()?;
            let preview = app.preview.root.measure(gtk::Orientation::Horizontal, -1).0;
            let wide = app.settings.borrow().number(WIDE_PREVIEW, 0.0, 0.0, f64::MAX) as i32;
            let wanted = (wide > 0).then(|| (both - wide - GAP - split::GAP - split::STRIP).max(NARROWEST_LIST));
            panels.keep((both > 0).then_some((both - preview, wanted)))
        });
    }
}

impl Disk {
    fn system() -> Self {
        Disk { name: t("System disk").into(), path: Some("/".into()), symbol: "disk", volume: None, mount: None, space: None, cloud: None }
    }

    /// Of a phone
    fn address(&self) -> Option<String> {
        self.volume.as_ref().and_then(phone::address_of)
    }

    /// A phone is asked only when the system has already opened it.
    fn asked_path(&self) -> Option<PathBuf> {
        self.path.clone().filter(|_| self.symbol != PHONE || self.mount.is_some())
    }
}

fn free_text(space: Space) -> String {
    tf("Free {0}", &[&space_text(space.free, None)])
}

pub fn space_of(path: &Path) -> Option<Space> {
    match place::of(path) {
        Some(place) => place.space(path, &Cancel::default()),
        None => disks::space(path),
    }
}

impl Sidebar {
    /// Disks with their names and free bytes.
    pub fn free_disks(&self) -> Vec<(PathBuf, String, u64)> {
        let disks = self.disks.borrow();
        let own = disks.iter().filter(|d| !is_server(d) && d.symbol != PHONE);
        own.filter_map(|d| Some((d.path.clone()?, d.name.clone(), d.space?.free.max(0) as u64))).collect()
    }

    /// Disks, clouds and servers with their folders. One that is not attached yet has none.
    pub fn places(&self) -> Vec<(Kind, String, Option<PathBuf>)> {
        let clouds = self.clouds.borrow();
        let of_clouds = clouds.iter().map(|c| (Kind::Cloud, c.disk.name.clone(), c.disk.path.clone()));
        let disks = self.disks.borrow();
        let rest = disks.iter().filter(|d| d.symbol != PHONE && d.cloud.is_none());
        of_clouds.chain(rest.map(|d| (if is_server(d) { Kind::Server } else { Kind::Disk }, d.name.clone(), d.path.clone()))).collect()
    }

    pub(super) fn heading(&self, text: &str) -> gtk::Label {
        let heading = label(text, "heading");
        self.list.append(&heading);
        heading
    }

    /// Marks the place in which the active panel is: the folder itself, or the disk that holds it.
    pub fn mark(&self, path: &Path) {
        let rows = self.rows.borrow();
        let own = rows.iter().find(|r| r.1 == path);
        let disk = || {
            let best = self.disk_with(path)?;
            rows.iter().rev().find(|r| r.1 == best)
        };
        let marked = own.or_else(disk).map(|r| r.0.clone());
        for (row, _) in rows.iter() {
            if Some(row) == marked.as_ref() { row.add_css_class("current") } else { row.remove_css_class("current") }
        }
    }

    /// The symbol and the name of the disk, server or phone that holds a folder.
    pub fn place_of(&self, path: &Path) -> (&'static str, String) {
        if let Some(cloud) = self.cloud_with(path) {
            return ("cloud", cloud.1);
        }
        let best = self.disk_with(path);
        let disk = self.disks.borrow().iter().find(|d| d.path.is_some() && d.path == best).map(|d| (d.symbol, d.name.clone()));
        disk.unwrap_or_else(|| ("gitHistory", place::of(path).map(|p| p.name()).unwrap_or_default()))
    }

    /// The folder and the name of the cloud that holds a folder.
    pub fn cloud_with(&self, path: &Path) -> Option<(PathBuf, String)> {
        let clouds = self.clouds.borrow();
        clouds.iter().find_map(|c| Some((c.disk.path.clone().filter(|p| path.starts_with(p))?, c.disk.name.clone())))
    }

    /// The disk that holds a folder.
    fn disk_with(&self, path: &Path) -> Option<PathBuf> {
        let disks = self.disks.borrow();
        disks.iter().filter_map(|d| d.path.as_ref()).filter(|d| path.starts_with(d)).max_by_key(|d| d.components().count()).cloned()
    }

    /// Opens with the free space that is known, and asks every disk again. One that does not answer holds up nothing.
    pub fn disk_choices(&self, app: &Rc<App>, side: usize) -> Vec<Entry> {
        let current = self.disk_with(&app.panel(side).path());
        let entry = |disk: &Disk| {
            let (app, disk) = (app.clone(), disk.clone());
            let note = gtk::Label::new(disk.space.map(free_text).as_deref());
            if let Some(path) = disk.asked_path() {
                let (app, note, asked) = (app.clone(), note.downgrade(), path.clone());
                spawn(async move {
                    let Some(space) = background(move || space_of(&asked)).await else { return };
                    if let Some(note) = note.upgrade() {
                        note.set_text(&free_text(space));
                    }
                    app.sidebar.disks.borrow_mut().iter_mut().filter(|d| d.path.as_ref() == Some(&path)).for_each(|d| d.space = Some(space));
                    app.build_sidebar();
                });
            }
            let is_current = disk.path.is_some() && disk.path == current;
            Entry::Choice(Choice { symbol: disk.symbol, note: Some(note), ..Choice::new(disk.name.clone(), move || is_current, move || app.open_disk(side, &disk)) })
        };
        let disks = self.disks.borrow();
        let (phones, disks): (Vec<_>, Vec<_>) = disks.iter().partition(|d| d.symbol == PHONE);
        let (servers, disks): (Vec<_>, Vec<_>) = disks.into_iter().partition(|d| is_server(d));
        disks.into_iter().chain(servers).map(&entry).chain([Entry::Line]).chain(phones.into_iter().map(&entry)).collect()
    }
}

impl CloudRow {
    /// For the explanation of its row.
    fn about(&self) -> Vec<String> {
        let account = Some(self.cloud.account.clone()).filter(|a| !a.is_empty());
        let folder = self.disk.path.as_ref().map(|p| readable(p));
        let room = (self.disk.path.is_some() && self.disk.space.is_none()).then(|| t("How much is free in the account is not known.").to_string());
        let here = self.room_here.map(|free| tf("On this computer {0} are free.", &[&space_text(free, None)]));
        [account, folder, room, here].into_iter().flatten().collect()
    }
}

impl App {
    /// Follows sticks, disks and servers that come and go.
    pub fn start_sidebar(self: &Rc<Self>) {
        let (app, frames) = (self.clone(), Cell::new(0));
        self.window.add_tick_callback(move |_, _| {
            frames.set(frames.get() + 1);
            if frames.get() < 2 {
                return glib::ControlFlow::Continue;
            }
            memory::start();
            app.watch_disks();
            glib::ControlFlow::Break
        });
    }

    fn volumes(&self) -> &gio::VolumeMonitor {
        self.sidebar.volumes.get_or_init(gio::VolumeMonitor::get)
    }

    fn watch_disks(self: &Rc<Self>) {
        let volumes = self.volumes();
        let app = self.clone();
        let changed = move || {
            app.read_disks();
            app.phones_changed(app.volumes());
        };
        let (a, b, c, d, e) = (changed.clone(), changed.clone(), changed.clone(), changed.clone(), changed.clone());
        volumes.connect_volume_added(move |_, _| a());
        volumes.connect_volume_removed(move |_, _| b());
        volumes.connect_mount_changed(move |_, _| c());
        let app = self.clone();
        volumes.connect_mount_added(move |_, mount| {
            app.toast(&format!("{}: {}", t("Connected"), servers::mount_name(&sites::load(), mount)));
            if let Some(path) = mount.root().path() {
                app.server_back(&path);
            }
            d();
        });
        let app = self.clone();
        volumes.connect_mount_removed(move |_, mount| {
            app.toast(&format!("{}: {}", t("Disconnected"), servers::mount_name(&sites::load(), mount)));
            match mount.root().path() {
                Some(path) if connection::server_with(&path).is_some() => app.server_gone(&path),
                path => app.leave(path),
            }
            e();
        });
        changed();
        // Free space changes also without any notice
        let app = self.clone();
        glib::timeout_add_seconds_local(30, move || {
            if app.window.is_active() {
                app.read_disks();
            }
            glib::ControlFlow::Continue
        });
    }

    /// Panels that were on a disk which is gone go home.
    fn leave(self: &Rc<Self>, gone: Option<PathBuf>) {
        let Some(gone) = gone else { return };
        for side in 0..2 {
            if self.panel(side).path().starts_with(&gone) {
                self.navigate(side, &glib::home_dir());
            }
        }
    }

    fn read_disks(self: &Rc<Self>) {
        let app = self.clone();
        spawn(async move { app.look_at_disks().await });
    }

    /// Asks the disks in the background, because a sleeping one can take seconds to answer.
    pub(super) async fn look_at_disks(self: &Rc<Self>) {
        let volumes = self.volumes();
        let mut found = vec![Disk::system()];
        let mut add = |name: String, volume: Option<gio::Volume>, mount: Option<gio::Mount>, removable: bool| {
            let root = mount.as_ref().map(|m| m.root());
            let address = root.clone().or_else(|| volume.as_ref()?.activation_root()).map(|r| r.uri().to_string()).unwrap_or_default();
            let away = root.as_ref().is_some_and(|r| !r.is_native());
            let is_phone = phone::is_phone(&address);
            let path = if is_phone { Some(self.phone_folder(&name, &address)) } else { root.and_then(|r| r.path()) };
            if mount.is_some() && path.is_none() || found.iter().any(|d| path.is_some() && d.path == path) {
                return;
            }
            let cloud = volume.as_ref().and_then(|_| clouds::of_address(&address)).map(|c| Cloud { path: path.clone(), ..c });
            let symbol = if is_phone {
                PHONE
            } else if cloud.is_some() {
                "cloud"
            } else if away {
                "network"
            } else if removable {
                "usb"
            } else {
                "disk"
            };
            found.push(Disk { name, path, symbol, volume, mount, space: None, cloud });
        };
        for volume in volumes.volumes() {
            let removable = volume.can_eject() || volume.drive().is_some_and(|d| d.is_removable());
            add(volume.name().into(), Some(volume.clone()), volume.get_mount(), removable);
        }
        for mount in volumes.mounts().into_iter().filter(|m| m.volume().is_none() && !m.is_shadowed()) {
            add(mount.name().into(), None, Some(mount.clone()), mount.can_eject());
        }
        // A server is called as the user has called it
        let sites = sites::load();
        for server in found.iter_mut().filter(|d| is_server(d)) {
            server.name = match (&server.cloud, &server.mount) {
                (Some(cloud), _) => cloud.service.clone(),
                (None, Some(mount)) => servers::mount_name(&sites, mount),
                _ => continue,
            };
        }
        self.name_places(&found);
        let asked: Vec<_> = found.iter().map(|d| (d.asked_path(), d.cloud.is_some())).collect();
        let has_phone = found.iter().any(|d| d.symbol == PHONE);
        let own = self.cloud_choices(|c| c.own.clone());
        let look = move || {
            let space = |(path, is_cloud): (Option<PathBuf>, bool)| if is_cloud { clouds::space(&path?) } else { space_of(&path?) };
            let spaces: Vec<_> = asked.into_iter().map(space).collect();
            let folders = clouds::find(&glib::home_dir(), &glib::user_config_dir(), &disks::mounts(), &own);
            let rooms: Vec<_> = folders.iter().map(|c| c.path.as_ref().and_then(|p| if c.is_disk { clouds::space(p) } else { disks::space(p) })).collect();
            (spaces, folders.into_iter().zip(rooms).collect::<Vec<_>>(), if has_phone { None } else { usb::phone_on_cable() })
        };
        let (spaces, folders, charging) = blocking(look).await.unwrap_or_default();
        self.sidebar.charging.set(charging);
        found.iter_mut().zip(spaces).for_each(|(disk, space)| disk.space = space);
        self.join_clouds(&mut found, folders);
        self.name_places(&found);
        *self.sidebar.disks.borrow_mut() = found;
        self.build_sidebar();
        (0..2).filter(|side| clouds::around(&self.panel(*side).path()).is_some()).for_each(|side| {
            self.show_head(side);
            self.show_footer(side);
        });
    }

    /// The names of servers for the way above the list.
    fn name_places(self: &Rc<Self>, found: &[Disk]) {
        set_places(found.iter().filter(|d| is_server(d)).filter_map(|d| Some((d.path.clone()?, d.name.clone()))).collect());
        (0..2).filter(|side| is_place(&self.panel(*side).path())).for_each(|side| self.show_head(side));
    }

    /// Folders and accounts in one list, each with its name.
    fn join_clouds(&self, found: &mut [Disk], folders: Vec<(Cloud, Option<Space>)>) {
        let mut spaces: Vec<(Option<PathBuf>, Option<Space>)> = folders.iter().map(|(c, space)| (c.path.clone(), *space)).collect();
        let mut clouds: Vec<Cloud> = folders.into_iter().map(|f| f.0).chain(found.iter().filter_map(|d| d.cloud.clone())).collect();
        clouds::sort(&mut clouds);
        clouds::set_found(&clouds);
        let rows = clouds::names(&clouds).into_iter().zip(clouds).map(|(name, cloud)| {
            let room = spaces.iter_mut().find(|s| s.0.is_some() && s.0 == cloud.path).and_then(|s| s.1.take());
            // An account, or the disk that the program of the cloud has attached
            let disk = match found.iter_mut().find(|d| d.cloud.as_ref() == Some(&cloud) || d.path.is_some() && d.path == cloud.path) {
                Some(disk) => {
                    disk.name = name;
                    Disk { symbol: "cloud", space: disk.space.filter(|_| disk.cloud.is_some()).or(room), ..disk.clone() }
                }
                None => Disk { name, path: cloud.path.clone(), symbol: "cloud", volume: None, mount: None, space: room.filter(|_| cloud.is_disk), cloud: None },
            };
            CloudRow { room_here: room.filter(|_| !cloud.is_disk).map(|r| r.free), cloud, disk }
        });
        *self.sidebar.clouds.borrow_mut() = rows.collect();
    }

    pub fn build_sidebar(self: &Rc<Self>) {
        let bar = &self.sidebar;
        while let Some(child) = bar.list.first_child() {
            bar.list.remove(&child);
        }
        bar.rows.borrow_mut().clear();
        // The language may have changed since the disks were read
        if let Some(computer) = bar.disks.borrow_mut().first_mut() {
            computer.name = t("System disk").into();
        }

        bar.heading(t("Places"));
        let home = glib::home_dir();
        self.place_row("goHome", t("Home"), &home, None);
        use glib::UserDirectory as Dir;
        for (symbol, name, dir) in [
            ("desktop", "Desktop", Dir::Desktop),
            ("downloads", "Downloads", Dir::Downloads),
            ("documents", "Documents", Dir::Documents),
            ("pictures", "Pictures", Dir::Pictures),
            ("music", "Music", Dir::Music),
            ("videos", "Videos", Dir::Videos),
        ] {
            if let Some(path) = glib::user_special_dir(dir).filter(|p| *p != home && disks::is_folder(p)) {
                self.place_row(symbol, t(name), &path, None);
            }
        }
        let bookmarks = store::bookmarks();
        if !bookmarks.is_empty() {
            bar.heading(t("Bookmarks"));
            let labels = places::labels();
            for path in &bookmarks {
                let letter = places::letter_of(&labels, path).map(|l| {
                    let end = gtk::Box::new(gtk::Orientation::Horizontal, 0);
                    end.append(&label(&l.to_string(), "small"));
                    end
                });
                self.place_row("bookmark", &bookmark_name(&labels, path), path, letter.as_ref());
            }
        }
        self.show_projects();
        let attached = self.show_clouds();
        self.show_backups();
        let mut disks = bar.disks.borrow().clone();
        disks.retain(|d| d.cloud.is_none() && (d.path.is_none() || !attached.contains(&d.path)));
        let (phones, disks): (Vec<_>, Vec<_>) = disks.into_iter().partition(|d| d.symbol == PHONE);
        let (servers, disks): (Vec<_>, Vec<_>) = disks.into_iter().partition(|d| is_server(d));
        bar.heading(t("Phones"));
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
        line.append(&Icon::new(PHONE, 17));
        line.append(&label(t("Photo Import"), "name"));
        self.row(&line, t("Copy photos and videos…"), None, |app, _| app.import_photos(None));
        phones.iter().for_each(|d| self.disk_row(d, None));
        if phones.is_empty()
            && let Some(maker) = bar.charging.get()
        {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            line.append(&Icon::new(PHONE, 17));
            let name = label(if maker == Maker::Apple { "iPhone" } else { "Android" }, "name");
            name.set_hexpand(true);
            line.append(&name);
            line.append(&label("●", "warn"));
            self.row(&line, t("The phone is charging but not sharing its files"), None, |app, _| app.import_photos(None));
        }
        let waiting = self.phones.unfinished.borrow().clone();
        for unfinished in waiting.into_iter().filter(|u| u.is_stopped) {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            line.append(&Icon::new("play", 17));
            line.append(&label(&tf("Finish: {0}", &[&unfinished.head.phone_name]), "name"));
            self.row(&line, t("Goes on with copying from where it stopped"), None, move |app, _| app.show_task(&unfinished));
        }
        bar.heading(t("Disks"));
        disks.iter().for_each(|d| self.disk_row(d, None));
        if !servers.is_empty() {
            bar.heading(t("Servers"));
            servers.iter().for_each(|d| self.disk_row(d, None));
        }
        bar.mark(&self.panel(self.active()).path());
    }

    /// `beside` lies on the row at the right: a button inside of another one would never be clicked.
    pub(super) fn row(self: &Rc<Self>, content: &gtk::Box, tip: &str, beside: Option<&gtk::Button>, go: impl Fn(&Rc<App>, usize) + 'static) -> gtk::Button {
        let row = gtk::Button::builder().child(content).css_classes(["place"]).focusable(false).build();
        set_tip(&row, tip);
        let app = self.clone();
        row.connect_clicked(move |row| {
            let state = gtk::prelude::WidgetExt::display(row).default_seat().and_then(|s| s.keyboard()).map_or(gdk::ModifierType::empty(), |k| k.modifier_state());
            let side = if state.contains(gdk::ModifierType::ALT_MASK) { 1 - app.active() } else { app.active() };
            go(&app, side);
            app.list().grab_focus();
        });
        match beside {
            Some(button) => {
                let both = gtk::Overlay::builder().child(&row).build();
                both.add_overlay(button);
                self.sidebar.list.append(&both);
            }
            None => self.sidebar.list.append(&row),
        }
        row
    }

    /// After bookmarks or servers have changed.
    pub fn show_places_again(self: &Rc<Self>) {
        self.build_sidebar();
        (0..2).for_each(|side| self.show_head(side));
    }

    fn place_row(self: &Rc<Self>, symbol: &str, name: &str, path: &Path, end: Option<&gtk::Box>) {
        let (own, is_bookmark) = (path.to_path_buf(), symbol == "bookmark");
        let tip = readable(path);
        self.path_row(symbol, name, path, &tip, end, None, move |app| {
            let mut entries = Vec::new();
            if is_bookmark {
                entries.push(app.rename_bookmark_entry(&own));
                let (app, own) = (app.clone(), own.clone());
                let remove = Choice::new(
                    t("Remove from Bookmarks"),
                    || false,
                    move || {
                        store::toggle_bookmark(&own);
                        app.show_places_again();
                    },
                );
                entries.push(Entry::Choice(Choice { symbol: "minus", ..remove }));
            }
            entries
        });
    }

    /// A folder, with something at the end of its row and more in its menu.
    pub(super) fn path_row(
        self: &Rc<Self>,
        symbol: &str,
        name: &str,
        path: &Path,
        tip: &str,
        end: Option<&gtk::Box>,
        go: Option<Rc<dyn Fn(&Rc<App>)>>,
        more: impl Fn(&Rc<App>) -> Vec<Entry> + 'static,
    ) -> gtk::Button {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
        line.append(&Icon::new(symbol, 17));
        let title = label(name, "name");
        line.append(&title);
        if let Some(end) = end {
            title.set_hexpand(true);
            line.append(end);
        }
        let target = path.to_path_buf();
        let tip = format!("{tip}\n{}", t("Click: active panel • Alt+click: opposite panel"));
        let row = self.row(&line, &tip, None, move |app, side| match &go {
            Some(go) => go(app),
            None => app.visit(side, &target),
        });
        row.update_property(&[gtk::accessible::Property::Label(name)]);
        let own = path.to_path_buf();
        self.add_menu(&row, move |app| {
            let own = own.clone();
            let mut entries = app.places_to_open(move |app, side| app.visit(side, &own));
            entries.extend(more(app));
            entries
        });
        let own = path.to_path_buf();
        self.accept_files(&row, move |_, _| Some(own.clone()));
        self.sidebar.rows.borrow_mut().push((row.clone(), path.to_path_buf()));
        row
    }

    /// The heading and the rows of all clouds that are not hidden. Gives back their folders.
    fn show_clouds(self: &Rc<Self>) -> Vec<Option<PathBuf>> {
        let clouds = self.sidebar.clouds.borrow();
        let shown: Vec<_> = clouds.iter().filter(|c| !self.cloud_choices(|choices| choices.hides(&c.cloud))).collect();
        if !shown.is_empty() {
            let heading = self.sidebar.heading(t("Clouds"));
            self.add_menu(&heading, |app| vec![app.add_cloud_entry()]);
        }
        shown.iter().for_each(|c| if c.cloud.is_lost() { self.lost_row(&c.cloud) } else { self.disk_row(&c.disk, Some(c)) });
        clouds.iter().map(|c| c.disk.path.clone()).collect()
    }

    /// The program of a cloud is here, but nothing says where its folder is.
    fn lost_row(self: &Rc<Self>, cloud: &Cloud) {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
        line.append(&Icon::new("cloud", 17));
        let info = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).build();
        info.append(&label(&cloud.service, "name"));
        info.append(&label(t("Add a Cloud Folder…"), "small"));
        line.append(&info);
        let service = cloud.service.clone();
        let add = move |app: &Rc<App>, _| {
            let (app, service) = (app.clone(), service.clone());
            spawn(async move { app.add_cloud(Some(&service)).await });
        };
        let tip = tf("{0} is installed, but its folder is not visible. Start its program, or click to add the folder.", &[&cloud.service]);
        let row = self.row(&line, &tip, None, add);
        row.add_css_class("gone");
        let cloud = cloud.clone();
        self.add_menu(&row, move |app| vec![app.add_cloud_entry(), app.hide_cloud_entry(&cloud)]);
    }

    fn disk_row(self: &Rc<Self>, disk: &Disk, cloud: Option<&CloudRow>) {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
        let icon = Icon::new(disk.symbol, 17);
        icon.set_valign(gtk::Align::Start);
        icon.set_margin_top(1);
        line.append(&icon);
        let info = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).build();
        info.append(&label(&disk.name, "name"));
        if let Some(space) = disk.space {
            let part = space.used as f64 / space.total as f64;
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            let bar = gtk::ProgressBar::builder().fraction(part).hexpand(true).valign(gtk::Align::Center).build();
            if part >= 0.9 {
                bar.add_css_class("full");
            }
            line.append(&bar);
            line.append(&gtk::Label::builder().label(format!("{:.0}%", part * 100.0)).css_classes(["small"]).build());
            info.append(&line);
            info.append(&label(&format!("{} / {}", space_text(space.used, Some(space.total)), space_text(space.total, None)), "small"));
            info.append(&label(&free_text(space), "small"));
        }
        line.append(&info);
        let eject = disk.mount.as_ref().filter(|m| m.can_unmount() || m.can_eject()).map(|_| {
            let eject = icon_button("eject", 15, "small");
            eject.set_valign(gtk::Align::Start);
            eject.set_halign(gtk::Align::End);
            eject.set_margin_top(6);
            eject.set_margin_end(6);
            info.set_margin_end(30);
            set_tip(&eject, &format!("{} {}", t(if is_server(disk) { "Disconnect" } else { "Safely eject" }), disk.name));
            let (app, disk) = (self.clone(), disk.clone());
            eject.connect_clicked(move |_| app.eject(&disk));
            eject
        });
        let own = disk.clone();
        let mut tip = cloud.map(CloudRow::about).unwrap_or_default();
        tip.push(t("Click: active panel • Alt+click: opposite panel").into());
        let row = self.row(&line, &tip.join("\n"), eject.as_ref(), move |app, side| app.open_disk(side, &own));
        if cloud.is_some() && disk.path.is_none() {
            row.add_css_class("gone");
        }
        let (own, cloud) = (disk.clone(), cloud.map(|c| c.cloud.clone()));
        self.add_menu(&row, move |app| {
            let mut entries = app.disk_menu(&own);
            entries.extend(cloud.iter().filter_map(|c| app.copy_here_entry(c)));
            entries.extend(cloud.iter().map(|c| app.hide_cloud_entry(c)));
            entries
        });
        if let Some(path) = &disk.path {
            let own = path.clone();
            self.accept_files(&row, move |_, _| Some(own.clone()));
            self.sidebar.rows.borrow_mut().push((row, path.clone()));
        }
    }

    /// The menu of the right mouse button.
    pub fn add_menu(self: &Rc<Self>, row: &impl IsA<gtk::Widget>, entries: impl Fn(&Rc<App>) -> Vec<Entry> + 'static) {
        let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
        let (app, own) = (self.clone(), row.upcast_ref::<gtk::Widget>().downgrade());
        click.connect_pressed(move |_, _, x, y| {
            if let Some(row) = own.upgrade() {
                let app = app.clone();
                // The rows are made anew when a disk comes, and the menu has to stay
                let bar = app.sidebar.root.upcast_ref::<gtk::Widget>();
                let place = row.compute_point(bar, &gtk::graphene::Point::new(x as f32, y as f32)).filter(|_| row.is_ancestor(bar));
                let (parent, x, y) = place.map_or((&row, x, y), |p| (bar, p.x().into(), p.y().into()));
                // Its explanation would cover the menu
                let explains = row.has_tooltip();
                row.set_has_tooltip(false);
                let own = row.clone();
                menu::popup(&app, parent, Some((x, y)), entries(&app)).connect_closed(move |_| {
                    own.set_has_tooltip(explains);
                    app.list().grab_focus();
                });
            }
        });
        row.add_controller(click);
    }

    fn places_to_open(self: &Rc<Self>, go: impl Fn(&Rc<App>, usize) + Clone + 'static) -> Vec<Entry> {
        let entry = |symbol, title, is_other: bool| {
            let (app, go) = (self.clone(), go.clone());
            let run = move || go(&app, if is_other { 1 - app.active() } else { app.active() });
            Entry::Choice(Choice { symbol, ..Choice::new(t(title), || false, run) })
        };
        vec![entry("openSelected", "Open", false), entry("sameFolder", "Open in the Other Panel", true)]
    }

    fn disk_menu(self: &Rc<Self>, disk: &Disk) -> Vec<Entry> {
        let own = disk.clone();
        let mut entries = self.places_to_open(move |app, side| app.open_disk(side, &own));
        if disk.symbol == PHONE {
            let (app, own) = (self.clone(), disk.address());
            entries.push(Entry::Choice(Choice { symbol: PHONE, ..Choice::new(t("Copy photos and videos…"), || false, move || app.import_photos(own.as_deref())) }));
        }
        if disk.mount.as_ref().is_some_and(|m| m.can_unmount() || m.can_eject()) {
            let (app, own) = (self.clone(), disk.clone());
            entries.push(Entry::Choice(Choice { symbol: "eject", ..Choice::new(t(if is_server(disk) { "Disconnect" } else { "Eject" }), || false, move || app.eject(&own)) }));
        }
        entries
    }

    /// Opens a disk that is not attached yet, by its name.
    pub fn open_place(self: &Rc<Self>, side: usize, name: &str) {
        let is_it = |d: &&Disk| d.path.is_none() && d.name == name;
        let own = self.sidebar.disks.borrow().iter().find(is_it).cloned();
        let cloud = || self.sidebar.clouds.borrow().iter().map(|c| &c.disk).find(is_it).cloned();
        if let Some(disk) = own.or_else(cloud) {
            self.open_disk(side, &disk);
        }
    }

    /// Attaches the disk first when it is not attached yet.
    fn open_disk(self: &Rc<Self>, side: usize, disk: &Disk) {
        if let Some(path) = &disk.path {
            return self.navigate(side, path);
        }
        let Some(volume) = disk.volume.clone() else { return };
        let app = self.clone();
        spawn(async move {
            let ask = gtk::MountOperation::new(Some(&app.window));
            match volume.mount_future(gio::MountMountFlags::NONE, Some(&ask)).await {
                Ok(()) => {
                    if let Some(path) = volume.get_mount().and_then(|m| m.root().path()) {
                        app.navigate(side, &path);
                    }
                }
                Err(e) if e.matches(gio::IOErrorEnum::FailedHandled) || e.matches(gio::IOErrorEnum::Cancelled) => {}
                Err(e) => app.toast(e.message()),
            }
        });
    }

    /// The server of the active panel, or the only one there is.
    pub(super) fn server_to_leave(&self) -> Option<Disk> {
        let path = self.panel(self.active()).path();
        let disks = self.sidebar.disks.borrow();
        let servers: Vec<_> = disks.iter().filter(|d| is_server(d)).collect();
        let own = servers.iter().find(|d| d.path.as_ref().is_some_and(|p| path.starts_with(p)));
        own.or(servers.first().filter(|_| servers.len() == 1)).map(|d| (*d).clone())
    }

    pub(super) fn eject(self: &Rc<Self>, disk: &Disk) {
        let Some(mount) = disk.mount.clone() else { return };
        // A panel that shows the disk would keep it in use
        self.leave(disk.path.clone());
        disk.path.iter().for_each(|path| self.forget_server(path));
        let (app, name, is_server) = (self.clone(), disk.name.clone(), is_server(disk));
        spawn(async move {
            let ask = gtk::MountOperation::new(Some(&app.window));
            let done = if mount.can_eject() {
                mount.eject_with_operation_future(gio::MountUnmountFlags::NONE, Some(&ask)).await
            } else {
                mount.unmount_with_operation_future(gio::MountUnmountFlags::NONE, Some(&ask)).await
            };
            match done {
                Ok(()) if is_server => {}
                Ok(()) => app.toast(&tf("You can now unplug it: {0}", &[&name])),
                Err(e) if e.matches(gio::IOErrorEnum::FailedHandled) || e.matches(gio::IOErrorEnum::Cancelled) => {}
                Err(e) if e.matches(gio::IOErrorEnum::Busy) => app.toast(t("This disk is still in use.")),
                Err(e) => app.toast(e.message()),
            }
        });
    }
}
