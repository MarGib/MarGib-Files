//! A row that never keeps the window wide: children that have no room left are hidden until there is room again.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{glib, gsk};
use std::cell::{Cell, OnceCell};

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Fit {
        /// The first child leaves first, not the last one
        pub from_start: Cell<bool>,
        /// The child that grows gets all it wants before the others get anything
        pub is_generous: Cell<bool>,
        /// Shares the room of the child that grows with the last one: gets all of it, and answers with the part of the first
        pub share: OnceCell<Box<dyn Fn(i32) -> Option<i32>>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Fit {
        const NAME: &'static str = "MarGibFit";
        type Type = super::Fit;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Fit {
        fn dispose(&self) {
            while let Some(child) = self.obj().first_child() {
                child.unparent();
            }
        }
    }

    impl Fit {
        fn shown(&self) -> Vec<gtk::Widget> {
            std::iter::successors(self.obj().first_child(), |w| w.next_sibling()).filter(|w| w.get_visible()).collect()
        }
    }

    /// The least and the wanted width. A child with a width of its own keeps it, whatever it shows.
    fn width_of(child: &gtk::Widget) -> (i32, i32) {
        let (least, natural, ..) = child.measure(gtk::Orientation::Horizontal, -1);
        (least, if child.width_request() > 0 { least } else { natural })
    }

    impl WidgetImpl for Fit {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let sizes = self.shown().into_iter().map(|w| {
                let (least, natural) = if orientation == gtk::Orientation::Horizontal {
                    width_of(&w)
                } else {
                    {
                        let m = w.measure(orientation, -1);
                        (m.0, m.1)
                    }
                };
                (w.hexpands(), least, natural)
            });
            let (mut least, mut natural) = (0, 0);
            for (stays, l, n) in sizes {
                if orientation == gtk::Orientation::Vertical {
                    (least, natural) = (least.max(l), natural.max(n));
                } else {
                    least += if stays { l } else { 0 };
                    natural += n;
                }
            }
            (least, natural, -1, -1)
        }

        fn size_allocate(&self, width: i32, height: i32, _: i32) {
            let mut row: Vec<(gtk::Widget, i32)> = self
                .shown()
                .into_iter()
                .map(|w| (width_of(&w), w))
                .map(|((least, natural), w)| (w.clone(), if w.hexpands() && !self.is_generous.get() { least } else { natural }))
                .collect();
            let mut room = width - row.iter().map(|r| r.1).sum::<i32>();
            while room < 0 {
                let mut leaving = (0..row.len()).filter(|n| !row[*n].0.hexpands());
                let Some(n) = (if self.from_start.get() { leaving.next() } else { leaving.next_back() }) else { break };
                let (child, wide) = row.remove(n);
                child.set_child_visible(false);
                room += wide;
            }
            // Alone it has to take what there is
            if let ([(only, wide)], true) = (row.as_mut_slice(), room < 0) {
                *wide = (*wide + room).max(width_of(only).0);
                room = 0;
            }
            // What is left goes to the child that grows, or in front of all of them
            let grows = row.iter().position(|(w, _)| w.hexpands());
            if let Some(share) = self.share.get() {
                let last = grows.filter(|n| n + 2 == row.len());
                let both = last.map_or(0, |n| room + row[n].1 + row[n + 1].1);
                let part = share(both);
                if let (Some(n), Some(part)) = (last, part) {
                    let least = width_of(&row[n].0).0;
                    let part = part.min(both - row[n + 1].1).max(least);
                    (row[n].1, row[n + 1].1, room) = (part, both - part, 0);
                }
            }
            let mut x = if grows.is_none() { room.max(0) } else { 0 };
            for (n, (child, wide)) in row.into_iter().enumerate() {
                let wide = if grows == Some(n) { wide + room.max(0) } else { wide };
                child.set_child_visible(true);
                child.allocate(wide, height, -1, Some(gsk::Transform::new().translate(&gtk::graphene::Point::new(x as f32, 0.0))));
                x += wide;
            }
        }
    }
}

glib::wrapper! {
    pub struct Fit(ObjectSubclass<imp::Fit>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Fit {
    pub fn new(from_start: bool) -> Self {
        let row: Fit = glib::Object::new();
        row.imp().from_start.set(from_start);
        row
    }

    /// The other children are there only while the one that grows does not have to be cut for them.
    pub fn generous() -> Self {
        let row = Self::new(false);
        row.imp().is_generous.set(true);
        row
    }

    /// `share` is asked at each change of the size, with 0 when the last child is not there.
    pub fn connect_share(&self, share: impl Fn(i32) -> Option<i32> + 'static) {
        let _ = self.imp().share.set(Box::new(share));
    }

    pub fn append(&self, child: &impl IsA<gtk::Widget>) {
        child.set_parent(self);
    }
}
