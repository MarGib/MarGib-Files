//! Text in a window: for reading, and for editing once the user asks for it. Both have the same numbers,
//! colors and search; the switch keeps the place in the text.

use super::code::{CodeView, Span};
use super::find::{self, Found, Query};
use super::git::Desk;
use super::gitwindow::{GitWindow, Page};
use super::icons::Icon;
use super::menu::{Choice, Entry, popup};
use super::options::CodeOptions;
use super::phone::look::is_fetched;
use super::style::{background, spawn};
use super::{App, commands, dialogs, icon_button, label, set_tip};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::Cancel;
use margib_core::archives::place as archives;
use margib_core::git::past::{self, Seen};
use margib_core::git::{self, Repository, blame};
use margib_core::history;
use margib_core::lines::{self, Tool};
use margib_core::log::{Area, Noted};
use margib_core::names::{display_name, grouped, size_text};
use margib_core::place::{Place, Wish};
use margib_core::sites;
use margib_core::syntax::{Language, detect};
use margib_core::text::{t, tf};
use margib_core::textfile::{self, ENCODINGS, Encoding, LineEnd, TextFile};
use margib_core::theme::Color;
use margib_core::unsent::Draft;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::Duration;

/// Larger files are shown only in part, and only for reading.
pub const LARGEST: u64 = 100 << 20;
const LARGEST_EDITED: u64 = 50 << 20;
/// Larger files have no colors, and everything else stays quick.
const LARGEST_COLORED: usize = 8 << 20;
/// A line that is longer takes seconds to lay out, so the text is shown without wrapping and colors.
const LONGEST_COLORED: usize = 20_000;
const LISTED: usize = 5000;

const TOOLS: [&[(Tool, &str)]; 4] = [
    &[
        (Tool::SortUp, "Sort Lines A to Z"),
        (Tool::SortDown, "Sort Lines Z to A"),
        (Tool::Unique, "Remove Repeated Lines"),
        (Tool::NoEmpty, "Remove Empty Lines"),
        (Tool::TrimEnds, "Remove Spaces at Line Ends"),
        (Tool::Join, "Join Lines"),
    ],
    &[(Tool::Upper, "UPPERCASE"), (Tool::Lower, "lowercase"), (Tool::Title, "Title Case")],
    &[(Tool::TabsToSpaces, "Tabs to Spaces"), (Tool::SpacesToTabs, "Spaces to Tabs")],
    &[(Tool::FormatJson, "Format JSON"), (Tool::ShrinkJson, "Minify JSON"), (Tool::FormatXml, "Format XML"), (Tool::ShrinkXml, "Minify XML")],
];

pub struct Editor {
    app: Rc<App>,
    window: gtk::Window,
    path: PathBuf,
    /// Where the file is when this one is a copy out of an archive that can be changed, and the sum of its contents there
    origin: Option<(PathBuf, RefCell<Option<String>>)>,
    pub root: gtk::Box,
    view: CodeView,
    file: RefCell<TextFile>,
    language: Option<&'static Language>,
    has_colors: bool,
    editing: Cell<bool>,
    /// One step of indent: a tabulator or spaces, as the file has them
    step: RefCell<String>,

    edit: gtk::Button,
    save: gtk::Button,
    /// Tools that change the text
    changing: gtk::Box,
    /// Who changed the lines. Shown for a file in a repository.
    people: gtk::ToggleButton,
    place: gtk::Label,
    note: gtk::Label,
    encoding: gtk::Button,
    line_end: gtk::Button,

    bar: gtk::Box,
    replace_row: gtk::Box,
    find: gtk::Entry,
    with: gtk::Entry,
    count: gtk::Label,
    same_case: gtk::ToggleButton,
    whole_words: gtk::ToggleButton,
    is_regex: gtk::ToggleButton,
    in_selection: gtk::ToggleButton,
    marks: gtk::DrawingArea,
    results: gtk::ScrolledWindow,
    result_lines: gtk::StringList,

    found: RefCell<Vec<Found>>,
    /// The part of the text to search, kept by marks so it moves with changes
    within: RefCell<Option<(gtk::TextMark, gtk::TextMark)>>,
    wait: Cell<u32>,
    /// What the server does not have yet
    draft: RefCell<Option<Arc<Draft>>>,
}

fn tool_button(symbol: &str, title: &str, keys: &str) -> gtk::Button {
    let button = icon_button(symbol, 18, "tool");
    set_tip(&button, &if keys.is_empty() { title.to_string() } else { format!("{title} ({})", commands::show_keys(keys)) });
    button
}

fn toggle(text: &str, title: &str) -> gtk::ToggleButton {
    let button = gtk::ToggleButton::builder().label(text).css_classes(["toggle"]).focusable(false).valign(gtk::Align::Center).build();
    set_tip(&button, title);
    button
}

/// Only simple modifiers; locks and buttons of the mouse do not matter.
fn mods_of(state: gdk::ModifierType) -> gdk::ModifierType {
    state & (gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::SHIFT_MASK | gdk::ModifierType::ALT_MASK | gdk::ModifierType::SUPER_MASK)
}

/// The sum of a file in an archive as it is now.
async fn mark_in_archive(path: &Path) -> Option<String> {
    let (archive, path) = (archives::of(path)?, path.to_path_buf());
    background(move || archive.open(&Cancel::default()).ok().and_then(|_| archive.mark_of(&path))).await
}

impl Editor {
    pub fn new(app: &Rc<App>, window: &gtk::Window, path: &Path, file: TextFile) -> Rc<Editor> {
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        let language = detect(&name, file.text.lines().next().unwrap_or(""));
        let has_colors = file.text.len() <= LARGEST_COLORED && !file.text.lines().any(|l| l.len() > LONGEST_COLORED);
        let step = lines::step_of(&file.text).unwrap_or_else(|| if language.is_some_and(|l| l.uses_tabs) { "\t".into() } else { "    ".into() });
        let result_lines = gtk::StringList::new(&[]);
        let field = |tip: &str| {
            let entry = gtk::Entry::builder().css_classes(["field"]).width_chars(28).valign(gtk::Align::Center).build();
            entry.set_placeholder_text(Some(tip));
            entry.update_property(&[gtk::accessible::Property::Label(tip)]);
            entry
        };
        let status_button = || gtk::Button::builder().css_classes(["statusbutton"]).focusable(false).valign(gtk::Align::Center).build();
        let editor = Rc::new(Editor {
            app: app.clone(),
            window: window.clone(),
            path: path.to_path_buf(),
            origin: is_fetched(path)
                .then(|| app.origin_of(path))
                .and_then(|from| archives::of(&from).filter(|a| a.refuses(Wish::Write).is_none()).map(|a| (from.clone(), RefCell::new(a.mark_of(&from))))),
            root: gtk::Box::new(gtk::Orientation::Vertical, 0),
            view: CodeView::default(),
            language,
            has_colors,
            editing: Cell::new(false),
            step: RefCell::new(step),
            edit: gtk::Button::builder().css_classes(["button"]).focusable(false).valign(gtk::Align::Center).build(),
            save: gtk::Button::builder().label(t("Save")).css_classes(["primary"]).focusable(false).valign(gtk::Align::Center).visible(false).build(),
            changing: gtk::Box::builder().visible(false).build(),
            people: gtk::ToggleButton::builder().child(&Icon::new("person", 18)).css_classes(["toggle"]).focusable(false).visible(false).build(),
            place: label("", "status"),
            note: label("", "status"),
            encoding: status_button(),
            line_end: status_button(),
            bar: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["findbar"]).spacing(6).visible(false).build(),
            replace_row: gtk::Box::builder().spacing(4).visible(false).build(),
            find: field(t("Find")),
            with: field(t("Replace with:").trim_end_matches([':', '：', ' ', '\u{A0}'])),
            count: label("", "status"),
            same_case: toggle("Aa", t("Match Case")),
            whole_words: toggle("ab|", t("Whole Words")),
            is_regex: toggle(".*", t("Regular Expression")),
            in_selection: toggle("[…]", t("In Selection Only")),
            marks: gtk::DrawingArea::builder().width_request(6).halign(gtk::Align::End).can_target(false).build(),
            results: gtk::ScrolledWindow::builder().height_request(150).css_classes(["results"]).visible(false).build(),
            result_lines,
            found: Default::default(),
            within: Default::default(),
            wait: Default::default(),
            draft: Default::default(),
            file: RefCell::new(file),
        });
        editor.build();
        editor
    }

    fn build(self: &Rc<Self>) {
        let on = |button: &gtk::Button, act: fn(&Rc<Editor>)| {
            let editor = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(editor) = editor.upgrade() {
                    act(&editor);
                }
            });
        };
        // The bar with tools
        let tools = gtk::Box::builder().css_classes(["texttools"]).build();
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 7);
        line.append(&Icon::new("edit", 15));
        line.append(&label(t("Edit Text"), "name"));
        self.edit.set_child(Some(&line));
        set_tip(&self.edit, &format!("{} (F4)", t("Edit Text")));
        set_tip(&self.save, &format!("{} ({})", t("Save"), commands::show_keys("Ctrl+S")));
        on(&self.edit, |e| e.set_editing(true));
        on(&self.save, |e| {
            let editor = e.clone();
            spawn(async move {
                editor.save().await;
            });
        });
        let undo = tool_button("undo", t("Undo"), "Ctrl+Z");
        let redo = tool_button("redo", t("Redo"), "Ctrl+Shift+Z");
        on(&undo, |e| e.view.buffer().undo());
        on(&redo, |e| e.view.buffer().redo());
        let buffer = self.view.buffer();
        buffer.bind_property("can-undo", &undo, "sensitive").sync_create().build();
        buffer.bind_property("can-redo", &redo, "sensitive").sync_create().build();
        let tidy = tool_button("tidy", t("Tidy Up"), "");
        let own = Rc::downgrade(self);
        tidy.connect_clicked(move |button| {
            if let Some(editor) = own.upgrade() {
                popup(&editor.app, button, None, editor.tidy_menu());
            }
        });
        [&undo, &redo, &tidy].iter().for_each(|b| self.changing.append(*b));
        let search = tool_button("search", t("Find"), "Ctrl+F");
        on(&search, |e| e.open_find(false));
        for part in [self.edit.upcast_ref::<gtk::Widget>(), self.save.upcast_ref(), self.changing.upcast_ref(), search.upcast_ref()] {
            tools.append(part);
        }
        tools.append(&gtk::Box::builder().hexpand(true).build());
        set_tip(&self.people, t("Who Changed the Lines"));
        tools.append(&self.people);
        self.offer_people();
        type Switch = fn(&mut CodeOptions) -> &mut bool;
        let switches: [(&str, &str, Switch); 4] = [
            ("numbers", "Line Numbers", |o| &mut o.numbers),
            ("colors", "Syntax Colors", |o| &mut o.colors),
            ("wrap", "Wrap lines", |o| &mut o.wrap),
            ("spaces", "Show Spaces and Line Ends", |o| &mut o.spaces),
        ];
        for (symbol, title, switch) in switches {
            let on = *switch(&mut self.app.options().code.clone());
            let button = gtk::ToggleButton::builder().child(&Icon::new(symbol, 18)).active(on).css_classes(["toggle"]).focusable(false).build();
            set_tip(&button, t(title));
            let app = self.app.clone();
            button.connect_toggled(move |button| {
                app.change(|o| *switch(&mut o.code) = button.is_active());
                app.viewers.borrow().iter().for_each(|v| v.set_look());
            });
            tools.append(&button);
        }
        self.root.append(&tools);
        self.build_find();
        self.root.append(&self.bar);

        // The text
        let scroll = gtk::ScrolledWindow::builder().vexpand(true).child(&self.view).build();
        let body = gtk::Overlay::builder().child(&scroll).build();
        body.add_overlay(&self.marks);
        self.root.append(&body);
        self.root.append(&self.results);

        let status = gtk::Box::builder().css_classes(["textstatus"]).spacing(14).build();
        self.note.set_hexpand(true);
        for part in [self.place.upcast_ref::<gtk::Widget>(), self.note.upcast_ref()] {
            status.append(part);
        }
        status.append(&label(if self.has_colors { self.language.map_or(t("Plain Text"), |l| &l.name) } else { t("Large file, without colors") }, "status"));
        let own = Rc::downgrade(self);
        self.encoding.connect_clicked(move |button| {
            if let Some(editor) = own.upgrade() {
                popup(&editor.app, button, None, editor.encoding_menu());
            }
        });
        let own = Rc::downgrade(self);
        self.line_end.connect_clicked(move |button| {
            if let Some(editor) = own.upgrade() {
                popup(&editor.app, button, None, editor.line_end_menu());
            }
        });
        set_tip(&self.encoding, t("Encoding"));
        set_tip(&self.line_end, t("Line Ends"));
        status.append(&self.encoding);
        status.append(&self.line_end);
        self.root.append(&status);

        self.view.update_property(&[gtk::accessible::Property::Label(&self.name())]);
        self.show_text();
        self.set_look();
        self.view.set_editable(false);
        self.edit.set_visible(self.origin.is_some() || !is_fetched(&self.path));

        let own = Rc::downgrade(self);
        buffer.connect_changed(move |_| {
            if let Some(editor) = own.upgrade() {
                editor.found.borrow_mut().clear();
                editor.marks.queue_draw();
                editor.search_soon();
            }
        });
        let own = Rc::downgrade(self);
        buffer.connect_modified_changed(move |_| {
            if let Some(editor) = own.upgrade() {
                editor.show_title();
            }
        });
        // Both the cursor and the other end of the selection count
        for property in ["cursor-position", "has-selection"] {
            let own = Rc::downgrade(self);
            buffer.connect_notify_local(Some(property), move |_, _| {
                if let Some(editor) = own.upgrade() {
                    editor.show_status();
                    editor.search_soon();
                }
            });
        }
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, _, state| {
            let used = own.upgrade().is_some_and(|editor| editor.editing.get() && editor.typing_key(key, mods_of(state)));
            if used { glib::Propagation::Stop } else { glib::Propagation::Proceed }
        });
        self.view.add_controller(keys);
        // Ctrl and the wheel change the size of the text
        let wheel = gtk::EventControllerScroll::builder()
            .flags(gtk::EventControllerScrollFlags::VERTICAL | gtk::EventControllerScrollFlags::DISCRETE)
            .propagation_phase(gtk::PropagationPhase::Capture)
            .build();
        let own = Rc::downgrade(self);
        wheel.connect_scroll(move |wheel, _, by| match own.upgrade() {
            Some(editor) if wheel.current_event_state().contains(gdk::ModifierType::CONTROL_MASK) => {
                editor.resize(-by);
                glib::Propagation::Stop
            }
            _ => glib::Propagation::Proceed,
        });
        scroll.add_controller(wheel);
    }

    /// A version of the past has people too. Its file here is only a copy.
    fn place_in_git(&self) -> (PathBuf, Option<Seen>) {
        match past::seen(&self.app.origin_of(&self.path)) {
            Some(seen) => (seen.root.join(&seen.inside), Some(seen)),
            None => (self.path.clone(), None),
        }
    }

    fn offer_people(self: &Rc<Self>) {
        let file = self.file.borrow();
        if !self.app.options().git || !self.app.has_git() || file.is_cut || file.text.len() > blame::LARGEST || file.text.lines().count() > blame::LONGEST {
            return;
        }
        let (own, (path, _)) = (Rc::downgrade(self), self.place_in_git());
        spawn(async move {
            let is_in_git = background(move || path.parent().and_then(git::find).is_some()).await;
            if let Some(editor) = own.upgrade() {
                editor.people.set_visible(is_in_git);
            }
        });
        let own = Rc::downgrade(self);
        self.people.connect_toggled(move |button| {
            if let Some(editor) = own.upgrade() {
                if button.is_active() { editor.show_people() } else { editor.view.set_blame(None) }
            }
        });
        let own = Rc::downgrade(self);
        self.view.on_blame(move |id| {
            if let Some(editor) = own.upgrade() {
                let (app, id, root) = (editor.app.clone(), id.to_string(), editor.place_in_git().0);
                spawn(async move {
                    if let Some(repo) = app.repo_in(&root).await {
                        GitWindow::open(&app, &repo, Page::Commit(id));
                    }
                });
            }
        });
    }

    fn show_people(self: &Rc<Self>) {
        let (editor, (path, seen)) = (self.clone(), self.place_in_git());
        spawn(async move {
            let Some(repo) = editor.app.repo_in(&path).await else { return editor.people.set_active(false) };
            let Some(inside) = repo.place.relative(&path) else { return };
            let title = t("Who Changed the Lines");
            let look = move |r: &Repository, cancel: &Cancel| r.blame(seen.as_ref().map(|s| s.id.as_str()), &inside, cancel);
            match editor.app.run_git(&Desk::Main, &repo, title, Some(t("Reading…")), look).await {
                Some(blame) if editor.people.is_active() => editor.view.set_blame(Some(blame)),
                Some(_) => {}
                None => editor.people.set_active(false),
            }
        });
    }

    fn name(&self) -> String {
        margib_core::names::display_name(&self.path)
    }

    pub fn focus(&self) {
        self.view.grab_focus();
    }

    pub fn is_editing(&self) -> bool {
        self.editing.get()
    }

    /// Puts the text of the file on the screen, at its beginning.
    fn show_text(&self) {
        let buffer = self.view.buffer();
        buffer.begin_irreversible_action();
        buffer.set_text(&self.file.borrow().text);
        buffer.end_irreversible_action();
        // One copy of a large text is enough
        self.file.borrow_mut().text = String::new();
        buffer.set_modified(false);
        buffer.place_cursor(&buffer.start_iter());
        self.show_status();
        self.show_title();
    }

    pub fn set_look(&self) {
        let mut look = self.app.options().code;
        look.wrap &= self.has_colors || self.file.borrow().text.len() > LARGEST_COLORED;
        self.view.set_look(&look);
        self.view.set_language(self.language.filter(|_| look.colors && self.has_colors));
        self.view.set_tab(if *self.step.borrow() == "\t" { 4 } else { self.step.borrow().len() as i32 });
    }

    fn resize(&self, by: f64) {
        self.app.change(|o| o.code.size = if by == 0.0 { CodeOptions::SIZE } else { (o.code.size + by).clamp(8.0, 32.0) });
        self.app.viewers.borrow().iter().for_each(|v| v.set_look());
    }

    fn show_title(&self) {
        let sign = if self.view.buffer().is_modified() { "● " } else { "" };
        super::viewer::set_title(
            &self.window,
            &match sites::address_of(&self.path) {
                Some(address) => format!("{sign}{}", tf("{0} on {1}", &[&self.name(), &sites::host_of(&address)])),
                None => format!("{sign}{}", self.name()),
            },
        );
    }

    fn show_status(&self) {
        let buffer = self.view.buffer();
        let cursor = buffer.iter_at_mark(&buffer.get_insert());
        let mut text = tf("Line {0}, column {1}", &[&grouped(cursor.line() as i64 + 1), &(cursor.line_offset() + 1)]);
        let selected = self.view.selection();
        if !selected.is_empty() {
            text += &format!("   •   {}", tf("Selected: {0}", &[&grouped(selected.len() as i64)]));
        }
        self.place.set_text(&text);
        let file = self.file.borrow();
        self.encoding.set_label(file.encoding.name());
        self.line_end.set_label(file.line_end.name());
        self.line_end.set_sensitive(self.editing.get());
    }

    /// A short message in the bar at the bottom.
    fn say(&self, text: &str) {
        self.note.set_text(text);
        self.note.announce(text, gtk::AccessibleAnnouncementPriority::Medium);
    }

    // ── Editing ──

    /// Never by itself: only F4 and the button get here.
    pub fn set_editing(self: &Rc<Self>, on: bool) {
        // Changes in a copy that was fetched for a look would be lost
        if self.origin.is_none() && is_fetched(&self.path) {
            return dialogs::info(&self.window, &self.name(), t("This works only with files on a disk. Copy them first (F5)."));
        }
        if self.file.borrow().is_cut || self.file.borrow().text.len() as u64 > LARGEST_EDITED {
            return dialogs::info(&self.window, &self.name(), &tf("Files over {0} open only for reading.", &[&size_text(LARGEST_EDITED as i64)]));
        }
        self.editing.set(on);
        self.view.set_editable(on);
        self.edit.set_visible(!on);
        self.save.set_visible(on);
        self.changing.set_visible(on);
        self.replace_row.set_visible(on && self.replace_row.is_visible());
        self.show_status();
        self.focus();
    }

    /// Whether the file is saved now.
    pub async fn save(self: &Rc<Self>) -> bool {
        let title = self.name();
        let (before, mut encoding, line_end) = {
            let file = self.file.borrow();
            (file.modified, file.encoding, file.line_end)
        };
        let on_server = sites::address_of(&self.path).is_some();
        let path = self.path.clone();
        // The one on a server is compared when it is replaced
        let is_replaced = match &self.origin {
            Some((origin, mark)) => mark_in_archive(origin).await != *mark.borrow(),
            None => !on_server && background(move || textfile::modified(&path)).await.is_some_and(|now| Some(now) != before),
        };
        let text = self.view.text();
        if is_replaced && !dialogs::confirm_unlikely(&self.window, t("The file was changed by another program."), t("Saving replaces those changes."), t("Save anyway")).await {
            return false;
        }
        if encoding.encode(&text).is_none() {
            let question = match encoding.first_missing(&text) {
                Some((sign, line)) => tf("“{0}” in line {1} does not exist in {2}.", &[&sign, &line, &encoding.name()]),
                None => t("Some characters do not exist in this encoding.").to_string(),
            };
            if !dialogs::confirm(&self.window, &title, &question, t("Save as UTF-8"), false).await {
                return false;
            }
            encoding = Encoding::Utf8;
        }
        let path = self.path.clone();
        if on_server {
            let (own, text) = (path.clone(), text.clone());
            if let Ok(draft) = background(move || Draft::new(&own, &textfile::bytes(&text, encoding, line_end)?, before)).await {
                return self.send(draft, encoding).await;
            }
        }
        // What is typed while a slow disk writes would be taken for saved
        self.view.set_editable(false);
        if let Some((origin, mark)) = &self.origin
            && let Some(archive) = archives::of(origin)
        {
            let (to, own) = (origin.clone(), text.clone());
            let write = move |cancel: &Cancel| archive.save(&to, &textfile::bytes(&own, encoding, line_end)?, cancel).noted(Area::Archive, &to);
            let done = self.app.work(&title, t("Writing the archive…"), write).await;
            let Some(done) = done else {
                self.view.set_editable(self.editing.get());
                return false;
            };
            history::record(format!("{}: {title}", t("Save")), vec![done.step]);
            let now = mark_in_archive(origin).await;
            mark.replace(now);
            self.app.forget_contents(&self.path);
        }
        let saved = background(move || textfile::save(&path, &text, encoding, line_end).noted(Area::Other, &path)).await;
        self.view.set_editable(self.editing.get());
        match saved {
            Ok(modified) => {
                let mut file = self.file.borrow_mut();
                (file.modified, file.encoding) = (modified, encoding);
                drop(file);
                self.saved(&title);
                true
            }
            Err(e) => {
                dialogs::info(&self.window, if on_server { t("Not saved on the server") } else { &title }, &e.to_string());
                false
            }
        }
    }

    /// Whether the server has the text now. Until then it waits on this computer as well.
    async fn send(self: &Rc<Self>, draft: Draft, encoding: Encoding) -> bool {
        let draft = Arc::new(draft);
        if let Some(old) = self.draft.replace(Some(draft.clone())) {
            old.discard();
        }
        self.view.set_editable(false);
        let sent = self.app.send_draft(&self.window, &draft).await;
        self.view.set_editable(self.editing.get());
        let Some(path) = sent else { return false };
        self.draft.take();
        // Under another name it is another file, and the window stays with its own
        if path == self.path {
            let own = path.clone();
            let modified = self.app.work_at(&path, move || textfile::modified(&own)).await;
            let mut file = self.file.borrow_mut();
            (file.modified, file.encoding) = (modified, encoding);
        }
        self.saved(&display_name(&path));
        true
    }

    fn saved(self: &Rc<Self>, name: &str) {
        self.view.buffer().set_modified(false);
        if self.view.has_blame() {
            self.show_people();
        }
        self.show_status();
        self.say(&tf("Saved: {0}", &[&name]));
        self.app.viewers.borrow().iter().for_each(|v| v.describe(""));
        (0..2).for_each(|side| self.app.reload(side));
    }

    pub fn is_changed(&self) -> bool {
        self.view.buffer().is_modified()
    }

    /// Asks about changes that are not saved. False keeps the window open.
    pub async fn may_close(self: &Rc<Self>) -> bool {
        if !self.is_changed() {
            return true;
        }
        let (window, content) = dialogs::frame(&self.window, &self.name(), 460);
        window.set_modal(true);
        content.append(&dialogs::text(&tf("Save changes to “{0}”?", &[&self.name()])));
        let (answer, receiver) = dialogs::Answer::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Don’t save"), "button", Some(false)), (t("Save"), "primary", Some(true))]);
        window.present();
        made[2].grab_focus();
        match receiver.await {
            Ok(true) => self.save().await,
            Ok(false) => {
                if let Some(draft) = self.draft.take() {
                    draft.discard();
                }
                true
            }
            Err(_) => false,
        }
    }

    /// Changes the lines of the selection; without one, the line with the cursor or the whole text.
    fn change_lines(&self, whole: bool, change: impl FnOnce(&str) -> margib_core::Result<String>) {
        let buffer = self.view.buffer();
        let is_selected = !self.view.selection().is_empty();
        let (start, end) = if !is_selected && whole { buffer.bounds() } else { self.view.whole_lines() };
        match change(&buffer.text(&start, &end, true)) {
            Ok(new) => {
                let offset = buffer.iter_at_mark(&buffer.get_insert()).line_offset();
                let line = buffer.iter_at_mark(&buffer.get_insert()).line();
                self.view.replace(start, end, &new, is_selected);
                if !is_selected {
                    // The cursor stays near the place where it was
                    let mut at = buffer.iter_at_line(line).unwrap_or_else(|| buffer.end_iter());
                    at.forward_chars(offset.min(at.chars_in_line().saturating_sub(1).max(0)));
                    buffer.place_cursor(&at);
                }
            }
            Err(e) => dialogs::info(&self.window, &self.name(), &e.to_string()),
        }
    }

    fn apply_tool(&self, tool: Tool) {
        let step = self.step.borrow().clone();
        let tab = if step == "\t" { 4 } else { step.len() };
        let selected = self.view.selection();
        if tool.takes_part_of_line() && !selected.is_empty() {
            let buffer = self.view.buffer();
            let (start, end) = (buffer.iter_at_offset(selected.start), buffer.iter_at_offset(selected.end));
            if let Ok(new) = lines::apply(tool, &buffer.text(&start, &end, true), tab) {
                self.view.replace(start, end, &new, true);
            }
        } else {
            self.change_lines(true, |text| lines::apply(tool, text, tab));
        }
        match tool {
            Tool::TabsToSpaces => *self.step.borrow_mut() = " ".repeat(tab),
            Tool::SpacesToTabs => *self.step.borrow_mut() = "\t".into(),
            _ => {}
        }
    }

    fn comment(&self) {
        if let Some(with) = self.language.and_then(Language::comment_with) {
            self.change_lines(false, |text| Ok(lines::toggle_comment(text, &with)));
        }
    }

    fn duplicate_line(&self) {
        let buffer = self.view.buffer();
        let selected = self.view.selection();
        let (start, mut end) = self.view.whole_lines();
        let copy = format!("\n{}", buffer.text(&start, &end, true));
        let length = copy.chars().count() as i32;
        buffer.insert(&mut end, &copy);
        self.view.select(&(selected.start + length..selected.end + length));
        self.view.scroll_mark_onscreen(&buffer.get_insert());
    }

    fn delete_line(&self) {
        let buffer = self.view.buffer();
        let (mut start, mut end) = self.view.whole_lines();
        if !end.forward_char() {
            start.backward_char(); // the last line goes together with the end of the one before it
        }
        buffer.begin_user_action();
        buffer.delete(&mut start, &mut end);
        buffer.end_user_action();
    }

    fn move_line(&self, up: bool) {
        let buffer = self.view.buffer();
        let selected = self.view.selection();
        let (mut start, mut end) = self.view.whole_lines();
        let (from, to) = (start.offset(), end.offset());
        if if up { !start.backward_line() } else { !end.forward_line() || end.line() == buffer.iter_at_offset(to).line() } {
            return;
        }
        if !up && !end.ends_line() {
            end.forward_to_line_end();
        }
        let text = buffer.text(&start, &end, true);
        let split = if up { from - start.offset() - 1 } else { to - from };
        let at = text.char_indices().nth(split as usize).map_or(text.len(), |c| c.0);
        let by = if up { -(split + 1) } else { end.offset() - to };
        self.view.replace(start, end, &format!("{}\n{}", &text[at + 1..], &text[..at]), false);
        self.view.select(&(selected.start + by..selected.end + by));
        self.view.scroll_mark_onscreen(&buffer.get_insert());
    }

    /// Keys that write something else than they show.
    fn typing_key(self: &Rc<Self>, key: gdk::Key, mods: gdk::ModifierType) -> bool {
        let buffer = self.view.buffer();
        let step = self.step.borrow().clone();
        let tab = if step == "\t" { 4 } else { step.len() };
        let (start, end) = self.view.whole_lines();
        let many = start.line() != end.line();
        match key {
            gdk::Key::Tab | gdk::Key::ISO_Left_Tab if mods.contains(gdk::ModifierType::SHIFT_MASK) => self.change_lines(false, |text| Ok(lines::indent(text, &step, tab, false))),
            gdk::Key::Tab if mods.is_empty() && many => self.change_lines(false, |text| Ok(lines::indent(text, &step, tab, true))),
            gdk::Key::Tab if mods.is_empty() => {
                let column = buffer.iter_at_offset(self.view.selection().start).line_offset() as usize;
                let text = if step == "\t" { step } else { " ".repeat(tab - column % tab) };
                self.type_text(&text);
            }
            gdk::Key::Return | gdk::Key::KP_Enter if mods.is_empty() => {
                let at = buffer.iter_at_offset(self.view.selection().start);
                let begin = buffer.iter_at_line(at.line()).unwrap_or(at);
                let before = buffer.text(&begin, &at, true);
                let mut text = format!("\n{}", &before[..before.len() - before.trim_start_matches([' ', '\t']).len()]);
                if self.language.is_some_and(|l| l.indents_after(&before)) {
                    text += &step;
                }
                self.type_text(&text);
            }
            _ => return false,
        }
        true
    }

    fn type_text(&self, text: &str) {
        let buffer = self.view.buffer();
        buffer.begin_user_action();
        buffer.delete_selection(true, true);
        buffer.insert_interactive_at_cursor(text, true);
        buffer.end_user_action();
        self.view.scroll_mark_onscreen(&buffer.get_insert());
    }

    // ── Menus ──

    fn choice(self: &Rc<Self>, title: &str, keys: &'static str, run: impl Fn(&Rc<Editor>) + 'static) -> Entry {
        let own = Rc::downgrade(self);
        let run = move || {
            if let Some(editor) = own.upgrade() {
                run(&editor);
                editor.focus();
            }
        };
        Entry::Choice(Choice { keys, ..Choice::new(title, || false, run) })
    }

    fn tidy_menu(self: &Rc<Self>) -> Vec<Entry> {
        let mut all = vec![
            self.choice(t("Duplicate Line"), "Ctrl+D", |e| e.duplicate_line()),
            self.choice(t("Delete Line"), "Ctrl+Shift+K", |e| e.delete_line()),
            self.choice(t("Move Line Up"), "Alt+↑", |e| e.move_line(true)),
            self.choice(t("Move Line Down"), "Alt+↓", |e| e.move_line(false)),
        ];
        if self.language.and_then(Language::comment_with).is_some() {
            all.push(self.choice(t("Comment"), "Ctrl+/", |e| e.comment()));
        }
        for group in TOOLS {
            all.push(Entry::Line);
            all.extend(group.iter().map(|(tool, title)| self.choice(t(title), "", |e| e.apply_tool(*tool))));
        }
        all.push(Entry::Line);
        all.push(self.choice(t("Statistics"), "", |e| e.show_statistics()));
        all
    }

    fn encoding_menu(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |encoding: Encoding| {
            let own = Rc::downgrade(self);
            let now = self.file.borrow().encoding;
            let run = move || {
                if let Some(editor) = own.upgrade() {
                    editor.set_encoding(encoding);
                }
            };
            Entry::Choice(Choice::new(encoding.name(), move || encoding == now, run))
        };
        ENCODINGS.into_iter().map(entry).collect()
    }

    /// While reading, the file is read again in the chosen encoding. While editing, it will be saved in it.
    fn set_encoding(self: &Rc<Self>, encoding: Encoding) {
        if self.editing.get() {
            let changed = std::mem::replace(&mut self.file.borrow_mut().encoding, encoding) != encoding;
            if changed {
                self.view.buffer().set_modified(true);
            }
        } else {
            let (own, path) = (self.clone(), self.path.clone());
            return spawn(async move {
                match background(move || textfile::read(&path, LARGEST, Some(encoding))).await {
                    Ok(file) => {
                        *own.file.borrow_mut() = file;
                        own.show_text();
                    }
                    Err(e) => dialogs::info(&own.window, &own.name(), &e.to_string()),
                }
                own.show_status();
            });
        }
        self.show_status();
    }

    fn line_end_menu(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |end: LineEnd, title: &str| {
            let own = Rc::downgrade(self);
            let now = self.file.borrow().line_end;
            let run = move || {
                if let Some(editor) = own.upgrade()
                    && std::mem::replace(&mut editor.file.borrow_mut().line_end, end) != end
                {
                    editor.view.buffer().set_modified(true);
                    editor.show_status();
                }
            };
            Entry::Choice(Choice::new(title, move || end == now, run))
        };
        vec![entry(LineEnd::Lf, "LF (Linux, macOS)"), entry(LineEnd::CrLf, "CRLF (Windows)")]
    }

    fn show_statistics(&self) {
        let line = |text: &str| {
            let (chars, words, lines) = lines::count(text);
            let count = |text, n: usize| tf(text, &[&grouped(n as i64)]);
            [count("Characters: {0}", chars), count("Words: {0}", words), count("Lines: {0}", lines)].join("\n")
        };
        let mut text = line(&self.view.text());
        let selected = self.view.selection();
        if !selected.is_empty() {
            let buffer = self.view.buffer();
            let part = buffer.text(&buffer.iter_at_offset(selected.start), &buffer.iter_at_offset(selected.end), true);
            text += &format!("\n\n{}\n{}", t("In the selection:"), line(&part));
        }
        dialogs::info(&self.window, t("Statistics"), &text);
    }

    fn go_to_line(self: &Rc<Self>) {
        let editor = self.clone();
        spawn(async move {
            let buffer = editor.view.buffer();
            let now = (buffer.iter_at_mark(&buffer.get_insert()).line() + 1).to_string();
            let last = buffer.line_count();
            let prompt = format!("1–{}", grouped(last as i64));
            let check = |text: &str| text.parse::<i32>().is_err().then(|| t("Enter the number of a line.").to_string());
            let title = t("Go to Line…").trim_end_matches('…');
            if let Some(line) = dialogs::ask(&editor.window, title, &prompt, &now, t("Go"), -1, check).await
                && let Some(at) = buffer.iter_at_line(line.parse::<i32>().unwrap_or(1).clamp(1, last) - 1)
            {
                editor.view.show_place(&(at.offset()..at.offset()));
            }
            editor.focus();
        });
    }

    // ── Finding ──

    fn build_find(self: &Rc<Self>) {
        let first = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        let button = |title: &str, act: fn(&Rc<Editor>)| {
            let button = gtk::Button::builder().label(title).css_classes(["chip"]).focusable(false).valign(gtk::Align::Center).build();
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(editor) = own.upgrade() {
                    act(&editor);
                }
            });
            button
        };
        let previous = tool_button("up", t("Previous"), "Shift+F3");
        let next = tool_button("down", t("Next"), "F3");
        let close = tool_button("close", t("Close"), "Esc");
        for (button, act) in [(&previous, (|e| e.step_found(false)) as fn(&Rc<Editor>)), (&next, |e| e.step_found(true)), (&close, |e| e.close_find())] {
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(editor) = own.upgrade() {
                    act(&editor);
                }
            });
        }
        self.count.set_width_chars(12);
        self.count.set_hexpand(true);
        for part in [
            self.find.upcast_ref::<gtk::Widget>(),
            self.same_case.upcast_ref(),
            self.whole_words.upcast_ref(),
            self.is_regex.upcast_ref(),
            self.in_selection.upcast_ref(),
            previous.upcast_ref(),
            next.upcast_ref(),
        ] {
            first.append(part);
        }
        first.append(&button(t("Find All"), |e| e.toggle_results()));
        first.append(&self.count);
        first.append(&close);
        self.bar.append(&first);
        self.replace_row.append(&self.with);
        self.replace_row.append(&button(t("Replace"), |e| e.replace_one()));
        self.replace_row.append(&button(t("Replace All"), |e| e.replace_all()));
        self.bar.append(&self.replace_row);

        for toggle in [&self.same_case, &self.whole_words, &self.is_regex] {
            let own = Rc::downgrade(self);
            toggle.connect_toggled(move |_| {
                if let Some(editor) = own.upgrade() {
                    editor.search();
                }
            });
        }
        let own = Rc::downgrade(self);
        self.in_selection.connect_toggled(move |button| {
            if let Some(editor) = own.upgrade() {
                editor.limit_search(button.is_active());
            }
        });
        let own = Rc::downgrade(self);
        self.find.connect_changed(move |_| {
            if let Some(editor) = own.upgrade() {
                editor.search();
                editor.show_first();
            }
        });
        for (entry, replaces) in [(&self.find, false), (&self.with, true)] {
            let own = Rc::downgrade(self);
            let keys = super::keys::first(move |key, _, state| {
                let Some(editor) = own.upgrade().filter(|_| matches!(key, gdk::Key::Return | gdk::Key::KP_Enter)) else { return glib::Propagation::Proceed };
                if replaces {
                    editor.replace_one()
                } else {
                    editor.step_found(!state.contains(gdk::ModifierType::SHIFT_MASK))
                }
                glib::Propagation::Stop
            });
            entry.add_controller(keys);
        }

        let factory = gtk::SignalListItemFactory::new();
        factory.connect_setup(|_, item| {
            if let Some(item) = item.downcast_ref::<gtk::ListItem>() {
                item.set_child(Some(&label("", "result")));
            }
        });
        factory.connect_bind(|_, item| {
            let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
            if let (Some(row), Some(text)) = (item.child().and_downcast::<gtk::Label>(), item.item().and_downcast::<gtk::StringObject>()) {
                row.set_text(&text.string());
                item.set_accessible_label(&text.string());
            }
        });
        let list = gtk::ListView::new(Some(gtk::NoSelection::new(Some(self.result_lines.clone()))), Some(factory));
        list.set_single_click_activate(true);
        super::set_name(&list, t("Search results"));
        let own = Rc::downgrade(self);
        list.connect_activate(move |_, n| {
            if let Some(editor) = own.upgrade() {
                let span = editor.found.borrow().get(n as usize).map(|f| f.span.clone());
                if let Some(span) = span {
                    editor.view.show_place(&span);
                    editor.focus();
                }
            }
        });
        self.results.set_child(Some(&list));

        let own = Rc::downgrade(self);
        self.marks.set_draw_func(move |_, cr, width, height| {
            let Some(editor) = own.upgrade() else { return };
            let found = editor.found.borrow();
            let buffer = editor.view.buffer();
            let lines = buffer.line_count().max(1) as f64;
            let Color { r, g, b } = super::style::theme().color.warn;
            cr.set_source_rgb(r as f64 / 255.0, g as f64 / 255.0, b as f64 / 255.0);
            // More marks than points on the screen would only cost time
            let step = (found.len() / 2000).max(1);
            for place in found.iter().step_by(step) {
                let y = buffer.iter_at_offset(place.span.start).line() as f64 / lines * height as f64;
                cr.rectangle(0.0, y.round(), width as f64, 2.0);
            }
            let _ = cr.fill();
        });
    }

    fn query(&self) -> Query {
        Query { text: self.find.text().into(), same_case: self.same_case.is_active(), whole_words: self.whole_words.is_active(), is_regex: self.is_regex.is_active() }
    }

    /// Marks a place that was found elsewhere, and shows the others like it.
    pub fn show_found(self: &Rc<Self>, line: u32, column: usize, length: usize) {
        let buffer = self.view.buffer();
        let Some(mut at) = buffer.iter_at_line(line.saturating_sub(1) as i32) else { return };
        at.forward_chars(column as i32);
        let start = at.offset();
        self.view.open_at(&(start..start + length as i32));
        self.open_find(false);
        self.view.grab_focus();
    }

    fn open_find(self: &Rc<Self>, replace: bool) {
        let selected = self.view.selection();
        let buffer = self.view.buffer();
        self.bar.set_visible(true);
        if replace && self.editing.get() {
            self.replace_row.set_visible(true);
        }
        if !selected.is_empty() {
            let (start, end) = (buffer.iter_at_offset(selected.start), buffer.iter_at_offset(selected.end));
            if start.line() == end.line() {
                self.find.set_text(&buffer.text(&start, &end, true));
            } else {
                self.in_selection.set_active(true);
            }
        }
        self.find.grab_focus();
        self.search();
    }

    fn close_find(&self) {
        self.bar.set_visible(false);
        self.results.set_visible(false);
        self.in_selection.set_active(false);
        self.found.borrow_mut().clear();
        self.view.set_found(Vec::new());
        self.marks.queue_draw();
        self.say("");
        self.focus();
    }

    fn limit_search(&self, on: bool) {
        let buffer = self.view.buffer();
        if let Some((start, end)) = self.within.take() {
            buffer.delete_mark(&start);
            buffer.delete_mark(&end);
        }
        let selected = self.view.selection();
        if on && !selected.is_empty() {
            let mark = |at, stays| buffer.create_mark(None, &buffer.iter_at_offset(at), stays);
            self.within.replace(Some((mark(selected.start, true), mark(selected.end, false))));
        } else if on {
            self.in_selection.set_active(false);
        }
        self.search();
    }

    fn limits(&self) -> Option<Span> {
        let buffer = self.view.buffer();
        self.within.borrow().as_ref().map(|(start, end)| buffer.iter_at_mark(start).offset()..buffer.iter_at_mark(end).offset())
    }

    /// After typing has stopped for a moment.
    fn search_soon(self: &Rc<Self>) {
        let wait = self.wait.get().wrapping_add(1);
        self.wait.set(wait);
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(Duration::from_millis(150), move || {
            if let Some(editor) = own.upgrade().filter(|e| e.wait.get() == wait) {
                if editor.bar.is_visible() && editor.found.borrow().is_empty() {
                    editor.search();
                } else {
                    editor.show_count();
                }
                editor.show_same_words();
            }
        });
    }

    fn search(&self) {
        let query = self.query();
        self.find.remove_css_class("wrong");
        let mut found = Vec::new();
        let mut problem = String::new();
        if !query.text.is_empty() && self.bar.is_visible() {
            match query.regex() {
                Ok(regex) => found = find::find_all(&regex, &self.view.text(), self.limits().as_ref()),
                Err(e) => {
                    self.find.add_css_class("wrong");
                    problem = e;
                }
            }
        }
        self.view.set_found(found.iter().map(|f| f.span.clone()).collect());
        *self.found.borrow_mut() = found;
        self.marks.queue_draw();
        self.show_count();
        if !problem.is_empty() {
            self.count.set_text(&problem);
        }
        if self.results.is_visible() {
            self.show_results();
        }
    }

    /// "3 of 17", where the third one is selected.
    fn show_count(&self) {
        let found = self.found.borrow();
        let selected = self.view.selection();
        let at = found.iter().position(|f| f.span == selected);
        self.count.set_text(&match (found.len(), at) {
            _ if self.find.text().is_empty() => String::new(),
            (0, _) => t("Nothing found").to_string(),
            (all, Some(at)) => tf("{0} of {1}", &[&grouped(at as i64 + 1), &grouped(all as i64)]),
            (all, None) => tf("Found: {0}", &[&grouped(all as i64)]),
        });
    }

    /// While the pattern is being typed: the first place at or after the cursor.
    fn show_first(&self) {
        let from = self.view.selection().start;
        let place = {
            let found = self.found.borrow();
            found.iter().find(|f| f.span.start >= from).or(found.first()).map(|f| f.span.clone())
        };
        if let Some(place) = place {
            self.view.show_place(&place);
        }
        self.show_count();
    }

    fn step_found(&self, forward: bool) {
        let now = self.view.selection();
        let place = {
            let found = self.found.borrow();
            let next = if forward {
                found.iter().find(|f| f.span.start >= now.end.max(now.start + 1)).or(found.first())
            } else {
                found.iter().rev().find(|f| f.span.end <= now.start).or(found.last())
            };
            next.map(|f| f.span.clone())
        };
        if let Some(place) = place {
            self.view.show_place(&place);
        }
        self.show_count();
    }

    fn replace_one(self: &Rc<Self>) {
        if !self.editing.get() {
            return;
        }
        let now = self.view.selection();
        let place = self.found.borrow().iter().find(|f| f.span == now).cloned();
        let Some(place) = place else { return self.step_found(true) };
        let query = self.query();
        let Ok(regex) = query.regex() else { return };
        match find::replacement(&regex, &self.view.text(), &place, &self.with.text(), query.is_regex) {
            Ok(new) => {
                let buffer = self.view.buffer();
                self.view.replace(buffer.iter_at_offset(now.start), buffer.iter_at_offset(now.end), &new, false);
                let after = now.start + new.chars().count() as i32;
                self.view.select(&(after..after));
                self.search();
                self.step_found(true);
            }
            Err(e) => self.count.set_text(&e),
        }
    }

    fn replace_all(self: &Rc<Self>) {
        self.search();
        let found = self.found.borrow().clone();
        let (Some(first), Some(last)) = (found.first(), found.last()) else { return };
        let query = self.query();
        let Ok(regex) = query.regex() else { return };
        match find::replace_all(&regex, &self.view.text(), &found, &self.with.text(), query.is_regex) {
            Ok(new) => {
                let buffer = self.view.buffer();
                self.view.replace(buffer.iter_at_offset(first.span.start), buffer.iter_at_offset(last.span.end), &new, false);
                self.search();
                self.say(&tf("Replaced: {0}", &[&grouped(found.len() as i64)]));
            }
            Err(e) => self.count.set_text(&e),
        }
    }

    fn toggle_results(&self) {
        self.results.set_visible(!self.results.is_visible());
        self.show_results();
    }

    fn show_results(&self) {
        let buffer = self.view.buffer();
        let rows: Vec<String> = self
            .found
            .borrow()
            .iter()
            .take(LISTED)
            .map(|f| {
                let at = buffer.iter_at_offset(f.span.start);
                let mut start = at;
                // A little of what stands before, so the word is seen in its place
                start.backward_chars(at.line_offset().min(40));
                let mut end = start;
                end.forward_chars(200);
                let text = buffer.text(&start, &end, true);
                format!("{:>6}   {}", at.line() + 1, text.lines().next().unwrap_or("").trim())
            })
            .collect();
        let rows: Vec<&str> = rows.iter().map(String::as_str).collect();
        self.result_lines.splice(0, self.result_lines.n_items(), &rows);
    }

    /// A selected word is shown also in its other places.
    fn show_same_words(&self) {
        let selected = self.view.selection();
        let buffer = self.view.buffer();
        let mut places = Vec::new();
        if (2..=200).contains(&selected.len()) && !self.bar.is_visible() {
            let word = buffer.text(&buffer.iter_at_offset(selected.start), &buffer.iter_at_offset(selected.end), true);
            let query = Query { text: word.to_string(), same_case: true, whole_words: true, is_regex: false };
            if find::is_word(&word)
                && let Ok(regex) = query.regex()
            {
                places = find::find_all(&regex, &self.view.text(), None).into_iter().map(|f| f.span).collect();
                self.say(&tf("The same word: {0}", &[&grouped(places.len() as i64)]));
            }
        } else if !self.note.text().starts_with(tf("Saved: {0}", &[&""]).trim()) && !self.bar.is_visible() {
            self.say("");
        }
        self.view.set_same_words(places);
    }

    // ── Keys of the window ──

    /// Whether the key was for the text; Escape, Space and F4 in reading are for the window.
    pub fn key(self: &Rc<Self>, key: gdk::Key, state: gdk::ModifierType) -> bool {
        use gdk::ModifierType as Mods;
        let mods = mods_of(state);
        let editing = self.editing.get();
        let ctrl_shift = Mods::CONTROL_MASK | Mods::SHIFT_MASK;
        match key {
            gdk::Key::Escape if self.bar.is_visible() => self.close_find(),
            gdk::Key::F4 if !editing && mods.is_empty() => self.set_editing(true),
            gdk::Key::F3 if self.bar.is_visible() && (mods - Mods::SHIFT_MASK).is_empty() => self.step_found(mods.is_empty()),
            gdk::Key::Up | gdk::Key::Down if editing && mods == Mods::ALT_MASK => self.move_line(key == gdk::Key::Up),
            _ if mods == Mods::CONTROL_MASK || mods == ctrl_shift => match key {
                gdk::Key::f if mods == Mods::CONTROL_MASK => self.open_find(false),
                gdk::Key::h if editing => self.open_find(true),
                gdk::Key::g => self.go_to_line(),
                gdk::Key::plus | gdk::Key::equal | gdk::Key::KP_Add => self.resize(1.0),
                gdk::Key::minus | gdk::Key::KP_Subtract => self.resize(-1.0),
                gdk::Key::_0 | gdk::Key::KP_0 => self.resize(0.0),
                gdk::Key::s if editing => {
                    let editor = self.clone();
                    spawn(async move {
                        editor.save().await;
                    });
                }
                gdk::Key::y if editing => self.view.buffer().redo(),
                gdk::Key::d if editing => self.duplicate_line(),
                gdk::Key::k if editing && mods == ctrl_shift => self.delete_line(),
                gdk::Key::slash | gdk::Key::KP_Divide | gdk::Key::question if editing => self.comment(),
                _ => return false,
            },
            _ => return false,
        }
        true
    }

    /// Whether Space writes a space now instead of closing the window.
    pub fn is_typing(&self) -> bool {
        self.editing.get() || self.bar.is_visible() && !self.view.has_focus()
    }
}
