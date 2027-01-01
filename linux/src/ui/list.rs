//! The file list of a panel. It draws only the rows on the screen, in one pass and without a widget per cell,
//! so showing a folder costs the same for ten files and for a hundred thousand.

use super::icons::draw_file;
use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk, pango};
use margib_core::folder::{By, Compared, Folder, Item, Mark, SharedFolder, Sort, Way, mode_text};
use margib_core::names::{date_text, size_text, strip_diacritics};
use margib_core::store::TAGS;
use margib_core::text::t;
use margib_core::theme::Color;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::{Duration, Instant};

const HEADER: f64 = 28.0;
const INSET: f64 = 4.0;
const GAP: f64 = 8.0;
/// The size of the titles, and the room for the arrow of the order
const TITLE: f64 = 11.5;
const ARROW: f64 = 12.0;
/// The room for a sign of Git
const MARK: f64 = 18.0;
const MIN_NAME: f64 = 130.0;
const MIN_COLUMN: f64 = 36.0;
/// Letters typed with shorter breaks are one word
const TYPING: Duration = Duration::from_millis(1000);

struct Column {
    by: By,
    title: &'static str,
    right: bool,
}

const COLUMNS: [Column; 5] = [
    Column { by: By::Name, title: "Name", right: false },
    Column { by: By::Extension, title: "Ext", right: false },
    Column { by: By::Size, title: "Size", right: true },
    Column { by: By::Modified, title: "Modified", right: false },
    Column { by: By::Mode, title: "Attr", right: false },
];

/// In a narrow panel less important columns give way first.
const LEAVING: [usize; 4] = [4, 1, 3, 2];

pub const WIDTHS: [f64; 5] = [0.0, 58.0, 80.0, 126.0, 78.0];

pub enum Event {
    /// Other rows are selected, or the cursor has moved
    Selection,
    /// Several rows were selected, and only one will be
    Clearing,
    Sort(By),
    Activate,
    /// The number of the item that was clicked with the middle button
    Middle(u32),
    Menu(f64, f64),
    ColumnsResized,
    Focus,
}

/// Where a list was scrolled to and what was under the cursor.
#[derive(Clone, Default)]
pub struct Place {
    pub cursor: Option<std::ffi::OsString>,
    pub scroll: f64,
}

pub struct State {
    folder: SharedFolder,
    /// Numbers of the items in the order of the rows
    rows: Vec<u32>,
    /// For each item of the folder
    selected: Vec<bool>,
    count: usize,
    focus: Option<usize>,
    anchor: usize,
    /// Rows are being marked with Insert, so arrows only move the cursor
    marking: bool,
    hover: Option<usize>,
    message: String,
    busy: String,
    sort: Sort,
    active: bool,
    biggest: i64,
    font_size: f64,
    widths: [f64; 5],
    attributes: bool,
    tip_delay: Duration,
    /// The folder is in a Git repository, so names leave room for its signs
    versioned: bool,
    /// In a website, with a place for what has to go to the server or from it
    paired: bool,
    /// The beginning of a name that is being typed, and when its last letter came
    typed: Option<(String, Instant)>,
}

impl Default for State {
    fn default() -> Self {
        State {
            folder: Default::default(),
            rows: Vec::new(),
            selected: Vec::new(),
            count: 0,
            focus: None,
            anchor: 0,
            marking: false,
            hover: None,
            message: String::new(),
            busy: String::new(),
            sort: Sort { by: By::Name, descending: false, folders_first: true },
            active: false,
            biggest: 1,
            font_size: 12.0,
            widths: WIDTHS,
            attributes: true,
            versioned: false,
            paired: false,
            tip_delay: Duration::from_millis(400),
            typed: None,
        }
    }
}

impl State {
    fn row_height(&self) -> f64 {
        (self.font_size * 1.3 + 9.0).round()
    }

    fn item(&self, row: usize) -> Option<&Item> {
        self.rows.get(row).map(|i| &self.folder.items[*i as usize])
    }

    /// Marks or unmarks the row under the cursor and keeps the other marks. Gives the row, and whether it is marked now.
    fn mark(&mut self) -> Option<(usize, bool)> {
        let focus = self.focus?;
        if !self.marking {
            // Until now the only selected row was just the cursor
            if self.count == 1 {
                self.clear();
            }
            self.marking = true;
        }
        let on = self.item(focus).is_some_and(|i| !i.is_parent) && !self.is_selected(focus);
        self.select(focus, on);
        Some((focus, on))
    }

    fn is_selected(&self, row: usize) -> bool {
        self.rows.get(row).is_some_and(|i| self.selected[*i as usize])
    }

    fn select(&mut self, row: usize, on: bool) {
        let Some(&i) = self.rows.get(row) else { return };
        // The way up is never a part of a larger selection
        if self.selected[i as usize] != on && !(on && self.count > 0 && self.folder.items[i as usize].is_parent) {
            self.selected[i as usize] = on;
            self.count = if on { self.count + 1 } else { self.count - 1 };
        }
    }

    fn clear(&mut self) {
        self.selected.fill(false);
        self.count = 0;
        self.marking = false;
    }

    fn select_only(&mut self, row: usize) {
        self.clear();
        if row < self.rows.len() {
            self.select(row, true);
            self.focus = Some(row);
            self.anchor = row;
        }
    }

    fn select_range(&mut self, to: usize, keep: bool) {
        if !keep {
            self.clear();
        }
        self.marking = false;
        let from = self.anchor.min(self.rows.len().saturating_sub(1));
        for row in from.min(to)..=from.max(to) {
            if self.item(row).is_some_and(|i| !i.is_parent) {
                self.select(row, true);
            }
        }
        self.focus = Some(to);
    }

    /// Left edges and widths of the columns; a width of 0 hides one.
    fn layout(&self, width: f64) -> [(f64, f64); 5] {
        let mut wide = self.widths;
        if !self.attributes {
            wide[4] = 0.0;
        }
        let room = width - INSET * 2.0;
        for leaving in LEAVING {
            if room - wide[1..].iter().sum::<f64>() >= MIN_NAME {
                break;
            }
            wide[leaving] = 0.0;
        }
        wide[0] = (room - wide[1..].iter().sum::<f64>()).max(0.0);
        let mut x = INSET;
        wide.map(|w| {
            x += w;
            (x - w, w)
        })
    }
}

type Handler = Rc<dyn Fn(Event)>;

mod imp {
    use super::*;

    pub struct FileList {
        pub state: RefCell<State>,
        pub handler: RefCell<Option<Handler>>,
        pub tip: RefCell<Option<Rc<dyn Fn(u32) -> String>>>,
        pub adjustment: gtk::Adjustment,
        pub bar: gtk::Scrollbar,
        pub text: RefCell<Option<pango::Layout>>,
        pub press: Cell<Option<(usize, bool)>>,
        pub resizing: Cell<Option<(usize, f64)>>,
        pub glide: RefCell<Option<gtk::TickCallbackId>>,
        pub tip_timer: RefCell<Option<glib::SourceId>>,
        pub tip_row: Cell<Option<usize>>,
    }

    impl Default for FileList {
        fn default() -> Self {
            let adjustment = gtk::Adjustment::default();
            FileList {
                bar: gtk::Scrollbar::new(gtk::Orientation::Vertical, Some(&adjustment)),
                adjustment,
                state: Default::default(),
                handler: Default::default(),
                tip: Default::default(),
                text: Default::default(),
                press: Default::default(),
                resizing: Default::default(),
                glide: Default::default(),
                tip_timer: Default::default(),
                tip_row: Default::default(),
            }
        }
    }

    #[glib::object_subclass]
    impl ObjectSubclass for FileList {
        const NAME: &'static str = "MarGibFileList";
        type Type = super::FileList;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("filelist");
            class.set_accessible_role(gtk::AccessibleRole::List);
        }
    }

    impl ObjectImpl for FileList {
        fn constructed(&self) {
            self.parent_constructed();
            let widget = self.obj();
            widget.set_focusable(true);
            widget.set_hexpand(true);
            widget.set_vexpand(true);
            widget.set_overflow(gtk::Overflow::Hidden);
            widget.set_has_tooltip(true);
            self.bar.set_parent(&*widget);
            self.adjustment.connect_value_changed(glib::clone!(
                #[weak]
                widget,
                move |_| {
                    widget.hide_tip();
                    widget.queue_draw();
                }
            ));
            widget.add_controllers();
        }

        fn dispose(&self) {
            self.bar.unparent();
        }
    }

    impl WidgetImpl for FileList {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            if orientation == gtk::Orientation::Horizontal { (180, 300, -1, -1) } else { (90, 200, -1, -1) }
        }

        fn size_allocate(&self, width: i32, height: i32, _: i32) {
            let wide = self.bar.measure(gtk::Orientation::Horizontal, -1).1;
            let place = gtk::Allocation::new(width - wide, HEADER as i32, wide, (height - HEADER as i32).max(0));
            self.obj().update_scroll(height as f64);
            self.bar.size_allocate(&place, -1);
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            self.obj().draw(snapshot);
            self.obj().snapshot_child(&self.bar, snapshot);
        }
    }
}

glib::wrapper! {
    pub struct FileList(ObjectSubclass<imp::FileList>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

/// The letter and the color of a sign.
pub fn sign_name(mark: Mark) -> &'static str {
    match mark {
        Mark::None => "",
        Mark::Changed => "changed",
        Mark::New => "new|file",
        Mark::Renamed => "renamed",
        Mark::Conflict => "conflict",
        Mark::Inside => "changes inside",
        Mark::Ignored => "ignored",
    }
}

/// The same in words.
pub fn way_name(way: Way) -> &'static str {
    match way {
        Way::None => "",
        Way::Up => "to send",
        Way::Down => "newer on the server",
        Way::Both => "needs your decision",
        Way::Skipped => "never sent",
    }
}

fn way_of(way: Way, c: &margib_core::theme::Colors) -> Option<(&'static str, Color)> {
    match way {
        Way::None | Way::Skipped => None,
        Way::Up => Some(("↑", c.accent)),
        Way::Down => Some(("↓", c.info)),
        Way::Both => Some(("!", c.bad)),
    }
}

pub fn sign_of(mark: Mark, c: &margib_core::theme::Colors) -> Option<(&'static str, Color)> {
    match mark {
        Mark::None | Mark::Ignored => None,
        Mark::Changed => Some(("M", c.warn)),
        Mark::New => Some(("N", c.good)),
        Mark::Renamed => Some(("R", c.info)),
        Mark::Conflict => Some(("!", c.bad)),
        Mark::Inside => Some(("•", c.warn)),
    }
}

/// One color pencil for the rows of a frame.
struct Pen<'a> {
    snapshot: &'a gtk::Snapshot,
    layout: pango::Layout,
}

impl Pen<'_> {
    fn text(&self, text: &str, x: f64, middle: f64, width: f64, color: Color, right: bool) {
        if width < 4.0 || text.is_empty() {
            return;
        }
        self.layout.set_text(text);
        self.layout.set_width((width * pango::SCALE as f64) as i32);
        self.layout.set_alignment(if right { pango::Alignment::Right } else { pango::Alignment::Left });
        let height = self.layout.pixel_size().1 as f64;
        self.snapshot.save();
        self.snapshot.translate(&graphene::Point::new(x as f32, (middle - height / 2.0).round() as f32));
        self.snapshot.append_layout(&self.layout, &rgba(color));
        self.snapshot.restore();
    }

    fn size(&self, size: f64, weight: pango::Weight) {
        let mut font = self.layout.font_description().unwrap_or_default();
        font.set_absolute_size(size * pango::SCALE as f64);
        font.set_weight(weight);
        self.layout.set_font_description(Some(&font));
    }

    fn weight(&self, weight: pango::Weight) {
        let mut font = self.layout.font_description().unwrap_or_default();
        font.set_weight(weight);
        self.layout.set_font_description(Some(&font));
    }

    fn block(&self, color: Color, x: f64, y: f64, w: f64, h: f64, radius: f32) {
        let area = graphene::Rect::new(x as f32, y as f32, w as f32, h as f32);
        if radius > 0.0 {
            self.snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, radius));
            self.snapshot.append_color(&rgba(color), &area);
            self.snapshot.pop();
        } else {
            self.snapshot.append_color(&rgba(color), &area);
        }
    }

    fn frame(&self, color: Color, x: f64, y: f64, w: f64, h: f64, radius: f32) {
        let area = gsk::RoundedRect::from_rect(graphene::Rect::new(x as f32, y as f32, w as f32, h as f32), radius);
        self.snapshot.append_border(&area, &[1.0; 4], &[rgba(color); 4]);
    }

    fn lines(&self, color: Color, width: f32, points: &[(f64, f64)]) {
        let path = gsk::PathBuilder::new();
        for (n, (x, y)) in points.iter().enumerate() {
            if n == 0 { path.move_to(*x as f32, *y as f32) } else { path.line_to(*x as f32, *y as f32) }
        }
        let stroke = gsk::Stroke::builder(width).line_cap(gsk::LineCap::Round).line_join(gsk::LineJoin::Round).build();
        self.snapshot.append_stroke(&path.to_path(), &stroke, &rgba(color));
    }
}

impl Default for FileList {
    fn default() -> Self {
        glib::Object::new()
    }
}

impl FileList {
    // ── Contents ──

    pub fn connect(&self, handler: impl Fn(Event) + 'static) {
        *self.imp().handler.borrow_mut() = Some(Rc::new(handler));
    }

    pub fn set_tip(&self, tip: impl Fn(u32) -> String + 'static) {
        *self.imp().tip.borrow_mut() = Some(Rc::new(tip));
    }

    fn tell(&self, event: Event) {
        let handler = self.imp().handler.borrow().clone();
        if let Some(handler) = handler {
            handler(event);
        }
    }

    /// Several marked rows are about to become one, which may be a slip of the hand.
    fn tell_clearing(&self) {
        if self.is_marking() {
            self.tell(Event::Clearing);
        }
    }

    /// Changes something and draws the list again.
    fn change<T>(&self, change: impl FnOnce(&mut State) -> T) -> T {
        let result = change(&mut self.imp().state.borrow_mut());
        self.queue_draw();
        result
    }

    /// Shows a folder. The same items in a new order keep the selection.
    pub fn show(&self, folder: SharedFolder, rows: Vec<u32>, sort: Sort, message: &str) {
        self.hide_tip();
        self.change(|s| {
            let same = std::sync::Arc::ptr_eq(&s.folder, &folder);
            let focused = s.focus.and_then(|f| s.rows.get(f)).copied().filter(|_| same);
            if !same {
                s.selected = vec![false; folder.items.len()];
                (s.count, s.marking) = (0, false);
            }
            s.biggest = folder.biggest();
            (s.folder, s.rows, s.sort, s.message) = (folder, rows, sort, message.to_string());
            if same {
                // What the filter hides must not be deleted by mistake
                let mut shown = vec![false; s.selected.len()];
                s.rows.iter().for_each(|i| shown[*i as usize] = true);
                s.selected.iter_mut().zip(shown).for_each(|(on, shown)| *on &= shown);
                s.count = s.selected.iter().filter(|on| **on).count();
            }
            let row = focused.and_then(|f| s.rows.iter().position(|r| *r == f)).unwrap_or(0);
            s.focus = (!s.rows.is_empty()).then_some(row);
            s.anchor = row;
            s.hover = None;
        });
        self.update_scroll(self.height() as f64);
    }

    /// Sizes have changed, the rows are the same.
    pub fn refresh(&self) {
        self.change(|s| s.biggest = s.folder.biggest());
    }

    pub fn set_busy(&self, text: &str) {
        if self.imp().state.borrow().busy != text {
            self.change(|s| s.busy = text.to_string());
        }
    }

    pub fn set_active(&self, active: bool) {
        self.change(|s| s.active = active);
    }

    /// Room for the signs of Git, which come later than the files.
    pub fn set_paired(&self, paired: bool) {
        self.change(|s| s.paired = paired);
    }
    pub fn set_versioned(&self, versioned: bool) {
        self.change(|s| s.versioned = versioned);
    }

    pub fn set_look(&self, font_size: f64, mut widths: [f64; 5], attributes: bool, tip_delay: Duration) {
        // A title that is long in this language has room, with the arrow beside it, until somebody chooses a width
        let layout = self.create_pango_layout(None);
        layout.set_font_description(self.pango_context().font_description().as_ref());
        Pen { snapshot: &gtk::Snapshot::new(), layout: layout.clone() }.size(TITLE, pango::Weight::Semibold);
        for n in 1..5 {
            if widths[n] == WIDTHS[n] {
                layout.set_text(t(COLUMNS[n].title));
                widths[n] = widths[n].max(layout.pixel_size().0 as f64 + GAP * 2.0 + ARROW + 1.0);
            }
        }
        self.change(|s| (s.font_size, s.widths, s.attributes, s.tip_delay) = (font_size, widths, attributes, tip_delay));
        self.update_scroll(self.height() as f64);
    }

    pub fn widths(&self) -> [f64; 5] {
        self.imp().state.borrow().widths
    }

    pub fn folder(&self) -> SharedFolder {
        self.imp().state.borrow().folder.clone()
    }

    /// How many rows the filter has left, without the way up.
    pub fn shown(&self) -> usize {
        let s = self.imp().state.borrow();
        s.rows.len() - s.item(0).is_some_and(|i| i.is_parent) as usize
    }

    /// Numbers of the selected items in the order in which they are displayed, without the way up.
    pub fn selected(&self) -> Vec<u32> {
        let s = self.imp().state.borrow();
        if s.count == 0 {
            return Vec::new();
        }
        s.rows.iter().copied().filter(|i| s.selected[*i as usize] && !s.folder.items[*i as usize].is_parent).collect()
    }

    /// The item under the cursor when it is selected, otherwise the first selected one.
    pub fn current(&self) -> Option<u32> {
        let s = self.imp().state.borrow();
        let focus = s.focus.filter(|f| s.is_selected(*f)).map(|f| s.rows[f]);
        focus.or_else(|| s.rows.iter().copied().find(|i| s.selected[*i as usize]))
    }

    /// Several rows are selected, or one was marked on purpose.
    pub fn is_marking(&self) -> bool {
        let s = self.imp().state.borrow();
        s.marking || s.count > 1
    }

    pub fn cursor(&self) -> usize {
        self.imp().state.borrow().focus.unwrap_or(0)
    }

    pub fn place(&self) -> Place {
        let s = self.imp().state.borrow();
        let cursor = s.focus.and_then(|f| s.item(f)).map(|i| s.folder.raw_name(i).to_os_string());
        Place { cursor, scroll: self.imp().adjustment.value() }
    }

    /// Puts the cursor on a name, or on a row when there is no such name.
    pub fn go_to(&self, name: Option<&std::ffi::OsStr>, row: usize, scroll: Option<f64>) {
        let target = self.change(|s| {
            let found = name.and_then(|n| s.rows.iter().position(|i| s.folder.raw_name(&s.folder.items[*i as usize]) == n));
            let target = found.unwrap_or(row).min(s.rows.len().saturating_sub(1));
            s.select_only(target);
            target
        });
        if let Some(scroll) = scroll {
            self.imp().adjustment.set_value(scroll);
        }
        self.scroll_to(target);
        self.tell(Event::Selection);
    }

    /// Numbers of the items in the order in which they are displayed.
    pub fn rows(&self) -> Vec<u32> {
        self.imp().state.borrow().rows.clone()
    }

    /// Moves the cursor to an item. What is marked stays marked.
    pub fn point_to(&self, is_it: impl Fn(&Folder, &Item) -> bool) {
        let found = self.change(|s| {
            let row = s.rows.iter().position(|i| is_it(&s.folder, &s.folder.items[*i as usize]))?;
            if s.marking || s.count > 1 {
                s.focus = Some(row);
            } else {
                s.select_only(row);
            }
            Some(row)
        });
        if let Some(row) = found {
            self.scroll_to(row);
            self.tell(Event::Selection);
        }
    }

    /// Goes to the next name that begins with the letters typed in a row. The same letter again goes on to the next one.
    pub fn jump_to(&self, letter: char) {
        let target = self.change(|s| {
            let small = strip_diacritics(&letter.to_lowercase().to_string());
            let typed = s.typed.take().filter(|t| t.1.elapsed() < TYPING).map(|t| t.0).unwrap_or_default();
            let is_repeated = typed == small;
            let typed = if is_repeated { typed } else { typed + &small };
            let length = typed.chars().count();
            // A longer beginning may still fit the row where the cursor is
            let first = s.focus.unwrap_or(0) + usize::from(length == 1);
            let begins = |row: &usize| {
                let item = &s.folder.items[s.rows[*row] as usize];
                !item.is_parent && strip_diacritics(&s.folder.name(item).chars().take(length).collect::<String>()).to_lowercase() == typed
            };
            let count = s.rows.len();
            let found = (first..count).chain(0..first.min(count)).find(begins);
            s.typed = Some((typed, Instant::now()));
            if let Some(row) = found {
                s.select_only(row);
            }
            found
        });
        if let Some(row) = target {
            self.scroll_to(row);
            self.tell(Event::Selection);
        }
    }

    /// Selects exactly the items for which the answer is yes.
    pub fn select_where(&self, wanted: impl Fn(&Folder, &Item, bool) -> bool) {
        self.change(|s| {
            let on: Vec<bool> =
                s.rows.iter().map(|i| (&s.folder.items[*i as usize], s.selected[*i as usize])).map(|(item, was)| !item.is_parent && wanted(&s.folder, item, was)).collect();
            s.clear();
            for (row, on) in on.into_iter().enumerate() {
                if on {
                    s.select(row, true);
                }
            }
            s.marking = s.count > 0;
        });
        self.tell(Event::Selection);
    }

    /// Insert: marks or unmarks the row under the cursor, keeps the other marks and goes one row down.
    pub fn mark_and_go_down(&self) {
        let target = self.change(|s| {
            let Some((focus, _)) = s.mark() else { return 0 };
            let next = (focus + 1).min(s.rows.len() - 1);
            (s.focus, s.anchor) = (Some(next), next);
            next
        });
        self.scroll_to(target);
        self.tell(Event::Selection);
    }

    /// The same without moving. Gives the item when it is marked now.
    pub fn mark_here(&self) -> Option<usize> {
        let marked = self.change(|s| s.mark().and_then(|(focus, on)| s.rows.get(focus).copied().filter(|_| on)));
        self.tell(Event::Selection);
        marked.map(|n| n as usize)
    }

    pub fn item_at(&self, x: f64, y: f64) -> Option<u32> {
        self.row_at(x, y).map(|r| self.imp().state.borrow().rows[r])
    }

    // ── Geometry ──

    fn list_width(&self) -> f64 {
        let bar = &self.imp().bar;
        self.width() as f64 - if bar.is_visible() { bar.width() as f64 } else { 0.0 }
    }

    fn update_scroll(&self, height: f64) {
        let (rows, row) = {
            let s = self.imp().state.borrow();
            (s.rows.len() as f64, s.row_height())
        };
        let view = (height - HEADER).max(0.0);
        let all = rows * row;
        let adjustment = &self.imp().adjustment;
        adjustment.configure(adjustment.value().clamp(0.0, (all - view).max(0.0)), 0.0, all.max(view), row, (view - row).max(row), view);
        self.imp().bar.set_opacity(if all > view + 0.5 { 1.0 } else { 0.0 });
        self.imp().bar.set_sensitive(all > view + 0.5);
    }

    fn row_at(&self, x: f64, y: f64) -> Option<usize> {
        let s = self.imp().state.borrow();
        if y < HEADER || y >= self.height() as f64 || x < 0.0 || x >= self.list_width() {
            return None;
        }
        let row = ((y - HEADER + self.imp().adjustment.value()) / s.row_height()) as usize;
        (row < s.rows.len()).then_some(row)
    }

    fn scroll_to(&self, row: usize) {
        let height = self.imp().state.borrow().row_height();
        self.imp().adjustment.clamp_page(row as f64 * height, (row + 1) as f64 * height);
    }

    fn edge_at(&self, x: f64, y: f64) -> Option<usize> {
        let layout = self.imp().state.borrow().layout(self.list_width());
        (1..5).find(|c| y < HEADER && layout[*c].1 > 0.0 && (x - layout[*c].0).abs() <= 4.0)
    }

    // ── Drawing ──

    fn draw(&self, snapshot: &gtk::Snapshot) {
        let s = self.imp().state.borrow();
        let theme = theme();
        let c = &theme.color;
        let (width, height) = (self.list_width(), self.height() as f64);
        let layout = self.imp().text.borrow_mut().get_or_insert_with(|| self.create_pango_layout(None)).clone();
        layout.set_single_paragraph_mode(true);
        layout.set_ellipsize(pango::EllipsizeMode::End);
        layout.set_font_description(self.pango_context().font_description().as_ref());
        let pen = Pen { snapshot, layout };
        let columns = s.layout(width);

        pen.size(TITLE, pango::Weight::Semibold);
        self.draw_header(&pen, &s, &columns, c);

        snapshot.push_clip(&graphene::Rect::new(0.0, HEADER as f32, self.width() as f32, (height - HEADER) as f32));
        let row_height = s.row_height();
        let scroll = self.imp().adjustment.value();
        let first = (scroll / row_height) as usize;
        let last = (((scroll + height - HEADER) / row_height) as usize + 1).min(s.rows.len());
        pen.size(s.font_size, pango::Weight::Normal);
        for row in first..last {
            let y = (HEADER + row as f64 * row_height - scroll).round();
            self.draw_row(&pen, &s, &columns, c, row, y);
        }
        if !s.message.is_empty() {
            // A whole sentence, also in a narrow panel
            pen.layout.set_height(-6);
            pen.layout.set_text(&s.message);
            pen.layout.set_width(((width - 24.0) * pango::SCALE as f64) as i32);
            let (height, lines) = (pen.layout.pixel_size().1 as f64, pen.layout.line_count().max(1) as f64);
            let middle = HEADER + row_height * (s.rows.len() + 1) as f64 + (height - height / lines) / 2.0;
            pen.text(&s.message, INSET + GAP, middle, width - 24.0, c.dim, false);
            pen.layout.set_height(-1);
        }
        if !s.busy.is_empty() {
            pen.layout.set_text(&s.busy);
            pen.layout.set_width(-1);
            let wide = (pen.layout.pixel_size().0 as f64 + 32.0).min(width - 24.0);
            let (x, y) = (((width - wide) / 2.0).round(), (HEADER + row_height * 1.5).round());
            pen.block(c.popup, x, y, wide, row_height + 8.0, 8.0);
            pen.frame(c.accent, x, y, wide, row_height + 8.0, 8.0);
            pen.text(&s.busy, x + 16.0, y + row_height / 2.0 + 4.0, wide - 32.0 + 1.0, c.text, false);
        }
        snapshot.pop();
    }

    fn draw_header(&self, pen: &Pen, s: &State, columns: &[(f64, f64); 5], c: &margib_core::theme::Colors) {
        let middle = HEADER / 2.0;
        for (n, (column, (x, width))) in COLUMNS.iter().zip(columns).enumerate() {
            if *width <= 0.0 {
                continue;
            }
            let sorted = column.by == s.sort.by;
            let arrow = if sorted { ARROW } else { 0.0 };
            pen.text(t(column.title), x + GAP, middle, width - GAP * 2.0 - arrow, if sorted { c.text } else { c.dim }, column.right);
            if sorted {
                let (x, d) = (x + width - GAP - 7.0, if s.sort.descending { 1.8 } else { -1.8 });
                pen.lines(c.accent, 1.5, &[(x, middle - d), (x + 3.5, middle + d), (x + 7.0, middle - d)]);
            }
            if n > 0 {
                pen.block(c.control, x.round(), 7.0, 1.0, HEADER - 14.0, 0.0);
            }
        }
        pen.block(c.border, 0.0, HEADER - 1.0, self.width() as f64, 1.0, 0.0);
    }

    fn draw_row(&self, pen: &Pen, s: &State, columns: &[(f64, f64); 5], c: &margib_core::theme::Colors, row: usize, y: f64) {
        let Some(item) = s.item(row) else { return };
        let selected = s.is_selected(row);
        let strong = selected && s.active;
        let height = s.row_height();
        let width = self.list_width() - INSET * 2.0;
        let fill = match item.compared() {
            _ if strong => Some(c.selection),
            _ if selected => Some(c.selection_idle),
            Compared::OnlyHere => Some(c.unique),
            Compared::Newer => Some(c.newer),
            Compared::Different => Some(c.different),
            Compared::Same | Compared::LineEnds if s.hover == Some(row) => Some(c.row_hover),
            Compared::Same | Compared::LineEnds => (row % 2 == 1).then_some(c.stripe),
        };
        if let Some(fill) = fill {
            pen.block(fill, INSET, y, width, height, 5.0);
        }
        if s.focus == Some(row) && s.active && (!selected || s.marking) {
            pen.frame(if strong { c.selection_text } else { c.accent }, INSET, y, width, height, 5.0);
        }
        let mark = item.mark();
        // What Git ignores, and what is never sent, stands back
        let faint = (mark == Mark::Ignored || item.way() == Way::Skipped) && !strong;
        if faint {
            pen.snapshot.push_opacity(0.5);
        }
        let main = if strong { c.selection_text } else { c.text };
        let side = if strong { c.selection_text } else { c.dim };
        let middle = y + height / 2.0;
        let icon = (s.font_size * 1.45).round();
        let (name_x, name_width) = columns[0];
        let icon_x = name_x + GAP - 2.0;
        if item.is_parent {
            let x = icon_x + icon / 2.0;
            pen.lines(side, 1.5, &[(x, middle + 5.0), (x, middle - 5.0)]);
            pen.lines(side, 1.5, &[(x - 4.0, middle - 1.0), (x, middle - 5.0), (x + 4.0, middle - 1.0)]);
        } else {
            if item.is_hidden {
                pen.snapshot.push_opacity(0.55);
            }
            draw_file(pen.snapshot, &theme(), item.kind, icon_x as f32, (middle - icon / 2.0).round() as f32, icon as f32, strong);
            if item.is_hidden {
                pen.snapshot.pop();
            }
        }
        let text_x = icon_x + icon + 8.0;
        let mut name_end = name_x + name_width - GAP;
        if s.paired {
            name_end -= MARK;
            if let Some((sign, color)) = way_of(item.way(), c) {
                let color = if strong { c.selection_text } else { color.readable(fill.unwrap_or(c.bg), 4.5) };
                pen.weight(pango::Weight::Bold);
                pen.text(sign, name_end + 4.0, middle, MARK, color, false);
                pen.weight(pango::Weight::Normal);
            }
        }
        if s.versioned {
            name_end -= MARK;
            if let Some((sign, color)) = sign_of(mark, c) {
                // Readable on every stripe and on the colors of compared files
                let color = if strong { c.selection_text } else { color.readable(fill.unwrap_or(c.bg), 4.5) };
                if mark == Mark::Inside {
                    pen.block(color, name_end + MARK / 2.0 + 1.0, middle - 2.5, 5.0, 5.0, 2.5);
                } else {
                    pen.weight(pango::Weight::Bold);
                    pen.text(sign, name_end + 4.0, middle, MARK, color, false);
                    pen.weight(pango::Weight::Normal);
                }
            }
        }
        let mut text_width = name_end - text_x;
        if item.is_link {
            // A small arrow, as everywhere on this system
            text_width -= 14.0;
            let x = name_end - 9.0;
            pen.lines(side, 1.2, &[(x, middle + 3.5), (x + 7.0, middle - 3.5)]);
            pen.lines(side, 1.2, &[(x + 2.0, middle - 3.5), (x + 7.0, middle - 3.5), (x + 7.0, middle + 1.5)]);
        }
        if item.tag() > 0 {
            text_width -= 14.0;
            pen.block(Color::hex(TAGS[item.tag() as usize].1), text_x + text_width + 5.0, middle - 4.0, 8.0, 8.0, 4.0);
        }
        if item.has_copy {
            text_width -= 16.0;
            let x = text_x + text_width + 4.0;
            pen.lines(if strong { side } else { c.good }, 1.6, &[(x, middle), (x + 3.5, middle + 3.5), (x + 10.0, middle - 4.0)]);
        }
        pen.text(&s.folder.name(item), text_x, middle, text_width, main, false);
        if item.is_parent {
            return;
        }
        let size = item.size();
        let cell = |n: usize, text: &str| pen.text(text, columns[n].0 + GAP, middle, columns[n].1 - GAP * 2.0, side, COLUMNS[n].right);
        cell(1, s.folder.extension(item));
        cell(2, &if size >= 0 { size_text(size) } else { String::new() });
        cell(3, &date_text(item.modified));
        if s.folder.place.is_none() {
            cell(4, &mode_text(item.mode));
        }
        let part = size as f64 / s.biggest as f64;
        if columns[2].1 > 0.0 && part >= 0.03 {
            let wide = ((columns[2].1 - GAP * 2.0) * part).max(3.0);
            pen.block(if strong { side } else { c.size_bar }, columns[2].0 + columns[2].1 - GAP - wide, y + height - 3.5, wide, 2.0, 1.0);
        }
        if faint {
            pen.snapshot.pop();
        }
    }

    // ── Keyboard and mouse ──

    fn key(&self, key: gdk::Key, state: gdk::ModifierType) -> glib::Propagation {
        let (shift, ctrl) = (state.contains(gdk::ModifierType::SHIFT_MASK), state.contains(gdk::ModifierType::CONTROL_MASK));
        let (count, focus, page) = {
            let s = self.imp().state.borrow();
            (s.rows.len(), s.focus.unwrap_or(0), (((self.height() as f64 - HEADER) / s.row_height()) as usize).saturating_sub(1).max(1))
        };
        if count == 0 || state.contains(gdk::ModifierType::ALT_MASK) {
            return glib::Propagation::Proceed;
        }
        let target = match key {
            gdk::Key::Up | gdk::Key::KP_Up => focus.saturating_sub(1),
            gdk::Key::Down | gdk::Key::KP_Down => focus + 1,
            gdk::Key::Page_Up | gdk::Key::KP_Page_Up => focus.saturating_sub(page),
            gdk::Key::Page_Down | gdk::Key::KP_Page_Down => focus + page,
            gdk::Key::Home | gdk::Key::KP_Home => 0,
            gdk::Key::End | gdk::Key::KP_End => count - 1,
            _ => return glib::Propagation::Proceed,
        };
        let target = target.min(count - 1);
        if !shift && !ctrl && !self.imp().state.borrow().marking {
            self.tell_clearing();
        }
        self.change(|s| {
            if shift {
                s.select_range(target, ctrl);
            } else if ctrl || s.marking {
                (s.focus, s.anchor) = (Some(target), target);
            } else {
                s.select_only(target);
            }
        });
        self.scroll_to(target);
        self.tell(Event::Selection);
        glib::Propagation::Stop
    }

    fn press(&self, times: i32, x: f64, y: f64, state: gdk::ModifierType) {
        self.grab_focus();
        self.hide_tip();
        if y < HEADER {
            let layout = self.imp().state.borrow().layout(self.list_width());
            if let Some(edge) = self.edge_at(x, y) {
                self.imp().resizing.set(Some((edge, x + self.imp().state.borrow().widths[edge])));
            } else if let Some(n) = layout.iter().position(|(left, width)| *width > 0.0 && x >= *left && x < left + width) {
                self.tell(Event::Sort(COLUMNS[n].by));
            }
            return;
        }
        let Some(row) = self.row_at(x, y) else { return };
        if times == 2 {
            self.imp().press.set(None);
            return self.tell(Event::Activate);
        }
        let (shift, ctrl) = (state.contains(gdk::ModifierType::SHIFT_MASK), state.contains(gdk::ModifierType::CONTROL_MASK));
        if !shift && !ctrl && !self.imp().state.borrow().is_selected(row) {
            self.tell_clearing();
        }
        let later = self.change(|s| {
            if shift {
                s.select_range(row, ctrl);
            } else if ctrl {
                s.marking = false;
                if s.item(row).is_some_and(|i| !i.is_parent) {
                    let on = !s.is_selected(row);
                    s.select(row, on);
                }
                (s.focus, s.anchor) = (Some(row), row);
            } else if s.count > 1 && s.is_selected(row) {
                return true; // perhaps all of them will be dragged
            } else {
                s.select_only(row);
            }
            false
        });
        self.imp().press.set(Some((row, later)));
        if !later {
            self.tell(Event::Selection);
        }
    }

    fn release(&self, x: f64, y: f64) {
        if self.imp().resizing.take().is_some() {
            return self.tell(Event::ColumnsResized);
        }
        if let Some((row, true)) = self.imp().press.take()
            && self.row_at(x, y) == Some(row)
        {
            self.tell_clearing();
            self.change(|s| s.select_only(row));
            self.tell(Event::Selection);
        }
    }

    /// Whether the pointer went down on a file, so a drag may begin.
    pub fn may_drag(&self) -> bool {
        self.imp().resizing.get().is_none() && self.imp().press.take().is_some()
    }

    fn motion(&self, x: f64, y: f64) {
        if let Some((edge, start)) = self.imp().resizing.get() {
            let most = self.list_width() / 2.0;
            return self.change(|s| s.widths[edge] = (start - x).max(MIN_COLUMN).min(most));
        }
        self.set_cursor_from_name(self.edge_at(x, y).map(|_| "col-resize"));
        self.set_hover(self.row_at(x, y));
    }

    fn set_hover(&self, row: Option<usize>) {
        if self.imp().state.borrow().hover == row {
            return;
        }
        self.hide_tip();
        let delay = self.change(|s| {
            s.hover = row;
            s.tip_delay
        });
        if row.is_some() {
            let list = self.downgrade();
            let timer = glib::timeout_add_local_once(delay, move || {
                if let Some(list) = list.upgrade() {
                    list.imp().tip_timer.take();
                    list.imp().tip_row.set(row);
                    list.trigger_tooltip_query();
                }
            });
            *self.imp().tip_timer.borrow_mut() = Some(timer);
        }
    }

    fn hide_tip(&self) {
        if let Some(timer) = self.imp().tip_timer.take() {
            timer.remove();
        }
        if self.imp().tip_row.take().is_some() {
            self.trigger_tooltip_query();
        }
    }

    fn scroll_by(&self, pixels: f64) {
        let adjustment = &self.imp().adjustment;
        adjustment.set_value(adjustment.value() + pixels);
    }

    fn stop_gliding(&self) {
        if let Some(id) = self.imp().glide.take() {
            id.remove();
        }
    }

    /// After the fingers have left the touchpad the list goes on for a moment.
    fn glide(&self, speed: f64) {
        let speed = Cell::new(speed);
        let last = Cell::new(0);
        let id = self.add_tick_callback(move |list, clock| {
            let now = clock.frame_time();
            let seconds = if last.get() == 0 { 1.0 / 60.0 } else { (now - last.get()) as f64 / 1e6 };
            last.set(now);
            list.scroll_by(speed.get() * seconds);
            speed.set(speed.get() * (-4.0 * seconds).exp());
            if speed.get().abs() > 20.0 {
                return glib::ControlFlow::Continue;
            }
            if let Some(a) = list.imp().glide.borrow_mut().take() {
                std::mem::forget(a)
            }
            glib::ControlFlow::Break
        });
        *self.imp().glide.borrow_mut() = Some(id);
    }

    fn add_controllers(&self) {
        let list = self;
        let click = gtk::GestureClick::builder().button(0).build();
        click.connect_pressed(glib::clone!(
            #[weak]
            list,
            move |click, times, x, y| {
                list.stop_gliding();
                let state = click.current_event_state();
                match click.current_button() {
                    gdk::BUTTON_PRIMARY => list.press(times, x, y, state),
                    gdk::BUTTON_MIDDLE => {
                        if let Some(item) = list.item_at(x, y) {
                            list.tell(Event::Middle(item));
                        }
                    }
                    gdk::BUTTON_SECONDARY if y >= HEADER => {
                        list.grab_focus();
                        list.hide_tip();
                        if let Some(row) = list.row_at(x, y) {
                            list.change(|s| if s.is_selected(row) { s.focus = Some(row) } else { s.select_only(row) });
                            list.tell(Event::Selection);
                        }
                        list.tell(Event::Menu(x, y));
                    }
                    _ => {}
                }
            }
        ));
        click.connect_released(glib::clone!(
            #[weak]
            list,
            move |_, _, x, y| list.release(x, y)
        ));
        self.add_controller(click);

        let motion = gtk::EventControllerMotion::new();
        motion.connect_motion(glib::clone!(
            #[weak]
            list,
            move |_, x, y| list.motion(x, y)
        ));
        motion.connect_leave(glib::clone!(
            #[weak]
            list,
            move |_| list.set_hover(None)
        ));
        self.add_controller(motion);

        let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL | gtk::EventControllerScrollFlags::KINETIC);
        scroll.connect_scroll(glib::clone!(
            #[weak]
            list,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |scroll, _, dy| {
                list.stop_gliding();
                let step = if scroll.unit() == gdk::ScrollUnit::Wheel { 3.0 * list.imp().state.borrow().row_height() } else { 1.0 };
                list.scroll_by(dy * step);
                glib::Propagation::Stop
            }
        ));
        scroll.connect_decelerate(glib::clone!(
            #[weak]
            list,
            move |scroll, _, speed| {
                if scroll.unit() == gdk::ScrollUnit::Surface {
                    list.glide(speed);
                }
            }
        ));
        self.add_controller(scroll);

        let keys = gtk::EventControllerKey::new();
        keys.connect_key_pressed(glib::clone!(
            #[weak]
            list,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |_, key, _, state| list.key(key, state)
        ));
        self.add_controller(keys);

        let focus = gtk::EventControllerFocus::new();
        focus.connect_enter(glib::clone!(
            #[weak]
            list,
            move |_| list.tell(Event::Focus)
        ));
        self.add_controller(focus);

        self.connect_query_tooltip(|list, _, _, _, tooltip| {
            let Some(row) = list.imp().tip_row.get() else { return false };
            let item = list.imp().state.borrow().rows.get(row).copied();
            let tip = list.imp().tip.borrow().clone();
            match (item, tip) {
                (Some(item), Some(tip)) => {
                    let text = tip(item);
                    tooltip.set_text(Some(&text));
                    !text.is_empty()
                }
                _ => false,
            }
        });
    }
}
