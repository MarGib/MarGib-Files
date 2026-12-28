//! Changes that were put aside: a list of them, and on the right the files of one and what is different in them.

use super::App;
use super::dialogs::{self, Answer};
use super::diff::DiffPane;
use super::files::{File, Files};
use super::git::{Desk, Repo};
use super::gitwindow::{GitWindow, Page};
use super::style::spawn;
use super::tools::button;
use gtk::prelude::*;
use gtk::{gdk, gio, glib, pango};
use margib_core::Cancel;
use margib_core::git::Repository;
use margib_core::git::shelf::{Shelved, Unshelved};
use margib_core::git::status::Change;
use margib_core::names::date_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, OnceCell, RefCell};
use std::rc::{Rc, Weak};

pub struct Shelf {
    app: Rc<App>,
    repo: Rc<Repo>,
    owner: OnceCell<Weak<GitWindow>>,
    pub middle: gtk::Box,
    pub right: gtk::Box,
    list: gtk::ListBox,
    entries: RefCell<Vec<Shelved>>,
    keep: gtk::CheckButton,
    restore: gtk::Button,
    delete: gtk::Button,
    name: gtk::Label,
    about: gtk::Label,
    files: Rc<Files>,
    diff: DiffPane,
    shown: RefCell<Option<Shelved>>,
    /// Late answers are recognized by these
    show_number: Cell<u32>,
    diff_number: Cell<u32>,
}

fn title_of(entry: &Shelved) -> &str {
    if entry.commit.subject.is_empty() { t("Without a description") } else { &entry.commit.subject }
}

fn about(entry: &Shelved) -> String {
    let date = date_text(entry.commit.time);
    if entry.branch.is_empty() { date } else { format!("{} • {date}", entry.branch) }
}

impl Shelf {
    pub fn new(app: &Rc<App>, repo: &Rc<Repo>) -> Rc<Self> {
        let card = || gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).overflow(gtk::Overflow::Hidden).build();
        let wrapped =
            |class: &str| gtk::Label::builder().xalign(0.0).wrap(true).wrap_mode(pango::WrapMode::WordChar).selectable(true).focusable(false).css_classes([class]).build();
        let shelf = Rc::new(Shelf {
            app: app.clone(),
            repo: repo.clone(),
            owner: OnceCell::new(),
            middle: card(),
            right: card(),
            list: gtk::ListBox::builder().css_classes(["shelf"]).build(),
            entries: Default::default(),
            keep: gtk::CheckButton::builder().label(t("Keep it here as well")).css_classes(["amend"]).build(),
            restore: button(t("Bring Back"), "primary", || ()),
            delete: button(t("Delete…"), "button", || ()),
            name: wrapped("commitname"),
            about: wrapped("commitabout"),
            files: Files::new(false),
            diff: DiffPane::new(app, &[]),
            shown: Default::default(),
            show_number: Default::default(),
            diff_number: Default::default(),
        });
        shelf.lay_out();
        shelf.connect();
        shelf
    }

    pub fn belong_to(&self, owner: &Rc<GitWindow>) {
        let _ = self.owner.set(Rc::downgrade(owner));
    }

    fn owner(&self) -> Option<Rc<GitWindow>> {
        self.owner.get()?.upgrade()
    }

    fn lay_out(&self) {
        self.list.update_property(&[gtk::accessible::Property::Label(t("Put Aside|git"))]);
        self.middle.append(&gtk::ScrolledWindow::builder().child(&self.list).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build());
        self.middle.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        let below = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).css_classes(["describe"]).build();
        below.append(&self.keep);
        let line = gtk::Box::builder().spacing(8).homogeneous(true).build();
        line.append(&self.restore);
        line.append(&self.delete);
        below.append(&line);
        self.middle.append(&below);

        let head = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(3).css_classes(["commithead"]).build();
        head.append(&self.name);
        head.append(&self.about);
        self.right.append(&head);
        self.files.root.set_propagate_natural_height(true);
        self.files.root.set_max_content_height(170);
        self.files.root.set_min_content_height(38);
        self.files.view.set_vexpand(false);
        self.right.append(&self.files.root);
        self.right.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        self.diff.root.remove_css_class("card");
        self.diff.root.set_vexpand(true);
        self.right.append(&self.diff.root);
    }

    fn connect(self: &Rc<Self>) {
        let on = |run: fn(&Rc<Shelf>)| {
            let own = Rc::downgrade(self);
            move || {
                if let Some(own) = own.upgrade() {
                    run(&own);
                }
            }
        };
        let (chosen, restore, delete) = (on(|s| s.show_chosen()), on(|s| s.restore()), on(|s| s.delete()));
        self.list.connect_row_selected(move |_, _| chosen());
        self.restore.connect_clicked(move |_| restore());
        self.delete.connect_clicked(move |_| delete());
        self.files.on_select(on(|s| s.show_diff()));
        let keys = gtk::EventControllerKey::new();
        let delete = on(|s| s.delete());
        keys.connect_key_pressed(move |_, key, _, _| {
            if !matches!(key, gdk::Key::Delete | gdk::Key::F8) {
                return glib::Propagation::Proceed;
            }
            delete();
            glib::Propagation::Stop
        });
        self.list.add_controller(keys);
    }

    pub fn is_empty(&self) -> bool {
        self.entries.borrow().is_empty()
    }

    pub fn set(&self, entries: Vec<Shelved>) {
        if *self.entries.borrow() == entries {
            return;
        }
        let was = self.current().map(|e| e.commit.id);
        let at = was.and_then(|id| entries.iter().position(|e| e.commit.id == id)).unwrap_or(0);
        self.entries.take();
        self.list.remove_all();
        for entry in &entries {
            let row = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).build();
            row.append(&gtk::Label::builder().label(title_of(entry)).xalign(0.0).ellipsize(pango::EllipsizeMode::End).build());
            row.append(&gtk::Label::builder().label(about(entry)).xalign(0.0).ellipsize(pango::EllipsizeMode::End).css_classes(["small"]).build());
            self.list.append(&row);
        }
        self.entries.replace(entries);
        self.list.select_row(self.list.row_at_index(at as i32).as_ref());
    }

    fn current(&self) -> Option<Shelved> {
        self.entries.borrow().get(self.list.selected_row()?.index() as usize).cloned()
    }

    pub fn focus(&self) -> bool {
        self.list.selected_row().is_some_and(|row| row.grab_focus())
    }

    pub fn focus_files(&self) -> bool {
        self.files.view.grab_focus()
    }

    fn show_chosen(self: &Rc<Self>) {
        let entry = self.current();
        let is_there = entry.is_some();
        self.restore.set_sensitive(is_there);
        self.delete.set_sensitive(is_there);
        self.show_number.set(self.show_number.get() + 1);
        self.shown.replace(entry.clone());
        let Some(entry) = entry else { return };
        self.name.set_text(title_of(&entry));
        self.about.set_text(&about(&entry));
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (own, number) = (self.clone(), self.show_number.get());
        spawn(async move {
            let Ok(files) = gio::spawn_blocking(move || repository.files_of_shelved(&entry)).await else { return };
            if own.show_number.get() != number {
                return;
            }
            let file = |(change, counts)| File { change, checked: Cell::new(false), is_part: Cell::new(false), doubt: String::new(), counts };
            own.files.set(files.unwrap_or_default().into_iter().map(file).collect(), None);
        });
    }

    fn show_diff(self: &Rc<Self>) {
        self.diff_number.set(self.diff_number.get() + 1);
        let (Some(entry), Some(change)) = (self.shown.borrow().clone(), self.files.current()) else { return self.diff.say("") };
        let Some(repository) = self.app.repository(&self.repo) else { return };
        let (own, number) = (self.clone(), self.diff_number.get());
        spawn(async move {
            let asked = change.clone();
            let Ok(result) = gio::spawn_blocking(move || repository.diff_of_shelved(&entry, &asked)).await else { return };
            if own.diff_number.get() == number {
                match result {
                    Ok(diff) => own.diff.show(&change, &diff, false),
                    Err(_) => own.diff.say(t("Git could not do it.")),
                }
            }
        });
    }

    fn restore(self: &Rc<Self>) {
        let (Some(entry), Some(owner)) = (self.current(), self.owner()) else { return };
        let (own, keep) = (self.clone(), self.keep.is_active());
        self.restore.set_sensitive(false);
        spawn(async move {
            let title = t("Bring Back");
            let done = own.app.run_git(&Desk::Window(owner.clone()), &own.repo, title, None, move |r, _| r.unshelve(&entry, keep)).await;
            own.restore.set_sensitive(own.current().is_some());
            let Some(done) = done else { return };
            own.keep.set_active(false);
            own.app.repo_changed(&own.repo);
            owner.go_to(Page::Changes);
            match done {
                Unshelved::Whole => owner.say(t("The changes are back.")),
                Unshelved::Waits => owner.say(t("Your changes are still put aside.")),
                Unshelved::Conflict(files) => {
                    let names = super::tools::list_of_problems(&files.iter().map(|f| f.to_string_lossy().into_owned()).collect::<Vec<_>>());
                    let message = t(
                        "These files have changed in the meantime, so both versions are in them now, between the signs <<<<<<< and >>>>>>>. Choose what stays. The changes are also still put aside.",
                    );
                    dialogs::info(&owner.window, title, &format!("{message}\n\n{names}"));
                }
            }
        });
    }

    fn delete(self: &Rc<Self>) {
        let (Some(entry), Some(owner)) = (self.current(), self.owner()) else { return };
        let (own, count) = (self.clone(), self.files.list.borrow().len());
        spawn(async move {
            let title = t("Delete Changes Put Aside");
            let message = format!("{}\n{}\n\n{}", title_of(&entry), about(&entry), tf("Files: {0}", &[&count]));
            if !dialogs::confirm(&owner.window, title, &message, t("Delete"), true).await {
                return;
            }
            if own.app.run_git(&Desk::Window(owner.clone()), &own.repo, title, None, move |r, _| r.drop_shelved(&entry)).await.is_some() {
                own.app.repo_changed(&own.repo);
                owner.say_done(t("Changes put aside were deleted."));
            }
        });
    }
}

/// Asks for a description and for which files. Gives the words, and whether it is about all files.
async fn ask(parent: &gtk::Window, words: &str, chosen: usize, all: usize) -> Option<(String, bool)> {
    let (window, content) = dialogs::frame(parent, t("Put Aside for Later"), 460);
    window.set_modal(true);
    content.append(&dialogs::text(t("The files return to the last commit, and the changes wait in the list on the left until you bring them back.")));
    let field = gtk::Entry::builder().text(words).placeholder_text(t("Description")).activates_default(true).css_classes(["field"]).build();
    field.update_property(&[gtk::accessible::Property::Label(t("Description"))]);
    content.append(&field);
    let some = gtk::CheckButton::builder().label(tf("Selected files ({0})", &[&chosen])).build();
    let every = gtk::CheckButton::builder().label(tf("All changes ({0})", &[&all])).group(&some).build();
    if chosen > 0 && chosen < all {
        content.append(&some);
        content.append(&every);
        some.set_active(true);
    } else {
        every.set_active(true);
    }
    let (answer, receiver) = Answer::new(&window);
    dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None), (t("Put Aside"), "primary", Some(()))]);
    window.present();
    field.grab_focus();
    receiver.await.ok()?;
    Some((field.text().trim().to_string(), every.is_active()))
}

impl GitWindow {
    pub(super) fn put_aside(self: &Rc<Self>, words: String, chosen: Vec<Change>, all: usize) {
        let own = self.clone();
        spawn(async move {
            let Some((words, mut is_all)) = ask(&own.window, &words, chosen.len(), all).await else { return };
            let (desk, title) = (Desk::Window(own.clone()), t("Put Aside for Later"));
            if !is_all {
                let list = chosen.clone();
                let Some(is_more) = own.app.run_git(&desk, &own.repo, title, None, move |r, _| r.is_more_prepared(&list)).await else { return };
                let message = t("Another program has prepared changes in other files too, and Git would put them aside together with these. Put all changes aside?");
                if is_more && !dialogs::confirm(&own.window, title, message, t("Put All Aside"), false).await {
                    return;
                }
                is_all |= is_more;
            }
            let shelve = move |r: &Repository, _: &Cancel| r.shelve(&words, if is_all { None } else { Some(&chosen) });
            let Some(is_done) = own.app.run_git(&desk, &own.repo, title, Some(t("Putting changes aside…")), shelve).await else { return };
            own.say(t(if is_done { "Changes put aside. They wait in the list on the left." } else { "There was nothing to put aside." }));
            own.app.repo_changed(&own.repo);
        });
    }
}
