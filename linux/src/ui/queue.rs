//! The list of copies and moves under way, below the panels.

use super::icons::Icon;
use super::{icon_button, label, set_tip};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::text::t;
use margib_core::transfer::{State, Work};
use std::cell::{Cell, RefCell};
use std::path::Path;
use std::rc::Rc;
use std::sync::Arc;
use std::time::Duration;

struct Row {
    job: Arc<dyn Work>,
    root: gtk::Box,
    sign: Icon,
    percent: gtk::Label,
    speed: gtk::Label,
    detail: gtk::Label,
    bar: gtk::ProgressBar,
    buttons: gtk::Box,
    pause: Icon,
    pause_button: gtk::Button,
    again: gtk::Button,
}

pub struct Queue {
    pub root: gtk::Box,
    list: gtk::Box,
    title: gtk::Label,
    clear: gtk::Button,
    hide: gtk::Button,
    rows: Rc<RefCell<Vec<Row>>>,
    ticking: Rc<Cell<bool>>,
}

impl Default for Queue {
    fn default() -> Self {
        let root = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "queue"]).visible(false).build();
        let head = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        let title = label("", "queuetitle");
        title.set_hexpand(true);
        let clear = gtk::Button::builder().css_classes(["chip"]).focusable(false).build();
        let hide = icon_button("close", 14, "small");
        head.append(&title);
        head.append(&clear);
        head.append(&hide);
        root.append(&head);
        let list = gtk::Box::new(gtk::Orientation::Vertical, 4);
        root.append(&gtk::ScrolledWindow::builder().hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(170).child(&list).build());
        let queue = Queue { root, list, title, clear, hide, rows: Default::default(), ticking: Default::default() };
        let (rows, root) = (queue.rows.clone(), queue.root.clone());
        queue.clear.connect_clicked(move |_| remove(&rows, &root, |row| row.job.state().finished));
        let root = queue.root.clone();
        queue.hide.connect_clicked(move |_| root.set_visible(false));
        queue
    }
}

fn remove(rows: &RefCell<Vec<Row>>, root: &gtk::Box, which: impl Fn(&Row) -> bool) {
    rows.borrow_mut().retain(|row| {
        let gone = which(row);
        if gone && let Some(list) = row.root.parent().and_downcast::<gtk::Box>() {
            list.remove(&row.root);
        }
        !gone
    });
    if rows.borrow().is_empty() {
        root.set_visible(false);
    }
}

impl Row {
    fn new(job: Arc<dyn Work>) -> Self {
        let root = gtk::Box::builder().spacing(12).css_classes(["job"]).build();
        let sign = Icon::new("arrow", 18);
        root.append(&sign);
        let middle = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).hexpand(true).build();
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
        let title = label(job.title(), "jobtitle");
        title.set_hexpand(true);
        let (speed, percent, detail) = (label("", "small"), label("", "percent"), label("", "small"));
        line.append(&title);
        line.append(&speed);
        line.append(&percent);
        middle.append(&line);
        let bar = gtk::ProgressBar::new();
        middle.append(&bar);
        middle.append(&detail);
        root.append(&middle);
        let buttons = gtk::Box::builder().valign(gtk::Align::Center).build();
        let pause_button = icon_button("pause", 16, "small");
        let cancel = icon_button("close", 16, "small");
        set_tip(&pause_button, t("Pause / resume"));
        set_tip(&cancel, t("Cancel transfer"));
        let again = gtk::Button::builder().label(t("Try again")).css_classes(["chip"]).focusable(false).valign(gtk::Align::Center).visible(false).build();
        let own = job.clone();
        again.connect_clicked(move |_| own.pause(false));
        buttons.append(&again);
        buttons.append(&pause_button);
        buttons.append(&cancel);
        root.append(&buttons);
        let pause = pause_button.child().and_downcast::<Icon>().expect("A button with a symbol");
        let own = job.clone();
        pause_button.connect_clicked(move |_| own.pause(!own.state().paused));
        let own = job.clone();
        cancel.connect_clicked(move |_| own.cancel());
        Row { job, root, sign, percent, speed, detail, bar, buttons, pause, pause_button, again }
    }

    fn update(&self) {
        let State { part, speed, detail, paused, is_cut_off, finished, failed } = self.job.state();
        self.bar.set_fraction(part);
        self.percent.set_text(&format!("{:.0}%", part * 100.0));
        self.speed.set_text(if paused { t("Paused") } else { &speed });
        self.detail.set_text(&detail);
        self.buttons.set_visible(!finished);
        self.again.set_visible(is_cut_off);
        self.pause_button.set_visible(!is_cut_off);
        self.pause.set_symbol(if paused { "play" } else { "pause" });
        let (symbol, class) = match (finished, failed, paused) {
            (true, true, _) => ("warning", "failed"),
            (true, false, _) => ("check", "done"),
            (_, _, true) => ("pause", "paused"),
            _ => ("arrow", "working"),
        };
        self.sign.set_symbol(symbol);
        self.root.set_css_classes(&["job", class]);
    }
}

/// The computer does not fall asleep in the middle of a copy.
pub fn stay_awake() -> Option<(gtk::Application, u32)> {
    let application = gio::Application::default().and_downcast::<gtk::Application>()?;
    let cookie = application.inhibit(application.active_window().as_ref(), gtk::ApplicationInhibitFlags::SUSPEND, Some(t("Transfers")));
    (cookie != 0).then_some((application, cookie))
}

/// The bar on the icon in the dock of Ubuntu; other desktops do not listen.
fn show_on_dock(part: Option<f64>) {
    let Some(bus) = gio::Application::default().and_then(|a| a.dbus_connection()) else { return };
    let state = glib::VariantDict::new(None);
    state.insert("progress", part.unwrap_or(0.0));
    state.insert("progress-visible", part.is_some());
    let message = (format!("application://{}.desktop", crate::APP_ID), state).to_variant();
    let _ = bus.emit_signal(None, "/io/github/margib/MarGibFiles", "com.canonical.Unity.LauncherEntry", "Update", Some(&message));
}

impl Queue {
    pub fn apply_language(&self) {
        self.title.set_text(t("Transfers"));
        self.clear.set_label(t("Clear finished"));
        set_tip(&self.hide, t("Hide the queue"));
    }

    pub fn is_working(&self) -> bool {
        self.rows.borrow().iter().any(|r| !r.job.state().finished)
    }

    /// Whether this file is being copied or moved now.
    pub fn uses(&self, path: &Path) -> bool {
        self.rows.borrow().iter().any(|r| r.job.uses(path))
    }

    /// Whether something would be lost when the program ends now.
    pub fn is_lost_at_end(&self) -> bool {
        self.rows.borrow().iter().any(|r| !r.job.state().finished && !r.job.is_resumed_later())
    }

    pub fn cancel_all(&self) {
        self.rows.borrow().iter().filter(|r| !r.job.is_resumed_later()).for_each(|r| r.job.cancel());
    }

    /// Shows a job. A short one is over before the queue would appear.
    pub fn add(&self, job: Arc<dyn Work>) {
        let row = Row::new(job.clone());
        row.update();
        self.list.prepend(&row.root);
        self.rows.borrow_mut().push(row);
        let root = self.root.clone();
        glib::timeout_add_local_once(Duration::from_millis(350), move || {
            if !job.state().finished {
                root.set_visible(true);
            }
        });
        if self.ticking.replace(true) {
            return;
        }
        let (rows, ticking, awake) = (self.rows.clone(), self.ticking.clone(), stay_awake());
        let mut ticks = 0;
        glib::timeout_add_local(Duration::from_millis(100), move || {
            rows.borrow().iter().for_each(Row::update);
            let parts: Vec<_> = rows.borrow().iter().map(|r| r.job.state()).filter(|s| !s.finished).map(|s| s.part).collect();
            if !parts.is_empty() {
                ticks += 1;
                if ticks % 5 == 0 {
                    show_on_dock(Some(parts.iter().sum::<f64>() / parts.len() as f64));
                }
                return glib::ControlFlow::Continue;
            }
            show_on_dock(None);
            if let Some((application, cookie)) = &awake {
                application.uninhibit(*cookie);
            }
            ticking.set(false);
            glib::ControlFlow::Break
        });
    }

    /// Finished jobs leave by themselves; those with problems stay longer.
    pub fn remove_later(&self, job: Arc<dyn Work>, problems: bool) {
        let (rows, root) = (self.rows.clone(), self.root.clone());
        glib::timeout_add_local_once(Duration::from_secs(if problems { 60 } else { 15 }), move || remove(&rows, &root, |row| Arc::ptr_eq(&row.job, &job)));
    }
}
