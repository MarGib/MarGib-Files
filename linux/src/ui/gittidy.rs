//! Commits that are not on a server yet are put in order: moved, joined, described anew or left out, with a look at
//! what comes of it before anything is done.

use super::dialogs::{self, Answer};
use super::diff::one_line;
use super::git::{Desk, Repo};
use super::icons::Icon;
use super::style::spawn;
use super::tools::{button, cancel_button};
use super::{App, keys, label};
use gtk::prelude::*;
use gtk::{gdk, glib, pango};
use margib_core::git::history::Commit;
use margib_core::git::join::{Entry, Fate, MOST, Tidied};
use margib_core::text::{t, tf};
use std::cell::RefCell;
use std::collections::HashSet;
use std::path::PathBuf;
use std::rc::Rc;

/// A commit with everything that is wished for it.
struct Item {
    commit: Commit,
    files: Vec<PathBuf>,
    /// Its own words, and the new ones
    old_words: String,
    words: Option<String>,
    fate: Fate,
}

impl Item {
    fn title(&self) -> String {
        match &self.words {
            Some(words) => one_line(words.lines().next().unwrap_or_default()),
            None => one_line(&self.commit.subject),
        }
    }
}

struct Tidy {
    app: Rc<App>,
    desk: Desk,
    repo: Rc<Repo>,
    window: gtk::Window,
    /// The newest first
    items: RefCell<Vec<Item>>,
    /// What a server has already: its subject and the name of its branch
    base: Option<(String, String)>,
    list: gtk::ListBox,
    count: gtk::Label,
    result: gtk::Box,
    warning: gtk::Box,
    warning_text: gtk::Label,
    go: gtk::Button,
}

/// Whether there is something to put in order: two commits at least, no joined branches among them and not too many.
pub fn can_tidy(unsent: &[Commit]) -> bool {
    (2..=MOST).contains(&unsent.len()) && unsent.iter().all(|c| c.parents.len() < 2)
}

fn upright(class: &str) -> gtk::Box {
    gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes([class]).build()
}

fn clear(widget: &gtk::Box) {
    while let Some(child) = widget.first_child() {
        widget.remove(&child);
    }
}

impl App {
    pub fn tidy_commits(self: &Rc<Self>, desk: &Desk, repo: &Rc<Repo>) {
        let (app, desk, repo) = (self.clone(), desk.clone(), repo.clone());
        spawn(async move {
            let look = |r: &margib_core::git::Repository, _: &margib_core::Cancel| {
                let unsent = r.unsent()?;
                let base = match unsent.last().and_then(|c| c.parents.first()) {
                    Some(id) => Some((r.subject_of(id)?, r.title_of(id)?)),
                    None => None,
                };
                let items = unsent.iter().map(|c| {
                    let files = r.files_of(c)?.into_iter().map(|(change, _)| change.path).collect();
                    Ok(Item { commit: c.clone(), files, old_words: r.message(c)?, words: None, fate: Fate::Keep })
                });
                Ok((items.collect::<margib_core::git::Result<Vec<_>>>()?, base, can_tidy(&unsent)))
            };
            let Some((items, base, can)) = app.run_git(&desk, &repo, t("Put Unsent Commits in Order"), None, look).await else { return };
            if can {
                Tidy::open(&app, &desk, &repo, items, base);
            } else {
                desk.say(&app, t("There are no unsent commits that can be put in order."));
            }
        });
    }
}

impl Tidy {
    fn open(app: &Rc<App>, desk: &Desk, repo: &Rc<Repo>, items: Vec<Item>, base: Option<(String, String)>) {
        let screen = app.screen();
        let (window, body) = dialogs::frame(&desk.window(app), t("Put Unsent Commits in Order"), 1140.min(screen.width() - 60));
        window.set_default_height(600.min(screen.height() - 90));
        window.set_resizable(true);
        window.set_modal(true);
        let cancel = cancel_button(&window);
        let own = Rc::new(Tidy {
            app: app.clone(),
            desk: desk.clone(),
            repo: repo.clone(),
            window,
            items: RefCell::new(items),
            base,
            list: gtk::ListBox::builder().css_classes(["order"]).build(),
            count: label("", "dim"),
            result: upright("outcome"),
            warning: gtk::Box::builder().spacing(8).css_classes(["notice", "warn"]).build(),
            warning_text: gtk::Label::builder().max_width_chars(30).xalign(0.0).wrap(true).wrap_mode(pango::WrapMode::WordChar).build(),
            go: button(t("Put in Order"), "primary", || ()),
        });

        let head = gtk::Box::builder().spacing(8).build();
        head.append(&Icon::new("gitHistory", 18));
        head.append(&label(&repo.branch(), "repotitle"));
        let note = label(t("Only your commits that are not sent yet. You can always undo it."), "dim");
        note.set_hexpand(true);
        note.set_xalign(1.0);
        head.append(&note);
        body.append(&head);

        let sides = gtk::Box::builder().spacing(8).vexpand(true).build();
        let left = upright("card");
        left.set_hexpand(true);
        left.set_overflow(gtk::Overflow::Hidden);
        let hint = label(t("The newest at the top. Drag a commit to move it, or press Alt+↑ and Alt+↓."), "dim");
        hint.set_margin_start(12);
        hint.set_margin_top(9);
        hint.set_margin_bottom(3);
        left.append(&hint);
        left.append(&gtk::ScrolledWindow::builder().child(&own.list).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build());
        sides.append(&left);
        let right = upright("card");
        right.set_size_request(330, -1);
        right.set_hexpand(false);
        let title = gtk::Box::builder().spacing(8).css_classes(["diffhead"]).build();
        let name = label(t("What It Will Look Like"), "diffname");
        name.set_hexpand(true);
        title.append(&name);
        title.append(&own.count);
        right.append(&title);
        right.append(&gtk::ScrolledWindow::builder().child(&own.result).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build());
        own.warning.append(&Icon::new("warning", 16));
        own.warning.append(&own.warning_text);
        own.warning.set_margin_start(12);
        own.warning.set_margin_end(12);
        right.append(&own.warning);
        let foot = gtk::Box::builder().spacing(8).homogeneous(true).css_classes(["orderfoot"]).build();
        foot.append(&cancel);
        foot.append(&own.go);
        right.append(&foot);
        sides.append(&right);
        body.append(&sides);

        // The window keeps it until it is closed
        let kept = RefCell::new(Some(own.clone()));
        own.window.connect_close_request(move |_| {
            kept.take();
            glib::Propagation::Proceed
        });
        let weak = Rc::downgrade(&own);
        own.go.connect_clicked(move |_| {
            if let Some(own) = weak.upgrade() {
                own.run();
            }
        });
        let weak = Rc::downgrade(&own);
        own.list.add_controller(keys::first(move |key, _, state| {
            let Some(own) = weak.upgrade() else { return glib::Propagation::Proceed };
            let row = own.list.selected_row().and_then(|r| usize::try_from(r.index()).ok()).filter(|r| *r < own.items.borrow().len());
            let Some(row) = row else { return glib::Propagation::Proceed };
            match key {
                gdk::Key::Up | gdk::Key::KP_Up if state.contains(gdk::ModifierType::ALT_MASK) => own.shift(row, row.saturating_sub(1)),
                gdk::Key::Down | gdk::Key::KP_Down if state.contains(gdk::ModifierType::ALT_MASK) => own.shift(row, row + 1),
                gdk::Key::F2 => own.describe(row),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        }));
        own.show(0);
        own.window.present();
    }

    /// The row of the commit that this one becomes a part of.
    fn target(items: &[Item], row: usize) -> Option<usize> {
        let older = |from: usize| (from + 1..items.len()).find(|i| items[*i].fate != Fate::Leave);
        let mut at = older(row)?;
        while items[at].fate == Fate::Join {
            match older(at) {
                Some(next) => at = next,
                None => break,
            }
        }
        Some(at)
    }

    fn shift(self: &Rc<Self>, from: usize, to: usize) {
        let to = to.min(self.items.borrow().len() - 1);
        if from != to {
            let item = self.items.borrow_mut().remove(from);
            self.items.borrow_mut().insert(to, item);
        }
        self.show(to);
    }

    fn set_fate(self: &Rc<Self>, row: usize, fate: Fate) {
        self.items.borrow_mut()[row].fate = fate;
        self.show(row);
    }

    /// Everything anew, with the focus on one row.
    fn show(self: &Rc<Self>, row: usize) {
        // The oldest one that stays has nothing before it
        let oldest = self.items.borrow().iter().rposition(|i| i.fate != Fate::Leave);
        if let Some(oldest) = oldest {
            let item = &mut self.items.borrow_mut()[oldest];
            if item.fate == Fate::Join {
                item.fate = Fate::Keep;
            }
        }
        self.list.remove_all();
        super::set_name(&self.list, t("Put Unsent Commits in Order"));
        for n in 0..self.items.borrow().len() {
            self.list.append(&self.row(n, oldest));
        }
        if let Some((subject, _)) = &self.base {
            let line = gtk::Box::builder().spacing(10).css_classes(["sent"]).build();
            line.append(&Icon::new("cloud", 15));
            let name = label(&one_line(subject), "dim");
            name.set_ellipsize(pango::EllipsizeMode::End);
            name.set_hexpand(true);
            line.append(&name);
            line.append(&label(if self.repo.is_only_here() { t("stays as it is") } else { t("already on the server") }, "dim"));
            self.list.append(&gtk::ListBoxRow::builder().child(&line).selectable(false).activatable(false).focusable(false).build());
        }
        if let Some(chosen) = self.list.row_at_index(row as i32) {
            self.list.select_row(Some(&chosen));
            chosen.grab_focus();
        }
        self.show_result();
    }

    fn row(self: &Rc<Self>, n: usize, oldest: Option<usize>) -> gtk::ListBoxRow {
        let items = self.items.borrow();
        let item = &items[n];
        let line = gtk::Box::builder().spacing(8).css_classes(["commitcard"]).build();
        let grip = label("⠿", "dim");
        grip.set_cursor_from_name(Some("grab"));
        line.append(&grip);
        let name = label(&item.title(), if item.fate == Fate::Leave { "leftout" } else { "keptin" });
        name.set_ellipsize(pango::EllipsizeMode::End);
        name.set_hexpand(true);
        name.set_tooltip_text(Some(item.words.as_deref().unwrap_or(&item.old_words)));
        line.append(&name);
        let add = |title: &str, class: &str, run: fn(&Rc<Tidy>, usize)| {
            let own = Rc::downgrade(self);
            let made = button(title, class, move || {
                if let Some(own) = own.upgrade() {
                    // Not in the middle of its own click, because the rows are made anew
                    glib::idle_add_local_once(move || run(&own, n));
                }
            });
            made.set_valign(gtk::Align::Center);
            line.append(&made);
            made
        };
        match item.fate {
            Fate::Leave => drop(add(t("Bring Back"), "chip", |own, n| own.set_fate(n, Fate::Keep))),
            Fate::Join => {
                line.set_margin_start(32);
                add(&format!("✓ {}", t("Joined with Previous")), "chip", |own, n| own.set_fate(n, Fate::Keep)).add_css_class("chosen");
                add(t("Leave Out"), "chip", |own, n| own.set_fate(n, Fate::Leave));
            }
            Fate::Keep => {
                add(t("Reword…"), "chip", |own, n| own.describe(n));
                add(t("Join with Previous"), "chip", |own, n| own.set_fate(n, Fate::Join)).set_sensitive(oldest != Some(n));
                add(t("Leave Out"), "chip", |own, n| own.set_fate(n, Fate::Leave));
            }
        }
        let row = gtk::ListBoxRow::builder().child(&line).build();
        row.update_property(&[gtk::accessible::Property::Label(&item.title())]);

        let drag = gtk::DragSource::builder().actions(gdk::DragAction::MOVE).build();
        drag.set_content(Some(&gdk::ContentProvider::for_value(&(n as u32).to_value())));
        let shown = line.downgrade();
        drag.connect_drag_begin(move |drag, _| {
            if let Some(line) = shown.upgrade() {
                drag.set_icon(Some(&gtk::WidgetPaintable::new(Some(&line)).current_image()), 12, 12);
            }
        });
        row.add_controller(drag);
        let drop = gtk::DropTarget::new(u32::static_type(), gdk::DragAction::MOVE);
        let own = Rc::downgrade(self);
        drop.connect_drop(move |_, value, _, _| {
            let (Some(own), Ok(from)) = (own.upgrade(), value.get::<u32>()) else { return false };
            glib::idle_add_local_once(move || own.shift(from as usize, n));
            true
        });
        row.add_controller(drop);
        row
    }

    fn show_result(&self) {
        clear(&self.result);
        let items = self.items.borrow();
        let kept: Vec<usize> = (0..items.len()).filter(|i| items[*i].fate == Fate::Keep).collect();
        for (at, n) in kept.iter().enumerate() {
            let parts: Vec<&Item> = (0..*n).filter(|i| items[*i].fate == Fate::Join && Tidy::target(&items, *i) == Some(*n)).map(|i| &items[i]).collect();
            let files: HashSet<&PathBuf> = parts.iter().flat_map(|p| &p.files).chain(&items[*n].files).collect();
            let mut about = tf("Files: {0}", &[&files.len()]);
            if !parts.is_empty() {
                let names: Vec<String> = parts.iter().map(|p| tf("“{0}”", &[&p.title()])).collect();
                about = format!("{about}, {}", tf("together with {0}", &[&names.join(", ")]));
            }
            self.result.append(&dot(&items[*n].title(), &about, at > 0, self.base.is_some() || at + 1 < kept.len(), false));
        }
        if let Some((subject, name)) = &self.base {
            self.result.append(&dot(&one_line(subject), if name == subject { "" } else { name }, !kept.is_empty(), false, true));
        }
        self.count.set_text(&if kept.len() == items.len() { String::new() } else { tf("{0} instead of {1}", &[&kept.len(), &items.len()]) });
        let left: Vec<String> = items.iter().filter(|i| i.fate == Fate::Leave).map(|i| tf("“{0}”", &[&i.title()])).collect();
        self.warning.set_visible(!left.is_empty());
        self.warning_text.set_text(&tf("The changes from {0} will be gone from the files.", &[&left.join(", ")]));
        self.go.set_sensitive(self.is_changed(&items));
    }

    fn is_changed(&self, items: &[Item]) -> bool {
        let is_moved = items.windows(2).any(|pair| pair[0].commit.parents.first() != Some(&pair[1].commit.id));
        is_moved || items.iter().any(|i| i.fate != Fate::Keep || i.words.is_some())
    }

    fn describe(self: &Rc<Self>, row: usize) {
        if self.items.borrow()[row].fate != Fate::Keep {
            return;
        }
        let own = self.clone();
        spawn(async move {
            let (words, old) = {
                let items = own.items.borrow();
                (items[row].words.clone().unwrap_or_else(|| items[row].old_words.clone()), items[row].old_words.clone())
            };
            let (window, content) = dialogs::frame(&own.window, t("Reword"), 520);
            window.set_modal(true);
            let text = gtk::TextView::builder().wrap_mode(gtk::WrapMode::WordChar).accepts_tab(false).css_classes(["message"]).build();
            super::set_name(&text, t("Reword"));
            text.buffer().set_text(&words);
            let scroll = gtk::ScrolledWindow::builder().child(&text).css_classes(["messagebox"]).min_content_height(150).build();
            content.append(&scroll);
            let (answer, receiver) = Answer::new(&window);
            let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Change"), "primary", Some(()))]);
            if let Some(last) = made.last().cloned() {
                // An empty description is none
                text.buffer().connect_changed(move |b| last.set_sensitive(!b.text(&b.start_iter(), &b.end_iter(), false).trim().is_empty()));
            }
            window.present();
            text.grab_focus();
            if receiver.await.is_err() {
                return;
            }
            let buffer = text.buffer();
            let words = buffer.text(&buffer.start_iter(), &buffer.end_iter(), false).trim().to_string();
            own.items.borrow_mut()[row].words = Some(words).filter(|w| *w != old);
            own.show(row);
        });
    }

    fn run(self: &Rc<Self>) {
        let entries: Vec<Entry> = self.items.borrow().iter().rev().map(|i| Entry { id: i.commit.id.clone(), fate: i.fate, words: i.words.clone() }).collect();
        let (app, desk, repo) = (self.app.clone(), self.desk.clone(), self.repo.clone());
        // What comes after, a conflict too, is shown in the window of Git
        self.window.close();
        spawn(async move {
            let run = move |r: &margib_core::git::Repository, _: &margib_core::Cancel| r.tidy(&entries, !r.is_clean()?);
            let Some((files, back)) = app.run_git(&desk, &repo, t("Put Unsent Commits in Order"), None, run).await else { return };
            let text = match files {
                Tidied::Same => t("The commits are in order."),
                Tidied::Different => t("The commits are in order, but the files are not the same as before. Undo brings everything back."),
            };
            app.after_joining(&desk, &repo, back, text, true);
        });
    }
}

/// One commit in the picture of the result.
fn dot(title: &str, about: &str, has_above: bool, has_below: bool, is_sent: bool) -> gtk::Box {
    let line = |is_shown: bool| {
        let line = gtk::Box::builder().width_request(2).halign(gtk::Align::Center).build();
        line.add_css_class(if is_shown { "thread" } else { "nothing" });
        line
    };
    let graph = gtk::Box::builder().orientation(gtk::Orientation::Vertical).build();
    let above = line(has_above);
    above.set_height_request(5);
    graph.append(&above);
    graph.append(&gtk::Box::builder().width_request(10).height_request(10).css_classes([if is_sent { "hollow" } else { "bead" }]).build());
    let below = line(has_below);
    below.set_vexpand(true);
    graph.append(&below);
    let words = gtk::Box::builder().orientation(gtk::Orientation::Vertical).hexpand(true).build();
    words.set_margin_bottom(14);
    for (text, class) in [(title, "keptin"), (about, "small")].into_iter().filter(|(t, _)| !t.is_empty()) {
        words.append(&gtk::Label::builder().label(text).xalign(0.0).wrap(true).wrap_mode(pango::WrapMode::WordChar).max_width_chars(30).css_classes([class]).build());
    }
    let whole = gtk::Box::builder().spacing(10).build();
    whole.append(&graph);
    whole.append(&words);
    whole
}
