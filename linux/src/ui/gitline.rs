//! The line for commands in the Git window: a field with suggestions, the output above it, and a question before
//! something gets lost. No shell takes part, see [`margib_core::git::typed`].

use super::dialogs::{self, Answer};
use super::git::Desk;
use super::gitwindow::{GitWindow, Page};
use super::icons::Icon;
use super::past::day;
use super::style::{background, icon_color, rgba, spawn, theme};
use super::tools::button;
use super::{label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, glib, pango};
use margib_core::git::losses::{Danger, Losses, MOST as MOST_COMMITS};
use margib_core::git::screen::{Look, MOST as MOST_BYTES, Piece, Reader, Screen};
use margib_core::git::suggest::{About, Kind, Known, Suggestion};
use margib_core::git::typed::{self, Order, Unclear, Verdict, Why};
use margib_core::git::{Problem, address, branches::Refs};
use margib_core::names::{date_text, decimal};
use margib_core::syntax::Role;
use margib_core::text::{t, tf};
use margib_core::{store, trash};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Commands that were typed, with the folder of the repository in front
const HISTORY: &str = "git-line.txt";
/// Programs that the user lets run under the name of Git
const PROGRAMS: &str = "git-programs.txt";
const MOST_LINES: usize = 200;
/// So much is shown at once, so that the window answers in between
const AT_ONCE: usize = 1 << 16;
/// While more is coming than can be shown, only a little of it is, so that the window has time for the user
const IN_FLOOD: usize = 1 << 13;

type Run = Box<dyn Fn(&Rc<GitWindow>)>;

pub struct Line {
    /// The bar with the field; notes of the window come behind it
    pub bar: gtk::Box,
    field: gtk::Entry,
    pub list: gtk::ListBox,
    /// The output of the last command
    pub pane: gtk::Box,
    title: gtk::Label,
    result: gtk::Label,
    note: gtk::Label,
    ways: gtk::Box,
    output: gtk::TextView,
    scroll: gtk::ScrolledWindow,
    copy: gtk::Button,
    stop: gtk::Button,
    close: gtk::Button,
    /// Where commands work: the folder of the panel from which the window was opened
    folder: RefCell<PathBuf>,
    known: RefCell<Known>,
    /// For which state of the repository the branches were copied
    refs: RefCell<Option<Rc<Refs>>>,
    shown: RefCell<Vec<Suggestion>>,
    number: Cell<u32>,
    history: RefCell<Vec<String>>,
    /// The place in the history while the arrows go through it
    place: Cell<Option<usize>>,
    /// The text comes from this program and asks for no suggestions
    is_set: Cell<bool>,
    is_running: Cell<bool>,
    /// Counts what was shown, because a long output still comes in when the next command is there already
    turn: Cell<u32>,
}

/// How a question about losses was answered.
#[derive(Clone, Copy, PartialEq)]
enum Yes {
    Run,
    Trash,
}

impl Line {
    pub fn new() -> Self {
        let make = |title: &str| button(title, "button", || ());
        let bar = gtk::Box::builder().spacing(8).css_classes(["gitline"]).build();
        let icon = Icon::new("terminalHere", 17);
        icon.set_color(icon_color("color", super::commands::own_color("terminalHere")));
        bar.append(&icon);
        bar.append(&label("git", "gitword"));
        let field = gtk::Entry::builder().hexpand(true).has_frame(false).placeholder_text(t("type a command, for example status or log")).build();
        field.update_property(&[gtk::accessible::Property::Label(t("Git Command"))]);
        bar.append(&field);
        let list = gtk::ListBox::builder()
            .css_classes(["suggestions"])
            .halign(gtk::Align::Start)
            .valign(gtk::Align::End)
            .selection_mode(gtk::SelectionMode::Single)
            .can_focus(false)
            .visible(false)
            .build();

        let pane = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).overflow(gtk::Overflow::Hidden).visible(false).build();
        let head = gtk::Box::builder().spacing(10).css_classes(["diffhead"]).build();
        let title = gtk::Label::builder().xalign(0.0).ellipsize(pango::EllipsizeMode::End).css_classes(["gitcommand"]).build();
        let result = label("", "dim");
        result.set_hexpand(true);
        let (stop, copy, close) = (make(t("Cancel")), make(t("Copy Output")), make(t("Close")));
        head.append(&title);
        head.append(&result);
        [&stop, &copy, &close].into_iter().for_each(|b| head.append(b));
        pane.append(&head);
        let note = gtk::Label::builder().xalign(0.0).wrap(true).selectable(true).can_focus(false).css_classes(["words"]).visible(false).build();
        pane.append(&note);
        let ways = gtk::Box::builder().spacing(8).css_classes(["ways"]).visible(false).build();
        pane.append(&ways);
        let output = gtk::TextView::builder().editable(false).cursor_visible(false).monospace(true).css_classes(["message", "output"]).build();
        output.update_property(&[gtk::accessible::Property::Label(t("Output"))]);
        let scroll = gtk::ScrolledWindow::builder().child(&output).vexpand(true).build();
        pane.append(&scroll);
        Line {
            bar,
            field,
            list,
            pane,
            title,
            result,
            note,
            ways,
            output,
            scroll,
            copy,
            stop,
            close,
            folder: Default::default(),
            known: Default::default(),
            refs: Default::default(),
            shown: Default::default(),
            number: Default::default(),
            history: Default::default(),
            place: Default::default(),
            is_set: Default::default(),
            is_running: Default::default(),
            turn: Default::default(),
        }
    }

    pub fn has_focus(&self) -> bool {
        self.field.delegate().is_some_and(|text| text.has_focus())
    }

    pub fn focus(&self) {
        self.field.grab_focus();
    }

    fn set_text(&self, text: &str) {
        self.is_set.set(true);
        self.field.set_text(text);
        self.field.set_position(-1);
        self.is_set.set(false);
    }

    fn hide_list(&self) {
        self.number.set(self.number.get() + 1);
        self.list.set_visible(false);
    }

    fn chosen(&self) -> usize {
        self.list.selected_row().map_or(0, |r| r.index() as usize)
    }

    fn choose(&self, by: i32) {
        let count = self.shown.borrow().len() as i32;
        let next = (self.chosen() as i32 + by).rem_euclid(count.max(1));
        self.list.select_row(self.list.row_at_index(next).as_ref());
        if let Some(one) = self.shown.borrow().get(next as usize) {
            self.field.announce(&format!("{} {}", one.name, about(one)), gtk::AccessibleAnnouncementPriority::Medium);
        }
    }

    /// An explanation in the place of an output, with buttons for what can be done.
    fn explain(&self, own: &Rc<GitWindow>, command: &str, text: &str, ways: Vec<(String, Run)>) {
        self.show_pane(command);
        self.note.set_text(text);
        self.note.set_visible(true);
        self.scroll.set_visible(false);
        self.copy.set_visible(false);
        for (n, (title, run)) in ways.into_iter().enumerate() {
            let own = Rc::downgrade(own);
            let way = button(&title, if n == 0 { "primary" } else { "button" }, move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            });
            self.ways.append(&way);
            self.ways.set_visible(true);
        }
        self.field.announce(text, gtk::AccessibleAnnouncementPriority::Medium);
    }

    fn show_pane(&self, command: &str) {
        self.turn.set(self.turn.get() + 1);
        self.title.set_text(&format!("git {}", address::cleaned(command)));
        self.result.set_text("");
        self.note.set_visible(false);
        while let Some(way) = self.ways.first_child() {
            self.ways.remove(&way);
        }
        self.ways.set_visible(false);
        self.output.buffer().set_text("");
        self.scroll.set_visible(true);
        self.copy.set_visible(true);
        self.stop.set_visible(false);
        self.pane.set_visible(true);
    }

    /// Adds what has come since the last time. Says whether there is more.
    fn show_output(&self, screen: &Mutex<Screen>) -> bool {
        let buffer = self.output.buffer();
        let (pieces, is_cut) = {
            let mut screen = screen.lock().unwrap();
            let is_flood = self.is_running.get() && screen.size() > 4 * AT_ONCE;
            screen.take(if is_flood { IN_FLOOD } else { AT_ONCE })
        };
        if is_cut {
            buffer.set_text("");
            self.note.set_text(t("Only the last 5 MB are shown."));
            self.note.set_visible(true);
        }
        let bar = self.scroll.vadjustment();
        let is_at_end = bar.value() + bar.page_size() >= bar.upper() - 2.0;
        let mut end = buffer.end_iter();
        for Piece { text, look } in &pieces {
            match self.tag(*look) {
                Some(tag) => buffer.insert_with_tags(&mut end, text, &[&tag]),
                None => buffer.insert(&mut end, text),
            }
        }
        // Letters take up to four bytes, and this only has to be about right
        let extra = buffer.char_count() - MOST_BYTES as i32;
        if extra > 0 {
            let mut to = buffer.iter_at_offset(extra);
            to.forward_line();
            buffer.delete(&mut buffer.start_iter(), &mut to);
        }
        // While it runs, the newest is what the user waits for
        if is_at_end && self.is_running.get() && !pieces.is_empty() {
            let mark = buffer.create_mark(None, &buffer.end_iter(), false);
            self.output.scroll_to_mark(&mark, 0.0, false, 0.0, 1.0);
            buffer.delete_mark(&mark);
        }
        screen.lock().unwrap().size() > 0
    }

    fn tag(&self, look: Look) -> Option<gtk::TextTag> {
        if look == Look::default() {
            return None;
        }
        let table = self.output.buffer().tag_table();
        let theme = theme();
        let c = &theme.color;
        let name = format!("{} {:?} {} {} {}", theme.id, look.color, look.is_bold, look.is_dim, look.is_reversed);
        if let Some(tag) = table.lookup(&name) {
            return Some(tag);
        }
        let color = match look.color {
            Some(1) => c.bad,
            Some(2) => c.good,
            Some(3) => c.warn,
            Some(4) => c.info,
            Some(5) => theme.code(Role::Keyword),
            Some(6) => c.accent,
            Some(0) => c.dim,
            _ if look.is_dim => c.dim,
            _ => c.text,
        };
        let tag = gtk::TextTag::builder().name(name).foreground_rgba(&rgba(color)).build();
        if look.is_bold {
            tag.set_weight(700);
        }
        if look.is_reversed {
            tag.set_background_rgba(Some(&rgba(c.words(color))));
            tag.set_foreground_rgba(Some(&rgba(c.text)));
        }
        table.add(&tag);
        Some(tag)
    }

    /// Something that looks like the identifier of a commit, at a place in the output.
    fn commit_at(&self, x: f64, y: f64) -> Option<String> {
        let (x, y) = self.output.window_to_buffer_coords(gtk::TextWindowType::Widget, x as i32, y as i32);
        let place = self.output.iter_at_location(x, y)?;
        let is_part = |c: char| c.is_ascii_hexdigit() && !c.is_ascii_uppercase();
        let (mut from, mut to) = (place, place);
        // The sign behind an iterator belongs to it
        if !is_part(place.char()) {
            return None;
        }
        while to.forward_char() && is_part(to.char()) {}
        while from.backward_char() {
            if !is_part(from.char()) {
                from.forward_char();
                break;
            }
        }
        let word = self.output.buffer().text(&from, &to, false).to_string();
        let is_alone = |c: char| !c.is_alphanumeric() && c != '-' && c != '_';
        let mut before = from;
        let is_word = (!before.backward_char() || is_alone(before.char())) && (to.is_end() || is_alone(to.char()));
        Some(word).filter(|w| is_word && (7..=40).contains(&w.len()) && w.contains(|c: char| c.is_ascii_digit()))
    }
}

/// What a suggestion is for, in the language of the program.
fn about(one: &Suggestion) -> String {
    match &one.about {
        About::Words(key) => t(key).into(),
        About::Person(name, time) => {
            let text = format!("{name}, {}", day(*time));
            if one.kind == Kind::ServerBranch { format!("{text}, {}", t("on the server|branch")) } else { text }
        }
        About::Text(text) => text.clone(),
        About::Nothing => String::new(),
    }
}

fn row(one: &Suggestion) -> gtk::Box {
    let symbol = match one.kind {
        Kind::Command | Kind::Option => "terminalHere",
        Kind::Branch => "gitWindow",
        Kind::ServerBranch | Kind::Server => "cloud",
        Kind::Tag => "tags",
        Kind::Shelved => "gitAside",
        Kind::File => "documents",
    };
    let line = gtk::Box::builder().spacing(9).build();
    line.append(&Icon::new(symbol, 15));
    let name = gtk::Label::builder().label(&one.name).ellipsize(pango::EllipsizeMode::Middle).max_width_chars(46).css_classes(["mono"]).build();
    let found = pango::AttrList::new();
    if one.found.1 > one.found.0 {
        // Seen on a chosen row too, in every theme
        for mut mark in [pango::Attribute::from(pango::AttrInt::new_weight(pango::Weight::Bold)), pango::AttrInt::new_underline(pango::Underline::Single).into()] {
            mark.set_start_index(one.found.0 as u32);
            mark.set_end_index(one.found.1 as u32);
            found.insert(mark);
        }
    }
    name.set_attributes(Some(&found));
    line.append(&name);
    let text = gtk::Label::builder().label(about(one)).ellipsize(pango::EllipsizeMode::End).hexpand(true).xalign(0.0).css_classes(["about"]).build();
    line.append(&text);
    let key = label("Tab", "tabkey");
    line.append(&key);
    line
}

impl GitWindow {
    pub(super) fn connect_line(self: &Rc<Self>) {
        let line = &self.line;
        let on = |run: fn(&Rc<GitWindow>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        self.take_folder();
        let root = self.repo.place.root.to_string_lossy().into_owned();
        *line.history.borrow_mut() = store::read_lines(HISTORY).iter().filter_map(|l| l.split_once('\t')).filter(|l| l.0 == root).map(|l| l.1.to_string()).collect();
        self.count_commands();

        let changed = on(|w| w.suggest());
        line.field.connect_changed(move |_| changed());
        let own = Rc::downgrade(self);
        line.field.add_controller(super::keys::first(move |key, _, state| {
            let Some(own) = own.upgrade() else { return glib::Propagation::Proceed };
            if own.line_key(key, state) { glib::Propagation::Stop } else { glib::Propagation::Proceed }
        }));
        let focus = gtk::EventControllerFocus::new();
        let entered = on(|w| w.read_files());
        focus.connect_enter(move |_| entered());
        let left = on(|w| w.line.hide_list());
        focus.connect_leave(move |_| left());
        line.field.add_controller(focus);
        let own = Rc::downgrade(self);
        line.list.connect_row_activated(move |_, row| {
            if let Some(own) = own.upgrade() {
                own.take_suggestion(row.index() as usize);
            }
        });
        let close = on(|w| {
            w.line.pane.set_visible(false);
            w.line.output.buffer().set_text("");
            w.line.focus();
        });
        line.close.connect_clicked(move |_| close());
        let stop = on(|w| w.cancel());
        line.stop.connect_clicked(move |_| stop());
        let copy = on(|w| {
            let buffer = w.line.output.buffer();
            w.window.clipboard().set_text(&buffer.text(&buffer.start_iter(), &buffer.end_iter(), false));
            w.say(t("Copied."));
        });
        line.copy.connect_clicked(move |_| copy());

        let click = gtk::GestureClick::new();
        let own = Rc::downgrade(self);
        click.connect_released(move |_, count, x, y| {
            let Some(own) = own.upgrade().filter(|w| count == 1 && !w.line.output.buffer().has_selection()) else { return };
            if let Some(id) = own.line.commit_at(x, y) {
                own.open_commit(id);
            }
        });
        line.output.add_controller(click);
        let motion = gtk::EventControllerMotion::new();
        let own = Rc::downgrade(self);
        motion.connect_motion(move |_, x, y| {
            if let Some(own) = own.upgrade() {
                own.line.output.set_cursor_from_name(Some(if own.line.commit_at(x, y).is_some() { "pointer" } else { "text" }));
            }
        });
        line.output.add_controller(motion);
    }

    /// Commands work in the folder of the panel, as in a terminal there.
    pub(super) fn take_folder(&self) {
        let root = &self.repo.place.root;
        let folder = self.app.panel(self.app.active()).path();
        let folder = if folder.starts_with(root) { folder } else { root.clone() };
        set_tip(&self.line.field, &format!("{}   Ctrl+L", tf("Works in {0}", &[&folder.display()])));
        self.line.folder.replace(folder);
    }

    fn open_commit(self: &Rc<Self>, name: String) {
        let own = self.clone();
        spawn(async move {
            let found = own.app.run_git(&Desk::Window(own.clone()), &own.repo, "Git", None, move |r, _| r.commit_of(&name)).await;
            if let Some(Some(id)) = found {
                own.go_to(Page::Commit(id));
            }
        });
    }

    fn count_commands(&self) {
        let mut counts: HashMap<String, usize> = HashMap::new();
        for line in self.line.history.borrow().iter() {
            *counts.entry(line.split(' ').next().unwrap_or_default().into()).or_default() += 1;
        }
        self.line.known.borrow_mut().counts = Arc::new(counts);
    }

    fn line_key(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) -> bool {
        let line = &self.line;
        if state.intersects(gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::ALT_MASK) {
            return false;
        }
        let is_open = line.list.is_visible();
        let is_at_end = line.field.position() == i32::from(line.field.text_length());
        match key {
            gdk::Key::Return | gdk::Key::KP_Enter | gdk::Key::ISO_Enter => {
                line.hide_list();
                self.start_line();
            }
            gdk::Key::Tab if is_open => self.take_suggestion(line.chosen()),
            gdk::Key::Right if is_open && is_at_end && line.field.selection_bounds().is_none() => self.take_suggestion(line.chosen()),
            gdk::Key::Escape if is_open => line.hide_list(),
            gdk::Key::Escape => drop(self.focus_list()),
            gdk::Key::Up if is_open => line.choose(-1),
            gdk::Key::Down if is_open => line.choose(1),
            gdk::Key::Up => self.browse(true),
            gdk::Key::Down => self.browse(false),
            _ => return false,
        }
        true
    }

    /// Goes through the commands that were typed before, from the newest on.
    fn browse(&self, is_back: bool) {
        let line = &self.line;
        let history = line.history.borrow();
        if line.place.get().is_none() && !line.field.text().is_empty() {
            return;
        }
        let place = line.place.get().unwrap_or(history.len());
        let next = if is_back { place.checked_sub(1).unwrap_or(0) } else { place + 1 };
        let text = history.get(next).cloned().unwrap_or_default();
        line.place.set((next < history.len()).then_some(next));
        line.set_text(&text);
    }

    fn take_suggestion(self: &Rc<Self>, n: usize) {
        let text = self.line.shown.borrow().get(n).map(|s| s.line.clone());
        if let Some(text) = text {
            self.line.field.set_text(&text);
            self.line.focus();
            self.line.field.set_position(-1);
        }
    }

    /// Reads the names of all files before the first of them is wanted.
    fn read_files(self: &Rc<Self>) {
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (known, folder) = (self.known(), self.line.folder.borrow().clone());
        spawn(async move { drop(background(move || repository.files_kept(&folder, &known).map(drop)).await) });
    }

    pub(super) fn forget_files(self: &Rc<Self>) {
        self.line.known.borrow().kept.forget_files();
        if self.line.has_focus() {
            self.read_files();
        }
    }

    /// The window shares what it has read already.
    fn known(self: &Rc<Self>) -> Known {
        let line = &self.line;
        let refs = self.repo.refs.borrow().clone();
        let mut known = line.known.borrow_mut();
        if !line.refs.borrow().as_ref().is_some_and(|r| Rc::ptr_eq(r, &refs)) {
            known.refs = Arc::new((*refs).clone());
            line.refs.replace(Some(refs));
        }
        if let Some(status) = self.repo.status.borrow().as_ref()
            && !known.changed.iter().eq(status.changes.iter().map(|c| &c.path))
        {
            known.changed = Arc::new(status.changes.iter().map(|c| c.path.clone()).collect());
        }
        known.clone()
    }

    /// Looks what fits the typed text. An answer to an older text is thrown away.
    fn suggest(self: &Rc<Self>) {
        let line = &self.line;
        line.number.set(line.number.get() + 1);
        if line.is_set.get() {
            return line.list.set_visible(false);
        }
        line.place.set(None);
        let text = line.field.text().to_string();
        let Some(repository) = self.app.repository(&self.repo).filter(|_| !text.trim().is_empty()) else { return line.list.set_visible(false) };
        let (own, number, known, folder) = (self.clone(), line.number.get(), self.known(), line.folder.borrow().clone());
        spawn(async move {
            let find = move || {
                let mut known = known;
                if known.names.builtin.is_empty() {
                    known.names = Arc::new(repository.names()?);
                }
                if text.trim_start().starts_with("stash") || text.contains(" stash") {
                    known.shelf = Arc::new(repository.shelved()?.into_iter().map(|s| s.commit.subject).collect());
                }
                Ok::<_, Problem>((repository.suggest(&folder, &text, &known)?, known.names))
            };
            let Ok((found, names)) = background(find).await else { return };
            let line = &own.line;
            line.known.borrow_mut().names = names;
            if line.number.get() == number && line.has_focus() && line.field.position() == i32::from(line.field.text_length()) {
                own.show_suggestions(found);
            }
        });
    }

    fn show_suggestions(&self, found: Vec<Suggestion>) {
        let line = &self.line;
        line.list.remove_all();
        found.iter().for_each(|one| line.list.append(&row(one)));
        line.list.set_visible(!found.is_empty());
        line.shown.replace(found);
        line.list.select_row(line.list.row_at_index(0).as_ref());
    }

    // ── Running ──

    fn remember(&self, text: &str) {
        // Nothing with a password is kept
        if address::cleaned(text) != text || text.contains('\n') {
            return;
        }
        let root = self.repo.place.root.to_string_lossy().replace(['\n', '\t'], " ");
        {
            let mut history = self.line.history.borrow_mut();
            history.retain(|l| l != text);
            history.push(text.into());
            let extra = history.len().saturating_sub(MOST_LINES);
            history.drain(..extra);
        }
        self.count_commands();
        let mut lines = store::read_lines(HISTORY);
        lines.retain(|l| l.split_once('\t').is_some_and(|l| l.0 != root));
        lines.extend(self.line.history.borrow().iter().map(|l| format!("{root}\t{l}")));
        store::write_lines(HISTORY, lines);
    }

    fn start_line(self: &Rc<Self>) {
        let text = self.line.field.text().trim().to_string();
        if text.is_empty() {
            return;
        }
        if self.is_working() {
            return self.say(t("Another command is still running."));
        }
        let own = self.clone();
        spawn(async move { own.run_line(text).await });
    }

    /// The way that is left for what this line cannot do: the text waits in the clipboard, nothing is started there.
    fn terminal_way(&self, text: &str) -> (String, Run) {
        let command = format!("git {text}");
        let run = move |own: &Rc<GitWindow>| {
            own.window.clipboard().set_text(&command);
            own.app.terminal_in(&own.line.folder.borrow(), "");
            own.say(t("The command is in the clipboard. Paste it in the Terminal."));
        };
        (t("Terminal").into(), Box::new(run))
    }

    async fn run_line(self: &Rc<Self>, text: String) {
        let line = &self.line;
        let text = text.strip_prefix("git ").map_or(text.as_str(), str::trim_start).to_string();
        let words = match typed::words(&text) {
            Ok(words) => words,
            Err(Unclear::Open) => return line.explain(self, &text, t("A quotation mark has no other half."), Vec::new()),
            Err(Unclear::Shell(sign)) => {
                let why = format!("{}  {}", sign, t("This line is only for commands of Git. Pipes and variables work in the Terminal."));
                return line.explain(self, &text, &why, vec![self.terminal_way(&text)]);
            }
        };
        let desk = Desk::Window(self.clone());
        let judge = move |r: &margib_core::git::Repository, _: &margib_core::Cancel| r.judge(&words, &r.names()?);
        let Some(verdict) = self.app.run_git(&desk, &self.repo, "Git", None, judge).await else { return };
        let order = match verdict {
            Verdict::Nothing => return,
            Verdict::Run(order) => order,
            Verdict::Foreign(order) => {
                if !self.allow(&order.name).await {
                    return;
                }
                order
            }
            Verdict::Refused(option) => {
                let why = tf("{0} leads to another repository or to other settings, so it works only in the Terminal.", &[&option]);
                return line.explain(self, &text, &why, vec![self.terminal_way(&text)]);
            }
            Verdict::NoSuch(name, like) => {
                let Some(like) = like else { return line.explain(self, &text, &tf("There is no command {0}.", &[&name]), Vec::new()) };
                let right = text.replacen(&name, &like, 1);
                let way = move |own: &Rc<GitWindow>| {
                    own.line.set_text(&right);
                    own.line.pane.set_visible(false);
                    own.line.focus();
                };
                let title = format!("git {like}");
                return line.explain(self, &text, &tf("There is no command {0}. Did you mean {1}?", &[&name, &like]), vec![(title, Box::new(way))]);
            }
            Verdict::Terminal(why) => return self.explain_terminal(&text, why),
        };
        let losses = self.ask_losses(&order).await;
        let Some(agreed) = losses else { return };
        self.remember(&text);
        line.set_text("");
        match agreed {
            Agreed::Trash(files) => self.trash_instead(&text, files).await,
            Agreed::Run(agreed) => self.run_order(text, order, agreed).await,
        }
    }

    fn explain_terminal(self: &Rc<Self>, text: &str, why: Why) {
        let first = text.split_whitespace().next().unwrap_or_default();
        let mut ways: Vec<(String, Run)> = Vec::new();
        if first == "commit" && why == Why::Editor {
            ways.push((t("Open Changes").into(), Box::new(|own| own.go_to(Page::Changes))));
        }
        if first == "rebase" && why == Why::Editor {
            ways.push((t("Put Unsent Commits in Order").into(), Box::new(|own| own.app.tidy_commits(&Desk::Window(own.clone()), &own.repo))));
        }
        ways.push(self.terminal_way(text));
        let why = match why {
            Why::Editor => t("This command opens an editor, so it works only in the Terminal."),
            Why::Asks => t("This command asks questions, so it works only in the Terminal."),
            Why::Programs => t("This command starts other programs, so it works only in the Terminal."),
        };
        self.line.explain(self, text, why, ways);
    }

    /// Asks once for each repository about a program that only has a name like a command of Git.
    async fn allow(&self, name: &str) -> bool {
        let entry = format!("{}\t{name}", self.repo.place.root.to_string_lossy().replace(['\n', '\t'], " "));
        let mut known = store::read_lines(PROGRAMS);
        if known.contains(&entry) {
            return true;
        }
        let text = tf("git-{0} is a program of its own on this computer and does not belong to Git. Nobody knows what it changes, and Undo may not help.", &[&name]);
        let yes = dialogs::confirm_unlikely(&self.window, t("Run This Program?"), &text, t("Run")).await;
        if yes {
            known.push(entry);
            store::write_lines(PROGRAMS, known);
        }
        yes
    }

    /// Asks when something would get lost. None is a no.
    async fn ask_losses(self: &Rc<Self>, order: &Order) -> Option<Agreed> {
        let desk = Desk::Window(self.clone());
        let (own, folder) = (order.clone(), self.line.folder.borrow().clone());
        let losses = self.app.run_git(&desk, &self.repo, "Git", None, move |r, _| r.losses(&own, &folder)).await?;
        let Some(losses) = losses else { return Some(Agreed::Run(None)) };
        match self.question(order, &losses).await? {
            Yes::Run => Some(Agreed::Run(Some(losses))),
            Yes::Trash => Some(Agreed::Trash(losses.files)),
        }
    }

    async fn question(&self, order: &Order, losses: &Losses) -> Option<Yes> {
        let (title, yes) = match losses.danger {
            Danger::Discard => (t("Discard Changes?"), t("Discard Changes").to_string()),
            Danger::Clean => (t("Delete Files?"), if losses.files.is_empty() { t("Delete").into() } else { tf("Delete {0}", &[&losses.files.len()]) }),
            Danger::Remove => (t("Delete Files?"), tf("Delete {0}", &[&losses.files.len()])),
            Danger::Force => (t("Write Over the Server?"), t("Write Over").into()),
            Danger::ServerDelete => (t("Delete on the Server?"), t("Delete on the Server").into()),
            Danger::Branch => (t("Delete or Move Branches?"), t("Go On Anyway").into()),
            Danger::Tag => (t("Delete or Move Tags?"), t("Go On Anyway").into()),
            Danger::Stash => (t("Delete Changes Put Aside?"), t("Delete").into()),
            Danger::Rewrite => (t("Change Commits That Were Sent?"), t("Change Anyway").into()),
            Danger::Rescue | Danger::Unknown => (t("Run This Command?"), t("Run Anyway").into()),
        };
        let (window, content) = dialogs::frame(&self.window, title, 560);
        window.set_modal(true);
        let words: Vec<&str> = order.words().collect();
        let command = gtk::Label::builder()
            .label(address::cleaned(&format!("git {}", words.join(" "))))
            .xalign(0.0)
            .wrap(true)
            .wrap_mode(pango::WrapMode::WordChar)
            .css_classes(["gitcommand"])
            .build();
        content.append(&command);
        let part = |text: &str, rows: Vec<(String, String)>, more: bool| {
            content.append(&dialogs::text(text));
            let list = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).css_classes(["details"]).build();
            let count = rows.len();
            for (name, about) in rows.into_iter().take(MOST_COMMITS) {
                let line = gtk::Box::builder().spacing(10).build();
                line.append(&gtk::Label::builder().label(name).xalign(0.0).hexpand(true).ellipsize(pango::EllipsizeMode::Middle).build());
                line.append(&label(&about, "dim"));
                list.append(&line);
            }
            if more || count > MOST_COMMITS {
                list.append(&label(&if count > MOST_COMMITS { tf("and {0} more", &[&(count - MOST_COMMITS)]) } else { "…".into() }, "dim"));
            }
            let scroll = gtk::ScrolledWindow::builder()
                .hscrollbar_policy(gtk::PolicyType::Never)
                .propagate_natural_height(true)
                .max_content_height(150)
                .child(&list)
                .css_classes(["card"])
                .build();
            content.append(&scroll);
        };
        let paths = |files: &[PathBuf]| files.iter().map(|f| (f.to_string_lossy().into_owned(), String::new())).collect::<Vec<_>>();
        if !losses.files.is_empty() {
            let count = losses.files.len();
            let text = match losses.danger {
                Danger::Clean => tf("These files are deleted: {0}", &[&count]),
                Danger::Remove => tf("These files go to the Trash and out of Git: {0}", &[&count]),
                _ => tf("These files lose their changes: {0}", &[&count]),
            };
            part(&text, paths(&losses.files), false);
        }
        if !losses.covered.is_empty() {
            part(&tf("These files are not in Git and are written over. They go to the Trash first: {0}", &[&losses.covered.len()]), paths(&losses.covered), false);
        }
        if !losses.names.is_empty() {
            let text = match losses.danger {
                Danger::ServerDelete => t("These branches and tags disappear from the server:"),
                Danger::Force => t("These branches of the server are written over:"),
                Danger::Tag => t("Tags:"),
                Danger::Stash => t("These changes put aside are deleted:"),
                _ => t("Branches:"),
            };
            part(text, losses.names.iter().map(|n| (n.clone(), String::new())).collect(), false);
        }
        if !losses.commits.is_empty() {
            let count = losses.commits.len();
            let more = if count == MOST_COMMITS { format!("{count}+") } else { count.to_string() };
            let text = match losses.danger {
                Danger::Force | Danger::ServerDelete => tf("These commits disappear from the server: {0}", &[&more]),
                Danger::Rewrite => tf("These commits are written anew: {0}", &[&more]),
                Danger::Discard => tf("These commits leave the branch: {0}", &[&more]),
                _ => tf("These commits are found nowhere else: {0}", &[&more]),
            };
            part(&text, losses.commits.iter().map(|c| (c.subject.clone(), format!("{}, {}", c.author, day(c.time)))).collect(), count == MOST_COMMITS);
        }
        let mut notes: Vec<String> = Vec::new();
        if losses.sent > 0 {
            notes.push(tf("So many of these commits are on the server already: {0}. Afterwards they can only be sent by force.", &[&losses.sent]));
        }
        if losses.danger == Danger::Rescue {
            notes.push(t("This removes the data from which Git finds lost commits. The points to go back to of this program stay.").into());
        }
        if losses.is_unknown {
            notes.push(t("It is not known what will disappear.").into());
        }
        if matches!(losses.danger, Danger::Force | Danger::ServerDelete) {
            if let Some(time) = self.repo.place.last_fetch() {
                notes.push(tf("This is what was there at the last look at the server: {0}.", &[&date_text(time)]));
            }
            if losses.danger == Danger::Force && !words.iter().any(|w| w.starts_with("--force-w")) {
                notes.push(t("Safer: --force-with-lease refuses when somebody has sent something new in the meantime.").into());
            }
            if words.contains(&"--mirror") {
                notes.push(t("The points to go back to of this program are sent as well.").into());
            }
            let ends: Vec<&str> = losses.ends.iter().take(3).map(|e| &e[..e.len().min(10)]).collect();
            notes.push(if ends.is_empty() {
                t("Undo does not change the server.").into()
            } else {
                tf("Undo does not change the server. What was there stays on this computer under {0}.", &[&ends.join(", ")])
            });
        } else if losses.can_undo {
            notes.push(if losses.danger == Danger::Remove { t("They can be brought back from the Trash.").into() } else { t("You can bring everything back with Undo.").into() });
        } else {
            notes.push(t("This cannot be undone.").into());
        }
        notes.iter().for_each(|n| content.append(&dialogs::text(n)));
        let (answer, receiver) = Answer::new(&window);
        let mut choices = vec![(t("Cancel"), "button", None), (yes.as_str(), "danger", Some(Yes::Run))];
        // Files that are only gone from their place are the better way
        if losses.danger == Danger::Clean && !losses.is_unknown {
            choices.push((t("Move to Trash"), "primary", Some(Yes::Trash)));
        }
        let made = dialogs::buttons(&content, &answer, &choices);
        window.set_default_widget(Some(&made[0]));
        window.present();
        made[0].grab_focus();
        receiver.await.ok()
    }

    async fn trash_instead(self: &Rc<Self>, text: &str, files: Vec<PathBuf>) {
        let (root, count) = (self.repo.place.root.clone(), files.len());
        let failed: Vec<String> = background(move || files.iter().filter_map(|f| trash::put(&root.join(f)).err().map(|e| format!("{}: {e}", f.display()))).collect()).await;
        self.app.repo_changed(&self.repo);
        if failed.is_empty() {
            self.say(&tf("Moved to the Trash: {0}", &[&count]));
        } else {
            self.line.explain(self, text, &failed.join("\n"), Vec::new());
        }
    }

    async fn run_order(self: &Rc<Self>, text: String, order: Order, agreed: Option<Losses>) {
        let line = &self.line;
        let start = Instant::now();
        line.show_pane(&text);
        let turn = line.turn.get();
        line.stop.set_visible(true);
        line.result.set_text(t("Running…"));
        line.is_running.set(true);
        let screen = Arc::new(Mutex::new(Screen::default()));
        let own = Rc::downgrade(self);
        let shown = screen.clone();
        let ticks = glib::timeout_add_local(Duration::from_millis(60), move || {
            let Some(own) = own.upgrade() else { return glib::ControlFlow::Break };
            own.line.show_output(&shown);
            glib::ControlFlow::Continue
        });
        let (into, folder) = (screen.clone(), line.folder.borrow().clone());
        let run = move |r: &margib_core::git::Repository, cancel: &margib_core::Cancel| {
            let last = r.last_step()?;
            let mut reader = Reader::default();
            let end = match r.run_typed(&order, &folder, agreed.as_ref(), cancel, &mut |part| {
                let pieces = reader.add(part);
                into.lock().unwrap().add(pieces);
            }) {
                // What gets lost is not what the user has seen any more
                Err(Problem::ChangedMeanwhile(_)) => End::Changed,
                Err(Problem::Cancelled) => End::Cancelled,
                code => End::Code(code?),
            };
            into.lock().unwrap().add(reader.finish());
            Ok((end, r.last_step()? != last))
        };
        let note = format!("git {}", text.split_whitespace().next().unwrap_or_default());
        let done = self.app.run_git(&Desk::Window(self.clone()), &self.repo, "Git", Some(&note), run).await;
        ticks.remove();
        line.is_running.set(false);
        line.stop.set_visible(false);
        let time = start.elapsed().as_secs_f64();
        let time = format!("{} s", decimal(if time < 10.0 { format!("{time:.2}") } else { format!("{time:.0}") }));
        // What went wrong before Git could begin was told in a window already
        let Some((end, can_undo)) = done else { return line.pane.set_visible(false) };
        let result = match end {
            End::Code(0) => time,
            End::Code(code) => format!("{time} · {}", tf("ended with code {0}", &[&code])),
            End::Cancelled => format!("{time} · {}", t("cancelled|git")),
            End::Changed => t("Something has changed in the meantime, so nothing was run. Run the command again.").into(),
        };
        line.result.set_text(&result);
        let is_shown = || line.turn.get() == turn;
        while is_shown() && line.show_output(&screen) {
            glib::timeout_future(Duration::from_millis(8)).await;
        }
        if is_shown() && line.output.buffer().char_count() == 0 && end == End::Code(0) && !line.note.is_visible() {
            line.note.set_text(t("Done. Git has nothing to say about it."));
            line.note.set_visible(true);
        }
        let name = format!("git {}", text.split_whitespace().next().unwrap_or_default());
        if can_undo {
            self.say_done(&name);
        } else {
            line.field.announce(&format!("{name}: {result}"), gtk::AccessibleAnnouncementPriority::Medium);
        }
        self.app.repo_changed(&self.repo);
        self.app.read_whole_repo(&self.repo);
    }
}

#[derive(PartialEq)]
enum End {
    Code(i32),
    Cancelled,
    /// Something else than what was agreed to would be lost
    Changed,
}

enum Agreed {
    Run(Option<Losses>),
    /// Move these files instead of running the command
    Trash(Vec<PathBuf>),
}
