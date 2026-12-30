//! Copies to clouds: when they are made, how they stand in the sidebar, and what one of them has to say.

use super::backupwindow::BackupWindow;
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{background, spawn};
use super::tools::button;
use super::website::clock;
use super::{App, dialogs, label};
use futures_channel::oneshot;
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::backup::copy::{Run, Task, open_records, tasks};
use margib_core::backup::eyes::Eyes;
use margib_core::backup::look::{Look, Wait, look};
use margib_core::backup::plan::{Backup, When, fits_password};
use margib_core::backup::sending::{self, Sending};
use margib_core::backup::time::{Diary, is_battery_low, is_due};
use margib_core::crypt::Key;
use margib_core::log::{self, Area};
use margib_core::names::{grouped, now, readable};
use margib_core::text::{t, tf};
use margib_core::transfer::Work;
use margib_core::www::record::Record;
use margib_core::{Cancel, Error};
use std::cell::{Cell, OnceCell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// How often the program thinks about whether a copy is due
const THINK: u32 = 30;
/// When the programs of the clouds are asked whether they have sent everything; the last pause repeats
const ASK: [u64; 4] = [5, 15, 60, 300];
/// At the end of the program the file that is being copied gets so long
const LAST_FILE: Duration = Duration::from_secs(3);

/// A backup that the program works with.
pub struct Safe {
    pub plan: RefCell<Backup>,
    pub look: RefCell<Option<Rc<Look>>>,
    /// Whoever works with the records of this backup holds it
    busy: Arc<Mutex<()>>,
    looks: RefCell<Option<Cancel>>,
    pub run: RefCell<Option<Arc<Run>>>,
    /// The files need the key, and earlier ones from another computer only the password
    key: RefCell<Option<(Arc<Key>, String)>>,
    /// Nobody is asked for the password twice by itself
    has_asked: Cell<bool>,
    pub sending: RefCell<Vec<Sending>>,
    /// Grows whenever earlier answers of the clouds are over
    asks: Cell<u32>,
    eyes: RefCell<Option<Eyes>>,
    /// What the row in the sidebar shows
    sign: RefCell<Option<(gtk::Label, gtk::Button)>>,
    pub problem: RefCell<Option<String>>,
}

#[derive(Default)]
pub struct Safes {
    open: RefCell<Vec<Rc<Safe>>>,
    diary: OnceCell<RefCell<Diary>>,
    start: Cell<i64>,
    is_thinking: Cell<bool>,
    pub windows: RefCell<Vec<Rc<BackupWindow>>>,
}

/// Runs something that nobody waits for in front of the screen, behind all other work of the computer.
async fn aside<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let (sender, receiver) = oneshot::channel();
    let run = move || {
        // Only this thread
        let _ = rustix::process::nice(19);
        let _ = sender.send(work());
    };
    std::thread::Builder::new().name("backup".into()).spawn(run).ok()?;
    receiver.await.ok()
}

impl Safe {
    fn new(plan: Backup) -> Rc<Safe> {
        let safe = Safe {
            plan: RefCell::new(plan),
            look: Default::default(),
            busy: Default::default(),
            looks: Default::default(),
            run: Default::default(),
            key: Default::default(),
            has_asked: Default::default(),
            sending: Default::default(),
            asks: Default::default(),
            eyes: Default::default(),
            sign: Default::default(),
            problem: Default::default(),
        };
        safe.watch();
        Rc::new(safe)
    }

    pub fn id(&self) -> String {
        self.plan.borrow().id.clone()
    }

    fn watch(&self) {
        let plan = self.plan.borrow();
        let wants = plan.when == When::AfterChanges && plan.is_approved && !plan.is_paused;
        self.eyes.replace(if wants { Eyes::open(plan.sources.iter().map(|s| s.path.clone()).collect(), plan.skip.clone()) } else { None });
    }

    pub fn is_looking(&self) -> bool {
        self.looks.borrow().is_some()
    }

    pub fn is_running(&self) -> bool {
        self.run.borrow().is_some()
    }

    pub fn stop_looking(&self) {
        self.looks.borrow().iter().for_each(Cancel::cancel);
    }

    /// Does something with the records of all clouds, when nobody else does.
    pub async fn with_records<T: Send + 'static>(
        &self,
        work: impl FnOnce(&Backup, &std::path::Path, &mut [Record]) -> margib_core::Result<T> + Send + 'static,
    ) -> margib_core::Result<T> {
        let (plan, busy) = (self.plan.borrow().clone(), self.busy.clone());
        let run = move || {
            let _own = busy.lock().unwrap_or_else(|e| e.into_inner());
            let memory = plan.memory();
            let mut records = open_records(&plan, &memory)?;
            work(&plan, &memory, &mut records)
        };
        aside(run).await.unwrap_or(Err(Error::Cancelled))
    }

    pub fn set_key(&self, key: Key, password: String) {
        self.key.replace(Some((Arc::new(key), password)));
    }

    pub fn password(&self) -> Option<String> {
        self.key.borrow().as_ref().map(|k| k.1.clone())
    }

    /// What the clouds have confirmed is no longer true.
    fn forget_sending(&self) {
        self.asks.set(self.asks.get().wrapping_add(1));
        self.sending.take();
    }

    /// Files that are on their way or wait for it.
    fn left(&self) -> usize {
        if let Some(run) = &*self.run.borrow() {
            return run.left();
        }
        self.sending.borrow().iter().map(|s| if let Sending::Left(n) = s { *n } else { 0 }).max().unwrap_or(0)
    }
}

/// The state of one cloud in a word, with its color and an explanation.
pub struct Standing {
    pub word: String,
    pub class: &'static str,
    pub symbol: &'static str,
    pub about: String,
}

impl App {
    pub fn diary(&self) -> &RefCell<Diary> {
        self.safes.diary.get_or_init(|| RefCell::new(Diary::load()))
    }

    pub fn safes(&self) -> Vec<Rc<Safe>> {
        self.safes.open.borrow().clone()
    }

    pub fn safe(&self, id: &str) -> Option<Rc<Safe>> {
        self.safes().into_iter().find(|s| s.plan.borrow().id == id)
    }

    pub fn start_backups(self: &Rc<Self>) {
        self.safes.start.set(now());
        let plans: Vec<Backup> = self.mine.projects().borrow().entries();
        self.safes.open.replace(plans.into_iter().map(Safe::new).collect());
        self.think_of_backups();
    }

    /// Nothing runs for somebody who has no backups.
    fn think_of_backups(self: &Rc<Self>) {
        if self.safes.open.borrow().is_empty() || self.safes.is_thinking.replace(true) {
            return;
        }
        let app = self.clone();
        glib::timeout_add_seconds_local(THINK, move || {
            let safes = app.safes();
            if safes.is_empty() {
                app.safes.is_thinking.set(false);
                return glib::ControlFlow::Break;
            }
            // One at a time, so that the disk is not asked by several
            if !safes.iter().any(|s| s.is_running() || s.is_looking()) {
                let is_now = |safe: &&Rc<Safe>| {
                    let changed = safe.eyes.borrow().as_ref().map_or(0, Eyes::last_change);
                    is_due(&safe.plan.borrow(), &app.diary().borrow(), app.safes.start.get(), changed, now())
                };
                if let Some(safe) = safes.iter().find(is_now).filter(|_| !is_battery_low() && !gio::NetworkMonitor::default().is_network_metered()) {
                    let (app, safe) = (app.clone(), safe.clone());
                    spawn(async move { app.copy_by_itself(&safe).await });
                }
            }
            glib::ControlFlow::Continue
        });
    }

    async fn copy_by_itself(self: &Rc<Self>, safe: &Rc<Safe>) {
        let is_locked = safe.plan.borrow().is_encrypted() && safe.key.borrow().is_none();
        if is_locked && (safe.has_asked.replace(true) || !self.unlock(safe, &self.window.clone().upcast()).await) {
            return self.write_down(safe, |_| t("The password is needed for it.").into());
        }
        let Some(found) = self.check_backup(safe).await else { return };
        let alarm = found.alarm.as_ref().map(|a| a.text());
        if let Some(alarm) = &alarm {
            self.write_down(safe, |_| alarm.clone());
        } else {
            self.run_backup(safe, tasks(&found), false).await;
        }
        let Some(found) = safe.look.borrow().clone() else { return };
        let plan = safe.plan.borrow().clone();
        if self.diary().borrow_mut().is_worth_telling(&plan, found.needs_user(), now()) {
            self.tell_about(&plan, found.needs_user());
        }
    }

    fn tell_about(&self, plan: &Backup, waits_for_user: bool) {
        let Some(application) = self.window.application() else { return };
        let note = gio::Notification::new(&tf("Backup “{0}”", &[&plan.name]));
        note.set_body(Some(t(if waits_for_user { "The copy waits for your decision." } else { "Nothing could be copied for three days." })));
        application.send_notification(Some(&plan.id), &note);
    }

    /// The same for all clouds.
    fn write_down(self: &Rc<Self>, safe: &Rc<Safe>, why: impl Fn(usize) -> String) {
        let plan = safe.plan.borrow().clone();
        for n in 0..plan.targets.len() {
            self.diary().borrow_mut().write(&plan, n, &why(n), now());
        }
        self.show_backup(safe);
    }

    /// Looks what differs. Nothing is changed by it.
    pub async fn check_backup(self: &Rc<Self>, safe: &Rc<Safe>) -> Option<Rc<Look>> {
        if safe.is_looking() || safe.is_running() {
            return None;
        }
        let cancel = Cancel::default();
        safe.looks.replace(Some(cancel.clone()));
        safe.problem.take();
        self.show_backup(safe);
        let found = safe.with_records(move |plan, memory, records| look(plan, memory, records, &cancel)).await;
        safe.looks.take();
        match found {
            Ok(found) => {
                let found = Rc::new(found);
                safe.look.replace(Some(found.clone()));
                self.follow_sending(safe, &found);
                self.show_backup(safe);
                safe.look.borrow().clone()
            }
            Err(e) => {
                if !matches!(e, Error::Cancelled) {
                    log::problem(Area::Cloud, None, None, &e);
                    safe.problem.replace(Some(e.to_string()));
                    safe.forget_sending();
                }
                self.show_backup(safe);
                None
            }
        }
    }

    /// Asks for the password of an encrypted backup, when the keyring does not have it.
    pub async fn unlock(self: &Rc<Self>, safe: &Rc<Safe>, parent: &gtk::Window) -> bool {
        let plan = safe.plan.borrow().clone();
        let Some(salt) = plan.salt else { return true };
        if safe.key.borrow().is_some() {
            return true;
        }
        let id = plan.id.clone();
        let mut known = background(move || super::keyring::read(&id)).await;
        let mut wrong = String::new();
        loop {
            let is_from_keyring = known.is_some();
            let password = match known.take() {
                Some(password) => password,
                None => {
                    let title = tf("Backup “{0}”", &[&plan.name]);
                    let prompt = t("Password of the encrypted copy:");
                    match dialogs::password(parent, &title, prompt, t("Continue"), false, &wrong).await {
                        Some(password) => password,
                        None => return false,
                    }
                }
            };
            let (asked, memory) = (plan.clone(), plan.memory());
            let own = password.clone();
            let key = background(move || -> margib_core::Result<Key> {
                let is_checked = fits_password(&asked, &memory, &own)?;
                let key = Key::new(&own, salt)?;
                if !is_checked {
                    margib_core::backup::plan::try_password(&memory, &key, &own)?;
                }
                Ok(key)
            })
            .await;
            match key {
                Ok(key) => {
                    safe.set_key(key, password);
                    return true;
                }
                Err(_) if is_from_keyring => {}
                Err(e) => wrong = e.to_string(),
            }
        }
    }

    /// Copies what is on the list. `is_asked`: the user has started it and sees it among the transfers.
    pub async fn run_backup(self: &Rc<Self>, safe: &Rc<Safe>, tasks: Vec<Task>, is_asked: bool) {
        if safe.is_running() || safe.is_looking() {
            return;
        }
        let run = Arc::new(Run::new(&safe.plan.borrow(), tasks));
        safe.run.replace(Some(run.clone()));
        if run.left() > 0 {
            safe.forget_sending();
        }
        if is_asked && run.left() > 0 {
            self.queue.add(run.clone());
        }
        self.show_backup(safe);
        self.follow_run(safe, &run);
        let key = safe.key.borrow().as_ref().map(|k| k.0.clone());
        let own = run.clone();
        let report = safe.with_records(move |_, memory, records| Ok(own.run(memory, key.as_deref(), records))).await;
        safe.run.take();
        let found = self.check_backup(safe).await;
        match report {
            Ok(report) if !run.cancel.is_set() => {
                let waits = found.map(|f| f.waits.clone()).unwrap_or_default();
                let plan = safe.plan.borrow().clone();
                self.write_down(safe, |n| {
                    let fault = report.problem(n).map(|(path, why)| match path {
                        None => why.text(&plan.targets[n]),
                        Some(path) => format!("{}: {}", path.display(), why.text(&plan.targets[n])),
                    });
                    fault.or_else(|| waits.get(n)?.as_ref().map(|w| w.text(&plan.targets[n]))).unwrap_or_default()
                });
            }
            Ok(_) => {}
            Err(e) => self.write_down(safe, |_| e.to_string()),
        }
        self.show_backup(safe);
    }

    /// The number in the sidebar, as long as files are copied.
    fn follow_run(self: &Rc<Self>, safe: &Rc<Safe>, run: &Arc<Run>) {
        let (app, safe, run) = (self.clone(), safe.clone(), run.clone());
        glib::timeout_add_local(Duration::from_millis(500), move || {
            app.show_sign(&safe);
            app.safes.windows.borrow().iter().filter(|w| Rc::ptr_eq(&w.safe, &safe)).for_each(|w| w.show_about());
            if run.state().finished { glib::ControlFlow::Break } else { glib::ControlFlow::Continue }
        });
    }

    /// Asks the programs of the clouds about every file of the copy from time to time, until they have sent everything.
    fn follow_sending(self: &Rc<Self>, safe: &Rc<Safe>, found: &Look) {
        let ask = safe.asks.get().wrapping_add(1);
        safe.asks.set(ask);
        // An earlier answer stays until the new one comes, but not where the copy has holes now
        for (state, arrived) in safe.sending.borrow_mut().iter_mut().zip(&found.arrived) {
            if !arrived.is_whole {
                *state = Sending::Unknown;
            }
        }
        let (app, safe) = (self.clone(), safe.clone());
        let (plan, mut arrived) = (safe.plan.borrow().clone(), found.arrived.clone());
        spawn(async move {
            for pause in ASK.into_iter().chain(std::iter::repeat(ASK[ASK.len() - 1])) {
                let own = plan.clone();
                let work = move || {
                    let states: Vec<Sending> = own.targets.iter().zip(&mut arrived).map(|(target, arrived)| sending::ask(&own, target, arrived)).collect();
                    (states, arrived)
                };
                let Some((states, rest)) = aside(work).await else { return };
                arrived = rest;
                if safe.asks.get() != ask {
                    return;
                }
                let waits = states.iter().any(|s| matches!(s, Sending::Left(_)));
                safe.sending.replace(states);
                app.show_backup(&safe);
                if !waits {
                    return;
                }
                glib::timeout_future(Duration::from_secs(pause)).await;
                if safe.asks.get() != ask {
                    return;
                }
            }
        });
    }

    pub fn put_backup(self: &Rc<Self>, plan: Backup) -> Rc<Safe> {
        self.mine.projects().borrow_mut().put(&plan);
        let safe = match self.safe(&plan.id) {
            Some(safe) => {
                let old = safe.plan.replace(plan.clone());
                if old.salt != plan.salt {
                    safe.key.take();
                }
                if (&old.sources, &old.targets, &old.skip, &old.folder, old.copies_secrets) != (&plan.sources, &plan.targets, &plan.skip, &plan.folder, plan.copies_secrets) {
                    safe.look.take();
                    safe.forget_sending();
                }
                safe.watch();
                safe
            }
            None => {
                let safe = Safe::new(plan);
                self.safes.open.borrow_mut().push(safe.clone());
                safe
            }
        };
        self.think_of_backups();
        self.build_sidebar();
        safe
    }

    pub fn change_backup(self: &Rc<Self>, safe: &Rc<Safe>, change: impl FnOnce(&mut Backup)) {
        let mut plan = safe.plan.borrow().clone();
        change(&mut plan);
        self.put_backup(plan);
        self.show_backup(safe);
    }

    /// Only the program forgets it. What is in the clouds stays there.
    pub fn forget_backup(self: &Rc<Self>, safe: &Rc<Safe>, parent: &gtk::Window) {
        let (app, safe, parent) = (self.clone(), safe.clone(), parent.clone());
        spawn(async move {
            let plan = safe.plan.borrow().clone();
            let places: Vec<String> = plan.targets.iter().map(|target| readable(&plan.base(target))).collect();
            let text = format!("{}\n\n{}", t("The copies stay in the clouds. You find them here:"), places.join("\n"));
            if !dialogs::confirm(&parent, &tf("Remove the backup “{0}” from the list?", &[&plan.name]), &text, t("Remove"), true).await {
                return;
            }
            app.leave_backup(&safe).await;
        });
    }

    pub async fn leave_backup(self: &Rc<Self>, safe: &Rc<Safe>) {
        let id = safe.id();
        safe.stop_looking();
        safe.forget_sending();
        safe.run.borrow().iter().for_each(|r| r.cancel());
        self.safes.open.borrow_mut().retain(|s| !Rc::ptr_eq(s, safe));
        self.mine.projects().borrow_mut().take_out::<Backup>(&id);
        self.diary().borrow_mut().forget(&id);
        let windows: Vec<_> = self.safes.windows.borrow().iter().filter(|w| Rc::ptr_eq(&w.safe, safe)).cloned().collect();
        windows.iter().for_each(|w| w.window.close());
        self.build_sidebar();
        background(move || super::keyring::forget(&id)).await;
        let forget = |_: &Backup, memory: &std::path::Path, _: &mut [Record]| Ok(std::fs::remove_dir_all(memory)?);
        let _ = safe.with_records(forget).await;
    }

    // ── What is shown ──

    pub fn show_backup(self: &Rc<Self>, safe: &Rc<Safe>) {
        self.show_sign(safe);
        let windows = self.safes.windows.borrow().clone();
        windows.iter().filter(|w| Rc::ptr_eq(&w.safe, safe)).for_each(BackupWindow::show);
    }

    /// Whether only the user can go on: a cloud does not work, or a question waits.
    fn needs_help(&self, safe: &Safe) -> bool {
        let plan = safe.plan.borrow();
        let has_failed = (0..plan.targets.len()).any(|n| self.diary().borrow().of(&plan, n).failing > 0);
        has_failed || !plan.is_approved || safe.look.borrow().as_ref().is_some_and(|l| l.needs_user())
    }

    fn show_sign(&self, safe: &Safe) {
        let sign = safe.sign.borrow();
        let Some((mark, row)) = &*sign else { return };
        let left = safe.left();
        let (text, class) = if safe.plan.borrow().is_paused {
            ("Ⅱ".into(), "changes")
        } else if left > 0 {
            (format!("↑ {}", grouped(left as i64)), "ahead")
        } else if self.needs_help(safe) {
            ("!".into(), "decide")
        } else {
            (String::new(), "ahead")
        };
        mark.set_text(&text);
        mark.set_css_classes(&[class]);
        let plan = safe.plan.borrow();
        let states: Vec<String> = (0..plan.targets.len()).map(|n| format!("{}: {}", plan.targets[n].name, self.standing(safe, n).word)).collect();
        let tip = states.join("\n");
        row.set_tooltip_text(Some(&tip));
        row.update_property(&[gtk::accessible::Property::Label(&format!("{} {text}", plan.name)), gtk::accessible::Property::Description(&tip)]);
    }

    pub(super) fn show_backups(self: &Rc<Self>) {
        let safes = self.safes();
        if safes.is_empty() {
            return;
        }
        let heading = self.sidebar.heading(t("Backups"));
        self.add_menu(&heading, |app| {
            let own = app.clone();
            vec![Entry::Choice(Choice { symbol: "backup", ..Choice::new(t("Backup to Clouds…"), || false, move || own.new_backup(None)) })]
        });
        for safe in safes {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            line.append(&Icon::new("backup", 17));
            let name = label(&safe.plan.borrow().name, "name");
            name.set_hexpand(true);
            line.append(&name);
            let mark = label("", "ahead");
            line.append(&mark);
            let row = self.row(&line, "", None, |_, _| {});
            safe.sign.replace(Some((mark, row.clone())));
            self.show_sign(&safe);
            let (app, own) = (self.clone(), safe.clone());
            row.connect_clicked(move |row| app.show_backup_state(&own, row));
            let own = safe.clone();
            self.add_menu(&row, move |app| app.backup_choices(&own));
        }
    }

    pub fn backup_choices(self: &Rc<Self>, safe: &Rc<Safe>) -> Vec<Entry> {
        let entry = |symbol, title, run: fn(&Rc<App>, &Rc<Safe>)| {
            let (app, safe) = (self.clone(), safe.clone());
            Entry::Choice(Choice { symbol, ..Choice::new(t(title), || false, move || run(&app, &safe)) })
        };
        let is_paused = safe.plan.borrow().is_paused;
        vec![
            entry("arrow", "Copy Now", |app, safe| app.copy_now(safe)),
            entry("comparePanels", "Preview…", |app, safe| app.open_backup_window(safe)),
            entry(if is_paused { "play" } else { "pause" }, if is_paused { "Resume" } else { "Pause" }, |app, safe| app.pause_backup(safe)),
            Entry::Line,
            entry("undo", "Restore…", |app, safe| app.restore_backup(safe, 0, None, Vec::new())),
            entry("settings", "Settings of the Backup…", |app, safe| app.edit_backup(&safe.plan.borrow().clone(), false)),
            entry("minus", "Remove from List", |app, safe| app.forget_backup(safe, &app.window_of_backup(safe))),
        ]
    }

    pub fn window_of_backup(&self, safe: &Rc<Safe>) -> gtk::Window {
        let windows = self.safes.windows.borrow();
        windows.iter().find(|w| Rc::ptr_eq(&w.safe, safe) && w.window.is_active()).map_or_else(|| self.window.clone().upcast(), |w| w.window.clone())
    }

    pub fn pause_backup(self: &Rc<Self>, safe: &Rc<Safe>) {
        let is_paused = !safe.plan.borrow().is_paused;
        self.change_backup(safe, |p| p.is_paused = is_paused);
        safe.run.borrow().iter().for_each(|r| r.pause(is_paused));
    }

    /// The first time, and when something needs a decision, the user sees everything before.
    pub fn copy_now(self: &Rc<Self>, safe: &Rc<Safe>) {
        let (app, safe) = (self.clone(), safe.clone());
        spawn(async move {
            if safe.is_running() {
                return;
            }
            if !safe.plan.borrow().is_approved {
                return app.open_backup_window(&safe);
            }
            if !app.unlock(&safe, &app.window_of_backup(&safe)).await {
                return;
            }
            let Some(found) = app.check_backup(&safe).await else { return };
            if found.alarm.is_some() {
                return app.open_backup_window(&safe);
            }
            if safe.plan.borrow().is_paused {
                app.change_backup(&safe, |p| p.is_paused = false);
            }
            let list = tasks(&found);
            let is_nothing = list.is_empty();
            app.run_backup(&safe, list, true).await;
            if found.is_complete() {
                app.toast(t("Everything is copied."));
            } else if is_nothing && !found.waits.iter().any(Option::is_some) {
                // What is left needs a decision
                app.open_backup_window(&safe);
            }
        });
    }

    pub fn standing(&self, safe: &Safe, n: usize) -> Standing {
        let plan = safe.plan.borrow();
        let target = &plan.targets[n];
        let past = self.diary().borrow().of(&plan, n);
        let make = |word: String, class, symbol, about: String| Standing { word, class, symbol, about };
        if let Some(run) = safe.run.borrow().as_ref() {
            return make(tf("copying: {0} left", &[&grouped(run.left() as i64)]), "warn", "arrow", run.state().detail);
        }
        let found = safe.look.borrow().clone();
        if let Some(wait) = found.as_ref().and_then(|l| l.waits.get(n)).and_then(Option::as_ref) {
            return make(t("waits").into(), "bad", "warning", wait.text(target));
        }
        // A look has found the cloud again, so the reason of the last time is over
        let is_back = found.is_some() && [Wait::Away, Wait::Emptied, Wait::Foreign].iter().any(|w| w.text(target) == past.why);
        if past.failing > 0 && !is_back {
            return make(t("not copied").into(), "bad", "warning", past.why);
        }
        if past.done == 0 {
            return make(t("not copied yet").into(), "dim", "gitHistory", t("The first copy begins in the preview.").into());
        }
        let Some(found) = found else {
            return make(t("not checked yet").into(), "dim", "gitHistory", t("The clouds were not checked.").into());
        };
        match found.arrived.get(n) {
            Some(arrived) if arrived.missing > 0 => {
                let word = tf("waits, files: {0}", &[&grouped(arrived.missing as i64)]);
                return make(word, "warn", "gitHistory", t("These files are missing or different there.").into());
            }
            Some(arrived) if !arrived.is_whole => return make(t("waits").into(), "warn", "gitHistory", t("Folders that cannot be read").into()),
            _ => {}
        }
        match safe.sending.borrow().get(n) {
            Some(Sending::Sent) => make(t("sent").into(), "good", "check", tf("{0} has confirmed it.", &[&target.service])),
            Some(Sending::Left(left)) => {
                make(tf("sending: {0} left", &[&grouped(*left as i64)]), "warn", "arrow", tf("Copied to its folder. The program of {0} sends it.", &[&target.service]))
            }
            _ if sending::can_tell(target) => make(t("copied|files").into(), "dim", "copy", tf("{0} has not confirmed all files of this copy.", &[&target.service])),
            _ => make(t("copied|files").into(), "dim", "copy", t("This program does not tell others whether it has sent the files. Look at its icon.").into()),
        }
    }

    /// The small window with the state of each cloud.
    fn show_backup_state(self: &Rc<Self>, safe: &Rc<Safe>, row: &gtk::Button) {
        let bar = self.sidebar.root.upcast_ref::<gtk::Widget>();
        let place = row.compute_point(bar, &gtk::graphene::Point::new(20.0, row.height() as f32));
        let head = self.backup_state(safe);
        // Its explanation would cover the state
        row.set_has_tooltip(false);
        let row = row.clone();
        menu::popup(self, bar, place.map(|p| (p.x().into(), p.y().into())), vec![Entry::Head(head.upcast())]).connect_closed(move |_| row.set_has_tooltip(true));
    }

    fn backup_state(self: &Rc<Self>, safe: &Rc<Safe>) -> gtk::Box {
        let plan = safe.plan.borrow().clone();
        let all = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(9).width_request(380).css_classes(["repohead", "backupstate"]).build();
        let title = gtk::Box::new(gtk::Orientation::Horizontal, 9);
        title.append(&Icon::new("backup", 18));
        let name = label(&plan.name, "repotitle");
        name.set_hexpand(true);
        title.append(&name);
        let last = self.diary().borrow().last(&plan);
        title.append(&label(&if last > 0 { clock(last) } else { String::new() }, "small"));
        all.append(&title);
        for n in 0..plan.targets.len() {
            let state = self.standing(safe, n);
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 9);
            line.append(&Icon::new("cloud", 16));
            let name = label(&plan.targets[n].name, "strong");
            name.set_hexpand(true);
            line.append(&name);
            line.append(&label(&state.word, state.class));
            let sign = Icon::new(state.symbol, 14);
            sign.add_css_class(state.class);
            line.append(&sign);
            all.append(&line);
            if !state.about.is_empty() {
                let about =
                    gtk::Label::builder().label(&state.about).xalign(0.0).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).max_width_chars(48).css_classes(["small"]).build();
                about.set_margin_start(25);
                all.append(&about);
            }
            all.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        }
        if let Some(found) = safe.look.borrow().as_ref().filter(|l| l.needs_user()) {
            let text = found.alarm.as_ref().map_or_else(|| t("The copy waits for your decision.").into(), |a| a.text());
            let warning = gtk::Label::builder().label(text).xalign(0.0).wrap(true).max_width_chars(48).css_classes(["webwarning"]).build();
            all.append(&warning);
        }
        let line = gtk::Box::builder().spacing(8).build();
        let act = |title: &str, class: &str, run: fn(&Rc<App>, &Rc<Safe>)| {
            let (app, safe) = (self.clone(), safe.clone());
            let made = button(title, class, move || run(&app, &safe));
            super::webmenu::closes_menu(&made);
            line.append(&made);
        };
        if safe.is_running() {
            act(t("Stop"), "button", |_, safe| safe.run.borrow().iter().for_each(|r| r.cancel()));
        } else {
            act(t("Copy Now"), "primary", |app, safe| app.copy_now(safe));
        }
        act(t("Preview…"), "button", |app, safe| app.open_backup_window(safe));
        line.append(&gtk::Box::builder().hexpand(true).build());
        act(t(if plan.is_paused { "Resume" } else { "Pause" }), "button", |app, safe| app.pause_backup(safe));
        all.append(&line);
        all
    }

    // ── The end of the program ──

    /// The file that is being copied is finished when that does not take long. The rest comes the next time.
    pub fn leave_backups(&self) {
        let runs: Vec<Arc<Run>> = self.safes().iter().filter_map(|s| s.run.borrow().clone()).collect();
        self.safes().iter().for_each(|s| s.stop_looking());
        runs.iter().for_each(|r| r.finish_file());
        let start = Instant::now();
        while runs.iter().any(|r| !r.state().finished) && start.elapsed() < LAST_FILE + Duration::from_secs(1) {
            if start.elapsed() > LAST_FILE {
                runs.iter().for_each(|r| r.cancel());
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    /// Folders of a cloud that this program cannot use as a target yet, with the reason.
    pub fn refuses_backups(path: &std::path::Path) -> bool {
        let server = margib_core::disks::server_of(path);
        let name = server.as_ref().and_then(|s| s.file_name()).map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        name.starts_with("google-drive") || name.starts_with("onedrive")
    }

    pub fn folders_for_backup(&self) -> Vec<PathBuf> {
        let folder = self.list().folder();
        if folder.place.is_some() {
            return Vec::new();
        }
        let chosen: Vec<PathBuf> = self.list().selected().iter().map(|i| &folder.items[*i as usize]).filter(|i| i.is_folder && !i.is_parent).map(|i| folder.path_of(i)).collect();
        if !chosen.is_empty() {
            return chosen;
        }
        let current = self.list().current().map(|i| &folder.items[i as usize]).filter(|i| i.is_folder && !i.is_parent).map(|i| folder.path_of(i));
        current.into_iter().collect()
    }
}
