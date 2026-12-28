//! Two panels next to each other. Each keeps its part of the width whatever happens to the window: they start equal,
//! and stay so until the gap between them is dragged. A double click on the gap makes them equal again.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, gsk};
use std::cell::{Cell, OnceCell};

const GAP: i32 = 7;
pub const HALF: f64 = 0.5;

mod imp {
    use super::*;

    pub struct Split {
        pub sides: OnceCell<[gtk::Widget; 2]>,
        /// How much of the width the left one gets
        pub part: Cell<f64>,
        pub moved: OnceCell<Box<dyn Fn(f64)>>,
    }

    impl Default for Split {
        fn default() -> Self {
            Split { sides: OnceCell::new(), part: Cell::new(HALF), moved: OnceCell::new() }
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
        /// Where the gap begins. No side gets narrower than it can be. Without the left one the right one gets everything.
        pub fn place(&self, width: i32) -> i32 {
            let Some(sides) = self.sides.get() else { return 0 };
            if !sides[0].get_visible() {
                return -GAP;
            }
            let [left, right] = sides.each_ref().map(|s| s.measure(gtk::Orientation::Horizontal, -1).0);
            let wanted = ((width - GAP) as f64 * self.part.get()).round() as i32;
            wanted.min(width - GAP - right).max(left)
        }
    }

    impl WidgetImpl for Split {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let Some(sides) = self.sides.get() else { return (0, 0, -1, -1) };
            if !sides[0].get_visible() {
                return sides[1].measure(orientation, -1);
            }
            let [a, b] = sides.each_ref().map(|s| s.measure(orientation, -1));
            if orientation == gtk::Orientation::Horizontal { (a.0 + GAP + b.0, a.1 + GAP + b.1, -1, -1) } else { (a.0.max(b.0), a.1.max(b.1), -1, -1) }
        }

        fn size_allocate(&self, width: i32, height: i32, _: i32) {
            let Some([left, right]) = self.sides.get() else { return };
            let place = self.place(width);
            if left.get_visible() {
                left.allocate(place, height, -1, None);
            }
            let start = place + GAP;
            right.allocate(width - start, height, -1, Some(gsk::Transform::new().translate(&gtk::graphene::Point::new(start as f32, 0.0))));
        }
    }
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
        drag.connect_drag_begin(glib::clone!(
            #[weak]
            split,
            move |drag, x, _| {
                if !split.is_gap(x) {
                    drag.set_state(gtk::EventSequenceState::Denied);
                }
            }
        ));
        drag.connect_drag_update(|drag, by, _| {
            let Some(split) = drag.widget().and_downcast::<Split>() else { return };
            let (x, _) = drag.start_point().unwrap_or_default();
            let width = split.width() - GAP;
            if width > 0 && by != 0.0 {
                split.set_part((x + by - GAP as f64 / 2.0) / width as f64);
            }
        });
        split.add_controller(drag);
        split
    }

    /// Tells the new part when it was changed with the mouse.
    pub fn connect_moved(&self, tell: impl Fn(f64) + 'static) {
        let _ = self.imp().moved.set(Box::new(tell));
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
