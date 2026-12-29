//! The three parts of the Git window: branches on the left, a list in the middle, and what it is about on the right.
//! In a narrow window the left one is hidden until it is asked for. The other two always stay next to each other:
//! a small window is low too, and one above the other leaves too few lines of either.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use std::cell::{Cell, OnceCell};

const GAP: f64 = 8.0;
/// The narrowest width with all three parts
const WIDE: i32 = 1075;
const LEFT: (f64, f64) = (160.0, 420.0);
/// Neither the list nor the text beside it becomes smaller than this
const LEAST: f64 = 260.0;
pub const LEFT_WIDTH: f64 = 206.0;

/// A place that can be dragged.
#[derive(Clone, Copy, PartialEq)]
pub enum Edge {
    Left,
    Middle,
}

mod imp {
    use super::*;

    pub struct Columns {
        /// Middle, right, left
        pub parts: OnceCell<[gtk::Widget; 3]>,
        pub left: Cell<f64>,
        /// The part of the width that the middle one gets beside the right one
        pub middle: Cell<f64>,
        pub is_open: Cell<bool>,
        pub is_narrow: Cell<bool>,
        pub dragged: Cell<Option<Edge>>,
        pub moved: OnceCell<Box<dyn Fn()>>,
    }

    impl Default for Columns {
        fn default() -> Self {
            Columns {
                parts: OnceCell::new(),
                left: Cell::new(LEFT_WIDTH),
                middle: Cell::new(0.5),
                is_open: Cell::default(),
                is_narrow: Cell::default(),
                dragged: Cell::default(),
                moved: OnceCell::new(),
            }
        }
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Columns {
        const NAME: &'static str = "MarGibColumns";
        type Type = super::Columns;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Columns {
        fn dispose(&self) {
            while let Some(child) = self.obj().first_child() {
                child.unparent();
            }
        }
    }

    impl WidgetImpl for Columns {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            // The window itself has a smallest size that all parts fit in
            if orientation == gtk::Orientation::Horizontal { (600, 1100, -1, -1) } else { (300, 600, -1, -1) }
        }

        fn size_allocate(&self, width: i32, height: i32, _: i32) {
            let Some([middle, right, left]) = self.parts.get() else { return };
            let is_narrow = width < WIDE;
            if self.is_narrow.replace(is_narrow) != is_narrow {
                self.is_open.set(false);
                let own = self.obj().downgrade();
                glib::idle_add_local_once(move || {
                    if let Some(own) = own.upgrade() {
                        own.put_in_order();
                    }
                });
            }
            let place = |part: &gtk::Widget, x: f64, y: f64, w: f64, h: f64| {
                let least = part.measure(gtk::Orientation::Horizontal, -1).0;
                let w = (w as i32).max(least);
                let h = (h as i32).max(part.measure(gtk::Orientation::Vertical, w).0);
                part.allocate(w, h, -1, Some(gsk::Transform::new().translate(&graphene::Point::new(x as f32, y as f32))));
            };
            let (w, h) = (f64::from(width), f64::from(height));
            let is_shown = !is_narrow || self.is_open.get();
            left.set_child_visible(is_shown);
            if is_shown {
                place(left, 0.0, 0.0, self.left.get(), h);
            }
            let start = self.start();
            let wide = self.middle_width(w);
            place(middle, start, 0.0, wide, h);
            place(right, start + wide + GAP, 0.0, w - start - wide - GAP, h);
        }
    }

    impl Columns {
        /// Where the middle part begins.
        pub(super) fn start(&self) -> f64 {
            if self.is_narrow.get() { 0.0 } else { self.left.get() + GAP }
        }

        pub(super) fn middle_width(&self, width: f64) -> f64 {
            let room = width - self.start() - GAP;
            (room * self.middle.get()).clamp(LEAST, (room - LEAST).max(LEAST)).round()
        }
    }
}

glib::wrapper! {
    pub struct Columns(ObjectSubclass<imp::Columns>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Columns {
    pub fn new(left: &gtk::Widget, middle: &gtk::Widget, right: &gtk::Widget) -> Self {
        let columns: Columns = glib::Object::builder().property("vexpand", true).property("hexpand", true).build();
        let parts = [middle.clone(), right.clone(), left.clone()];
        for part in &parts {
            part.set_parent(&columns);
        }
        // The keyboard goes from the left to the right all the same
        left.insert_before(&columns, Some(middle));
        let _ = columns.imp().parts.set(parts);

        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(|motion, x, _| {
            let Some(columns) = motion.widget().and_downcast::<Columns>() else { return };
            let name = columns.edge_at(x).map(|_| "col-resize");
            columns.set_cursor(name.and_then(|n| gdk::Cursor::from_name(n, None)).as_ref());
        });
        columns.add_controller(motion);
        let drag = gtk::GestureDrag::new();
        drag.connect_drag_begin(|drag, x, _| {
            let Some(columns) = drag.widget().and_downcast::<Columns>() else { return };
            let edge = columns.edge_at(x);
            columns.imp().dragged.set(edge);
            if edge.is_none() {
                drag.set_state(gtk::EventSequenceState::Denied);
            }
        });
        drag.connect_drag_update(|drag, dx, _| {
            let Some(columns) = drag.widget().and_downcast::<Columns>() else { return };
            let x = drag.start_point().map_or(0.0, |p| p.0);
            columns.move_edge(x + dx - GAP / 2.0);
        });
        columns.add_controller(drag);
        // A click beside the left part, where it covers the others, puts it away
        let click = gtk::GestureClick::builder().propagation_phase(gtk::PropagationPhase::Capture).build();
        click.connect_pressed(|click, _, x, _| {
            if let Some(columns) = click.widget().and_downcast::<Columns>().filter(|c| x > c.imp().left.get()) {
                columns.open_left(false);
            }
        });
        columns.add_controller(click);
        columns
    }

    fn edge_at(&self, x: f64) -> Option<Edge> {
        let imp = self.imp();
        let is_at = |place: f64| (place - 1.0..=place + GAP + 1.0).contains(&x);
        if !imp.is_narrow.get() && is_at(imp.left.get()) {
            return Some(Edge::Left);
        }
        is_at(imp.start() + imp.middle_width(f64::from(self.width()))).then_some(Edge::Middle)
    }

    fn move_edge(&self, x: f64) {
        let imp = self.imp();
        let room = (f64::from(self.width()) - imp.start() - GAP).max(1.0);
        match imp.dragged.get() {
            Some(Edge::Left) => imp.left.set(x.clamp(LEFT.0, LEFT.1)),
            Some(Edge::Middle) => imp.middle.set(((x - imp.start()) / room).clamp(0.0, 1.0)),
            None => return,
        }
        self.queue_allocate();
        if let Some(tell) = imp.moved.get() {
            tell();
        }
    }

    /// The width of the left part, and the part that the middle one takes of the rest.
    pub fn sizes(&self) -> (f64, f64) {
        (self.imp().left.get(), self.imp().middle.get())
    }

    pub fn set_sizes(&self, left: f64, middle: f64) {
        self.imp().left.set(left.clamp(LEFT.0, LEFT.1));
        self.imp().middle.set(middle);
        self.queue_allocate();
    }

    pub fn is_narrow(&self) -> bool {
        self.imp().is_narrow.get()
    }

    pub fn is_open(&self) -> bool {
        self.imp().is_open.get()
    }

    /// Shows the left part over the others, or hides it again.
    pub fn open_left(&self, on: bool) {
        if self.is_narrow() && self.imp().is_open.replace(on) != on {
            self.put_in_order();
            self.queue_allocate();
        }
    }

    /// What covers the others is drawn last; otherwise the keyboard goes from the left to the right.
    fn put_in_order(&self) {
        if let Some([middle, _, left]) = self.imp().parts.get() {
            left.insert_before(self, if self.is_open() { None } else { Some(middle) });
        }
    }

    pub fn connect_moved(&self, tell: impl Fn() + 'static) {
        let _ = self.imp().moved.set(Box::new(tell));
    }
}
