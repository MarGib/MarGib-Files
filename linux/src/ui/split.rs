//! Two panels next to each other. Each keeps its part of the width whatever happens to the window: they start equal,
//! and stay so until the gap between them is dragged. A double click on the gap makes them equal again. One of them can be
//! folded to a narrow strip in its place, and its part is kept for later.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, gsk};
use std::cell::{Cell, OnceCell};

pub const GAP: i32 = 7;
pub const STRIP: i32 = 36;
pub const HALF: f64 = 0.5;
const FOLDING: f64 = 150_000.0;

mod imp {
    use super::*;

    pub struct Split {
        pub sides: OnceCell<[gtk::Widget; 2]>,
        /// How much of the width the left one gets
        pub part: Cell<f64>,
        pub moved: OnceCell<Box<dyn Fn(f64)>>,
        /// In the place of the folded one
        pub strip: OnceCell<gtk::Widget>,
        pub folded: Cell<Option<usize>>,
        /// The side that folds or comes back, and how far it is: 0 is open, 1 is a strip
        pub moving: Cell<Option<usize>>,
        pub shift: Cell<f64>,
        /// The width of the open one while somebody else takes what the strip leaves
        pub kept: Cell<Option<i32>>,
        /// Asks to fold a side, or none, when the gap is dragged so far
        pub asked: OnceCell<Box<dyn Fn(Option<usize>)>>,
    }

    impl Default for Split {
        fn default() -> Self {
            Split {
                sides: OnceCell::new(),
                part: Cell::new(HALF),
                moved: OnceCell::new(),
                strip: OnceCell::new(),
                folded: Cell::default(),
                moving: Cell::default(),
                shift: Cell::default(),
                kept: Cell::default(),
                asked: OnceCell::new(),
            }
        }
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Split {
        const NAME: &'static str = "MarGibSplit";
        type Type = super::Split;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Split {
        fn dispose(&self) {
            while let Some(child) = self.obj().first_child() {
                child.unparent();
            }
        }
    }

    impl Split {
        /// Where the gap begins. Without the left one the right one gets everything.
        pub fn place(&self, width: i32) -> i32 {
            let Some(sides) = self.sides.get() else { return 0 };
            match self.moving.get() {
                None if !sides[0].get_visible() => -GAP,
                None => self.open_place(width),
                Some(side) => {
                    let strip = if side == 0 { STRIP } else { width - GAP - STRIP };
                    match self.kept.get() {
                        Some(kept) if side == 0 => width - GAP - kept,
                        Some(kept) => kept,
                        None => between(self.open_place(width), strip, self.shift.get()),
                    }
                }
            }
        }

        /// The same with both sides open. None gets narrower than it can be.
        pub fn open_place(&self, width: i32) -> i32 {
            let Some(sides) = self.sides.get() else { return 0 };
            let [left, right] = sides.each_ref().map(|s| s.measure(gtk::Orientation::Horizontal, -1).0);
            let wanted = ((width - GAP) as f64 * self.part.get()).round() as i32;
            wanted.min(width - GAP - right).max(left)
        }
    }

    impl WidgetImpl for Split {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let Some(sides) = self.sides.get() else { return (0, 0, -1, -1) };
            if !sides[0].get_visible() && self.folded.get().is_none() {
                return sides[1].measure(orientation, -1);
            }
            let [mut a, mut b] = sides.each_ref().map(|s| s.measure(orientation, -1));
            if let (Some(side), gtk::Orientation::Horizontal) = (self.folded.get(), orientation) {
                *if side == 0 { &mut a } else { &mut b } = (STRIP, STRIP, -1, -1);
            }
            if orientation == gtk::Orientation::Horizontal { (a.0 + GAP + b.0, a.1 + GAP + b.1, -1, -1) } else { (a.0.max(b.0), a.1.max(b.1), -1, -1) }
        }

        fn size_allocate(&self, width: i32, height: i32, _: i32) {
            let Some([left, right]) = self.sides.get() else { return };
            let place = self.place(width);
            let put = |side: &gtk::Widget, x: i32, wide: i32| {
                side.allocate(wide, height, -1, Some(gsk::Transform::new().translate(&gtk::graphene::Point::new(x as f32, 0.0))));
            };
            let start = place + GAP;
            // While it comes back, a side has its whole width and moves out from under the edge
            let hidden = |n: usize| self.moving.get() == Some(n) && self.folded.get().is_none();
            if left.get_visible() {
                let wide = if hidden(0) { place.max(self.open_place(width)) } else { place };
                put(left, place - wide, wide);
            }
            if right.get_visible() {
                let wide = if hidden(1) { (width - start).max(width - GAP - self.open_place(width)) } else { width - start };
                put(right, start, wide);
            }
            if let Some(strip) = self.strip.get().filter(|s| s.get_visible()) {
                put(strip, if self.folded.get() == Some(0) { 0 } else { width - STRIP }, STRIP);
            }
        }
    }
}

fn between(from: i32, to: i32, shift: f64) -> i32 {
    from + (f64::from(to - from) * shift).round() as i32
}

glib::wrapper! {
    pub struct Split(ObjectSubclass<imp::Split>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Split {
    pub fn new(sides: [gtk::Widget; 2], part: f64) -> Self {
        let split: Split = glib::Object::new();
        for side in &sides {
            side.set_parent(&split);
        }
        let _ = split.imp().sides.set(sides);
        split.imp().part.set(part);

        // Only the gap itself has no child under it
        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(|motion, x, _| {
            let Some(split) = motion.widget().and_downcast::<Split>() else { return };
            split.set_cursor(split.is_gap(x).then(|| gdk::Cursor::from_name("col-resize", None)).flatten().as_ref());
        });
        split.add_controller(motion);

        let double = gtk::GestureClick::new();
        double.connect_pressed(|click, times, x, _| {
            if let Some(split) = click.widget().and_downcast::<Split>().filter(|s| times == 2 && s.is_gap(x)) {
                split.set_part(HALF);
            }
        });
        split.add_controller(double);

        let drag = gtk::GestureDrag::new();
        let first = std::rc::Rc::new(Cell::new(part));
        let begins = first.clone();
        drag.connect_drag_begin(glib::clone!(
            #[weak]
            split,
            move |drag, x, _| {
                if !split.is_gap(x) {
                    drag.set_state(gtk::EventSequenceState::Denied);
                }
                begins.set(split.imp().part.get());
            }
        ));
        drag.connect_drag_update(move |drag, by, _| {
            let Some(split) = drag.widget().and_downcast::<Split>() else { return };
            let (x, _) = drag.start_point().unwrap_or_default();
            let width = split.width() - GAP;
            if width <= 0 || by == 0.0 {
                return;
            }
            let place = x + by - f64::from(GAP) / 2.0;
            if let Some(ask) = split.imp().asked.get() {
                // Half of what a side needs at least is far enough to mean it
                // A folded side cannot be measured, but both are of one kind
                let least = split.imp().sides.get().map_or(0, |s| s.iter().map(|s| s.measure(gtk::Orientation::Horizontal, -1).0).max().unwrap_or(0));
                let enough = f64::from(least) / 2.0;
                let wanted = if place < enough {
                    Some(0)
                } else if f64::from(width) - place < enough {
                    Some(1)
                } else {
                    None
                };
                if wanted != split.folded() {
                    ask(wanted);
                    split.set_part(first.get());
                }
                if wanted.is_some() {
                    return;
                }
            }
            split.set_part(place / f64::from(width));
        });
        split.add_controller(drag);
        split
    }

    /// Tells the new part when it was changed with the mouse.
    pub fn connect_moved(&self, tell: impl Fn(f64) + 'static) {
        let _ = self.imp().moved.set(Box::new(tell));
    }

    /// `ask` hears that a side was dragged away, or back.
    pub fn let_fold(&self, strip: &impl IsA<gtk::Widget>, ask: impl Fn(Option<usize>) + 'static) {
        strip.set_visible(false);
        strip.set_parent(self);
        self.set_overflow(gtk::Overflow::Hidden);
        let _ = self.imp().strip.set(strip.clone().upcast());
        let _ = self.imp().asked.set(Box::new(ask));
    }

    pub fn folded(&self) -> Option<usize> {
        self.imp().folded.get()
    }

    /// Folds one side, or opens the folded one.
    pub fn fold(&self, side: Option<usize>) {
        let own = self.imp();
        let (Some(sides), Some(strip), false) = (own.sides.get(), own.strip.get(), own.folded.get() == side) else { return };
        own.moving.set(side.or(own.folded.get()));
        own.folded.set(side);
        sides.iter().enumerate().for_each(|(n, s)| s.set_visible(side != Some(n)));
        strip.set_visible(side.is_some());
        let target = if side.is_some() { 1.0 } else { 0.0 };
        if !self.is_mapped() || !self.settings().is_gtk_enable_animations() {
            return self.end(target);
        }
        let from = own.shift.get();
        let begun = Cell::new(None);
        self.add_tick_callback(move |split, clock| {
            let own = split.imp();
            // Turned the other way in the middle
            if own.folded.get() != side {
                return glib::ControlFlow::Break;
            }
            let begin = begun.get().unwrap_or(clock.frame_time());
            begun.set(Some(begin));
            let done = ((clock.frame_time() - begin) as f64 / FOLDING).min(1.0);
            if done >= 1.0 {
                split.end(target);
                return glib::ControlFlow::Break;
            }
            own.shift.set(from + (target - from) * (1.0 - (1.0 - done).powi(3)));
            split.queue_resize();
            glib::ControlFlow::Continue
        });
    }

    fn end(&self, target: f64) {
        self.imp().shift.set(target);
        self.imp().moving.set(self.folded());
        self.queue_resize();
    }

    /// How wide the open side stays, and the whole with it, when what the strip leaves goes to somebody else. `both` is
    /// the width with both sides open, and `wanted` the width of the open side that the user chose for this.
    pub fn keep(&self, both: Option<(i32, Option<i32>)>) -> Option<i32> {
        let own = self.imp();
        let kept = both.zip(own.moving.get()).map(|((width, wanted), side)| {
            let place = own.open_place(width);
            let (gone, open) = if side == 0 { (place, width - GAP - place) } else { (width - GAP - place, place) };
            let shift = own.shift.get();
            let open = between(open, wanted.unwrap_or(open), shift);
            (open, open + GAP + between(gone, STRIP, shift))
        });
        own.kept.set(kept.map(|k| k.0));
        kept.map(|k| k.1)
    }

    fn is_gap(&self, x: f64) -> bool {
        let start = self.imp().place(self.width()) as f64;
        (start..=start + GAP as f64).contains(&x)
    }

    fn set_part(&self, part: f64) {
        let part = part.clamp(0.0, 1.0);
        self.imp().part.set(part);
        self.queue_allocate();
        if let Some(tell) = self.imp().moved.get() {
            tell(part);
        }
    }
}
