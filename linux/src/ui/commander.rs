//! "Moving from Total Commander…": favourite folders and servers from its settings, and its keys. Its files are only read.

use super::commands::show_keys;
use super::pack::segments;
use super::style::{blocking, spawn};
use super::table::{Row, Table, column};
use super::tools::{bottom, button, close_button, wide_frame};
use super::{App, dialogs, help, label};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::commander::{self, Favourite};
use margib_core::sites::{self, Site};
use margib_core::text::{language, t, tf};
use margib_core::{places, store};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;

/// Both files usually lie in one folder
const FILES: [&str; 2] = ["wincmd.ini", "wcx_ftp.ini"];
/// Sections with folders and with servers
const SECTIONS: [&str; 2] = ["dirmenu", "connections"];
/// Code pages, each with the languages that use it
const PAGES: [(&str, &str); 6] =
    [("CP1252", "English, Deutsch, Français…"), ("CP1250", "Polski, Čeština"), ("CP1251", "Українська"), ("CP932", "日本語"), ("GB18030", "中文"), ("CP949", "한국어")];

/// What was found, in the order of the lists.
#[derive(Default)]
struct Found {
    /// Each with its place on this computer, when there is one
    folders: Vec<(Favourite, Option<PathBuf>)>,
    left_out: Vec<String>,
    sites: Vec<Site>,
    has_folder: Vec<bool>,
    has_site: Vec<bool>,
}

struct Moving {
    app: Rc<App>,
    window: gtk::Window,
    content: gtk::Box,
    /// The files as they are, with folders and with servers
    files: RefCell<[Vec<u8>; 2]>,
    page: Cell<usize>,
    found: RefCell<Found>,
    /// What shall come over, by the rows of the lists
    chosen: [RefCell<Vec<bool>>; 2],
    about: gtk::Label,
    problem: gtk::Label,
    parts: [Part; 2],
    accept: gtk::Button,
    /// The second one is for the keys of Total Commander
    keys: Vec<gtk::ToggleButton>,
}

/// A line with a box to check.
struct Part {
    line: gtk::Box,
    check: gtk::CheckButton,
    title: gtk::Label,
    note: gtk::Label,
    show: gtk::Button,
}

impl Part {
    fn new() -> Self {
        let (title, note) = (label("", "name"), dialogs::text(""));
        note.add_css_class("small");
        let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).margin_start(6).build();
        words.append(&title);
        words.append(&note);
        let check = gtk::CheckButton::builder().child(&words).hexpand(true).build();
        let show = gtk::Button::builder().label(t("Show List")).css_classes(["button"]).valign(gtk::Align::Center).build();
        let line = gtk::Box::builder().spacing(12).visible(false).build();
        line.append(&check);
        line.append(&show);
        Part { line, check, title, note, show }
    }
}

/// Reads what the files say and looks which folders are here. Asks attached disks.
fn look(files: &[Vec<u8>; 2], page: &str) -> Found {
    let (folders, left_out) = commander::favourites(&commander::text_of(&files[0], page), &[]);
    let disks = commander::disks();
    let folders: Vec<_> = folders.into_iter().map(|f| (commander::attached(&f.path, &disks), f)).map(|(here, f)| (f, here)).collect();
    let sites = commander::servers(&commander::text_of(&files[1], page));
    let (bookmarks, mut known) = (store::bookmarks(), sites::load());
    let has_folder = folders.iter().map(|(_, here)| here.as_ref().is_some_and(|p| bookmarks.contains(p))).collect();
    let has_site = sites.iter().map(|s| commander::add_servers(&mut known, vec![s.clone()]) == 0).collect();
    Found { folders, left_out, sites, has_folder, has_site }
}

pub fn show(app: &Rc<App>) {
    let title = t("Moving from Total Commander…").trim_end_matches('…');
    let (window, content) = dialogs::frame(&app.window, title, 620.min(app.screen().width() - 60));
    window.set_modal(true);
    let about = dialogs::text(t("Choose the file wincmd.ini from the computer with Windows. The program only reads it."));
    about.set_hexpand(true);
    let choose = gtk::Button::builder().label(t("Choose File…")).css_classes(["button"]).valign(gtk::Align::Center).build();
    let first = gtk::Box::builder().spacing(12).build();
    first.append(&about);
    first.append(&choose);
    let problem = dialogs::text("");
    problem.add_css_class("problem");
    problem.set_visible(false);
    let parts = [Part::new(), Part::new()];
    content.append(&first);
    content.append(&problem);
    parts.iter().for_each(|p| content.append(&p.line));

    content.append(&label(t("Keyboard Shortcuts"), "small"));
    let (line, keys) = segments(t("Keyboard Shortcuts"), &["MarGib Files", t("As in Total Commander")], app.options().commander_keys.into());
    content.append(&line);
    let changes = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).css_classes(["outcome"]).build();
    let own = ["Ctrl+D", "Ctrl+L", "Space"].map(show_keys);
    changes.append(&dialogs::text(&tf("Only these change: {0} favourite folders, {1} folder sizes, {2} selects a file.", &[&own[0], &own[1], &own[2]])));
    let both = ["Alt+F9", "Shift+F6", "Ctrl+M", "Alt+↓"].map(show_keys).join(", ");
    let note = dialogs::text(&tf("{0} work in both.", &[&both]));
    note.add_css_class("small");
    changes.append(&note);
    content.append(&changes);

    let guide = {
        let app = app.clone();
        button(t("What is elsewhere? A short guide"), "link", move || help::show(&app, Some("commander")))
    };
    let not_now = {
        let window = window.downgrade();
        button(t("Not Now"), "button", move || window.upgrade().into_iter().for_each(|w| w.close()))
    };
    let accept = gtk::Button::builder().label(t("Bring Over")).css_classes(["primary"]).sensitive(false).build();
    let last = gtk::Box::builder().spacing(8).margin_top(4).build();
    guide.set_halign(gtk::Align::Start);
    guide.set_hexpand(true);
    [&guide, &not_now, &accept].iter().for_each(|b| last.append(*b));
    content.append(&last);
    window.set_default_widget(Some(&accept));

    let page = PAGES.iter().position(|p| p.0 == commander::page_of(language())).unwrap_or(0);
    let own = Rc::new(Moving {
        app: app.clone(),
        window: window.clone(),
        content,
        files: Default::default(),
        page: page.into(),
        found: Default::default(),
        chosen: Default::default(),
        about,
        problem,
        parts,
        accept,
        keys,
    });
    let weak = Rc::downgrade(&own);
    choose.connect_clicked(move |_| weak.upgrade().into_iter().for_each(|own| own.choose()));
    for n in 0..2 {
        let weak = Rc::downgrade(&own);
        own.parts[n].show.connect_clicked(move |_| weak.upgrade().into_iter().for_each(|own| own.show_list(n)));
        let weak = Rc::downgrade(&own);
        own.parts[n].check.connect_toggled(move |_| weak.upgrade().into_iter().for_each(|own| own.check()));
    }
    let weak = Rc::downgrade(&own);
    own.keys[1].connect_toggled(move |_| weak.upgrade().into_iter().for_each(|own| own.check()));
    let weak = Rc::downgrade(&own);
    own.accept.connect_clicked(move |_| weak.upgrade().into_iter().for_each(|own| own.bring()));
    window.present();
    choose.grab_focus();
    // The window keeps what belongs to it until it closes
    let own = Cell::new(Some(own));
    window.connect_close_request(move |_| {
        own.take();
        glib::Propagation::Proceed
    });
}

impl Moving {
    fn choose(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move {
            let filter = gtk::FileFilter::new();
            filter.set_name(Some("*.ini"));
            filter.add_suffix("ini");
            let filters: gio::ListStore = [filter].into_iter().collect();
            let dialog = gtk::FileDialog::builder().title(t("Choose File…").trim_end_matches('…')).filters(&filters).build();
            let Some(path) = dialog.open_future(Some(&own.window)).await.ok().and_then(|f| f.path()) else { return };
            let file = path.clone();
            let read = blocking(move || {
                let bytes = commander::read(&file)?;
                // The other file next to it, in whatever letters
                let is_other = |name: &str| FILES.iter().any(|f| f.eq_ignore_ascii_case(name)) && file.file_name().is_none_or(|own| own != name);
                let near = file.parent().and_then(|p| p.read_dir().ok()).into_iter().flatten().flatten();
                let other = near.map(|e| e.path()).find(|p| p.file_name().and_then(|n| n.to_str()).is_some_and(is_other));
                Ok::<_, margib_core::Error>((bytes, other.and_then(|p| commander::read(&p).ok())))
            });
            match read.await {
                Ok(Ok((bytes, other))) => own.take(path, bytes, other).await,
                Ok(Err(e)) => own.tell(&e.to_string()),
                Err(_) => {}
            }
        });
    }

    fn tell(&self, problem: &str) {
        self.problem.set_text(problem);
        self.problem.set_visible(!problem.is_empty());
        self.problem.announce(problem, gtk::AccessibleAnnouncementPriority::Medium);
    }

    async fn take(self: &Rc<Self>, path: PathBuf, bytes: Vec<u8>, other: Option<Vec<u8>>) {
        let (mut elsewhere, mut is_any) = (None, false);
        // What the user has chosen goes before the file that only lies next to it
        for bytes in other.into_iter().chain([bytes]) {
            let text = commander::text_of(&bytes, PAGES[self.page.get()].0);
            for (n, section) in SECTIONS.into_iter().enumerate() {
                if let Some(file) = commander::redirect(&text, section) {
                    elsewhere = Some(file);
                } else if commander::has(&text, section) {
                    self.files.borrow_mut()[n] = bytes.clone();
                    is_any = true;
                }
            }
        }
        self.tell(&match elsewhere {
            Some(file) => tf("These settings are in the file {0}. Choose it as well.", &[&file]),
            None if !is_any => t("This file has no folders and no servers of Total Commander.").into(),
            None => String::new(),
        });
        if is_any {
            self.about.set_text(&tf("Settings: {0}. The program only reads them.", &[&path.display()]));
            self.look().await;
        }
    }

    async fn look(self: &Rc<Self>) {
        let (files, page) = (self.files.borrow().clone(), PAGES[self.page.get()].0);
        let Ok(found) = blocking(move || look(&files, page)).await else { return };
        let fresh =
            [found.folders.iter().zip(&found.has_folder).map(|((_, here), has)| here.is_some() && !has).collect::<Vec<_>>(), found.has_site.iter().map(|has| !has).collect()];
        self.found.replace(found);
        for (chosen, fresh) in self.chosen.iter().zip(fresh) {
            // Other letters change only names
            if chosen.borrow().len() != fresh.len() {
                chosen.replace(fresh);
            }
        }
        for n in 0..2 {
            self.show_part(n);
        }
        self.check();
    }

    fn show_part(&self, n: usize) {
        let found = self.found.borrow();
        let (part, count) = (&self.parts[n], self.chosen[n].borrow().iter().filter(|c| **c).count());
        let (title, note, all) = if n == 0 {
            let away = found.folders.iter().filter(|f| f.1.is_none()).count();
            let note = if away == 0 { t("With submenus and letters.").into() } else { tf("Only on the computer with Windows, so left out here: {0}", &[&away]) };
            (t("Favourite folders"), note, found.folders.len() + found.left_out.len())
        } else {
            (t("FTP servers"), t("Address, account and folder. You will enter passwords once, at the first connection.").into(), found.sites.len())
        };
        part.title.set_text(&format!("{title} ({count})"));
        part.note.set_text(&note);
        part.check.update_property(&[gtk::accessible::Property::Label(&format!("{title} ({count})")), gtk::accessible::Property::Description(&note)]);
        part.line.set_visible(all > 0);
        part.check.set_sensitive(count > 0);
        part.check.set_active(count > 0);
    }

    fn is_wanted(&self, n: usize) -> bool {
        self.parts[n].check.is_active() && self.chosen[n].borrow().contains(&true)
    }

    fn check(&self) {
        let has_other_keys = self.keys[1].is_active() != self.app.options().commander_keys;
        self.accept.set_sensitive(has_other_keys || self.is_wanted(0) || self.is_wanted(1));
    }

    fn rows(&self, n: usize) -> Vec<Row> {
        let found = self.found.borrow();
        if n == 1 {
            let state = |site: &Site, has: bool| {
                t(if has {
                    "already here"
                } else if site.protocol == "FTP" {
                    "without encryption"
                } else {
                    ""
                })
            };
            return found.sites.iter().zip(&found.has_site).map(|(s, has)| vec![s.name.as_str().into(), s.uri(), state(s, *has).into()].into_iter().collect()).collect();
        }
        let folders = found.folders.iter().zip(&found.has_folder).map(|((f, here), has)| {
            let state = match here {
                _ if *has => t("already here").into(),
                Some(path) => path.display().to_string(),
                None => t("only in Windows").into(),
            };
            vec![f.letter.map_or(f.name.clone(), |l| format!("{} ({l})", f.name)), f.path.clone(), state]
        });
        let left_out = found.left_out.iter().map(|name| vec![name.clone(), String::new(), t("not a folder").into()]);
        folders.chain(left_out).map(|row| row.into_iter().collect()).collect()
    }

    fn show_list(self: &Rc<Self>, n: usize) {
        let title = t(if n == 0 { "Favourite folders" } else { "FTP servers" });
        let (window, content) = wide_frame(&self.app, title, 760, 480);
        window.set_transient_for(Some(&self.window));
        window.set_modal(true);
        let names = if n == 0 { ["Name", "In Windows", "Here"] } else { ["Name", "Address", ""] };
        let table = Table::new(title, &[column(t(names[0]), 230), column(t(names[1]), 0), column(if n == 0 { t(names[2]) } else { "" }, 200)], true);
        let (own, weak) = (self.clone(), Rc::downgrade(self));
        let can_come = move |row: usize| {
            let found = own.found.borrow();
            if n == 0 { found.folders.get(row).is_some_and(|f| f.1.is_some()) && !found.has_folder[row] } else { found.has_site.get(row) == Some(&false) }
        };
        table.add_checks(self.chosen[n].borrow().clone(), can_come, move |checked| {
            if let Some(own) = weak.upgrade() {
                own.chosen[n].replace(checked.to_vec());
                own.show_part(n);
                own.check();
            }
        });
        table.set(self.rows(n));
        content.append(&table.root);
        // Files in Unicode say so themselves, the others do not say what they are in
        let pages = gtk::DropDown::from_strings(&PAGES.map(|p| p.1));
        pages.set_selected(self.page.get() as u32);
        pages.update_property(&[gtk::accessible::Property::Label(t("Letters look wrong? The file is in:"))]);
        let last = bottom(&label(t("Letters look wrong? The file is in:"), "small"), &[&close_button(&window)]);
        last.insert_child_after(&pages, last.first_child().as_ref());
        content.append(&last);
        let (own, shown) = (self.clone(), table.clone());
        pages.connect_selected_notify(move |pages| {
            own.page.set(pages.selected() as usize);
            let (own, shown) = (own.clone(), shown.clone());
            spawn(async move {
                own.look().await;
                shown.set(own.rows(n));
            });
        });
        window.present();
        table.focus();
    }

    fn bring(self: &Rc<Self>) {
        let on = self.keys[1].is_active();
        self.app.change(|o| o.commander_keys = on);
        let wanted = |n: usize| if self.is_wanted(n) { self.chosen[n].borrow().clone() } else { Vec::new() };
        let found = self.found.borrow();
        let folders: Vec<_> = found.folders.iter().zip(wanted(0)).filter(|(_, on)| *on).filter_map(|((f, here), _)| Some((f.clone(), here.clone()?))).collect();
        let servers: Vec<_> = found.sites.iter().zip(wanted(1)).filter(|(_, on)| *on).map(|(s, _)| s.clone()).collect();
        if folders.is_empty() && servers.is_empty() {
            return self.window.close();
        }
        self.accept.set_sensitive(false);
        let own = self.clone();
        spawn(async move {
            if let Ok((counts, before)) = blocking(move || add(folders, servers)).await {
                own.app.show_places_again();
                own.show_result(counts, before);
            }
        });
    }

    /// The same window tells what came over, and can take it back.
    fn show_result(self: &Rc<Self>, counts: (usize, usize), before: Before) {
        while let Some(child) = self.content.first_child() {
            self.content.remove(&child);
        }
        let words = tf("Added bookmarks: {0}, servers: {1}", &[&counts.0, &counts.1]);
        self.content.append(&dialogs::text(&words));
        let undo = gtk::Button::builder().label(t("Undo")).css_classes(["button"]).build();
        let close = close_button(&self.window);
        let own = Rc::downgrade(self);
        let before = Cell::new(Some(before));
        undo.connect_clicked(move |_| {
            let (Some(own), Some(before)) = (own.upgrade(), before.take()) else { return };
            spawn(async move {
                let _ = blocking(move || take_back(before)).await;
                own.app.show_places_again();
                own.window.close();
            });
        });
        self.content.append(&bottom(&label("", "small"), &[&undo, &close]));
        self.window.set_default_widget(Some(&close));
        close.grab_focus();
        self.content.announce(&words, gtk::AccessibleAnnouncementPriority::Medium);
    }
}

struct Before {
    bookmarks: Vec<PathBuf>,
    sites: Vec<Site>,
}

/// Everything at once, and how many came. Writes files.
fn add(folders: Vec<(Favourite, PathBuf)>, servers: Vec<Site>) -> ((usize, usize), Before) {
    let before = Before { bookmarks: store::bookmarks(), sites: sites::load() };
    let (mut bookmarks, mut labels) = (before.bookmarks.clone(), places::labels());
    let known = labels.len();
    for (favourite, path) in folders {
        if bookmarks.contains(&path) {
            continue;
        }
        // A letter that is taken stays where it is
        let letter = favourite.letter.filter(|l| labels.iter().all(|other| other.letter != Some(*l)));
        labels.push(places::Label { path: path.clone(), name: favourite.name, letter });
        bookmarks.push(path);
    }
    let mut sites = before.sites.clone();
    let count = commander::add_servers(&mut sites, servers);
    let counts = (bookmarks.len() - before.bookmarks.len(), count);
    if counts.0 > 0 {
        store::set_bookmarks(bookmarks);
        places::set_labels(labels.split_off(known));
    }
    if counts.1 > 0 {
        sites::save(&sites);
    }
    (counts, before)
}

fn take_back(before: Before) {
    store::set_bookmarks(before.bookmarks);
    // Names without a bookmark go away
    places::set_labels(Vec::new());
    sites::save(&before.sites);
}
