//! All photos and videos of a phone in a table, to choose them one by one.

use super::group_title;
use crate::ui::label;
use crate::ui::style::background;
use crate::ui::table::{self, Table};
use gtk::prelude::*;
use gtk::{gdk, glib};
use margib_core::names::{date_text, grouped, size_text};
use margib_core::phone::choice::Dates;
use margib_core::phone::plan::{Copy, Phoned, Place};
use margib_core::phone::scan::group_of;
use margib_core::text::{t, tf};
use std::cell::{Cell, RefCell};
use std::cmp::Ordering;
use std::collections::HashSet;
use std::rc::Rc;
use std::sync::Arc;

const SIZES: [u64; 4] = [0, 100 << 20, 1 << 30, 4 << 30];
const NAME: usize = 0;
const FOLDER: usize = 1;
const TAKEN: usize = 2;
const SIZE: usize = 3;

/// Files that belong together, such as a photo and its changes.
struct Line {
    items: Vec<usize>,
    name: String,
    folder: String,
    group: String,
    taken: Option<i64>,
    size: u64,
    is_film: bool,
    copy: Copy,
}

pub struct Files {
    /// What the table shows
    pub filters: gtk::Box,
    pub choices: gtk::Box,
    pub table: Table,
    pub shown_text: gtk::Label,
    search: gtk::SearchEntry,
    chips: [gtk::ToggleButton; 3],
    least: gtk::DropDown,
    folder: gtk::DropDown,
    folders: RefCell<Vec<String>>,
    lines: RefCell<Vec<Line>>,
    /// Numbers of the lines that are in the table
    shown: RefCell<Vec<usize>>,
    picked: RefCell<HashSet<usize>>,
    dates: Cell<Dates>,
    sort: Cell<(usize, bool)>,
    is_filling: Cell<bool>,
    changed: RefCell<Option<Box<dyn Fn()>>>,
}

impl Files {
    pub fn new() -> Rc<Self> {
        let chip = |title| gtk::ToggleButton::builder().label(t(title)).css_classes(["chip"]).valign(gtk::Align::Center).build();
        let sizes: Vec<&str> = vec![t("Any size"), "> 100 MB", "> 1 GB", "> 4 GB"];
        let columns =
            [table::column(t("Name"), 0), table::column(t("Folder"), 120), table::column(t("Taken"), 130), table::number(t("Size"), 84), table::column(t("Copy|noun"), 118)];
        let this = Rc::new(Files {
            filters: gtk::Box::builder().spacing(6).build(),
            choices: gtk::Box::builder().spacing(6).build(),
            table: Table::new(t("Photos and videos"), &columns, true),
            shown_text: label("", "note"),
            search: gtk::SearchEntry::builder().placeholder_text(t("Search in names")).hexpand(true).search_delay(150).css_classes(["field"]).build(),
            chips: ["Photos", "Videos", "Without a copy"].map(chip),
            least: gtk::DropDown::from_strings(&sizes),
            folder: gtk::DropDown::from_strings(&[]),
            folders: RefCell::default(),
            lines: RefCell::default(),
            shown: RefCell::default(),
            picked: RefCell::default(),
            dates: Cell::default(),
            sort: Cell::new((SIZE, true)),
            is_filling: Cell::default(),
            changed: RefCell::default(),
        });
        this.filters.append(&this.search);
        this.chips.iter().for_each(|c| this.filters.append(c));
        this.choices.append(&this.least);
        this.choices.append(&this.folder);
        this.least.update_property(&[gtk::accessible::Property::Label(t("Size"))]);
        this.folder.update_property(&[gtk::accessible::Property::Label(t("Folder"))]);
        this.table.root.set_min_content_height(200);
        let own = Rc::downgrade(&this);
        this.table.add_checks(
            Vec::new(),
            |_| true,
            move |checked| {
                if let Some(files) = own.upgrade() {
                    files.take(checked);
                }
            },
        );
        let own = Rc::downgrade(&this);
        this.table.on_sort(SIZE, true, move |column, falling| {
            if let Some(files) = own.upgrade() {
                files.sort.set((column, falling));
                files.fill();
            }
        });
        let refill = || {
            let own = Rc::downgrade(&this);
            move || {
                if let Some(files) = own.upgrade().filter(|f| !f.is_filling.get()) {
                    files.fill();
                }
            }
        };
        let fill = refill();
        this.search.connect_search_changed(move |_| fill());
        for chip in &this.chips {
            let fill = refill();
            chip.connect_toggled(move |_| fill());
        }
        for list in [&this.least, &this.folder] {
            let fill = refill();
            list.connect_selected_notify(move |_| fill());
        }
        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let own = Rc::downgrade(&this);
        keys.connect_key_pressed(move |_, key, _, state| {
            if !matches!(key, gdk::Key::a | gdk::Key::A) || !state.contains(gdk::ModifierType::CONTROL_MASK) {
                return glib::Propagation::Proceed;
            }
            if let Some(files) = own.upgrade() {
                files.pick_shown();
            }
            glib::Propagation::Stop
        });
        this.table.root.add_controller(keys);
        this
    }

    /// Called after each change of what is chosen or shown.
    pub fn on_change(&self, run: impl Fn() + 'static) {
        self.changed.replace(Some(Box::new(run)));
    }

    /// Reads everything anew: the phone gave more files, or the folder for the copies is another one.
    pub async fn read(self: &Rc<Self>, phone: Arc<Phoned>, place: Arc<Place>) {
        let lines = background(move || lines_of(&phone, &place)).await;
        let mut folders: Vec<(String, String)> = lines.iter().map(|l| (l.folder.clone(), l.group.clone())).collect::<HashSet<_>>().into_iter().collect();
        folders.sort();
        let kept = self.folders.borrow().get((self.folder.selected() as usize).wrapping_sub(1)).cloned();
        let at = kept.and_then(|k| folders.iter().position(|f| f.1 == k)).map_or(0, |n| n + 1);
        let titles: Vec<&str> = std::iter::once(t("All folders")).chain(folders.iter().map(|f| f.0.as_str())).collect();
        self.is_filling.set(true);
        self.folder.set_model(Some(&gtk::StringList::new(&titles)));
        self.folder.set_selected(at as u32);
        self.is_filling.set(false);
        self.folders.replace(folders.into_iter().map(|f| f.1).collect());
        self.lines.replace(lines);
        self.fill();
    }

    pub fn set_dates(&self, dates: Dates) {
        if self.dates.replace(dates) != dates {
            self.fill();
        }
    }

    pub fn picked(&self) -> HashSet<usize> {
        self.picked.borrow().clone()
    }

    pub fn pick(&self, picked: HashSet<usize>) {
        self.picked.replace(picked);
        self.fill();
    }

    /// How many of the chosen lines the filters hide.
    pub fn hidden(&self) -> usize {
        let (lines, picked) = (self.lines.borrow(), self.picked.borrow());
        let is_picked = |l: &Line| l.items.iter().any(|i| picked.contains(i));
        lines.iter().filter(|l| is_picked(l)).count() - self.shown.borrow().iter().filter(|n| is_picked(&lines[**n])).count()
    }

    pub fn focus(&self) {
        self.table.focus();
    }

    /// The boxes in the table changed.
    fn take(&self, checked: &[bool]) {
        {
            let (lines, mut picked) = (self.lines.borrow(), self.picked.borrow_mut());
            for (n, on) in self.shown.borrow().iter().zip(checked) {
                for item in &lines[*n].items {
                    if *on {
                        picked.insert(*item)
                    } else {
                        picked.remove(item)
                    };
                }
            }
        }
        self.tell();
    }

    /// Marks everything that is shown, and the second time nothing of it.
    fn pick_shown(&self) {
        {
            let (lines, mut picked) = (self.lines.borrow(), self.picked.borrow_mut());
            let shown = self.shown.borrow();
            let items = || shown.iter().flat_map(|n| &lines[*n].items);
            let on = items().any(|i| !picked.contains(i));
            for item in items() {
                if on {
                    picked.insert(*item)
                } else {
                    picked.remove(item)
                };
            }
        }
        self.fill();
    }

    fn tell(&self) {
        if let Some(changed) = &*self.changed.borrow() {
            changed();
        }
    }

    fn fill(&self) {
        let lines = self.lines.borrow();
        let text = self.search.text().trim().to_lowercase();
        let [photos, films, uncopied] = [0, 1, 2].map(|n| self.chips[n].is_active());
        let least = SIZES[(self.least.selected() as usize).min(SIZES.len() - 1)];
        let folders = self.folders.borrow();
        let folder = folders.get((self.folder.selected() as usize).wrapping_sub(1));
        let dates = self.dates.get();
        let fits = |l: &Line| {
            (photos == films || l.is_film == films)
                && l.size >= least
                && (!uncopied || l.copy == Copy::None)
                && folder.is_none_or(|f| *f == l.group)
                && (dates == Dates::default() || l.taken.is_some_and(|d| (dates.from..dates.to).contains(&d)))
                && (text.is_empty() || l.name.to_lowercase().contains(&text))
        };
        let mut shown: Vec<usize> = (0..lines.len()).filter(|n| fits(&lines[*n])).collect();
        let (column, falling) = self.sort.get();
        let by_name = |a: &Line, b: &Line| a.name.cmp(&b.name);
        shown.sort_by(|a, b| {
            let (a, b) = (&lines[*a], &lines[*b]);
            let order = match column {
                NAME => Ordering::Equal,
                FOLDER => a.folder.cmp(&b.folder),
                TAKEN => a.taken.cmp(&b.taken),
                SIZE => a.size.cmp(&b.size),
                _ => a.copy.cmp(&b.copy),
            };
            let order = order.then_with(|| by_name(a, b));
            if falling { order.reverse() } else { order }
        });
        let picked = self.picked.borrow();
        self.table.set_checked(shown.iter().map(|n| lines[*n].items.iter().any(|i| picked.contains(i))).collect());
        self.table.set(shown.iter().map(|n| {
            let l = &lines[*n];
            let copy = match l.copy {
                Copy::None => "",
                Copy::Elsewhere => t("on another disk"),
                Copy::Here => t("copied"),
            };
            vec![l.name.clone(), l.folder.clone(), l.taken.map(date_text).unwrap_or_default(), size_text(l.size as i64), copy.to_string()]
        }));
        let counts = [&grouped(shown.len() as i64), &grouped(lines.len() as i64)];
        self.shown_text.set_text(&tf("Shown: {0} of {1}. Ctrl+A marks all that are shown, a second time clears them.", &[counts[0], counts[1]]));
        drop((lines, picked, folders));
        self.shown.replace(shown);
        self.tell();
    }
}

fn lines_of(phone: &Phoned, place: &Place) -> Vec<Line> {
    let line = |unit: &margib_core::phone::choice::Unit| {
        let first = &phone.items[unit.items[0]];
        let ending = |n: &usize| phone.items[*n].name().rsplit_once('.').map_or(String::new(), |e| e.1.to_uppercase());
        let more: Vec<String> = unit.items[1..].iter().map(ending).collect();
        let group = group_of(&first.path).to_string();
        Line {
            name: if more.is_empty() { first.name().to_string() } else { format!("{}  + {}", first.name(), more.join(", ")) },
            folder: group_title(&group),
            group,
            taken: unit.date,
            size: unit.size,
            is_film: !unit.has_photo,
            // As much as is known about the least known of them
            copy: unit.items.iter().map(|n| place.copy_of(&phone.items[*n], phone.converts)).min().unwrap_or(Copy::None),
            items: unit.items.clone(),
        }
    };
    phone.units.units.iter().map(line).collect()
}
