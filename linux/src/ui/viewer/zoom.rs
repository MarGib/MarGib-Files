//! A picture that can be made larger, moved with the mouse and turned. Only the view changes, never the file.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use std::cell::{Cell, OnceCell, RefCell};

const STEP: f64 = 1.25;
const LARGEST: f64 = 8.0;

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Zoom {
        pub picture: RefCell<Option<gdk::Texture>>,
        /// The size of the whole picture, which may be read smaller than it is
        pub size: Cell<(f64, f64)>,
        /// Quarters to the right
        pub turned: Cell<i32>,
        /// Points of the window for one of the picture; None fits it into the window
        pub scale: Cell<Option<f64>>,
        /// The place in the middle of the window, from the middle of the picture, in points of the window
        pub shift: Cell<(f64, f64)>,
        pub pointer: Cell<(f64, f64)>,
        pub needs_more: OnceCell<Box<dyn Fn()>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Zoom {
        const NAME: &'static str = "MarGibZoom";
        type Type = super::Zoom;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("zoom");
            class.set_accessible_role(gtk::AccessibleRole::Img);
        }
    }

    impl ObjectImpl for Zoom {}

    impl WidgetImpl for Zoom {
        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let Some(picture) = self.picture.borrow().clone() else { return };
            let widget = self.obj();
            let (width, height) = (f64::from(widget.width()), f64::from(widget.height()));
            let scale = widget.scale();
            let (wide, high) = (self.size.get().0 * scale, self.size.get().1 * scale);
            let shift = self.shift.get();
            snapshot.push_clip(&graphene::Rect::new(0.0, 0.0, width as f32, height as f32));
            snapshot.translate(&graphene::Point::new((width / 2.0 - shift.0) as f32, (height / 2.0 - shift.1) as f32));
            snapshot.rotate(self.turned.get() as f32 * 90.0);
            // A few points on the screen for each of the picture show the points themselves
            let filter = if scale >= 3.0 { gsk::ScalingFilter::Nearest } else { gsk::ScalingFilter::Trilinear };
            snapshot.append_scaled_texture(&picture, filter, &graphene::Rect::new((-wide / 2.0) as f32, (-high / 2.0) as f32, wide as f32, high as f32));
            snapshot.pop();
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            self.parent_size_allocate(width, height, baseline);
            self.obj().hold();
        }
    }
}

glib::wrapper! {
    pub struct Zoom(ObjectSubclass<imp::Zoom>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Zoom {
    pub fn new() -> Self {
        let zoom: Self = glib::Object::builder().property("hexpand", true).property("vexpand", true).property("css-classes", ["picture"].to_value()).build();
        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(|motion, x, y| {
            if let Some(zoom) = motion.widget().and_downcast::<Zoom>() {
                zoom.imp().pointer.set((x, y));
            }
        });
        zoom.add_controller(motion);

        let wheel = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
        wheel.connect_scroll(|wheel, _, by| {
            if let Some(zoom) = wheel.widget().and_downcast::<Zoom>() {
                zoom.zoom_by(STEP.powf(-by.clamp(-3.0, 3.0)), zoom.imp().pointer.get());
            }
            glib::Propagation::Stop
        });
        zoom.add_controller(wheel);

        let pinch = gtk::GestureZoom::new();
        let start = Cell::new(1.0);
        pinch.connect_scale_changed(move |pinch, by| {
            let Some(zoom) = pinch.widget().and_downcast::<Zoom>() else { return };
            if by == 1.0 {
                start.set(1.0);
            }
            let step = by / start.replace(by);
            zoom.zoom_by(step, pinch.bounding_box_center().unwrap_or(zoom.imp().pointer.get()));
        });
        zoom.add_controller(pinch);

        let double = gtk::GestureClick::new();
        double.connect_pressed(|click, times, x, y| {
            if let Some(zoom) = click.widget().and_downcast::<Zoom>().filter(|_| times == 2) {
                zoom.toggle(x, y);
            }
        });
        zoom.add_controller(double);

        let drag = gtk::GestureDrag::new();
        let from = std::rc::Rc::new(Cell::new((0.0, 0.0)));
        let own = from.clone();
        drag.connect_drag_begin(move |drag, _, _| {
            if let Some(zoom) = drag.widget().and_downcast::<Zoom>() {
                own.set(zoom.imp().shift.get());
            }
        });
        drag.connect_drag_update(move |drag, x, y| {
            let Some(zoom) = drag.widget().and_downcast::<Zoom>().filter(|z| z.is_larger()) else { return };
            zoom.set_cursor_from_name(Some("grabbing"));
            zoom.imp().shift.set((from.get().0 - x, from.get().1 - y));
            zoom.hold();
            zoom.queue_draw();
        });
        drag.connect_drag_end(|drag, _, _| {
            if let Some(zoom) = drag.widget().and_downcast::<Zoom>() {
                zoom.show_hand();
            }
        });
        zoom.add_controller(drag);
        zoom
    }

    /// Called when more points are needed than the picture on the screen has.
    pub fn connect_needs_more(&self, run: impl Fn() + 'static) {
        let _ = self.imp().needs_more.set(Box::new(run));
    }

    /// The same picture with more points. The view stays.
    pub fn sharpen(&self, picture: &gdk::Texture) {
        self.imp().picture.replace(Some(picture.clone()));
        self.queue_draw();
    }

    pub fn show(&self, picture: &gdk::Texture, size: (i32, i32)) {
        let own = self.imp();
        own.picture.replace(Some(picture.clone()));
        own.size.set((f64::from(size.0.max(1)), f64::from(size.1.max(1))));
        self.queue_draw();
    }

    fn turned_size(&self) -> (f64, f64) {
        let (wide, high) = self.imp().size.get();
        if self.imp().turned.get() % 2 == 0 { (wide, high) } else { (high, wide) }
    }

    /// One point of the picture on one of the screen.
    fn whole(&self) -> f64 {
        1.0 / f64::from(self.scale_factor().max(1))
    }

    /// The whole picture in the window, but a small one is not made larger.
    fn fitting(&self) -> f64 {
        let (wide, high) = self.turned_size();
        (f64::from(self.width()) / wide).min(f64::from(self.height()) / high).min(self.whole()).max(1e-4)
    }

    fn scale(&self) -> f64 {
        self.imp().scale.get().unwrap_or_else(|| self.fitting())
    }

    fn is_larger(&self) -> bool {
        let (wide, high) = self.turned_size();
        let scale = self.scale();
        wide * scale > f64::from(self.width()) + 1.0 || high * scale > f64::from(self.height()) + 1.0
    }

    /// The edge of the picture never leaves the window as long as the picture is larger than it.
    fn hold(&self) {
        let (wide, high) = self.turned_size();
        let scale = self.scale();
        let (x, y) = self.imp().shift.get();
        let most = |size: f64, room: i32| ((size * scale - f64::from(room)) / 2.0).max(0.0);
        let (right, down) = (most(wide, self.width()), most(high, self.height()));
        self.imp().shift.set((x.clamp(-right, right), y.clamp(-down, down)));
    }

    fn show_hand(&self) {
        self.set_cursor_from_name(self.is_larger().then_some("grab"));
    }

    /// `at` stays under the pointer.
    fn zoom_by(&self, by: f64, at: (f64, f64)) {
        let (old, least) = (self.scale(), self.fitting());
        let new = (old * by).clamp(least, (LARGEST * self.whole()).max(least * 2.0));
        self.zoom_to(if new <= least * 1.001 { None } else { Some(new) }, at);
    }

    fn zoom_to(&self, scale: Option<f64>, at: (f64, f64)) {
        let own = self.imp();
        let old = self.scale();
        own.scale.set(scale);
        let by = self.scale() / old;
        let from = |place: f64, room: i32| place - f64::from(room) / 2.0;
        let (x, y) = (from(at.0, self.width()), from(at.1, self.height()));
        let shift = own.shift.get();
        own.shift.set(((shift.0 + x) * by - x, (shift.1 + y) * by - y));
        self.hold();
        self.show_hand();
        self.queue_draw();
        let shown = own.picture.borrow().as_ref().map_or(0.0, |p| f64::from(p.width()));
        let needed = own.size.get().0 * self.scale() * f64::from(self.scale_factor());
        if shown < own.size.get().0
            && needed > shown * 1.05
            && let Some(run) = own.needs_more.get()
        {
            run();
        }
    }

    fn toggle(&self, x: f64, y: f64) {
        let is_fitting = self.imp().scale.get().is_none();
        let (whole, least) = (self.whole(), self.fitting());
        self.zoom_to(is_fitting.then_some(if whole > least * 1.05 { whole } else { least * 2.0 }), (x, y));
    }

    fn middle(&self) -> (f64, f64) {
        (f64::from(self.width()) / 2.0, f64::from(self.height()) / 2.0)
    }

    pub fn larger(&self) {
        self.zoom_by(STEP, self.middle());
    }

    pub fn smaller(&self) {
        self.zoom_by(1.0 / STEP, self.middle());
    }

    pub fn fit(&self) {
        self.zoom_to(None, self.middle());
    }

    pub fn turn(&self, quarters: i32) {
        let own = self.imp();
        own.turned.set((own.turned.get() + quarters).rem_euclid(4));
        own.scale.set(None);
        own.shift.set((0.0, 0.0));
        self.show_hand();
        self.queue_draw();
    }
}
