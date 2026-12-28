//! The left part of the Git window: changes and history, and below them all branches and tags with the people behind them.

use super::gitrows::Rows;
use super::gitwindow::{GitWindow, Page};
use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{rgba, theme};
use super::{App, label};
use gtk::prelude::*;
use gtk::{gdk, glib, pango};
use margib_core::git::branches::{Branch, Person, Refs, Tag, color_of, initials, matches, searched};
use margib_core::names::date_text;
use margib_core::text::{t, tf};
use std::cell::{Cell, OnceCell, RefCell};
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

const DOUBLE: Duration = Duration::from_millis(600);

/// A group shows so many at first
const MOST: usize = 200;
/// So many repositories keep their folded groups
const REMEMBERED: usize = 40;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Group {
    Here,
    Server,
    Tags,
}
const GROUPS: [(Group, &str); 3] = [(Group::Here, "On This Computer"), (Group::Server, "On the Server"), (Group::Tags, "Tags|git")];

/// A branch or a tag.
#[derive(Clone, PartialEq, Debug)]
pub enum Place {
    Branch(Branch),
    Tag(Tag),
}

impl Place {
    pub fn name(&self) -> &str {
        match self {
            Place::Branch(branch) => &branch.name,
            Place::Tag(tag) => &tag.name,
        }
    }

    /// The name by which Git finds exactly this one.
    pub fn whole_name(&self) -> String {
        match self {
            Place::Branch(branch) => branch.whole_name(),
            Place::Tag(tag) => format!("refs/tags/{}", tag.name),
        }
    }
}

#[derive(Clone)]
enum Item {
    Group(Group),
    /// The place of a branch or tag among all of its group
    One(Group, usize),
    More(Group, usize),
    Nothing,
}

/// Whose branches are shown.
#[derive(Clone, PartialEq, Default)]
enum Who {
    #[default]
    All,
    Mine,
    One(Person),
}

pub struct Side {
    pub root: gtk::Box,
    app: Rc<App>,
    owner: OnceCell<Weak<GitWindow>>,
    /// Changes, history, and what was put aside
    ways: [gtk::ToggleButton; 3],
    count: gtk::Label,
    aside: gtk::Label,
    pub search: gtk::Entry,
    people: gtk::Button,
    person: gtk::Label,
    view: gtk::ListView,
    rows: Rows,
    selection: gtk::SingleSelection,
    items: RefCell<Rc<Vec<Item>>>,
    refs: RefCell<Rc<Refs>>,
    /// Names as they are searched for: branches here, on the server, and tags
    names: RefCell<[Vec<String>; 3]>,
    who: RefCell<Who>,
    /// The address of the user in this repository
    mine: RefCell<Option<String>>,
    /// Groups that are folded, and those that show all they have
    folded: RefCell<Vec<Group>>,
    whole: RefCell<Vec<Group>>,
    /// The whole name of the branch whose history is shown
    picked: RefCell<Option<String>>,
    is_filling: Cell<bool>,
    clicked: Cell<Option<Instant>>,
}

fn at(group: Group) -> usize {
    GROUPS.iter().position(|g| g.0 == group).unwrap_or(0)
}

impl Side {
    pub fn new(app: &Rc<App>) -> Rc<Self> {
        let way = |symbol: &str, title: &str, more: Option<&gtk::Label>| {
            let line = gtk::Box::builder().spacing(10).build();
            line.append(&Icon::new(symbol, 15));
            line.append(&gtk::Label::builder().label(title).xalign(0.0).hexpand(true).ellipsize(pango::EllipsizeMode::End).build());
            more.iter().for_each(|m| line.append(*m));
            gtk::ToggleButton::builder().child(&line).css_classes(["way"]).build()
        };
        let count = label("", "waycount");
        let aside = label("", "dim");
        let ways = [way("pageText", t("Changes"), Some(&count)), way("gitHistory", t("History"), None), way("gitAside", t("Put Aside|git"), Some(&aside))];
        ways[1..].iter().for_each(|w| w.set_group(Some(&ways[0])));
        ways[2].set_visible(false);
        let rows = Rows::default();
        let selection = gtk::SingleSelection::builder().model(&rows).autoselect(false).can_unselect(true).build();
        let person = label("", "");
        let line = gtk::Box::builder().spacing(8).build();
        line.append(&Icon::new("person", 14));
        person.set_hexpand(true);
        line.append(&person);
        line.append(&Icon::new("down", 13));
        let side = Rc::new(Side {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card", "gitside"]).overflow(gtk::Overflow::Hidden).build(),
            app: app.clone(),
            owner: OnceCell::new(),
            ways,
            count,
            aside,
            search: gtk::Entry::builder().placeholder_text(t("Search Branches")).css_classes(["field", "searched"]).build(),
            people: gtk::Button::builder().child(&line).css_classes(["way", "quiet"]).tooltip_text(t("By the author of the last commit in the branch")).build(),
            person,
            view: gtk::ListView::builder().model(&selection).css_classes(["refs"]).vexpand(true).build(),
            rows,
            selection,
            items: Default::default(),
            refs: Default::default(),
            names: Default::default(),
            who: Default::default(),
            mine: Default::default(),
            folded: Default::default(),
            whole: Default::default(),
            picked: Default::default(),
            is_filling: Default::default(),
            clicked: Default::default(),
        });
        side.lay_out();
        side.connect();
        side
    }

    fn lay_out(&self) {
        self.ways.iter().for_each(|w| self.root.append(w));
        self.root.append(&gtk::Separator::builder().css_classes(["rule"]).build());
        let field = gtk::Overlay::builder().child(&self.search).build();
        field.add_overlay(&super::style::lens());
        self.root.append(&field);
        self.root.append(&self.people);
        let scroll = gtk::ScrolledWindow::builder().child(&self.view).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build();
        self.root.append(&scroll);
        super::set_tip(&self.ways[0], &format!("{}   Ctrl+1", t("Changes")));
        super::set_tip(&self.ways[1], &format!("{}   Ctrl+2", t("History")));
        super::set_tip(&self.ways[2], &format!("{}   Ctrl+3", t("Put Aside|git")));
        super::set_tip(&self.search, &format!("{}   Ctrl+Shift+F", t("Search Branches")));
        self.view.update_property(&[gtk::accessible::Property::Label(t("Branches"))]);
    }

    fn connect(self: &Rc<Self>) {
        for (n, way) in self.ways.iter().enumerate() {
            let own = Rc::downgrade(self);
            way.connect_clicked(move |_| {
                if let Some(owner) = own.upgrade().and_then(|s| s.owner()) {
                    owner.go_to([Page::Changes, Page::Log, Page::Aside].into_iter().nth(n).unwrap_or(Page::Changes));
                }
            });
        }
        let factory = gtk::SignalListItemFactory::new();
        let own = Rc::downgrade(self);
        factory.connect_setup(move |_, item| {
            if let (Some(side), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) {
                side.make_row(item);
            }
        });
        let own = Rc::downgrade(self);
        factory.connect_bind(move |_, item| {
            if let (Some(side), Some(item)) = (own.upgrade(), item.downcast_ref::<gtk::ListItem>()) {
                side.fill_row(item);
            }
        });
        self.view.set_factory(Some(&factory));
        let own = Rc::downgrade(self);
        self.selection.connect_selected_notify(move |_| {
            let Some(side) = own.upgrade().filter(|s| !s.is_filling.get()) else { return };
            if let (Some(owner), Some(place)) = (side.owner(), side.place_at(side.selection.selected())) {
                side.picked.replace(Some(place.whole_name()));
                owner.show_place(&place);
            }
        });
        let own = Rc::downgrade(self);
        self.view.connect_activate(move |_, row| {
            let Some(side) = own.upgrade() else { return };
            match (side.place_at(row), side.owner()) {
                (Some(Place::Branch(branch)), Some(owner)) => owner.switch_to(&branch),
                // The first click of a double click has already done it
                (None, _) if side.clicked.get().is_none_or(|at| at.elapsed() > DOUBLE) => side.unfold(row),
                _ => {}
            }
        });
        let own = Rc::downgrade(self);
        self.search.connect_changed(move |_| {
            if let Some(side) = own.upgrade() {
                side.whole.borrow_mut().clear();
                side.fill();
            }
        });
        let own = Rc::downgrade(self);
        self.people.connect_clicked(move |button| {
            if let Some(side) = own.upgrade() {
                menu::popup(&side.app, button, Some((0.0, f64::from(button.height()))), side.people_menu());
            }
        });
        // From the field down to the list, and back out of the search
        let own = Rc::downgrade(self);
        let keys = super::keys::first(move |key, _, _| {
            let Some(side) = own.upgrade() else { return glib::Propagation::Proceed };
            match key {
                gdk::Key::Down | gdk::Key::KP_Down => side.go_to_list(),
                gdk::Key::Escape if !side.search.text().is_empty() => side.search.set_text(""),
                _ => return glib::Propagation::Proceed,
            }
            glib::Propagation::Stop
        });
        self.search.add_controller(keys);
        let own = Rc::downgrade(self);
        self.search.connect_activate(move |_| {
            if let Some(side) = own.upgrade() {
                side.go_to_list();
            }
        });
        let keys = gtk::EventControllerKey::new();
        let own = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, state| {
            let is_menu = key == gdk::Key::Menu || key == gdk::Key::F10 && state.contains(gdk::ModifierType::SHIFT_MASK);
            let Some(side) = own.upgrade().filter(|_| is_menu) else { return glib::Propagation::Proceed };
            if let (Some(owner), Some(place)) = (side.owner(), side.place_at(side.selection.selected())) {
                let row = side.view.focus_child().unwrap_or_else(|| side.view.clone().upcast());
                owner.show_place_menu(&place, &row, (24.0, f64::from(row.height())));
            }
            glib::Propagation::Stop
        });
        self.view.add_controller(keys);
    }

    pub fn belong_to(&self, owner: &Rc<GitWindow>) {
        let _ = self.owner.set(Rc::downgrade(owner));
        let own = owner.repo.place.root.to_string_lossy().into_owned();
        let saved = self.app.settings.borrow().text("gitFolded").unwrap_or_default().to_string();
        if let Some(signs) = saved.split('\t').find_map(|part| part.split_once(':').filter(|p| p.1 == own)).map(|p| p.0) {
            self.folded.replace(GROUPS.iter().zip(signs.chars()).filter(|(_, c)| *c == '1').map(|(g, _)| g.0).collect());
        }
    }

    fn owner(&self) -> Option<Rc<GitWindow>> {
        self.owner.get()?.upgrade()
    }

    pub fn show_page(&self, n: usize) {
        self.ways[n].set_active(true);
    }

    pub fn show_count(&self, count: usize) {
        self.count.set_text(&if count > 0 { count.to_string() } else { String::new() });
    }

    /// The way to them is there only as long as there are any.
    pub fn show_aside(&self, count: usize) {
        self.ways[2].set_visible(count > 0);
        self.aside.set_text(&count.to_string());
    }

    pub fn set_mine(&self, email: Option<String>) {
        self.mine.replace(email);
    }

    pub fn set_refs(&self, refs: &Rc<Refs>) {
        if !self.items.borrow().is_empty() && *self.refs.borrow() == *refs {
            return;
        }
        let of = |branches: &[Branch]| branches.iter().map(|b| searched(&b.name)).collect();
        self.names.replace([of(&refs.here), of(&refs.server), refs.tags.iter().map(|t| searched(&t.name)).collect()]);
        self.refs.replace(refs.clone());
        self.fill();
    }

    /// The branch whose history is shown now, or none for all of them.
    pub fn pick(&self, name: Option<&str>) {
        if self.picked.borrow().as_deref() != name {
            self.picked.replace(name.map(str::to_string));
            self.show_picked();
        }
    }

    fn show_picked(&self) {
        let picked = self.picked.borrow().clone();
        let row = picked.and_then(|name| (0..self.items.borrow().len() as u32).find(|row| self.place_at(*row).is_some_and(|p| p.whole_name() == name)));
        let was = self.is_filling.replace(true);
        self.selection.set_selected(row.unwrap_or(gtk::INVALID_LIST_POSITION));
        self.is_filling.set(was);
    }

    fn go_to_list(&self) {
        let first = (0..self.items.borrow().len() as u32).find(|row| self.place_at(*row).is_some());
        if let Some(row) = first {
            self.view.grab_focus();
            self.view.scroll_to(row, gtk::ListScrollFlags::FOCUS | gtk::ListScrollFlags::SELECT, None);
        }
    }

    // ── The list ──

    fn is_mine(&self, email: &str) -> bool {
        match &*self.who.borrow() {
            Who::All => true,
            Who::Mine => self.mine.borrow().as_deref().is_some_and(|m| m.eq_ignore_ascii_case(email)),
            Who::One(person) => person.email.eq_ignore_ascii_case(email),
        }
    }

    fn fill(&self) {
        let words = searched(&self.search.text());
        let refs = self.refs.borrow().clone();
        let names = self.names.borrow();
        let is_searched = !words.trim().is_empty();
        let mut items = Vec::new();
        for (group, _) in GROUPS {
            let is_shown = |n: usize| match group {
                Group::Here => self.is_mine(&refs.here[n].last.email),
                // What is also here is shown only there
                Group::Server => {
                    let branch = &refs.server[n];
                    let own = branch.remote.as_ref().map(|r| format!("{r}/{}", branch.name));
                    self.is_mine(&branch.last.email) && !refs.here.iter().any(|b| !b.is_gone && b.upstream == own)
                }
                Group::Tags => *self.who.borrow() == Who::All,
            };
            let found: Vec<usize> = names[at(group)].iter().enumerate().filter(|(n, name)| matches(name, &words) && is_shown(*n)).map(|(n, _)| n).collect();
            if found.is_empty() {
                continue;
            }
            items.push(Item::Group(group));
            // A search opens every group
            if !is_searched && self.folded.borrow().contains(&group) {
                continue;
            }
            let most = if self.whole.borrow().contains(&group) { found.len() } else { MOST };
            items.extend(found.iter().take(most).map(|n| Item::One(group, *n)));
            if found.len() > most {
                items.push(Item::More(group, found.len()));
            }
        }
        if items.is_empty() {
            items.push(Item::Nothing);
        }
        let count = items.len();
        self.items.replace(Rc::new(items));
        self.is_filling.set(true);
        self.rows.replace(count);
        self.is_filling.set(false);
        self.show_picked();
    }

    fn place_at(&self, row: u32) -> Option<Place> {
        let Some(Item::One(group, n)) = self.items.borrow().get(row as usize).cloned() else { return None };
        let refs = self.refs.borrow();
        match group {
            Group::Here => refs.here.get(n).cloned().map(Place::Branch),
            Group::Server => refs.server.get(n).cloned().map(Place::Branch),
            Group::Tags => refs.tags.get(n).cloned().map(Place::Tag),
        }
    }

    /// Opens or closes a group, or shows all that it has.
    fn unfold(&self, row: u32) {
        match self.items.borrow().get(row as usize).cloned() {
            Some(Item::Group(group)) => {
                let mut folded = self.folded.borrow_mut();
                match folded.iter().position(|g| *g == group) {
                    Some(n) => drop(folded.remove(n)),
                    None => folded.push(group),
                }
            }
            Some(Item::More(group, _)) => self.whole.borrow_mut().push(group),
            _ => return,
        }
        self.remember_folded();
        self.fill();
    }

    fn remember_folded(&self) {
        let Some(owner) = self.owner() else { return };
        let own = owner.repo.place.root.to_string_lossy().into_owned();
        let signs: String = GROUPS.iter().map(|g| if self.folded.borrow().contains(&g.0) { '1' } else { '0' }).collect();
        let mut settings = self.app.settings.borrow_mut();
        let saved = settings.text("gitFolded").unwrap_or_default().to_string();
        let others = saved.split('\t').filter(|part| part.split_once(':').is_some_and(|p| p.1 != own));
        let all: Vec<String> = std::iter::once(format!("{signs}:{own}")).chain(others.map(str::to_string)).take(REMEMBERED).collect();
        settings.set("gitFolded", all.join("\t"));
        drop(settings);
        self.app.save_soon();
    }

    fn make_row(self: &Rc<Self>, item: &gtk::ListItem) {
        let line = gtk::Box::builder().spacing(8).build();
        line.append(&Icon::new("", 14));
        line.append(&gtk::Label::builder().xalign(0.0).hexpand(true).ellipsize(pango::EllipsizeMode::Middle).build());
        line.append(&gtk::Label::builder().css_classes(["trail"]).build());
        let click = gtk::GestureClick::builder().button(0).build();
        let (own, item_of) = (Rc::downgrade(self), item.downgrade());
        click.connect_released(move |click, times, x, y| {
            let (Some(side), Some(item)) = (own.upgrade(), item_of.upgrade()) else { return };
            let place = side.place_at(item.position());
            match (click.current_button(), place) {
                (gdk::BUTTON_PRIMARY, None) if times == 1 => {
                    side.clicked.set(Some(Instant::now()));
                    side.unfold(item.position());
                }
                (gdk::BUTTON_SECONDARY, Some(place)) => {
                    if let (Some(owner), Some(line)) = (side.owner(), click.widget()) {
                        owner.show_place_menu(&place, &line, (x, y));
                    }
                }
                _ => {}
            }
        });
        line.add_controller(click);
        item.set_child(Some(&line));
    }

    fn fill_row(&self, item: &gtk::ListItem) {
        let Some(line) = item.child() else { return };
        let (Some(icon), Some(trail)) = (line.first_child().and_downcast::<Icon>(), line.last_child().and_downcast::<gtk::Label>()) else { return };
        let Some(name) = icon.next_sibling().and_downcast::<gtk::Label>() else { return };
        let theme = theme();
        let c = &theme.color;
        name.set_attributes(None);
        trail.set_attributes(None);
        trail.set_text("");
        line.set_tooltip_text(None);
        let Some(what) = self.items.borrow().get(item.position() as usize).cloned() else { return };
        item.set_selectable(matches!(what, Item::One(..)));
        line.set_css_classes(match what {
            Item::Group(_) => &["group"],
            Item::More(..) | Item::Nothing => &["more"],
            Item::One(..) => &[],
        });
        let say = |words: &str| item.set_accessible_label(words);
        match what {
            Item::Group(group) => {
                let is_folded = self.folded.borrow().contains(&group) && self.search.text().trim().is_empty();
                icon.set_visible(true);
                icon.set_symbol(if is_folded { "forward" } else { "down" });
                icon.set_color(Some(rgba(c.dim)));
                name.set_text(t(GROUPS[at(group)].1));
                say(t(GROUPS[at(group)].1));
            }
            Item::More(_, count) => {
                icon.set_visible(false);
                name.set_text(&tf("Show All ({0})", &[&count]));
                say(&name.text());
            }
            Item::Nothing => {
                icon.set_visible(false);
                name.set_text(t(if self.search.text().is_empty() { "No branches yet" } else { "Nothing found" }));
                say(&name.text());
            }
            Item::One(..) => {
                let Some(place) = self.place_at(item.position()) else { return };
                icon.set_visible(true);
                name.set_text(place.name());
                let (symbol, color, last) = match &place {
                    Place::Branch(b) if b.is_current => ("check", c.accent, &b.last),
                    Place::Branch(b) if b.remote.is_some() => ("cloud", c.dim, &b.last),
                    Place::Branch(b) => ("gitWindow", c.good, &b.last),
                    Place::Tag(tag) => ("tags", c.warn, &tag.last),
                };
                icon.set_symbol(symbol);
                icon.set_color(Some(rgba(color)));
                let mut tip = vec![place.name().to_string()];
                let attributes = found_in(place.name(), &searched(&self.search.text()));
                if let Place::Branch(branch) = &place {
                    if branch.is_current {
                        attributes.insert(pango::AttrInt::new_weight(pango::Weight::Bold));
                        tip.push(t("Current Branch").into());
                    }
                    let (ahead, behind) = branch.distance;
                    let arrows = [('↑', ahead), ('↓', behind)].into_iter().filter(|a| a.1 > 0).map(|(a, n)| format!("{a}{n}")).collect::<Vec<_>>().join(" ");
                    let color = if arrows.is_empty() { theme.lane(color_of(&last.email)) } else { c.accent };
                    trail.set_text(&if arrows.is_empty() { initials(&last.author) } else { arrows });
                    let look = pango::AttrList::new();
                    let part = |v: u8| u16::from(v) * 257;
                    look.insert(pango::AttrColor::new_foreground(part(color.r), part(color.g), part(color.b)));
                    trail.set_attributes(Some(&look));
                    tip.extend((ahead > 0).then(|| tf("Commits to send: {0}", &[&ahead])));
                    tip.extend((behind > 0).then(|| tf("Commits to pull: {0}", &[&behind])));
                    match (&branch.remote, &branch.upstream) {
                        (Some(remote), _) => tip.push(tf("only on the server ({0})", &[remote])),
                        (None, Some(upstream)) if branch.is_gone => tip.push(tf("{0}, removed there", &[upstream])),
                        (None, Some(upstream)) => tip.push(upstream.clone()),
                        (None, None) => tip.push(t("only on this computer").into()),
                    }
                    tip.push(format!("{} <{}>", last.author, last.email));
                }
                tip.push(format!("{} • {}", last.subject, date_text(last.time)));
                name.set_attributes(Some(&attributes));
                line.set_tooltip_text(Some(&tip.join("\n")));
                say(&tip.join(", "));
            }
        }
    }

    // ── People ──

    fn people_menu(self: &Rc<Self>) -> Vec<Entry> {
        let entry = |title: String, who: Who, can: bool| {
            let (one, two, whose) = (self.clone(), self.clone(), who.clone());
            Entry::Choice(Choice { can, ..Choice::new(title, move || *one.who.borrow() == whose, move || two.choose(who.clone())) })
        };
        let mut list = vec![entry(t("Everyone").into(), Who::All, true), entry(t("Mine").into(), Who::Mine, self.mine.borrow().is_some()), Entry::Line];
        let people = self.refs.borrow().people();
        // Two people can have the same name
        let is_double = |p: &Person| people.iter().any(|o| o.name == p.name && o.email != p.email);
        for person in people.iter().take(MOST) {
            let name = if is_double(person) { format!("{} <{}>", person.name, person.email) } else { person.name.clone() };
            list.push(entry(format!("{name} ({})", person.branches), Who::One(person.clone()), true));
        }
        if let Some(email) = self.address() {
            list.push(Entry::Line);
            let own = self.clone();
            let show = move || {
                if let Some(owner) = own.owner() {
                    owner.show_author(&email);
                }
            };
            list.push(Entry::Choice(Choice { symbol: "gitHistory", ..Choice::new(t("Show Also in History"), || false, show) }));
        }
        list
    }

    /// The address of the person whose branches are shown.
    fn address(&self) -> Option<String> {
        match &*self.who.borrow() {
            Who::All => None,
            Who::Mine => self.mine.borrow().clone(),
            Who::One(person) => Some(person.email.clone()),
        }
    }

    fn choose(&self, who: Who) {
        self.who.replace(who);
        self.show_person();
        self.fill();
    }

    pub fn show_person(&self) {
        self.person.set_text(&match &*self.who.borrow() {
            Who::All => t("Everyone").to_string(),
            Who::Mine => t("Mine").into(),
            Who::One(person) => person.name.clone(),
        });
    }
}

/// Marks the words that were searched for.
fn found_in(name: &str, words: &str) -> pango::AttrList {
    let list = pango::AttrList::new();
    let theme = theme();
    let (back, front) = (theme.color.found(), theme.color.text);
    let part = |v: u8| u16::from(v) * 257;
    // Each letter by itself, because without its marks it can have another length
    let letters: Vec<(usize, String)> = name.char_indices().map(|(at, c)| (at, searched(&c.to_string()))).collect();
    let plain: String = letters.iter().map(|l| l.1.as_str()).collect();
    for word in words.split_whitespace() {
        let Some(start) = plain.find(word) else { continue };
        let mut passed = 0;
        for (n, (from, letter)) in letters.iter().enumerate() {
            let is_in = passed + letter.len() > start && passed < start + word.len();
            passed += letter.len();
            if !is_in {
                continue;
            }
            let to = letters.get(n + 1).map_or(name.len(), |l| l.0);
            for mut attribute in
                [pango::AttrColor::new_background(part(back.r), part(back.g), part(back.b)), pango::AttrColor::new_foreground(part(front.r), part(front.g), part(front.b))]
            {
                attribute.set_start_index(*from as u32);
                attribute.set_end_index(to as u32);
                list.insert(attribute);
            }
        }
    }
    list
}
