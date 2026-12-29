//! The window that copies photos: it leads to the cable, lets choose, shows the work and its result.

use super::files::Files;
use super::{Kept, Source, address_of, erase, group_title, is_phone, keep, kept, phones_in, report};
use crate::ui::dialogs::{self, frame};
use crate::ui::icons::Icon;
use crate::ui::servers::titled;
use crate::ui::style::{background, spawn};
use crate::ui::{App, label};
use futures_channel::mpsc;
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::Cancel;
use margib_core::disks;
use margib_core::names::{date_text, display_name, exists, grouped, size_text, space_text};
use margib_core::phone::choice::{Dates, Kinds};
use margib_core::phone::erase::Refusal;
use margib_core::phone::import::{End, Now};
use margib_core::phone::journal::{self, History};
use margib_core::phone::line::Line;
use margib_core::phone::order::{FOLDERS, Folders, Order};
use margib_core::phone::plan::{self, Phoned, Place, Plan, Wish};
use margib_core::phone::scan::{self, Group};
use margib_core::phone::target::{Disk, RealDisk};
use margib_core::phone::task::{Outcome, Task, away_text, memo};
use margib_core::phone::there::There;
use margib_core::phone::usb::{self, Maker};
use margib_core::phone::{Away, DELETES, Item, Trouble};
use margib_core::text::{t, tf};
use margib_core::transfer::Work;
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::Ordering::Relaxed;
use std::time::Duration;

const WIDTH: i32 = 720;
/// So many folders are seen at once; more of them scroll
const FOLDER_ROWS: i32 = 8;
const ROW_HEIGHT: i32 = 30;
const DAY: i64 = 86_400;
/// When the list of a phone is read again
const LATER: [Duration; 2] = [Duration::from_secs(3), Duration::from_secs(15)];
const KINDS: [(Kinds, &str, &str); 3] = [(Kinds::All, "all", "Photos and videos"), (Kinds::Photos, "photos", "Photos only"), (Kinds::Films, "films", "Videos only")];

#[derive(Clone, Copy, PartialEq)]
enum Period {
    All,
    Month,
    ThisYear,
    Older,
    Year(i32),
    Between,
}

pub struct Window {
    app: Rc<App>,
    window: gtk::Window,
    volumes: gio::VolumeMonitor,
    pages: gtk::Stack,
    buttons: gtk::Box,
    note: gtk::Label,
    // Where from
    from: gtk::DropDown,
    sources: RefCell<Vec<Source>>,
    /// A folder chosen by the user
    own: RefCell<Option<Source>>,
    source: RefCell<Option<Source>>,
    /// Folders, or all files one by one
    views: [gtk::ToggleButton; 2],
    /// What belongs only to one of the two views
    of_view: [RefCell<Vec<gtk::Widget>>; 2],
    files: Rc<Files>,
    /// The choice of folders that the files were marked for, and how many files there were then
    marked_for: RefCell<Option<Wish>>,
    marked: Cell<usize>,
    // What
    kinds: [gtk::ToggleButton; 3],
    period: gtk::DropDown,
    periods: RefCell<Vec<Period>>,
    between: gtk::Box,
    days: [gtk::Entry; 2],
    groups: gtk::ListBox,
    group_boxes: RefCell<Vec<(Group, gtk::CheckButton)>>,
    /// How many files each folder has, and their size
    group_sums: RefCell<Vec<[gtk::Label; 2]>>,
    reading: gtk::Label,
    // Where to
    target: RefCell<PathBuf>,
    target_text: gtk::Label,
    target_free: gtk::Label,
    folders: gtk::DropDown,
    apart: gtk::DropDown,
    also_here: gtk::CheckButton,
    result: gtk::Box,
    // What is known
    is_read: Cell<bool>,
    found: RefCell<Vec<Item>>,
    phone: RefCell<Arc<Phoned>>,
    place: RefCell<Arc<Place>>,
    has_place: Cell<bool>,
    plan: RefCell<Plan>,
    /// Only the last question gets its answer
    reads: RefCell<Cancel>,
    looks: RefCell<Cancel>,
    counts: Cell<u64>,
    is_filling: Cell<bool>,
    away: Cell<Option<Away>>,
    guide: gtk::Box,
    guide_state: RefCell<Option<(bool, Option<Maker>, Option<Away>)>>,
    work: gtk::Box,
    task: RefCell<Option<Arc<Task>>>,
    ended: gtk::Box,
    /// The next choice is for a second copy, so what is on another disk counts too
    is_second: Cell<bool>,
}

fn column(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Vertical, spacing)
}

fn line(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Horizontal, spacing)
}

fn button(title: &str, class: &str, act: impl Fn() + 'static) -> gtk::Button {
    let button = gtk::Button::builder().label(title).css_classes([class]).valign(gtk::Align::Center).build();
    button.connect_clicked(move |_| act());
    button
}

fn wrapped(text: &str, class: &str) -> gtk::Label {
    // It asks for no width of its own: a long sentence must not widen the window
    let label = gtk::Label::builder().label(text).css_classes([class]).xalign(0.0).wrap(true).max_width_chars(1).hexpand(true);
    label.wrap_mode(gtk::pango::WrapMode::WordChar).build()
}

/// A colored field with a symbol, a sentence and an explanation.
pub fn notice(class: &str, symbol: &str, title: &str, text: &str) -> gtk::Box {
    let root = line(12);
    root.set_css_classes(&["notice", class]);
    let icon = Icon::new(symbol, 20);
    icon.set_valign(gtk::Align::Start);
    root.append(&icon);
    let texts = column(2);
    texts.set_hexpand(true);
    texts.append(&wrapped(title, "strong"));
    if !text.is_empty() {
        texts.append(&wrapped(text, "plain"));
    }
    root.append(&texts);
    root
}

/// A step of the way: done, under way or still to come.
fn step(state: Option<bool>, title: &str, text: &str) -> gtk::Box {
    let root = line(12);
    root.set_css_classes(&["step-row"]);
    let mark = match state {
        Some(true) => Icon::new("check", 16).upcast::<gtk::Widget>(),
        _ => gtk::Box::builder().valign(gtk::Align::Center).build().upcast(),
    };
    let ring = gtk::CenterBox::builder()
        .valign(gtk::Align::Start)
        .css_classes([
            "ring",
            if state == Some(true) {
                "good"
            } else if state == Some(false) {
                "now"
            } else {
                "later"
            },
        ])
        .build();
    ring.set_center_widget(Some(&mark));
    root.append(&ring);
    let texts = column(2);
    texts.set_hexpand(true);
    texts.append(&wrapped(title, "strong"));
    if !text.is_empty() {
        texts.append(&wrapped(text, "note"));
    }
    root.append(&texts);
    root
}

fn clear(root: &gtk::Box) {
    while let Some(child) = root.first_child() {
        root.remove(&child);
    }
}

/// "Pictures › From phone › Pixel 9", beginning at the disk or the home folder.
pub fn place_text(path: &Path) -> String {
    let home = glib::home_dir();
    let (start, rest) = match path.strip_prefix(&home) {
        Ok(rest) => (None, rest),
        Err(_) => match disks::mount_of(path).filter(|m| m.point.components().count() > 1) {
            Some(mount) => (Some(display_name(&mount.point)), path.strip_prefix(&mount.point).unwrap_or(path)),
            None => (None, path),
        },
    };
    let names = rest.components().filter_map(|c| if let std::path::Component::Normal(n) = c { Some(n.to_string_lossy().into_owned()) } else { None });
    let all: Vec<String> = start.into_iter().chain(names).collect();
    if all.is_empty() { display_name(path) } else { all.join(" › ") }
}

fn pictures() -> PathBuf {
    glib::user_special_dir(glib::UserDirectory::Pictures).unwrap_or_else(glib::home_dir)
}

fn drop_down(titles: &[String]) -> gtk::DropDown {
    gtk::DropDown::from_strings(&titles.iter().map(String::as_str).collect::<Vec<_>>())
}

/// Midnight of a day written as 2026-07-14.
fn day(text: &str) -> Option<i64> {
    let mut parts = text.trim().split('-').map(|p| p.parse::<i32>().ok());
    let (year, month, day) = (parts.next()??, parts.next()??, parts.next()??);
    Some(glib::DateTime::from_local(year, month, day, 0, 0, 0.0).ok()?.to_unix())
}

impl Window {
    pub fn new(app: &Rc<App>, wanted: Option<&str>) -> Rc<Self> {
        let (window, content) = frame(&app.window, t("Photos from a phone"), WIDTH);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_transient_for(Some(&app.window));
        let kinds = KINDS.map(|k| gtk::ToggleButton::builder().label(t(k.2)).css_classes(["segment"]).build());
        kinds[1].set_group(Some(&kinds[0]));
        kinds[2].set_group(Some(&kinds[0]));
        kinds[0].set_active(true);
        let views = ["Folders", "All files"].map(|v| gtk::ToggleButton::builder().label(t(v)).css_classes(["segment"]).build());
        views[1].set_group(Some(&views[0]));
        views[0].set_active(true);
        let entry = || gtk::Entry::builder().css_classes(["field"]).placeholder_text("2026-07-14").width_chars(11).max_width_chars(11).build();
        let order = |f: Folders| {
            t(match f {
                Folders::YearAndMonth => "Year and month",
                Folders::Month => "Month",
                Folders::Year => "Year",
                Folders::AsOnPhone => "As on the phone",
                Folders::None | Folders::Below => "No folders",
            })
        };
        let this = Rc::new(Window {
            app: app.clone(),
            window: window.clone(),
            volumes: gio::VolumeMonitor::get(),
            pages: gtk::Stack::builder().vhomogeneous(false).hhomogeneous(false).build(),
            buttons: line(8),
            note: wrapped("", "note"),
            from: gtk::DropDown::builder().hexpand(true).build(),
            sources: RefCell::default(),
            own: RefCell::default(),
            source: RefCell::default(),
            views,
            of_view: Default::default(),
            files: Files::new(),
            marked_for: RefCell::default(),
            marked: Cell::default(),
            kinds,
            period: gtk::DropDown::from_strings(&[t("All dates")]),
            periods: RefCell::new(vec![Period::All]),
            between: line(6),
            days: [entry(), entry()],
            groups: gtk::ListBox::builder().selection_mode(gtk::SelectionMode::None).css_classes(["groups"]).build(),
            group_boxes: RefCell::default(),
            group_sums: RefCell::default(),
            reading: label("", "note"),
            target: RefCell::default(),
            target_text: label("", "plain"),
            target_free: label("", "note"),
            folders: drop_down(&FOLDERS.map(|f| if f.0 == Folders::YearAndMonth { format!("{} (2026 › 2026-07)", order(f.0)) } else { order(f.0).to_string() })),
            apart: drop_down(&[t("Photos and videos together").to_string(), t("Photos and videos separately").to_string()]),
            also_here: gtk::CheckButton::builder().visible(false).build(),
            result: column(10),
            is_read: Cell::default(),
            found: RefCell::default(),
            phone: RefCell::default(),
            place: RefCell::default(),
            has_place: Cell::default(),
            plan: RefCell::default(),
            reads: RefCell::default(),
            looks: RefCell::default(),
            counts: Cell::default(),
            is_filling: Cell::default(),
            away: Cell::default(),
            guide: column(12),
            guide_state: RefCell::default(),
            work: column(12),
            task: RefCell::default(),
            ended: column(12),
            is_second: Cell::default(),
        });
        this.build(&content);
        let own = this.clone();
        window.connect_close_request(move |_| {
            // The work goes on without the window
            own.reads.borrow().cancel();
            own.looks.borrow().cancel();
            own.app.phones.window.take();
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(&this);
        glib::timeout_add_local(Duration::from_millis(250), move || match own.upgrade().filter(|w| w.window.is_visible()) {
            Some(this) => {
                this.tick();
                glib::ControlFlow::Continue
            }
            None => glib::ControlFlow::Break,
        });
        this.window.present();
        // What has ended is not shown again: the user wants to choose anew
        let is_meant = |t: &&Arc<Task>| t.outcome().is_none() && wanted.is_none_or(|w| w == t.phone);
        let task = app.phones.tasks.borrow().iter().find(is_meant).cloned();
        match task {
            Some(task) => this.follow(task),
            None => this.list_sources(wanted.map(str::to_string)),
        }
        this
    }

    pub fn show(self: &Rc<Self>, wanted: Option<&str>) {
        if let Some(wanted) = wanted.filter(|_| self.task.borrow().is_none()) {
            self.list_sources(Some(wanted.to_string()));
        }
        self.window.present();
    }

    fn build(self: &Rc<Self>, content: &gtk::Box) {
        let choose = column(12);
        let form = self.clone();
        let from = line(8);
        from.append(&self.from);
        from.append(&button(t("Choose…"), "button", move || form.choose_folder(true)));
        let views = gtk::Box::builder().css_classes(["segments"]).valign(gtk::Align::Center).build();
        self.views.iter().for_each(|v| views.append(v));
        from.append(&views);
        self.from.set_factory(Some(&self.source_rows()));
        let source = titled(t("From where"), &from);
        source.append(&self.reading);
        choose.append(&source);

        let what = line(6);
        let segments = gtk::Box::builder().css_classes(["segments"]).build();
        self.kinds.iter().for_each(|k| segments.append(k));
        what.append(&segments);
        what.append(&self.files.choices);
        self.period.set_hexpand(true);
        self.period.set_halign(gtk::Align::End);
        what.append(&self.period);
        let both = column(6);
        both.append(&self.files.filters);
        both.append(&what);
        choose.append(&titled(t("What to copy"), &both));
        self.between.append(&label(t("From"), "note"));
        self.between.append(&self.days[0]);
        self.between.append(&label(t("To"), "note"));
        self.between.append(&self.days[1]);
        self.between.set_halign(gtk::Align::End);
        self.between.set_visible(false);
        choose.append(&self.between);
        let groups = gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .propagate_natural_height(true)
            .max_content_height(FOLDER_ROWS * ROW_HEIGHT)
            .css_classes(["box"])
            .overflow(gtk::Overflow::Hidden)
            .child(&self.groups)
            .build();
        crate::ui::set_name(&self.groups, t("Photos and videos"));
        choose.append(&groups);
        let table = column(6);
        table.append(&self.files.table.root);
        table.append(&self.files.shown_text);
        choose.append(&table);

        let form = self.clone();
        let to = line(8);
        let place = gtk::Box::builder().spacing(9).hexpand(true).css_classes(["place-field"]).build();
        place.append(&Icon::new("disk", 17));
        self.target_text.set_hexpand(true);
        self.target_text.set_max_width_chars(1);
        self.target_text.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        place.append(&self.target_text);
        place.append(&self.target_free);
        to.append(&place);
        to.append(&button(t("Choose…"), "button", move || form.choose_folder(false)));
        choose.append(&titled(t("Where to"), &to));
        let order = line(8);
        order.set_homogeneous(true);
        order.append(&self.folders);
        order.append(&self.apart);
        let layout = titled(t("Folder layout"), &order);
        choose.append(&layout);
        choose.append(&self.also_here);
        choose.append(&self.result);

        *self.of_view[0].borrow_mut() = vec![segments.upcast(), groups.upcast(), layout.upcast(), self.result.clone().upcast()];
        *self.of_view[1].borrow_mut() = vec![self.files.filters.clone().upcast(), self.files.choices.clone().upcast(), table.upcast()];
        self.of_view[1].borrow().iter().for_each(|w| w.set_visible(false));

        self.pages.add_named(&self.guide, Some("guide"));
        self.pages.add_named(&choose, Some("choose"));
        self.pages.add_named(&self.work, Some("work"));
        self.pages.add_named(&self.ended, Some("ended"));
        // The same height for every page, so that the window does not jump
        let room = (self.app.screen_height() - 190).clamp(300, 700);
        content.append(
            &gtk::ScrolledWindow::builder()
                .hscrollbar_policy(gtk::PolicyType::Never)
                .propagate_natural_height(true)
                .min_content_height(room.min(500))
                .max_content_height(room)
                .child(&self.pages)
                .build(),
        );
        let bottom = line(12);
        self.note.set_hexpand(true);
        bottom.append(&self.note);
        bottom.append(&self.buttons);
        content.append(&bottom);

        let own = Rc::downgrade(self);
        self.from.connect_selected_notify(move |_| {
            if let Some(form) = own.upgrade().filter(|f| !f.is_filling.get()) {
                form.take_source();
            }
        });
        let changed = |act: fn(&Rc<Window>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(form) = own.upgrade().filter(|f| !f.is_filling.get()) {
                    act(&form);
                }
            }
        };
        for kind in &self.kinds {
            let count = changed(|f| f.count());
            kind.connect_toggled(move |k| {
                if k.is_active() {
                    count()
                }
            });
        }
        let count = changed(|f| {
            f.between.set_visible(f.period_now() == Period::Between);
            f.count();
        });
        self.period.connect_selected_notify(move |_| count());
        for entry in &self.days {
            let count = changed(|f| f.count());
            entry.connect_changed(move |_| count());
        }
        let turn = changed(|f| f.change_view());
        self.views[1].connect_toggled(move |_| turn());
        let count = changed(|f| {
            if f.is_table() {
                f.count()
            }
        });
        self.files.on_change(count);
        let count = changed(|f| f.count());
        self.also_here.connect_toggled(move |_| count());
    }

    fn set_buttons(&self, list: Vec<gtk::Button>) {
        // GTK remembers the default button even after it is gone
        self.window.set_default_widget(None::<&gtk::Widget>);
        clear(&self.buttons);
        list.iter().for_each(|b| self.buttons.append(b));
        self.window.set_default_widget(list.last());
    }

    fn turn_to(&self, page: &str) {
        if self.pages.visible_child_name().as_deref() != Some(page) {
            self.pages.set_visible_child_name(page);
        }
    }

    // ── What is connected ──

    /// Something was plugged in or out.
    pub fn look_around(self: &Rc<Self>) {
        self.list_sources(None);
        if self.task.borrow().is_none() && self.source.borrow().is_some() {
            self.read_place();
        }
    }

    fn list_sources(self: &Rc<Self>, wanted: Option<String>) {
        let phones = phones_in(&self.volumes);
        let all = self.volumes.volumes();
        let cards = all.iter().filter(|v| (v.can_eject() || v.drive().is_some_and(|d| d.is_removable())) && address_of(v).is_none());
        let cards: Vec<PathBuf> = cards.filter_map(|v| Some(v.get_mount()?.root().path()?.join("DCIM"))).collect();
        let own = self.clone();
        spawn(async move {
            // An ordinary stick is not offered; every folder can be chosen with the button
            let cards = background(move || cards.into_iter().filter(|c| c.is_dir()).collect::<Vec<_>>()).await;
            let mut found = phones;
            found.extend(cards.iter().map(|c| folder_source(c)));
            found.extend(own.own.borrow().clone());
            let selected = wanted.or(own.source.borrow().as_ref().map(|s| s.address.clone()));
            let at = found.iter().position(|s| Some(&s.address) == selected.as_ref()).unwrap_or(0);
            if *own.sources.borrow() != found {
                own.is_filling.set(true);
                let titles: Vec<String> = found.iter().map(|s| s.title.clone()).collect();
                // The rows ask for them at once
                *own.sources.borrow_mut() = found;
                own.from.set_model(Some(&gtk::StringList::new(&titles.iter().map(String::as_str).collect::<Vec<_>>())));
                own.is_filling.set(false);
            }
            own.from.set_selected(at as u32);
            own.take_source();
        });
    }

    fn take_source(self: &Rc<Self>) {
        let new = self.sources.borrow().get(self.from.selected() as usize).cloned();
        if self.task.borrow().is_some() || new.is_some() && *self.source.borrow() == new && self.away.get().is_none() {
            return;
        }
        let is_same = *self.source.borrow() == new;
        *self.source.borrow_mut() = new.clone();
        self.away.set(None);
        let Some(source) = new else { return self.show_guide() };
        if !is_same || self.target.borrow().as_os_str().is_empty() {
            self.use_kept(&source);
        }
        self.show_choice();
        self.read_phone(source);
        self.read_place();
    }

    /// Beginning with what was chosen for this phone the last time.
    fn use_kept(&self, source: &Source) {
        let kept = kept(&source.address).unwrap_or_default();
        self.is_filling.set(true);
        let kind = KINDS.iter().position(|k| k.1 == kept.kinds).unwrap_or(0);
        self.kinds[kind].set_active(true);
        self.period.set_selected(0);
        self.between.set_visible(false);
        self.also_here.set_active(self.is_second.take());
        *self.target.borrow_mut() = if kept.target.is_empty() { plan::usual_target(&pictures(), t("From phone"), &source.title) } else { kept.target.clone().into() };
        self.show_order(&Order::from_text(&kept.order));
        self.is_filling.set(false);
    }

    fn show_order(&self, order: &Order) {
        self.folders.set_selected(FOLDERS.iter().position(|f| f.0 == order.folders).unwrap_or(0) as u32);
        self.apart.set_selected(u32::from(order.apart.is_some()));
    }

    fn order(&self) -> Order {
        let folders = FOLDERS.get(self.folders.selected() as usize).map_or(Folders::default(), |f| f.0);
        let apart = (self.apart.selected() == 1).then(|| (t("Photos").to_string(), self.place.borrow().films.unwrap_or(t("Videos|folder")).to_string()));
        Order { folders, apart, no_date: t("No date").into(), ..Default::default() }
    }

    fn choose_folder(self: &Rc<Self>, is_source: bool) {
        let dialog = gtk::FileDialog::builder().title(t(if is_source { "From where" } else { "Where to" })).build();
        let form = self.clone();
        spawn(async move {
            if !is_source {
                let target = form.target.borrow().clone();
                let near = background(move || target.ancestors().find(|p| exists(p)).map(Path::to_path_buf)).await;
                dialog.set_initial_folder(near.map(gio::File::for_path).as_ref());
            }
            let Some(folder) = dialog.select_folder_future(Some(&form.window)).await.ok().and_then(|f| f.path()) else { return };
            if is_source {
                let source = folder_source(&folder);
                let address = source.address.clone();
                *form.own.borrow_mut() = Some(source);
                form.list_sources(Some(address));
            } else {
                form.set_target(folder);
            }
        });
    }

    fn set_target(self: &Rc<Self>, folder: PathBuf) {
        *self.target.borrow_mut() = folder;
        self.read_place();
    }

    // ── The way to the cable ──

    fn show_guide(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move {
            let maker = background(usb::phone_on_cable).await;
            if own.task.borrow().is_some() {
                return;
            }
            let away = own.away.get();
            let state = Some((own.source.borrow().is_some(), maker, away));
            if own.source.borrow().is_some() && away.is_none() {
                return;
            }
            own.turn_to("guide");
            if *own.guide_state.borrow() == state {
                return;
            }
            *own.guide_state.borrow_mut() = state;
            own.fill_guide(maker, away);
        });
    }

    fn fill_guide(self: &Rc<Self>, maker: Option<Maker>, away: Option<Away>) {
        clear(&self.guide);
        let is_apple = maker == Some(Maker::Apple) || self.source.borrow().as_ref().is_some_and(|s| s.address.contains("Apple") || s.address.starts_with("afc://"));
        let is_connected = maker.is_some() || matches!(away, Some(Away::Locked | Away::Busy | Away::Frozen));
        let (title, text) = match (away, is_connected) {
            (Some(Away::Busy), _) => (t("Another program is using the phone"), t("Close the window of the file manager or the photo program that shows the phone.")),
            (Some(Away::Locked), _) if is_apple => {
                (t("Unlock the iPhone and tap “Trust”"), t("The question comes once for each computer. If you refused, unplug the cable and plug it in again."))
            }
            (Some(Away::Frozen), _) => (t("The phone stopped answering"), t("Unplug the cable, wait 5 seconds and plug it in again.")),
            (Some(Away::Locked), _) => (t("Unlock the phone and allow access to its files"), ""),
            (_, true) => (t("The phone is charging but not sharing its files"), ""),
            _ => (t("No phone is connected"), t("If it is charging, this cable may not carry data. Try another one.")),
        };
        self.guide.append(&notice("warn", "warning", title, text));
        let steps = column(0);
        steps.set_css_classes(&["box", "steps"]);
        steps.append(&step(Some(is_connected), t("Connect the phone with a cable"), if is_connected { t("The cable carries data.") } else { "" }));
        let (title, text) = if is_apple {
            (t("Unlock the iPhone and tap “Trust”"), t("Then enter the code of the phone."))
        } else {
            (t("Allow file transfer"), t("Unlock the phone, swipe down from the top of the screen, tap the message about USB and choose “File transfer”."))
        };
        steps.append(&step(is_connected.then_some(false), title, text));
        steps.append(&step(None, t("The program finds photos and videos"), t("The window goes on by itself, there is nothing to click.")));
        self.guide.append(&steps);
        if !is_apple {
            let text = t("Unplug the cable and plug it in again, best directly into the computer. Some cables only charge: try another one.");
            self.guide.append(&notice("info", "help", t("Is there no message?"), text));
        }
        self.note.set_text(t("Waiting for the phone…"));
        let (own, other) = (self.clone(), self.clone());
        self.set_buttons(vec![button(t("Choose a folder…"), "button", move || other.choose_folder(true)), button(t("Close"), "button", move || own.window.close())]);
    }

    /// Four times in a second.
    fn tick(self: &Rc<Self>) {
        let task = self.task.borrow().clone();
        if let Some(task) = task {
            return self.show_work(&task);
        }
        self.counts_ticks();
    }

    /// The cable and the lock are asked again every two seconds.
    fn counts_ticks(self: &Rc<Self>) {
        thread_local!(static TICKS: Cell<u32> = const { Cell::new(0) });
        let now = TICKS.with(|t| {
            t.set(t.get().wrapping_add(1));
            t.get()
        });
        if now % 8 == 0 && self.pages.visible_child_name().as_deref() == Some("guide") {
            if self.away.get().is_some() { self.take_source() } else { self.show_guide() }
        }
    }

    // ── All files in a table ──

    /// The names of phones and cards, with their pictures.
    fn source_rows(self: &Rc<Self>) -> gtk::SignalListItemFactory {
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(self);
        factory.connect_bind(move |_, item| {
            let (Some(form), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) else { return };
            let sources = form.sources.borrow();
            let Some(source) = sources.get(item.position() as usize) else { return };
            let row = line(8);
            row.append(&Icon::new(if source.is_phone { "photosFromPhone" } else { "disk" }, 17));
            row.append(&label(&source.title, "plain"));
            item.set_child(Some(&row));
        });
        factory
    }

    fn is_table(&self) -> bool {
        self.views[1].is_active()
    }

    /// The choice stays the same in both views.
    fn change_view(self: &Rc<Self>) {
        let is_table = self.is_table();
        for (n, widgets) in self.of_view.iter().enumerate() {
            widgets.borrow().iter().for_each(|w| w.set_visible((n == 1) == is_table));
        }
        let wish = self.folder_wish();
        if !is_table {
            // What was marked comes back, unless other folders are chosen before
            *self.marked_for.borrow_mut() = wish;
            return self.count();
        }
        self.also_here.set_visible(false);
        if *self.marked_for.borrow() != wish {
            *self.marked_for.borrow_mut() = wish;
            self.marked.set(0);
            self.files.pick(HashSet::new());
        }
        self.show_files();
        self.files.focus();
    }

    /// Reads the table anew, and marks the files that came since the last time and belong to the chosen folders.
    fn show_files(self: &Rc<Self>) {
        if !self.is_table() || !self.is_read.get() {
            return;
        }
        let (phone, place) = (self.phone.borrow().clone(), self.place.borrow().clone());
        // Only then it is known what other disks have
        if let Some(wish) = self.marked_for.borrow().as_ref().filter(|_| self.has_place.get()) {
            let known = self.marked.replace(phone.items.len());
            let is_new = |n: &usize| *n >= known && (wish.also_here || place.copy_of(&phone.items[*n], phone.converts) != plan::Copy::Elsewhere);
            let mut picked = self.files.picked();
            picked.extend(wish.units(&phone).iter().flat_map(|u| &u.items).filter(|n| is_new(n)));
            self.files.pick(picked);
        }
        let own = self.clone();
        spawn(async move { own.files.read(phone, place).await });
    }

    // ── The list ──

    fn read_phone(self: &Rc<Self>, source: Source) {
        let cancel = Cancel::default();
        self.looks.replace(cancel.clone()).cancel();
        self.is_read.set(false);
        self.found.borrow_mut().clear();
        self.marked_for.take();
        self.views[0].set_active(true);
        *self.phone.borrow_mut() = Arc::default();
        self.show_groups();
        let line = self.app.line_to(&source);
        let own = self.clone();
        let (sender, mut parts) = mpsc::unbounded::<Vec<Item>>();
        let (work_line, work_cancel) = (line.clone(), cancel.clone());
        let is_phone = source.is_phone;
        let work = gio::spawn_blocking(move || scan::read(&work_line, is_phone, &work_cancel, &mut |items| drop(sender.unbounded_send(items))));
        spawn(async move {
            let mut shown = std::time::Instant::now();
            while let Ok(items) = parts.recv().await {
                if cancel.is_set() {
                    return;
                }
                own.found.borrow_mut().extend(items);
                own.reading.set_text(&tf("Reading the list: {0} files", &[&grouped(own.found.borrow().len() as i64)]));
                if shown.elapsed() > Duration::from_millis(300) {
                    own.show_groups();
                    shown = std::time::Instant::now();
                }
            }
            let result = work.await;
            if cancel.is_set() {
                return;
            }
            match result {
                Ok(Err(Trouble::Away(away))) => {
                    own.away.set(Some(away));
                    return own.show_guide();
                }
                Ok(Err(Trouble::Silent)) => {
                    own.away.set(Some(Away::Frozen));
                    return own.show_guide();
                }
                Ok(Err(Trouble::File(why))) => own.reading.set_text(&why),
                Ok(Err(_)) | Err(_) => return,
                Ok(Ok(())) => {}
            }
            if !own.take_list(&line, &cancel).await {
                return;
            }
            // Just after it was connected, a phone shows only a part of its files. The list is read again until
            // nothing new comes; meanwhile everything can be chosen.
            let mut pauses = LATER.iter();
            while let Some(pause) = pauses.next() {
                glib::timeout_future(*pause).await;
                let known: HashSet<String> = own.found.borrow().iter().map(|i| i.path.clone()).collect();
                let (work_line, work_cancel) = (line.clone(), cancel.clone());
                let read = background(move || {
                    let mut new = Vec::new();
                    let result = scan::read(&work_line, is_phone, &work_cancel, &mut |items| new.extend(items.into_iter().filter(|i| !known.contains(&i.path))));
                    result.map(|()| new)
                });
                let read = read.await;
                if cancel.is_set() {
                    return;
                }
                let new = match read {
                    Ok(new) => new,
                    // What was shown may be only a part, so the list begins anew when the phone is back
                    Err(Trouble::Away(away)) => {
                        own.away.set(Some(away));
                        return own.show_guide();
                    }
                    Err(_) => return,
                };
                if !new.is_empty() {
                    own.found.borrow_mut().extend(new);
                    pauses = LATER.iter();
                    if !own.take_list(&line, &cancel).await {
                        return;
                    }
                }
            }
            // Only now, because a phone may show nothing at first
            if own.found.borrow().is_empty() {
                own.reading.set_text(t("There are no photos on this phone."));
            }
        });
    }

    /// Shows what was found so far. False when it is not wanted any more.
    async fn take_list(self: &Rc<Self>, line: &Arc<Line>, cancel: &Cancel) -> bool {
        let items = self.found.borrow().clone();
        let converts = line.phone().converts();
        let phone = background(move || Phoned::new(items, converts)).await;
        if cancel.is_set() {
            return false;
        }
        *self.phone.borrow_mut() = Arc::new(phone);
        self.is_read.set(true);
        if !self.found.borrow().is_empty() {
            let (count, size) = self.found.borrow().iter().fold((0, 0), |(n, size), i| (n + 1, size + i.size));
            self.reading.set_text(&format!("{} {} · {}", t("Photos and videos:"), grouped(count), size_text(size as i64)));
        }
        self.show_groups();
        self.show_periods();
        self.count();
        self.show_files();
        true
    }

    fn show_groups(self: &Rc<Self>) {
        let groups = scan::groups(&self.found.borrow());
        let kept = self.source.borrow().as_ref().and_then(|s| kept(&s.address)).map(|k| k.groups).unwrap_or_default();
        let was: std::collections::HashMap<String, bool> = self.group_boxes.borrow().iter().map(|(g, b)| (g.path.clone(), b.is_active())).collect();
        while let Some(row) = self.groups.first_child() {
            self.groups.remove(&row);
        }
        // The name of the storage says something only when there are several
        let storages: HashSet<&str> = groups.iter().filter_map(|g| g.path.split('/').next()).collect();
        let has_storage = self.source.borrow().as_ref().is_some_and(|s| s.is_phone) && groups.iter().all(|g| g.path.contains('/'));
        let hides = has_storage && storages.len() == 1;
        // Names, paths and numbers stand below each other
        let columns = [0, 1].map(|_| gtk::SizeGroup::new(gtk::SizeGroupMode::Horizontal));
        let mut boxes = Vec::with_capacity(groups.len());
        let mut sums = Vec::with_capacity(groups.len());
        for group in groups {
            let shown = if hides { group.path.split_once('/').map_or("", |p| p.1) } else { &group.path };
            let is_on = was.get(&group.path).copied().unwrap_or_else(|| if kept.is_empty() { group.is_usual } else { kept.contains(&group.path) });
            let row = line(9);

            let check = gtk::CheckButton::builder().active(is_on).build();
            let names = line(8);
            names.set_hexpand(true);
            let title = label(&group_title(&group.path), "plain");
            columns[0].add_widget(&title);
            names.append(&title);
            let path = label(shown, "note");
            names.append(&path);
            check.set_child(Some(&names));
            check.set_hexpand(true);
            row.append(&check);
            let sum =
                [label(&tf("files: {0}", &[&grouped(group.count as i64)]), "note"), gtk::Label::builder().label(size_text(group.size as i64)).xalign(1.0).width_chars(9).build()];
            sum[0].set_xalign(1.0);
            columns[1].add_widget(&sum[0]);
            sum.iter().for_each(|l| row.append(l));
            sums.push(sum);
            self.groups.append(&row);
            let own = Rc::downgrade(self);
            check.connect_toggled(move |_| {
                if let Some(form) = own.upgrade() {
                    form.count();
                }
            });
            boxes.push((group, check));
        }
        // Some rows are seen even where the window has little room
        if let Some(list) = self.groups.ancestor(gtk::ScrolledWindow::static_type()).and_downcast::<gtk::ScrolledWindow>() {
            list.set_min_content_height((boxes.len() as i32).min(5) * ROW_HEIGHT);
        }
        *self.group_boxes.borrow_mut() = boxes;
        *self.group_sums.borrow_mut() = sums;
    }

    fn show_periods(&self) {
        let year = |date: i64| glib::DateTime::from_unix_local(date).map_or(0, |d| d.year());
        let mut years: Vec<i32> = self.phone.borrow().units.units.iter().filter_map(|u| u.date).map(year).collect();
        years.sort_unstable_by(|a, b| b.cmp(a));
        years.dedup();
        let mut periods = vec![Period::All, Period::Month, Period::ThisYear, Period::Older];
        periods.extend(years.into_iter().filter(|y| *y > 0).map(Period::Year));
        periods.push(Period::Between);
        let title = |p: &Period| match p {
            Period::All => t("All dates").to_string(),
            Period::Month => t("Last 30 days").into(),
            Period::ThisYear => t("This year").into(),
            Period::Older => t("Older than a year").into(),
            Period::Year(year) => year.to_string(),
            Period::Between => t("From … to …").into(),
        };
        let titles: Vec<String> = periods.iter().map(title).collect();
        let chosen = periods.iter().position(|p| *p == self.period_now()).unwrap_or(0);
        self.is_filling.set(true);
        self.period.set_model(Some(&gtk::StringList::new(&titles.iter().map(String::as_str).collect::<Vec<_>>())));
        self.period.set_selected(chosen as u32);
        *self.periods.borrow_mut() = periods;
        self.is_filling.set(false);
    }

    fn period_now(&self) -> Period {
        self.periods.borrow().get(self.period.selected() as usize).copied().unwrap_or(Period::All)
    }

    /// None when a date is written wrongly.
    fn dates(&self) -> Option<Dates> {
        let all = Dates::default();
        let now = glib::DateTime::now_local().ok()?;
        let first_of = |year: i32| glib::DateTime::from_local(year, 1, 1, 0, 0, 0.0).ok().map(|d| d.to_unix());
        Some(match self.period_now() {
            Period::All => all,
            Period::Month => Dates { from: now.to_unix() - 30 * DAY, ..all },
            Period::ThisYear => Dates { from: first_of(now.year())?, ..all },
            Period::Older => Dates { to: now.add_years(-1).ok()?.to_unix(), ..all },
            Period::Year(year) => Dates { from: first_of(year)?, to: first_of(year + 1)? },
            Period::Between => {
                let read = |entry: &gtk::Entry| {
                    let text = entry.text();
                    let date = day(&text);
                    let is_wrong = date.is_none() && !text.trim().is_empty();
                    if is_wrong {
                        entry.add_css_class("wrong")
                    } else {
                        entry.remove_css_class("wrong")
                    }
                    if is_wrong { None } else { Some(date) }
                };
                let (from, to) = (read(&self.days[0]), read(&self.days[1]));
                Dates { from: from?.unwrap_or(all.from), to: to?.map_or(all.to, |d| d + DAY) }
            }
        })
    }

    // ── The folder for the copies ──

    fn read_place(self: &Rc<Self>) {
        let cancel = Cancel::default();
        self.reads.replace(cancel.clone()).cancel();
        self.has_place.set(false);
        let target = self.target.borrow().clone();
        self.target_text.set_text(&place_text(&target));
        self.target_text.set_tooltip_text(target.to_str());
        self.target_free.set_text("");
        let phone = self.source.borrow().as_ref().map(|s| s.address.clone()).unwrap_or_default();
        let own = self.clone();
        spawn(async move {
            let work = cancel.clone();
            let (place, order) = background(move || {
                let journals = journal::all(&journal::folder());
                let place = Place {
                    volume: RealDisk.volume(&target).unwrap_or_default(),
                    there: There::read(&target, &work),
                    history: History::of(&journals, &phone),
                    room: RealDisk.room(&target),
                    films: Order::films_in(&target),
                    target,
                };
                let order = Order::found_in(&place.target);
                (place, order)
            })
            .await;
            if cancel.is_set() {
                return;
            }
            // A folder that is in use keeps its layout
            if let Some(folders) = order {
                own.is_filling.set(true);
                own.folders.set_selected(FOLDERS.iter().position(|f| f.0 == folders).unwrap_or(0) as u32);
                own.is_filling.set(false);
            }
            if let Some(room) = &place.room {
                own.target_free.set_text(&tf("Free {0}", &[&space_text(room.free as i64, None)]));
            }
            *own.place.borrow_mut() = Arc::new(place);
            own.has_place.set(true);
            own.count();
            own.show_files();
        });
    }

    // ── Counting ──

    fn wish(&self) -> Option<Wish> {
        if self.is_table() { Some(Wish { picked: Some(self.files.picked()), ..Wish::default() }) } else { self.folder_wish() }
    }

    fn folder_wish(&self) -> Option<Wish> {
        let kinds = self.kinds.iter().position(|k| k.is_active()).map_or(Kinds::All, |k| KINDS[k].0);
        let groups = self.group_boxes.borrow().iter().filter(|(_, b)| b.is_active()).map(|(g, _)| g.path.clone()).collect();
        Some(Wish { kinds, dates: self.dates()?, groups, also_here: self.also_here.is_active(), picked: None })
    }

    fn count(self: &Rc<Self>) {
        let number = self.counts.get() + 1;
        self.counts.set(number);
        let Some(wish) = self.wish().filter(|_| self.is_read.get()) else { return self.show_choice() };
        if self.is_table() {
            self.files.set_dates(self.dates().unwrap_or_default());
        } else {
            // The folders show what they have of the chosen kinds and dates
            let phone = self.phone.borrow();
            let found = phone.groups(wish.kinds, wish.dates);
            for ((group, _), [files, size]) in self.group_boxes.borrow().iter().zip(&*self.group_sums.borrow()) {
                let sum = found.get(group.path.as_str()).copied().unwrap_or_default();
                files.set_text(&tf("files: {0}", &[&grouped(sum.files as i64)]));
                size.set_text(&size_text(sum.bytes as i64));
            }
        }
        if !self.has_place.get() {
            return self.show_choice();
        }
        let (phone, place, own) = (self.phone.borrow().clone(), self.place.borrow().clone(), self.clone());
        spawn(async move {
            let asked = wish.clone();
            let (plan, photos) = background(move || {
                let plan = plan::make(&phone, &wish, &place);
                // Only photos may fit where everything does not
                let photos = (plan.short > 0 && wish.kinds == Kinds::All && wish.picked.is_none())
                    .then(|| plan::make(&phone, &Wish { kinds: Kinds::Photos, ..wish }, &place))
                    .filter(|p| p.short == 0 && p.to_copy.files > 0);
                (plan, photos)
            })
            .await;
            if own.counts.get() == number && own.task.borrow().is_none() {
                own.show_plan(&plan, photos.as_ref(), &asked);
                *own.plan.borrow_mut() = plan;
            }
        });
    }

    fn show_choice(self: &Rc<Self>) {
        self.turn_to("choose");

        self.guide_state.take();
        clear(&self.result);
        self.note.set_css_classes(&["note"]);
        self.note.set_text(t("Nothing disappears from the phone without your separate consent."));
        self.show_copy_button(false);
    }

    fn show_copy_button(self: &Rc<Self>, can_copy: bool) {
        let (own, other) = (self.clone(), self.clone());
        let copy = button(t("Copy and verify"), "primary", move || {
            let chosen = own.plan.borrow().chosen.clone();
            own.copy(chosen);
        });
        copy.set_sensitive(can_copy);
        self.set_buttons(vec![button(t("Close"), "button", move || other.window.close()), copy]);
    }

    fn show_plan(self: &Rc<Self>, plan: &Plan, photos: Option<&Plan>, wish: &Wish) {
        self.show_choice();
        let sum = |s: &plan::Sum| tf("files: {0}, {1}", &[&grouped(s.files as i64), &size_text(s.bytes as i64)]);
        if self.is_table() {
            return self.show_table_plan(plan, &sum(&plan.to_copy));
        }
        self.also_here.set_visible(plan.elsewhere.files > 0 || wish.also_here);
        self.also_here.set_label(Some(&tf("Copy also what another disk already has ({0})", &[&sum(&plan.elsewhere)])));
        let room = self.place.borrow().room.clone();
        if let Some(room) = room.filter(|_| plan.short > 0) {
            let text = tf(
                "The chosen files need {0}. There is {1} free, and {2} has to stay free.",
                &[&size_text(plan.to_copy.bytes as i64), &size_text(room.free as i64), &size_text(room.reserve as i64)],
            );
            self.result.append(&notice("bad", "warning", &tf("{0} short", &[&size_text(plan.short as i64)]), &text));
            self.show_ways(plan, photos, room.free);
            self.note.set_text(t("A disk that you connect now appears here by itself."));
            return;
        }
        let mut text = Vec::new();
        if plan.photos.files > 0 && plan.films.files > 0 {
            let part = |name: &str, s: &plan::Sum| format!("{name} {}, {}.", grouped(s.files as i64), size_text(s.bytes as i64));
            text.push(format!("{} {}", part(t("Photos:"), &plan.photos), part(t("Videos:"), &plan.films)));
        }
        if plan.there.files > 0 {
            text.push(tf("Already in this folder: {0}.", &[&sum(&plan.there)]));
        }
        if let Some(left) = plan.left.filter(|_| plan.to_copy.files > 0) {
            text.push(tf("{0} stays free on the disk.", &[&space_text(left, None)]));
        }
        if plan.chosen.is_empty() && plan.elsewhere.files == 0 && plan.too_large.is_empty() {
            text.push(t(if wish.groups.is_empty() { "Choose at least one folder." } else { "The chosen folders have no such files from this time." }).into());
        }
        self.result.append(&notice("info", "copy", &tf("To copy: {0}", &[&sum(&plan.to_copy)]), &text.join(" ")));
        if !plan.too_large.is_empty() {
            let phone = self.phone.borrow();
            let names: Vec<&str> = plan.too_large.iter().take(5).map(|n| phone.items[*n].name()).collect();
            let more = if plan.too_large.len() > 5 { " …" } else { "" };
            self.result.append(&notice("warn", "warning", t("This disk does not take files over 4 GB."), &format!("{}{more}", names.join(", "))));
        }
        self.show_copy_button(!plan.chosen.is_empty());
    }

    /// The same in two lines at the bottom, so that the table keeps its place.
    fn show_table_plan(self: &Rc<Self>, plan: &Plan, sum: &str) {
        let hidden = match self.files.hidden() {
            0 => String::new(),
            n => format!("  {}", tf("(not shown now: {0})", &[&grouped(n as i64)])),
        };
        let (more, is_bad) = match () {
            () if plan.short > 0 => (tf("{0} short", &[&size_text(plan.short as i64)]), true),
            () if !plan.too_large.is_empty() => (t("This disk does not take files over 4 GB.").to_string(), true),
            () => (t("Nothing disappears from the phone without your separate consent.").to_string(), false),
        };
        self.note.set_css_classes(&[if is_bad { "problem" } else { "note" }]);
        let title = tf("To copy: {0}", &[&sum]);
        self.note.set_markup(&format!("<b>{}</b>{}\n{}", glib::markup_escape_text(&title), glib::markup_escape_text(&hidden), glib::markup_escape_text(&more)));
        self.show_copy_button(!plan.chosen.is_empty() && plan.short == 0);
    }

    /// Only what really helps.
    fn show_ways(self: &Rc<Self>, plan: &Plan, photos: Option<&Plan>, free: u64) {
        let list = column(0);
        list.set_css_classes(&["box", "steps"]);
        let add = |title: &str, text: &str, action: gtk::Button| {
            let row = line(12);
            row.set_css_classes(&["step-row"]);
            let texts = column(2);
            texts.set_hexpand(true);
            texts.append(&wrapped(title, "strong"));
            texts.append(&wrapped(text, "note"));
            row.append(&texts);
            row.append(&action);
            list.append(&row);
        };
        let needed = plan.short + free;
        let own_mount = disks::mount_of(&self.target.borrow()).map(|m| m.point);
        let mut others = self.app.sidebar.free_disks();
        others.retain(|(path, _, space)| Some(path) != own_mount.as_ref() && *space > needed);
        others.sort_by_key(|o| std::cmp::Reverse(o.2));
        if let Some((path, name, space)) = others.into_iter().next() {
            let title = self.source.borrow().as_ref().map(|s| s.title.clone()).unwrap_or_default();
            // Only the home folder of the system disk belongs to the user
            let path = if path == Path::new("/") { pictures() } else { path };
            let target = plan::usual_target(&path, t("From phone"), &title);
            let own = self.clone();
            add(
                &tf("Copy to the disk {0}", &[&name]),
                &tf("{0} free, everything fits", &[&size_text(space as i64)]),
                button(t("Use this disk"), "primary", move || own.set_target(target.clone())),
            );
        }
        if let Some((chosen, sum, last)) = plan.part.clone() {
            let until = last.map(|d| date_text(d).chars().take(10).collect::<String>()).unwrap_or_default();
            let text = tf(
                "The oldest files now, until {0} ({1}). You finish the rest on another disk.",
                &[&until, &tf("files: {0}, {1}", &[&grouped(sum.files as i64), &size_text(sum.bytes as i64)])],
            );
            let own = self.clone();
            add(t("Copy some now, the rest later"), &text, button(t("Copy a part"), "button", move || own.copy(chosen.clone())));
        }
        if let Some(photos) = photos {
            let own = self.clone();
            let text = tf("files: {0}, {1}", &[&grouped(photos.to_copy.files as i64), &size_text(photos.to_copy.bytes as i64)]);
            add(t("Copy only the photos"), &text, button(t("Select"), "button", move || own.kinds[1].set_active(true)));
        }
        let own = self.clone();
        add(t("Choose files one by one"), t("In a table with the largest ones at the top"), button(t("Choose files…"), "button", move || own.views[1].set_active(true)));
        if list.first_child().is_some() {
            self.result.append(&titled(t("What you can do"), &list));
        }
    }

    // ── The work ──

    fn copy(self: &Rc<Self>, mut chosen: Vec<usize>) {
        let Some(source) = self.source.borrow().clone().filter(|_| !chosen.is_empty()) else { return };
        let target = self.target.borrow().clone();
        // Not into the phone itself
        if is_phone(&gio::File::for_path(&target).uri()) {
            return dialogs::info(&self.window, t("Where to"), t("Choose a folder on a disk, not on the phone."));
        }
        let phone = self.phone.borrow().clone();
        // What the disk does not take goes along, so that the report names it
        chosen.extend(&self.plan.borrow().too_large);
        let items: Vec<Item> = chosen.iter().map(|n| phone.items[*n].clone()).collect();
        let kinds = self.kinds.iter().position(|k| k.is_active()).map_or("", |k| KINDS[k].1);
        let groups = self.group_boxes.borrow().iter().filter(|(_, b)| b.is_active()).map(|(g, _)| g.path.clone()).collect();
        keep(&source.address, &Kept { kinds: kinds.into(), target: target.to_string_lossy().into_owned(), order: self.order().to_text(), groups });
        let task = self.app.copy_from_phone(&source, target, items, memo(&self.order(), false));
        self.follow(task);
    }

    /// Shows a task instead of the choices.
    pub fn follow(self: &Rc<Self>, task: Arc<Task>) {
        // The phone is needed for the files now
        self.looks.borrow().cancel();
        *self.task.borrow_mut() = Some(task.clone());
        self.turn_to("work");
        clear(&self.work);
        self.show_work(&task);
        let (own, skipping, stopping, pausing) = (self.clone(), task.clone(), task.clone(), task.clone());
        let skip = button(t("Skip verification"), "button", move || skipping.control.skip_check());
        skip.set_widget_name("skip");
        skip.set_visible(false);
        let pause = button("", "button", move || pausing.pause(!pausing.control.is_paused()));
        pause.set_widget_name("pause");
        self.set_buttons(vec![skip, pause, button(t("Stop"), "button", move || stopping.cancel()), button(t("Hide the window"), "button", move || own.window.close())]);
    }

    fn show_work(self: &Rc<Self>, task: &Arc<Task>) {
        if self.pages.visible_child_name().as_deref() != Some("work") {
            return;
        }
        if let Some(outcome) = task.outcome() {
            return self.show_result(task, &outcome);
        }
        let view = task.view();
        clear(&self.work);
        self.work.append(&self.head(task));
        let now = view.progress.now;
        if let Some(text) = away_text(now) {
            self.work.append(&notice("warn", "warning", text, t("Nothing is lost. You can also close the program or turn off the computer and finish tomorrow.")));
        }
        let steps = column(0);
        steps.set_css_classes(&["box", "steps"]);
        let under_way = |title: &str| {
            let row = step(Some(false), title, "");
            if let Some(texts) = row.last_child().and_downcast::<gtk::Box>() {
                texts.append(&gtk::ProgressBar::builder().fraction(view.percent()).margin_top(4).margin_bottom(4).css_classes(["work"]).build());
                texts.append(&wrapped(&view.detail(), "note"));
                if view.progress.file_size > 100 << 20 && now != Now::Checking {
                    let p = &view.progress;
                    texts.append(&wrapped(&format!("{}: {} / {}", p.name, size_text(p.file_done as i64), size_text(p.file_size as i64)), "note"));
                }
                if view.progress.postponed > 0 {
                    texts.append(&wrapped(&tf("Postponed to the end: {0}. The program tries them again.", &[&view.progress.postponed]), "note"));
                }
            }
            row.append(&gtk::Label::builder().label(format!("{:.0}%", view.percent() * 100.0)).valign(gtk::Align::Start).css_classes(["strong"]).build());
            row
        };
        let (is_checking, is_paused) = (view.copied.is_some(), task.control.is_paused());
        if let Some(copied) = &view.copied {
            steps.append(&step(Some(true), t("Copying"), &tf("files: {0}, {1}", &[&grouped(copied.files_done as i64), &size_text(copied.bytes_done as i64)])));
            steps.append(&under_way(t(if is_paused { "Paused" } else { "Verifying the copy" })));
        } else {
            steps.append(&under_way(t(if is_paused { "Paused" } else { "Copying" })));
            steps.append(&step(None, t("Verifying the copy"), t("The program reads the files from the disk again and compares them with the phone.")));
        }
        steps.append(&step(None, t("Result"), t(if DELETES { "Then you decide whether the files stay on the phone." } else { "The files stay on the phone." })));
        self.work.append(&steps);
        self.work.append(&wrapped(
            if is_checking && DELETES {
                t("Without verification you cannot free up space on the phone.")
            } else {
                t("The computer does not fall asleep while files are being copied.")
            },
            "note",
        ));
        self.note.set_text("");
        if let Some(skip) = self.buttons.first_child().filter(|b| b.widget_name() == "skip") {
            skip.set_visible(is_checking);
            // It can be paused in the list of transfers too, so the button tells what it will do
            if let Some(pause) = skip.next_sibling().and_downcast::<gtk::Button>() {
                pause.set_label(t(if is_paused { "Resume" } else { "Pause" }));
            }
        }
    }

    fn head(&self, task: &Task) -> gtk::Box {
        let head = line(9);
        head.append(&Icon::new("photosFromPhone", 19));
        head.append(&label(&task.phone_name, "strong"));
        head.append(&Icon::new("arrow", 15));
        head.append(&Icon::new("disk", 19));
        head.append(&label(task.title.rsplit(" → ").next().unwrap_or_default(), "plain"));
        head
    }

    // ── The result ──

    fn show_result(self: &Rc<Self>, task: &Arc<Task>, outcome: &Arc<Outcome>) {
        clear(&self.ended);
        self.ended.append(&self.head(task));
        let place = place_text(&outcome.journal.head.target);
        let bytes: u64 = outcome.checked.iter().map(|c| c.item.size).sum();
        let failed = outcome.failed().count();
        if let Some(erased) = &outcome.erased {
            let class = if erased.is_whole() { ("good", "check") } else { ("warn", "warning") };
            self.ended.append(&notice(class.0, class.1, &outcome.text(), &erased.text()));
        }
        match &outcome.end {
            End::Done if outcome.erased.is_some() => {}
            End::Done if !outcome.checked.is_empty() => {
                let title = format!("{} ({})", outcome.text(), size_text(bytes as i64));
                self.ended.append(&notice("good", "check", &title, &tf("Each was read again from the disk and is identical to what the phone sent: {0}", &[&place])));
            }
            End::Done if failed == outcome.journal.files.len() => {}
            End::Done => self.ended.append(&notice("info", "check", &outcome.text(), &place)),
            End::Cancelled => self.ended.append(&notice("info", "pause", &outcome.text(), t("“Finish” in the sidebar goes on where it stopped."))),
            End::Full | End::Disk(_) | End::BadDisk => self.ended.append(&notice("bad", "warning", &outcome.text(), &place)),
        }
        if failed > 0 {
            let row = notice("warn", "warning", &tf("Not copied: {0}", &[&grouped(failed as i64)]), t("These files have no copy. The list says which ones and why."));
            let (own, result) = (self.clone(), outcome.clone());
            row.append(&button(t("Show the list"), "link", move || report::show(&own.window, &result, true)));
            self.ended.append(&row);
        }
        let guessed = outcome.journal.files.iter().filter(|f| f.length.is_none() && f.state.place().is_some()).count();
        if guessed > 0 && !outcome.checked.is_empty() && outcome.erased.is_none() {
            let text = tf("Already in the folder by name and size, but not verified: {0}", &[&grouped(guessed as i64)]);
            self.ended.append(&notice("info", "copy", &text, t("They stay on the phone.")));
        }
        let deletes = self.ask_what_next(task, outcome);
        self.turn_to("ended");
        self.note.set_text(outcome.erased.as_ref().and_then(|_| erase::safely_out(outcome)).unwrap_or(""));
        let mut buttons = Vec::new();
        if failed > 0 || !matches!(outcome.end, End::Done | End::BadDisk) {
            let (own, result) = (self.clone(), outcome.clone());
            let title = if matches!(outcome.end, End::Done) { t("Retry failed") } else { t("Finish") };
            buttons.push(button(title, "button", move || own.go_on(&result)));
        }
        let (own, result) = (self.clone(), outcome.clone());
        if !outcome.journal.files.is_empty() {
            buttons.push(button(t("Show the report"), "button", move || report::show(&own.window, &result, false)));
        }
        if outcome.erased.as_ref().is_some_and(|e| !matches!(e.end, margib_core::phone::erase::End::Done)) {
            let (own, result) = (self.clone(), outcome.clone());
            buttons.push(button(t("Verify the copies again"), "button", move || own.go_on(&result)));
        }
        let (own, result, chosen) = (self.clone(), outcome.clone(), deletes.clone());
        let done = button(t("Done"), "primary", move || if chosen.as_ref().is_some_and(|c| c.is_active()) { own.free(&result) } else { own.window.close() });
        if let Some(deletes) = deletes {
            let done = done.clone();
            deletes.connect_toggled(move |d| done.set_label(t(if d.is_active() { "Continue…" } else { "Done" })));
        }
        buttons.push(done);
        self.set_buttons(buttons);
    }

    /// Everything stays, unless the user chooses the other line. The choice is new every time.
    fn ask_what_next(self: &Rc<Self>, task: &Task, outcome: &Arc<Outcome>) -> Option<gtk::CheckButton> {
        let head = &outcome.journal.head;
        if outcome.erased.is_some() || outcome.checked.is_empty() || !matches!(outcome.end, End::Done) || !is_phone(&head.phone) {
            return None;
        }
        if !task.line.phone().may_delete() {
            self.ended.append(&notice("info", "photosFromPhone", t("The files stay on the phone."), if DELETES { Refusal::Route.text() } else { "" }));
            self.offer_second_copy(outcome, t("Disks fail too. A second copy on another disk protects your photos."));
            return None;
        }
        let bytes: u64 = outcome.checked.iter().map(|c| c.item.size).sum();
        let list = column(0);
        list.set_css_classes(&["box", "steps"]);
        let choice = |title: &str, text: &str| {
            let texts = column(2);
            texts.append(&wrapped(title, "strong"));
            texts.append(&wrapped(text, "note"));
            texts.set_margin_start(8);
            let choice = gtk::CheckButton::builder().css_classes(["step-row"]).build();
            choice.set_child(Some(&texts));
            list.append(&choice);
            choice
        };
        let keeps = choice(t("Keep on the phone"), t("Nothing changes. You can come back to this choice at any time."));
        let deletes =
            choice(t("Delete files with a verified copy from the phone"), &tf("Frees {0}. The program asks once more before it deletes anything.", &[&size_text(bytes as i64)]));
        deletes.set_group(Some(&keeps));
        keeps.set_active(true);
        self.ended.append(&titled(t("What to do with the files on the phone"), &list));

        self.offer_second_copy(outcome, t("Before you clear the phone, make a second one on another disk. Disks break too."));
        Some(deletes)
    }

    /// Unless another disk has them already.
    fn offer_second_copy(self: &Rc<Self>, outcome: &Arc<Outcome>, why: &str) {
        let second = notice("info", "disk", t("You have one copy now."), why);
        let (own, phone) = (self.clone(), outcome.journal.head.phone.clone());
        second.append(&button(t("Make a second copy…"), "button", move || own.copy_again(&phone)));
        second.set_visible(false);
        self.ended.append(&second);
        let result = outcome.clone();
        spawn(async move { second.set_visible(!background(move || erase::has_second_copy(&result)).await) });
    }

    /// The same files to another disk.
    fn copy_again(self: &Rc<Self>, phone: &str) {
        self.task.take();
        self.source.take();
        self.is_second.set(true);
        self.list_sources(Some(phone.to_string()));
        self.choose_folder(false);
    }

    fn free(self: &Rc<Self>, outcome: &Arc<Outcome>) {
        let (own, outcome, count) = (self.clone(), outcome.clone(), Arc::new(erase::Count::default()));
        self.buttons.set_sensitive(false);
        spawn(async move {
            let (bar, shown) = (gtk::ProgressBar::builder().css_classes(["work"]).visible(false).build(), count.clone());
            own.ended.append(&bar);
            let weak = bar.downgrade();
            glib::timeout_add_local(Duration::from_millis(100), move || {
                let Some(bar) = weak.upgrade().filter(|b| b.parent().is_some()) else { return glib::ControlFlow::Break };
                let (done, all) = (shown.done.load(Relaxed), shown.all.load(Relaxed));
                bar.set_visible(all > 0);
                bar.set_fraction(done as f64 / all.max(1) as f64);
                glib::ControlFlow::Continue
            });
            let result = own.app.free_phone(&own.window, &outcome, count).await;
            own.ended.remove(&bar);
            own.buttons.set_sensitive(true);
            let task = own.task.borrow().clone();
            if let (Some(result), Some(task)) = (result, task) {
                own.show_result(&task, &result);
            }
        });
    }

    fn go_on(self: &Rc<Self>, outcome: &Outcome) {
        let unfinished = super::Unfinished { journal: outcome.journal.path.clone(), is_stopped: false, head: outcome.journal.head.clone() };
        let task = self.app.finish_task(&unfinished);
        self.follow(task);
    }
}

fn folder_source(folder: &Path) -> Source {
    // Every card has a folder "DCIM", the disk above it has a name of its own
    let named = folder.parent().filter(|_| folder.ends_with("DCIM")).unwrap_or(folder);
    Source { title: display_name(named), address: gio::File::for_path(folder).uri().into(), is_phone: false }
}
