//! "Share": prepares a copy without the place where a photo was taken, and opens the messenger or the page that it is
//! for. The user puts it in there and sends it; the program never does.

mod card;
mod places;
mod send;
mod work;

use super::icons::Icon;
use super::style::{background, spawn};
use super::{App, label, media, menu, pictures};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::folder::kind_of;
use margib_core::names::{display_name, size_text};
use margib_core::share::places::{Group, Place, Places};
use margib_core::share::{self, MOST, Wish};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use send::Way;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use work::Work;

/// Columns of the places, and how wide everything is
const WIDTH: i32 = 336;
const HEAD: (i32, i32) = (48, 34);

pub struct Share {
    app: Rc<App>,
    /// Questions and messages belong to this window
    window: gtk::Window,
    paths: Rc<[PathBuf]>,
    photos: usize,
    /// Folders, or more files than a page takes: they go as one ZIP
    is_packed: bool,
    /// Of the files as they are
    size: Cell<u64>,
    work: RefCell<Option<Rc<Work>>>,
    wish: Cell<Wish>,
    popover: gtk::Popover,
    about: gtk::Label,
    where_taken: gtk::Label,
    pin: Icon,
    sizes: [gtk::ToggleButton; 2],
    tell: Box<dyn Fn(&str)>,
    /// Somebody wants the copies, so closing the small window does not end the work
    is_wanted: Cell<bool>,
    /// A question is on the screen, and the window that shows how far it is would cover it
    is_asking: Cell<bool>,
    /// Whether a film tells where it was made. None until somebody has begun to look
    film_place: Cell<Option<bool>>,
}

pub fn symbol_of(group: Group) -> &'static str {
    match group {
        Group::Messenger => "chat",
        Group::Public | Group::Own => "gitWeb",
        Group::Notes => "notes",
    }
}

pub fn name_of(place: &Place) -> &str {
    if place.id == "photos" { t("Google Photos") } else { &place.name }
}

impl App {
    /// Shares what is selected in the panel.
    pub fn share_selected(self: &Rc<Self>) {
        let (app, folder) = (self.clone(), self.list().folder());
        let chosen = self.list().selected();
        let is_far = folder.place.is_some();
        spawn(async move {
            // Of a phone only one file is fetched at a time
            let paths = match chosen[..] {
                [n] if is_far => app.local_file(&folder, n, true).await.into_iter().collect(),
                _ if is_far => return app.toast(t("Copy the files to this computer first.")),
                _ => app.selected_paths(),
            };
            if paths.is_empty() {
                return app.toast(t("Select a file or folder first."));
            }
            let own = app.clone();
            app.share(app.window.upcast_ref(), None, paths, false, move |text| own.toast(text));
        });
    }

    /// Opens over the button, or in the middle of the window.
    pub fn share(self: &Rc<Self>, window: &gtk::Window, button: Option<&gtk::Button>, paths: Vec<PathBuf>, by_mail: bool, tell: impl Fn(&str) + 'static) {
        let (app, window, button) = (self.clone(), window.clone(), button.cloned());
        spawn(async move {
            let asked = paths.clone();
            let (has_folder, size) = background(move || {
                let infos = asked.iter().filter_map(|p| p.metadata().ok());
                infos.fold((false, 0), |(has_folder, size), i| (has_folder || i.is_dir(), size + if i.is_dir() { 0 } else { i.len() }))
            })
            .await;
            let share = Share::new(app, window, paths, has_folder, size, Box::new(tell));
            if by_mail {
                share.prepare();
                share.go(Way::Mail);
            } else {
                share.open(button);
            }
        });
    }
}

fn tile(symbol: &str, title: &str) -> gtk::Button {
    let inside = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).valign(gtk::Align::Center).build();
    inside.append(&Icon::new(symbol, 19));
    inside.append(&gtk::Label::builder().label(title).ellipsize(gtk::pango::EllipsizeMode::End).build());
    gtk::Button::builder().child(&inside).css_classes(["tile"]).hexpand(true).height_request(58).build()
}

fn place_tile(place: &Place) -> gtk::Button {
    let inside = gtk::Box::builder().spacing(8).build();
    inside.append(&Icon::new(symbol_of(place.group), 16));
    inside.append(&gtk::Label::builder().label(name_of(place)).xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::End).build());
    gtk::Button::builder().child(&inside).css_classes(["tile", "low"]).build()
}

impl Share {
    fn new(app: Rc<App>, window: gtk::Window, paths: Vec<PathBuf>, has_folder: bool, size: u64, tell: Box<dyn Fn(&str)>) -> Rc<Share> {
        let is_small = app.settings.borrow().flag("shareSmall", true);
        let size_button = |title: &str| gtk::ToggleButton::builder().label(title).css_classes(["segment"]).build();
        Rc::new(Share {
            photos: if has_folder { 0 } else { paths.iter().filter(|p| share::is_photo(p)).count() },
            is_packed: has_folder || paths.len() > MOST,
            size: Cell::new(size),
            work: RefCell::default(),
            wish: Cell::new(Wish { is_small, is_clean: true }),
            popover: menu::new_popover(gtk::PositionType::Top),
            about: label("", "small"),
            where_taken: label("", "small"),
            pin: Icon::new("placeMark", 14),
            sizes: [size_button(t("To send")), size_button(t("Original|size"))],
            tell,
            is_asking: Cell::default(),
            is_wanted: Cell::default(),
            film_place: Cell::default(),
            paths: paths.into(),
            app,
            window,
        })
    }

    fn open(self: Rc<Self>, button: Option<gtk::Button>) {
        let share = self;
        share.build();
        let popover = &share.popover;
        match &button {
            Some(button) => popover.set_parent(button),
            None => {
                let content = share.window.child().unwrap_or_else(|| share.window.clone().upcast());
                popover.set_parent(&content);
                popover.set_position(gtk::PositionType::Bottom);
                let high = popover.child().map_or(0, |c| c.measure(gtk::Orientation::Vertical, WIDTH).1);
                popover.set_pointing_to(Some(&gdk::Rectangle::new(content.width() / 2, ((content.height() - high) / 2).max(0), 1, 1)));
            }
        }
        let own = share.clone();
        popover.connect_closed(move |popover| {
            if !own.is_wanted.get() {
                own.stop();
            }
            let popover = popover.clone();
            glib::idle_add_local_once(move || popover.unparent());
        });
        menu::open(popover);
        share.prepare();
    }

    fn stop(&self) {
        if let Some(work) = self.work.take() {
            work.stop();
        }
    }

    fn build(self: &Rc<Self>) {
        let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(10).width_request(WIDTH).build();
        all.append(&self.head());

        // What the system can do
        let ways = gtk::Box::builder().spacing(7).homogeneous(true).build();
        let mut list = vec![(tile("copy", t("Copy")), Way::Copy), (tile("mail", t("E-mail")), Way::Mail)];
        if send::has_bluetooth() {
            list.push((tile("bluetooth", "Bluetooth"), Way::Bluetooth));
        }
        for (button, way) in list {
            self.on(&button, way);
            ways.append(&button);
        }
        all.append(&ways);

        let places = Places::load();
        all.append(&label(t("My places"), "heading"));
        let grid = gtk::Grid::builder().column_spacing(7).row_spacing(7).column_homogeneous(true).build();
        let count = places.chosen.len();
        for (n, place) in places.chosen.iter().filter_map(|id| places.find(id)).enumerate() {
            let button = place_tile(place);
            // "Facebook, page, 3 of 6" for those who hear it
            let what = send::word_for(place);
            button.update_property(&[gtk::accessible::Property::Label(&format!("{}, {what}, {}", name_of(place), tf("{0} of {1}", &[&(n + 1), &count])))]);
            button.set_sensitive(send::can_open(place));
            self.on(&button, Way::Place(place.clone()));
            grid.attach(&button, n as i32 % 3, n as i32 / 3, 1, 1);
        }
        if count > 0 {
            all.append(&grid);
        }
        all.append(&self.last_line(&places));
        if let Some(settings) = self.settings() {
            all.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
            all.append(&settings);
        }
        self.popover.add_css_class("share");
        self.popover.set_child(Some(&all));
        // Arrows go over the tiles, as they lie
        let keys = gtk::EventControllerKey::new();
        let popover = self.popover.downgrade();
        keys.connect_key_pressed(move |_, key, _, state| {
            let way = match key {
                gdk::Key::Left => gtk::DirectionType::Left,
                gdk::Key::Right => gtk::DirectionType::Right,
                gdk::Key::Up => gtk::DirectionType::Up,
                gdk::Key::Down => gtk::DirectionType::Down,
                _ => return glib::Propagation::Proceed,
            };
            if state.is_empty() {
                if let Some(popover) = popover.upgrade() {
                    popover.child_focus(way);
                }
            }
            glib::Propagation::Stop
        });
        all.add_controller(keys);
    }

    fn on(self: &Rc<Self>, button: &gtk::Button, way: Way) {
        let own = Rc::downgrade(self);
        button.connect_clicked(move |_| {
            if let Some(share) = own.upgrade() {
                share.go(way.clone());
            }
        });
    }

    /// The copies are wanted now.
    fn go(self: &Rc<Self>, way: Way) {
        self.is_wanted.set(true);
        self.popover.popdown();
        let own = self.clone();
        spawn(async move {
            own.give(way).await;
            own.stop();
        });
    }

    /// Up to three small pictures, the name and the size.
    fn head(self: &Rc<Self>) -> gtk::Box {
        let line = gtk::Box::builder().spacing(10).build();
        let shown: Vec<PathBuf> = self.paths.iter().take(3).cloned().collect();
        let images = gtk::Fixed::builder().valign(gtk::Align::Center).hexpand(false).build();
        for (n, path) in shown.into_iter().enumerate() {
            let place = gtk::Box::builder().width_request(HEAD.0).height_request(HEAD.1).css_classes(["mini"]).build();
            let icon = Icon::new("", 30);
            icon.set_hexpand(true);
            icon.set_file(if path.extension().is_none() && self.is_packed { Kind::Dir } else { kind_of(&path) }, false);
            place.append(&icon);
            images.put(&place, n as f64 * 20.0, 0.0);
            spawn(async move {
                let Some(picture) = background(move || small_picture(&path, HEAD.0 * 2)).await else { return };
                let picture = gtk::Picture::for_paintable(&pictures::fill(&picture, HEAD.0, HEAD.1, 4.0).unwrap_or(picture.upcast()));
                place.remove(&icon);
                place.append(&picture);
            });
        }
        line.append(&images);
        let texts = gtk::Box::builder().orientation(gtk::Orientation::Vertical).valign(gtk::Align::Center).hexpand(true).build();
        let title = match &self.paths[..] {
            [path] => display_name(path),
            all if self.photos == all.len() => tf("Photos: {0}", &[&all.len()]),
            all => tf("Files: {0}", &[&all.len()]),
        };
        texts.append(&gtk::Label::builder().label(title).xalign(0.0).ellipsize(gtk::pango::EllipsizeMode::Middle).css_classes(["strong"]).build());
        self.about.set_wrap(true);
        let mut about = if self.size.get() > 0 { size_text(self.size.get() as i64) } else { String::new() };
        let mut add = |text: String| about = if about.is_empty() { text } else { format!("{about}, {text}") };
        let kinds: Vec<_> = self.paths.iter().filter(|p| share::is_converted(p)).map(|p| p.extension().unwrap_or_default().to_string_lossy().to_uppercase()).collect();
        if self.photos > 0
            && let Some(kind) = kinds.first()
        {
            add(tf("{0} will become JPEG", &[kind]));
        }
        if self.is_packed {
            add(t("it will go as one ZIP").into());
        }
        self.about.set_text(&about);
        texts.append(&self.about);
        line.append(&texts);
        line
    }

    fn last_line(self: &Rc<Self>, places: &Places) -> gtk::Box {
        let line = gtk::Box::builder().spacing(2).build();
        let last = self.app.settings.borrow().text("lastPlace").map(str::to_string);
        if let Some(place) = last.filter(|id| !places.is_chosen(id)).and_then(|id| places.find(&id)).filter(|p| send::can_open(p)) {
            let button = gtk::Button::builder().label(tf("Last: {0}", &[&name_of(place)])).css_classes(["link"]).build();
            self.on(&button, Way::Place(place.clone()));
            line.append(&button);
        }
        let more = gtk::Button::builder().label(t("More Places…")).css_classes(["link"]).hexpand(true).halign(gtk::Align::End).build();
        let own = Rc::downgrade(self);
        more.connect_clicked(move |_| {
            if let Some(share) = own.upgrade() {
                share.is_wanted.set(true);
                share.popover.popdown();
                places::show(&share);
            }
        });
        line.append(&more);
        line
    }

    /// What is taken out of the copy, and how large it is. None when that means nothing for these files.
    fn settings(self: &Rc<Self>) -> Option<gtk::Box> {
        let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(9).build();
        let has = |kind| self.paths.iter().any(|p| kind_of(p) == kind);
        let note = |text: &str| gtk::Label::builder().label(text).xalign(0.0).wrap(true).css_classes(["small"]).build();
        let (has_films, has_folder) = (has(Kind::Video), self.is_packed && self.photos == 0);
        if self.photos > 0 {
            let clean = gtk::CheckButton::builder().label(t("Remove place and camera data")).active(true).build();
            let own = Rc::downgrade(self);
            clean.connect_toggled(move |clean| {
                if let Some(share) = own.upgrade() {
                    share.wish.set(Wish { is_clean: clean.is_active(), ..share.wish.get() });
                    share.prepare();
                }
            });
            let block = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).build();
            block.append(&clean);
            block.append(&self.place_line());
            all.append(&block);
        }
        if has_films {
            all.append(&note(t("The program does not remove the place from videos.")));
            if self.photos == 0 {
                all.append(&self.place_line());
            }
        }
        if has(Kind::Doc) || has(Kind::Book) || has(Kind::Sheet) || has(Kind::Pdf) {
            all.append(&note(t("A document can contain the name of its author.")));
        }
        if has_folder {
            all.append(&note(t("Photos in a folder keep all their data, also the place.")));
        }
        if self.photos > 0 {
            let line = gtk::Box::builder().spacing(10).build();
            line.append(&gtk::Label::builder().label(t("Size")).hexpand(true).xalign(0.0).build());
            let segments = gtk::Box::builder().css_classes(["segments"]).build();
            self.sizes[1].set_group(Some(&self.sizes[0]));
            self.sizes[usize::from(!self.wish.get().is_small)].set_active(true);
            for (n, button) in self.sizes.iter().enumerate() {
                segments.append(button);
                let own = Rc::downgrade(self);
                button.connect_clicked(move |_| {
                    let Some(share) = own.upgrade().filter(|s| s.wish.get().is_small != (n == 0)) else { return };
                    share.wish.set(Wish { is_small: n == 0, ..share.wish.get() });
                    share.app.settings.borrow_mut().set_flag("shareSmall", n == 0);
                    share.app.save_soon();
                    share.prepare();
                });
            }
            line.append(&segments);
            all.append(&line);
        }
        all.first_child().is_some().then_some(all)
    }

    fn place_line(&self) -> gtk::Box {
        let line = gtk::Box::builder().spacing(5).margin_start(if self.photos > 0 { 22 } else { 0 }).build();
        self.pin.add_css_class("pin");
        self.pin.set_visible(false);
        // For photos its room is kept, so nothing moves when it is known
        self.where_taken.set_visible(self.photos > 0);
        line.append(&self.pin);
        line.append(&self.where_taken);
        line
    }

    fn say_where(&self, text: &str) {
        self.pin.set_visible(true);
        self.where_taken.set_visible(true);
        self.where_taken.set_text(text);
    }

    /// Begins the copies again for other settings.
    fn prepare(self: &Rc<Self>) {
        self.stop();
        if self.photos == 0 {
            self.look_at_films();
        }
        if self.is_packed {
            return;
        }
        let own = Rc::downgrade(self);
        let work = Work::start(&self.paths, self.wish.get(), move || {
            if let Some(share) = own.upgrade() {
                share.show_sizes();
            }
        });
        self.work.replace(Some(work));
        self.show_sizes();
    }

    fn show_sizes(&self) {
        let work = self.work.borrow();
        let Some(work) = work.as_ref().filter(|_| self.photos > 0) else { return };
        let (size, places) = work.sum();
        let own = usize::from(!work.wish.is_small);
        let titles = [t("To send"), t("Original|size")];
        let exact = if work.is_done() { size_text(size as i64) } else { t("counting…").into() };
        self.sizes[own].set_label(&format!("{}, {exact}", titles[own]));
        if own == 0 {
            self.sizes[1].set_label(&format!("{}, {}", titles[1], size_text(self.size.get() as i64)));
        }
        if places > 0 {
            let one = t("This photo records where it was taken");
            self.say_where(&if self.photos == 1 { one.into() } else { tf("The place is recorded in {0} of {1} photos", &[&places, &self.photos]) });
        }
    }

    /// A film tells where it was made, too, but nothing is taken out of it.
    fn look_at_films(self: &Rc<Self>) {
        let films: Vec<PathBuf> = self.paths.iter().filter(|p| kind_of(p) == Kind::Video).cloned().collect();
        if films.is_empty() || self.film_place.replace(self.film_place.get().or(Some(false))).is_some() {
            return;
        }
        let own = self.clone();
        spawn(async move {
            if background(move || films.iter().take(MOST).any(|p| media::probe(p).is_some_and(|a| a.place.is_some()))).await {
                own.film_place.set(Some(true));
                own.say_where(t("This video records where it was made"));
            }
        });
    }
}

/// For the head and the card. Reads the disk.
fn small_picture(path: &Path, width: i32) -> Option<gdk::Texture> {
    match kind_of(path) {
        Kind::Img => pictures::load(path, width).map(|p| p.0),
        Kind::Video => super::frames::look(path, width).map(|l| l.picture),
        _ => None,
    }
}
