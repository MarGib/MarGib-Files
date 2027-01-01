//! What opens above the pages: the contents with the bookmarks, the search, and the look of the page.

use super::super::menu;
use super::super::set_name;
use super::super::style::task;
use super::sheets::Goal;
use super::spread::Turning;
use super::{FONTS, PAPERS, Reader};
use gtk::prelude::*;
use gtk::{gio, glib};
use margib_core::book::text::{Hit, words};
use margib_core::text::{t, tf};
use std::rc::Rc;
use std::time::Duration;

/// A row of a list of places.
struct Line {
    /// With marks of the look
    title: String,
    page: usize,
    level: u8,
    goal: Option<Goal>,
}

/// The list makes only the rows that are on the screen: some books have thousands of chapters.
fn list(name: &str, chosen: impl Fn(Goal) + 'static) -> (gtk::ScrolledWindow, gtk::ListView, gio::ListStore) {
    let rows = gio::ListStore::new::<glib::BoxedAnyObject>();
    let factory = gtk::SignalListItemFactory::new();
    factory.connect_setup(|_, item| {
        let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
        let line = gtk::Box::builder().spacing(12).build();
        line.append(
            &gtk::Label::builder().xalign(0.0).hexpand(true).wrap(true).wrap_mode(gtk::pango::WrapMode::WordChar).lines(3).ellipsize(gtk::pango::EllipsizeMode::End).build(),
        );
        line.append(&gtk::Label::builder().css_classes(["status", "count"]).valign(gtk::Align::Start).build());
        item.set_child(Some(&line));
    });
    factory.connect_bind(|_, item| {
        let Some(item) = item.downcast_ref::<gtk::ListItem>() else { return };
        let (Some(row), Some(line)) = (item.item().and_downcast::<glib::BoxedAnyObject>(), item.child()) else { return };
        let (Some(title), Some(page)) = (line.first_child().and_downcast::<gtk::Label>(), line.last_child().and_downcast::<gtk::Label>()) else { return };
        let row = row.borrow::<Line>();
        title.set_markup(&row.title);
        title.set_margin_start(i32::from(row.level.saturating_sub(1).min(5)) * 16);
        page.set_text(&if row.goal.is_some() { (row.page + 1).to_string() } else { String::new() });
        item.set_activatable(row.goal.is_some());
        item.set_selectable(row.goal.is_some());
        if row.goal.is_none() { title.add_css_class("listhead") } else { title.remove_css_class("listhead") }
    });
    let selection = gtk::SingleSelection::builder().model(&rows).autoselect(false).can_unselect(true).build();
    let view = gtk::ListView::builder().model(&selection).factory(&factory).single_click_activate(true).css_classes(["places"]).build();
    set_name(&view, name);
    let all = rows.clone();
    view.connect_activate(move |_, n| {
        let goal = all.item(n).and_downcast::<glib::BoxedAnyObject>().and_then(|row| row.borrow::<Line>().goal);
        goal.into_iter().for_each(&chosen);
    });
    let scroll = gtk::ScrolledWindow::builder().child(&view).hscrollbar_policy(gtk::PolicyType::Never).propagate_natural_height(true).max_content_height(520).build();
    // Long titles take two rows, which the list knows only once it has its width. A popover that changes its size while it
    // is being laid out closes at once, so the height follows right after that, still before the first picture.
    let weak = scroll.downgrade();
    scroll.vadjustment().connect_upper_notify(move |_| {
        let weak = weak.clone();
        glib::MainContext::default().spawn_local_with_priority(glib::Priority::HIGH, async move {
            if let Some(scroll) = weak.upgrade() {
                scroll.set_min_content_height((scroll.vadjustment().upper() as i32).min(scroll.max_content_height()));
            }
        });
    });
    (scroll, view, rows)
}

fn section(title: &str) -> gtk::Label {
    gtk::Label::builder().label(title).xalign(0.0).css_classes(["note", "section"]).build()
}

impl Reader {
    /// Opens something at a button of the bar. The keyboard goes back to the pages when it closes.
    fn open_panel(self: &Rc<Self>, at: &gtk::Button, content: &impl IsA<gtk::Widget>, width: i32) -> gtk::Popover {
        let popover = menu::new_popover(gtk::PositionType::Bottom);
        popover.add_css_class("reading");
        content.set_size_request(width, -1);
        popover.set_child(Some(content));
        popover.set_parent(at);
        at.add_css_class("open");
        let (own, button) = (Rc::downgrade(self), at.clone());
        popover.connect_closed(move |popover| {
            button.remove_css_class("open");
            let (own, popover) = (own.clone(), popover.clone());
            glib::idle_add_local_once(move || {
                popover.unparent();
                if let Some(own) = own.upgrade() {
                    own.focus();
                }
            });
        });
        menu::open(&popover);
        popover
    }

    pub(super) fn show_contents(self: &Rc<Self>) {
        let plan = self.plan();
        let own = Rc::downgrade(self);
        let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).build();
        let (scroll, view, rows) = list(t("Contents"), move |goal| {
            if let Some(own) = own.upgrade() {
                own.jump(goal);
            }
        });
        let now = plan.chapter(self.page());
        let mut lines: Vec<Line> = plan
            .chapters
            .iter()
            .enumerate()
            .map(|(n, c)| {
                let title = glib::markup_escape_text(&c.title);
                Line { title: if now == Some(n) { format!("<b>{title}</b>") } else { title.into() }, page: plan.page_of(c.place), level: c.level, goal: Some(Goal::Place(c.place)) }
            })
            .collect();
        let marks = self.marks();
        if !marks.is_empty() {
            lines.push(Line { title: glib::markup_escape_text(t("Bookmarks")).into(), page: 0, level: 1, goal: None });
        }
        for place in marks {
            let page = plan.page_of(place);
            let chapter = plan.chapter(page).map(|n| plan.chapters[n].title.as_str()).filter(|c| !c.is_empty());
            let title = chapter.map_or_else(|| tf("Page {0}", &[&(page + 1)]), str::to_string);
            lines.push(Line { title: glib::markup_escape_text(&title).into(), page, level: 1, goal: Some(Goal::Place(place)) });
        }
        if lines.is_empty() {
            content.append(
                &gtk::Label::builder()
                    .label(t("This file has no contents. Mark a page with D to find it here."))
                    .wrap(true)
                    .max_width_chars(36)
                    .css_classes(["note", "section"])
                    .build(),
            );
        } else {
            rows.extend_from_slice(&lines.into_iter().map(glib::BoxedAnyObject::new).collect::<Vec<_>>());
            content.append(&scroll);
        }
        self.open_panel(&self.head.contents, &content, 340);
        view.grab_focus();
        if let Some(n) = now {
            glib::idle_add_local_once(move || view.scroll_to(n as u32, gtk::ListScrollFlags::FOCUS, None));
        }
    }

    // ── Search ──

    pub(super) fn show_search(self: &Rc<Self>) {
        let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).build();
        let entry = gtk::Entry::builder().css_classes(["field"]).placeholder_text(t("Find in the text")).text(&*self.sought.borrow()).build();
        let status = gtk::Label::builder().xalign(0.0).css_classes(["note", "section"]).build();
        let own = Rc::downgrade(self);
        let (scroll, view, rows) = list(t("Search results"), move |goal| {
            if let Some(own) = own.upgrade() {
                own.jump(goal);
            }
        });
        scroll.set_max_content_height(440);
        for part in [entry.upcast_ref::<gtk::Widget>(), status.upcast_ref(), scroll.upcast_ref()] {
            content.append(part);
        }
        let (own, list) = (Rc::downgrade(self), rows.clone());
        let about = status.clone();
        entry.connect_changed(move |entry| {
            if let Some(own) = own.upgrade() {
                own.seek(&entry.text(), &list, &about);
            }
        });
        // Enter goes from one place to the next, and back with Shift
        let keys = gtk::EventControllerKey::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        let results = view.clone();
        let own = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, state| {
            use gtk::gdk::{Key, ModifierType as Mods};
            let Some(selection) = results.model().and_downcast::<gtk::SingleSelection>() else { return glib::Propagation::Proceed };
            let (now, count) = (selection.selected(), selection.n_items());
            let forward = match key {
                Key::Return | Key::KP_Enter => !state.contains(Mods::SHIFT_MASK),
                Key::Down => true,
                Key::Up => false,
                _ => return glib::Propagation::Proceed,
            };
            if count > 0 {
                let last = count - 1;
                let next = match (now == gtk::INVALID_LIST_POSITION, forward) {
                    // From the page that is open on
                    (true, true) => own.upgrade().map_or(0, |o| first_after(&o, &selection)),
                    (true, false) => last,
                    (false, true) => {
                        if now == last {
                            0
                        } else {
                            now + 1
                        }
                    }
                    (false, false) => {
                        if now == 0 {
                            last
                        } else {
                            now - 1
                        }
                    }
                };
                results.scroll_to(next, gtk::ListScrollFlags::SELECT, None);
                results.emit_by_name::<()>("activate", &[&next]);
            }
            glib::Propagation::Stop
        });
        entry.add_controller(keys);
        self.open_panel(&self.head.search, &content, 360);
        entry.grab_focus();
        entry.select_region(0, -1);
        if !entry.text().is_empty() {
            self.seek(&entry.text(), &rows, &status);
        }
    }

    fn seek(self: &Rc<Self>, text: &str, rows: &gio::ListStore, status: &gtk::Label) {
        const MOST: u32 = 500;
        rows.remove_all();
        self.sought.replace(text.to_string());
        if let Some(search) = self.search.take() {
            search.abort();
        }
        let sought: std::sync::Arc<[char]> = words(text).into();
        // One sign of Chinese is a word, one letter is not
        let is_enough = sought.len() > 2 || sought.iter().any(|c| *c > '\u{2e7f}');
        self.show_found(if is_enough { sought.clone() } else { Default::default() }, None);
        status.set_text("");
        if !is_enough {
            return;
        }
        let (own, rows, status) = (Rc::downgrade(self), rows.clone(), status.clone());
        let search = task(async move {
            // The next letter comes soon
            glib::timeout_future(Duration::from_millis(120)).await;
            let mut from = Some(0);
            while let Some(next) = from.take_if(|_| rows.n_items() < MOST) {
                let Some((doc, plan)) = own.upgrade().map(|o| (o.doc.clone(), o.plan())) else { return };
                let (hits, rest) = doc.find(sought.clone(), next).await;
                from = rest;
                rows.extend_from_slice(&hits.iter().take(MOST as usize).map(|hit| glib::BoxedAnyObject::new(line_of(hit, plan.page_of(hit.place)))).collect::<Vec<_>>());
                let count = rows.n_items();
                status.set_text(&if count >= MOST { tf("First {0} results", &[&count]) } else { tf("Found: {0}", &[&count]) });
            }
            if rows.n_items() == 0 {
                status.set_text(t("Nothing found"));
            }
        });
        self.search.replace(Some(search));
    }

    // ── The look ──

    /// Each color as a small page, so that it is seen before it is chosen.
    pub(super) fn show_colors(self: &Rc<Self>) {
        let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(8).build();
        content.append(&section(t("Color of the page")));
        let grid = gtk::Grid::builder().row_spacing(8).column_spacing(8).column_homogeneous(true).build();
        let mut first: Option<gtk::ToggleButton> = None;
        for (n, paper) in PAPERS.iter().enumerate() {
            let page = gtk::Box::builder().orientation(gtk::Orientation::Vertical).build();
            page.append(&gtk::Label::builder().label("Aa").css_classes(["largeletter"]).build());
            page.append(&gtk::Label::builder().label(name_of(paper.id)).ellipsize(gtk::pango::EllipsizeMode::End).build());
            let button = gtk::ToggleButton::builder().child(&page).css_classes(["button", "choice", "paperpage", paper.id]).active(n == self.paper()).build();
            set_name(&button, name_of(paper.id));
            button.set_group(first.as_ref());
            first.get_or_insert_with(|| button.clone());
            let own = Rc::downgrade(self);
            button.connect_toggled(move |button| {
                if let Some(own) = own.upgrade().filter(|_| button.is_active()) {
                    own.set_paper(n);
                }
            });
            grid.attach(&button, n as i32 % 3, n as i32 / 3, 1, 1);
        }
        content.append(&grid);
        self.open_panel(&self.head.color, &content, 300);
    }

    pub(super) fn show_look(self: &Rc<Self>) {
        let content = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(6).build();
        let size = section("");
        let tell = {
            let size = size.clone();
            move |reader: &Reader| size.set_text(&tf("Size of letters: {0}", &[&reader.letters()]))
        };
        tell(self);
        content.append(&size);
        let line = gtk::Box::builder().spacing(6).homogeneous(true).build();
        for (by, title, class) in [(-1, t("Smaller letters (−)"), "smallletter"), (1, t("Larger letters (+)"), "largeletter")] {
            let button = gtk::Button::builder().label("A").css_classes(["button", class]).build();
            super::super::set_tip(&button, title);
            let (own, tell) = (Rc::downgrade(self), tell.clone());
            button.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    own.size_letters(by);
                    tell(&own);
                }
            });
            line.append(&button);
        }
        content.append(&line);

        let choices = |title: &str, names: &[&str], now: usize, run: fn(&Rc<Reader>, usize)| {
            content.append(&section(title));
            let line = gtk::Box::builder().spacing(6).homogeneous(true).build();
            let mut first: Option<gtk::ToggleButton> = None;
            let mut buttons = Vec::new();
            for (n, name) in names.iter().enumerate() {
                let text = gtk::Label::builder().label(*name).ellipsize(gtk::pango::EllipsizeMode::End).build();
                let button = gtk::ToggleButton::builder().child(&text).css_classes(["button", "choice"]).active(n == now).build();
                set_name(&button, name);
                button.set_group(first.as_ref());
                first.get_or_insert_with(|| button.clone());
                let own = Rc::downgrade(self);
                button.connect_toggled(move |button| {
                    if let Some(own) = own.upgrade().filter(|_| button.is_active()) {
                        run(&own, n);
                    }
                });
                line.append(&button);
                buttons.push(button);
            }
            content.append(&line);
            buttons
        };
        choices(t("Typeface"), &[t("With serifs"), t("Humanist"), t("Without serifs")], self.font(), |r, n| r.set_choice("bookFont", n)).iter().zip(FONTS).for_each(
            |(button, family)| {
                if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                    let attributes = gtk::pango::AttrList::new();
                    attributes.insert(gtk::pango::AttrString::new_family(family));
                    label.set_attributes(Some(&attributes));
                }
            },
        );
        if self.is_open_book() {
            let now = match self.turning() {
                Turning::Leaf => 0,
                Turning::Slide => 1,
                Turning::None => 2,
            };
            choices(t("Turning pages"), &[t("Leaf"), t("Slide"), t("No movement")], now, |r, n| r.set_choice("bookTurn", n));
            choices(t("Layout"), &[t("One page"), t("Two pages")], usize::from(self.wants_two()), |r, n| r.set_choice("bookTwo", n));
        }
        choices(t("Edge of the text"), &[t("To the left"), t("Even")], usize::from(self.is_justified()), |r, n| r.set_choice("bookJustify", n));
        self.open_panel(&self.head.look, &content, 320);
    }
}

/// The color of a page in words.
pub(super) fn name_of(paper: &str) -> &'static str {
    match paper {
        "white" => t("White|page"),
        "paper" => t("Paper|page"),
        "sepia" => t("Sepia"),
        "green" => t("Green|page"),
        "evening" => t("Evening|page"),
        _ => t("Night"),
    }
}

fn line_of(hit: &Hit, page: usize) -> Line {
    let text = |part: &str| glib::markup_escape_text(part);
    Line { title: format!("{}<b>{}</b>{}", text(&hit.before), text(&hit.words), text(&hit.after)), page, level: 1, goal: Some(Goal::Hit(hit.place)) }
}

fn first_after(reader: &Reader, rows: &gtk::SingleSelection) -> u32 {
    let page = reader.page();
    (0..rows.n_items()).find(|n| rows.item(*n).and_downcast::<glib::BoxedAnyObject>().is_some_and(|row| row.borrow::<Line>().page >= page)).unwrap_or(0)
}
