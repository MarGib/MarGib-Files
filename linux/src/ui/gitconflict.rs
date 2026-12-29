//! Files in which both sides have changed the same lines: the two versions, and below them what becomes of the file.
//! A strip above says what is under way, and leads back to where it began.

use super::code::{Band, CodeView, Row};
use super::diff::one_line;
use super::git::{Desk, Repo};
use super::gitwindow::{GitWindow, Page};
use super::icons::Icon;
use super::style::spawn;
use super::tools::button;
use super::{App, dialogs, label, pictures};
use gtk::prelude::*;
use gtk::{gio, glib, pango};
use margib_core::Cancel;
use margib_core::git::changes::Kind;
use margib_core::git::conflict::{Conflicted, Merged, Piece, Side, both};
use margib_core::git::join::Standing;
use margib_core::git::{Repository, Unfinished};
use margib_core::names::size_text;
use margib_core::syntax;
use margib_core::text::{t, tf};
use std::cell::{Cell, OnceCell, RefCell};
use std::ops::Range;
use std::path::PathBuf;
use std::rc::{Rc, Weak};

#[derive(Clone, Copy, PartialEq)]
enum Choice {
    None,
    Mine,
    Other,
    Both,
    /// The user has written it
    Own,
}

/// One conflict and its place in the three texts.
struct Spot {
    mine: String,
    other: String,
    /// Lines in both versions, which are filled up to the same length
    lines: Range<usize>,
    start: gtk::TextMark,
    end: gtk::TextMark,
    choice: Cell<Choice>,
}

pub struct Conflicts {
    app: Rc<App>,
    repo: Rc<Repo>,
    owner: OnceCell<Weak<GitWindow>>,
    pub strip: gtk::Box,
    words: gtk::Label,
    abort: gtk::Button,
    pub root: gtk::Box,
    list: gtk::ListBox,
    /// With those that are solved already
    files: RefCell<Vec<(Conflicted, bool)>>,
    standing: RefCell<Option<Standing>>,
    pages: gtk::Stack,
    name: gtk::Label,
    count: gtk::Label,
    /// Buttons that are only for texts
    text_tools: gtk::Box,
    side_names: [gtk::Label; 2],
    takes: [gtk::Button; 2],
    sides: [CodeView; 2],
    /// Above and below the file that is shown
    head: gtk::Box,
    foot: gtk::Box,
    side_scrolls: [gtk::ScrolledWindow; 2],
    result: CodeView,
    result_scroll: gtk::ScrolledWindow,
    both: gtk::Button,
    next: gtk::Button,
    whole: gtk::Box,
    note: gtk::Label,
    ready: gtk::Button,
    shown: RefCell<Option<(Conflicted, Option<Merged>)>>,
    spots: RefCell<Vec<Spot>>,
    current: Cell<usize>,
    is_filling: Cell<bool>,
    is_edited: Cell<bool>,
    /// Late answers are recognized by these
    read_number: Cell<u32>,
    show_number: Cell<u32>,
}

fn card() -> gtk::Box {
    gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).overflow(gtk::Overflow::Hidden).build()
}

fn head() -> gtk::Box {
    gtk::Box::builder().spacing(8).css_classes(["diffhead"]).build()
}

fn code(app: &Rc<App>) -> (CodeView, gtk::ScrolledWindow) {
    let view = CodeView::default();
    let look = super::options::CodeOptions { wrap: false, numbers: true, ..app.options().code };
    view.set_look(&look);
    view.set_tab(4);
    let scroll = gtk::ScrolledWindow::builder().child(&view).vexpand(true).hexpand(true).build();
    (view, scroll)
}

impl Conflicts {
    pub fn new(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let ((mine, mine_scroll), (other, other_scroll), (result, result_scroll)) = (code(app), code(app), code(app));
        let make = |title: &str, class: &str| button(title, class, || ());
        let name = || {
            let name = label("", "dim");
            name.set_ellipsize(pango::EllipsizeMode::End);
            name.set_hexpand(true);
            name
        };
        let own = Rc::new(Conflicts {
            app: app.clone(),
            repo: repo.clone(),
            owner: OnceCell::new(),
            strip: gtk::Box::builder().spacing(10).css_classes(["notice", "warn"]).visible(false).build(),
            words: gtk::Label::builder().xalign(0.0).wrap(true).hexpand(true).build(),
            abort: make(t("Break Off and Return"), "button"),
            root: gtk::Box::builder().spacing(8).vexpand(true).visible(false).build(),
            list: gtk::ListBox::builder().css_classes(["shelf"]).build(),
            files: Default::default(),
            standing: Default::default(),
            pages: gtk::Stack::builder().vexpand(true).build(),
            name: label("", "diffname"),
            count: label("", "dim"),
            text_tools: gtk::Box::builder().spacing(8).build(),
            side_names: [name(), name()],
            takes: [make(t("Take Mine"), "button"), make(t("Take the Other"), "button")],
            sides: [mine, other],
            head: head(),
            foot: gtk::Box::builder().spacing(8).css_classes(["solvefoot"]).build(),
            side_scrolls: [mine_scroll, other_scroll],
            result,
            result_scroll,
            both: make(t("Take Both"), "button"),
            next: make(t("Next Conflict"), "button"),
            whole: gtk::Box::builder().spacing(8).homogeneous(true).build(),
            note: label("", "dim"),
            ready: make(t("Done, Next File"), "primary"),
            shown: Default::default(),
            spots: Default::default(),
            current: Default::default(),
            is_filling: Default::default(),
            is_edited: Default::default(),
            read_number: Default::default(),
            show_number: Default::default(),
        });
        own.lay_out();
        own.connect();
        own
    }

    pub fn belong_to(&self, owner: &Rc<GitWindow>) {
        let _ = self.owner.set(Rc::downgrade(owner));
    }

    fn owner(&self) -> Option<Rc<GitWindow>> {
        self.owner.get()?.upgrade()
    }

    fn lay_out(self: &Rc<Self>) {
        self.strip.append(&Icon::new("warning", 16));
        for part in [self.words.upcast_ref::<gtk::Widget>(), self.abort.upcast_ref()] {
            self.strip.append(part);
        }
        self.abort.set_valign(gtk::Align::Center);

        let left = card();
        left.set_width_request(230);
        let title = label(t("Files with a Conflict"), "small");
        title.set_margin_start(12);
        title.set_margin_top(10);
        left.append(&title);
        self.list.update_property(&[gtk::accessible::Property::Label(t("Files with a Conflict"))]);
        left.append(&gtk::ScrolledWindow::builder().child(&self.list).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build());
        self.root.append(&left);

        let right = card();
        right.set_hexpand(true);
        let top = &self.head;
        self.name.set_ellipsize(pango::EllipsizeMode::Start);
        self.name.set_width_chars(10);
        top.append(&self.name);
        self.count.set_hexpand(true);
        top.append(&self.count);
        for (title, side) in [(t("Mine Everywhere"), Side::Mine), (t("The Other Everywhere"), Side::Other)] {
            let own = Rc::downgrade(self);
            self.text_tools.append(&button(title, "button", move || {
                if let Some(own) = own.upgrade() {
                    own.choose_all(if side == Side::Mine { Choice::Mine } else { Choice::Other });
                }
            }));
        }
        let own = Rc::downgrade(self);
        self.text_tools.append(&button(t("Open in the Editor"), "button", move || {
            if let Some(own) = own.upgrade() {
                own.edit();
            }
        }));
        top.append(&self.text_tools);
        right.append(top);

        let sides = gtk::Box::builder().homogeneous(true).vexpand(true).build();
        for n in 0..2 {
            let side = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes([if n == 0 { "firstside" } else { "" }]).build();
            let top = head();
            top.append(&label(t(["Mine|side", "The Other|side"][n]), "diffname"));
            top.append(&self.side_names[n]);
            top.append(&self.takes[n]);
            side.append(&top);
            super::set_name(&self.sides[n], t(["Mine|side", "The Other|side"][n]));
            self.sides[n].set_editable(false);
            self.sides[n].set_cursor_visible(false);
            side.append(&self.side_scrolls[n]);
            sides.append(&side);
        }
        let below = gtk::Box::builder().orientation(gtk::Orientation::Vertical).build();
        let top = head();
        top.add_css_class("resulthead");
        top.append(&label(t("Result"), "diffname"));
        let hint = label(t("you can write here"), "dim");
        hint.set_hexpand(true);
        for part in [hint.upcast_ref::<gtk::Widget>(), self.both.upcast_ref(), self.next.upcast_ref()] {
            top.append(part);
        }
        below.append(&top);
        below.append(&self.result_scroll);
        self.result.update_property(&[gtk::accessible::Property::Label(t("Result"))]);
        let text = gtk::Box::builder().orientation(gtk::Orientation::Vertical).homogeneous(true).build();
        text.append(&sides);
        text.append(&below);
        self.pages.add_child(&text);
        self.pages.add_child(&self.whole);
        self.pages.add_named(&middle_note(t("Everything is solved. Finish it with the button at the top.")), Some("solved"));
        right.append(&self.pages);

        let foot = &self.foot;
        self.note.set_hexpand(true);
        self.note.set_ellipsize(pango::EllipsizeMode::End);
        foot.append(&self.note);
        foot.append(&self.ready);
        right.append(foot);
        self.root.append(&right);
    }

    fn connect(self: &Rc<Self>) {
        let when = |button: &gtk::Button, run: fn(&Rc<Conflicts>)| {
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            });
        };
        when(&self.abort, |c| c.break_off());
        when(&self.takes[0], |c| c.choose(Choice::Mine));
        when(&self.takes[1], |c| c.choose(Choice::Other));
        when(&self.both, |c| c.choose(Choice::Both));
        when(&self.next, |c| c.go_to_next());
        when(&self.ready, |c| c.finish_file());
        let own = Rc::downgrade(self);
        self.list.connect_row_selected(move |_, _| {
            if let Some(own) = own.upgrade() {
                own.show_file();
            }
        });
        let own = Rc::downgrade(self);
        self.result.buffer().connect_changed(move |_| {
            if let Some(own) = own.upgrade().filter(|c| !c.is_filling.get()) {
                own.is_edited.set(true);
                own.look_at_spots();
            }
        });
        let own = Rc::downgrade(self);
        self.result.buffer().connect_cursor_position_notify(move |buffer| {
            if let Some(own) = own.upgrade().filter(|c| !c.is_filling.get()) {
                let at = buffer.cursor_position();
                let found = own.spots.borrow().iter().position(|s| (buffer.iter_at_mark(&s.start).offset()..=buffer.iter_at_mark(&s.end).offset()).contains(&at));
                if let Some(n) = found.filter(|n| *n != own.current.get()) {
                    own.current.set(n);
                    own.show_spot(false);
                }
            }
        });
        // Both versions scroll together
        for n in 0..2 {
            let (from, to) = (&self.side_scrolls[n], &self.side_scrolls[1 - n]);
            for (from, to) in [(from.vadjustment(), to.vadjustment()), (from.hadjustment(), to.hadjustment())] {
                let to = to.downgrade();
                from.connect_value_changed(move |from| {
                    if let Some(to) = to.upgrade() {
                        let value = from.value().min(to.upper() - to.page_size()).max(0.0);
                        if (to.value() - value).abs() >= 1.0 {
                            to.set_value(value);
                        }
                    }
                });
            }
        }
    }

    pub fn focus(&self) -> bool {
        self.list.selected_row().is_some_and(|row| row.grab_focus())
    }

    // ── What is under way ──

    /// After the state of the repository was read again.
    pub fn refresh(self: &Rc<Self>, may_stand: bool) {
        self.read_number.set(self.read_number.get() + 1);
        if !may_stand {
            return self.set(None, Vec::new());
        }
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (own, number) = (self.clone(), self.read_number.get());
        spawn(async move {
            let read = move || Ok::<_, margib_core::git::Problem>((repository.standing()?, repository.conflicted()?));
            let Ok(Ok((standing, files))) = gio::spawn_blocking(read).await else { return };
            if own.read_number.get() == number {
                own.set(standing, files);
            }
        });
    }

    fn set(self: &Rc<Self>, standing: Option<Standing>, files: Vec<Conflicted>) {
        let was = self.standing.replace(standing.clone());
        self.strip.set_visible(standing.is_some());
        let Some(standing) = standing else {
            self.files.take();
            self.shown.take();
            self.list.remove_all();
            if let Some(owner) = self.owner().filter(|w| was.is_some() && w.is_solving()) {
                owner.go_to(Page::Changes);
            }
            return;
        };
        // Solved ones stay in the list with their sign, until the next step begins
        let is_same_step = was.is_some_and(|w| w.what == standing.what && w.turn == standing.turn);
        let before = self.files.take();
        let mut all: Vec<_> = files.into_iter().map(|f| (f, false)).collect();
        if is_same_step {
            let solved: Vec<_> = before.iter().filter(|b| !all.iter().any(|a| a.0.path == b.0.path)).map(|b| (b.0.clone(), true)).collect();
            all.extend(solved);
        }
        all.sort_by(|a, b| a.0.path.cmp(&b.0.path));
        let is_same = is_same_step && all == before;
        self.files.replace(all);
        self.show_words();
        if is_same {
            return self.show_file();
        }
        self.show_list();
    }

    fn show_list(self: &Rc<Self>) {
        let was = self.shown.borrow().as_ref().map(|s| s.0.path.clone());
        self.list.remove_all();
        for (file, is_done) in self.files.borrow().iter() {
            let row = gtk::Box::builder().spacing(8).build();
            let sign = label(if *is_done { "✓" } else { "!" }, "sign");
            sign.add_css_class(if *is_done { "good" } else { "bad" });
            row.append(&sign);
            let name = label(&one_line(&file.path.file_name().unwrap_or_default().to_string_lossy()), "");
            name.set_ellipsize(pango::EllipsizeMode::Middle);
            row.append(&name);
            if let Some(folder) = file.path.parent().filter(|p| !p.as_os_str().is_empty()) {
                let folder = label(&one_line(&folder.to_string_lossy()), "small");
                folder.set_ellipsize(pango::EllipsizeMode::Start);
                row.append(&folder);
            }
            let row = gtk::ListBoxRow::builder().child(&row).tooltip_text(file.path.to_string_lossy()).sensitive(!is_done).build();
            row.update_property(&[gtk::accessible::Property::Label(&format!("{} {}", file.path.display(), if *is_done { "✓" } else { "!" }))]);
            self.list.append(&row);
        }
        let files = self.files.borrow();
        let open = |path: Option<&PathBuf>| files.iter().position(|(f, is_done)| !is_done && path.is_none_or(|p| *p == f.path));
        let at = was.as_ref().and_then(|p| open(Some(p))).or_else(|| open(None));
        drop(files);
        let row = at.and_then(|n| self.list.row_at_index(n as i32));
        self.list.select_row(row.as_ref());
        if row.is_none() {
            self.shown.take();
            self.ready.set_sensitive(false);
            self.pages.set_visible_child_name("solved");
        }
        [&self.head, &self.foot].iter().for_each(|part| part.set_visible(row.is_some()));
    }

    fn show_words(&self) {
        let standing = self.standing.borrow();
        let Some(standing) = standing.as_ref() else { return };
        let (mine, other) = (&standing.mine, &standing.other);
        let what = match standing.what {
            Some(Unfinished::Merge) => tf("The branch {0} is being merged into {1}.", &[other, mine]),
            Some(Unfinished::Rebase) if other.is_empty() => tf("The commits of {0} are being put in order.", &[mine]),
            Some(Unfinished::Rebase) => tf("{0} is being moved onto {1}.", &[mine, other]),
            Some(Unfinished::CherryPick) => tf("The commit “{0}” is being taken over.", &[other]),
            Some(Unfinished::Revert) => tf("The commit “{0}” is being reverted.", &[other]),
            Some(Unfinished::Bisect) => t("A search for a commit is under way (bisect). Finish it in the terminal.").into(),
            None => t("Changes that were put aside are coming back.").into(),
        };
        let turn = standing.turn.filter(|t| t.1 > 1).map(|(n, all)| tf("Commit {0} of {1}.", &[&n, &all]));
        let files = self.files.borrow();
        let solved = files.iter().filter(|f| f.1).count();
        let count = (!files.is_empty()).then(|| tf("Solved files: {0} of {1}. Nothing gets lost.", &[&solved, &files.len()]));
        self.words.set_text(&[Some(what), turn, count].into_iter().flatten().collect::<Vec<_>>().join(" "));
        let can = standing.what != Some(Unfinished::Bisect);
        self.abort.set_visible(can);
        let names = [if standing.mine.is_empty() { t("put aside") } else { mine }, other];
        for (label, name) in self.side_names.iter().zip(names) {
            label.set_text(&one_line(name));
        }
    }

    pub fn show_page(&self, is_on: bool) {
        self.root.set_visible(is_on);
        self.show_words();
    }

    fn break_off(self: &Rc<Self>) {
        let (Some(owner), Some(standing)) = (self.owner(), self.standing.borrow().clone()) else { return };
        let own = self.clone();
        spawn(async move {
            let title = t("Break Off and Return");
            let message = t("Another program has begun this. Everything goes back to the state before it, and what was solved until now is gone.");
            let has_work = own.is_edited.get() || own.files.borrow().iter().any(|f| f.1);
            let ask = if !standing.is_own && standing.what.is_some() {
                message
            } else if has_work {
                t("Everything goes back to the state before, and what was solved until now is gone.")
            } else {
                ""
            };
            if !ask.is_empty() && !dialogs::confirm(&owner.window, title, ask, t("Break Off"), false).await {
                return;
            }
            let desk = Desk::Window(owner.clone());
            let Some(back) = own.app.run_git(&desk, &own.repo, title, None, |r: &Repository, _: &Cancel| r.abort()).await else { return };
            own.is_edited.set(false);
            own.app.after_joining(&desk, &own.repo, back, t("Everything is as it was before."), false);
        });
    }

    /// Goes on after the last file is solved.
    pub fn finish(self: &Rc<Self>) {
        let (Some(owner), Some(standing)) = (self.owner(), self.standing.borrow().clone()) else { return };
        let own = self.clone();
        spawn(async move {
            let desk = Desk::Window(owner);
            let Some(back) = own.app.run_git(&desk, &own.repo, t("Finish"), None, |r: &Repository, _: &Cancel| r.finish()).await else { return };
            let text = if standing.what.is_some() { t("Finished.") } else { t("The changes are back. They are also still put aside.") };
            own.app.after_joining(&desk, &own.repo, back, text, standing.what.is_some());
        });
    }

    // ── One file ──

    fn chosen(&self) -> Option<Conflicted> {
        let at = self.list.selected_row()?.index() as usize;
        self.files.borrow().get(at).filter(|f| !f.1).map(|f| f.0.clone())
    }

    fn show_file(self: &Rc<Self>) {
        let (Some(file), Some(repository)) = (self.chosen(), self.app.repository(&self.repo)) else { return };
        self.show_number.set(self.show_number.get() + 1);
        let (own, number) = (self.clone(), self.show_number.get());
        spawn(async move {
            let asked = file.clone();
            let read = move || {
                let merged = repository.merged(&asked)?;
                let contents = |side| match asked.side(side).filter(|_| !asked.is_repository()) {
                    Some(version) => repository.contents(version).map(Some),
                    None => Ok(None),
                };
                let sides = if merged.is_none() { Some([contents(Side::Mine)?, contents(Side::Other)?]) } else { None };
                Ok::<_, margib_core::git::Problem>((merged, sides))
            };
            let Ok(result) = gio::spawn_blocking(read).await else { return };
            if own.show_number.get() != number {
                return;
            }
            let Ok((merged, sides)) = result else { return own.note.set_text(t("Git could not do it.")) };
            // What was chosen and written so far stays, as long as nobody else has changed the file
            let new = Some((file.clone(), merged.clone()));
            if *own.shown.borrow() == new {
                return;
            }
            own.shown.replace(new);
            own.is_edited.set(false);
            own.name.set_text(&one_line(&file.path.to_string_lossy()));
            match (merged, sides) {
                (Some(merged), _) => own.show_text(&file, &merged),
                (None, sides) => own.show_whole(&file, sides.unwrap_or_default()),
            }
        });
    }

    fn show_text(self: &Rc<Self>, file: &Conflicted, merged: &Merged) {
        self.is_filling.set(true);
        self.text_tools.set_visible(true);
        self.ready.set_visible(true);
        let name = file.path.file_name().unwrap_or_default().to_string_lossy();
        let buffer = self.result.buffer();
        let old: Vec<Spot> = self.spots.take();
        old.iter().for_each(|s| [&s.start, &s.end].into_iter().for_each(|m| buffer.delete_mark(m)));
        self.result.set_language(None);
        buffer.begin_irreversible_action();
        buffer.set_text("");
        let mut texts = [Vec::new(), Vec::new()];
        let mut rows = [Vec::new(), Vec::new()];
        let mut numbers = [0, 0];
        let mut spots = Vec::new();
        for piece in &merged.pieces {
            let sides = match piece {
                Piece::Same(text) => [text, text],
                Piece::Conflict { mine, other, .. } => [mine, other],
            };
            let start = rows[0].len();
            let height = sides.iter().map(|s| s.lines().count()).max().unwrap_or(0);
            for n in 0..2 {
                let mut lines = sides[n].lines();
                for _ in 0..height {
                    let line = lines.next();
                    let number = line.map(|_| {
                        numbers[n] += 1;
                        numbers[n]
                    });
                    let kind = if line.is_some() { Kind::Same } else { Kind::Missing };
                    let (old, new) = if n == 0 { (number, None) } else { (None, number) };
                    rows[n].push(Row { kind, old, new, words: Vec::new(), before: None });
                    texts[n].push(one_line(line.unwrap_or("")));
                }
            }
            let mut end = buffer.end_iter();
            if let Piece::Conflict { mine, other, .. } = piece {
                let from = buffer.create_mark(None, &end, true);
                buffer.insert(&mut end, &both(mine, other));
                let to = buffer.create_mark(None, &buffer.end_iter(), true);
                spots.push(Spot { mine: mine.clone(), other: other.clone(), lines: start..start + height, start: from, end: to, choice: Cell::new(Choice::None) });
            } else {
                buffer.insert(&mut end, sides[0]);
            }
        }
        // Until now everything was added behind them. From here on what is written at the end of a place belongs to it.
        for spot in &mut spots {
            let end = buffer.iter_at_mark(&spot.end);
            buffer.delete_mark(&spot.end);
            spot.end = buffer.create_mark(None, &end, false);
        }
        buffer.end_irreversible_action();
        for (n, (texts, rows)) in texts.into_iter().zip(rows).enumerate() {
            let view = &self.sides[n];
            view.set_language(None);
            view.buffer().set_text(&texts.join("\n"));
            view.set_language(syntax::detect(&name, texts.first().map_or("", String::as_str)));
            view.set_side(rows);
            view.set_bands(spots.iter().map(|s| (s.lines.clone(), if n == 0 { Band::Mine } else { Band::Other })).collect());
        }
        self.result.set_language(self.sides[0].language());
        self.spots.replace(spots);
        self.current.set(0);
        self.is_filling.set(false);
        self.pages.set_visible_child(&self.pages.first_child().unwrap_or_else(|| self.whole.clone().upcast()));
        self.look_at_spots();
        let own = Rc::downgrade(self);
        // The sizes are known only then
        glib::idle_add_local_once(move || {
            if let Some(own) = own.upgrade() {
                own.show_spot(true);
            }
        });
    }

    fn text_between(&self, spot: &Spot) -> String {
        let buffer = self.result.buffer();
        buffer.text(&buffer.iter_at_mark(&spot.start), &buffer.iter_at_mark(&spot.end), true).into()
    }

    /// What was decided is seen from the text, also after something was taken back.
    fn look_at_spots(&self) {
        let buffer = self.result.buffer();
        let mut bands = Vec::new();
        for spot in self.spots.borrow().iter() {
            let text = self.text_between(spot);
            let choice = match spot.choice.get() {
                choice @ (Choice::None | Choice::Both) if text == both(&spot.mine, &spot.other) => choice,
                _ if text == spot.mine => Choice::Mine,
                _ if text == spot.other => Choice::Other,
                _ if text == both(&spot.mine, &spot.other) => Choice::None,
                _ => Choice::Own,
            };
            spot.choice.set(choice);
            let (from, to) = (buffer.iter_at_mark(&spot.start), buffer.iter_at_mark(&spot.end));
            let last = to.line() + i32::from(!to.starts_line());
            bands.push((from.line() as usize..last as usize, if choice == Choice::None { Band::Open } else { Band::Mine }));
        }
        self.result.set_bands(bands);
        self.show_state();
    }

    fn show_state(&self) {
        let spots = self.spots.borrow();
        let open = spots.iter().filter(|s| s.choice.get() == Choice::None).count();
        self.count.set_text(&if spots.is_empty() { t("solved in another program").into() } else { tf("conflict {0} of {1}", &[&(self.current.get() + 1), &spots.len()]) });
        let choice = spots.get(self.current.get()).map(|s| s.choice.get());
        for (button, own, title) in [(&self.takes[0], Choice::Mine, "Take Mine"), (&self.takes[1], Choice::Other, "Take the Other"), (&self.both, Choice::Both, "Take Both")] {
            let is_on = choice == Some(own);
            button.set_label(&if is_on { format!("✓ {}", t(title)) } else { t(title).into() });
            button.set_css_classes(&["button", if is_on { "chosen" } else { "" }]);
            button.set_sensitive(choice.is_some());
        }
        self.next.set_sensitive(spots.len() > 1);
        self.ready.set_sensitive(open == 0);
        self.note.set_text(if open == 0 { "" } else { t("The file is done when something is chosen in every conflict.") });
    }

    /// Brings the present conflict into view.
    fn show_spot(&self, with_result: bool) {
        self.show_state();
        let spots = self.spots.borrow();
        let Some(spot) = spots.get(self.current.get()) else { return };
        // Some lines above it are seen too
        self.sides.iter().for_each(|side| side.show_from(spot.lines.start.saturating_sub(3)));
        if with_result {
            let buffer = self.result.buffer();
            let line = buffer.iter_at_mark(&spot.start).line() as usize;
            drop(spots);
            self.result.show_from(line.saturating_sub(2));
            if let Some(at) = buffer.iter_at_line(line as i32) {
                buffer.place_cursor(&at);
            }
        }
    }

    fn put(&self, spot: &Spot, choice: Choice) {
        let text = match choice {
            Choice::Mine => spot.mine.clone(),
            Choice::Other => spot.other.clone(),
            _ => both(&spot.mine, &spot.other),
        };
        spot.choice.set(choice);
        if self.text_between(spot) != text {
            let buffer = self.result.buffer();
            let (mut from, mut to) = (buffer.iter_at_mark(&spot.start), buffer.iter_at_mark(&spot.end));
            buffer.delete(&mut from, &mut to);
            buffer.insert(&mut from, &text);
        }
    }

    fn choose_in(&self, choice: Choice, which: impl Fn(usize) -> bool) {
        self.is_filling.set(true);
        self.result.buffer().begin_user_action();
        self.spots.borrow().iter().enumerate().filter(|(n, _)| which(*n)).for_each(|(_, spot)| self.put(spot, choice));
        self.result.buffer().end_user_action();
        self.is_filling.set(false);
        self.is_edited.set(true);
        self.look_at_spots();
    }

    fn choose(&self, choice: Choice) {
        let current = self.current.get();
        self.choose_in(choice, |n| n == current);
    }

    fn choose_all(&self, choice: Choice) {
        self.choose_in(choice, |_| true);
    }

    /// First to those where nothing is chosen yet.
    fn go_to_next(&self) {
        let next = {
            let spots = self.spots.borrow();
            let count = spots.len().max(1);
            let after = |n: &usize| (self.current.get() + n) % count;
            (1..count).map(|n| after(&n)).find(|n| spots[*n].choice.get() == Choice::None).unwrap_or_else(|| after(&1))
        };
        self.current.set(next);
        self.show_spot(true);
    }

    fn edit(self: &Rc<Self>) {
        if let Some(file) = self.chosen() {
            self.app.view_file(&self.repo.place.root.join(&file.path), true);
        }
    }

    /// Writes the result, and goes on to the next file.
    pub fn finish_file(self: &Rc<Self>) {
        let (Some(owner), Some((file, Some(merged)))) = (self.owner(), self.shown.borrow().clone()) else { return };
        if !self.ready.is_sensitive() {
            return;
        }
        let text = self.result.text().to_string();
        let own = self.clone();
        self.ready.set_sensitive(false);
        spawn(async move {
            let run = move |r: &Repository, _: &Cancel| r.solve(&file, &merged, &text);
            let done = own.app.run_git(&Desk::Window(owner), &own.repo, t("Done"), None, run).await;
            own.is_edited.set(done.is_none());
            own.show_state();
            own.after_file();
        });
    }

    fn take(self: &Rc<Self>, side: Side) {
        let (Some(owner), Some(file)) = (self.owner(), self.chosen()) else { return };
        let own = self.clone();
        spawn(async move {
            let run = move |r: &Repository, _: &Cancel| r.take(&file, side);
            own.app.run_git(&Desk::Window(owner), &own.repo, t("Solve the Conflict"), None, run).await;
            own.after_file();
        });
    }

    fn after_file(self: &Rc<Self>) {
        let is_last = self.standing.borrow().as_ref().is_some_and(|s| s.what.is_none()) && self.files.borrow().iter().filter(|f| !f.1).count() == 1;
        // Nothing else has to be recorded then
        if is_last {
            return self.finish();
        }
        self.refresh(true);
        self.app.repo_changed(&self.repo);
    }

    // ── Files that are taken whole ──

    fn show_whole(self: &Rc<Self>, file: &Conflicted, contents: [Option<Vec<u8>>; 2]) {
        self.spots.take();
        self.text_tools.set_visible(false);
        self.ready.set_visible(false);
        while let Some(old) = self.whole.first_child() {
            self.whole.remove(&old);
        }
        let is_gone = file.mine.is_none() || file.other.is_none();
        self.count.set_text("");
        self.note.set_text(if file.is_repository() {
            t("This is a repository of its own. Choose its version in the terminal.")
        } else if is_gone {
            t("One side has deleted the file, and the other one has changed it.")
        } else {
            t("Lines cannot be compared here, so choose one of the two files.")
        });
        for (n, (side, contents)) in [Side::Mine, Side::Other].into_iter().zip(contents).enumerate() {
            let part = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes([if n == 0 { "firstside" } else { "" }]).build();
            let top = head();
            top.append(&label(t(["Mine|side", "The Other|side"][n]), "diffname"));
            let name = label(&self.side_names[n].text(), "dim");
            name.set_ellipsize(pango::EllipsizeMode::End);
            name.set_hexpand(true);
            top.append(&name);
            if !file.is_repository() {
                let title = match (is_gone, file.side(side).is_some()) {
                    (false, _) => t(["Take Mine", "Take the Other"][n]),
                    (true, true) => t("Keep the File"),
                    (true, false) => t("Delete the File"),
                };
                let own = Rc::downgrade(self);
                top.append(&button(title, "button", move || {
                    if let Some(own) = own.upgrade() {
                        own.take(side);
                    }
                }));
            }
            part.append(&top);
            let picture = contents.as_ref().and_then(|bytes| pictures::load_bytes(bytes, 1200));
            match (picture, contents) {
                (Some((picture, ..)), _) => {
                    let picture =
                        gtk::Picture::builder().paintable(&picture).can_shrink(true).content_fit(gtk::ContentFit::ScaleDown).vexpand(true).css_classes(["pictures"]).build();
                    part.append(&picture);
                }
                (None, Some(bytes)) => {
                    let text = std::str::from_utf8(&bytes).ok().filter(|t| !t.contains('\0'));
                    if let Some(text) = text {
                        let (view, scroll) = code(&self.app);
                        view.set_editable(false);
                        view.buffer().set_text(&text.replace("\r\n", "\n"));
                        part.append(&scroll);
                    } else {
                        part.append(&middle_note(&size_text(bytes.len() as i64)));
                    }
                }
                (None, None) if file.side(side).is_none() => part.append(&middle_note(t("Deleted here"))),
                _ => {}
            }
            self.whole.append(&part);
        }
        self.pages.set_visible_child(&self.whole);
    }

    pub fn is_ready(&self) -> bool {
        self.standing.borrow().as_ref().is_some_and(|s| s.what.is_some()) && self.files.borrow().iter().all(|f| f.1)
    }
}

fn middle_note(text: &str) -> gtk::Label {
    gtk::Label::builder().label(text).css_classes(["note"]).vexpand(true).build()
}
