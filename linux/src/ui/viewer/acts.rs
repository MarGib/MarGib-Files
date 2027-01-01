//! What can be done with the file on the screen: a new name, the Trash, the other panel, and undoing all of that.

use super::super::actions;
use super::super::menu::{self, Choice, Entry};
use super::super::panel::Cursor;
use super::super::style::{blocking, rgba};
use super::*;
use margib_core::album;
use margib_core::history::{self, Direction};
use margib_core::names::{name_problem, split_name};
use margib_core::naming::{self, Given};
use margib_core::place::Wish;
use margib_core::store::{self, TAGS};
use margib_core::theme::Color;
use margib_core::transfer::{Job, Source};
use margib_core::trash;
use std::sync::atomic::Ordering::Relaxed;

thread_local! {
    /// The name that was given last, for the idea of the next one
    static BEFORE: RefCell<String> = const { RefCell::new(String::new()) };
}

pub enum Deed {
    Named {
        from: PathBuf,
        to: PathBuf,
    },
    /// Out of the album: the place, and the file while it is away
    Removed {
        at: usize,
        path: PathBuf,
        entry: Option<album::Entry>,
    },
    /// Nothing in the album has changed
    Copied,
}

impl Viewer {
    // ── The clipboard ──

    pub(super) fn copy_image(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move { own.say(&own.app.put_image(&own.shown().path()).await) });
    }

    /// The file, and the picture for programs that take only those. One that was fetched from a phone or from the past lies here only for a moment, so there it is the picture.
    pub(super) fn copy(self: &Rc<Self>) {
        let path = self.shown().path();
        if is_fetched(&path) {
            return self.copy_image();
        }
        let told = self.app.put_file(&path, self.shown().kind == Some(Kind::Img));
        let has_place = self.shown().facts.borrow().as_ref().is_some_and(|f| f.place.is_some());
        self.say(if has_place { t("Copied the original, with the place where it was taken. Without it: Share") } else { &told });
    }

    /// Everything that the list shows.
    pub(super) fn copy_all(self: &Rc<Self>) {
        let paths: Vec<_> =
            self.album.borrow().iter().flat_map(|a| (0..a.len()).filter_map(|n| a.get(n)).filter(|e| !e.is_gone).map(|e| e.path.clone()).collect::<Vec<_>>()).collect();
        self.say(&self.app.put_files_on_clipboard(&paths));
    }

    pub(super) fn share(self: &Rc<Self>) {
        self.open_share(false);
    }

    fn open_share(self: &Rc<Self>, by_mail: bool) {
        self.set_full(false);
        let own = self.clone();
        let shown = self.shown();
        let button = shown.reader.get().map_or_else(|| Some(&self.bar.share).filter(|b| b.is_visible()).unwrap_or(&self.bar.more), |r| r.more_button());
        self.app.share(self.window.upcast_ref(), Some(button), vec![self.shown().path()], by_mail, move |text| own.say(text));
    }

    // ── A new name ──

    /// The file on the screen, when it is one of this computer that can get another name.
    fn own_path(&self) -> Option<PathBuf> {
        let shown = self.shown();
        let path = shown.path();
        (shown.kind.is_some() && path.is_absolute() && !is_fetched(&path) && place::of(&path).is_none()).then_some(path)
    }

    pub(super) fn start_naming(self: &Rc<Self>) {
        let Some(path) = self.own_path().filter(|_| !self.field.is_open()) else { return };
        let name = display_name(&path);
        let (stem, ending) = split_name(&name);
        let (at, of) = self.album.borrow().as_ref().map_or((1, 1), |a| (a.now() + 1, a.len()));
        let count = if of > 1 { tf("{0} of {1}", &[&at, &of]) } else { String::new() };
        self.bar.plain.set_visible(false);
        self.bar.root.set_visible(true);
        self.field.open(stem, ending, &count, at < of);
        self.show_ideas(&self.shown());
        if !is_near(&path) {
            return;
        }
        let (own, shown) = (self.clone(), self.shown());
        spawn(async move {
            let found = background(move || naming::companions(&path)).await;
            if shown.closed.is_set() || !own.field.is_open() || found.is_empty() {
                return;
            }
            let names: Vec<_> = found.iter().map(|p| display_name(p)).collect();
            own.field.together.set_label(Some(&tf("Also rename: {0}", &[&names.join(", ")])));
            own.field.together.set_visible(true);
            own.field.companions.replace(found);
        });
    }

    /// Again when more is known about the file.
    pub(super) fn show_ideas(&self, shown: &Shown) {
        if !self.field.is_open() {
            return;
        }
        let kind = kind_of(&shown.path.borrow());
        let known = shown.facts.borrow().as_ref().map(|f| f.known.clone()).unwrap_or_default();
        let ideas = BEFORE.with_borrow(|before| naming::ideas(kind, &known, before, &self.field.old.borrow()));
        self.field.show_ideas(&ideas);
    }

    pub(super) fn close_field(&self) {
        if !self.field.is_open() {
            return;
        }
        self.field.close();
        self.bar.plain.set_visible(true);
        match self.shown().picture.get() {
            Some(picture) => drop(picture.grab_focus()),
            None => gtk::prelude::GtkWindowExt::set_focus(&self.window, None::<&gtk::Widget>),
        }
        if let Some(reader) = self.shown().reader.get() {
            reader.show_name(&display_name(&self.shown().path()));
            reader.focus();
        }
        self.show_lower_bar();
    }

    pub(super) fn key_of_field(self: &Rc<Self>, key: gdk::Key, mods: gdk::ModifierType) -> bool {
        use gdk::Key;
        let focus = gtk::prelude::GtkWindowExt::focus(&self.window);
        let is_typing = focus.is_some_and(|f| f.is_ancestor(&self.field.entry));
        let shift = mods == gdk::ModifierType::SHIFT_MASK;
        match key {
            Key::Escape => self.close_field(),
            Key::Tab | Key::ISO_Left_Tab if is_typing && (mods.is_empty() || shift) => self.name_next(!shift),
            Key::Return | Key::KP_Enter if is_typing => self.save_name(|_| {}),
            Key::Down if is_typing => {
                if let Some(first) = self.field.ideas.first_child().and_then(|c| c.next_sibling()) {
                    first.grab_focus();
                }
            }
            _ => return false,
        }
        true
    }

    /// Saves the name and opens the field for the file beside this one.
    pub(super) fn name_next(self: &Rc<Self>, forward: bool) {
        self.save_name(move |own| {
            if own.can_turn(forward) {
                own.turn(forward);
                own.start_naming();
            }
        });
    }

    /// Does something when the name that is being written is saved. When it cannot be saved, nothing happens but a message.
    pub(super) fn when_named(self: &Rc<Self>, then: impl FnOnce(&Rc<Self>) + 'static) {
        if self.field.is_open() { self.save_name(then) } else { then(self) }
    }

    pub(super) fn save_name(self: &Rc<Self>, then: impl FnOnce(&Rc<Self>) + 'static) {
        let Some(path) = self.own_path() else { return then(self) };
        let (stem, old) = (self.field.stem(), self.field.old.borrow().clone());
        if stem == old {
            self.close_field();
            return then(self);
        }
        let ending = display_name(&path)[old.len()..].to_string();
        if let Some(problem) = name_problem(&format!("{stem}{ending}")).or(stem.is_empty().then(|| t("Type a name."))) {
            return self.field.show_problem(problem, "", "");
        }
        if self.app.queue.uses(&path) {
            return self.field.show_problem(t("This file is being copied now."), "", "");
        }
        let companions = if self.field.together.is_active() { self.field.companions.borrow().clone() } else { Vec::new() };
        let own = self.clone();
        spawn(async move {
            let (from, new) = (path.clone(), stem.clone());
            let result = background(move || {
                naming::rename(&from, &new, &companions).map_err(|e| {
                    let free = naming::is_taken(&e).then(|| naming::free_stem(&from, &new, &companions));
                    (e.to_string(), free)
                })
            })
            .await;
            match result {
                Ok(Given { number, to }) => {
                    BEFORE.set(stem);
                    own.deeds.borrow_mut().push((number, Deed::Named { from: path.clone(), to: to.clone() }));
                    own.close_field();
                    own.has_name(&path, &to);
                    own.say_done(t("Renamed."), true);
                    own.refresh_panels();
                    then(&own);
                }
                Err((_, Some(free))) => {
                    let title = tf("Use: {0}", &[&free]);
                    own.field.show_problem(t("A file with this name is already here."), &title, &free);
                }
                Err((why, None)) => own.field.show_problem(&why, "", ""),
            }
        });
    }

    /// The file goes on under another name, also while it plays.
    fn has_name(self: &Rc<Self>, from: &Path, to: &Path) {
        let id = self.album.borrow_mut().as_mut().and_then(|a| {
            let n = a.rename(from, to)?;
            a.get(n).map(|e| e.id)
        });
        id.into_iter().for_each(|id| self.shelf.refresh_one(id));
        let shown = self.shown();
        if *shown.path.borrow() != from {
            return;
        }
        let is_open = shown.picture.get().is_some() && shown.facts.borrow().is_some() || shown.player.get().is_some_and(|p| p.about().is_some());
        if !is_open {
            // It was still being read under the old name, where there is nothing any more
            return self.start(to, false, Duration::ZERO, false);
        }
        shown.path.replace(to.to_path_buf());
        if let Some(player) = shown.player.get() {
            player.set_path(to);
        }
        set_title(&self.window, &display_name(to));
        self.show_bar();
    }

    /// The panels read their folders again, and the cursor stays on this file.
    fn refresh_panels(self: &Rc<Self>) {
        let own = self.clone();
        spawn(async move {
            let side = own.panel.get();
            own.app.refresh_both(side, Cursor::default()).await;
            own.point_panel();
        });
    }

    // ── The Trash and the other panel ──

    /// Out of the album; the next one comes to the screen. After the last one the window closes.
    fn take_out(self: &Rc<Self>, path: &Path) -> Deed {
        let (at, entry, count, now) = {
            let mut album = self.album.borrow_mut();
            let place = album.as_mut().and_then(|a| Some((a.find(path)?, a)));
            match place {
                Some((n, album)) => (n, album.remove(n), album.len(), album.now()),
                None => (0, None, 0, 0),
            }
        };
        if count == 0 {
            self.window.close();
        } else {
            self.shelf.set(count, now);
            self.show_side();
            if *self.shown().path.borrow() == path {
                self.show_current();
            }
        }
        Deed::Removed { at, path: path.to_path_buf(), entry }
    }

    pub(super) fn delete(self: &Rc<Self>) {
        let Some(path) = self.own_path() else { return };
        if self.app.queue.uses(&path) {
            return self.say(t("This file is being copied now."));
        }
        let own = self.clone();
        spawn(async move {
            let first = path.clone();
            let (paths, has_trash) = background(move || {
                let mut paths = vec![first.clone()];
                if is_near(&first) {
                    paths.extend(naming::companions(&first));
                }
                // Servers have none, and they are not asked
                let has_trash = is_near(&first) && trash::is_available(&first);
                (paths, has_trash)
            })
            .await;
            let what = paths.iter().map(|p| display_name(p)).collect::<Vec<_>>().join(", ");
            let title = if has_trash { t("Move to Trash") } else { t("Delete Permanently…").trim_end_matches('…') };
            if !has_trash || own.app.options().confirm_delete {
                let (question, yes) =
                    if has_trash { (tf("Move to the Trash: {0}?", &[&what]), title) } else { (tf("Delete permanently: {0}?\nThis cannot be undone.", &[&what]), t("Delete")) };
                if !dialogs::confirm(&own.window, title, &question, yes, !has_trash).await {
                    return;
                }
            }
            if let Some(player) = own.player().filter(|_| *own.shown().path.borrow() == path) {
                player.close();
            }
            let note = format!("{}: {what}", t(if has_trash { "Move to Trash" } else { "Delete" }));
            let (number, errors) = blocking(move || actions::remove(note, paths, !has_trash)).await.unwrap_or_default();
            let gone = path.clone();
            if background(move || margib_core::names::exists(&gone)).await {
                own.show_current();
                dialogs::info(&own.window, t("Delete"), &errors.join("\n"));
                return;
            }
            let deed = own.take_out(&path);
            if number > 0 {
                own.deeds.borrow_mut().push((number, deed));
            }
            own.say_done(&if has_trash { tf("Moved to Trash: {0}", &[&what]) } else { format!("{}: {what}", t("Deleted")) }, number > 0);
            own.refresh_panels();
        });
    }

    /// Where F5 and F6 put the file.
    fn target(&self) -> PathBuf {
        self.app.panel(1 - self.panel.get()).path()
    }

    pub(super) fn show_target(&self) {
        super::super::set_tip(&self.bar.to_panel, &format!("{} (F6)", tf("Move to {0}", &[&display_name(&self.target())])));
        super::super::set_tip(&self.bar.trash, &format!("{} (Del)", t("Move to Trash")));
    }

    pub(super) fn transfer(self: &Rc<Self>, moves: bool) {
        let (Some(path), target) = (self.own_path(), self.target()) else { return };
        if let Some(why) = place::of(&target).and_then(|p| p.refuses(Wish::Write).or_else(|| p.refuses(Wish::RealPath))) {
            return self.say(why);
        }
        if path.parent() == Some(&target) {
            return self.say(t("The other panel shows the same folder."));
        }
        if self.app.queue.uses(&path) {
            return self.say(t("This file is being copied now."));
        }
        let own = self.clone();
        spawn(async move {
            let first = path.clone();
            let paths = background(move || {
                let mut paths = vec![first.clone()];
                if is_near(&first) {
                    paths.extend(naming::companions(&first));
                }
                paths
            })
            .await;
            let sources: Vec<_> = paths.into_iter().filter_map(|from| Some(Source { to: target.join(from.file_name()?), from })).collect();
            let to = target.clone();
            let job = own.app.carry(&own.window, moves, move |ask| Job::new(sources, &to, moves, Some(ask))).await;
            let number = job.number.load(Relaxed);
            if number == 0 {
                return;
            }
            let (name, folder) = (display_name(&path), display_name(&target));
            let gone = path.clone();
            let is_gone = moves && background(move || !margib_core::names::exists(&gone)).await;
            let deed = if is_gone { own.take_out(&path) } else { Deed::Copied };
            own.deeds.borrow_mut().push((number, deed));
            own.say_done(&if moves { tf("Moved to {0}: {1}", &[&folder, &name]) } else { tf("Copied to {0}: {1}", &[&folder, &name]) }, true);
            own.point_panel();
        });
    }

    // ── Undo ──

    /// Only what was done in this window. The rest belongs to the panel.
    pub(super) fn undo(self: &Rc<Self>, direction: Direction) {
        let is_undo = direction == Direction::Undo;
        let Some(number) = history::last(direction) else {
            return self.say(t(if is_undo { "Nothing to undo." } else { "Nothing to redo." }));
        };
        if !self.deeds.borrow().iter().any(|d| d.0 == number) {
            return self.say(t("The last change was made outside of this window. Undo it in the panel."));
        }
        let own = self.clone();
        spawn(async move {
            let Ok((message, changed)) = blocking(move || history::run(direction)).await else { return };
            if changed {
                own.follow_undo(number, is_undo);
                own.refresh_panels();
            }
            own.say(&message);
        });
    }

    fn follow_undo(self: &Rc<Self>, number: u64, is_undo: bool) {
        let Some(n) = self.deeds.borrow().iter().position(|d| d.0 == number) else { return };
        let deed = std::mem::replace(&mut self.deeds.borrow_mut()[n].1, Deed::Copied);
        let deed = match deed {
            Deed::Named { from, to } => {
                let (old, new) = if is_undo { (&to, &from) } else { (&from, &to) };
                self.has_name(old, new);
                self.go_to(new);
                Deed::Named { from, to }
            }
            Deed::Removed { at, path, entry: Some(entry) } if is_undo => {
                let place = self.album.borrow_mut().as_mut().map(|a| (a.put_back(at, entry), a.len()));
                if let Some((n, count)) = place {
                    self.shelf.set(count, n);
                    self.show_side();
                    self.show_current();
                }
                Deed::Removed { at, path, entry: None }
            }
            Deed::Removed { path, entry: None, .. } if !is_undo => self.take_out(&path),
            other => other,
        };
        if let Some(place) = self.deeds.borrow_mut().get_mut(n) {
            place.1 = deed;
        }
    }

    fn go_to(self: &Rc<Self>, path: &Path) {
        let n = self.album.borrow().as_ref().and_then(|a| a.find(path).filter(|n| *n != a.now()));
        n.into_iter().for_each(|n| self.go(n));
    }

    // ── The menu ──

    pub(super) fn plays_on(&self) -> bool {
        self.app.settings.borrow().flag("playNext", false)
    }

    pub(super) fn show_more(self: &Rc<Self>) {
        menu::popup(&self.app, &self.bar.more, None, self.entries(false)).set_position(gtk::PositionType::Top);
    }

    /// `is_at_picture`: opened with the right button.
    pub(super) fn entries(self: &Rc<Self>, is_at_picture: bool) -> Vec<Entry> {
        let shown = self.shown();
        let path = shown.path();
        let entry = |title: &str, symbol, keys, act: fn(&Rc<Viewer>)| {
            let own = self.clone();
            Entry::Choice(Choice { symbol, keys, ..Choice::new(title, || false, move || act(&own)) })
        };
        let mut list = Vec::new();
        if !is_fetched(&path) {
            list.push(entry(t("Copy"), "copy", "Ctrl+C", Viewer::copy));
        }
        if is_at_picture {
            list.push(entry(t("Copy Image"), "copy", "", Viewer::copy_image));
            list.push(Entry::Line);
        }
        if is_at_picture || !self.bar.share.is_visible() {
            list.push(entry(t("Share…"), "share", "S", Viewer::share));
        }
        if is_at_picture {
            list.push(entry(t("Send by E-mail…"), "mail", "", |v| v.open_share(true)));
        }
        list.push(Entry::Line);
        if self.own_path().is_some() {
            list.push(entry(t("Copy to Other Panel"), "copyToOther", "F5", |v| v.transfer(false)));
            list.push(entry(t("Move to Other Panel"), "moveToOther", "F6", |v| v.transfer(true)));
            list.push(Entry::Line);
            list.push(entry(t("Show in Files"), "revealInFinder", "", |v| v.app.reveal_path(&v.shown().path())));
            list.push(entry(t("Copy Path"), "copyPath", "", |v| {
                v.window.clipboard().set_text(&v.shown().path.borrow().to_string_lossy());
                v.say(t("Path copied."));
            }));
        }
        list.push(entry(t("Metadata and EXIF…"), "metadata", "", |v| {
            let own = v.clone();
            spawn(async move { own.app.show_details(&own.window, &own.shown().path()).await });
        }));
        if self.own_path().is_some() {
            let now = path.parent().and_then(|f| store::tags_in(f).get(&path).copied()).unwrap_or(0);
            let tag = |n: usize| {
                let (own, (name, color)) = (self.clone(), TAGS[n]);
                let color = if n == 0 { gdk::RGBA::TRANSPARENT } else { rgba(Color::hex(color)) };
                Entry::Choice(Choice { dot: vec![color], ..Choice::new(t(name), move || usize::from(now) == n, move || own.set_tag(n as u8)) })
            };
            list.push(Entry::Group("tags", t("Color tag").into(), (1..TAGS.len()).chain([0]).map(tag).collect()));
        }
        if shown.kind == Some(Kind::Audio) {
            let (is_on, own) = (self.clone(), self.clone());
            list.push(Entry::Line);
            list.push(Entry::Choice(Choice::new(
                t("Play the Next Track Afterwards"),
                move || is_on.plays_on(),
                move || {
                    let on = !own.plays_on();
                    own.app.settings.borrow_mut().set_flag("playNext", on);
                    own.app.save_soon();
                },
            )));
        }
        list
    }

    /// For the bar of a reader, which has no other buttons for the file.
    pub fn entries_of_book(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |title: &str, symbol, keys, act: fn(&Rc<Viewer>)| {
            let own = self.clone();
            Entry::Choice(Choice { symbol, keys, ..Choice::new(title, || false, move || act(&own)) })
        };
        let mut list = vec![entry(t("Open in another program"), "openSelected", "", |v| v.open_outside()), entry(t("Share…"), "share", "S", Viewer::share)];
        list.push(entry(t("Details"), "metadata", "Ctrl+I", Viewer::toggle_details));
        if self.own_path().is_some() {
            list.push(Entry::Line);
            list.push(entry(t("Rename"), "rename", "F2", Viewer::start_naming));
            list.push(entry(t("Move to Trash"), "moveToTrash", "Delete", Viewer::delete));
        }
        let is_share = |e: &Entry| matches!(e, Entry::Choice(c) if c.keys == "S");
        list.push(Entry::Line);
        list.extend(self.entries(false).into_iter().filter(|e| !is_share(e)));
        list
    }

    fn set_tag(self: &Rc<Self>, tag: u8) {
        let Some(path) = self.own_path() else { return };
        store::set_tags([path], tag);
        self.refresh_panels();
    }
}
