//! An open book: two pages beside each other, and leaves that turn with the keys or follow the mouse.

use super::super::style::{rgba, spawn, task};
use super::Grid;
use super::doc::{Doc, Marks, Plan, Sheet};
use super::gl::{Painter, Value};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::book::Target;
use margib_core::theme::Color;
use std::cell::{Cell, OnceCell, RefCell};
use std::collections::BTreeMap;
use std::f64::consts::PI;
use std::rc::Rc;
use std::time::{Duration, Instant};

/// A narrower window shows one page
const NARROW: i32 = 700;
/// A notch of the wheel turns one leaf, and the rest of its movement none
const WHEEL: Duration = Duration::from_millis(350);
/// Nobody waits for a card that draws fewer pictures in a second
const SLOWEST: f64 = 15.0;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Turning {
    Leaf,
    Slide,
    None,
}

/// A leaf between two places. Its corner is at `x` and `y`, from the top of the spine.
#[derive(Clone, Copy)]
struct Leaf {
    /// The page to the right before the leaf has turned
    from: usize,
    x: f64,
    y: f64,
    /// Where the corner was when it lay
    corner: f64,
}

#[derive(Clone, Copy)]
struct Run {
    start: Leaf,
    end: (f64, f64),
    arc: bool,
    begun: i64,
    seconds: f64,
    frames: u32,
}

#[derive(Clone, Copy)]
struct Drag {
    leaf: Leaf,
    forward: bool,
    start: (f64, f64),
    has_moved: bool,
    last: (f64, Instant),
    speed: f64,
}

/// Where the book is in the window: the spine from the left, the top, and the size of a page.
#[derive(Clone, Copy, Default, PartialEq)]
struct Frame {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[derive(Default)]
struct Live {
    sheet: Option<Sheet>,
    texture: OnceCell<gdk::Texture>,
    work: Option<glib::JoinHandle<()>>,
}

impl Drop for Live {
    fn drop(&mut self) {
        if let Some(work) = self.work.take() {
            work.abort();
        }
    }
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Spread {
        pub(super) doc: RefCell<Option<Rc<Doc>>>,
        pub(super) plan: RefCell<Rc<Plan>>,
        pub(super) paper: Cell<Option<Color>>,
        pub(super) turning: Cell<Option<Turning>>,
        pub(super) wants_two: Cell<bool>,
        pub(super) frame: Cell<Frame>,
        pub(super) grid: Cell<Grid>,
        /// The page to the right, or the only one
        pub(super) now: Cell<usize>,
        pub(super) live: RefCell<BTreeMap<usize, Live>>,
        pub(super) blank: RefCell<Option<Sheet>>,
        pub(super) leaf: Cell<Option<Leaf>>,
        pub(super) run: Cell<Option<Run>>,
        pub(super) drag: Cell<Option<Drag>>,
        pub(super) wheel: Cell<Option<Instant>>,
        pub(super) area: OnceCell<gtk::GLArea>,
        pub(super) painter: RefCell<Option<Painter>>,
        /// The graphics card cannot draw the book, or not fast enough to roll a leaf
        pub(super) has_failed: Cell<bool>,
        /// How many leaves one after another moved in jumps. The first one may, because it also prepares the drawing.
        pub(super) slow: Cell<u32>,
        pub(super) marks: RefCell<Option<Marks>>,
        pub(super) moved: OnceCell<Box<dyn Fn()>>,
        pub(super) followed: OnceCell<Box<dyn Fn(Target, String)>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Spread {
        const NAME: &'static str = "MarGibSpread";
        type Type = super::Spread;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("spread");
            class.set_accessible_role(gtk::AccessibleRole::Document);
        }
    }

    impl ObjectImpl for Spread {
        fn constructed(&self) {
            self.parent_constructed();
            self.obj().watch();
        }

        fn dispose(&self) {
            if let Some(area) = self.area.get() {
                area.unparent();
            }
        }
    }

    impl WidgetImpl for Spread {
        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            let grid = Grid::of(&*self.obj());
            self.grid.set(grid);
            if let Some(area) = self.area.get() {
                // The picture of the card has a whole number of points for one of the window, two at 150%. So that none of
                // them are mixed, it is as large as the screen needs and is drawn smaller.
                let by = grid.density / f64::from(area.scale_factor());
                let (left, top) = self.obj().corner();
                let long = |n: i32, from: f64| ((f64::from(n) - from) * by).ceil() as i32;
                let place = gsk::Transform::new().translate(&graphene::Point::new(left as f32, top as f32)).scale((1.0 / by) as f32, (1.0 / by) as f32);
                area.allocate(long(width, left), long(height, top), baseline, Some(place));
            }
            self.obj().arrange();
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            match self.area.get().filter(|_| !self.has_failed.get()) {
                Some(area) => self.obj().snapshot_child(area, snapshot),
                None => self.obj().draw_plain(snapshot),
            }
        }
    }
}

glib::wrapper! {
    pub struct Spread(ObjectSubclass<imp::Spread>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

fn ease(t: f64) -> f64 {
    if t < 0.5 { 4.0 * t * t * t } else { 1.0 - (-2.0 * t + 2.0).powi(3) / 2.0 }
}

impl Spread {
    pub fn new(doc: &Rc<Doc>, two: bool, turning: Turning) -> Spread {
        let own: Spread =
            glib::Object::builder().property("focusable", true).property("hexpand", true).property("vexpand", true).property("overflow", gtk::Overflow::Hidden).build();
        let imp = own.imp();
        imp.doc.replace(Some(doc.clone()));
        imp.wants_two.set(two);
        imp.turning.set(Some(turning));
        let area = gtk::GLArea::builder().can_target(false).build();
        let weak = own.downgrade();
        area.connect_realize(move |area| {
            let Some(own) = weak.upgrade() else { return };
            area.make_current();
            let painter = area.context().filter(|_| area.error().is_none()).and_then(|context| Painter::new(&context));
            own.imp().has_failed.set(painter.is_none());
            own.imp().painter.replace(painter);
        });
        let weak = own.downgrade();
        area.connect_unrealize(move |area| {
            area.make_current();
            if let Some(painter) = weak.upgrade().and_then(|o| o.imp().painter.take()).filter(|_| area.error().is_none()) {
                painter.free();
            }
        });
        let weak = own.downgrade();
        area.connect_render(move |area, _| {
            if let Some(own) = weak.upgrade() {
                own.paint(area);
            }
            glib::Propagation::Stop
        });
        area.set_parent(&own);
        let _ = imp.area.set(area);
        own
    }

    pub fn connect_moved(&self, run: impl Fn() + 'static) {
        let _ = self.imp().moved.set(Box::new(run));
    }

    /// A link was clicked, and these are its words.
    pub fn connect_followed(&self, run: impl Fn(Target, String) + 'static) {
        let _ = self.imp().followed.set(Box::new(run));
    }

    pub fn show_found(&self, marks: Option<Marks>) {
        if *self.imp().marks.borrow() != marks {
            self.imp().marks.replace(marks);
            self.redraw_pages();
        }
    }

    pub fn set_plan(&self, plan: &Rc<Plan>, paper: Color) {
        let own = self.imp();
        own.plan.replace(plan.clone());
        own.paper.set(Some(paper));
        own.blank.take();
        own.run.take();
        own.leaf.take();
        // What was drawn stays on the screen until the new one is there
        self.redraw_pages();
        self.queue_allocate();
    }

    pub fn set_turning(&self, turning: Turning) {
        self.imp().turning.set(Some(turning));
    }

    pub fn set_two(&self, two: bool) {
        self.imp().wants_two.set(two);
        let page = self.page();
        self.queue_allocate();
        self.go(page);
    }

    // ── Where the book is ──

    pub fn is_two(&self) -> bool {
        self.imp().wants_two.get() && self.width() >= NARROW
    }

    fn step(&self) -> usize {
        if self.is_two() { 2 } else { 1 }
    }

    fn count(&self) -> usize {
        self.imp().plan.borrow().sizes.len()
    }

    /// The largest number of the page to the right; that page can be missing.
    fn last(&self) -> usize {
        let last = self.count().saturating_sub(1);
        if self.is_two() { last.next_multiple_of(2) } else { last }
    }

    /// The first page that is seen.
    pub fn page(&self) -> usize {
        let now = self.imp().now.get();
        if self.is_two() && now > 0 { now - 1 } else { now }
    }

    /// The last page that is seen.
    pub fn end_page(&self) -> usize {
        self.imp().now.get().min(self.count().saturating_sub(1))
    }

    fn arrange(&self) {
        let (width, height) = (f64::from(self.width()), f64::from(self.height()));
        if width < 2.0 || height < 2.0 {
            return;
        }
        let two = self.is_two();
        let (wide, high) = self.imp().plan.borrow().sizes.first().copied().unwrap_or((520.0, 780.0));
        let by = ((width - 56.0) / if two { 2.0 } else { 1.0 } / wide).min((height - 40.0) / high).max(0.05);
        // A page has as many points on the screen as its picture, which begins with the width. One row more or less, and
        // the card would mix rows: small letters lose their thin parts.
        let grid = self.imp().grid.get();
        let point = grid.density;
        let drawn = (wide * by * point).floor();
        let (wide, high) = (drawn / point, (high * (drawn / wide)).round() / point);
        let (x, y) = grid.whole(if two { width / 2.0 } else { (width - wide) / 2.0 }, (height - high) / 2.0);
        let frame = Frame { x, y, width: wide, height: high };
        let old = self.imp().frame.replace(frame);
        let now = self.right_of(self.imp().now.get());
        self.imp().now.set(now);
        if old.width != frame.width {
            self.redraw_pages();
        }
        self.want();
        if old != frame {
            let own = self.downgrade();
            glib::idle_add_local_once(move || own.upgrade().iter().for_each(|o| o.tell()));
        }
    }

    /// The first point of the screen that belongs to the widget, at 125% and 150% a part of a point to the left.
    fn corner(&self) -> (f64, f64) {
        let grid = self.imp().grid.get();
        let first = |from: f64| (from * grid.density).floor() / grid.density - from;
        (first(grid.left), first(grid.top))
    }

    /// The pair in which a page is.
    fn right_of(&self, page: usize) -> usize {
        (if self.is_two() { page.next_multiple_of(2) } else { page }).min(self.last())
    }

    fn tell(&self) {
        if let Some(run) = self.imp().moved.get() {
            run();
        }
    }

    // ── Pages that are kept ──

    fn redraw_pages(&self) {
        for live in self.imp().live.borrow_mut().values_mut() {
            if let Some(work) = live.work.take() {
                work.abort();
            }
        }
        self.want();
    }

    /// Draws what is seen, and what is behind the next leaf in both directions. The rest is given back.
    fn want(&self) {
        let own = self.imp();
        let frame = own.frame.get();
        if frame.width < 1.0 || self.count() == 0 {
            return;
        }
        let width = (frame.width * own.grid.get().density).round() as i32;
        let (now, turned) = (own.now.get(), own.leaf.get().map_or(own.now.get(), |l| l.from));
        let (low, high) = (now.min(turned), now.max(turned));
        let pages = [now, now.wrapping_sub(1), now + 1, now + 2, now.wrapping_sub(2), now.wrapping_sub(3)];
        let mut live = own.live.borrow_mut();
        live.retain(|page, _| *page + 3 >= low && *page <= high + 3);
        for page in pages.into_iter().filter(|p| *p < self.count()) {
            let kept = live.entry(page).or_default();
            if kept.work.is_some() {
                continue;
            }
            let (weak, doc, marks) = (self.downgrade(), own.doc.borrow().clone(), own.marks.borrow().clone());
            kept.work = Some(task(async move {
                let Some(doc) = doc else { return };
                let sheet = doc.sheet(page, width, marks).await;
                if let (Some(own), Some(sheet)) = (weak.upgrade(), sheet) {
                    if let Some(live) = own.imp().live.borrow_mut().get_mut(&page) {
                        live.sheet = Some(sheet);
                        live.texture.take();
                    }
                    own.show_leaf();
                }
            }));
        }
    }

    /// Whether the pages that are seen with this one to the right are drawn.
    fn is_ready(&self, right: usize) -> bool {
        let live = self.imp().live.borrow();
        ((right + 1).saturating_sub(self.step())..=right).filter(|p| *p < self.count()).all(|p| live.get(&p).is_some_and(|l| l.sheet.is_some()))
    }

    fn sheet(&self, page: Option<usize>) -> Sheet {
        let found = page.and_then(|p| self.imp().live.borrow().get(&p).and_then(|l| l.sheet.clone()));
        found.unwrap_or_else(|| {
            let paper = self.imp().paper.get().unwrap_or(Color::hex(0xffffff));
            let blank = || Sheet { width: 1, height: 1, bytes: glib::Bytes::from(&[paper.b, paper.g, paper.r, 255]) };
            self.imp().blank.borrow_mut().get_or_insert_with(blank).clone()
        })
    }

    /// The leaf that is on its way, when there is a page behind it.
    fn leaf(&self) -> Option<Leaf> {
        self.imp().leaf.get().filter(|l| l.from + self.step() <= self.last())
    }

    /// Left and right below, then the front and the back of the leaf.
    fn pages(&self) -> [Option<usize>; 4] {
        let two = self.is_two();
        let Some(leaf) = self.leaf() else {
            let now = self.imp().now.get();
            return [now.checked_sub(1).filter(|_| two), Some(now), Some(now), None];
        };
        let from = leaf.from;
        [from.checked_sub(1).filter(|_| two), Some(from + self.step()), Some(from), two.then_some(from + 1)]
    }

    // ── Drawing ──

    fn kind(&self) -> Turning {
        let chosen = self.imp().turning.get().unwrap_or(Turning::Leaf);
        if chosen == Turning::Leaf && (self.imp().slow.get() > 2 || self.imp().has_failed.get()) { Turning::Slide } else { chosen }
    }

    fn paint(&self, area: &gtk::GLArea) {
        let own = self.imp();
        let mut painter = own.painter.borrow_mut();
        let Some(painter) = painter.as_mut() else { return };
        let (frame, two) = (own.frame.get(), self.is_two());
        let (density, (left, top)) = (own.grid.get().density, self.corner());
        let sheets = self.pages().map(|page| self.sheet(page));
        let leaf = self.leaf();
        let first = leaf.map_or(own.now.get(), |l| l.from);
        let part = first as f64 / self.last().max(1) as f64;
        let paper = own.paper.get().unwrap_or(Color::hex(0xffffff));
        let mut values = vec![
            ("origin", Value::Two(frame.x - left, frame.y - top)),
            ("height", Value::One(f64::from(area.height() * area.scale_factor()))),
            ("density", Value::One(density)),
            ("page", Value::Two(frame.width, frame.height)),
            ("is_single", Value::Whole(i32::from(!two))),
            ("has_left", Value::Whole(i32::from(first > 0))),
            ("stack", Value::Two(if first > 0 { 2.0 + 7.0 * part } else { 0.0 }, if first < self.last() { 2.0 + 7.0 * (1.0 - part) } else { 0.0 })),
            ("paper", Value::Three([paper.r, paper.g, paper.b].map(|c| f64::from(c) / 255.0))),
            (
                "mode",
                Value::Whole(if leaf.is_none() {
                    0
                } else if self.kind() == Turning::Leaf {
                    1
                } else {
                    2
                }),
            ),
        ];
        if let Some(leaf) = leaf {
            let (wide, high) = (frame.width, frame.height);
            let turned = ((wide - leaf.x) / (2.0 * wide)).clamp(0.0, 1.0);
            let radius = (wide * 0.115 * (turned * 5.0).min(1.0) * ((1.0 - turned) * 3.2).min(1.0)).max(0.6);
            let (aside, down) = (wide - leaf.x, leaf.corner - leaf.y);
            let length = aside.hypot(down).max(1.0);
            let mut angle = down.atan2(aside.max(1.0));
            // A steeper leaf would come off the spine
            let mut limit = PI / 5.0;
            let need = |angle: f64| if angle > 0.0 { high * angle.sin() } else { 0.0 };
            let stand = |angle: f64| wide * angle.cos() + leaf.corner * angle.sin() - (length + PI * radius) / 2.0;
            for _ in 0..6 {
                angle = angle.clamp(-limit, limit);
                if stand(angle) >= need(angle) || stand(angle) < 0.0 {
                    break;
                }
                limit *= 0.7;
            }
            values.extend([
                ("normal", Value::Two(angle.cos(), angle.sin())),
                ("stand", Value::One(stand(angle).max(need(angle) - PI * radius / 2.0))),
                ("radius", Value::One(radius)),
                ("turned", Value::One(turned)),
            ]);
        }
        if painter.draw(sheets.each_ref(), &values) {
            self.send_next();
        }
    }

    /// Sends the pages that may come next to the card, one at a time and without a new picture of the window.
    fn send_next(&self) {
        let own = self.downgrade();
        let next = move || {
            let Some(own) = own.upgrade() else { return };
            let imp = own.imp();
            let now = imp.now.get();
            let next: Vec<Sheet> = {
                let live = imp.live.borrow();
                [now + 1, now + 2, now.wrapping_sub(2), now.wrapping_sub(3), now.wrapping_sub(1)].iter().filter_map(|p| live.get(p)?.sheet.clone()).collect()
            };
            let Some(area) = imp.area.get().filter(|a| a.is_realized()) else { return };
            area.make_current();
            let has_sent = imp.painter.borrow_mut().as_mut().filter(|_| area.error().is_none()).is_some_and(|p| p.prepare(&next));
            if has_sent {
                own.send_next();
            }
        };
        glib::idle_add_local_once(next);
    }

    /// Without a graphics card: the same pages, and they only slide.
    fn draw_plain(&self, snapshot: &gtk::Snapshot) {
        let frame = self.imp().frame.get();
        let two = self.is_two();
        let wide = if two { 2.0 * frame.width } else { frame.width };
        let book = graphene::Rect::new((frame.x - if two { frame.width } else { 0.0 }) as f32, frame.y as f32, wide as f32, frame.height as f32);
        snapshot.append_outset_shadow(&gsk::RoundedRect::from_rect(book, 0.0), &gdk::RGBA::new(0.0, 0.0, 0.0, 0.3), 0.0, 2.0, 0.0, 14.0);
        snapshot.append_color(&rgba(self.imp().paper.get().unwrap_or(Color::hex(0xffffff))), &book);
        let [left, right, front, back] = self.pages();
        let turned = self.leaf().map_or(0.0, |l| ((frame.width - l.x) / (2.0 * frame.width)).clamp(0.0, 1.0));
        let order = match (self.leaf().is_some(), two) {
            (false, true) => vec![left, right],
            (false, false) => vec![right],
            (true, true) => vec![left, front, back, right],
            (true, false) => vec![front, right],
        };
        snapshot.push_clip(&book);
        for (n, page) in order.into_iter().enumerate() {
            let live = self.imp().live.borrow();
            let Some((live, sheet)) = page.and_then(|p| live.get(&p)).and_then(|l| Some((l, l.sheet.as_ref()?))) else { continue };
            let x = f64::from(book.x()) + n as f64 * frame.width - turned * wide;
            snapshot.append_texture(live.texture.get_or_init(|| sheet.texture()), &graphene::Rect::new(x as f32, book.y(), frame.width as f32, book.height()));
        }
        snapshot.pop();
    }

    fn show_leaf(&self) {
        match self.imp().area.get().filter(|_| !self.imp().has_failed.get()) {
            Some(area) => area.queue_render(),
            None => self.queue_draw(),
        }
    }

    // ── Turning ──

    /// Opens the book at a page, without a leaf.
    pub fn go(&self, page: usize) {
        let own = self.imp();
        own.run.take();
        own.leaf.take();
        own.now.set(self.right_of(page));
        self.want();
        self.show_leaf();
        self.tell();
    }

    /// A held key turns pages faster than leaves come down. Then only the pages change.
    pub fn turn(&self, forward: bool, is_held: bool) {
        let own = self.imp();
        let (now, step) = (own.now.get(), self.step());
        if own.drag.get().is_some() || (if forward { now + step > self.last() } else { now < step }) {
            return;
        }
        let to = if forward { now + step } else { now - step };
        if is_held && !self.is_ready(to) {
            // The next one comes at once, and nobody sees pages without text
            return;
        }
        // The next key does not wait until the leaf has come down: the next leaf goes up at once
        let moves = self.settings().is_gtk_enable_animations() && self.kind() != Turning::None;
        if is_held || !moves {
            return self.go(to);
        }
        let Frame { width, height, .. } = own.frame.get();
        let corner = height * 0.9;
        let leaf = Leaf { from: if forward { now } else { to }, x: if forward { width } else { -width }, y: corner, corner };
        self.settle(leaf, forward, true, if self.kind() == Turning::Slide { 0.26 } else { 0.62 });
    }

    /// The leaf comes down on one of the sides.
    fn settle(&self, leaf: Leaf, forward: bool, arc: bool, seconds: f64) {
        let own = self.imp();
        let width = own.frame.get().width;
        own.now.set(if forward { leaf.from + self.step() } else { leaf.from });
        own.leaf.set(Some(leaf));
        let begun = self.frame_clock().map_or(0, |c| c.frame_time());
        own.run.set(Some(Run { start: leaf, end: (if forward { -width } else { width }, leaf.corner), arc, begun, seconds, frames: 0 }));
        self.want();
        self.tell();
        self.add_tick_callback(move |own, clock| {
            let imp = own.imp();
            let Some(mut run) = imp.run.get().filter(|r| r.begun == begun) else { return glib::ControlFlow::Break };
            let passed = (clock.frame_time() - run.begun) as f64 / 1e6;
            let part = (passed / run.seconds).clamp(0.0, 1.0);
            if part >= 1.0 {
                imp.run.take();
                imp.leaf.take();
                if own.kind() == Turning::Leaf {
                    imp.slow.set(if f64::from(run.frames) < SLOWEST * passed { imp.slow.get() + 1 } else { 0 });
                }
                own.want();
                own.show_leaf();
                return glib::ControlFlow::Break;
            }
            run.frames += 1;
            let by = ease(part);
            let mut leaf = run.start;
            leaf.x += (run.end.0 - leaf.x) * by;
            leaf.y += (run.end.1 - leaf.y) * by;
            if run.arc {
                leaf.y -= (PI * by).sin() * imp.frame.get().height * 0.16;
            }
            imp.leaf.set(Some(leaf));
            imp.run.set(Some(run));
            own.show_leaf();
            glib::ControlFlow::Continue
        });
    }

    fn watch(&self) {
        let drag = gtk::GestureDrag::builder().button(gdk::BUTTON_PRIMARY).build();
        drag.connect_drag_begin(|drag, x, y| {
            if let Some(own) = drag.widget().and_downcast::<Spread>() {
                own.grab_focus();
                own.take(x, y);
            }
        });
        drag.connect_drag_update(|drag, x, y| {
            if let Some(own) = drag.widget().and_downcast::<Spread>() {
                own.pull(x, y);
            }
        });
        drag.connect_drag_end(|drag, _, _| {
            if let Some(own) = drag.widget().and_downcast::<Spread>() {
                own.release();
            }
        });
        self.add_controller(drag);

        let wheel = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::BOTH_AXES);
        wheel.connect_scroll(|wheel, x, y| {
            let Some(own) = wheel.widget().and_downcast::<Spread>() else { return glib::Propagation::Proceed };
            let by = if x.abs() > y.abs() { x } else { y };
            let least = if wheel.unit() == gdk::ScrollUnit::Wheel { 0.1 } else { 4.0 };
            if by.abs() >= least && own.imp().wheel.get().is_none_or(|w| w.elapsed() > WHEEL) {
                own.imp().wheel.set(Some(Instant::now()));
                own.turn(by > 0.0, false);
            }
            glib::Propagation::Stop
        });
        self.add_controller(wheel);

        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(|motion, x, y| {
            let Some(own) = motion.widget().and_downcast::<Spread>().filter(|o| o.imp().drag.get().is_none()) else { return };
            let frame = own.imp().frame.get();
            let (x, y) = (x - frame.x, y - frame.y);
            let is_edge = y > 0.0 && y < frame.height && x.abs() < frame.width && x.abs() > frame.width * 0.82;
            own.set_cursor_from_name(is_edge.then_some("grab"));
        });
        self.add_controller(motion);
        self.connect_scale_factor_notify(|own| own.queue_allocate());
    }

    fn take(&self, x: f64, y: f64) {
        let own = self.imp();
        let (frame, step, now) = (own.frame.get(), self.step(), own.now.get());
        if own.run.get().is_some() {
            return;
        }
        let (x, y) = (x - frame.x, y - frame.y);
        let forward = if step == 2 { x > 0.0 } else { x > frame.width * 0.35 };
        if if forward { now + step > self.last() } else { now < step } {
            return;
        }
        let corner = if y > frame.height / 2.0 { frame.height } else { 0.0 };
        let leaf = Leaf { from: if forward { now } else { now - step }, x: if forward { frame.width } else { -frame.width }, y: corner, corner };
        own.drag.set(Some(Drag { leaf, forward, start: (x, y), has_moved: false, last: (0.0, Instant::now()), speed: 0.0 }));
    }

    /// The leaf follows the mouse, which has gone `x` and `y` from where it began.
    fn pull(&self, x: f64, y: f64) {
        let own = self.imp();
        let Some(mut drag) = own.drag.get() else { return };
        drag.has_moved |= x.abs() > 4.0;
        if drag.has_moved && self.kind() != Turning::None {
            let Frame { width, height, .. } = own.frame.get();
            let (reach, begun) = (1.9 * width, drag.start.0);
            let place = if drag.forward { width + x * reach / (begun + width * 0.9).max(1.0) } else { -width + x * reach / (width * 0.9 - begun).max(1.0) };
            drag.leaf.x = place.clamp(-width, width);
            let lift = (height * 0.12).min((drag.leaf.x - if drag.forward { width } else { -width }).abs() * 0.15);
            drag.leaf.y = drag.leaf.corner + y * 0.8 - if drag.leaf.corner > 0.0 { lift } else { -lift };
            let passed = drag.last.1.elapsed().as_secs_f64().max(0.001);
            drag.speed = (x - drag.last.0) / passed;
            drag.last = (x, Instant::now());
            own.leaf.set(Some(drag.leaf));
            self.set_cursor_from_name(Some("grabbing"));
            self.show_leaf();
        }
        own.drag.set(Some(drag));
    }

    /// Before the middle the leaf goes back, unless it was thrown.
    fn release(&self) {
        let Some(drag) = self.imp().drag.take() else { return };
        self.set_cursor_from_name(None);
        if !drag.has_moved || self.kind() == Turning::None {
            self.imp().leaf.take();
            return self.click(drag);
        }
        let speed = if drag.last.1.elapsed() < Duration::from_millis(80) { drag.speed } else { 0.0 };
        let forward = if speed.abs() > 600.0 { speed < 0.0 } else { drag.leaf.x < 0.0 };
        self.settle(drag.leaf, forward, false, 0.42);
    }

    /// A click follows a link, or turns the page.
    fn click(&self, drag: Drag) {
        let own = self.imp();
        let (frame, (x, y)) = (own.frame.get(), drag.start);
        let page = if x < 0.0 { own.now.get().checked_sub(1) } else { Some(own.now.get()) };
        let wide = own.plan.borrow().sizes.first().map_or(520.0, |s| s.0);
        let (by, left) = (wide / frame.width, if x < 0.0 { x + frame.width } else { x });
        let (weak, doc) = (self.downgrade(), own.doc.borrow().clone());
        spawn(async move {
            let (Some(page), Some(doc)) = (page, doc) else { return };
            let link = doc.text(page).await.link((left * by) as f32, (y * by) as f32);
            let Some(own) = weak.upgrade() else { return };
            match (link, own.imp().followed.get()) {
                (Some((target, words)), Some(run)) => run(target, words),
                _ => own.turn(drag.forward, false),
            }
        });
    }
}
