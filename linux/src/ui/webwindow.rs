//! "Compare and Send": what differs between the folder here and the one on the server, with the differences in each file,
//! and what was sent before. One window for each website.

use super::columns::Columns;
use super::diff::DiffPane;
use super::files::{File, Files};
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{blocking, icon_color, spawn};
use super::tools::button;
use super::webmenu::how_long_ago;
use super::website::{Web, clock};
use super::{App, dialogs, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, glib, pango};
use margib_core::folder::Way;
use margib_core::git::changes::Diff;
use margib_core::git::status::{Change, Sign};
use margib_core::names::{grouped, size_text};
use margib_core::text::{t, tf};
use margib_core::www::compare::{Row, State};
use margib_core::www::kept::{Event, How, TEXT};
use margib_core::www::server::{Problem, Result};
use margib_core::www::skip::Skip;
use margib_core::www::watch::Why;
use margib_core::www::work::Task;
use margib_core::{Cancel, trash};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::Ordering::Relaxed;
use std::time::Duration;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Page {
    Send,
    Newer,
    Both,
    OnlyThere,
    History,
    LeftOut,
}

/// The page, its symbol, its name and the color of its number
const PAGES: [(Page, &str, &str, &str); 6] = [
    (Page::Send, "gitPush", "To Send", ""),
    (Page::Newer, "gitPull", "Newer on the Server", "good"),
    (Page::Both, "warning", "Changed Here and There", "bad"),
    (Page::OnlyThere, "cloud", "Only on the Server", "quiet"),
    (Page::History, "gitHistory", "History of Sending", "quiet"),
    (Page::LeftOut, "filter", "Left Out", "quiet"),
];

/// So many of the newest events are listed
const EVENTS: usize = 2000;

fn page_of(state: State) -> Option<Page> {
    match state {
        State::New | State::Changed | State::DeletedHere => Some(Page::Send),
        State::Newer => Some(Page::Newer),
        State::OnlyThere => Some(Page::OnlyThere),
        State::Same | State::Nowhere => None,
        _ => Some(Page::Both),
    }
}

/// The two contents that are shown next to each other.
type Pair = [Option<Vec<u8>>; 2];

pub struct SiteWindow {
    app: Rc<App>,
    pub web: Rc<Web>,
    pub window: gtk::Window,
    name: gtk::Label,
    host: gtk::Label,
    at_once: gtk::Switch,
    keep: gtk::Button,
    pill: gtk::Box,
    check: gtk::Button,
    send: gtk::Button,
    fetch: gtk::Button,
    columns: Columns,
    ways: Vec<(gtk::ToggleButton, gtk::Label)>,
    page: Cell<Page>,
    about: gtk::Label,
    warning: gtk::Label,
    all: gtk::CheckButton,
    count: gtk::Label,
    size: gtk::Label,
    files: Rc<Files>,
    empty: gtk::Label,
    middle: gtk::Stack,
    note: gtk::Label,
    acts: [gtk::Button; 3],
    diff: DiffPane,
    beside: gtk::Button,
    legend: [gtk::Label; 2],
    legends: gtk::Box,
    rows: RefCell<Vec<Row>>,
    events: RefCell<Vec<Event>>,
    decided: RefCell<HashMap<PathBuf, bool>>,
    pair: RefCell<Option<(PathBuf, Pair)>>,
    /// Late answers are recognized by it
    number: Cell<u32>,
    is_filling: Cell<bool>,
}

fn sign_of(state: State) -> Sign {
    match state {
        State::New | State::OnlyThere => Sign::New,
        State::DeletedHere => Sign::Deleted,
        State::Changed | State::Newer => Sign::Changed,
        _ => Sign::Conflict,
    }
}

fn doubt(row: &Row, why: Option<&Why>) -> String {
    let size = |size: Option<u64>| size_text(size.unwrap_or_default() as i64);
    match (row.state, why) {
        (State::DeletedHere, _) => t("Check it if it should disappear from the server too").into(),
        (State::Both, _) => t("Changed here and on the server").into(),
        (State::DeletedHereChangedThere, _) => t("Deleted here, changed on the server").into(),
        (State::DeletedThere, _) => t("Deleted on the server").into(),
        (State::DeletedThereChangedHere, _) => t("Deleted on the server, changed here").into(),
        (State::Differs, _) => tf("They differ. Here: {0}, on the server: {1}", &[&size(row.here.map(|h| h.size)), &size(row.there.map(|t| t.size))]),
        (State::Unchecked, _) => t("The same size, the contents were not checked").into(),
        (_, Some(Why::Empty)) => t("The file is empty now").into(),
        (_, Some(Why::Large)) => t("A large file is not sent by itself").into(),
        (_, Some(Why::Conflict)) => t("Signs of an unfinished Git conflict are in it").into(),
        (_, Some(Why::Failed(why))) => why.clone(),
        _ => String::new(),
    }
}

fn change(path: &Path, sign: Sign) -> Change {
    Change { path: path.into(), sign, from: None, is_untracked: false, is_partly_prepared: false, is_folder: false }
}

impl SiteWindow {
    fn build(app: &Rc<App>, web: &Rc<Web>) -> Rc<Self> {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&app.window, &tf("Compare and Send — {0}", &[&web.site.borrow().name]), 1240.min(screen.width() - 40));
        window.set_default_height(760.min(screen.height() - 70));
        window.set_resizable(true);
        window.set_size_request(900, 560);
        window.set_transient_for(None::<&gtk::Window>);
        window.set_application(app.window.application().as_ref());
        window.add_css_class("git");
        body.set_spacing(8);
        let make = |title: &str, class: &str| button(title, class, || ());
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
        let beside = make(t("Side by Side"), "button");
        set_tip(&beside, &format!("{}   Ctrl+E", t("Side by Side")));
        let left = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "gitside"]).overflow(gtk::Overflow::Hidden).build();
        let middle = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "changes"]).overflow(gtk::Overflow::Hidden).build();
        let right = gtk::Box::builder().orientation(gtk::Orientation::Vertical).build();
        let own = Rc::new(SiteWindow {
            app: app.clone(),
            web: web.clone(),
            window,
            name: label("", "repotitle"),
            host: label("", ""),
            at_once: gtk::Switch::builder().valign(gtk::Align::Center).build(),
            keep: make(t("Save as Website…"), "button"),
            pill: gtk::Box::builder().spacing(9).css_classes(["pill"]).valign(gtk::Align::Center).build(),
            check: make("", "button"),
            send: make("", "button"),
            fetch: make("", "button"),
            columns: Columns::new(left.upcast_ref(), middle.upcast_ref(), right.upcast_ref()),
            ways,
            page: Cell::new(Page::Send),
            about: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["small"]).build(),
            warning: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["webwarning"]).visible(false).build(),
            all: gtk::CheckButton::new(),
            count: label("", "dim"),
            size: label("", "dim"),
            files: Files::new(t("Changes"), true),
            empty: gtk::Label::builder().wrap(true).justify(gtk::Justification::Center).css_classes(["note"]).build(),
            middle: gtk::Stack::builder().vexpand(true).build(),
            note: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["small"]).build(),
            acts: [make("", "primary"), make("", "button"), make("", "button")],
            diff: DiffPane::new(app, &[&beside]),
            beside,
            legend: [label("", "small"), label("", "small")],
            legends: gtk::Box::builder().spacing(10).css_classes(["legend"]).visible(false).build(),
            rows: Default::default(),
            events: Default::default(),
            decided: Default::default(),
            pair: Default::default(),
            number: Default::default(),
            is_filling: Default::default(),
        });
        own.lay_out(&body, &left, &middle, &right);
        own.connect();
        own
    }

    fn lay_out(&self, body: &gtk::Box, left: &gtk::Box, middle: &gtk::Box, right: &gtk::Box) {
        let head = gtk::Box::builder().spacing(10).build();
        let icon = Icon::new("siteManager", 20);
        icon.set_color(icon_color("color", super::commands::own_color("siteManager")));
        icon.set_margin_start(4);
        head.append(&icon);
        head.append(&self.name);
        self.host.set_ellipsize(pango::EllipsizeMode::End);
        self.pill.append(&self.host);
        self.pill.append(&self.at_once);
        let words = gtk::Label::new(Some(t("At once")));
        self.pill.append(&words);
        self.at_once.update_property(&[gtk::accessible::Property::Label(t("Send Changes at Once"))]);
        head.append(&self.pill);
        head.append(&self.keep);
        head.append(&gtk::Box::builder().hexpand(true).build());
        for button in [&self.check, &self.send, &self.fetch] {
            head.append(button);
        }
        let (app, web) = (self.app.clone(), self.web.clone());
        head.append(&button(t("Open Website"), "button", move || app.open_page(&web)));
        body.append(&head);
        body.append(&self.warning);

        for (n, (way, _)) in self.ways.iter().enumerate() {
            if n == 4 {
                left.append(&gtk::Separator::builder().css_classes(["rule"]).build());
            }
            set_tip(way, &format!("{}   Ctrl+{}", t(PAGES[n].2), n + 1));
            left.append(way);
        }
        left.append(&gtk::Box::builder().vexpand(true).build());
        left.append(&self.about);

        let top = gtk::Box::builder().spacing(8).css_classes(["pick"]).build();
        top.append(&self.all);
        self.all.update_property(&[gtk::accessible::Property::Label(t("Select All"))]);
        self.count.set_hexpand(true);
        top.append(&self.count);
        top.append(&self.size);
        middle.append(&top);
        self.middle.add_child(&self.files.root);
        self.middle.add_child(&self.empty);
        middle.append(&self.middle);
        middle.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        let below = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["describe"]).build();
        below.append(&self.note);
        let line = gtk::Box::builder().spacing(8).build();
        for (n, act) in self.acts.iter().enumerate() {
            act.set_hexpand(n == 0);
            if let Some(name) = act.child().and_downcast::<gtk::Label>() {
                name.set_ellipsize(pango::EllipsizeMode::End);
            }
            line.append(act);
        }
        below.append(&line);
        middle.append(&below);

        self.legend[0].set_hexpand(true);
        self.legend.iter().for_each(|l| self.legends.append(l));
        self.diff.put_below_head(&self.legends);
        right.append(&self.diff.root);
        let settings = self.app.settings.borrow();
        self.columns.set_sizes(settings.number("webWidth.side", super::columns::LEFT_WIDTH + 14.0, 100.0, 1000.0), settings.number("webWidth.list", 0.42, 0.1, 0.9));
        drop(settings);
        body.append(&self.columns);
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<SiteWindow>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        let click = |button: &gtk::Button, run: fn(&Rc<SiteWindow>)| {
            let run = on(run);
            button.connect_clicked(move |_| run());
        };
        click(&self.check, |w| if w.web.is_looking() { w.web.stop_looking() } else { w.app.check_web(&w.web, true) });
        click(&self.send, |w| w.go_to(Page::Send));
        click(&self.fetch, |w| w.go_to(Page::Newer));
        click(&self.keep, |w| w.app.edit_website(&w.web.site.borrow().clone(), true));
        click(&self.acts[0], |w| w.act(0));
        click(&self.acts[1], |w| w.act(1));
        click(&self.acts[2], |w| w.act(2));
        click(&self.beside, |w| w.show_beside());
        for (n, (way, _)) in self.ways.iter().enumerate() {
            let own = Rc::downgrade(self);
            way.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    own.go_to(PAGES[n].0);
                }
            });
        }
        let own = Rc::downgrade(self);
        self.at_once.connect_state_set(move |_, on| {
            if let Some(own) = own.upgrade().filter(|w| !w.is_filling.get() && w.web.site.borrow().at_once != on) {
                own.app.set_at_once(&own.web, on);
                // The switch follows what really happened
                let own = own.clone();
                glib::idle_add_local_once(move || own.show_head());
            }
            glib::Propagation::Proceed
        });
        self.files.on_select(on(|w| w.show_diff()));
        self.files.on_check(on(|w| {
            let mut decided = w.decided.borrow_mut();
            for file in w.files.list.borrow().iter() {
                decided.insert(file.change.path.clone(), file.checked.get());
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
        let edit = on(|w| w.edit_file());
        self.files.view.connect_activate(move |_, _| edit());
        let own = Rc::downgrade(self);
        self.all.connect_toggled(move |all| {
            if let Some(own) = own.upgrade().filter(|w| !w.is_filling.get()) {
                own.check_all(all.is_active());
            }
        });
        self.columns.connect_moved(on(|w| {
            let (side, part) = w.columns.sizes();
            let mut settings = w.app.settings.borrow_mut();
            settings.set("webWidth.side", format!("{side:.0}"));
            settings.set("webWidth.list", format!("{part:.4}"));
            drop(settings);
            w.app.save_soon();
        }));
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
                gdk::Key::e if ctrl => own.show_beside(),
                gdk::Key::_1 if ctrl => page(0),
                gdk::Key::_2 if ctrl => page(1),
                gdk::Key::_3 if ctrl => page(2),
                gdk::Key::_4 if ctrl => page(3),
                gdk::Key::_5 if ctrl => page(4),
                gdk::Key::_6 if ctrl => page(5),
                gdk::Key::F4 => own.edit_file(),
                gdk::Key::F5 => own.app.check_web(&own.web, true),
                gdk::Key::Escape if own.web.is_looking() => own.web.stop_looking(),
                gdk::Key::Escape if own.columns.is_open() => own.columns.open_left(false),
                gdk::Key::Escape => own.window.close(),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.window.add_controller(keys);
        let own = self.clone();
        self.window.connect_close_request(move |_| {
            own.app.site_window_closed(&own);
            glib::Propagation::Proceed
        });
        let own = Rc::downgrade(self);
        self.window.connect_is_active_notify(move |window| {
            if let Some(own) = own.upgrade().filter(|_| window.is_active()) {
                own.app.refresh_web(&own.web);
            }
        });
        // The number of files found so far
        let own = Rc::downgrade(self);
        glib::timeout_add_local(Duration::from_millis(300), move || {
            let Some(own) = own.upgrade() else { return glib::ControlFlow::Break };
            if own.web.is_looking() && own.window.is_visible() {
                own.show_about();
            }
            glib::ControlFlow::Continue
        });
    }

    fn go_to(self: &Rc<Self>, page: Page) {
        self.page.set(page);
        if let Some(n) = PAGES.iter().position(|p| p.0 == page) {
            self.ways[n].0.set_active(true);
        }
        self.columns.open_left(false);
        self.show();
        self.files.view.grab_focus();
    }

    // ── What is shown ──

    /// Everything, from what is known now.
    pub fn show(self: &Rc<Self>) {
        self.show_head();
        self.show_about();
        self.show_ways();
        self.fill();
        self.show_acts();
    }

    fn show_head(&self) {
        let site = self.web.site.borrow();
        let is_saved = self.app.websites().iter().any(|s| s.id == site.id);
        self.name.set_text(&site.name);
        self.host.set_text(&site.server.host);
        self.keep.set_visible(!is_saved);
        self.pill.set_visible(is_saved);
        self.is_filling.set(true);
        self.at_once.set_active(site.at_once);
        self.is_filling.set(false);
        let page = self.page.get();
        self.check.set_label(if self.web.is_looking() { t("Cancel") } else { t("Check Server") });
        let (send, fetch) = (self.web.to_send(), self.web.count(Way::Down));
        self.send.set_visible(send > 0 && page != Page::Send);
        self.send.set_label(&tf("To send: {0}", &[&send]));
        self.fetch.set_visible(fetch > 0 && page != Page::Newer);
        self.fetch.set_label(&tf("Newer: {0}", &[&fetch]));
        let notice = self.web.notice();
        self.warning.set_visible(notice.is_some());
        if let Some((title, text)) = notice {
            self.warning.set_text(&format!("{title}\n{text}"));
        }
    }

    fn show_about(&self) {
        let survey = self.web.survey.borrow();
        let same = tf("The same files: {0}", &[&grouped(survey.same as i64)]);
        let server = match survey.at {
            _ if self.web.is_looking() => match self.web.found.load(Relaxed) {
                0 => t("Checking the server…").into(),
                found => tf("Checking the server… files: {0}", &[&grouped(found as i64)]),
            },
            0 => t("The server was not checked").into(),
            at => tf("Server checked: {0}", &[&how_long_ago(at)]),
        };
        let closed = (!survey.closed.is_empty()).then(|| tf("Folders that cannot be read or are links: {0}", &[&survey.closed.len()]));
        let lines = [(survey.at > 0).then_some(same), Some(server), closed];
        self.about.set_text(&lines.into_iter().flatten().collect::<Vec<_>>().join("\n"));
    }

    fn count_of(&self, page: Page) -> usize {
        let survey = self.web.survey.borrow();
        match page {
            Page::LeftOut => survey.skipped.len(),
            Page::History => 0,
            _ => survey.count(|s| page_of(s) == Some(page)),
        }
    }

    /// Groups with nothing in them are hidden, but not the one that is shown.
    fn show_ways(&self) {
        for ((page, ..), (way, count)) in PAGES.iter().zip(&self.ways) {
            let n = self.count_of(*page);
            count.set_text(&if n > 0 { grouped(n as i64) } else { String::new() });
            way.set_visible(n > 0 || matches!(page, Page::Send | Page::History) || *page == self.page.get());
        }
    }

    fn fill(self: &Rc<Self>) {
        let page = self.page.get();
        let mut list = Vec::new();
        match page {
            Page::History => {
                let mut events = self.web.books.kept.history();
                events.truncate(EVENTS);
                let mut last = None;
                for event in &events {
                    let sign = match (event.how, &event.before) {
                        (How::Deleted, _) => Sign::Deleted,
                        (_, None) => Sign::New,
                        _ => Sign::Changed,
                    };
                    let mut file = File::new(change(&event.path, sign));
                    if last.replace((event.group, event.how)) != Some((event.group, event.how)) {
                        let many = events.iter().filter(|e| e.group == event.group && e.how == event.how).count();
                        let how = match event.how {
                            How::AtOnce => "sent at once",
                            How::ByHand => "sent by hand",
                            How::Back => "earlier version put back",
                            How::Deleted => "deleted on the server",
                        };
                        file.heading = format!("{} • {} • {}", clock(event.at), t(how), tf("files: {0}", &[&many]));
                    }
                    list.push(file);
                }
                self.events.replace(events);
                self.rows.take();
            }
            Page::LeftOut => {
                list.extend(self.web.survey.borrow().skipped.iter().map(|p| File::new(change(p, Sign::Inside))));
                self.rows.take();
            }
            _ => {
                let mut rows: Vec<Row> = self.web.survey.borrow().rows.iter().filter(|r| page_of(r.state) == Some(page)).cloned().collect();
                rows.sort_by_key(|r| r.state == State::DeletedHere);
                let (status, decided) = (self.web.status.borrow(), self.decided.borrow());
                let mut is_deleted = false;
                for row in &rows {
                    let gone = row.state == State::DeletedHere;
                    let why = status.held.get(&row.path);
                    let checked = decided.get(&row.path).copied().unwrap_or(matches!(row.state, State::New | State::Changed | State::Newer) && why.is_none());
                    let size = if page == Page::Send && !gone { row.here.map(|h| h.size) } else { row.there.map(|t| t.size).or(row.here.map(|h| h.size)) };
                    let first = gone && !std::mem::replace(&mut is_deleted, gone);
                    list.push(File {
                        checked: Cell::new(checked),
                        doubt: doubt(row, why),
                        heading: if first { t("Deleted here, still on the server").into() } else { String::new() },
                        note: size_text(size.unwrap_or_default() as i64),
                        is_told: true,
                        ..File::new(change(&row.path, sign_of(row.state)))
                    });
                }
                drop((status, decided));
                self.rows.replace(rows);
            }
        }
        let is_empty = list.is_empty();
        self.files.is_plain.set(matches!(page, Page::History | Page::LeftOut));
        self.files.set(list, None);
        self.middle.set_visible_child(if is_empty { self.empty.upcast_ref::<gtk::Widget>() } else { self.files.root.upcast_ref() });
        self.empty.set_text(&self.nothing(page));
        self.show_count();
    }

    fn nothing(&self, page: Page) -> String {
        let problem = self.web.problem.borrow().clone();
        t(match page {
            _ if self.web.is_looking() => "Checking the server…",
            Page::History => "Nothing was sent yet.",
            Page::LeftOut => "No file is left out.",
            _ if problem.is_some() => return problem.unwrap_or_default(),
            _ if self.web.survey.borrow().at == 0 => "The server was not checked",
            Page::Send => "Everything is on the server.",
            _ => "There is nothing here.",
        })
        .into()
    }

    /// Rows that are checked, with their states.
    fn chosen(&self) -> Vec<Row> {
        let list = self.files.list.borrow();
        self.rows.borrow().iter().zip(list.iter()).filter(|(_, f)| f.checked.get()).map(|(r, _)| r.clone()).collect()
    }

    /// For decisions: what is checked, or else the row with the cursor.
    fn meant(&self) -> Vec<Row> {
        let chosen = self.chosen();
        if !chosen.is_empty() {
            return chosen;
        }
        self.rows.borrow().get(self.files.position()).cloned().into_iter().collect()
    }

    /// Nothing is ever deleted on the server because of the box for all.
    fn check_all(&self, on: bool) {
        for (file, row) in self.files.list.borrow().iter().zip(self.rows.borrow().iter()) {
            file.checked.set(on && row.state != State::DeletedHere);
            self.decided.borrow_mut().insert(row.path.clone(), file.checked.get());
        }
        self.files.show_checks();
        self.show_count();
    }

    fn show_count(&self) {
        let chosen = self.chosen();
        let rows = self.rows.borrow();
        let has_checks = !rows.is_empty();
        let size: u64 = chosen.iter().map(|r| if self.page.get() == Page::Send { r.here.map_or(0, |h| h.size) } else { r.there.map_or(0, |t| t.size) }).sum();
        self.all.parent().expect("the box over the list").set_visible(has_checks);
        self.middle.set_margin_top(if has_checks { 0 } else { 6 });
        self.count.set_text(&tf("Chosen: {0} of {1}", &[&chosen.len(), &rows.len()]));
        self.size.set_text(&size_text(size as i64));
        self.is_filling.set(true);
        let most = rows.iter().filter(|r| r.state != State::DeletedHere).count();
        self.all.set_active(!chosen.is_empty() && chosen.len() >= most);
        self.all.set_inconsistent(!chosen.is_empty() && chosen.len() < most);
        self.is_filling.set(false);
        drop(rows);
        self.show_acts();
    }

    fn show_acts(&self) {
        let page = self.page.get();
        let chosen = self.chosen();
        let deleted = chosen.iter().filter(|r| r.here.is_none()).count();
        let is_unchecked = self.rows.borrow().iter().any(|r| r.state == State::Unchecked);
        let has_rows = !self.rows.borrow().is_empty();
        let titles: [Option<(String, bool)>; 3] = match page {
            Page::Send if deleted > 0 => {
                [Some((tf("Send: {0}, delete on the server: {1}", &[&(chosen.len() - deleted), &deleted]), true)), Some((t("Leave Out…").into(), has_rows)), None]
            }
            Page::Send => [Some((tf("Send files: {0}", &[&chosen.len()]), !chosen.is_empty())), Some((t("Leave Out…").into(), has_rows)), None],
            Page::Newer | Page::OnlyThere => [Some((tf("Download files: {0}", &[&chosen.len()]), !chosen.is_empty())), Some((t("Leave Out…").into(), has_rows)), None],
            Page::Both => [Some((t("Keep Mine").into(), has_rows)), Some((t("Take from Server").into(), has_rows)), is_unchecked.then(|| (t("Check Contents").into(), true))],
            Page::History => {
                let can = self.event().is_some_and(|e| e.before.is_some_and(|sum| self.web.books.kept.has(&sum)));
                [Some((t("Put the Earlier Version Back on the Server").into(), can)), None, None]
            }
            Page::LeftOut => [Some((t("Change the List…").into(), true)), None, None],
        };
        for (act, title) in self.acts.iter().zip(titles) {
            act.set_visible(title.is_some());
            if let Some((title, can)) = title {
                act.set_label(&title);
                act.set_sensitive(can && (page == Page::LeftOut || !self.web.is_looking()));
            }
        }
        // Between two versions there is no usual answer
        let is_choice = page == Page::Both;
        self.acts[0].set_css_classes(&[if is_choice { "button" } else { "primary" }]);
        self.acts[1].set_hexpand(is_choice);
        self.note.set_text(match page {
            Page::Send => t("Images, styles and scripts go first, and HTML and PHP pages last. Earlier versions from the server stay on this computer."),
            Page::Newer => t("The files that are here now go to the Trash."),
            Page::Both => t("The other version is not lost: the one from the server stays in the history, and the one from here goes to the Trash."),
            Page::OnlyThere => t("Somebody else may have put them there, for example visitors of the website. The program never offers to delete them."),
            Page::History => t("Earlier versions stay on this computer for 30 days."),
            Page::LeftOut => t("These files stay where they are, on both sides."),
        });
    }

    fn event(&self) -> Option<Event> {
        self.events.borrow().get(self.files.position()).filter(|_| self.page.get() == Page::History).cloned()
    }

    // ── Differences in one file ──

    fn show_diff(self: &Rc<Self>) {
        let number = self.number.get() + 1;
        self.number.set(number);
        self.legends.set_visible(false);
        self.pair.take();
        self.show_acts();
        let page = self.page.get();
        let Some(current) = self.files.current() else { return self.diff.say(t("Choose a file.")) };
        if page == Page::LeftOut {
            return self.diff.say(t("This file is never sent."));
        }
        let (row, event) = (self.rows.borrow().get(self.files.position()).cloned(), self.event());
        let when = |at: Option<i64>| at.map(|at| format!(", {}", clock(at))).unwrap_or_default();
        let words = match (&row, &event) {
            (Some(row), _) => [
                row.there.map_or(String::new(), |there| format!("− {}{}", t("on the server"), when(Some(there.time).filter(|t| *t > 0)))),
                row.here.map_or(String::new(), |here| format!("+ {}{}", t("here"), when(Some(here.seconds())))),
            ],
            (_, Some(event)) => [format!("− {}", t("before")), format!("+ {}{}", t("sent"), when(Some(event.at)))],
            _ => return,
        };
        let own = self.clone();
        let (site, books, line) = (self.web.site.borrow().clone(), self.web.books.clone(), self.web.line.clone());
        spawn(async move {
            // Running quickly through the list asks the server for nothing
            glib::timeout_future(Duration::from_millis(90)).await;
            if own.number.get() != number {
                return;
            }
            let look = move || -> Result<(Diff, Option<Pair>)> {
                let sum = |sum: &Option<String>| sum.as_ref().and_then(|s| books.kept.read(s).ok());
                let Some(row) = row else {
                    let event = event.unwrap_or_else(|| unreachable!());
                    let pair = [sum(&event.before), sum(&event.after)];
                    return Ok((Diff::between(pair[0].as_deref(), pair[1].as_deref()), Some(pair)));
                };
                let sizes = (row.there.map_or(0, |t| t.size), row.here.map_or(0, |h| h.size));
                if sizes.0.max(sizes.1) > TEXT {
                    return Ok((Diff { is_binary: true, sizes: Some(sizes), ..Diff::default() }, None));
                }
                let here = row.here.and_then(|_| std::fs::read(site.here.join(&row.here_path)).ok());
                let there = match row.there {
                    None => None,
                    Some(there) => {
                        let known = books.record().sent.get(&row.path).filter(|s| s.there.is_same(&there)).map(|s| s.sum.clone());
                        match sum(&known) {
                            Some(text) => Some(text),
                            None => {
                                let (mut text, cancel) = (Vec::new(), Cancel::default());
                                line.to_look(true, &cancel)?.fetch(&site.there.join(&row.there_path), &mut text, &cancel)?;
                                Some(text)
                            }
                        }
                    }
                };
                let pair = [there, here];
                Ok((Diff::between(pair[0].as_deref(), pair[1].as_deref()), Some(pair)))
            };
            let waits = {
                let own = own.clone();
                glib::timeout_add_local_once(Duration::from_millis(300), move || {
                    if own.number.get() == number {
                        own.diff.say(t("Downloading from the server…"));
                    }
                })
            };
            let result = blocking(look).await.unwrap_or(Err(Problem::Cancelled));
            if own.number.get() != number {
                return;
            }
            own.number.set(number + 1);
            drop(waits);
            match result {
                Ok((diff, pair)) => {
                    own.legends.set_visible(true);
                    own.legend.iter().zip(&words).for_each(|(l, text)| l.set_text(text));
                    own.beside.set_sensitive(!diff.is_binary && pair.as_ref().is_some_and(|p| p.iter().all(Option::is_some)));
                    own.pair.replace(pair.map(|p| (current.path.clone(), p)));
                    own.diff.show(&current, &diff, false);
                }
                Err(e) => own.diff.say(&e.to_string()),
            }
        });
    }

    /// Both versions in the window that compares two texts.
    fn show_beside(self: &Rc<Self>) {
        let pair = self.pair.borrow();
        let Some((path, [Some(before), Some(after)])) = &*pair else { return };
        if self.beside.is_sensitive() {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            let titles = [tf("{0} on the server", &[&name]), tf("{0} here", &[&name])];
            self.app.compare_contents(titles, [before, after].map(|b| String::from_utf8_lossy(b).into_owned()));
        }
    }

    fn edit_file(&self) {
        let row = self.rows.borrow().get(self.files.position()).cloned();
        if let Some(row) = row.filter(|r| r.here.is_some()) {
            self.app.view_file(&self.web.site.borrow().here.join(&row.here_path), true);
        }
    }

    fn show_file_menu(self: &Rc<Self>, widget: &gtk::Widget, at: (f64, f64)) {
        let choice = |symbol, title: &'static str, can: bool, run: fn(&Rc<SiteWindow>)| {
            let own = self.clone();
            Entry::Choice(Choice { symbol, can, ..Choice::new(t(title), || false, move || run(&own)) })
        };
        let row = self.rows.borrow().get(self.files.position()).cloned();
        let mut entries = vec![
            choice("rename", "Edit", row.as_ref().is_some_and(|r| r.here.is_some()), |w| w.edit_file()),
            choice("compareText", "Side by Side", self.pair.borrow().is_some() && self.beside.is_sensitive(), |w| w.show_beside()),
        ];
        if row.is_some() {
            entries.push(Entry::Line);
            entries.extend(self.leave_out_choices());
        }
        menu::popup(&self.app, widget, Some(at), entries);
    }

    fn leave_out_choices(self: &Rc<Self>) -> Vec<Entry> {
        let Some(row) = self.rows.borrow().get(self.files.position()).cloned() else { return Vec::new() };
        // In a rule these characters would stand for any others
        let plain = |text: String| text.replace(['*', '?'], "?");
        let path = row.path.to_string_lossy().into_owned();
        let folder = row.path.parent().filter(|p| !p.as_os_str().is_empty()).map(|p| p.to_string_lossy().into_owned());
        let ending = row.path.extension().map(|e| e.to_string_lossy().into_owned());
        let rules = [
            Some((tf("Leave Out This File: {0}", &[&path]), format!("/{}", plain(path.clone())))),
            folder.map(|f| (tf("Leave Out This Folder: {0}", &[&f]), format!("/{}", plain(f)))),
            ending.map(|e| (tf("Leave Out All: {0}", &[&format!("*.{e}")]), format!("*.{}", plain(e)))),
        ];
        let entry = |(title, rule): (String, String)| {
            let own = self.clone();
            let run = move || {
                own.app.change_or_keep(&own.web, |s| s.skip = Skip::new(s.skip.rules().iter().chain([&rule])));
                own.app.check_web(&own.web, true);
            };
            Entry::Choice(Choice { symbol: "filter", ..Choice::new(title, || false, run) })
        };
        rules.into_iter().flatten().map(entry).collect()
    }

    // ── Doing it ──

    fn act(self: &Rc<Self>, n: usize) {
        if !self.acts[n].is_visible() || !self.acts[n].is_sensitive() {
            return;
        }
        let (app, web) = (self.app.clone(), self.web.clone());
        match (self.page.get(), n) {
            (Page::Send, 0) => self.send_chosen(self.chosen()),
            (Page::Newer | Page::OnlyThere, 0) => self.fetch_these(self.chosen()),
            (Page::Both, 0) => self.send_chosen(self.meant()),
            (Page::Both, 1) => self.fetch_these(self.meant()),
            (Page::Both, _) => {
                let paths = self.meant().into_iter().filter(|r| r.state == State::Unchecked).map(|r| r.path).collect::<Vec<_>>();
                let all = self.rows.borrow().iter().filter(|r| r.state == State::Unchecked).map(|r| r.path.clone()).collect();
                let paths = if paths.is_empty() { all } else { paths };
                spawn(async move { app.check_web_contents(&web, paths).await });
            }
            (Page::History, _) => {
                if let Some((path, Some(sum))) = self.event().map(|e| (e.path, e.before)) {
                    let own = self.clone();
                    spawn(async move {
                        let text = t("The file on this computer stays as it is. What is on the server now can be put back from the history.");
                        if dialogs::confirm(&own.window, &tf("Put the earlier version of {0} back on the server?", &[&path.display()]), text, t("Put Back"), false).await {
                            app.restore_there(&web, &path, &sum);
                        }
                    });
                }
            }
            (Page::LeftOut, _) => app.web_settings(&web.site.borrow().clone()),
            (_, 1) => {
                let button = &self.acts[1];
                menu::popup(&app, button, Some((0.0, 0.0)), self.leave_out_choices());
            }
            _ => {}
        }
    }

    fn send_chosen(self: &Rc<Self>, rows: Vec<Row>) {
        let own = self.clone();
        spawn(async move {
            let deleted: Vec<String> = rows.iter().filter(|r| r.here.is_none()).map(|r| r.path.display().to_string()).collect();
            if !deleted.is_empty() {
                let text =
                    format!("{}\n\n{}", super::tools::list_of_problems(&deleted), t("A server has no Trash. The last versions stay in the history on this computer for 30 days."));
                if !dialogs::confirm_unlikely(&own.window, &tf("Delete on the server: {0}", &[&deleted.len()]), &text, t("Delete")).await {
                    return;
                }
            }
            own.forget(&rows);
            own.app.send_rows(&own.web, rows).await;
        });
    }

    /// The decision is over with the work, so the next change begins from the start.
    fn forget(&self, rows: &[Row]) {
        let mut decided = self.decided.borrow_mut();
        decided.retain(|path, _| !rows.iter().any(|r| r.path == *path));
    }

    /// What is on the server wins. When it is not there any more, the file here goes to the Trash.
    fn fetch_these(self: &Rc<Self>, rows: Vec<Row>) {
        self.forget(&rows);
        let (gone, rows): (Vec<_>, Vec<_>) = rows.into_iter().partition(|r| r.there.is_none());
        let (own, web) = (self.clone(), self.web.clone());
        spawn(async move {
            if !gone.is_empty() {
                let names: Vec<String> = gone.iter().map(|r| r.here_path.display().to_string()).collect();
                let text = format!("{}\n\n{}", super::tools::list_of_problems(&names), t("On the server they do not exist any more."));
                if !dialogs::confirm(&own.window, &tf("Move to the Trash here: {0}", &[&gone.len()]), &text, t("Move to Trash"), true).await {
                    return;
                }
                let (books, here) = (web.books.clone(), web.site.borrow().here.clone());
                let work = move |cancel: &Cancel| {
                    for row in &gone {
                        cancel.check()?;
                        trash::put(&here.join(&row.here_path))?;
                        books.record().forget(&row.path);
                    }
                    books.record().keep();
                    Ok(())
                };
                own.app.work(t("Move to Trash"), t("Deleting…"), work).await;
                own.app.refresh_web(&web);
            }
            if !rows.is_empty() {
                let title = tf("Downloading from {0}", &[&web.site.borrow().name]);
                own.app.carry_web(&web, title, How::ByHand, rows.into_iter().map(|r| (Task::Fetch, r)).collect()).await;
            }
        });
    }
}

impl App {
    pub fn open_site_window(self: &Rc<Self>, web: &Rc<Web>) {
        self.open_site_page(web, None);
    }

    pub fn open_web_history(self: &Rc<Self>, web: &Rc<Web>) {
        self.open_site_page(web, Some(Page::History));
    }

    fn open_site_page(self: &Rc<Self>, web: &Rc<Web>, page: Option<Page>) {
        let open = self.site_windows().into_iter().find(|w| Rc::ptr_eq(&w.web, web));
        let is_new = open.is_none();
        let own = open.unwrap_or_else(|| {
            let own = SiteWindow::build(self, web);
            self.webs.windows.borrow_mut().push(own.clone());
            own
        });
        own.window.present();
        let first = page.unwrap_or_else(|| {
            let has = |page: Page| own.count_of(page) > 0;
            if !has(Page::Send) && has(Page::Both) { Page::Both } else { Page::Send }
        });
        own.go_to(first);
        if is_new && page.is_none() && !web.is_looking() {
            self.check_web(web, true);
        }
    }

    pub fn show_site_windows(&self, web: &Rc<Web>) {
        self.site_windows().iter().filter(|w| Rc::ptr_eq(&w.web, web)).for_each(SiteWindow::show);
    }

    fn site_windows(&self) -> Vec<Rc<SiteWindow>> {
        self.webs.windows.borrow().clone()
    }

    /// Where a question about a server belongs: over the window of its website, unless the user is in the main one.
    pub fn window_of_server(&self, server: &margib_core::sites::Site) -> gtk::Window {
        if self.window.is_active() {
            return self.window.clone().upcast();
        }
        self.site_windows().iter().find(|w| w.web.site.borrow().server == *server).map_or_else(|| self.window.clone().upcast(), |w| w.window.clone())
    }

    fn site_window_closed(self: &Rc<Self>, own: &Rc<SiteWindow>) {
        self.webs.windows.borrow_mut().retain(|w| !Rc::ptr_eq(w, own));
        let id = own.web.id();
        if !self.websites().iter().any(|s| s.id == id) {
            self.close_web(&own.web);
        }
    }

    /// Whether the panels show a folder here and one on a server where websites live.
    pub fn meets_server(&self) -> bool {
        self.web_here().is_some() || self.pair().is_some()
    }

    /// In place of synchronizing, when one of the panels is on a server where websites live.
    pub fn compare_with_server(self: &Rc<Self>) -> bool {
        if let Some(web) = self.web_here() {
            self.open_site_window(&web);
            return true;
        }
        let Some(site) = self.pair() else { return false };
        // The same two folders have the same record the next time, also without being saved
        let words = format!("{}\n{}\n{}", site.server.address(), site.there.display(), site.here.display());
        let id = margib_core::www::kept::hex(&openssl::sha::sha256(words.as_bytes())[..8]);
        let site = margib_core::www::site::Website { id, ..site };
        let app = self.clone();
        spawn(async move {
            if let Some(web) = app.open_web(&site).await {
                app.open_site_window(&web);
            }
        });
        true
    }
}
