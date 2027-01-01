//! Reads books and PDF files in the preview: pages one under another, or an open book whose pages turn.

mod bars;
pub mod doc;
mod gl;
mod panels;
mod pdf;
mod sheets;
mod spread;

use super::icons::Icon;
use super::menu::{self, Choice, Entry};
use super::style::{self, announce, spawn, theme, theme_at};
use super::viewer::Viewer;
use super::{App, label, set_name};
use bars::{Foot, Head};
use doc::{Doc, Dress, Info, Plan};
use gtk::prelude::*;
use gtk::{gdk, glib, graphene};
use margib_core::book::draw::{self, Binding, PAPERS};
use margib_core::book::pages::{Look, Press};
use margib_core::book::places::{self, Kept};
use margib_core::book::{Place, Target};
use margib_core::folder::kind_of;
use margib_core::text::{t, tf};
use margib_core::theme::{Color, Kind, Theme};
use margib_core::{Cancel, archives};
use sheets::{Fit, Goal, Sheets};
use spread::{Spread, Turning};
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::sync::Arc;
use std::time::{Duration, Instant};

const SMALLEST_LETTERS: i32 = 13;
const LARGEST_LETTERS: i32 = 32;
/// With serifs, humanist, without serifs. The first one that the system has is taken.
const FONTS: [&str; 3] = [
    "Georgia, Noto Serif, Liberation Serif, DejaVu Serif, serif",
    "Palatino Linotype, P052, TeX Gyre Pagella, URW Palladio L, Noto Serif, serif",
    "Ubuntu Sans, Ubuntu, Inter, Noto Sans, sans-serif",
];
/// Of a book without a cover
const BINDING: Binding = Binding { back: Color::hex(0x1e3a5f), text: Color::hex(0xffffff) };
/// How long the bars stay over a full screen after the mouse has moved
const REST: Duration = Duration::from_millis(2500);

/// The points of the screen under a widget. At 125% and 150% one point of the window has a part of a point more.
#[derive(Clone, Copy, Default, PartialEq)]
struct Grid {
    density: f64,
    left: f64,
    top: f64,
}

impl Grid {
    fn of(widget: &impl IsA<gtk::Widget>) -> Grid {
        let Some((native, surface)) = widget.native().and_then(|n| Some((n.clone(), n.surface()?))) else {
            return Grid { density: f64::from(widget.scale_factor()), ..Grid::default() };
        };
        let (x, y) = native.surface_transform();
        let place = widget.compute_point(&native, &graphene::Point::zero()).unwrap_or(graphene::Point::zero());
        Grid { density: surface.scale(), left: f64::from(place.x()) + x, top: f64::from(place.y()) + y }
    }

    /// The nearest place in the widget where a point of the screen begins.
    fn whole(&self, x: f64, y: f64) -> (f64, f64) {
        let whole = |n: f64, from: f64| ((n + from) * self.density).round() / self.density - from;
        (whole(x, self.left), whole(y, self.top))
    }
}

enum View {
    Pages(Sheets),
    Book(Spread),
}

pub struct Reader {
    app: Rc<App>,
    viewer: Weak<Viewer>,
    pub root: gtk::Overlay,
    column: gtk::Box,
    stage: gtk::Box,
    head: Head,
    foot: Foot,
    doc: Rc<Doc>,
    info: Info,
    plan: RefCell<Rc<Plan>>,
    view: RefCell<Option<View>>,
    kept: RefCell<Kept>,
    /// Places from which links were followed
    left: RefCell<Vec<Option<Place>>>,
    turned: Cell<i32>,
    sought: RefCell<String>,
    search: RefCell<Option<glib::JoinHandle<()>>>,
    found: RefCell<Arc<[char]>>,
    remembers: Cell<bool>,
    /// The key that is pressed. It comes again and again as long as it is held, also when a slow screen takes them late.
    down: Cell<Option<gdk::Key>>,
    /// A page that was asked for before the whole book was laid out. Until then nobody knows where it is.
    awaited: Cell<Option<usize>>,
    told: Cell<u32>,
    moved: Cell<Instant>,
    /// The page that was read out last
    said: Cell<usize>,
}

fn number(app: &App, key: &str, otherwise: usize, most: usize) -> usize {
    app.settings.borrow().number(key, otherwise as f64, 0.0, most as f64) as usize
}

fn paper_of(app: &App) -> usize {
    let chosen = app.settings.borrow().text("bookColor").and_then(|id| PAPERS.iter().position(|p| p.id == id));
    chosen.unwrap_or(if theme().dark { PAPERS.len() - 1 } else { 0 })
}

/// The window around a book takes the colors of its page.
pub fn set_room(app: &App) {
    let paper = &PAPERS[paper_of(app)];
    style::set_room(Theme::around([paper.back, paper.text, paper.dim, paper.link]));
}

/// How books look now.
pub fn dress(app: &App, turned: i32) -> Dress {
    Dress {
        look: Look {
            size: app.settings.borrow().number("bookSize", 18.0, SMALLEST_LETTERS.into(), LARGEST_LETTERS.into()),
            font: FONTS[number(app, "bookFont", 0, FONTS.len() - 1)].into(),
            is_justified: app.settings.borrow().flag("bookJustify", true),
        },
        paper: PAPERS[paper_of(app)],
        binding: BINDING,
        turned,
    }
}

impl Reader {
    pub fn new(app: &Rc<App>, viewer: &Rc<Viewer>, file: &str, (doc, info, plan): (Doc, Info, Plan)) -> Rc<Reader> {
        let remembers = app.options().remember_books;
        let kept = places::get(&info.key);
        let reader = Rc::new(Reader {
            app: app.clone(),
            viewer: Rc::downgrade(viewer),
            root: gtk::Overlay::builder().vexpand(true).css_classes(["reader"]).build(),
            column: gtk::Box::builder().orientation(gtk::Orientation::Vertical).build(),
            stage: gtk::Box::builder().vexpand(true).css_classes(["desk"]).build(),
            head: Head::new(),
            foot: Foot::new(),
            doc: Rc::new(doc),
            info,
            plan: RefCell::new(Rc::new(plan)),
            view: RefCell::default(),
            kept: RefCell::new(kept),
            left: RefCell::default(),
            turned: Cell::default(),
            sought: RefCell::default(),
            search: RefCell::default(),
            found: RefCell::new(Arc::new([])),
            remembers: Cell::default(),
            down: Cell::default(),
            awaited: Cell::default(),
            told: Cell::default(),
            moved: Cell::new(Instant::now()),
            said: Cell::new(usize::MAX),
        });
        reader.build(file);
        let place = if remembers { reader.kept.borrow().place } else { None };
        reader.show_view(reader.info.is_book && app.settings.borrow().flag("bookView", false), place);
        reader.remembers.set(remembers);
        if reader.plan().is_part {
            reader.dress_from(place);
        }
        reader
    }

    fn build(self: &Rc<Self>, file: &str) {
        let (head, foot) = (&self.head, &self.foot);
        self.column.append(&head.root);
        if self.info.is_fixed {
            self.column.append(&self.about_look());
        }
        self.column.append(&self.stage);
        self.column.append(&foot.root);
        self.root.set_child(Some(&self.column));
        self.show_name(file);
        let keys = gtk::EventControllerKey::new();
        let own = Rc::downgrade(self);
        keys.connect_key_released(move |_, _, _, _| own.upgrade().iter().for_each(|o| o.down.set(None)));
        self.root.add_controller(keys);
        let names = [&self.info.title, &self.info.authors].into_iter().filter(|n| !n.is_empty()).cloned().collect::<Vec<_>>().join(", ");
        head.about.set_text(&names);
        head.about.set_tooltip_text(Some(&names));
        head.views.set_visible(self.info.is_book);
        head.look.set_visible(self.info.is_book);
        head.color.set_visible(self.info.is_book);
        head.rotate.set_visible(!self.info.is_book);

        self.on(&head.contents, |r| r.show_contents());
        self.on(&head.search, |r| r.show_search());
        self.on(&head.look, |r| r.show_look());
        self.on(&head.color, |r| r.show_colors());
        self.on(&head.rotate, |r| r.rotate(1));
        self.on(&head.mark, |r| r.toggle_mark());
        self.on(&head.back, |r| r.go_back());
        self.on(&head.more, |r| {
            if let Some(viewer) = r.viewer.upgrade() {
                menu::popup(&r.app, &r.head.more, None, viewer.entries_of_book());
            }
        });
        self.on(&foot.previous, |r| r.turn(false, false));
        self.on(&foot.next, |r| r.turn(true, false));
        self.on(&foot.smaller, |r| r.zoom(false));
        self.on(&foot.larger, |r| r.zoom(true));
        self.on(&foot.width, |r| r.set_fit(Fit::Width));
        self.on(&foot.page, |r| r.set_fit(Fit::Page));
        self.on(&foot.zoom, |r| r.show_zooms());
        for (button, is_book) in [(&head.pages, false), (&head.book, true)] {
            let own = Rc::downgrade(self);
            button.connect_clicked(move |_| {
                if let Some(own) = own.upgrade() {
                    own.choose_view(is_book);
                }
            });
        }
        let own = Rc::downgrade(self);
        foot.number.connect_activate(move |entry| {
            let Some(own) = own.upgrade() else { return };
            if let Ok(page) = entry.text().trim().parse::<usize>() {
                own.go_to_page(page.saturating_sub(1));
            }
            own.focus();
            own.show_place();
        });
        let leave = gtk::EventControllerFocus::new();
        let own = Rc::downgrade(self);
        leave.connect_leave(move |_| own.upgrade().iter().for_each(|r| r.show_place()));
        foot.number.add_controller(leave);
        let own = Rc::downgrade(self);
        foot.slider.connect_change_value(move |_, _, value| {
            if let Some(own) = own.upgrade() {
                own.go_to_page(value.round().max(0.0) as usize);
            }
            glib::Propagation::Proceed
        });
        let click = gtk::GestureClick::builder().button(gdk::BUTTON_SECONDARY).build();
        let own = Rc::downgrade(self);
        click.connect_pressed(move |click, _, x, y| {
            let (Some(own), Some(at)) = (own.upgrade(), click.widget()) else { return };
            let Some(viewer) = own.viewer.upgrade() else { return };
            let mut list = Vec::new();
            if let Some(View::Pages(sheets)) = &*own.view.borrow()
                && sheets.has_marked()
            {
                let reader = own.clone();
                list.push(Entry::Choice(Choice { symbol: "copy", keys: "Ctrl+C", ..Choice::new(t("Copy Text"), || false, move || reader.copy()) }));
                list.push(Entry::Line);
            }
            // With a marked text Ctrl+C copies the text, not the file
            let is_marked = !list.is_empty();
            list.extend(viewer.entries_of_book().into_iter().filter(|e| !(is_marked && matches!(e, Entry::Choice(c) if c.keys == "Ctrl+C"))));
            menu::popup(&own.app, &at, Some((x, y)), list);
        });
        self.stage.add_controller(click);
    }

    fn on(self: &Rc<Self>, button: &gtk::Button, act: fn(&Rc<Self>)) {
        let own = Rc::downgrade(self);
        button.connect_clicked(move |_| {
            if let Some(own) = own.upgrade() {
                act(&own);
            }
        });
    }

    /// Books that were laid out page by page do not come out here as in print.
    fn about_look(self: &Rc<Self>) -> gtk::Box {
        let line = gtk::Box::builder().spacing(10).css_classes(["readnote"]).build();
        line.append(
            &gtk::Label::builder()
                .label(t("Every page of this book has its own layout. Here you see its text and pictures, not the look from print."))
                .wrap(true)
                .xalign(0.0)
                .hexpand(true)
                .build(),
        );
        let open = gtk::Button::builder().label(t("Open in another program")).css_classes(["link"]).focus_on_click(false).valign(gtk::Align::Center).build();
        self.on(&open, |r| {
            if let Some(viewer) = r.viewer.upgrade() {
                viewer.open_outside();
            }
        });
        line.append(&open);
        line
    }

    pub fn show_name(&self, file: &str) {
        self.head.name.set_text(file);
        self.head.name.set_tooltip_text(Some(file));
    }

    /// The button for the list does the same as the one in the other bar.
    pub fn list_button(&self) -> &gtk::ToggleButton {
        &self.head.list
    }

    pub fn more_button(&self) -> &gtk::Button {
        &self.head.more
    }

    // ── Two ways to read ──

    fn is_open_book(&self) -> bool {
        matches!(&*self.view.borrow(), Some(View::Book(_)))
    }

    fn choose_view(self: &Rc<Self>, is_book: bool) {
        if !self.info.is_book || self.is_open_book() == is_book {
            return self.focus();
        }
        self.keep("bookView", if is_book { "1" } else { "0" });
        let place = self.place();
        self.show_view(is_book, place);
        self.focus();
    }

    fn show_view(self: &Rc<Self>, is_book: bool, place: Option<Place>) {
        while let Some(child) = self.stage.first_child() {
            self.stage.remove(&child);
        }
        self.view.take();
        let own = Rc::downgrade(self);
        let moved = move || own.upgrade().iter().for_each(|r| r.has_moved());
        let own = Rc::downgrade(self);
        let followed = move |target: Target, words: String| own.upgrade().iter().for_each(|r| r.follow(&target, &words));
        if is_book {
            let spread = Spread::new(&self.doc, self.wants_two(), self.turning());
            spread.connect_moved(moved);
            spread.connect_followed(followed);
            self.stage.append(&spread);
            self.view.replace(Some(View::Book(spread)));
        } else {
            let sheets = Sheets::new(&self.doc, self.info.is_book, self.fit());
            sheets.connect_moved(moved);
            sheets.connect_followed(followed);
            let own = Rc::downgrade(self);
            sheets.connect_zoomed(move || own.upgrade().iter().for_each(|r| r.show_zoom()));
            self.stage.append(&gtk::ScrolledWindow::builder().child(&sheets).hexpand(true).build());
            self.view.replace(Some(View::Pages(sheets)));
        }
        (if is_book { &self.head.book } else { &self.head.pages }).set_active(true);
        self.foot.show_view(is_book);
        self.show_plan();
        let found = self.found.borrow().clone();
        self.show_found(found, None);
        self.go(place.map_or(Goal::Page(0), Goal::Place));
        self.show_zoom();
        if let Some(viewer) = self.viewer.upgrade() {
            // An open book needs the width of the window
            viewer.make_way(is_book);
        }
    }

    fn show_plan(&self) {
        let plan = self.plan();
        let paper = if self.info.is_book { PAPERS[self.paper()].back } else { PAPERS[0].back };
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.set_plan(&plan, paper),
            Some(View::Book(spread)) => spread.set_plan(&plan, paper),
            None => {}
        }
        self.foot.slider.set_range(0.0, (plan.sizes.len() as f64 - 1.0).max(1.0));
        self.foot.of.set_text(&if plan.is_part { String::new() } else { tf("of {0}", &[&plan.sizes.len()]) });
    }

    /// What shows the pages.
    fn seen(&self) -> Option<gtk::Widget> {
        Some(match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.clone().upcast(),
            Some(View::Book(spread)) => spread.clone().upcast(),
            None => return None,
        })
    }

    pub fn focus(&self) {
        if let Some(view) = self.seen() {
            view.grab_focus();
        }
    }

    fn plan(&self) -> Rc<Plan> {
        self.plan.borrow().clone()
    }

    fn count(&self) -> usize {
        self.plan.borrow().sizes.len().max(1)
    }

    /// The first page that is looked at.
    fn page(&self) -> usize {
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.page(),
            Some(View::Book(spread)) => spread.page(),
            None => 0,
        }
    }

    fn end_page(&self) -> usize {
        match &*self.view.borrow() {
            Some(View::Book(spread)) => spread.end_page(),
            _ => self.page(),
        }
    }

    /// Where the reader is in the text. None is the cover.
    fn place(&self) -> Option<Place> {
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.place(),
            Some(View::Book(spread)) => Some(spread.page()).filter(|p| *p > 0).and_then(|p| self.plan().places.get(p).copied()),
            None => None,
        }
    }

    // ── Going to a place ──

    fn go(&self, goal: Goal) {
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => {
                let sheets = sheets.clone();
                spawn(async move { sheets.reveal(goal).await });
            }
            Some(View::Book(spread)) => spread.go(match goal {
                Goal::Page(page) => page,
                Goal::Place(place) | Goal::Hit(place) => self.plan().page_of(place),
            }),
            None => {}
        }
    }

    fn go_to_page(&self, page: usize) {
        if self.plan().is_part && page > 0 {
            self.awaited.set(Some(page));
        } else {
            self.awaited.take();
            self.go(Goal::Page(page.min(self.count() - 1)));
        }
    }

    /// From the contents or the search.
    fn jump(&self, goal: Goal) {
        if let Goal::Hit(place) = goal {
            let found = self.found.borrow().clone();
            self.show_found(found, Some(place));
        }
        self.go(goal);
    }

    fn follow(self: &Rc<Self>, target: &Target, words: &str) {
        match target {
            Target::Place(place) => {
                let (own, place) = (self.clone(), *place);
                let is_note = self.info.is_book && words.chars().count() <= 5 && words.chars().any(|c| !c.is_alphabetic()) && words.chars().all(|c| !c.is_whitespace());
                spawn(async move {
                    let note = if is_note { own.doc.note(place).await } else { String::new() };
                    if note.is_empty() { own.follow_to(place) } else { own.show_note(&note, place) }
                });
            }
            Target::Address(address) if ["http://", "https://", "mailto:"].iter().any(|a| address.starts_with(a)) => {
                let head =
                    gtk::Label::builder().label(address).wrap(true).wrap_mode(gtk::pango::WrapMode::Char).xalign(0.0).max_width_chars(44).css_classes(["note", "section"]).build();
                let (own, goal) = (self.clone(), address.clone());
                let open = Choice::new(t("Open in the Browser"), || false, move || own.app.open_link(&goal));
                let (own, goal) = (self.clone(), address.clone());
                let copy = Choice::new(t("Copy Address"), || false, move || own.root.clipboard().set_text(&goal));
                menu::popup(&self.app, &self.stage, self.pointer(), vec![Entry::Head(head.upcast()), Entry::Choice(open), Entry::Choice(copy)]);
            }
            _ => {}
        }
    }

    fn follow_to(&self, place: Place) {
        self.left.borrow_mut().push(self.place());
        self.head.back.set_visible(true);
        self.go(Goal::Place(place));
    }

    fn go_back(&self) {
        let Some(place) = self.left.borrow_mut().pop() else { return };
        self.head.back.set_visible(!self.left.borrow().is_empty());
        self.go(place.map_or(Goal::Page(0), Goal::Place));
        self.focus();
    }

    /// Words below the line, without leaving the page.
    fn show_note(self: &Rc<Self>, note: &str, place: Place) {
        let text = gtk::Label::builder().label(note).wrap(true).xalign(0.0).max_width_chars(46).selectable(true).focusable(false).css_classes(["footnote"]).build();
        let own = self.clone();
        let go = Choice::new(t("Go to the Note"), || false, move || own.follow_to(place));
        menu::popup(&self.app, &self.stage, self.pointer(), vec![Entry::Head(text.upcast()), Entry::Line, Entry::Choice(go)]);
    }

    /// Where the mouse is over the pages.
    fn pointer(&self) -> Option<(f64, f64)> {
        let surface = self.stage.native()?.surface()?;
        let mouse = self.stage.display().default_seat()?.pointer()?;
        let (x, y, _) = surface.device_position(&mouse)?;
        let native = self.stage.native()?;
        let shift = native.surface_transform();
        let point = native.compute_point(&self.stage, &gtk::graphene::Point::new((x - shift.0) as f32, (y - shift.1) as f32))?;
        Some((f64::from(point.x()), f64::from(point.y())))
    }

    fn turn(&self, forward: bool, is_held: bool) {
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.turn(forward),
            Some(View::Book(spread)) => spread.turn(forward, is_held),
            None => {}
        }
    }

    // ── What the bars tell ──

    fn has_moved(self: &Rc<Self>) {
        self.show_place();
        if self.remembers.get() {
            let place = self.place();
            if self.kept.borrow().place != place {
                self.kept.borrow_mut().place = place;
                self.remember_soon();
            }
        }
        let page = self.page();
        if self.said.replace(page) != page {
            self.read_out(page);
        }
    }

    fn show_place(&self) {
        let (plan, page, end) = (self.plan(), self.page(), self.end_page());
        let foot = &self.foot;
        if !foot.number.has_focus() && !foot.number.focus_child().is_some_and(|f| f.has_focus()) {
            foot.number.set_text(&if plan.is_part && page > 0 { String::new() } else { (page + 1).to_string() });
        }
        foot.previous.set_sensitive(page > 0);
        foot.next.set_sensitive(plan.is_part || end + 1 < self.count());
        foot.slider.set_value(page as f64);
        if self.told.get() == 0 {
            let next = plan.chapters.iter().map(|c| plan.page_of(c.place)).find(|p| *p > end).unwrap_or(self.count());
            let left = if plan.chapter(end).is_some() { next.saturating_sub(end + 1) } else { 0 };
            foot.note.set_text(&if left > 0 && !plan.is_part { tf("Left in the chapter: {0}", &[&left]) } else { String::new() });
        }
        let has_mark = self.mark_here().is_some();
        self.head.mark_icon.set_symbol(if has_mark { "bookmarked" } else { "bookmark" });
        if has_mark { self.head.mark.add_css_class("chosen") } else { self.head.mark.remove_css_class("chosen") }
    }

    /// For those who hear the page: its number at once, and its text as its description.
    fn read_out(self: &Rc<Self>, page: usize) {
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(Duration::from_millis(400), move || {
            let Some(own) = own.upgrade().filter(|o| o.said.get() == page) else { return };
            spawn(async move {
                let text = own.doc.text(page).await;
                let number = tf("Page {0} of {1}", &[&(page + 1), &own.count()]);
                let Some(view) = own.seen() else { return };
                set_name(&view, &number);
                view.update_property(&[gtk::accessible::Property::Description(&text.text(0..text.letters.len()))]);
                announce(&view, &number);
            });
        });
    }

    /// A message beside the number of the page.
    fn say(self: &Rc<Self>, text: &str) {
        let number = self.told.get() + 1;
        self.told.set(number);
        self.foot.note.set_text(text);
        // The bar is not there on a full screen
        if let Some(view) = self.seen() {
            announce(&view, text);
        }
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(Duration::from_secs(4), move || {
            if let Some(own) = own.upgrade().filter(|o| o.told.get() == number) {
                own.told.set(0);
                own.show_place();
            }
        });
    }

    // ── Zoom ──

    fn key_of_zoom(&self) -> &'static str {
        if self.info.is_book { "bookZoom" } else { "pdfZoom" }
    }

    fn fit(&self) -> Fit {
        match self.app.settings.borrow().text(self.key_of_zoom()) {
            Some("width") => Fit::Width,
            Some("page") => Fit::Page,
            Some(number) => number.parse().ok().filter(|n| (0.1..=8.0).contains(n)).map_or(Fit::Auto, Fit::Exact),
            None => Fit::Auto,
        }
    }

    fn show_zoom(&self) {
        let Some(View::Pages(sheets)) = &*self.view.borrow() else { return };
        self.foot.zoom.set_label(&format!("{}%", (sheets.scale() * 100.0).round()));
        let fit = sheets.fit();
        for (button, own) in [(&self.foot.width, Fit::Width), (&self.foot.page, Fit::Page)] {
            if fit == own { button.add_css_class("chosen") } else { button.remove_css_class("chosen") }
        }
        let value = match fit {
            Fit::Auto => "auto".into(),
            Fit::Width => "width".into(),
            Fit::Page => "page".into(),
            Fit::Exact(scale) => format!("{scale:.3}"),
        };
        self.keep(self.key_of_zoom(), &value);
    }

    fn set_fit(&self, fit: Fit) {
        if let Some(View::Pages(sheets)) = &*self.view.borrow() {
            sheets.set_fit(fit);
        }
        self.show_zoom();
    }

    fn zoom(&self, larger: bool) {
        if let Some(View::Pages(sheets)) = &*self.view.borrow() {
            sheets.step(larger);
        }
        self.show_zoom();
    }

    fn show_zooms(self: &Rc<Self>) {
        let Some(View::Pages(sheets)) = &*self.view.borrow() else { return };
        let (now, scale) = (sheets.fit(), sheets.scale());
        let choice = |title: String, keys, fit: Fit, is_on: bool| {
            let own = self.clone();
            Entry::Choice(Choice { keys, ..Choice::new(title, move || is_on, move || own.set_fit(fit)) })
        };
        let mut list = vec![
            choice(t("Automatic").into(), "Ctrl+0", Fit::Auto, now == Fit::Auto),
            choice(t("Width of the window").into(), "W", Fit::Width, now == Fit::Width),
            choice(t("Whole page").into(), "P", Fit::Page, now == Fit::Page),
            Entry::Line,
        ];
        list.extend(
            [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]
                .map(|by: f64| choice(format!("{}%", by * 100.0), "", Fit::Exact(by), matches!(now, Fit::Exact(_)) && (scale - by).abs() < 0.005)),
        );
        menu::popup(&self.app, &self.foot.zoom, None, list);
    }

    // ── The look ──

    fn keep(&self, key: &str, value: &str) {
        self.app.settings.borrow_mut().set(key, value);
        self.app.save_soon();
    }

    fn letters(&self) -> i32 {
        dress(&self.app, 0).look.size as i32
    }

    fn font(&self) -> usize {
        number(&self.app, "bookFont", 0, FONTS.len() - 1)
    }

    fn paper(&self) -> usize {
        paper_of(&self.app)
    }

    fn turning(&self) -> Turning {
        [Turning::Leaf, Turning::Slide, Turning::None][number(&self.app, "bookTurn", 0, 2)]
    }

    fn wants_two(&self) -> bool {
        self.app.settings.borrow().flag("bookTwo", true)
    }

    fn is_justified(&self) -> bool {
        self.app.settings.borrow().flag("bookJustify", true)
    }

    fn set_choice(self: &Rc<Self>, key: &str, value: usize) {
        self.keep(key, &value.to_string());
        match (key, &*self.view.borrow()) {
            ("bookTurn", Some(View::Book(spread))) => spread.set_turning(self.turning()),
            ("bookTwo", Some(View::Book(spread))) => spread.set_two(value == 1),
            _ => self.dress_again(),
        }
    }

    fn set_paper(self: &Rc<Self>, paper: usize) {
        if paper != self.paper() {
            self.keep("bookColor", PAPERS[paper].id);
            set_room(&self.app);
            self.say(&tf("Color of the page: {0}", &[&panels::name_of(PAPERS[paper].id)]));
            self.dress_again();
        }
    }

    fn size_letters(self: &Rc<Self>, by: i32) {
        let size = (self.letters() + by).clamp(SMALLEST_LETTERS, LARGEST_LETTERS);
        if size != self.letters() {
            self.keep("bookSize", &size.to_string());
            self.say(&tf("Size of letters: {0}", &[&size]));
            self.dress_again();
        }
    }

    fn rotate(self: &Rc<Self>, by: i32) {
        self.turned.set((self.turned.get() + by).rem_euclid(4));
        self.dress_again();
    }

    /// The same place on pages with another look. Until they are ready the old ones stay.
    pub fn dress_again(self: &Rc<Self>) {
        self.dress_from(self.place());
    }

    fn dress_from(self: &Rc<Self>, place: Option<Place>) {
        let own = self.clone();
        let dress = dress(&self.app, self.turned.get());
        spawn(async move {
            let Some(plan) = own.doc.dress(dress).await else { return };
            // Someone may have gone on meanwhile
            let place = own.place().or(place);
            own.plan.replace(Rc::new(plan));
            own.show_plan();
            match own.awaited.take() {
                Some(page) => own.go_to_page(page),
                None => own.go(place.map_or(Goal::Page(0), Goal::Place)),
            }
            own.show_place();
        });
    }

    // ── Search, bookmarks, copying ──

    fn show_found(&self, words: Arc<[char]>, now: Option<Place>) {
        match &*self.view.borrow() {
            Some(View::Pages(sheets)) => sheets.show_found(words.clone(), now),
            Some(View::Book(spread)) => spread.show_found((!words.is_empty()).then(|| (words.clone(), theme_at(&self.root).color.warn))),
            None => {}
        }
        self.found.replace(words);
    }

    fn marks(&self) -> Vec<Place> {
        self.kept.borrow().marks.clone()
    }

    /// The bookmark on the pages that are looked at.
    fn mark_here(&self) -> Option<Place> {
        let (plan, pages) = (self.plan(), self.page()..=self.end_page());
        self.kept.borrow().marks.iter().copied().find(|m| pages.contains(&plan.page_of(*m)))
    }

    fn toggle_mark(self: &Rc<Self>) {
        let page = self.page().max(usize::from(self.info.is_book));
        let Some(place) = self.plan().places.get(page).copied() else { return };
        let old = self.mark_here();
        {
            let marks = &mut self.kept.borrow_mut().marks;
            match old {
                Some(old) => marks.retain(|m| *m != old),
                None => marks.push(place),
            }
            marks.sort_unstable();
        }
        self.say(if old.is_some() { t("Bookmark removed.") } else { t("Bookmark added. You will find it in the contents (T).") });
        self.show_place();
        self.remember();
    }

    fn copy(self: &Rc<Self>) {
        let Some(View::Pages(sheets)) = &*self.view.borrow() else { return };
        let (own, sheets) = (self.clone(), sheets.clone());
        spawn(async move {
            let text = sheets.marked_text().await;
            if !text.is_empty() {
                own.root.clipboard().set_text(&text);
                own.say(t("Text copied."));
            }
        });
    }

    fn remember_soon(self: &Rc<Self>) {
        let (own, place) = (Rc::downgrade(self), self.kept.borrow().place);
        glib::timeout_add_local_once(Duration::from_secs(2), move || {
            if let Some(own) = own.upgrade().filter(|o| o.kept.borrow().place == place) {
                own.remember();
            }
        });
    }

    fn remember(&self) {
        places::set(&self.info.key, &self.kept.borrow());
    }

    pub fn leave(&self) {
        if self.remembers.get() {
            self.remember();
        }
        if let Some(search) = self.search.take() {
            search.abort();
        }
        // The views go at once, with the pictures that they keep
        self.view.take();
        while let Some(child) = self.stage.first_child() {
            self.stage.remove(&child);
        }
    }

    // ── Full screen ──

    /// The bars lie over the pages there, and only while the mouse moves.
    pub fn show_full(self: &Rc<Self>, on: bool) {
        let is_over = self.head.root.parent().as_ref() == Some(self.root.upcast_ref());
        if is_over == on {
            return;
        }
        for (bar, side) in [(&self.head.root, gtk::Align::Start), (&self.foot.root, gtk::Align::End)] {
            if on {
                self.column.remove(bar);
                bar.set_valign(side);
                self.root.add_overlay(bar);
            } else {
                self.root.remove_overlay(bar);
                bar.set_valign(gtk::Align::Fill);
                bar.set_visible(true);
            }
        }
        if !on {
            self.column.prepend(&self.head.root);
            self.column.append(&self.foot.root);
        }
        self.wake();
    }

    pub fn wake(self: &Rc<Self>) {
        let is_over = self.head.root.parent().as_ref() == Some(self.root.upcast_ref());
        if !is_over {
            return;
        }
        self.moved.set(Instant::now());
        let show = |own: &Reader, on: bool| {
            own.head.root.set_visible(on);
            own.foot.root.set_visible(on);
            own.stage.set_cursor_from_name((!on).then_some("none"));
        };
        show(self, true);
        let own = Rc::downgrade(self);
        glib::timeout_add_local_once(REST + Duration::from_millis(50), move || {
            let Some(own) = own.upgrade().filter(|o| o.moved.get().elapsed() >= REST) else { return };
            let focus = own.root.root().and_then(|r| r.focus());
            let is_used = focus.is_some_and(|f| f.ancestor(gtk::Popover::static_type()).is_some() || f.is_ancestor(&own.foot.number));
            if !is_used && own.head.root.parent().as_ref() == Some(own.root.upcast_ref()) {
                show(&own, false);
            }
        });
    }

    // ── Keys ──

    /// The keyboard writes the number of a page.
    pub fn is_typing(&self) -> bool {
        self.root.root().and_then(|r| r.focus()).is_some_and(|f| f.is_ancestor(&self.foot.number))
    }

    /// Whether the reader has used the key.
    pub fn key(self: &Rc<Self>, key: gdk::Key, mods: gdk::ModifierType) -> bool {
        use gdk::{Key, ModifierType as Mods};
        let (control, shift, alt) = (Mods::CONTROL_MASK, Mods::SHIFT_MASK, Mods::ALT_MASK);
        let plain = (mods - shift).is_empty();
        let is_held = self.down.replace(Some(key)) == Some(key);
        let is_open_book = self.is_open_book();
        let sheets = match &*self.view.borrow() {
            Some(View::Pages(sheets)) => Some(sheets.clone()),
            _ => None,
        };
        // A button that has the keyboard is pressed with it
        if plain && key == Key::space && self.root.root().and_then(|r| r.focus()).is_some_and(|f| f.is::<gtk::Button>()) {
            return false;
        }
        match key {
            Key::Right | Key::Left if mods.is_empty() => self.turn(key == Key::Right, is_held),
            Key::Left if mods == alt => self.go_back(),
            Key::space if plain => match &sheets {
                Some(sheets) => sheets.by_screen(mods.is_empty()),
                None => self.turn(mods.is_empty(), is_held),
            },
            Key::Page_Down | Key::Page_Up if mods.is_empty() => match &sheets {
                Some(sheets) => sheets.by_screen(key == Key::Page_Down),
                None => self.turn(key == Key::Page_Down, is_held),
            },
            Key::Down | Key::Up if mods.is_empty() => match &sheets {
                Some(sheets) => sheets.by_line(key == Key::Down),
                None => self.turn(key == Key::Down, is_held),
            },
            Key::Home | Key::End if (mods - control).is_empty() => match &sheets {
                Some(sheets) if !self.plan().is_part => sheets.to_end(key == Key::End),
                _ => self.go_to_page(if key == Key::End { usize::MAX } else { 0 }),
            },
            Key::g if mods == control => {
                self.wake();
                self.foot.number.grab_focus();
                self.foot.number.select_region(0, -1);
            }
            Key::f if mods == control => self.show_search(),
            Key::plus | Key::equal | Key::KP_Add if (mods - shift) == control && !is_open_book => self.zoom(true),
            Key::minus | Key::KP_Subtract if mods == control && !is_open_book => self.zoom(false),
            Key::_0 | Key::KP_0 if mods == control && !is_open_book => self.set_fit(Fit::Auto),
            Key::w if mods.is_empty() && !is_open_book => self.set_fit(Fit::Width),
            Key::p if mods.is_empty() && !is_open_book => self.set_fit(Fit::Page),
            Key::plus | Key::equal | Key::KP_Add if plain && self.info.is_book => self.size_letters(1),
            Key::minus | Key::KP_Subtract if mods.is_empty() && self.info.is_book => self.size_letters(-1),
            Key::k if mods.is_empty() && self.info.is_book => self.choose_view(!is_open_book),
            Key::a if mods.is_empty() && self.info.is_book => self.show_look(),
            Key::c | Key::C if plain && self.info.is_book => {
                let (now, count) = (self.paper(), PAPERS.len());
                self.set_paper((now + if mods.is_empty() { 1 } else { count - 1 }) % count);
            }
            Key::r | Key::R if plain && !self.info.is_book => self.rotate(if mods.is_empty() { 1 } else { -1 }),
            Key::t if mods.is_empty() => self.show_contents(),
            Key::d if mods.is_empty() => self.toggle_mark(),
            Key::c if mods == control && sheets.as_ref().is_some_and(|s| s.has_marked()) => self.copy(),
            Key::Escape if sheets.as_ref().is_some_and(|s| s.has_marked()) => sheets.iter().for_each(|s| s.unmark()),
            Key::Escape if !self.found.borrow().is_empty() => self.show_found(Arc::new([]), None),
            _ => return false,
        }
        true
    }
}

/// A book that only the program of its shop opens: its cover, its name, and why it stays closed.
pub async fn locked(doc: Doc, info: Info, scale: i32, open: impl Fn() + 'static) -> gtk::Widget {
    const WIDE: i32 = 220;
    let line = gtk::Box::builder().spacing(30).halign(gtk::Align::Center).valign(gtk::Align::Center).margin_start(24).margin_end(24).build();
    if let Some(cover) = doc.sheet(0, WIDE * scale, None).await {
        let picture = gtk::Picture::builder().paintable(&cover.texture()).width_request(WIDE).height_request(WIDE * 3 / 2).css_classes(["page"]).valign(gtk::Align::Center).build();
        set_name(&picture, t("Cover"));
        line.append(&picture);
    }
    let text = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(9).valign(gtk::Align::Center).build();
    for (words, class) in [(&info.title, "big"), (&info.authors, "note")] {
        if !words.is_empty() {
            let name = label(words, class);
            name.set_wrap(true);
            name.set_max_width_chars(34);
            text.append(&name);
        }
    }
    let why = t("This book cannot be opened here: its shop has locked it against other programs (DRM). You can open it in the program of that shop.");
    let sentence = gtk::Box::builder().spacing(10).build();
    let lock = Icon::new("lock", 20);
    lock.set_valign(gtk::Align::Start);
    sentence.append(&lock);
    sentence.append(&gtk::Label::builder().label(why).wrap(true).xalign(0.0).width_chars(24).max_width_chars(36).build());
    text.append(&sentence);
    let button = gtk::Button::builder().label(t("Open in another program")).css_classes(["button"]).halign(gtk::Align::Start).focus_on_click(false).build();
    button.connect_clicked(move |_| open());
    text.append(&button);
    line.append(&text);
    line.upcast()
}

/// Opens a file for the preview.
pub async fn open(app: &App, path: PathBuf, stop: &Cancel) -> Result<(Doc, Info, Plan), doc::Problem> {
    let is_open_book = app.settings.borrow().flag("bookView", false);
    Doc::open(path, dress(app, 0), is_open_book, stop.clone()).await
}

/// The first page of a book or a PDF file, for lists. It reads the disk.
pub fn cover(path: &Path, width: i32) -> Option<gdk::Texture> {
    let page = if kind_of(path) == Kind::Pdf {
        pdf::Pdf::open(path).ok()?.draw(0, width)?.0
    } else {
        let book = archives::book::cover(path, &Cancel::default()).ok()?;
        draw::cover(&Press::new(&book.language), &book, width, &PAPERS[0], &BINDING).ok()?
    };
    Some(doc::Sheet::new(page)?.texture())
}
