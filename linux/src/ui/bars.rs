//! Moving bars and a wave of the sound that is playing.

use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::spectrum::{BANDS, Spectrum, WINDOW};
use std::cell::{Cell, RefCell};

#[derive(Clone, Copy, Default, PartialEq)]
pub enum Shape {
    #[default]
    Bars,
    Wave,
    Both,
}

const POINTS: usize = 128;

#[derive(Default)]
pub struct BarsImp {
    shape: Cell<Shape>,
    spectrum: RefCell<Spectrum>,
    wave: RefCell<Vec<f32>>,
}

#[glib::object_subclass]
impl ObjectSubclass for BarsImp {
    const NAME: &'static str = "MgBars";
    type Type = Bars;
    type ParentType = gtk::Widget;
}

impl ObjectImpl for BarsImp {}

/// Red at the left, violet at the right.
fn hue(degrees: f32) -> gdk::RGBA {
    let part = |shift: f32| (((degrees / 60.0 + shift) % 6.0 - 3.0).abs() - 1.0).clamp(0.0, 1.0);
    gdk::RGBA::new(part(0.0), part(4.0), part(2.0), 1.0)
}

impl WidgetImpl for BarsImp {
    fn snapshot(&self, snapshot: &gtk::Snapshot) {
        let (width, height) = (self.obj().width() as f32, self.obj().height() as f32);
        if width < 1.0 || height < 8.0 {
            return;
        }
        let point = graphene::Point::new;
        if self.shape.get() != Shape::Wave {
            let spectrum = self.spectrum.borrow();
            let step = width / BANDS as f32;
            let mark = rgba(theme().color.text).with_alpha(0.9);
            for i in 0..BANDS {
                let (x, wide) = (i as f32 * step + 1.0, (step - 2.0).max(1.0));
                let (bar, peak) = (4.0 + spectrum.heights[i] * (height - 8.0), 4.0 + spectrum.peaks[i] * (height - 8.0));
                // The higher a place, the stronger its color
                let color = hue(i as f32 * 300.0 / BANDS as f32);
                let stops = [(0.0, 0.3), (0.45, 0.62), (0.85, 1.0)].map(|(at, alpha)| gsk::ColorStop::new(at, color.with_alpha(alpha)));
                let area = graphene::Rect::new(x, height - bar, wide, bar);
                snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, 1.5));
                snapshot.append_linear_gradient(&area, &point(0.0, height), &point(0.0, 0.0), &stops);
                snapshot.pop();
                snapshot.append_color(&mark, &graphene::Rect::new(x, height - peak - 3.0, wide, 2.0));
            }
        }
        let wave = self.wave.borrow();
        if self.shape.get() == Shape::Bars || wave.is_empty() {
            return;
        }
        let path = gsk::PathBuilder::new();
        for (i, sample) in wave.iter().enumerate() {
            let (x, y) = (i as f32 * width / (wave.len() - 1) as f32, height * (0.5 - (sample * 2.2).clamp(-1.0, 1.0) * 0.44));
            if i == 0 { path.move_to(x, y) } else { path.line_to(x, y) }
        }
        let stroke = gsk::Stroke::new(2.2);
        stroke.set_line_join(gsk::LineJoin::Round);
        let stops = [0, 1, 2, 3, 4, 5, 6].map(|i| gsk::ColorStop::new(i as f32 / 6.0, hue(i as f32 * 50.0)));
        snapshot.push_stroke(&path.to_path(), &stroke);
        snapshot.append_linear_gradient(&graphene::Rect::new(0.0, 0.0, width, height), &point(0.0, 0.0), &point(width, 0.0), &stops);
        snapshot.pop();
    }
}

glib::wrapper! {
    pub struct Bars(ObjectSubclass<BarsImp>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Bars {
    pub fn new(shape: Shape) -> Self {
        let bars: Self = glib::Object::builder().property("hexpand", true).property("vexpand", true).build();
        bars.imp().shape.set(shape);
        bars
    }

    pub fn set_shape(&self, shape: Shape) {
        self.imp().shape.set(shape);
        self.queue_draw();
    }

    /// One step of the movement; without sound everything sinks to the bottom.
    pub fn step(&self, sound: Option<&[f32]>, rate: f32, passed: f32) {
        let imp = self.imp();
        let mut spectrum = imp.spectrum.borrow_mut();
        let rested = sound.is_none() && spectrum.peaks.iter().all(|&p| p < 0.002);
        if rested && imp.wave.borrow().iter().all(|&s| s == 0.0) {
            return;
        }
        spectrum.step(sound, rate, passed);
        *imp.wave.borrow_mut() = match sound.filter(|s| s.len() >= WINDOW) {
            Some(sound) => sound[sound.len() - 4 * POINTS..].iter().step_by(4).copied().collect(),
            None => vec![0.0; POINTS],
        };
        self.queue_draw();
    }
}
