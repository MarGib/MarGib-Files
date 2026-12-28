//! The window that copies photos from a phone, a camera or a memory card.

use super::dialogs::{self, frame};
use super::queue::stay_awake;
use super::servers::titled;
use super::style::{background, spawn};
use super::{App, label};
use futures_channel::mpsc;
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::photos::{Import, Progress, Report, Source};
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

/// The most names that are listed after an import
const SHOWN: usize = 200;

/// A phone, a disk or a folder in the list of sources.
#[derive(Clone, PartialEq)]
struct Choice {
    title: String,
    address: String,
    is_phone: bool,
}

/// The address of a phone or a camera, as the system offers it.
pub fn phone_address(volume: &gio::Volume) -> Option<String> {
    let address = volume.activation_root()?.uri().to_string();
    is_phone(&address).then_some(address)
}

pub fn is_phone(address: &str) -> bool {
    // An iPhone offers also the documents of its programs, at another port
    ["gphoto2://", "mtp://", "afc://"].iter().any(|s| address.starts_with(s)) && !address.trim_end_matches('/').ends_with(":3")
}

fn choice_of(folder: &Path) -> Choice {
    Choice { title: folder.display().to_string(), address: gio::File::for_path(folder).uri().into(), is_phone: false }
}

/// Phones, and folders where memory cards of cameras have their photos. Whether a disk has such a folder is not known yet.
fn find_sources(volumes: &gio::VolumeMonitor) -> (Vec<Choice>, Vec<PathBuf>) {
    let all = volumes.volumes();
    let mut found: Vec<Choice> = all.iter().filter_map(|v| Some(Choice { title: v.name().into(), address: phone_address(v)?, is_phone: true })).collect();
    // The system finds an iPhone in two ways, and as a camera it gives converted photos
    if found.iter().any(|c| c.address.starts_with("afc://")) {
        found.retain(|c| !(c.address.starts_with("gphoto2://") && c.address.contains("Apple")));
    }
    let cards = all.iter().filter(|v| (v.can_eject() || v.drive().is_some_and(|d| d.is_removable())) && phone_address(v).is_none());
    (found, cards.filter_map(|v| Some(v.get_mount()?.root().path()?.join("DCIM"))).collect())
}

struct Form {
    app: Rc<App>,
    window: gtk::Window,
    volumes: gio::VolumeMonitor,
    from: gtk::DropDown,
    choose_from: gtk::Button,
    to: gtk::Entry,
    monthly: gtk::CheckButton,
    bar: gtk::ProgressBar,
    status: gtk::Label,
    start: gtk::Button,
    stop: gtk::Button,
    found: RefCell<Vec<Choice>>,
    /// A folder chosen by the user
    own: RefCell<Option<Choice>>,
    running: RefCell<Option<(gio::Cancellable, Choice, Arc<AtomicBool>)>>,
    has_result: Cell<bool>,
}

impl App {
    /// `phone` is the address of the one that was clicked, if any.
    pub fn import_photos(self: &Rc<Self>, phone: Option<&str>) {
        let (window, content) = frame(&self.window, t("Photos from a phone"), 660);
        window.set_modal(true);
        let button = |title: &str, class: &str| gtk::Button::builder().label(title).css_classes([class]).build();
        let folder = self.panel(self.active()).path();
        let status = label("", "note");
        status.set_wrap(true);
        status.set_ellipsize(gtk::pango::EllipsizeMode::None);
        status.set_width_request(600);
        status.set_height_request(40);
        status.set_valign(gtk::Align::Start);
        status.set_yalign(0.0);
        let form = Rc::new(Form {
            app: self.clone(),
            window: window.clone(),
            volumes: gio::VolumeMonitor::get(),
            from: gtk::DropDown::builder().hexpand(true).build(),
            choose_from: button(t("Choose…"), "button"),
            to: gtk::Entry::builder().text(folder.to_string_lossy()).css_classes(["field"]).hexpand(true).build(),
            monthly: gtk::CheckButton::builder().label(t("A folder for every month")).active(true).build(),
            bar: gtk::ProgressBar::builder().css_classes(["import"]).margin_top(8).opacity(0.0).build(),
            status,
            start: button(t("Copy"), "primary"),
            stop: button(t("Close"), "button"),
            found: RefCell::default(),
            own: RefCell::default(),
            running: RefCell::default(),
            has_result: Cell::default(),
        });
        let hint =
            dialogs::text(t("Photos that are already in the folder are skipped. If the cable comes loose or the phone locks itself, copying waits and goes on where it stopped."));
        hint.set_css_classes(&["note"]);
        content.append(&hint);
        let line = |field: &gtk::Widget, button: &gtk::Button| {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            line.append(field);
            line.append(button);
            line
        };
        let choose_to = button(t("Choose…"), "button");
        content.append(&titled(t("From where"), &line(form.from.upcast_ref(), &form.choose_from)));
        content.append(&titled(t("Where to"), &line(form.to.upcast_ref(), &choose_to)));
        content.append(&form.monthly);
        content.append(&form.bar);
        content.append(&form.status);
        let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).build();
        line.append(&form.stop);
        line.append(&form.start);
        content.append(&line);
        window.set_default_widget(Some(&form.start));

        let on = |button: &gtk::Button, act: fn(&Rc<Form>)| {
            let own = Rc::downgrade(&form);
            button.connect_clicked(move |_| {
                if let Some(form) = own.upgrade() {
                    act(&form);
                }
            });
        };
        on(&form.start, |f| f.copy());
        on(&form.stop, |f| if f.running.borrow().is_some() { f.cancel() } else { f.window.close() });
        on(&form.choose_from, |f| f.choose_folder(true));
        on(&choose_to, |f| f.choose_folder(false));
        let own = form.clone();
        window.connect_close_request(move |_| {
            own.cancel();
            glib::Propagation::Proceed
        });
        form.look(phone);
        let own = Rc::downgrade(&form);
        glib::timeout_add_seconds_local(2, move || match own.upgrade().filter(|f| f.window.is_visible()) {
            Some(form) => {
                form.look(None);
                glib::ControlFlow::Continue
            }
            None => glib::ControlFlow::Break,
        });
        window.present();
        form.from.grab_focus();
    }
}

impl Form {
    fn say(&self, text: &str, class: &str) {
        self.status.set_text(text);
        self.status.set_css_classes(&[class]);
    }

    // ── What is connected ──

    fn look(self: &Rc<Self>, wanted: Option<&str>) {
        let (mut found, cards) = find_sources(&self.volumes);
        let (own, wanted) = (self.clone(), wanted.map(str::to_string));
        spawn(async move {
            // An ordinary stick is not offered; every folder can be chosen with the button
            let cards = background(move || cards.into_iter().filter(|c| c.is_dir()).collect::<Vec<_>>()).await;
            found.extend(cards.iter().map(|c| choice_of(c)));
            own.show_sources(found, wanted);
        });
    }

    fn show_sources(&self, mut found: Vec<Choice>, wanted: Option<String>) {
        if let Some((_, choice, is_connected)) = &*self.running.borrow() {
            return is_connected.store(found.iter().any(|c| c.address == choice.address), Ordering::Relaxed);
        }
        found.extend(self.own.borrow().clone());
        if *self.found.borrow() != found || self.from.model().is_none() {
            let selected = wanted.or(self.chosen().map(|c| c.address));
            let at = found.iter().position(|c| Some(&c.address) == selected.as_ref()).unwrap_or(0);
            let titles: Vec<&str> = if found.is_empty() { vec!["—"] } else { found.iter().map(|c| c.title.as_str()).collect() };
            self.from.set_model(Some(&gtk::StringList::new(&titles)));
            self.from.set_sensitive(!found.is_empty());
            *self.found.borrow_mut() = found;
            self.from.set_selected(at as u32);
        }
        // The result of the last import stays
        if !self.has_result.get() {
            let is_empty = self.found.borrow().is_empty();
            let how = t("Connect the phone with a cable. iPhone: unlock it and tap “Trust”. Android: choose “Transfer photos (PTP)” in the USB message.");
            self.say(if is_empty { how } else { "" }, "note");
        }
    }

    fn chosen(&self) -> Option<Choice> {
        self.found.borrow().get(self.from.selected() as usize).cloned()
    }

    fn choose_folder(self: &Rc<Self>, is_source: bool) {
        let dialog = gtk::FileDialog::builder().title(t(if is_source { "From where" } else { "Where to" })).build();
        if !is_source {
            dialog.set_initial_folder(Some(&gio::File::for_path(self.to.text())));
        }
        let form = self.clone();
        spawn(async move {
            let Some(folder) = dialog.select_folder_future(Some(&form.window)).await.ok().and_then(|f| f.path()) else { return };
            if is_source {
                let choice = choice_of(&folder);
                let address = choice.address.clone();
                *form.own.borrow_mut() = Some(choice);
                form.has_result.set(false);
                form.look(Some(&address));
            } else {
                form.to.set_text(&folder.to_string_lossy());
            }
        });
    }

    // ── Copying ──

    fn cancel(&self) {
        if let Some((cancel, ..)) = &*self.running.borrow() {
            cancel.cancel();
        }
    }

    fn set_running(&self, on: bool) {
        for widget in [self.start.upcast_ref::<gtk::Widget>(), self.from.upcast_ref(), self.choose_from.upcast_ref()] {
            widget.set_sensitive(!on);
        }
        self.stop.set_label(t(if on { "Cancel" } else { "Close" }));
    }

    fn copy(self: &Rc<Self>) {
        let Some(choice) = self.chosen() else { return };
        let typed = self.to.text().trim().to_string();
        if !typed.starts_with('/') {
            self.to.grab_focus();
            return;
        }
        let form = self.clone();
        spawn(async move { form.run(choice, typed.into()).await });
    }

    async fn run(self: Rc<Self>, choice: Choice, target: PathBuf) {
        let cancel = gio::Cancellable::new();
        let source = Source { address: choice.address.clone(), is_phone: choice.is_phone, is_connected: Arc::new(AtomicBool::new(true)) };
        *self.running.borrow_mut() = Some((cancel.clone(), choice, source.is_connected.clone()));
        self.set_running(true);
        self.has_result.set(true);
        self.bar.set_opacity(1.0);
        let awake = stay_awake();
        let (sender, mut progress) = mpsc::unbounded::<Progress>();
        let by_month = self.monthly.is_active();
        let work = gio::spawn_blocking({
            let target = target.clone();
            move || Import::new(&source, &target, by_month, &|p| drop(sender.unbounded_send(p)), &cancel).run()
        });
        while let Ok(p) = progress.recv().await {
            self.bar.set_fraction(p.percent / 100.0);
            self.say(&p.text, if p.is_waiting { "problem" } else { "note" });
        }
        let result = work.await;
        if let Some((application, cookie)) = awake {
            application.uninhibit(cookie);
        }
        *self.running.borrow_mut() = None;
        self.set_running(false);
        match result {
            Ok(Ok(report)) => self.show_result(&report),
            Ok(Err(e)) => self.say(&e.to_string(), "problem"),
            Err(_) => {}
        }
        self.app.refresh_both(self.app.active(), Default::default()).await;
    }

    fn show_result(&self, report: &Report) {
        let mut text = if report.is_cancelled { format!("{}. ", t("Cancelled")) } else { String::new() };
        if !report.is_cancelled && report.copied + report.skipped + report.missed.len() == 0 {
            return self.say(t("There are no photos on this phone."), "note");
        }
        text += &format!("{}, {}", tf("Copied: {0}", &[&report.copied]), tf("already there: {0}", &[&report.skipped]));
        if !report.missed.is_empty() {
            text += &format!(", {}", tf("Not copied: {0}", &[&report.missed.len()]));
        }
        if !report.is_cancelled {
            self.bar.set_fraction(1.0);
        }
        self.say(&text, if report.missed.is_empty() { "done" } else { "problem" });
        if report.missed.is_empty() || !self.window.is_visible() {
            return;
        }
        let mut list: Vec<String> = report.missed.iter().take(SHOWN).map(|(name, why)| format!("{name}: {why}")).collect();
        if self.chosen().is_some_and(|c| c.address.starts_with("gphoto2://")) {
            list.push(format!("\n{}", t("iPhone: in Settings › Apps › Photos › Transfer to Mac or PC choose “Keep Originals”, then copy again.")));
        }
        dialogs::info(&self.window, t("Everything else has arrived. These files have not:"), &list.join("\n"));
    }
}
