//! Pages one under another, as in a PDF reader. Only those on the screen and beside it are drawn and kept.

use super::super::style::{rgba, task, theme_at};
use super::Grid;
use super::doc::{Doc, Plan};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::book::text::PageText;
use margib_core::book::{COVER, Place, Target};
use margib_core::theme::Color;
use std::cell::{Cell, OnceCell, RefCell};
use std::collections::BTreeMap;
use std::ops::Range;
use std::rc::Rc;
use std::sync::Arc;

/// Between two pages, and above the first one
pub const GAP: f64 = 14.0;
/// On both sides of a page that fits
const SIDE: f64 = 20.0;
const LEAST: f64 = 0.4;
const MOST: f64 = 4.0;
const STEPS: [f64; 12] = [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0];
/// One page takes at most 48 MB. A larger one is stretched.
const MOST_POINTS: f64 = 12e6;
const MOVE: f64 = 0.2;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Fit {
    /// A comfortable width that never leaves the window
    Auto,
    Width,
    Page,
    Exact(f64),
}

/// A letter of a page. Letters of a later page are larger.
type Spot = (usize, usize);

#[derive(Clone, Copy)]
pub enum Goal {
    Page(usize),
    Place(Place),
    /// A place that was found by its words
    Hit(Place),
}

#[derive(Default)]
pub struct Live {
    picture: Option<gdk::Texture>,
    /// In points of the screen: what there is, or what is being drawn
    width: i32,
    text: Option<Rc<PageText>>,
    work: Option<glib::JoinHandle<()>>,
}

impl Drop for Live {
    fn drop(&mut self) {
        if let Some(work) = self.work.take() {
            work.abort();
        }
    }
}

pub struct Glide {
    from: f64,
    to: f64,
    begun: i64,
}

mod imp {
    use super::*;

    #[derive(glib::Properties)]
    #[properties(wrapper_type = super::Sheets)]
    pub struct Sheets {
        #[property(get, set = Self::set_across, nullable, override_interface = gtk::Scrollable)]
        pub hadjustment: RefCell<Option<gtk::Adjustment>>,
        #[property(get, set = Self::set_down, nullable, override_interface = gtk::Scrollable)]
        pub vadjustment: RefCell<Option<gtk::Adjustment>>,
        #[property(get, set, override_interface = gtk::Scrollable, builder(gtk::ScrollablePolicy::Minimum))]
        pub hscroll_policy: Cell<gtk::ScrollablePolicy>,
        #[property(get, set, override_interface = gtk::Scrollable, builder(gtk::ScrollablePolicy::Minimum))]
        pub vscroll_policy: Cell<gtk::ScrollablePolicy>,
        pub signals: RefCell<[Option<(gtk::Adjustment, glib::SignalHandlerId)>; 2]>,
        pub doc: RefCell<Option<Rc<Doc>>>,
        pub plan: RefCell<Rc<Plan>>,
        pub is_book: Cell<bool>,
        pub paper: Cell<Color>,
        /// Where each page begins at 100%, without the gaps, and the end of the last one
        pub tops: RefCell<Vec<f64>>,
        /// The width and height that most pages have, and the largest width
        pub usual: Cell<(f64, f64, f64)>,
        pub fit: Cell<Fit>,
        pub scale: Cell<f64>,
        pub live: RefCell<BTreeMap<usize, Live>>,
        /// What stays where it is when the window changes: a page, how far down in it, and the place in the window
        pub held: Cell<(usize, f64, f64)>,
        pub is_moving: Cell<bool>,
        pub glide: RefCell<Option<Glide>>,
        pub marked: Cell<Option<(Spot, Spot)>>,
        /// Where marking with the mouse begins
        pub begun: Cell<Option<Spot>>,
        pub words: RefCell<Arc<[char]>>,
        /// The one of the found places that is looked at
        pub found: Cell<Option<Place>>,
        pub pointer: Cell<(f64, f64)>,
        pub is_dragging: Cell<bool>,
        pub moved: OnceCell<Box<dyn Fn()>>,
        pub zoomed: OnceCell<Box<dyn Fn()>>,
        pub followed: OnceCell<Box<dyn Fn(Target, String)>>,
    }

    impl Default for Sheets {
        fn default() -> Self {
            Sheets {
                hadjustment: RefCell::default(),
                vadjustment: RefCell::default(),
                hscroll_policy: Cell::new(gtk::ScrollablePolicy::Minimum),
                vscroll_policy: Cell::new(gtk::ScrollablePolicy::Minimum),
                signals: RefCell::default(),
                doc: RefCell::default(),
                plan: RefCell::default(),
                is_book: Cell::default(),
                paper: Cell::new(Color::hex(0xffffff)),
                tops: RefCell::default(),
                usual: Cell::new((1.0, 1.0, 1.0)),
                fit: Cell::new(Fit::Auto),
                scale: Cell::new(1.0),
                live: RefCell::default(),
                held: Cell::default(),
                is_moving: Cell::default(),
                glide: RefCell::default(),
                marked: Cell::default(),
                begun: Cell::default(),
                words: RefCell::new(Arc::new([])),
                found: Cell::default(),
                pointer: Cell::default(),
                is_dragging: Cell::default(),
                moved: OnceCell::new(),
                zoomed: OnceCell::new(),
                followed: OnceCell::new(),
            }
        }
    }

    impl Sheets {
        fn set_across(&self, adjustment: Option<gtk::Adjustment>) {
            self.listen(0, adjustment.clone());
            self.hadjustment.replace(adjustment);
        }

        fn set_down(&self, adjustment: Option<gtk::Adjustment>) {
            self.listen(1, adjustment.clone());
            self.vadjustment.replace(adjustment);
        }

        fn listen(&self, n: usize, adjustment: Option<gtk::Adjustment>) {
            let own = self.obj().downgrade();
            let new = adjustment.map(|adjustment| {
                let signal = adjustment.connect_value_changed(move |_| {
                    if let Some(own) = own.upgrade().filter(|o| !o.imp().is_moving.get()) {
                        own.has_scrolled();
                    }
                });
                (adjustment, signal)
            });
            if let Some((old, signal)) = std::mem::replace(&mut self.signals.borrow_mut()[n], new) {
                old.disconnect(signal);
            }
            self.obj().queue_allocate();
        }
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Sheets {
        const NAME: &'static str = "MarGibSheets";
        type Type = super::Sheets;
        type ParentType = gtk::Widget;
        type Interfaces = (gtk::Scrollable,);

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("sheets");
            class.set_accessible_role(gtk::AccessibleRole::Document);
        }
    }

    #[glib::derived_properties]
    impl ObjectImpl for Sheets {
        fn constructed(&self) {
            self.parent_constructed();
            self.obj().watch();
        }

        fn dispose(&self) {
            self.listen(0, None);
            self.listen(1, None);
        }
    }

    impl ScrollableImpl for Sheets {}

    impl WidgetImpl for Sheets {
        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            self.parent_size_allocate(width, height, baseline);
            self.obj().arrange();
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            self.obj().draw(snapshot);
        }
    }
}

glib::wrapper! {
    pub struct Sheets(ObjectSubclass<imp::Sheets>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget, gtk::Scrollable;
}

fn box_of(x: f64, y: f64, width: f64, height: f64) -> graphene::Rect {
    graphene::Rect::new(x as f32, y as f32, width as f32, height as f32)
}

impl Sheets {
    pub fn new(doc: &Rc<Doc>, is_book: bool, fit: Fit) -> Sheets {
        let own: Sheets =
            glib::Object::builder().property("focusable", true).property("hexpand", true).property("vexpand", true).property("overflow", gtk::Overflow::Hidden).build();
        own.imp().doc.replace(Some(doc.clone()));
        own.imp().is_book.set(is_book);
        own.imp().fit.set(fit);
        own
    }

    /// Another page is in the middle, or the same one is at another place.
    pub fn connect_moved(&self, run: impl Fn() + 'static) {
        let _ = self.imp().moved.set(Box::new(run));
    }

    pub fn connect_zoomed(&self, run: impl Fn() + 'static) {
        let _ = self.imp().zoomed.set(Box::new(run));
    }

    /// A link was clicked, and these are its words.
    pub fn connect_followed(&self, run: impl Fn(Target, String) + 'static) {
        let _ = self.imp().followed.set(Box::new(run));
    }

    /// Other pages, or the same ones in another look. What is on the screen stays until they are drawn.
    pub fn set_plan(&self, plan: &Rc<Plan>, paper: Color) {
        let own = self.imp();
        let mut top = 0.0;
        own.tops.replace(
            [0.0]
                .into_iter()
                .chain(plan.sizes.iter().map(|size| {
                    top += size.1;
                    top
                }))
                .collect(),
        );
        let middle = |mut all: Vec<f64>| {
            let half = all.len() / 2;
            if all.is_empty() { 1.0 } else { *all.select_nth_unstable_by(half, f64::total_cmp).1 }
        };
        let widths: Vec<f64> = plan.sizes.iter().map(|s| s.0).collect();
        let widest = widths.iter().copied().fold(1.0, f64::max);
        own.usual.set((middle(widths), middle(plan.sizes.iter().map(|s| s.1).collect()), widest));
        own.plan.replace(plan.clone());
        own.paper.set(paper);
        own.marked.set(None);
        for live in own.live.borrow_mut().values_mut() {
            live.width = 0;
            live.text = None;
        }
        self.queue_allocate();
    }

    fn plan(&self) -> Rc<Plan> {
        self.imp().plan.borrow().clone()
    }

    fn count(&self) -> usize {
        self.imp().tops.borrow().len().saturating_sub(1)
    }

    // ── Where things are ──

    pub fn scale(&self) -> f64 {
        self.imp().scale.get()
    }

    pub fn fit(&self) -> Fit {
        self.imp().fit.get()
    }

    fn fitting(&self) -> f64 {
        let own = self.imp();
        let (wide, high, _) = own.usual.get();
        let across = (f64::from(self.width()) - 2.0 * SIDE).max(80.0) / wide;
        let scale = match own.fit.get() {
            Fit::Exact(scale) => scale,
            Fit::Width => across,
            Fit::Page => across.min((f64::from(self.height()) - 2.0 * GAP).max(80.0) / high),
            Fit::Auto if own.is_book.get() => across.min(1.2),
            Fit::Auto => across.min(900.0 / wide),
        };
        scale.clamp(0.1, 8.0)
    }

    fn top(&self, page: usize) -> f64 {
        self.imp().tops.borrow().get(page).copied().unwrap_or(0.0) * self.scale() + GAP * (page + 1) as f64
    }

    /// The page at a place from the top of everything; one in a gap belongs to the page after it.
    fn page_at(&self, y: f64) -> usize {
        let scale = self.scale();
        let tops = self.imp().tops.borrow();
        let (mut low, mut high) = (0, tops.len().saturating_sub(1));
        while low < high {
            let middle = (low + high) / 2;
            if tops[middle + 1] * scale + GAP * (middle + 1) as f64 > y { high = middle } else { low = middle + 1 }
        }
        low.min(tops.len().saturating_sub(2))
    }

    fn whole(&self) -> (f64, f64) {
        let own = self.imp();
        let wide = (own.usual.get().2 * self.scale() + 2.0 * SIDE).max(f64::from(self.width()));
        // Without a page that is wider than the others nothing has to move aside
        let wide = if own.usual.get().2 * self.scale() <= f64::from(self.width()) { f64::from(self.width()) } else { wide };
        (wide, self.top(self.count()))
    }

    fn down(&self) -> gtk::Adjustment {
        self.imp().vadjustment.borrow().clone().unwrap_or_default()
    }

    fn across(&self) -> gtk::Adjustment {
        self.imp().hadjustment.borrow().clone().unwrap_or_default()
    }

    /// Left, top, width and height of a page in the window.
    fn place_of(&self, page: usize) -> (f64, f64, f64, f64) {
        let (wide, high) = self.imp().plan.borrow().sizes.get(page).copied().unwrap_or((1.0, 1.0));
        let scale = self.scale();
        ((self.whole().0 - wide * scale) / 2.0 - self.across().value(), self.top(page) - self.down().value(), wide * scale, high * scale)
    }

    fn arrange(&self) {
        let own = self.imp();
        if self.count() == 0 || self.width() < 2 {
            return;
        }
        let old = own.scale.get();
        own.scale.set(self.fitting());
        let (page, part, at) = own.held.get();
        let (width, height) = (f64::from(self.width()), f64::from(self.height()));
        let (wide, high) = self.whole();
        own.is_moving.set(true);
        let across = self.across();
        let middle = (across.value() + across.page_size() / 2.0) / across.upper().max(1.0);
        across.configure(if across.page_size() > 0.0 { middle * wide - width / 2.0 } else { (wide - width) / 2.0 }, 0.0, wide, 40.0, width * 0.9, width);
        let size = own.plan.borrow().sizes.get(page).map_or(1.0, |s| s.1);
        self.down().configure(self.top(page) + part * size * self.scale() - at, 0.0, high.max(height), 60.0, height * 0.9, height);
        own.is_moving.set(false);
        // The bars and other windows may be told only after the layout
        let has_zoomed = (old - own.scale.get()).abs() > 1e-6;
        glib::idle_add_local_once({
            let own = self.downgrade();
            move || {
                let Some(own) = own.upgrade() else { return };
                if has_zoomed && let Some(run) = own.imp().zoomed.get() {
                    run();
                }
                own.has_moved();
            }
        });
    }

    fn hold(&self, at: f64) {
        let y = self.down().value() + at;
        let page = self.page_at(y);
        let size = self.imp().plan.borrow().sizes.get(page).map_or(1.0, |s| s.1);
        self.imp().held.set((page, (y - self.top(page)) / (size * self.scale()), at));
    }

    fn has_scrolled(&self) {
        self.hold(0.0);
        self.has_moved();
    }

    fn has_moved(&self) {
        self.want();
        self.queue_draw();
        if let Some(run) = self.imp().moved.get() {
            run();
        }
    }

    // ── Pages that are kept ──

    /// The pages on the screen, and those that come next in both directions.
    fn near(&self) -> Range<usize> {
        let (top, height) = (self.down().value(), f64::from(self.height()));
        self.page_at(top - height * 0.6)..(self.page_at(top + height * 1.6) + 1).min(self.count())
    }

    fn want(&self) {
        let own = self.imp();
        if self.count() == 0 || self.width() < 2 || !self.is_mapped() {
            return;
        }
        let near = self.near();
        let mut all = own.live.borrow_mut();
        all.retain(|page, _| near.contains(page));
        let (top, height) = (self.down().value(), f64::from(self.height()));
        let seen = self.page_at(top)..self.page_at(top + height) + 1;
        // First those that are looked at
        let order = near.clone().filter(|n| seen.contains(n)).chain(near.filter(|n| !seen.contains(n)));
        for page in order {
            let (_, _, wide, high) = self.place_of(page);
            let scale = Grid::of(self).density;
            let fitting = (MOST_POINTS / (wide * high)).sqrt().min(scale);
            let width = (wide * fitting).round().max(1.0) as i32;
            let live = all.entry(page).or_default();
            if live.width == width {
                continue;
            }
            live.width = width;
            if let Some(work) = live.work.take() {
                work.abort();
            }
            let (weak, doc, has_text) = (self.downgrade(), own.doc.borrow().clone(), live.text.is_some());
            live.work = Some(task(async move {
                let Some(doc) = doc else { return };
                let picture = doc.sheet(page, width, None).await;
                let show = |change: &dyn Fn(&mut Live)| {
                    if let Some(own) = weak.upgrade() {
                        own.imp().live.borrow_mut().get_mut(&page).into_iter().for_each(change);
                        own.queue_draw();
                    }
                };
                if let Some(picture) = picture {
                    let picture = picture.texture();
                    show(&|live| live.picture = Some(picture.clone()));
                }
                if !has_text {
                    let text = Rc::new(doc.text(page).await);
                    show(&|live| live.text = Some(text.clone()));
                }
            }));
        }
    }

    fn text(&self, page: usize) -> Option<Rc<PageText>> {
        self.imp().live.borrow().get(&page)?.text.clone()
    }

    fn draw(&self, snapshot: &gtk::Snapshot) {
        let own = self.imp();
        if self.count() == 0 {
            return;
        }
        let (top, height) = (self.down().value(), f64::from(self.height()));
        let (scale, words) = (self.scale(), own.words.borrow().clone());
        let (theme, grid) = (theme_at(self), Grid::of(self));
        let see = |color: Color, part: f32| {
            let c = rgba(color);
            gdk::RGBA::new(c.red(), c.green(), c.blue(), part)
        };
        for page in self.page_at(top)..(self.page_at(top + height) + 1).min(self.count()) {
            let (x, y, wide, high) = self.place_of(page);
            let (picture, text) = own.live.borrow().get(&page).map_or((None, None), |l| (l.picture.clone(), l.text.clone()));
            // Each point of the picture on one point of the screen, otherwise letters are blurred
            let ((right, below), (x, y)) = (grid.whole(x + wide, y + high), grid.whole(x, y));
            let sharp = picture.as_ref().filter(|p| (f64::from(p.width()) - wide * grid.density).abs() < 1.0);
            let (wide, high) = sharp.map_or((right - x, below - y), |p| (f64::from(p.width()) / grid.density, f64::from(p.height()) / grid.density));
            let is_sharp = sharp.is_some();
            let area = box_of(x, y, wide, high);
            let edge = gsk::RoundedRect::from_rect(area, 0.0);
            snapshot.append_outset_shadow(&edge, &gdk::RGBA::new(0.0, 0.0, 0.0, 0.22), 0.0, 1.0, 0.5, 7.0);
            snapshot.append_color(&rgba(own.paper.get()), &area);
            if let Some(picture) = picture {
                if is_sharp {
                    snapshot.append_texture(&picture, &area);
                } else {
                    snapshot.append_scaled_texture(&picture, gsk::ScalingFilter::Trilinear, &area);
                }
            }
            let Some(text) = text else { continue };
            let fill = |part: Range<usize>, color: &gdk::RGBA| {
                for [left, over, width, height] in text.bands(part) {
                    let [left, over, width, height] = [left, over, width, height].map(|n| f64::from(n) * scale);
                    snapshot.append_color(color, &box_of(x + left, y + over, width, height));
                }
            };
            if !words.is_empty() {
                let now = own.found.get().and_then(|place| self.letter_of(&text, page, place, true));
                for part in text.find(&words) {
                    fill(part.clone(), &see(theme.color.warn, if now == Some(part.start) { 0.6 } else { 0.28 }));
                }
            }
            if let Some(part) = self.marked_on(page, text.letters.len()) {
                fill(part, &see(theme.color.accent, 0.3));
            }
        }
    }

    // ── Going to a place ──

    /// The page in the middle of the window; at both ends the first and the last one.
    pub fn page(&self) -> usize {
        let down = self.down();
        let (top, height) = (down.value(), f64::from(self.height()));
        if top + height >= down.upper() - 2.0 && top > 2.0 { self.count().saturating_sub(1) } else { self.page_at(top + height / 2.0) }
    }

    /// What stands at the top of the window, to come back to. None is the cover.
    pub fn place(&self) -> Option<Place> {
        let (page, part, at) = self.imp().held.get();
        let plan = self.plan();
        let size = plan.sizes.get(page)?.1;
        let y = part * size - at / self.scale().max(0.01);
        if page == 0 && (self.imp().is_book.get() || y < 8.0) {
            return None;
        }
        if !self.imp().is_book.get() {
            return Some(Place { block: page as u32, offset: y.max(0.0) as u32 });
        }
        let first = *plan.places.get(page)?;
        let Some(text) = self.text(page).filter(|_| y > 60.0) else { return Some(first) };
        // The line at the top of the window, and after the last one the next page
        let line = text.places.iter().position(|r| r[2] > 0.0 && f64::from(r[1] + r[3] * 0.5) >= y);
        line.and_then(|n| text.place(n)).or_else(|| plan.places.get(page + 1).copied()).or(Some(first))
    }

    fn letter_of(&self, text: &PageText, page: usize, place: Place, is_hit: bool) -> Option<usize> {
        if self.imp().is_book.get() {
            return text.letter_at(place);
        }
        (is_hit && place.block as usize == page).then(|| text.letter_at(place)).flatten()
    }

    /// Goes there. What was found comes to the upper third, a place to the top of the window.
    pub async fn reveal(&self, goal: Goal) {
        let plan = self.plan();
        let own = self.imp();
        let (page, place, is_hit) = match goal {
            Goal::Page(page) => return self.stand(page, 0.0, -GAP),
            Goal::Place(place) => (plan.page_of(place), place, false),
            Goal::Hit(place) => (plan.page_of(place), place, true),
        };
        let is_first = plan.places.get(page) == Some(&place) || place == COVER;
        if !is_hit && (is_first || !own.is_book.get()) {
            return self.stand(page, if own.is_book.get() { 0.0 } else { f64::from(place.offset) }, -GAP);
        }
        let Some(doc) = own.doc.borrow().clone() else { return };
        let text = doc.text(page).await;
        let y = self.letter_of(&text, page, place, true).and_then(|n| text.places.get(n)).map_or(0.0, |r| f64::from(r[1]));
        self.stand(page, y, if is_hit { -f64::from(self.height()) * 0.3 } else { -6.0 });
    }

    /// `y` is in the page at 100%, `more` in points of the window.
    fn stand(&self, page: usize, y: f64, more: f64) {
        let own = self.imp();
        own.glide.take();
        let size = own.plan.borrow().sizes.get(page).map_or(1.0, |s| s.1);
        own.held.set((page, y / size, -more));
        if self.width() > 1 {
            self.arrange();
        }
    }

    fn glide_to(&self, to: f64) {
        let down = self.down();
        let to = to.clamp(0.0, (down.upper() - down.page_size()).max(0.0));
        if !self.settings().is_gtk_enable_animations() {
            return down.set_value(to);
        }
        let now = self.frame_clock().map_or(0, |c| c.frame_time());
        let is_new = self.imp().glide.replace(Some(Glide { from: down.value(), to, begun: now })).is_none();
        if is_new {
            self.add_tick_callback(|own, clock| {
                let Some((from, to, begun)) = own.imp().glide.borrow().as_ref().map(|g| (g.from, g.to, g.begun)) else { return glib::ControlFlow::Break };
                let part = ((clock.frame_time() - begun) as f64 / 1e6 / MOVE).clamp(0.0, 1.0);
                let ended = part >= 1.0;
                if ended {
                    own.imp().glide.take();
                }
                own.down().set_value(from + (to - from) * (1.0 - (1.0 - part).powi(3)));
                if ended { glib::ControlFlow::Break } else { glib::ControlFlow::Continue }
            });
        }
    }

    /// Where the window will be when it stops moving.
    fn goal(&self) -> f64 {
        self.imp().glide.borrow().as_ref().map_or(self.down().value(), |g| g.to)
    }

    /// To the beginning of the next or the previous page.
    pub fn turn(&self, forward: bool) {
        let at = self.goal() + GAP;
        let page = self.page_at(at + 2.0);
        let begins = (self.top(page) - at).abs() < 3.0 || self.top(page) > at;
        let to = match forward {
            true if begins && self.top(page) > at + 3.0 => page,
            true => page + 1,
            false if begins => page.saturating_sub(1),
            false => page,
        };
        self.glide_to(if to >= self.count() { f64::MAX } else { self.top(to) - GAP });
    }

    pub fn by_screen(&self, forward: bool) {
        let by = (f64::from(self.height()) - 48.0).max(60.0);
        self.glide_to(self.goal() + if forward { by } else { -by });
    }

    pub fn by_line(&self, forward: bool) {
        self.glide_to(self.goal() + if forward { 60.0 } else { -60.0 });
    }

    pub fn to_end(&self, last: bool) {
        self.imp().glide.take();
        let down = self.down();
        down.set_value(if last { down.upper() } else { 0.0 });
    }

    // ── Zoom ──

    /// `at` stays in its place in the window.
    fn zoom_to(&self, fit: Fit, at: (f64, f64)) {
        let own = self.imp();
        own.glide.take();
        self.hold(at.1);
        let (across, old) = (self.across(), self.scale());
        let x = across.value() + at.0 - self.whole().0 / 2.0;
        own.fit.set(fit);
        self.arrange();
        let by = self.scale() / old;
        across.set_value(x * by + self.whole().0 / 2.0 - at.0);
        // The same page stays at the top when the next change comes from the window
        self.hold(0.0);
    }

    pub fn set_fit(&self, fit: Fit) {
        // From its beginning on, a whole page shows itself
        let page = self.page();
        self.zoom_to(fit, (f64::from(self.width()) / 2.0, 0.0));
        if fit == Fit::Page {
            self.stand(page, 0.0, -GAP);
        }
    }

    fn middle(&self) -> (f64, f64) {
        (f64::from(self.width()) / 2.0, f64::from(self.height()) / 2.0)
    }

    fn zoom_by(&self, by: f64, at: (f64, f64)) {
        self.zoom_to(Fit::Exact((self.scale() * by).clamp(LEAST, MOST)), at);
    }

    pub fn step(&self, larger: bool) {
        let now = self.scale();
        let next = if larger { STEPS.into_iter().find(|s| *s > now + 0.01) } else { STEPS.into_iter().rev().find(|s| *s < now - 0.01) };
        self.zoom_to(Fit::Exact(next.unwrap_or(if larger { MOST } else { LEAST })), self.middle());
    }

    // ── What is found and marked ──

    pub fn show_found(&self, words: Arc<[char]>, now: Option<Place>) {
        self.imp().words.replace(words);
        self.imp().found.set(now);
        self.queue_draw();
    }

    fn marked_on(&self, page: usize, letters: usize) -> Option<Range<usize>> {
        let (a, b) = self.imp().marked.get()?;
        let (from, to) = (a.min(b), a.max(b));
        if page < from.0 || page > to.0 {
            return None;
        }
        let part = (if page == from.0 { from.1 } else { 0 })..(if page == to.0 { to.1 } else { letters });
        (part.start < part.end).then_some(part)
    }

    pub fn has_marked(&self) -> bool {
        self.imp().marked.get().is_some_and(|(a, b)| a != b)
    }

    pub fn unmark(&self) {
        self.imp().marked.set(None);
        self.queue_draw();
    }

    /// The marked text, from all its pages.
    pub async fn marked_text(&self) -> String {
        let (Some((a, b)), Some(doc)) = (self.imp().marked.get(), self.imp().doc.borrow().clone()) else { return String::new() };
        let mut all = String::new();
        for page in a.0.min(b.0)..=a.0.max(b.0) {
            let text = doc.text(page).await;
            if let Some(part) = self.marked_on(page, text.letters.len()) {
                all += &text.text(part);
            }
        }
        all.trim_end_matches('\n').to_string()
    }

    /// The page under a point of the window, and the point in the page at 100%.
    fn point(&self, x: f64, y: f64) -> (usize, f32, f32) {
        let page = self.page_at(self.down().value() + y);
        let (left, top, ..) = self.place_of(page);
        (page, ((x - left) / self.scale()) as f32, ((y - top) / self.scale()) as f32)
    }

    fn spot(&self, x: f64, y: f64) -> Option<Spot> {
        let (page, x, y) = self.point(x, y);
        Some((page, self.text(page)?.nearest(x, y)))
    }

    fn show_pointer(&self) {
        let (x, y) = self.imp().pointer.get();
        let (page, left, top) = self.point(x, y);
        let has = |what: &dyn Fn(&PageText) -> bool| self.text(page).is_some_and(|t| what(&t));
        let name = if has(&|t| t.link(left, top).is_some()) {
            Some("pointer")
        } else if self.imp().is_dragging.get() || has(&|t| t.has(left, top)) {
            Some("text")
        } else {
            None
        };
        self.set_cursor_from_name(name);
    }

    fn watch(&self) {
        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(|motion, x, y| {
            if let Some(own) = motion.widget().and_downcast::<Sheets>() {
                own.imp().pointer.set((x, y));
                own.show_pointer();
            }
        });
        self.add_controller(motion);

        let wheel = gtk::EventControllerScroll::builder().flags(gtk::EventControllerScrollFlags::VERTICAL).propagation_phase(gtk::PropagationPhase::Capture).build();
        wheel.connect_scroll(|wheel, _, by| {
            let Some(own) = wheel.widget().and_downcast::<Sheets>() else { return glib::Propagation::Proceed };
            let keys = wheel.current_event_state();
            if !keys.contains(gdk::ModifierType::CONTROL_MASK) {
                // A touchpad moves the pages itself. A notch of a wheel would be a jump.
                if wheel.unit() == gdk::ScrollUnit::Wheel && !keys.contains(gdk::ModifierType::SHIFT_MASK) {
                    own.glide_to(own.goal() + by * f64::from(own.height()).powf(2.0 / 3.0));
                    return glib::Propagation::Stop;
                }
                own.imp().glide.take();
                return glib::Propagation::Proceed;
            }
            // A notch of a wheel is one, a touchpad gives many small parts
            let by = if wheel.unit() == gdk::ScrollUnit::Wheel { by * 0.12 } else { by * 0.01 };
            own.zoom_by((-by).clamp(-0.5, 0.5).exp(), own.imp().pointer.get());
            glib::Propagation::Stop
        });
        self.add_controller(wheel);

        let pinch = gtk::GestureZoom::new();
        let start = Cell::new(1.0);
        pinch.connect_begin(|pinch, _| {
            pinch.set_state(gtk::EventSequenceState::Claimed);
        });
        pinch.connect_scale_changed(move |pinch, by| {
            let Some(own) = pinch.widget().and_downcast::<Sheets>() else { return };
            if by == 1.0 {
                start.set(1.0);
            }
            let step = by / start.replace(by);
            own.zoom_by(step, pinch.bounding_box_center().unwrap_or(own.imp().pointer.get()));
        });
        self.add_controller(pinch);

        let click = gtk::GestureClick::builder().button(gdk::BUTTON_PRIMARY).build();
        click.connect_pressed(|click, times, x, y| {
            let Some(own) = click.widget().and_downcast::<Sheets>() else { return };
            own.grab_focus();
            own.imp().glide.take();
            if times == 1 && !click.current_event_state().contains(gdk::ModifierType::SHIFT_MASK) {
                own.unmark();
            }
            if times == 2
                && let Some((page, letter)) = own.spot(x, y)
                && let Some(text) = own.text(page)
            {
                let word = text.word(letter.min(text.letters.len().saturating_sub(1)));
                own.imp().marked.set(Some(((page, word.start), (page, word.end))));
                own.queue_draw();
            }
        });
        click.connect_released(|click, times, x, y| {
            let Some(own) = click.widget().and_downcast::<Sheets>().filter(|o| times == 1 && !o.has_marked()) else { return };
            let (page, left, top) = own.point(x, y);
            if let (Some((target, words)), Some(run)) = (own.text(page).and_then(|t| t.link(left, top)), own.imp().followed.get()) {
                run(target, words);
            }
        });
        self.add_controller(click);

        let drag = gtk::GestureDrag::builder().button(gdk::BUTTON_PRIMARY).build();
        drag.connect_drag_begin(|drag, x, y| {
            let Some(own) = drag.widget().and_downcast::<Sheets>() else { return };
            // A finger moves the pages
            if drag.device().is_some_and(|d| d.source() == gdk::InputSource::Touchscreen) {
                drag.set_state(gtk::EventSequenceState::Denied);
                return;
            }
            // With Shift the other end stays
            let to = own.spot(x, y);
            let keeps = drag.current_event_state().contains(gdk::ModifierType::SHIFT_MASK);
            let from = own.imp().marked.get().filter(|_| keeps).map(|m| m.0).or(to);
            own.imp().begun.set(from);
        });
        drag.connect_drag_update(|drag, x, y| {
            let (Some(own), Some((from_x, from_y))) = (drag.widget().and_downcast::<Sheets>(), drag.start_point()) else { return };
            if x.abs() + y.abs() < 4.0 && !own.imp().is_dragging.get() {
                return;
            }
            own.imp().pointer.set((from_x + x, from_y + y));
            own.mark_to_pointer();
            if !own.imp().is_dragging.replace(true) {
                own.follow_pointer();
            }
        });
        drag.connect_drag_end(|drag, _, _| {
            if let Some(own) = drag.widget().and_downcast::<Sheets>() {
                own.imp().is_dragging.set(false);
                own.show_pointer();
            }
        });
        self.add_controller(drag);
        self.connect_scale_factor_notify(|own| own.want());
        self.connect_map(|own| own.want());
    }

    fn mark_to_pointer(&self) {
        let (x, y) = self.imp().pointer.get();
        let y = y.clamp(0.0, f64::from(self.height()));
        if let (Some(from), Some(to)) = (self.imp().begun.get(), self.spot(x, y)) {
            self.imp().marked.set(Some((from, to)));
            self.queue_draw();
        }
    }

    /// Text is marked beyond the edge of the window too: the pages move as long as the pointer is outside.
    fn follow_pointer(&self) {
        self.add_tick_callback(|own, _| {
            if !own.imp().is_dragging.get() {
                return glib::ControlFlow::Break;
            }
            let (y, height) = (own.imp().pointer.get().1, f64::from(own.height()));
            let out = if y < 0.0 { y } else { (y - height).max(0.0) };
            if out != 0.0 {
                let down = own.down();
                down.set_value(down.value() + (out * 0.25).clamp(-40.0, 40.0));
                own.mark_to_pointer();
            }
            glib::ControlFlow::Continue
        });
    }
}
