//! Rows of the history: the lines of the graph, names of branches and tags, the description, who made the commit and when.
//! A row is drawn by hand, and only for commits on the screen, so a long history costs nothing.

use super::icons::draw_symbol;
use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gio, glib, graphene, gsk, pango};
use margib_core::git::branches::{color_of, initials};
use margib_core::git::history::Commit;
use margib_core::git::lanes;
use margib_core::names::date_text;
use margib_core::text::{t, tf};
use margib_core::theme::{Color, Colors};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

/// The room of one line of the graph, and how many of them are drawn
const LANE: f32 = 15.0;
const MOST_LANES: usize = 12;
const SIDE: f32 = 8.0;
const DOT: f32 = 4.5;
const HEIGHT: i32 = 27;
/// More names than this at one commit become a number
const MOST_MARKS: usize = 3;
/// In a narrower row there are no initials
const ROOM_FOR_PEOPLE: f32 = 430.0;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Sort {
    Present,
    Here,
    Server,
    Tag,
}

/// A branch or a tag that stands at a commit.
#[derive(Clone, PartialEq, Debug)]
pub struct Mark {
    pub sort: Sort,
    pub name: String,
}

impl Mark {
    pub fn symbol(&self) -> &'static str {
        match self.sort {
            Sort::Present | Sort::Here => "gitWindow",
            Sort::Server => "cloud",
            Sort::Tag => "tags",
        }
    }

    /// For the hint and for a screen reader.
    pub fn words(&self) -> String {
        tf(
            match self.sort {
                Sort::Present => "Current branch: {0}",
                Sort::Here => "Branch: {0}",
                Sort::Server => "Branch on the server: {0}",
                Sort::Tag => "Tag: {0}",
            },
            &[&self.name],
        )
    }
}

pub struct Line {
    pub commit: Commit,
    pub row: Option<lanes::Row>,
}

#[derive(Clone, Copy, PartialEq, Default)]
pub enum Hit {
    #[default]
    None,
    Found,
    /// The one that the search stands at
    Current,
}

/// Everything that a row shows.
#[derive(Clone)]
pub enum Content {
    /// Changes that are not in any commit yet, and whether the last commit is right below
    Changes(String, bool),
    Commit {
        line: Rc<Line>,
        marks: Rc<Vec<Mark>>,
        hit: Hit,
    },
}

mod model {
    use super::*;
    use gtk::gio::subclass::prelude::ListModelImpl;

    #[derive(Default)]
    pub struct Rows {
        pub count: Cell<u32>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Rows {
        const NAME: &'static str = "MarGibRows";
        type Type = super::Rows;
        type Interfaces = (gio::ListModel,);
    }

    impl ObjectImpl for Rows {}

    impl ListModelImpl for Rows {
        fn item_type(&self) -> glib::Type {
            glib::Object::static_type()
        }

        fn n_items(&self) -> u32 {
            self.count.get()
        }

        fn item(&self, position: u32) -> Option<glib::Object> {
            (position < self.count.get()).then(glib::Object::new)
        }
    }
}

glib::wrapper! {
    /// Only the number of rows: what is in them is kept elsewhere, and found by the place of the row.
    pub struct Rows(ObjectSubclass<model::Rows>) @implements gio::ListModel;
}

impl Default for Rows {
    fn default() -> Self {
        glib::Object::new()
    }
}

impl Rows {
    /// All rows are other ones.
    pub fn replace(&self, count: usize) {
        let was = self.imp().count.replace(count as u32);
        self.items_changed(0, was, count as u32);
    }

    /// More rows at the end.
    pub fn grow(&self, count: usize) {
        let was = self.imp().count.replace(count as u32);
        self.items_changed(was, 0, count as u32 - was);
    }
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct CommitRow {
        pub content: RefCell<Option<Content>>,
        /// Places that the graph takes in all rows
        pub lanes: Cell<usize>,
        pub is_selected: Cell<bool>,
        pub place: Cell<u32>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for CommitRow {
        const NAME: &'static str = "MarGibCommitRow";
        type Type = super::CommitRow;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for CommitRow {}

    impl WidgetImpl for CommitRow {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            if orientation == gtk::Orientation::Horizontal { (200, 400, -1, -1) } else { (HEIGHT, HEIGHT, -1, -1) }
        }

        fn state_flags_changed(&self, _: &gtk::StateFlags) {
            self.obj().queue_draw();
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            self.obj().draw(snapshot);
        }
    }
}

glib::wrapper! {
    pub struct CommitRow(ObjectSubclass<imp::CommitRow>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Default for CommitRow {
    fn default() -> Self {
        glib::Object::new()
    }
}

/// Text at a place, with the font of the list.
struct Pen<'a> {
    snapshot: &'a gtk::Snapshot,
    layout: pango::Layout,
    font: pango::FontDescription,
    middle: f32,
}

impl Pen<'_> {
    fn measure(&mut self, text: &str, is_bold: bool, small: bool, most: Option<f32>) -> f32 {
        let mut font = self.font.clone();
        font.set_weight(if is_bold { pango::Weight::Semibold } else { pango::Weight::Normal });
        if small {
            font.set_absolute_size(11.0 * f64::from(pango::SCALE));
        }
        self.layout.set_font_description(Some(&font));
        self.layout.set_width(most.map_or(-1, |w| (w.max(1.0) * pango::SCALE as f32) as i32));
        self.layout.set_text(text);
        self.layout.pixel_size().0 as f32
    }

    /// What was measured last.
    fn write(&self, x: f32, color: Color) {
        self.snapshot.save();
        self.snapshot.translate(&graphene::Point::new(x.round(), (self.middle - self.layout.pixel_size().1 as f32 / 2.0).round()));
        self.snapshot.append_layout(&self.layout, &rgba(color));
        self.snapshot.restore();
    }

    fn block(&self, area: graphene::Rect, radius: f32, color: Color) {
        self.snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, radius));
        self.snapshot.append_color(&rgba(color), &area);
        self.snapshot.pop();
    }
}

fn x_of(place: usize) -> f32 {
    SIDE + LANE / 2.0 + place.min(MOST_LANES - 1) as f32 * LANE
}

impl CommitRow {
    pub fn set(&self, content: Content, row: u32, lanes: usize) {
        let imp = self.imp();
        imp.place.set(row);
        imp.lanes.set(lanes);
        imp.content.replace(Some(content));
        self.queue_draw();
    }

    pub fn place(&self) -> u32 {
        self.imp().place.get()
    }

    pub fn set_selected(&self, on: bool) {
        self.imp().is_selected.set(on);
        self.queue_draw();
    }

    fn draw(&self, snapshot: &gtk::Snapshot) {
        let imp = self.imp();
        let theme = theme();
        let c = &theme.color;
        let (width, height) = (self.width() as f32, self.height() as f32);
        let layout = self.create_pango_layout(None);
        layout.set_ellipsize(pango::EllipsizeMode::End);
        let mut pen = Pen { snapshot, layout, font: self.pango_context().font_description().unwrap_or_default(), middle: height / 2.0 };
        let is_selected = imp.is_selected.get();
        let whole = graphene::Rect::new(0.0, 0.0, width, height);
        if is_selected {
            pen.block(whole, 6.0, c.line(c.accent));
            pen.block(graphene::Rect::new(0.0, 4.0, 3.0, height - 8.0), 1.5, c.accent);
        } else if self.state_flags().contains(gtk::StateFlags::PRELIGHT) {
            pen.block(whole, 6.0, c.row_hover);
        } else if imp.place.get() % 2 == 1 {
            pen.block(whole, 6.0, c.stripe);
        }
        let lanes = imp.lanes.get().min(MOST_LANES);
        let mut x = if lanes > 0 { SIDE + lanes as f32 * LANE + 8.0 } else { SIDE + 4.0 };
        match imp.content.borrow().as_ref() {
            Some(Content::Changes(text, is_next)) => {
                if lanes > 0 {
                    let color = rgba(theme.lane(0));
                    if *is_next {
                        let path = gsk::PathBuilder::new();
                        path.move_to(x_of(0), height / 2.0 + DOT);
                        path.line_to(x_of(0), height);
                        let stroke = gsk::Stroke::new(1.8);
                        stroke.set_dash(&[2.5, 2.5]);
                        snapshot.append_stroke(&path.to_path(), &stroke, &color);
                    }
                    circle(snapshot, x_of(0), height / 2.0, &color, false);
                }
                pen.measure(text, true, false, Some(width - x - SIDE));
                pen.write(x, c.warn);
            }
            Some(Content::Commit { line, marks, hit }) => {
                if let Some(row) = &line.row {
                    self.draw_graph(snapshot, row, height);
                }
                let commit = &line.commit;
                let date = date_text(commit.time);
                let wide = pen.measure(&date, false, true, None);
                let mut end = width - SIDE - wide;
                pen.write(end, c.dim);
                if width >= ROOM_FOR_PEOPLE {
                    let who = initials(&commit.author);
                    let wide = pen.measure(&who, true, true, None);
                    end -= 34.0;
                    pen.write(end + (22.0 - wide) / 2.0, theme.lane(color_of(&commit.email)));
                }
                end -= 10.0;
                x = draw_marks(&mut pen, c, marks, x, end);
                let wide = pen.measure(&commit.subject, is_selected, false, Some(end - x));
                if *hit != Hit::None {
                    let area = graphene::Rect::new(x - 4.0, 3.0, wide + 8.0, height - 6.0);
                    pen.block(area, 4.0, c.found());
                    if *hit == Hit::Current {
                        snapshot.append_border(&gsk::RoundedRect::from_rect(area, 4.0), &[2.0; 4], &[rgba(c.accent); 4]);
                    }
                }
                pen.write(x, c.text);
            }
            None => {}
        }
    }

    fn draw_graph(&self, snapshot: &gtk::Snapshot, row: &lanes::Row, height: f32) {
        let theme = theme();
        let middle = height / 2.0;
        let own = x_of(row.lane);
        let stroke = gsk::Stroke::new(1.8);
        // Lines that find no room are not drawn, only the place where they are
        let is_seen = |place: usize| place < MOST_LANES - 1;
        let draw = |from: (f32, f32), to: (f32, f32), color: usize| {
            let path = gsk::PathBuilder::new();
            path.move_to(from.0, from.1);
            if from.0 == to.0 {
                path.line_to(to.0, to.1);
            } else {
                let half = (from.1 + to.1) / 2.0;
                path.cubic_to(from.0, half, to.0, half, to.0, to.1);
            }
            snapshot.append_stroke(&path.to_path(), &stroke, &rgba(theme.lane(color)));
        };
        for (place, color) in row.past.iter().filter(|p| is_seen(p.0)) {
            draw((x_of(*place), 0.0), (x_of(*place), height), *color);
        }
        for (place, color) in row.above.iter().filter(|p| is_seen(p.0)) {
            draw((x_of(*place), 0.0), (own, middle), *color);
        }
        for (place, color) in row.below.iter().filter(|p| is_seen(p.0)) {
            draw((own, middle), (x_of(*place), height), *color);
        }
        if row.width() >= MOST_LANES {
            let layout = self.create_pango_layout(Some("…"));
            snapshot.save();
            snapshot.translate(&graphene::Point::new(x_of(MOST_LANES) - 5.0, middle - layout.pixel_size().1 as f32 / 2.0));
            snapshot.append_layout(&layout, &rgba(theme.color.dim));
            snapshot.restore();
        }
        if is_seen(row.lane) {
            // A merge is a ring
            circle(snapshot, own, middle, &rgba(theme.lane(row.color)), row.below.len() < 2);
        }
    }
}

fn circle(snapshot: &gtk::Snapshot, x: f32, y: f32, color: &gtk::gdk::RGBA, is_full: bool) {
    let path = gsk::PathBuilder::new();
    path.add_circle(&graphene::Point::new(x, y), DOT);
    let path = path.to_path();
    if is_full {
        snapshot.append_fill(&path, gsk::FillRule::Winding, color);
    } else {
        snapshot.append_fill(&path, gsk::FillRule::Winding, &rgba(theme().color.bg));
        snapshot.append_stroke(&path, &gsk::Stroke::new(1.8), color);
    }
}

/// Names of branches and tags; tells where the description begins.
fn draw_marks(pen: &mut Pen, c: &Colors, marks: &[Mark], mut x: f32, end: f32) -> f32 {
    // Half of the row is left for the description
    let limit = x + (end - x) * 0.6;
    let mut drawn = 0;
    for mark in marks.iter().take(MOST_MARKS) {
        let room = limit - x - 30.0;
        if room < 40.0 {
            break;
        }
        let wide = pen.measure(&mark.name, mark.sort == Sort::Present, true, Some(room.min(170.0)));
        let area = graphene::Rect::new(x, pen.middle - 9.5, wide + 29.0, 19.0);
        let color = match mark.sort {
            Sort::Present => {
                pen.block(area, 9.5, c.selection);
                c.selection_text
            }
            sort => {
                let color = match sort {
                    Sort::Here => c.good,
                    Sort::Server => c.dim,
                    _ => c.warn,
                };
                pen.snapshot.append_border(&gsk::RoundedRect::from_rect(area, 9.5), &[1.2; 4], &[rgba(color); 4]);
                color
            }
        };
        draw_symbol(pen.snapshot, mark.symbol(), x + 7.0, pen.middle - 5.5, 11.0, &rgba(color));
        pen.write(x + 21.0, color);
        x += wide + 35.0;
        drawn += 1;
    }
    if marks.len() > drawn {
        let wide = pen.measure(&format!("+{}", marks.len() - drawn), true, true, None);
        pen.write(x, c.dim);
        x += wide + 7.0;
    }
    x
}

/// A row in words, for a screen reader.
pub fn words(content: &Content) -> String {
    match content {
        Content::Changes(text, _) => text.clone(),
        Content::Commit { line, marks, .. } => {
            let commit = &line.commit;
            let mut words = vec![commit.subject.clone(), commit.author.clone(), date_text(commit.time)];
            words.extend(marks.iter().map(Mark::words));
            if commit.parents.len() > 1 {
                words.push(t("merge").into());
            }
            words.join(", ")
        }
    }
}
