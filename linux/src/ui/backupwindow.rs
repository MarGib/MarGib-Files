//! The preview of a backup: what would be copied to which cloud, what needs a decision, and the earlier versions.

use super::backup::Safe;
use super::files::{File, Files};
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{background, icon_color, spawn};
use super::tools::{button, list_of_problems};
use super::website::clock;
use super::{App, dialogs, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, glib, pango};
use margib_core::backup::copy::{Task, chosen};
use margib_core::backup::look::{Group, Line, Look, leave, word};
use margib_core::backup::plan::When;
use margib_core::backup::versions::{Old, free, is_loaded, old};
use margib_core::git::status::{Change, Sign};
use margib_core::names::{grouped, now, size_text};
use margib_core::text::{t, tf};
use margib_core::www::compare::State;
use margib_core::www::skip::Skip;
use margib_core::{Cancel, crypt, disks};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Page {
    Of(Group),
    Versions,
    LeftOut,
}

/// The page, its symbol, its name and the color of its number
const PAGES: [(Page, &str, &str, &str); 6] = [
    (Page::Of(Group::ToCopy), "gitPush", "To Copy", ""),
    (Page::Of(Group::ChangedThere), "warning", "Changed There", "bad"),
    (Page::Of(Group::DeletedHere), "moveToTrash", "Deleted Here", "quiet"),
    (Page::Of(Group::OnlyThere), "cloud", "Only in the Cloud", "quiet"),
    (Page::Versions, "gitHistory", "Earlier Versions", "quiet"),
    (Page::LeftOut, "filter", "Left Out", "quiet"),
];

/// Earlier versions older than this can be deleted
const MONTH: i64 = 30 * 86_400;
/// Larger files are not shown next to each other
const TEXT: u64 = 2_000_000;
/// With more clouds only a sign has room
const WORDS: usize = 4;

/// The earlier versions of all clouds, each with the number of its cloud.
type Versions = Vec<(usize, Old)>;

pub struct BackupWindow {
    app: Rc<App>,
    pub safe: Rc<Safe>,
    pub window: gtk::Window,
    name: gtk::Label,
    pill: gtk::Label,
    check: gtk::Button,
    warning: gtk::Box,
    warning_text: gtk::Label,
    answers: [gtk::Button; 2],
    ways: Vec<(gtk::ToggleButton, gtk::Label)>,
    page: Cell<Page>,
    states: gtk::Box,
    about: gtk::Label,
    all: gtk::CheckButton,
    count: gtk::Label,
    titles: gtk::Box,
    files: Rc<Files>,
    empty: gtk::Label,
    middle: gtk::Stack,
    totals: gtk::Label,
    note: gtk::Label,
    acts: [gtk::Button; 3],
    lines: RefCell<Vec<Line>>,
    versions: RefCell<Option<Versions>>,
    decided: RefCell<HashMap<PathBuf, bool>>,
    is_filling: Cell<bool>,
}

fn change(path: &Path, sign: Sign) -> Change {
    Change { path: path.into(), sign, from: None, is_untracked: false, is_partly_prepared: false, is_folder: false }
}

/// The sign and the word for a file in one cloud.
fn cell(found: &Look, line: &Line, n: usize) -> (String, &'static str) {
    let Some(state) = line.each.get(n).and_then(Option::as_ref).map(|c| c.state) else {
        let is_refused = found.refused.iter().any(|(at, path)| *at == n && *path == line.shown);
        return match &found.waits[n] {
            _ if is_refused => (format!("! {}", t("name not accepted")), "bad"),
            Some(_) => (format!("– {}", t("waits")), "dim"),
            None => ("–".into(), "dim"),
        };
    };
    let (sign, class) = match state {
        State::Same | State::Nowhere => ("✓", "good"),
        State::New | State::Changed => ("↑", "warn"),
        State::DeletedHere => ("×", "dim"),
        State::OnlyThere => ("•", "dim"),
        _ => ("!", "bad"),
    };
    (format!("{sign} {}", word(state)), class)
}

fn wrapped(class: &str) -> gtk::Label {
    gtk::Label::builder().xalign(0.0).wrap(true).wrap_mode(pango::WrapMode::WordChar).css_classes([class]).build()
}

impl BackupWindow {
    fn build(app: &Rc<App>, safe: &Rc<Safe>) -> Rc<Self> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, &tf("Backup “{0}”", &[&safe.plan.borrow().name]), 1120.min(screen.width() - 40));
        window.set_default_height(700.min(screen.height() - 70));
        window.set_resizable(true);
        window.set_size_request(820, 540);
        dialogs::stand_alone(&window);
        window.set_application(app.window.application().as_ref());
        window.add_css_class("git");
        body.set_spacing(8);
        let make = |class: &str| button("", class, || ());
        let mut ways: Vec<(gtk::ToggleButton, gtk::Label)> = Vec::new();
        for (_, symbol, title, class) in PAGES {
            let line = gtk::Box::builder().spacing(10).build();
            line.append(&Icon::new(symbol, 15));
            line.append(&gtk::Label::builder().label(t(title)).xalign(0.0).hexpand(true).ellipsize(pango::EllipsizeMode::End).build());
            let count = label("", "waycount");
            if !class.is_empty() {
                count.add_css_class(class);
            }
            line.append(&count);
            let way = gtk::ToggleButton::builder().child(&line).css_classes(["way"]).build();
            way.set_group(ways.first().map(|w| &w.0));
            ways.push((way, count));
        }
        let own = Rc::new(BackupWindow {
            app: app.clone(),
            safe: safe.clone(),
            window,
            name: label("", "repotitle"),
            pill: label("", "pill"),
            check: make("button"),
            warning: gtk::Box::builder().spacing(10).css_classes(["webwarning"]).visible(false).build(),
            warning_text: gtk::Label::builder().xalign(0.0).wrap(true).hexpand(true).build(),
            answers: [make("button"), make("button")],
            ways,
            page: Cell::new(PAGES[0].0),
            states: gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).css_classes(["cloudstates"]).build(),
            about: wrapped("small"),
            all: gtk::CheckButton::new(),
            count: label("", "dim"),
            titles: gtk::Box::new(gtk::Orientation::Horizontal, 0),
            files: Files::new(t("Files"), true),
            empty: gtk::Label::builder().wrap(true).justify(gtk::Justification::Center).css_classes(["note"]).build(),
            middle: gtk::Stack::builder().vexpand(true).build(),
            totals: wrapped(""),
            note: wrapped("small"),
            acts: [make("primary"), make("button"), make("button")],
            lines: Default::default(),
            versions: Default::default(),
            decided: Default::default(),
            is_filling: Default::default(),
        });
        own.files.hides_signs.set(true);
        own.lay_out(&body);
        own.connect();
        own
    }

    fn lay_out(self: &Rc<Self>, body: &gtk::Box) {
        let head = gtk::Box::builder().spacing(10).build();
        let icon = Icon::new("backup", 20);
        icon.set_color(icon_color("color", 0x4ade80));
        icon.set_margin_start(4);
        head.append(&icon);
        self.name.set_ellipsize(pango::EllipsizeMode::End);
        head.append(&self.name);
        self.pill.set_valign(gtk::Align::Center);
        head.append(&self.pill);
        head.append(&gtk::Box::builder().hexpand(true).build());
        head.append(&self.check);
        let own = Rc::downgrade(self);
        head.append(&button(t("Restore…"), "button", move || {
            if let Some(own) = own.upgrade() {
                own.restore();
            }
        }));
        let more = gtk::Button::builder().child(&Icon::new("more", 16)).css_classes(["button"]).build();
        set_tip(&more, t("More"));
        let own = Rc::downgrade(self);
        more.connect_clicked(move |more| {
            if let Some(own) = own.upgrade() {
                menu::popup(&own.app, more, None, own.more());
            }
        });
        head.append(&more);
        body.append(&head);
        self.warning.append(&self.warning_text);
        for answer in &self.answers {
            answer.set_valign(gtk::Align::Center);
            self.warning.append(answer);
        }
        body.append(&self.warning);

        let left =
            gtk::Box::builder().orientation(gtk::Orientation::Vertical).width_request(236).hexpand(false).css_classes(["card", "gitside"]).overflow(gtk::Overflow::Hidden).build();
        for (n, (way, _)) in self.ways.iter().enumerate() {
            if n == 4 {
                left.append(&gtk::Separator::builder().css_classes(["rule"]).build());
            }
            set_tip(way, &format!("{}   Ctrl+{}", t(PAGES[n].2), n + 1));
            left.append(way);
        }
        left.append(&gtk::Separator::builder().css_classes(["rule"]).build());
        let states = gtk::ScrolledWindow::builder().child(&self.states).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build();
        left.append(&states);
        self.about.set_max_width_chars(20);
        left.append(&self.about);

        let middle = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).css_classes(["card", "changes"]).overflow(gtk::Overflow::Hidden).build();
        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        top.append(&self.all);
        self.all.update_property(&[gtk::accessible::Property::Label(t("Select All"))]);
        self.count.set_hexpand(true);
        top.append(&self.count);
        top.append(&self.titles);
        middle.append(&top);
        self.middle.add_child(&self.files.root);
        self.middle.add_child(&self.empty);
        middle.append(&self.middle);
        middle.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        let below = gtk::Box::builder().spacing(8).css_classes(["describe"]).build();
        let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).hexpand(true).valign(gtk::Align::Center).build();
        words.append(&self.totals);
        words.append(&self.note);
        below.append(&words);
        for act in self.acts.iter().rev() {
            act.set_valign(gtk::Align::Center);
            below.append(act);
        }
        middle.append(&below);
        let both = gtk::Box::builder().spacing(8).vexpand(true).build();
        both.append(&left);
        both.append(&middle);
        body.append(&both);
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<BackupWindow>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        let click = |button: &gtk::Button, run: fn(&Rc<BackupWindow>)| {
            let run = on(run);
            button.connect_clicked(move |_| run());
        };
        click(&self.check, |w| if w.safe.is_looking() { w.safe.stop_looking() } else { w.look() });
        click(&self.answers[0], |w| w.answer(true));
        click(&self.answers[1], |w| w.answer(false));
        click(&self.acts[0], |w| w.act(0));
        click(&self.acts[1], |w| w.act(1));
        click(&self.acts[2], |w| w.act(2));
        for (n, (way, _)) in self.ways.iter().enumerate() {
            let own = Rc::downgrade(self);
            way.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    own.go_to(PAGES[n].0);
                }
            });
        }
        self.files.on_select(on(|w| w.show_acts()));
        self.files.on_check(on(|w| {
            let mut decided = w.decided.borrow_mut();
            for (file, line) in w.files.list.borrow().iter().zip(w.lines.borrow().iter()) {
                decided.insert(line.path.clone(), file.checked.get());
            }
            drop(decided);
            w.show_count();
        }));
        let own = Rc::downgrade(self);
        self.files.on_menu(move |widget, at| {
            if let Some(own) = own.upgrade() {
                own.show_file_menu(widget, at);
            }
        });
        let differ = on(|w| w.show_beside());
        self.files.view.connect_activate(move |_, _| differ());
        let own = Rc::downgrade(self);
        self.all.connect_toggled(move |all| {
            if let Some(own) = own.upgrade().filter(|w| !w.is_filling.get()) {
                own.files.check_all(all.is_active());
            }
        });
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, code, state| {
            let Some(own) = own.upgrade() else { return glib::Propagation::Proceed };
            let ctrl = state.contains(gdk::ModifierType::CONTROL_MASK);
            let page = |n: usize| {
                if own.ways[n].0.is_visible() {
                    own.go_to(PAGES[n].0);
                }
            };
            match super::commands::plain_key(key, code) {
                gdk::Key::Return if ctrl => own.act(0),
                gdk::Key::w if ctrl => own.window.close(),
                gdk::Key::_1 if ctrl => page(0),
                gdk::Key::_2 if ctrl => page(1),
                gdk::Key::_3 if ctrl => page(2),
                gdk::Key::_4 if ctrl => page(3),
                gdk::Key::_5 if ctrl => page(4),
                gdk::Key::_6 if ctrl => page(5),
                gdk::Key::F5 => own.look(),
                gdk::Key::Escape if own.safe.is_looking() => own.safe.stop_looking(),
                gdk::Key::Escape => own.window.close(),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.window.add_controller(keys);
        let own = self.clone();
        self.window.connect_close_request(move |_| {
            own.app.safes.windows.borrow_mut().retain(|w| !Rc::ptr_eq(w, &own));
            glib::Propagation::Proceed
        });
    }

    fn look(self: &Rc<Self>) {
        let own = self.clone();
        self.versions.take();
        spawn(async move {
            if own.app.check_backup(&own.safe).await.is_some() && own.page.get() == Page::Versions {
                own.find_versions();
            }
        });
    }

    fn go_to(self: &Rc<Self>, page: Page) {
        self.page.set(page);
        if let Some(n) = PAGES.iter().position(|p| p.0 == page) {
            self.ways[n].0.set_active(true);
        }
        if page == Page::Versions && self.versions.borrow().is_none() {
            self.find_versions();
        }
        self.show();
        self.files.view.grab_focus();
    }

    /// What was replaced or deleted before, in every cloud.
    fn find_versions(self: &Rc<Self>) {
        let (own, plan) = (self.clone(), self.safe.plan.borrow().clone());
        spawn(async move {
            let find = move || {
                let list = plan.targets.iter().enumerate().flat_map(|(n, target)| old(&plan, target, &Cancel::default()).unwrap_or_default().into_iter().map(move |o| (n, o)));
                let mut list: Versions = list.collect();
                list.sort_by(|a, b| b.1.stamp.cmp(&a.1.stamp).then(a.0.cmp(&b.0)));
                list
            };
            let found = background(find).await;
            own.versions.replace(Some(found));
            own.show();
        });
    }

    // ── What is shown ──

    /// Everything, from what is known now.
    pub fn show(self: &Rc<Self>) {
        let found = self.safe.look.borrow().clone();
        self.show_head(found.as_deref());
        self.show_about();
        for ((page, ..), (way, count)) in PAGES.iter().zip(&self.ways) {
            let n = match (page, &found) {
                (Page::Of(group), Some(found)) => found.count(*group),
                (Page::LeftOut, Some(found)) => found.skipped.len() + found.closed.len() + found.odd.len() + found.refused.len(),
                (Page::Versions, _) => self.versions.borrow().as_ref().map_or(0, Vec::len),
                _ => 0,
            };
            count.set_text(&if n > 0 { grouped(n as i64) } else { String::new() });
            way.set_visible(n > 0 || matches!(page, Page::Of(Group::ToCopy) | Page::Versions) || *page == self.page.get());
        }
        self.fill(found.as_deref());
    }

    fn show_head(&self, found: Option<&Look>) {
        let plan = self.safe.plan.borrow();
        self.name.set_text(&plan.name);
        self.pill.set_text(if plan.is_paused {
            t("Paused")
        } else {
            t(match plan.when {
                When::ByHand => "By hand",
                When::Daily => "Every day",
                When::AfterChanges => "After changes",
            })
        });
        self.check.set_label(if self.safe.is_looking() { t("Cancel") } else { t("Check the Clouds") });
        self.check.set_sensitive(!self.safe.is_running());
        let problem = self.safe.problem.borrow().clone();
        let alarm = found.and_then(|f| f.alarm.as_ref()).map(|a| a.text());
        let secrets = found.map(|f| &f.secrets).filter(|s| !s.is_empty());
        let asks = problem.is_none() && alarm.is_none() && secrets.is_some();
        let text = problem.or(alarm).or_else(|| {
            let names: Vec<String> = secrets?.iter().take(3).map(|p| p.file_name().unwrap_or_default().to_string_lossy().into_owned()).collect();
            let more = secrets?.len() - names.len();
            let names = names.join(", ") + &if more > 0 { format!(" + {}", grouped(more as i64)) } else { String::new() };
            let last = if plan.is_encrypted() { t("In the cloud they will be encrypted.") } else { t("In the cloud everybody who gets into the account could read them.") };
            Some(format!("{} {last}", tf("These files may hold passwords: {0}.", &[&names])))
        });
        let text = text.or_else(|| {
            let states = (0..plan.targets.len()).map(|n| (n, self.app.standing(&self.safe, n))).filter(|(_, s)| s.class == "bad");
            let mut lines: Vec<String> = states.map(|(n, s)| format!("{}: {}", plan.targets[n].name, s.about)).collect();
            lines.dedup();
            (!lines.is_empty()).then(|| lines.join("\n"))
        });
        self.warning.set_visible(text.is_some());
        self.warning_text.set_text(&text.unwrap_or_default());
        self.answers.iter().zip(["Copy Them", "Leave Them Out"]).for_each(|(answer, title)| {
            answer.set_visible(asks);
            answer.set_label(t(title));
        });
    }

    /// The clouds with their states, and the last lines below them.
    pub fn show_about(&self) {
        while let Some(child) = self.states.first_child() {
            self.states.remove(&child);
        }
        let plan = self.safe.plan.borrow().clone();
        for (n, target) in plan.targets.iter().enumerate() {
            let state = self.app.standing(&self.safe, n);
            let line = gtk::Box::builder().spacing(7).build();
            line.append(&Icon::new("cloud", 14));
            let name = label(&target.name, "");
            name.set_hexpand(true);
            name.set_ellipsize(pango::EllipsizeMode::End);
            line.append(&name);
            self.states.append(&line);
            let word = wrapped(state.class);
            word.add_css_class("tiny");
            word.set_text(&state.word);
            word.set_margin_start(21);
            word.set_margin_bottom(3);
            word.set_tooltip_text(Some(&state.about).filter(|a| !a.is_empty()).map(|a| a.as_str()));
            self.states.append(&word);
        }
        let mut lines = Vec::new();
        if let Some(found) = &*self.safe.look.borrow() {
            lines.push(tf("Files without changes: {0}", &[&grouped(found.same as i64)]));
            if found.links > 0 {
                lines.push(tf("Links that are not copied: {0}", &[&grouped(found.links as i64)]));
            }
        }
        let last = self.app.diary().borrow().last(&plan);
        if last > 0 {
            lines.push(tf("Last copy: {0}", &[&clock(last)]));
        }
        self.about.set_text(&lines.join("\n"));
    }

    fn fill(self: &Rc<Self>, found: Option<&Look>) {
        let page = self.page.get();
        let plan = self.safe.plan.borrow().clone();
        let names: Vec<&str> = plan.targets.iter().map(|t| t.name.as_str()).collect();
        let width = if names.len() <= WORDS { 122 } else { 26 };
        self.files.each_width.set(width);
        while let Some(child) = self.titles.first_child() {
            self.titles.remove(&child);
        }
        let mut list = Vec::new();
        let mut lines = Vec::new();
        match (page, found) {
            (Page::Of(group), Some(found)) => {
                for name in names {
                    let short = if width < 60 { name.chars().next().map(String::from).unwrap_or_default() } else { name.into() };
                    let title =
                        gtk::Label::builder().label(short).xalign(0.0).ellipsize(pango::EllipsizeMode::End).max_width_chars(1).width_request(width).css_classes(["dim"]).build();
                    title.set_tooltip_text(Some(name));
                    self.titles.append(&title);
                }
                lines.extend(found.lines.iter().filter(|l| l.group() == group).cloned());
                let decided = self.decided.borrow();
                for line in &lines {
                    let waits = found.secrets.contains(&line.shown);
                    list.push(File {
                        checked: Cell::new(!waits && decided.get(&line.path).copied().unwrap_or(group == Group::ToCopy)),
                        note: size_text(line.size() as i64),
                        is_told: true,
                        each: (0..plan.targets.len()).map(|n| cell(found, line, n)).collect(),
                        ..File::new(change(&line.shown, Sign::Changed))
                    });
                }
            }
            (Page::Versions, _) => {
                for (n, old) in self.versions.borrow().iter().flatten() {
                    let path = Path::new(&plan.targets[*n].name).join(clock(old.at));
                    let note = format!("{}, {}", tf("files: {0}", &[&grouped(old.files.len() as i64)]), size_text(old.size() as i64));
                    list.push(File { note, ..File::new(change(&path, Sign::Inside)) });
                }
            }
            (Page::LeftOut, Some(found)) => {
                let mut group = |title: String, paths: &mut dyn Iterator<Item = &PathBuf>| {
                    for (n, path) in paths.enumerate() {
                        list.push(File { heading: if n == 0 { title.clone() } else { String::new() }, ..File::new(change(path, Sign::Inside)) });
                    }
                };
                group(t("Folders that cannot be read").into(), &mut found.closed.iter());
                group(t("Names that cannot be copied").into(), &mut found.odd.iter());
                for (n, target) in plan.targets.iter().enumerate() {
                    group(tf("Names that {0} does not take", &[&target.service]), &mut found.refused.iter().filter(|r| r.0 == n).map(|r| &r.1));
                }
                group(t("Left out by the rules").into(), &mut found.skipped.iter());
            }
            _ => {}
        }
        self.lines.replace(lines);
        let is_empty = list.is_empty();
        self.files.is_plain.set(!matches!(page, Page::Of(_)));
        self.files.set(list, None);
        self.middle.set_visible_child(if is_empty { self.empty.upcast_ref::<gtk::Widget>() } else { self.files.root.upcast_ref() });
        self.empty.set_text(t(match page {
            _ if self.safe.is_looking() => "Comparing with the clouds…",
            Page::Versions if self.versions.borrow().is_none() => "Reading…",
            Page::Versions => "There are no earlier versions yet.",
            _ if found.is_none() => "The clouds were not checked.",
            Page::Of(Group::ToCopy) if found.is_some_and(|f| f.alarm.is_none() && f.waits.iter().all(Option::is_none)) => "Everything is copied.",
            _ => "There is nothing here.",
        }));
        self.show_count();
    }

    /// Lines that are checked.
    fn chosen(&self) -> Vec<Line> {
        self.lines.borrow().iter().zip(self.files.list.borrow().iter()).filter(|(_, f)| f.checked.get()).map(|(l, _)| l.clone()).collect()
    }

    /// For decisions: what is checked, or else the row with the cursor.
    fn meant(&self) -> Vec<Line> {
        let chosen = self.chosen();
        if chosen.is_empty() { self.current().into_iter().collect() } else { chosen }
    }

    fn current(&self) -> Option<Line> {
        self.lines.borrow().get(self.files.position()).cloned()
    }

    fn show_count(&self) {
        let (count, all) = (self.chosen().len(), self.lines.borrow().len());
        self.all.parent().expect("the box over the list").set_visible(all > 0);
        self.count.set_text(&tf("Chosen: {0} of {1}", &[&grouped(count as i64), &grouped(all as i64)]));
        self.is_filling.set(true);
        self.all.set_active(count > 0 && count == all);
        self.all.set_inconsistent(count > 0 && count < all);
        self.is_filling.set(false);
        self.show_acts();
    }

    fn show_acts(&self) {
        let page = self.page.get();
        let chosen = self.chosen();
        let is_busy = self.safe.is_looking() || self.safe.is_running();
        let has_rows = !self.lines.borrow().is_empty();
        let count = grouped(chosen.len() as i64);
        let titles: [Option<(String, bool)>; 3] = match page {
            Page::Of(Group::ToCopy) => [Some((tf("Copy files: {0}", &[&count]), !chosen.is_empty())), Some((t("Leave Out…").into(), has_rows)), None],
            Page::Of(Group::ChangedThere) => {
                [Some((t("Replace with Mine").into(), has_rows)), Some((t("Leave as It Is").into(), has_rows)), Some((t("Show Differences").into(), self.can_differ().is_some()))]
            }
            Page::Of(Group::DeletedHere) => [Some((tf("Move to earlier versions: {0}", &[&count]), !chosen.is_empty())), Some((t("Restore…").into(), has_rows)), None],
            Page::Of(Group::OnlyThere) => [Some((t("Restore…").into(), has_rows)), None, None],
            Page::Versions => {
                let (files, size) = self.aged().iter().fold((0, 0), |sum, (_, o)| (sum.0 + o.files.len(), sum.1 + o.size()));
                let title = tf("Free up {0}: older than 30 days…", &[&size_text(size as i64)]);
                [Some((t("Restore…").into(), self.version().is_some())), (files > 0).then_some((title, true)), None]
            }
            Page::LeftOut => [Some((t("Change the List…").into(), true)), None, None],
        };
        for (act, title) in self.acts.iter().zip(titles) {
            act.set_visible(title.is_some());
            if let Some((title, can)) = title {
                act.set_label(&title);
                act.set_sensitive(can && (!is_busy || page == Page::LeftOut));
            }
        }
        // Between two versions there is no usual answer
        self.acts[0].set_css_classes(&[if matches!(page, Page::Of(Group::ChangedThere | Group::DeletedHere)) { "button" } else { "primary" }]);
        self.totals.set_text(&if matches!(page, Page::Of(Group::ToCopy)) { self.totals_of(&chosen) } else { String::new() });
        self.totals.set_visible(!self.totals.text().is_empty());
        self.note.set_text(t(match page {
            Page::Of(Group::ToCopy) => "Replaced files go to the earlier versions. Nothing is deleted.",
            Page::Of(Group::ChangedThere) => "Somebody has changed these files in the cloud. The ones from there go to the earlier versions.",
            Page::Of(Group::DeletedHere) => "They stay in the clouds as long as you want. The program never deletes them by itself.",
            Page::Of(Group::OnlyThere) => "Another computer or another person has put them there. They stay as they are.",
            Page::Versions => "They take space in your accounts. They are deleted only when you want it.",
            Page::LeftOut => "These files are not copied.",
        }));
    }

    fn totals_of(&self, chosen: &[Line]) -> String {
        let plan = self.safe.plan.borrow();
        let of = |n: usize| {
            let (count, size) =
                chosen.iter().filter(|l| l.each.get(n).and_then(Option::as_ref).is_some_and(|c| c.state.is_to_send())).fold((0, 0), |s, l| (s.0 + 1, s.1 + l.size()));
            (count > 0).then(|| format!("{}: {}, {}", plan.targets[n].name, tf("files: {0}", &[&grouped(count)]), size_text(size as i64)))
        };
        (0..plan.targets.len()).filter_map(of).collect::<Vec<_>>().join("  •  ")
    }

    // ── Doing it ──

    fn more(self: &Rc<Self>) -> Vec<Entry> {
        self.app.backup_choices(&self.safe).into_iter().skip(2).collect()
    }

    fn answer(self: &Rc<Self>, copies: bool) {
        self.app.change_backup(&self.safe, |p| p.copies_secrets = Some(copies));
        self.look();
    }

    fn act(self: &Rc<Self>, n: usize) {
        if !self.acts[n].is_visible() || !self.acts[n].is_sensitive() {
            return;
        }
        match (self.page.get(), n) {
            (Page::Of(Group::ToCopy), 0) => self.copy(self.chosen()),
            (Page::Of(Group::ToCopy), _) => {
                menu::popup(&self.app, &self.acts[1], Some((0.0, 0.0)), self.leave_out_choices());
            }
            (Page::Of(Group::ChangedThere), 0) => self.copy(self.meant()),
            (Page::Of(Group::ChangedThere), 1) => self.leave(),
            (Page::Of(Group::ChangedThere), _) => self.show_beside(),
            (Page::Of(Group::DeletedHere), 0) => self.remove(),
            (Page::LeftOut, _) => self.app.edit_backup(&self.safe.plan.borrow().clone(), false),
            (Page::Versions, 1) => self.free_space(),
            _ => self.restore(),
        }
    }

    fn copy(self: &Rc<Self>, lines: Vec<Line>) {
        let own = self.clone();
        spawn(async move {
            let alarm = own.safe.look.borrow().as_ref().and_then(|l| l.alarm.clone());
            if let Some(alarm) = alarm
                && !dialogs::confirm_unlikely(&own.window, t("Copy in spite of the warning?"), &alarm.text(), t("Copy")).await
            {
                return;
            }
            own.do_these(lines.iter().filter_map(chosen).collect()).await;
        });
    }

    async fn do_these(self: &Rc<Self>, tasks: Vec<Task>) {
        if tasks.is_empty() || !self.app.unlock(&self.safe, &self.window).await {
            return;
        }
        if !self.safe.plan.borrow().is_approved {
            // The look stays valid, only the permission is new
            self.app.change_backup(&self.safe, |p| p.is_approved = true);
        }
        self.decided.borrow_mut().clear();
        self.versions.take();
        self.app.run_backup(&self.safe, tasks, true).await;
        if self.page.get() == Page::Versions {
            self.find_versions();
        }
    }

    fn remove(self: &Rc<Self>) {
        let (own, lines) = (self.clone(), self.chosen());
        spawn(async move {
            let names: Vec<String> = lines.iter().map(|l| l.shown.display().to_string()).collect();
            let text = format!("{}\n\n{}", list_of_problems(&names), t("They move from the copy to the earlier versions, in every cloud."));
            if dialogs::confirm_unlikely(&own.window, &tf("Move to earlier versions: {0}", &[&lines.len()]), &text, t("Move")).await {
                own.do_these(lines.iter().filter_map(chosen).collect()).await;
            }
        });
    }

    /// The clouds keep their version until the file changes here again.
    fn leave(self: &Rc<Self>) {
        let (own, lines) = (self.clone(), self.meant());
        spawn(async move {
            let work = move |plan: &_, _: &Path, records: &mut [_]| {
                lines.iter().try_for_each(|l| leave(plan, l, records, &Cancel::default()))?;
                records.iter().for_each(margib_core::www::record::Record::keep);
                Ok(())
            };
            if let Err(e) = own.safe.with_records(work).await {
                dialogs::info(&own.window, t("Leave as It Is"), &e.to_string());
            }
            own.look();
        });
    }

    /// The first cloud that has another text than this computer.
    fn can_differ(&self) -> Option<(usize, Line)> {
        let line = self.current().filter(|l| l.here.is_some() && l.size() <= TEXT)?;
        let n = line.each.iter().position(|c| c.as_ref().is_some_and(|c| c.state != State::Same && c.there.is_some_and(|t| t.size <= TEXT)))?;
        Some((n, line))
    }

    fn show_beside(self: &Rc<Self>) {
        let Some((n, line)) = self.can_differ() else { return };
        let (own, plan) = (self.clone(), self.safe.plan.borrow().clone());
        spawn(async move {
            if !own.app.unlock(&own.safe, &own.window).await {
                return;
            }
            let password = own.safe.password();
            let target = plan.targets[n].clone();
            let read = move || -> margib_core::Result<[Vec<u8>; 2]> {
                let there = plan.there(&target, &line.shown);
                let there = match password {
                    Some(password) if plan.is_encrypted() => {
                        let place = plan.memory().join(format!(".mg-{}.part", margib_core::www::ask::random_name()));
                        let text = crypt::decrypt(&there, &place, &password, &Cancel::default()).and_then(|()| Ok(std::fs::read(&place)?));
                        let _ = std::fs::remove_file(&place);
                        text?
                    }
                    _ => std::fs::read(there)?,
                };
                Ok([there, std::fs::read(plan.here(&line.shown).unwrap_or_default())?])
            };
            let title = own.safe.plan.borrow().targets[n].name.clone();
            match background(read).await {
                Ok(texts) if texts.iter().all(|x| !x.iter().take(8000).any(|b| *b == 0)) => {
                    own.app.compare_contents([title, t("On this computer").into()], texts.map(|b| String::from_utf8_lossy(&b).into_owned()));
                }
                Ok(_) => dialogs::info(&own.window, t("Show Differences"), t("This is not a text, so the contents cannot be shown side by side.")),
                Err(e) => dialogs::info(&own.window, t("Show Differences"), &e.to_string()),
            }
        });
    }

    fn version(&self) -> Option<(usize, String)> {
        self.versions.borrow().as_ref()?.get(self.files.position()).map(|(n, old)| (*n, old.stamp.clone()))
    }

    fn restore(self: &Rc<Self>) {
        if let Some((n, stamp)) = self.version().filter(|_| self.page.get() == Page::Versions) {
            return self.app.restore_backup(&self.safe, n, Some(stamp), Vec::new());
        }
        // What is here no longer, or never was, is what the user looks at
        let lines = if matches!(self.page.get(), Page::Of(Group::DeletedHere | Group::OnlyThere)) { self.meant() } else { Vec::new() };
        let n = lines.iter().find_map(|l| l.each.iter().position(|c| c.as_ref().is_some_and(|c| c.there.is_some()))).unwrap_or(0);
        self.app.restore_backup(&self.safe, n, None, lines.into_iter().map(|l| l.shown).collect());
    }

    fn aged(&self) -> Versions {
        self.versions.borrow().iter().flatten().filter(|(_, o)| o.at < now() - MONTH).cloned().collect()
    }

    fn free_space(self: &Rc<Self>) {
        let (own, list, plan) = (self.clone(), self.aged(), self.safe.plan.borrow().clone());
        spawn(async move {
            let size: u64 = list.iter().map(|(_, o)| o.size()).sum();
            let names: Vec<String> = list.iter().flat_map(|(n, o)| o.files.iter().map(|f| format!("{}, {}: {}", plan.targets[*n].name, clock(o.at), f.0.display()))).collect();
            let text = format!("{}\n\n{}", list_of_problems(&names), t("These earlier versions cannot be brought back any more. The current copies stay."));
            if !dialogs::confirm_unlikely(
                &own.window,
                &tf("Delete earlier versions (files: {0}, {1})?", &[&grouped(names.len() as i64), &size_text(size as i64)]),
                &text,
                t("Delete"),
            )
            .await
            {
                return;
            }
            let work = move |plan: &margib_core::backup::plan::Backup, _: &Path, _: &mut [_]| {
                list.iter().try_for_each(|(n, old)| free(plan, &plan.targets[*n], std::slice::from_ref(old), &Cancel::default()).map(drop))
            };
            if let Err(e) = own.safe.with_records(work).await {
                dialogs::info(&own.window, t("Earlier Versions"), &e.to_string());
            }
            own.find_versions();
        });
    }

    fn show_file_menu(self: &Rc<Self>, widget: &gtk::Widget, at: (f64, f64)) {
        let Some(line) = self.current() else { return };
        let mut entries = Vec::new();
        if self.can_differ().is_some() {
            let own = self.clone();
            entries.push(Entry::Choice(Choice { symbol: "compareText", ..Choice::new(t("Show Differences"), || false, move || own.show_beside()) }));
        }
        if line.here.is_some() {
            entries.extend(self.leave_out_choices());
        }
        if !entries.is_empty() {
            menu::popup(&self.app, widget, Some(at), entries);
        }
    }

    /// Rules fit from the folder that is copied, not from the folder of the copy.
    fn leave_out_choices(self: &Rc<Self>) -> Vec<Entry> {
        let Some(line) = self.current() else { return Vec::new() };
        let mut parts = line.shown.components();
        parts.next();
        let inside = parts.as_path();
        // In a rule these characters would stand for any others
        let plain = |text: &str| text.replace(['*', '?'], "?");
        let path = inside.to_string_lossy().into_owned();
        let folder = inside.parent().filter(|p| !p.as_os_str().is_empty()).map(|p| p.to_string_lossy().into_owned());
        let ending = inside.extension().map(|e| e.to_string_lossy().into_owned());
        let rules = [
            Some((tf("Leave Out This File: {0}", &[&path]), format!("/{}", plain(&path)))),
            folder.map(|f| (tf("Leave Out This Folder: {0}", &[&f]), format!("/{}", plain(&f)))),
            ending.map(|e| (tf("Leave Out All: {0}", &[&format!("*.{e}")]), format!("*.{}", plain(&e)))),
        ];
        let entry = |(title, rule): (String, String)| {
            let own = self.clone();
            let run = move || {
                own.app.change_backup(&own.safe, |p| p.skip = Skip::new(p.skip.rules().iter().chain([&rule])));
                own.look();
            };
            Entry::Choice(Choice { symbol: "filter", ..Choice::new(title, || false, run) })
        };
        rules.into_iter().flatten().map(entry).collect()
    }
}

impl App {
    pub fn open_backup_window(self: &Rc<Self>, safe: &Rc<Safe>) {
        let open = self.safes.windows.borrow().iter().find(|w| Rc::ptr_eq(&w.safe, safe)).cloned();
        let is_new = open.is_none();
        let own = open.unwrap_or_else(|| {
            let own = BackupWindow::build(self, safe);
            self.safes.windows.borrow_mut().push(own.clone());
            own
        });
        own.window.present();
        if is_new {
            own.go_to(PAGES[0].0);
            if !safe.is_looking() && !safe.is_running() {
                own.look();
            }
        }
    }

    /// How much of these files would be downloaded, for clouds whose files are not on this computer.
    pub fn is_downloaded(target: &margib_core::backup::plan::Target) -> bool {
        is_loaded(target) || !disks::is_near(&target.path)
    }
}
