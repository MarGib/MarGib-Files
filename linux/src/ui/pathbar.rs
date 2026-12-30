//! The clickable path above a file list. When it does not fit, its beginning is replaced by "…", which opens the hidden parts.

use super::badge::Badge;
use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{glib, graphene, gsk, pango};
use margib_core::archives::place::is_top;
use margib_core::names::readable;
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;

const PAD: f64 = 5.0;
const ARROW: f64 = 12.0;

pub enum Click {
    Part(PathBuf),
    /// The parts that do not fit
    More(Vec<(String, PathBuf)>),
    /// The branch, with the place under which its menu opens
    Branch(gtk::gdk::Rectangle),
    /// The switch in the badge of a website
    Switch,
    /// The empty place after the path
    Empty,
}

#[derive(Clone, Copy, PartialEq)]
enum Spot {
    More,
    Part(usize),
    Branch,
    Switch,
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct PathBar {
        pub parts: RefCell<Vec<(String, PathBuf)>>,
        pub badge: RefCell<Option<Badge>>,
        pub(super) places: RefCell<Vec<(Spot, f64, f64)>>,
        pub(super) hover: Cell<Option<Spot>>,
        pub handler: RefCell<Option<Rc<dyn Fn(Click)>>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for PathBar {
        const NAME: &'static str = "MarGibPathBar";
        type Type = super::PathBar;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("pathbar");
            class.set_accessible_role(gtk::AccessibleRole::Navigation);
        }
    }

    impl ObjectImpl for PathBar {
        fn constructed(&self) {
            self.parent_constructed();
            let bar = self.obj();
            bar.set_hexpand(true);
            bar.set_overflow(gtk::Overflow::Hidden);
            let motion = gtk::EventControllerMotion::new();
            motion.connect_motion(glib::clone!(
                #[weak]
                bar,
                move |_, x, _| bar.set_hover(bar.spot_at(x))
            ));
            motion.connect_leave(glib::clone!(
                #[weak]
                bar,
                move |_| bar.set_hover(None)
            ));
            bar.add_controller(motion);
            let click = gtk::GestureClick::new();
            click.connect_released(glib::clone!(
                #[weak]
                bar,
                move |_, _, x, _| bar.click(x)
            ));
            bar.add_controller(click);
        }
    }

    impl WidgetImpl for PathBar {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            if orientation == gtk::Orientation::Horizontal { (120, self.obj().wanted().max(120), -1, -1) } else { (26, 26, -1, -1) }
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            self.obj().draw(snapshot);
        }
    }
}

glib::wrapper! {
    pub struct PathBar(ObjectSubclass<imp::PathBar>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Default for PathBar {
    fn default() -> Self {
        glib::Object::new()
    }
}

impl PathBar {
    pub fn show(&self, parts: Vec<(String, PathBuf)>) {
        if let Some((_, path)) = parts.last() {
            self.update_property(&[gtk::accessible::Property::Label(&readable(path))]);
        }
        self.imp().hover.set(None);
        if self.imp().parts.replace(parts) != *self.imp().parts.borrow() {
            self.queue_resize();
        }
        self.queue_draw();
    }

    /// The branch of the repository that holds the folder.
    pub fn set_badge(&self, badge: Option<Badge>, tip: &str) {
        // The same text set again would bring the hint back over a menu
        if self.tooltip_text().unwrap_or_default() != tip {
            self.set_tooltip_text(Some(tip).filter(|t| !t.is_empty()));
        }
        if *self.imp().badge.borrow() != badge {
            *self.imp().badge.borrow_mut() = badge;
            self.queue_resize();
        }
    }

    pub fn connect(&self, handler: impl Fn(Click) + 'static) {
        *self.imp().handler.borrow_mut() = Some(Rc::new(handler));
    }

    /// The width that shows the name of the folder whole, with the branch as short as it gets.
    fn wanted(&self) -> i32 {
        let parts = self.imp().parts.borrow();
        let Some((name, _)) = parts.last() else { return 0 };
        let layout = self.create_pango_layout(Some(name));
        let mut font = layout.context().font_description().unwrap_or_default();
        font.set_weight(pango::Weight::Semibold);
        layout.set_font_description(Some(&font));
        let mut wide = f64::from(layout.pixel_size().0) + PAD * 2.0;
        if parts.len() > 1 {
            layout.set_text("…");
            wide += f64::from(layout.pixel_size().0) + PAD * 2.0 + ARROW;
        }
        if let Some(badge) = self.imp().badge.borrow().as_ref() {
            wide += badge.smallest(&self.create_pango_layout(None)) + PAD;
        }
        wide.ceil() as i32
    }

    fn draw(&self, snapshot: &gtk::Snapshot) {
        let parts = self.imp().parts.borrow();
        let theme = theme();
        let c = &theme.color;
        let layout = self.create_pango_layout(None);
        layout.set_ellipsize(pango::EllipsizeMode::End);
        let mut font = self.pango_context().font_description().unwrap_or_default();
        let mut write = |text: &str, bold: bool| {
            font.set_weight(if bold { pango::Weight::Semibold } else { pango::Weight::Normal });
            layout.set_font_description(Some(&font));
            layout.set_width(-1);
            layout.set_text(text);
            layout.pixel_size().0 as f64
        };
        let whole = self.width() as f64;
        let last = parts.len().saturating_sub(1);
        let widths: Vec<f64> = parts.iter().enumerate().map(|(n, (label, _))| write(label, n == last) + PAD * 2.0 + if n == last { 0.0 } else { ARROW }).collect();
        let more = write("…", false) + PAD * 2.0 + ARROW;
        // The branch takes what the path leaves, and at least room for a short name
        let badge = self.imp().badge.borrow();
        let own = self.create_pango_layout(None);
        let form = badge.as_ref().map(|b| {
            let path: f64 = widths.iter().sum();
            // The name of an archive stays, and what the badge says about it or about a website is worth more than the way to it
            let from = parts.iter().rposition(|p| is_top(&p.1));
            let least = widths[from.unwrap_or(last).min(last)..].iter().sum::<f64>().min(whole * 0.5) + if last > 0 { more } else { 0.0 };
            b.width_within(&own, (whole - path - PAD).max((whole - least - PAD).min(if from.is_some() || b.web.is_some() { b.largest(&own) } else { b.smallest(&own) })))
        });
        let room = whole - form.map_or(0.0, |f| f.0 + PAD);
        let mut first = 0;
        let mut total: f64 = widths.iter().sum();
        if total > room {
            total += more;
            while total > room && first < last {
                total -= widths[first];
                first += 1;
            }
        }
        let mut spots: Vec<(Spot, &str, f64)> = Vec::new();
        if first > 0 {
            spots.push((Spot::More, "…", more));
        }
        spots.extend((first..parts.len()).map(|n| (Spot::Part(n), parts[n].0.as_str(), widths[n])));

        let middle = self.height() as f64 / 2.0;
        let mut x = 0.0;
        let mut places = Vec::new();
        for (spot, label, wide) in spots {
            let ends = spot == Spot::Part(last);
            let text_width = (wide - if ends { 0.0 } else { ARROW }).min(room - x).max(0.0);
            places.push((spot, x, x + text_width));
            let hover = self.imp().hover.get() == Some(spot);
            if hover {
                let area = graphene::Rect::new(x as f32, (middle - 11.0) as f32, text_width as f32, 22.0);
                snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, 5.0));
                snapshot.append_color(&rgba(c.hover), &area);
                snapshot.pop();
            }
            write(label, ends);
            layout.set_width(((text_width - PAD * 2.0 + 1.0).max(1.0) * pango::SCALE as f64) as i32);
            let draw = |x: f64, color| {
                snapshot.save();
                snapshot.translate(&graphene::Point::new(x as f32, (middle - layout.pixel_size().1 as f64 / 2.0).round() as f32));
                snapshot.append_layout(&layout, &rgba(color));
                snapshot.restore();
            };
            // The name of an archive tells where the disk ends
            let is_archive = matches!(spot, Spot::Part(n) if is_top(&parts[n].1));
            draw(
                x + PAD,
                if is_archive {
                    c.accent.readable(c.bg, 4.5)
                } else if ends || hover {
                    c.text
                } else {
                    c.dim
                },
            );
            x += text_width;
            if !ends {
                write("›", false);
                draw(x + 3.0, c.muted);
                x += ARROW;
            }
        }
        if let (Some(badge), Some((width, step))) = (badge.as_ref(), form) {
            let x = x + PAD;
            places.push((Spot::Branch, x, x + width));
            if let Some(end) = badge.switch_end() {
                // Found before the whole badge, which stays the last one
                places.insert(0, (Spot::Switch, x, x + end));
            }
            badge.draw(snapshot, &own, x, width, middle, step, self.imp().hover.get() == Some(Spot::Branch));
        }
        *self.imp().places.borrow_mut() = places;
    }

    fn spot_at(&self, x: f64) -> Option<Spot> {
        self.imp().places.borrow().iter().find(|(_, from, to)| x >= *from && x < *to).map(|p| p.0)
    }

    fn set_hover(&self, spot: Option<Spot>) {
        if self.imp().hover.replace(spot) != spot {
            self.queue_draw();
        }
        self.set_cursor_from_name(Some(if spot.is_some() { "pointer" } else { "text" }));
    }

    fn click(&self, x: f64) {
        let click = {
            let parts = self.imp().parts.borrow();
            match self.spot_at(x) {
                Some(Spot::Part(n)) => Click::Part(parts[n].1.clone()),
                Some(Spot::Switch) => Click::Switch,
                Some(Spot::More) => {
                    let first = self.imp().places.borrow().iter().find_map(|p| if let Spot::Part(n) = p.0 { Some(n) } else { None });
                    Click::More(parts[..first.unwrap_or(0)].to_vec())
                }
                Some(Spot::Branch) => {
                    let (_, from, to) = *self.imp().places.borrow().last().expect("the branch is the last one");
                    Click::Branch(gtk::gdk::Rectangle::new(from as i32, 0, (to - from) as i32, self.height()))
                }
                None => Click::Empty,
            }
        };
        let handler = self.imp().handler.borrow().clone();
        if let Some(handler) = handler {
            handler(click);
        }
    }
}
