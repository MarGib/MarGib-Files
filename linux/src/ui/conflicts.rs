//! The question about files that would land on others: one answer for all of them, or one for each.

use super::menu::{self, Choice as MenuChoice, Entry};
use super::style::{background, spawn};
use super::table::{Table, column};
use super::{App, dialogs, keys, label};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::album::Album;
use margib_core::archives::common_folder;
use margib_core::conflicts::{Answer, Conflict, Decision};
use margib_core::folder::{Folder, kind_of};
use margib_core::names::{date_text, display_name, path_key, size_text};
use margib_core::text::{t, tf};
use margib_core::theme::Kind;
use margib_core::transfer::Choice;
use margib_core::trash;
use std::cell::RefCell;
use std::cmp::Ordering;
use std::path::{Path, PathBuf};
use std::rc::Rc;

/// More rows would help nobody
const SHOWN: usize = 10_000;
const WAYS: [Decision; 3] = [Decision::Replace, Decision::KeepBoth, Decision::Skip];

fn word(decision: Decision) -> &'static str {
    t(match decision {
        Decision::Replace => "Replace",
        Decision::KeepBoth => "Keep both",
        Decision::Skip => "Skip",
    })
}

/// A row of the table, and the colors of its dates.
fn row(c: &Conflict, folder: &Path, n: usize) -> (Vec<String>, &'static str) {
    // Files of folders inside keep the way to them
    let mut name = c.to.strip_prefix(folder).unwrap_or(&c.to).to_string_lossy().into_owned();
    if c.is_mixed() {
        name = format!("{name} · {}", t("a file and a folder with the same name"));
    }
    let age = c.age();
    let cell = |time, size, is_folder: bool, newer| {
        let size = if is_folder { t("Folder").to_string() } else { size_text(size) };
        // The dates decide nothing between a file and a folder
        let mark = if c.is_mixed() {
            return format!("{}  {size}", date_text(time));
        } else if age == Ordering::Equal {
            "same date"
        } else if age == newer {
            "Newer"
        } else {
            return format!("{}  {size}", date_text(time));
        };
        format!("{}  {size} · {}", date_text(time), t(mark).to_lowercase())
    };
    let texts = vec![name, cell(c.from_time, c.from_size, c.from_folder, Ordering::Greater), cell(c.to_time, c.to_size, c.to_folder, Ordering::Less)];
    let kind = match (if c.is_mixed() { Ordering::Equal } else { age }, n % 2) {
        (Ordering::Greater, 0) => "arrives even",
        (Ordering::Greater, _) => "arrives odd",
        (Ordering::Less, 0) => "stays even",
        (Ordering::Less, _) => "stays odd",
        _ => "",
    };
    (texts, kind)
}

impl App {
    /// Shows all files that would be replaced. `each` allows an answer for every one of them.
    pub async fn ask_conflicts(self: &Rc<Self>, parent: &impl IsA<gtk::Window>, list: Vec<Conflict>, each: bool) -> Answer {
        let mut order: Vec<usize> = (0..list.len()).collect();
        order.sort_by_cached_key(|n| path_key(&list[*n].to));
        let (window, content) = dialogs::frame(parent, &tf("Files that already exist: {0}", &[&list.len()]), 860.min(self.screen().width() - 60));
        window.set_modal(true);
        window.set_resizable(true);
        let folder = common_folder(&list.iter().map(|c| c.to.clone()).collect::<Vec<_>>());
        content.append(&dialogs::text(&tf("“{0}” already contains:", &[&display_name(&folder)])));

        let rows: Rc<Vec<Conflict>> = Rc::new(order.iter().take(SHOWN).map(|n| list[*n].clone()).collect());
        let table = Table::new(&window.title().unwrap_or_default(), &[column(t("Name"), 0), column(t("Arriving"), 250), column(t("Already there"), 250)], true);
        let own = rows.clone();
        table.add_icons(move |n| own.get(n).map(|c| if c.to_folder { Kind::Dir } else { kind_of(&c.to) }));
        let decisions: Rc<RefCell<Vec<Decision>>> = Rc::new(RefCell::new(rows.iter().map(Conflict::suggestion).collect()));
        // All selected rows change together
        let decide = {
            let (table, rows, decisions) = (table.clone(), rows.clone(), decisions.clone());
            move |row: usize, new: Decision| {
                let selected = table.selected();
                let chosen = if selected.contains(&row) { selected } else { vec![row] };
                chosen.into_iter().for_each(|n| decisions.borrow_mut()[n] = rows[n].allowed(new));
            }
        };
        let (own, app, all, choose) = (decisions.clone(), self.clone(), rows.clone(), decide.clone());
        let choices = table.add_choices(
            t("What to do"),
            168,
            move |row| own.borrow().get(row).map_or("", |d| word(*d)),
            move |row, button, choices| {
                let entry = |way: &Decision| {
                    let (way, choose, choices) = (*way, choose.clone(), choices.clone());
                    let run = move || {
                        choose(row, way);
                        choices.update();
                    };
                    Entry::Choice(MenuChoice::new(word(way), || false, run))
                };
                menu::popup(&app, button, None, WAYS.iter().filter(|w| all[row].allowed(**w) == **w).map(entry).collect());
            },
        );
        choices.show(false);
        let (shown, kinds): (Vec<_>, Vec<_>) = rows.iter().enumerate().map(|(n, c)| row(c, &folder, n)).unzip();
        table.set_kinds(kinds);
        table.set(shown);
        // As high as its rows, but not higher than the screen
        table.root.set_vexpand(true);
        table.root.set_propagate_natural_height(true);
        table.root.set_min_content_height((34 + 27 * rows.len() as i32).clamp(96, 300));
        content.append(&table.root);
        if list.len() > SHOWN {
            content.append(&label(&tf("+ {0} more", &[&(list.len() - SHOWN)]), "small"));
        }

        let older = gtk::CheckButton::builder().label(t("Replace only files that are older")).build();
        content.append(&older);
        let kept = trash::is_available(&list[0].to);
        let is_far = !list[0].from.is_absolute();
        let note = dialogs::text(t(if !list[0].to.is_absolute() {
            "Ctrl+Z brings replaced files back as long as the archive is open."
        } else if kept && is_far {
            "Replaced files go to the Trash."
        } else if kept {
            "Replaced files go to the Trash, and Ctrl+Z brings them back."
        } else {
            "This disk has no Trash. Replaced files cannot be brought back."
        }));
        note.add_css_class("small");
        content.append(&note);

        let (answer, receiver) = dialogs::Answer::<Option<Choice>>::new(&window);
        let made = dialogs::buttons(
            &content,
            &answer,
            &[
                (t("Cancel"), "button", None),
                (t("Skip these"), "button", Some(Some(Choice::Skip))),
                (t("Replace"), "button", Some(Some(Choice::Replace))),
                (t("Keep both"), "primary", Some(Some(Choice::KeepBoth))),
                (t("Continue"), "primary", Some(None)),
            ],
        );
        let (keep, go_on) = (made[3].clone(), made[4].clone());
        go_on.set_visible(false);
        window.set_default_widget(Some(&keep));
        let one_by_one = gtk::Button::builder().label(t("Decide one by one")).css_classes(["button"]).visible(each).build();
        if list.len() > SHOWN {
            one_by_one.set_sensitive(false);
            one_by_one.set_tooltip_text(Some(&tf("The first {0} are shown.", &[&SHOWN])));
        }
        if let Some(line) = made[0].parent().and_downcast::<gtk::Box>() {
            line.set_halign(gtk::Align::Fill);
            one_by_one.set_halign(gtk::Align::Start);
            one_by_one.set_hexpand(true);
            line.prepend(&one_by_one);
        }
        let (own, others, view) = (window.downgrade(), made[1..4].to_vec(), table.clone());
        let (turn, only_older) = (choices.clone(), older.clone());
        one_by_one.connect_clicked(move |button| {
            turn.show(true);
            // It keeps its place, so that the other buttons stay on the right
            button.set_opacity(0.0);
            button.set_sensitive(false);
            only_older.set_visible(false);
            others.iter().for_each(|b| b.set_visible(false));
            go_on.set_visible(true);
            if let Some(window) = own.upgrade() {
                window.set_default_widget(Some(&go_on));
            }
            view.show_row(0);
            view.focus();
        });

        let (own, all, now, view) = (window.downgrade(), rows.clone(), decisions.clone(), table.clone());
        let app = Rc::downgrade(self);
        table.root.add_controller(keys::first(move |key, _, state| {
            let (Some(window), Some(row)) = (own.upgrade(), view.selected().first().copied()) else { return glib::Propagation::Proceed };
            match key {
                gdk::Key::Return | gdk::Key::KP_Enter if !GtkWindowExt::focus(&window).is_some_and(|w| w.is::<gtk::Button>()) => window.emit_activate_default(),
                gdk::Key::F3 => {
                    if let Some(app) = app.upgrade() {
                        // The other window has to get the keys and the mouse, and when it closes this one goes on
                        if window.is_modal() {
                            window.set_modal(false);
                            let own = window.downgrade();
                            app.window.connect_is_active_notify(move |main| {
                                if let Some(window) = own.upgrade().filter(|w| main.is_active() && w.is_visible()) {
                                    window.present();
                                }
                            });
                        }
                        app.show_both(&all[row]);
                    }
                }
                gdk::Key::space if choices.is_shown() && state.is_empty() => {
                    let way = now.borrow()[row];
                    let mut next = WAYS.iter().cycle().skip_while(|w| **w != way).skip(1);
                    if let Some(next) = next.find(|w| all[row].allowed(**w) == **w) {
                        decide(row, *next);
                        choices.update();
                    }
                }
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        }));

        window.present();
        keep.grab_focus();
        match receiver.await {
            Ok(None) => {
                let mut each = vec![Decision::KeepBoth; list.len()];
                order.iter().zip(decisions.take()).for_each(|(n, d)| each[*n] = d);
                Answer::Each(each)
            }
            Ok(Some(Choice::Replace)) if older.is_active() => Choice::ReplaceOlder.into(),
            Ok(Some(choice)) => choice.into(),
            Err(_) => Choice::Cancel.into(),
        }
    }

    /// Both files of a conflict: two texts line by line, others one after the other in the preview.
    fn show_both(self: &Rc<Self>, conflict: &Conflict) {
        let app = self.clone();
        let (from, to) = (conflict.from.clone(), conflict.to.clone());
        if conflict.from_folder || conflict.to_folder {
            return;
        }
        spawn(async move {
            let Some(from) = app.one_local_file(&from).await else { return };
            if matches!(kind_of(&to), Kind::Text | Kind::Code) {
                return app.compare_files(from, to);
            }
            let both: [PathBuf; 2] = [from.clone(), to];
            let folder = background(move || Folder::of_files(Path::new("/"), both)).await;
            let rows: Vec<u32> = (0..folder.items.len() as u32).filter(|n| !folder.items[*n as usize].is_parent).collect();
            let album = rows.first().copied().map(|first| Album::new(folder.into(), &rows, &[], first));
            app.view_in(&from, false, album);
        });
    }
}
