//! Copying with a choice of the folder, the names, the files, and what happens to those that are there.

use super::pack::segments;
use super::select::{not_understood, pattern_field, remember_pattern};
use super::style::{blocking, spawn};
use super::tools::field;
use super::{App, complete, dialogs, label};
use gtk::prelude::*;
use margib_core::conflicts::Answer;
use margib_core::copyto::{is_strict, measure, missing_folders, new_names, problem};
use margib_core::disks::{same_disk, server_of, space};
use margib_core::folder::SharedFolder;
use margib_core::names::{now, readable, size_text, split_name};
use margib_core::patterns::Patterns;
use margib_core::place::Wish;
use margib_core::text::{t, tf};
use margib_core::transfer::{Choice, Job, Source};
use margib_core::{Cancel, archives, place, places};
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

const POLICIES: [(&str, Option<Choice>); 4] =
    [("Ask|existing file", None), ("Replace older", Some(Choice::ReplaceOlder)), ("Keep both", Some(Choice::KeepBoth)), ("Skip", Some(Choice::Skip))];

/// What the user has typed, when it makes sense.
struct Order {
    target: PathBuf,
    only: Patterns,
    sources: Vec<Source>,
}

struct CopyTo {
    folder: SharedFolder,
    chosen: Vec<u32>,
    /// Where a path begins that has no slash in front
    here: PathBuf,
    /// Servers of both panels as the user knows them
    servers: Vec<(String, PathBuf)>,
    target: gtk::Entry,
    name: gtk::Entry,
    only: gtk::Entry,
    moves: gtk::CheckButton,
    about_target: gtk::Label,
    first: gtk::Label,
    sum: gtk::Label,
    accept: gtk::Button,
    /// Of what is being counted now
    counting: RefCell<Cancel>,
}

fn say(label: &gtk::Label, text: &str, is_problem: bool) {
    label.set_text(text);
    if is_problem { label.add_css_class("problem") } else { label.remove_css_class("problem") }
}

/// The path that the user means by the address of a server or by a path.
fn resolve(text: &str, here: &Path, servers: &[(String, PathBuf)]) -> PathBuf {
    let on_server = servers.iter().find_map(|(address, root)| Some(root.join(text.strip_prefix(address.as_str())?.trim_start_matches('/'))));
    on_server.map_or_else(|| places::full_path(text, here), |path| path.components().collect())
}

impl CopyTo {
    /// The names, checked without asking a disk. What is wrong is told where it was typed.
    fn order(&self) -> Option<Order> {
        say(&self.about_target, "", false);
        let text = self.target.text();
        if text.trim().is_empty() {
            return None;
        }
        let target = resolve(&text, &self.here, &self.servers);
        let wrong = |text: &str| {
            say(&self.first, text, true);
            self.sum.set_text("");
            None
        };
        let pattern = self.only.text();
        let only = if pattern.trim().is_empty() { Patterns::default() } else { Patterns::new(&pattern, now()).map_err(|piece| wrong(&not_understood(&piece))).ok()? };
        let items = self.chosen.iter().map(|n| &self.folder.items[*n as usize]);
        let mut wanted: Vec<_> = items.filter(|i| i.is_folder || only.is_empty() || only.fit(&self.folder.name(i), i)).collect();
        // A folder without such files is left out, and its number would be missing
        if !only.is_empty() {
            wanted.sort_by_key(|i| i.is_folder);
        }
        if wanted.is_empty() {
            return wrong(t("No file fits the pattern"));
        }
        let old: Vec<_> = wanted.iter().map(|i| self.folder.name(i)).collect();
        let mut names: Vec<_> = old.iter().zip(&wanted).map(|(name, i)| (&**name, i.is_folder)).collect();
        // A name for one file is whole only when one was chosen
        let is_rest = names.len() == 1 && self.chosen.len() > 1;
        if is_rest {
            names.push(("", false));
        }
        let Some(mut new) = new_names(&self.name.text(), &names) else { return wrong(t("Add [C] so that the names differ")) };
        new.truncate(wanted.len());
        if let Some(problem) = problem(&new, is_strict(&target)) {
            return wrong(&problem);
        }
        let paths: Vec<_> = wanted.iter().map(|i| self.folder.path_of(i)).collect();
        if wanted.iter().zip(&paths).any(|(i, path)| i.is_folder && target.starts_with(path)) {
            say(&self.about_target, t("A folder cannot be put inside itself."), true);
            return None;
        }
        say(&self.first, &if *old[0] == *new[0] { new[0].clone() } else { format!("{}  →  {}", old[0], new[0]) }, false);
        let sources = paths.into_iter().zip(new).map(|(from, name)| Source { from, to: target.join(name) }).collect();
        Some(Order { target, only, sources })
    }

    fn check(self: &Rc<Self>) {
        self.counting.borrow().cancel();
        let order = self.order();
        self.accept.set_sensitive(order.is_some());
        let Some(order) = order else { return };
        let cancel = Cancel::default();
        self.counting.replace(cancel.clone());
        let own = Rc::downgrade(self);
        let moves = self.moves.is_active();
        gtk::glib::timeout_add_local_once(Duration::from_millis(120), move || {
            spawn(async move {
                if cancel.is_set() {
                    return;
                }
                let (stop, target) = (cancel.clone(), order.target.clone());
                let target = blocking(move || (target.is_dir(), missing_folders(&target), target)).await;
                let Some(own) = own.upgrade().filter(|_| !stop.is_set()) else { return };
                let Ok((is_there, missing, target)) = target else { return };
                match missing.first() {
                    Some(first) => {
                        let above = first.parent().unwrap_or(first);
                        say(&own.about_target, &tf("The folder “{0}” will be created", &[&target.strip_prefix(above).unwrap_or(&target).display()]), false);
                    }
                    None if !is_there => {
                        say(&own.about_target, t("This is a file, not a folder."), true);
                        own.accept.set_sensitive(false);
                    }
                    None => {}
                }
                let own = Rc::downgrade(&own);
                let count = order.sources.len();
                let has_pattern = !order.only.is_empty();
                let found = blocking(move || count_all(&order, moves, &cancel)).await;
                let Some(own) = own.upgrade().filter(|_| !stop.is_set()) else { return };
                let Ok(Some((files, bytes, needed, free))) = found else { return };
                if files == 0 && has_pattern {
                    say(&own.first, t("No file fits the pattern"), true);
                    own.sum.set_text("");
                    return own.accept.set_sensitive(false);
                }
                let fits = free.is_none_or(|free| needed <= free);
                let free = free.map(|free| tf("Free {0}", &[&size_text(free)])).unwrap_or_default();
                let count = if has_pattern { files } else { count };
                let more = if count > 1 { tf("+ {0} more", &[&(count - 1)]) } else { String::new() };
                let parts = [more, size_text(bytes), free];
                say(&own.sum, &parts.into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join("  ·  "), !fits);
                if !fits {
                    own.accept.set_sensitive(false);
                }
            });
        });
    }
}

/// Files, their size, what of it has to be written, and the room for it. Reads the disk.
fn count_all(order: &Order, moves: bool, cancel: &Cancel) -> Option<(usize, i64, i64, Option<i64>)> {
    let paths: Vec<_> = order.sources.iter().map(|s| s.from.clone()).collect();
    let (files, bytes) = if let Some(place) = place::of(paths.first()?) {
        let all = place.everything(&paths, cancel).ok()?;
        let wanted = || all.items.iter().filter(|i| !i.is_folder && !i.is_parent && (order.only.is_empty() || order.only.fit(&all.name(i), i)));
        (wanted().count(), wanted().map(|i| i.size().max(0)).sum())
    } else {
        measure(&paths, &order.only, cancel).ok()?
    };
    let is_new_path = moves && order.sources.first().is_some_and(|s| same_disk(&s.from, &s.to));
    let free = order.target.ancestors().find(|p| p.exists()).and_then(space).map(|s| s.free);
    Some((files, bytes, if is_new_path { 0 } else { bytes }, free))
}

impl App {
    pub fn copy_to(self: &Rc<Self>) {
        let (own, other) = (self.panel(self.active()).path(), self.panel(1 - self.active()).path());
        let folder = self.list().folder();
        let chosen: Vec<u32> = self.list().selected().into_iter().filter(|n| !folder.items[*n as usize].is_parent).collect();
        let Some(first) = chosen.first().map(|n| &folder.items[*n as usize]) else { return self.toast(t("Select files or folders first.")) };
        let home = gtk::glib::home_dir();
        // Inside of an archive no path can begin
        let here = [&own, &other].into_iter().find(|p| p.is_absolute()).unwrap_or(&home).clone();
        let start = if other.is_absolute() { &other } else { &here };
        let servers: Vec<_> = [&own, &other].into_iter().filter_map(|p| server_of(p)).map(|root| (readable(&root), root)).collect();

        let (window, content) = dialogs::frame(&self.window, t("Copy To…").trim_end_matches('…'), 620.min(self.screen().width() - 60));
        window.set_modal(true);
        let entry = |text: &str| gtk::Entry::builder().text(text).activates_default(true).hexpand(true).build();
        let target = entry(&readable(start));
        let (at, roots) = (here.clone(), servers.clone());
        complete::attach(&target, true, move |text| resolve(text, &at, &roots));
        content.append(&field(t("Where to"), &target));
        let about_target = dialogs::text("");
        about_target.add_css_class("small");
        content.append(&about_target);

        let line = gtk::Box::builder().spacing(12).homogeneous(true).build();
        let one = folder.name(first);
        let name = entry(if chosen.len() == 1 { &one } else { "" });
        if chosen.len() > 1 {
            name.set_placeholder_text(Some(t("for example: Summer [C]")));
        }
        line.append(&field(t(if chosen.len() == 1 { "New name" } else { "New name (optional)" }), &name));
        let (pattern, only) = pattern_field(self, "", t("Only files"));
        only.set_placeholder_text(Some("*.jpg; *.png    >10MB"));
        only.set_activates_default(true);
        let column = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(4).build();
        column.append(&label(t("Only files"), "small"));
        column.append(&pattern);
        line.append(&column);
        content.append(&line);

        content.append(&label(t("When a file already exists"), "small"));
        let (ways, buttons) = segments(t("When a file already exists"), &POLICIES.map(|p| t(p.0)), 0);
        content.append(&ways);

        let result = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).css_classes(["sumup"]).accessible_role(gtk::AccessibleRole::Status).build();
        let (name_line, sum) = (label("", "name"), label("", "small"));
        name_line.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        result.append(&name_line);
        result.append(&sum);
        content.append(&result);

        let (answer, _) = dialogs::Answer::<()>::new(&window);
        let made = dialogs::buttons(&content, &answer, &[(t("Cancel"), "button", None)]);
        let accept = gtk::Button::builder().label(t("Copy")).css_classes(["primary"]).build();
        let moves = gtk::CheckButton::builder().label(t("Move instead of copying")).hexpand(true).halign(gtk::Align::Start).build();
        let refusal = place::of(&own).and_then(|p| p.refuses(Wish::Move).or_else(|| p.refuses(Wish::RealPath)));
        moves.set_sensitive(refusal.is_none());
        moves.set_tooltip_text(refusal);
        if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
            line.set_halign(gtk::Align::Fill);
            line.prepend(&moves);
            line.append(&accept);
        }
        window.set_default_widget(Some(&accept));

        let own =
            Rc::new(CopyTo { folder: folder.clone(), chosen, here, servers, target, name, only, moves, about_target, first: name_line, sum, accept, counting: Default::default() });
        for field in [&own.target, &own.name, &own.only] {
            let own = Rc::downgrade(&own);
            field.connect_changed(move |_| {
                if let Some(own) = own.upgrade() {
                    own.check();
                }
            });
        }
        let (weak, frame) = (Rc::downgrade(&own), window.downgrade());
        own.moves.connect_toggled(move |moves| {
            if let (Some(own), Some(window)) = (weak.upgrade(), frame.upgrade()) {
                let is_on = moves.is_active();
                window.set_title(Some(t(if is_on { "Move To…" } else { "Copy To…" }).trim_end_matches('…')));
                own.accept.set_label(t(if is_on { "Move" } else { "Copy" }));
                own.check();
            }
        });
        let (weak, app) = (Rc::downgrade(&own), self.clone());
        own.accept.connect_clicked(move |_| {
            let Some(own) = weak.upgrade() else { return };
            let Some(order) = own.order() else { return own.accept.set_sensitive(false) };
            let policy = buttons.iter().position(|b| b.is_active()).and_then(|n| POLICIES[n].1);
            let pattern = own.only.text();
            let (app, moves) = (app.clone(), own.moves.is_active());
            answer.close();
            spawn(async move { remember_pattern(&pattern).await });
            app.start(order, moves, policy);
        });
        own.check();
        window.present();
        own.target.grab_focus();
        if own.chosen.len() == 1 {
            let whole = own.name.text();
            let end = if first.is_folder { whole.chars().count() } else { split_name(&whole).0.chars().count() };
            // What has the focus is the text inside of the field. It selects all by itself, and this comes a moment later
            if let Some(text) = own.name.delegate().and_downcast::<gtk::Text>() {
                text.connect_has_focus_notify(move |text| {
                    if text.has_focus() {
                        let text = text.clone();
                        gtk::glib::idle_add_local_once(move || text.select_region(0, end as i32));
                    }
                });
            }
        }
        // The window keeps what belongs to it until it closes
        window.connect_close_request(move |_| {
            own.counting.borrow().cancel();
            gtk::glib::Propagation::Proceed
        });
    }

    fn start(self: &Rc<Self>, order: Order, moves: bool, policy: Option<Choice>) {
        let Order { target, only, sources } = order;
        let Some(first) = sources.first().map(|s| s.from.clone()) else { return };
        let Some(place) = place::of(&first) else {
            return self.run_sources(sources, moves, move |sources, ask| {
                let ask = policy.map_or(ask, |policy| Box::new(move |_| Answer::All(policy)));
                Job::new(sources, &target, moves, Some(ask)).only(only)
            });
        };
        let app = self.clone();
        spawn(async move {
            if let Some(archive) = archives::place::of(&first)
                && !app.is_wanted(&archive, sources.iter().map(|s| s.from.clone()).collect()).await
            {
                return;
            }
            app.run_job(false, move |ask| {
                let ask = policy.map_or(ask, |policy| Box::new(move |_| Answer::All(policy)));
                Job::from_place(place, sources, &target, Some(ask)).only(only)
            });
        });
    }
}
