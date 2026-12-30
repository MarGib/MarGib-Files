//! A backup as the user describes it: which folders, to which clouds, when, and whether they are encrypted.

use super::backup::Safe;
use super::icons::Icon;
use super::style::{background, blocking, spawn};
use super::tools::{bottom, button, cancel_button, field};
use super::{App, dialogs, keyring, label, set_name};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::backup::plan::{Backup, Target, When, try_password};
use margib_core::clouds::has_program;
use margib_core::crypt::Key;
use margib_core::disks::{self, Space};
use margib_core::names::{display_name, grouped, readable, size_text};
use margib_core::text::{t, tf};
use margib_core::www::ask::random_name;
use margib_core::www::compare::files_here;
use margib_core::www::skip::Skip;
use margib_core::{Cancel, Error, Result};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;

/// A cloud that can be chosen.
struct Place {
    target: Target,
    check: gtk::CheckButton,
    note: gtk::Label,
    /// Of the account, only known for clouds that are attached like a disk
    room: Option<Space>,
}

struct Setup {
    app: Rc<App>,
    window: gtk::Window,
    old: Backup,
    is_new: bool,
    /// Only the folders and the rules of it are used while the window is open
    plan: RefCell<Backup>,
    name: gtk::Entry,
    chips: gtk::FlowBox,
    size: gtk::Label,
    rules: gtk::Entry,
    places: Vec<Place>,
    when: gtk::DropDown,
    encrypts: gtk::Switch,
    passwords: [gtk::PasswordEntry; 2],
    secret: gtk::Box,
    again: gtk::Button,
    remembers: gtk::CheckButton,
    room: gtk::Label,
    problem: gtk::Label,
    save: gtk::Button,
    /// Files and bytes, once they were counted
    counted: Cell<Option<(usize, u64)>>,
    count: RefCell<Cancel>,
    /// On the disk of the home folder
    free: Cell<Option<i64>>,
    changes_password: Cell<bool>,
}

const TIMES: [When; 3] = [When::ByHand, When::Daily, When::AfterChanges];

fn explained(text: &str) -> gtk::Label {
    gtk::Label::builder().label(text).xalign(0.0).wrap(true).css_classes(["small"]).build()
}

fn column(title: &str) -> gtk::Box {
    let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(5).build();
    column.append(&label(title, "small"));
    column
}

impl App {
    /// A new backup of these folders, or of the chosen ones.
    pub fn new_backup(self: &Rc<Self>, cloud: Option<&std::path::Path>) {
        let folders = if cloud.is_some() { Vec::new() } else { self.folders_for_backup() };
        let name = folders.first().map_or_else(|| t("My files").into(), |f| display_name(f));
        let plan = Backup::new(&name, &folders);
        Setup::open(self, plan, true, cloud.map(PathBuf::from));
    }

    pub fn edit_backup(self: &Rc<Self>, plan: &Backup, is_new: bool) {
        Setup::open(self, plan.clone(), is_new, None);
    }

    /// The clouds of the sidebar, and those of the backup that are not there now.
    fn places(&self, plan: &Backup, wanted: Option<&PathBuf>) -> Vec<Place> {
        let make = |target: Target, room, is_chosen, can: bool| {
            let check = gtk::CheckButton::builder().active(is_chosen).sensitive(can).build();
            Place { target, check, note: label("", "small"), room }
        };
        let mut places = Vec::new();
        for row in self.sidebar.clouds.borrow().iter() {
            let Some(path) = row.cloud.path.clone() else { continue };
            let known = plan.targets.iter().find(|t| t.path == path).cloned();
            let is_chosen = known.is_some() || wanted == Some(&path);
            let can = !App::refuses_backups(&path);
            let target = known.unwrap_or_else(|| Target { id: random_name(), name: row.disk.name.clone(), service: row.cloud.service.clone(), path, is_disk: row.cloud.is_disk });
            places.push(make(target, row.disk.space.filter(|_| row.cloud.is_disk), is_chosen && can, can));
        }
        let gone: Vec<Target> = plan.targets.iter().filter(|t| !places.iter().any(|p| p.target.path == t.path)).cloned().collect();
        places.extend(gone.into_iter().map(|t| make(t, None, true, true)));
        places
    }
}

impl Setup {
    fn open(app: &Rc<App>, plan: Backup, is_new: bool, wanted: Option<PathBuf>) {
        let title = if is_new { t("Backup to Clouds…").trim_end_matches('…') } else { t("Settings of the Backup…").trim_end_matches('…') };
        let (window, body) = dialogs::frame(&app.window, title, 640);
        window.set_modal(true);
        let times = [t("By hand"), t("Every day"), t("After changes")];
        let entry = || gtk::PasswordEntry::builder().show_peek_icon(true).activates_default(true).css_classes(["field"]).hexpand(true).build();
        let own = Rc::new(Setup {
            app: app.clone(),
            window: window.clone(),
            old: plan.clone(),
            is_new,
            name: gtk::Entry::builder().text(&plan.name).activates_default(true).build(),
            chips: gtk::FlowBox::builder().selection_mode(gtk::SelectionMode::None).max_children_per_line(20).column_spacing(6).row_spacing(6).css_classes(["rules"]).build(),
            size: label("", "small"),
            rules: gtk::Entry::builder().text(plan.skip.rules().join(", ")).activates_default(true).build(),
            places: app.places(&plan, wanted.as_ref()),
            when: gtk::DropDown::from_strings(&times),
            encrypts: gtk::Switch::builder().active(plan.is_encrypted()).valign(gtk::Align::Start).build(),
            passwords: [entry(), entry()],
            secret: gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(7).visible(false).build(),
            again: button(t("Change the Password…"), "link", || ()),
            remembers: gtk::CheckButton::with_label(t("Remember in the keyring of the system")),
            room: explained(""),
            problem: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["problem"]).visible(false).build(),
            save: button(if is_new { t("Save and Show Preview") } else { t("Save") }, "primary", || ()),
            plan: RefCell::new(plan),
            counted: Default::default(),
            count: Default::default(),
            free: Default::default(),
            changes_password: Default::default(),
        });
        own.lay_out(&body);
        own.connect();
        own.show_folders();
        own.show_secret();
        window.present();
        own.name.grab_focus();
        own.name.select_region(0, 0);
    }

    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let inside = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(12).build();
        inside.append(&field(t("Name"), &self.name));

        let what = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(5).build();
        let head = gtk::Box::builder().build();
        let title = label(t("What to copy"), "small");
        title.set_hexpand(true);
        head.append(&title);
        let own = Rc::downgrade(self);
        head.append(&button(&format!("+ {}", t("Add a Folder…")), "link", move || {
            if let Some(own) = own.upgrade() {
                spawn(async move { own.add_folder().await });
            }
        }));
        what.append(&head);
        set_name(&self.chips, t("What to copy"));
        let chips = gtk::Box::builder().css_classes(["rulebox"]).build();
        self.chips.set_hexpand(true);
        chips.append(&self.chips);
        what.append(&chips);
        what.append(&self.size);
        inside.append(&what);

        let to = column(t("Where to"));
        if self.places.is_empty() {
            to.append(&explained(t("No cloud was found on this computer. Install the program of a cloud, or add its folder in Settings.")));
        }
        for place in &self.places {
            let line = gtk::Box::builder().spacing(9).css_classes(["cloudrow"]).build();
            line.append(&place.check);
            line.append(&Icon::new("cloud", 16));
            let name = label(&place.target.name, "");
            name.set_hexpand(true);
            name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            name.set_tooltip_text(Some(&readable(&place.target.path)));
            line.append(&name);
            line.append(&place.note);
            set_name(&place.check, &place.target.name);
            // The whole row is the button
            let click = gtk::GestureClick::new();
            let check = place.check.clone();
            click.connect_released(move |_, _, _, _| {
                if check.is_sensitive() {
                    check.set_active(!check.is_active());
                }
            });
            name.add_controller(click);
            to.append(&line);
        }
        if self.places.len() > 1 {
            let own = Rc::downgrade(self);
            let all = button(t("All of Them"), "link", move || {
                if let Some(own) = own.upgrade() {
                    own.choose_all();
                }
            });
            all.set_halign(gtk::Align::Start);
            all.set_tooltip_text(Some(t("Every cloud where the copy has room, or where the room is not known")));
            to.append(&all);
        }
        inside.append(&to);

        let when = gtk::Box::builder().spacing(12).build();
        let title = column(t("When"));
        self.when.set_selected(TIMES.iter().position(|w| *w == self.old.when).unwrap_or(1) as u32);
        set_name(&self.when, t("When"));
        title.append(&self.when);
        when.append(&title);
        let about = explained("");
        about.set_hexpand(true);
        about.set_valign(gtk::Align::End);
        when.append(&about);
        let tell = move |list: &gtk::DropDown| {
            let when = TIMES[(list.selected() as usize).min(2)];
            about.set_visible(when != When::ByHand);
            about.set_text(match when {
                When::Daily => t("Only while the program is running. A copy that was missed is made two minutes after the next start."),
                _ => t("Only while the program is running."),
            });
        };
        tell(&self.when);
        self.when.connect_selected_notify(tell);
        inside.append(&when);

        let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).hexpand(true).build();
        words.append(&label(t("Encrypt with a password (.mgenc)"), "strong"));
        let about = t("The cloud sees only the names and sizes of the files. Without the password nobody can bring the copy back, not even you.");
        words.append(&explained(about));
        self.encrypts.update_property(&[gtk::accessible::Property::Label(t("Encrypt with a password (.mgenc)")), gtk::accessible::Property::Description(about)]);
        let both = gtk::Box::builder().spacing(12).build();
        both.append(&words);
        both.append(&self.encrypts);
        let part = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["webpart"]).build();
        part.append(&both);
        let line = gtk::Box::builder().spacing(12).homogeneous(true).build();
        for (entry, title) in self.passwords.iter().zip([t("Password"), t("Repeat the password")]) {
            entry.update_property(&[gtk::accessible::Property::Label(title)]);
            let column = column(title);
            column.append(entry);
            line.append(&column);
        }
        self.secret.append(&line);
        self.secret.append(&self.remembers);
        if !self.is_new {
            self.secret.append(&explained(t("A new copy begins next to the old one. The old files stay in the clouds as they are, until you delete them yourself.")));
        }
        part.append(&self.secret);
        self.again.set_halign(gtk::Align::Start);
        part.append(&self.again);
        inside.append(&part);

        inside.append(&field(t("Never copy these files"), &self.rules));
        inside.append(&self.room);
        let screen = self.app.screen().height();
        body.append(
            &gtk::ScrolledWindow::builder().child(&inside).hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(screen - 210).build(),
        );
        body.append(&self.problem);
        let note = label(t("The backup deletes nothing in the clouds."), "small");
        body.append(&bottom(&note, &[&cancel_button(&self.window), &self.save]));
        self.window.set_default_widget(Some(&self.save));
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<Setup>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        for place in &self.places {
            let run = on(|s| s.show_room());
            place.check.connect_toggled(move |_| run());
        }
        let run = on(|s| {
            s.show_secret();
            s.go_to_password();
        });
        self.encrypts.connect_active_notify(move |_| run());
        let run = on(|s| {
            s.changes_password.set(true);
            s.show_secret();
            s.go_to_password();
        });
        self.again.connect_clicked(move |_| run());
        // The window holds everything as long as it is open
        let own = self.clone();
        self.save.connect_clicked(move |_| {
            let own = own.clone();
            spawn(async move { own.finish().await });
        });
        let count = Rc::downgrade(self);
        self.window.connect_close_request(move |_| {
            if let Some(own) = count.upgrade() {
                own.count.borrow().cancel();
            }
            glib::Propagation::Proceed
        });
        self.window.connect_destroy({
            let own = Rc::downgrade(self);
            move |_| {
                if let Some(own) = own.upgrade() {
                    // Its closure holds this window
                    own.save.set_sensitive(false);
                }
            }
        });
    }

    fn show_folders(self: &Rc<Self>) {
        self.chips.remove_all();
        for source in &self.plan.borrow().sources {
            let line = gtk::Box::builder().spacing(7).build();
            line.append(&Icon::new("openSelected", 13));
            line.append(&gtk::Label::new(Some(&source.name)));
            line.append(&Icon::new("close", 9));
            let title = tf("Remove “{0}”", &[&source.name]);
            let chip = gtk::Button::builder().child(&line).css_classes(["chip"]).tooltip_text(format!("{}\n{title}", readable(&source.path))).build();
            chip.update_property(&[gtk::accessible::Property::Label(&title)]);
            let (own, path) = (Rc::downgrade(self), source.path.clone());
            chip.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    own.plan.borrow_mut().sources.retain(|s| s.path != path);
                    own.show_folders();
                }
            });
            self.chips.append(&gtk::FlowBoxChild::builder().child(&chip).focusable(false).halign(gtk::Align::Start).build());
        }
        self.count_files();
    }

    async fn add_folder(self: &Rc<Self>) {
        let dialog = gtk::FileDialog::builder().title(t("Add a Folder…").trim_end_matches('…')).initial_folder(&gio::File::for_path(glib::home_dir())).build();
        let Some(folder) = dialog.select_folder_future(Some(&self.window)).await.ok().and_then(|f| f.path()) else { return };
        if self.plan.borrow_mut().add(&folder) {
            self.show_folders();
        } else {
            self.say(t("This folder is in the backup already."));
        }
    }

    fn count_files(self: &Rc<Self>) {
        self.counted.set(None);
        let cancel = Cancel::default();
        self.count.replace(cancel.clone()).cancel();
        let folders: Vec<PathBuf> = self.plan.borrow().sources.iter().map(|s| s.path.clone()).collect();
        self.size.set_text(if folders.is_empty() { "" } else { t("Counting…") });
        self.show_room();
        let (own, skip, stop) = (Rc::downgrade(self), self.skip(), cancel.clone());
        spawn(async move {
            let count = move || {
                let free = disks::space(&glib::home_dir()).map(|s| s.free);
                let mut sum = (0, 0);
                for folder in folders {
                    if disks::is_near(&folder)
                        && let Ok(found) = files_here(&folder, &skip, false, &cancel)
                    {
                        sum = found.files.values().fold(sum, |s, (_, here)| (s.0 + 1, s.1 + here.size));
                    }
                }
                (sum, free)
            };
            let (sum, free) = background(count).await;
            if let Some(own) = own.upgrade().filter(|_| !stop.is_set()) {
                own.counted.set(Some(sum));
                own.free.set(free);
                own.size.set_text(&if sum.0 > 0 { format!("{}, {}", tf("files: {0}", &[&grouped(sum.0 as i64)]), size_text(sum.1 as i64)) } else { String::new() });
                own.show_room();
            }
        });
    }

    fn skip(&self) -> Skip {
        Skip::new(self.rules.text().split(','))
    }

    fn show_room(&self) {
        let size = self.counted.get().map_or(0, |c| c.1 as i64);
        let mut lying = 0;
        for place in &self.places {
            let text = if !place.check.is_sensitive() {
                t("Accounts from the settings of Ubuntu cannot be used yet").into()
            } else {
                match place.room {
                    Some(room) if room.free < size => tf("not enough space: {0} free", &[&size_text(room.free)]),
                    Some(room) => tf("{0} free, {1} after the copy", &[&size_text(room.free), &size_text(room.free - size)]),
                    None => tf("free space unknown, see the program of {0}", &[&place.target.service]),
                }
            };
            place.note.set_text(&text);
            place.note.set_css_classes(&[if place.room.is_some_and(|r| r.free < size) { "bad" } else { "small" }]);
            lying += i64::from(place.check.is_active() && !place.target.is_disk);
        }
        let free = self.free.get().filter(|_| lying > 0 && size > 0);
        self.room.set_visible(free.is_some());
        if let Some(free) = free {
            let text = tf("Until the programs of the clouds have sent them, the copies take up to {0} on this computer. Free: {1}.", &[&size_text(size * lying), &size_text(free)]);
            self.room.set_text(&text);
            self.room.set_css_classes(&[if free < size * lying { "problem" } else { "small" }]);
        }
    }

    fn choose_all(&self) {
        let size = self.counted.get().map_or(0, |c| c.1 as i64);
        for place in &self.places {
            place.check.set_active(place.check.is_sensitive() && place.room.is_none_or(|r| r.free >= size));
        }
    }

    /// Whether files will be written with a password that was not used before.
    fn has_new_password(&self) -> bool {
        self.encrypts.is_active() && (self.is_new || !self.old.is_encrypted() || self.changes_password.get())
    }

    fn show_secret(&self) {
        self.secret.set_visible(self.has_new_password());
        self.again.set_visible(!self.is_new && self.old.is_encrypted() && self.encrypts.is_active() && !self.changes_password.get());
    }

    /// Once the fields have their places, so that the window scrolls to them.
    fn go_to_password(&self) {
        let first = self.passwords[0].clone();
        glib::timeout_add_local_once(std::time::Duration::from_millis(60), move || {
            if first.is_mapped() {
                first.grab_focus();
            }
        });
    }

    fn say(&self, why: &str) {
        self.problem.set_text(why);
        self.problem.set_visible(!why.is_empty());
    }

    async fn finish(self: &Rc<Self>) {
        self.say("");
        let mut plan = Backup {
            name: self.name.text().trim().into(),
            when: TIMES[(self.when.selected() as usize).min(2)],
            skip: self.skip(),
            targets: self.places.iter().filter(|p| p.check.is_active()).map(|p| p.target.clone()).collect(),
            ..self.plan.borrow().clone()
        };
        if plan.name.is_empty() {
            self.say(t("Enter a name."));
            self.name.grab_focus();
            return;
        }
        let password = self.has_new_password().then(|| self.passwords[0].text().to_string());
        if password.as_ref().is_some_and(String::is_empty) {
            self.say(t("Enter a password."));
            self.passwords[0].grab_focus();
            return;
        }
        if password.as_ref().is_some_and(|p| *p != self.passwords[1].text().as_str()) {
            self.say(t("The passwords differ."));
            self.passwords[1].grab_focus();
            return;
        }
        // Readable and encrypted files, or two passwords, never lie in one folder
        let is_other = !self.is_new && (password.is_some() || self.encrypts.is_active() != self.old.is_encrypted());
        if is_other {
            plan.id = random_name();
            plan.targets.iter_mut().for_each(|t| t.id = random_name());
            plan.is_approved = false;
            plan.copies_secrets = None;
        }
        let others: Option<Vec<PathBuf>> = (self.is_new || is_other).then(|| self.app.safes().iter().map(|s| s.plan.borrow().folder.clone()).collect());
        let is_new = self.is_new;
        if !self.encrypts.is_active() {
            plan.salt = None;
        }
        self.save.set_sensitive(false);
        let own = plan.clone();
        let check = move || -> Result<(Backup, Option<Key>)> {
            if let Some(problem) = own.problem() {
                return Err(problem);
            }
            for target in own.targets.iter().filter(|t| disks::is_near(&t.path)) {
                if !target.path.is_dir() || !has_program(&target.service, &glib::home_dir(), &glib::user_config_dir()) && is_bare(target) {
                    return Err(Error::Text(tf("The program of {0} does not seem to work with this folder. Start it and sign in first.", &[&target.name])));
                }
            }
            let mut own = own;
            let key = match password {
                None => None,
                Some(password) => {
                    let key = Key::new(&password, Key::random_salt()?)?;
                    try_password(&own.memory(), &key, &password)?;
                    own.salt = Some(key.salt);
                    Some(key)
                }
            };
            if let Some(others) = others {
                own.take_folder(&Backup::folder_list(), &others, is_new)?;
            }
            Ok((own, key))
        };
        let result = blocking(check).await.unwrap_or(Err(Error::Cancelled));
        self.save.set_sensitive(true);
        let (plan, key) = match result {
            Ok(done) => done,
            Err(e) => return self.say(&e.to_string()),
        };
        self.keep(plan, key, is_other).await;
    }

    async fn keep(self: &Rc<Self>, plan: Backup, key: Option<Key>, is_other: bool) {
        let password = self.passwords[0].text().to_string();
        let was_open = self.app.safe(&self.old.id).filter(|_| is_other);
        let safe: Rc<Safe> = self.app.put_backup(plan.clone());
        if let Some(key) = key {
            safe.set_key(key, password.clone());
            if self.remembers.is_active() {
                let (id, title) = (plan.id.clone(), tf("Backup “{0}”", &[&plan.name]));
                if !background(move || keyring::write(&id, &title, &password)).await {
                    self.app.toast(t("The keyring did not take the password."));
                }
            }
        }
        if let Some(old) = was_open {
            self.app.leave_backup(&old).await;
        }
        self.window.close();
        self.app.show_backup(&safe);
        if self.is_new || is_other {
            self.app.open_backup_window(&safe);
        }
    }
}

/// A folder without anything in it is what stays when the program of a cloud was removed.
fn is_bare(target: &Target) -> bool {
    std::fs::read_dir(&target.path).is_ok_and(|mut list| list.next().is_none())
}
