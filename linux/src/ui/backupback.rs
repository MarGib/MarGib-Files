//! Brings files of a backup back, into a new folder.

use super::backup::Safe;
use super::files::{File, Files};
use super::style::spawn;
use super::tools::{bottom, button, cancel_button, field, list_of_problems, wide_frame};
use super::website::clock;
use super::{App, dialogs, label, set_name};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::Cancel;
use margib_core::backup::versions::{Back, as_of, moment, restore, stamps};
use margib_core::git::status::{Change, Sign};
use margib_core::names::{folded, grouped, now, size_text};
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::path::PathBuf;
use std::rc::Rc;

struct Restoring {
    app: Rc<App>,
    safe: Rc<Safe>,
    window: gtk::Window,
    cloud: gtk::DropDown,
    version: gtk::DropDown,
    find: gtk::SearchEntry,
    all: gtk::CheckButton,
    count: gtk::Label,
    files: Rc<Files>,
    to: gtk::Entry,
    note: gtk::Label,
    act: gtk::Button,
    /// Of the chosen cloud, the newest first
    stamps: RefCell<Vec<String>>,
    list: RefCell<Rc<Vec<Back>>>,
    /// Places in the list that are shown
    shown: RefCell<Vec<usize>>,
    /// The ones that the user does not want
    left: RefCell<HashSet<usize>>,
    wanted: RefCell<Option<String>>,
    /// The files that were chosen in the preview
    only: RefCell<HashSet<PathBuf>>,
    number: Cell<u32>,
    is_filling: Cell<bool>,
}

impl App {
    /// From this cloud, as it was before the copy of a moment. With `only` the other files are not chosen.
    pub fn restore_backup(self: &Rc<Self>, safe: &Rc<Safe>, cloud: usize, before: Option<String>, only: Vec<PathBuf>) {
        let plan = safe.plan.borrow().clone();
        let (window, body) = wide_frame(self, &tf("Restore from “{0}”", &[&plan.name]), 760, 620);
        window.set_transient_for(Some(&self.window_of_backup(safe)));
        window.set_modal(true);
        let names: Vec<&str> = plan.targets.iter().map(|t| t.name.as_str()).collect();
        let folder = |n: usize| {
            let day = clock_day();
            glib::home_dir().join(if n == 0 { tf("Restored {0}", &[&day]) } else { format!("{} ({})", tf("Restored {0}", &[&day]), n + 1) })
        };
        let to = (0..).map(folder).find(|f| !f.exists()).unwrap_or_default();
        let own = Rc::new(Restoring {
            app: self.clone(),
            safe: safe.clone(),
            window: window.clone(),
            cloud: gtk::DropDown::from_strings(&names),
            version: gtk::DropDown::from_strings(&[]),
            find: gtk::SearchEntry::builder().placeholder_text(t("Filter by name")).css_classes(["field"]).hexpand(true).build(),
            all: gtk::CheckButton::new(),
            count: label("", "dim"),
            files: Files::new(t("Files"), true),
            to: gtk::Entry::builder().text(to.to_string_lossy()).activates_default(true).build(),
            note: label("", "small"),
            act: button(t("Restore"), "primary", || ()),
            stamps: Default::default(),
            list: Default::default(),
            shown: Default::default(),
            left: Default::default(),
            wanted: RefCell::new(before),
            only: RefCell::new(only.into_iter().collect()),
            number: Default::default(),
            is_filling: Default::default(),
        });
        own.files.hides_signs.set(true);
        own.lay_out(&body);
        own.connect();
        if cloud > 0 {
            own.cloud.set_selected(cloud as u32);
        } else {
            own.read_versions();
        }
        window.present();
        own.version.grab_focus();
    }
}

/// The day of today, without the hour.
fn clock_day() -> String {
    margib_core::names::date_text(now()).split(' ').next().unwrap_or_default().replace('/', "-")
}

impl Restoring {
    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let top = gtk::Box::builder().spacing(12).homogeneous(true).build();
        for (title, list) in [(t("Cloud"), &self.cloud), (t("Version"), &self.version)] {
            let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
            column.append(&label(title, "small"));
            set_name(list, title);
            column.append(list);
            top.append(&column);
        }
        body.append(&top);
        let card = gtk::Box::builder().orientation(gtk::Orientation::Vertical).vexpand(true).css_classes(["card", "changes"]).overflow(gtk::Overflow::Hidden).build();
        let line = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        self.all.update_property(&[gtk::accessible::Property::Label(t("Select All"))]);
        line.append(&self.all);
        line.append(&self.count);
        set_name(&self.find, t("Filter by name"));
        line.append(&self.find);
        card.append(&line);
        card.append(&self.files.root);
        self.files.root.set_vexpand(true);
        body.append(&card);
        let to = gtk::Box::builder().spacing(8).build();
        to.append(&field(t("Into a new folder"), &self.to));
        let own = Rc::downgrade(self);
        let choose = button(t("Choose…"), "button", move || {
            if let Some(own) = own.upgrade() {
                spawn(async move { own.choose_place().await });
            }
        });
        choose.set_valign(gtk::Align::End);
        to.append(&choose);
        body.append(&to);
        body.append(&bottom(&self.note, &[&cancel_button(&self.window), &self.act]));
        self.window.set_default_widget(Some(&self.act));
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<Restoring>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade().filter(|o| !o.is_filling.get()) {
                    run(&own);
                }
            }
        };
        let run = on(|r| r.read_versions());
        self.cloud.connect_selected_notify(move |_| run());
        let run = on(|r| r.read_files());
        self.version.connect_selected_notify(move |_| run());
        let run = on(|r| r.fill());
        self.find.connect_search_changed(move |_| run());
        let own = Rc::downgrade(self);
        self.all.connect_toggled(move |all| {
            if let Some(own) = own.upgrade().filter(|o| !o.is_filling.get()) {
                own.files.check_all(all.is_active());
            }
        });
        self.files.on_check(on(|r| {
            let mut left = r.left.borrow_mut();
            for (n, file) in r.shown.borrow().iter().zip(r.files.list.borrow().iter()) {
                if file.checked.get() {
                    left.remove(n)
                } else {
                    left.insert(*n)
                };
            }
            drop(left);
            r.show_count();
        }));
        // The window holds everything as long as it is open
        let own = RefCell::new(Some(self.clone()));
        self.window.connect_close_request(move |_| {
            own.take();
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(self);
        self.act.connect_clicked(move |_| {
            if let Some(own) = own.upgrade() {
                spawn(async move { own.restore().await });
            }
        });
    }

    async fn choose_place(self: &Rc<Self>) {
        let dialog = gtk::FileDialog::builder().title(t("Into a new folder")).initial_folder(&gio::File::for_path(glib::home_dir())).build();
        let Some(folder) = dialog.select_folder_future(Some(&self.window)).await.ok().and_then(|f| f.path()) else { return };
        let name = PathBuf::from(self.to.text()).file_name().map(|n| n.to_owned()).unwrap_or_default();
        self.to.set_text(&folder.join(name).to_string_lossy());
    }

    /// Late answers have an older number.
    fn next(&self) -> u32 {
        self.number.set(self.number.get() + 1);
        self.number.get()
    }

    fn read_versions(self: &Rc<Self>) {
        let (own, number, n) = (self.clone(), self.next(), self.cloud.selected() as usize);
        spawn(async move {
            let find =
                move |plan: &margib_core::backup::plan::Backup, _: &std::path::Path, _: &mut [_]| Ok(plan.targets.get(n).map(|target| stamps(plan, target)).unwrap_or_default());
            let mut found = own.safe.with_records(find).await.unwrap_or_default();
            if own.number.get() != number {
                return;
            }
            found.reverse();
            let latest = std::iter::once(t("The latest copy").to_string());
            let titles: Vec<String> = latest.chain(found.iter().map(|s| tf("Before the copy of {0}", &[&clock(moment(s).unwrap_or_default())]))).collect();
            let at = own.wanted.take().and_then(|w| found.iter().position(|s| *s == w)).map_or(0, |at| at + 1);
            own.stamps.replace(found);
            own.is_filling.set(true);
            own.version.set_model(Some(&gtk::StringList::new(&titles.iter().map(String::as_str).collect::<Vec<_>>())));
            own.version.set_selected(at as u32);
            own.is_filling.set(false);
            own.read_files();
        });
    }

    fn read_files(self: &Rc<Self>) {
        let (own, number, n) = (self.clone(), self.next(), self.cloud.selected() as usize);
        let stamp = (self.version.selected() as usize).checked_sub(1).and_then(|at| self.stamps.borrow().get(at).cloned());
        self.act.set_sensitive(false);
        self.note.set_text(t("Reading…"));
        spawn(async move {
            let find = move |plan: &margib_core::backup::plan::Backup, _: &std::path::Path, records: &mut [margib_core::www::record::Record]| {
                as_of(plan, &plan.targets[n], stamp.as_deref(), records.get(n), &Cancel::default())
            };
            let found = own.safe.with_records(find).await;
            if own.number.get() != number {
                return;
            }
            let problem = found.as_ref().err().map(ToString::to_string);
            own.list.replace(Rc::new(found.unwrap_or_default()));
            let only = own.only.take();
            let left = |list: &[Back]| list.iter().enumerate().filter(|(_, b)| !only.is_empty() && !only.contains(&b.path)).map(|(n, _)| n).collect();
            own.left.replace(left(&own.list.borrow()));
            own.fill();
            if let Some(problem) = problem {
                own.note.set_text(&problem);
            }
        });
    }

    fn fill(self: &Rc<Self>) {
        let (list, find) = (self.list.borrow().clone(), folded(self.find.text().trim()));
        let shown: Vec<usize> = (0..list.len()).filter(|n| find.is_empty() || folded(&list[*n].path.to_string_lossy()).contains(&find)).collect();
        let left = self.left.borrow();
        let make = |n: &usize| {
            let back = &list[*n];
            let change = Change { path: back.path.clone(), sign: Sign::Inside, from: None, is_untracked: false, is_partly_prepared: false, is_folder: false };
            let until = back.until.map(|at| format!("{}   ", tf("until {0}", &[&clock(at)]))).unwrap_or_default();
            File { checked: Cell::new(!left.contains(n)), note: format!("{until}{}", size_text(back.size as i64)), ..File::new(change) }
        };
        let files = shown.iter().map(make).collect();
        drop(left);
        self.shown.replace(shown);
        self.files.set(files, None);
        self.show_count();
    }

    fn chosen(&self) -> Vec<Back> {
        let left = self.left.borrow();
        self.list.borrow().iter().enumerate().filter(|(n, _)| !left.contains(n)).map(|(_, b)| b.clone()).collect()
    }

    fn show_count(&self) {
        let (left, list, shown) = (self.left.borrow(), self.list.borrow(), self.shown.borrow());
        let (count, size) = list.iter().enumerate().filter(|(n, _)| !left.contains(n)).fold((0, 0), |s, (_, b)| (s.0 + 1, s.1 + b.size));
        self.count.set_text(&tf("Chosen: {0} of {1}", &[&grouped(count), &grouped(list.len() as i64)]));
        let missing = shown.iter().filter(|n| left.contains(n)).count();
        self.is_filling.set(true);
        self.all.set_active(!shown.is_empty() && missing == 0);
        self.all.set_inconsistent(missing > 0 && missing < shown.len());
        self.is_filling.set(false);
        let plan = self.safe.plan.borrow();
        let is_loaded = plan.targets.get(self.cloud.selected() as usize).is_some_and(App::is_downloaded);
        let size = size_text(size as i64);
        self.note.set_text(&if is_loaded { tf("Up to {0} will be downloaded from the account.", &[&size]) } else { size });
        self.act.set_sensitive(count > 0);
    }

    async fn restore(self: &Rc<Self>) {
        let files = self.chosen();
        let to = self.app.full_path(self.app.active(), &self.to.text());
        if !self.app.unlock(&self.safe, &self.window).await {
            return;
        }
        let password = self.safe.password();
        let place = to.clone();
        self.window.close();
        let done = self.app.work(t("Restore"), t("Restoring…"), move |cancel| restore(&files, &place, password.as_deref(), cancel)).await;
        let Some(problems) = done else { return };
        if !problems.is_empty() {
            let list: Vec<String> = problems.iter().map(|(path, why)| format!("{}: {why}", path.display())).collect();
            dialogs::info(&self.app.window, &tf("Not restored: {0}", &[&grouped(list.len() as i64)]), &list_of_problems(&list));
        }
        self.app.navigate(self.app.active(), &to);
        self.app.window.present();
    }
}
