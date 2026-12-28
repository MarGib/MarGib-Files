//! A field with text: numbers of lines, colors of the language, and marks for everything that was found.
//! Only lines on the screen are colored, so a large file opens as fast as a small one.

use super::icons::draw_symbol;
use super::options::CodeOptions;
use super::past::day;
use super::style::{rgba, theme};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{glib, graphene, gsk, pango};
use margib_core::diff::Part;
use margib_core::git::blame::Blame;
use margib_core::git::branches::{color_of, initials};
use margib_core::git::changes::Kind;
use margib_core::names::date_text;
use margib_core::syntax::{Language, ROLES, Role, State, color};
use margib_core::text::t;
use margib_core::theme::{Color, Colors};
use std::cell::{Cell, OnceCell, RefCell};
use std::ops::Range;

/// Characters from the beginning of the text.
pub type Span = Range<i32>;

/// What is known about a line.
#[derive(Clone, Default)]
struct Line {
    /// The state after this line; it counts only when `known`
    end: State,
    known: bool,
    painted: bool,
}

/// What a line of a comparison is, and its numbers before and after.
#[derive(Clone)]
pub struct Row {
    pub kind: Kind,
    pub old: Option<usize>,
    pub new: Option<usize>,
    /// The words that differ from the other version of the line
    pub words: Vec<Part>,
    /// What the language was in the middle of before this line. Without it the lines above say so.
    pub before: Option<State>,
}

/// Lines of a conflict: of one side, of the other one, and those where nothing is chosen yet.
#[derive(Clone, Copy, PartialEq)]
pub enum Band {
    Mine,
    Other,
    Open,
}

/// Behind a line that was added, removed or left out.
fn tint(c: &Colors, kind: Kind) -> Option<Color> {
    match kind {
        Kind::Same | Kind::Missing => None,
        Kind::Gap => Some(c.stripe),
        Kind::Added => Some(c.line(c.good)),
        Kind::Removed => Some(c.line(c.bad)),
    }
}

/// The background of a line. Slanting lines stand where the other version has something and this one has nothing.
fn fill_row(snapshot: &gtk::Snapshot, c: &Colors, kind: Kind, area: &graphene::Rect) {
    if kind == Kind::Missing {
        const STEP: f32 = 7.0;
        let (from, to) = (graphene::Point::new(0.0, 0.0), graphene::Point::new(STEP, STEP));
        let (light, dark) = (rgba(c.bg), rgba(c.stripe));
        let stops = [(0.0, light), (0.5, light), (0.5, dark), (1.0, dark)].map(|(at, color)| gsk::ColorStop::new(at, color));
        snapshot.append_repeating_linear_gradient(area, &from, &to, &stops);
    } else if let Some(fill) = tint(c, kind) {
        snapshot.append_color(&rgba(fill), area);
    }
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct CodeView {
        pub(super) lines: RefCell<Vec<Line>>,
        pub(super) language: Cell<Option<&'static Language>>,
        pub(super) tags: OnceCell<Vec<gtk::TextTag>>,
        /// Words that differ have the color of texts, because their background is stronger
        pub(super) plain: OnceCell<gtk::TextTag>,
        pub(super) theme: Cell<&'static str>,
        pub(super) paint_waits: Cell<bool>,
        pub(super) numbers: Numbers,
        pub(super) found: RefCell<Vec<Span>>,
        pub(super) same_words: RefCell<Vec<Span>>,
        pub(super) brackets: RefCell<Vec<Span>>,
        pub(super) spaces: Cell<bool>,
        pub(super) has_numbers: Cell<bool>,
        /// Lines left out are not a part of the text, and stand back behind it
        pub(super) quiet: OnceCell<gtk::TextTag>,
        pub(super) rows: RefCell<Option<Vec<Row>>>,
        /// The rows are only one of the two versions
        pub(super) is_side: Cell<bool>,
        /// The lines of the difference that the user has come to
        pub(super) current: RefCell<Range<usize>>,
        pub(super) bands: RefCell<Vec<(Range<usize>, Band)>>,
        /// Who changed the lines, next to their numbers
        pub(super) blame: RefCell<Option<Blame>>,
        pub(super) scroll: RefCell<Option<(gtk::Adjustment, glib::SignalHandlerId)>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for CodeView {
        const NAME: &'static str = "MarGibCodeView";
        type Type = super::CodeView;
        type ParentType = gtk::TextView;
    }

    impl ObjectImpl for CodeView {
        fn constructed(&self) {
            self.parent_constructed();
            self.obj().set_up();
        }
    }

    impl WidgetImpl for CodeView {
        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            self.parent_size_allocate(width, height, baseline);
            self.obj().paint_soon();
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            if self.theme.get() != theme().id {
                self.obj().paint_soon();
            }
            self.parent_snapshot(snapshot);
        }
    }

    impl TextViewImpl for CodeView {
        fn snapshot_layer(&self, layer: gtk::TextViewLayer, snapshot: gtk::Snapshot) {
            match layer {
                gtk::TextViewLayer::BelowText => self.obj().draw_marks(&snapshot),
                gtk::TextViewLayer::AboveText if self.spaces.get() => self.obj().draw_spaces(&snapshot),
                _ => {}
            }
        }
    }

    impl ScrollableImpl for CodeView {}

    /// The numbers of the lines, left of the text.
    #[derive(Default)]
    pub struct NumbersInner {
        pub(super) view: glib::WeakRef<super::CodeView>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for NumbersInner {
        const NAME: &'static str = "MarGibLineNumbers";
        type Type = super::Numbers;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for NumbersInner {}

    impl WidgetImpl for NumbersInner {
        fn measure(&self, orientation: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            let width = self.view.upgrade().filter(|_| orientation == gtk::Orientation::Horizontal).map_or(0, |v| v.numbers_width());
            (width, width, -1, -1)
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            if let Some(view) = self.view.upgrade() {
                view.draw_numbers(snapshot);
            }
        }
    }
}

glib::wrapper! {
    pub struct CodeView(ObjectSubclass<imp::CodeView>) @extends gtk::TextView, gtk::Widget,
        @implements gtk::Accessible, gtk::AccessibleText, gtk::Buildable, gtk::ConstraintTarget, gtk::Scrollable;
}

glib::wrapper! {
    pub struct Numbers(ObjectSubclass<imp::NumbersInner>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Default for Numbers {
    fn default() -> Self {
        glib::Object::new()
    }
}

impl Default for CodeView {
    fn default() -> Self {
        glib::Object::new()
    }
}

/// Left of the numbers of a comparison, and the room for its signs.
const ROW_GAP: i32 = 12;
const SIGN_WIDTH: i32 = 24;
/// Around the names of people
const PEOPLE_GAP: i32 = 16;

const OPENING: &str = "([{";
const CLOSING: &str = ")]}";

impl CodeView {
    fn set_up(&self) {
        let imp = self.imp();
        self.add_css_class("code");
        self.set_monospace(true);
        self.set_left_margin(8);
        self.set_right_margin(12);
        self.set_top_margin(6);
        self.set_bottom_margin(6);
        imp.numbers.imp().view.set(Some(self));
        self.set_up_numbers();
        let buffer = self.buffer();
        let tags = ROLES.iter().filter_map(|role| buffer.create_tag(Some(role.name()), &[])).collect();
        let _ = imp.tags.set(tags);
        if let Some(plain) = buffer.create_tag(Some("plain"), &[]) {
            let _ = imp.plain.set(plain);
        }
        if let Some(quiet) = buffer.create_tag(Some("quiet"), &[]) {
            let _ = imp.quiet.set(quiet);
        }
        imp.lines.replace(vec![Line::default()]);

        let changed = |act: fn(&CodeView, i32, i32, i32)| {
            let view = self.downgrade();
            move |line: i32, removed: i32, added: i32| {
                if let Some(view) = view.upgrade() {
                    act(&view, line, removed, added);
                }
            }
        };
        let inserted = changed(CodeView::lines_changed);
        buffer.connect_insert_text(move |_, at, text| inserted(at.line(), 0, text.matches('\n').count() as i32));
        let deleted = changed(CodeView::lines_changed);
        buffer.connect_delete_range(move |_, from, to| deleted(from.line().min(to.line()), (to.line() - from.line()).abs(), 0));
        buffer.connect_changed(glib::clone!(
            #[weak(rename_to = view)]
            self,
            move |buffer| {
                let imp = view.imp();
                // Some characters that are not a usual end of a line also end one
                if imp.lines.borrow().len() != buffer.line_count() as usize {
                    imp.lines.replace(vec![Line::default(); buffer.line_count() as usize]);
                }
                imp.found.borrow_mut().clear();
                imp.same_words.borrow_mut().clear();
                imp.numbers.queue_resize();
                view.paint_soon();
            }
        ));
        buffer.connect_cursor_position_notify(glib::clone!(
            #[weak(rename_to = view)]
            self,
            move |_| {
                view.find_brackets();
                view.queue_draw();
                view.imp().numbers.queue_draw();
            }
        ));
        self.connect_vadjustment_notify(CodeView::follow_scroll);
        self.follow_scroll();
        self.connect_move_cursor(|view, step, _, _| {
            if step == gtk::MovementStep::BufferEnds {
                view.follow_cursor();
            }
        });
    }

    fn follow_scroll(&self) {
        let new = self.vadjustment().map(|adjustment| {
            let view = self.downgrade();
            let id = adjustment.connect_value_changed(move |_| {
                if let Some(view) = view.upgrade() {
                    view.imp().numbers.queue_draw();
                    view.paint_soon();
                }
            });
            (adjustment, id)
        });
        if let Some((adjustment, id)) = self.imp().scroll.replace(new) {
            adjustment.disconnect(id);
        }
    }

    pub fn set_look(&self, o: &CodeOptions) {
        self.set_wrap_mode(if o.wrap { gtk::WrapMode::WordChar } else { gtk::WrapMode::None });
        self.imp().spaces.set(o.spaces);
        self.imp().has_numbers.set(o.numbers);
        self.show_numbers();
        self.queue_draw();
    }

    fn show_numbers(&self) {
        let imp = self.imp();
        let is_there = imp.has_numbers.get() || imp.blame.borrow().is_some();
        self.set_gutter(gtk::TextWindowType::Left, is_there.then_some(&imp.numbers));
        imp.numbers.queue_resize();
        imp.numbers.queue_draw();
    }

    /// The column with the people who changed the lines.
    pub fn set_blame(&self, blame: Option<Blame>) {
        self.imp().numbers.set_has_tooltip(blame.is_some());
        self.imp().numbers.set_cursor_from_name(blame.is_some().then_some("pointer"));
        self.imp().blame.replace(blame);
        self.show_numbers();
    }

    pub fn has_blame(&self) -> bool {
        self.imp().blame.borrow().is_some()
    }

    fn set_up_numbers(&self) {
        let numbers = &self.imp().numbers;
        let view = self.downgrade();
        numbers.connect_query_tooltip(move |_, _, y, _, tip| {
            let Some(view) = view.upgrade() else { return false };
            let blame = view.imp().blame.borrow();
            let Some(blame) = blame.as_ref() else { return false };
            let line = view.line_at(y.into());
            let text = match blame.commit(line) {
                Some(c) => format!("{}\n{} <{}>\n{}", c.subject, c.author, c.email, date_text(c.time)),
                None if line < blame.lines.len() => t("Not committed yet").into(),
                None => return false,
            };
            tip.set_text(Some(&text));
            true
        });
    }

    /// A click on the column gives the identifier of the commit.
    pub fn on_blame(&self, run: impl Fn(&str) + 'static) {
        let click = gtk::GestureClick::new();
        let view = self.downgrade();
        click.connect_released(move |_, _, _, y| {
            let Some(view) = view.upgrade() else { return };
            let id = view.imp().blame.borrow().as_ref().and_then(|b| b.commit(view.line_at(y)).map(|c| c.id.clone()));
            if let Some(id) = id {
                run(&id);
            }
        });
        self.imp().numbers.add_controller(click);
    }

    /// The text shows a comparison: each line has two numbers, a sign and a color.
    pub fn set_rows(&self, rows: Vec<Row>) {
        self.imp().rows.replace(Some(rows));
        self.forget_colors(false);
        self.set_gutter(gtk::TextWindowType::Left, Some(&self.imp().numbers));
        self.imp().numbers.queue_resize();
        self.queue_draw();
    }

    /// The same for one of two versions next to each other: one number, and room where the other one has more lines.
    pub fn set_side(&self, rows: Vec<Row>) {
        self.imp().is_side.set(true);
        self.set_rows(rows);
    }

    pub fn set_bands(&self, bands: Vec<(Range<usize>, Band)>) {
        self.imp().bands.replace(bands);
        self.queue_draw();
    }

    pub fn set_current(&self, lines: Range<usize>) {
        self.imp().current.replace(lines);
        self.imp().numbers.queue_draw();
    }

    /// The line at a height inside of the window.
    pub fn line_at(&self, y: f64) -> usize {
        self.line_at_y(self.window_to_buffer_coords(gtk::TextWindowType::Widget, 0, y as i32).1).0.line() as usize
    }

    /// Brings a line to the upper part of the window.
    pub fn show_line(&self, line: usize) {
        let buffer = self.buffer();
        if let Some(at) = buffer.iter_at_line(line as i32) {
            buffer.place_cursor(&at);
            self.follow_cursor();
        }
    }

    /// Brings a line to the top.
    pub fn show_from(&self, line: usize) {
        let buffer = self.buffer();
        if let Some(at) = buffer.iter_at_line(line as i32) {
            buffer.place_cursor(&at);
            self.scroll_to_mark(&buffer.get_insert(), 0.0, true, 0.0, 0.0);
        }
    }

    /// None for a text without colors.
    pub fn set_language(&self, language: Option<&'static Language>) {
        self.imp().language.set(language);
        self.forget_colors(true);
    }

    pub fn language(&self) -> Option<&'static Language> {
        self.imp().language.get()
    }

    /// The width of a tabulator in characters.
    pub fn set_tab(&self, width: i32) {
        let space = self.create_pango_layout(Some("        ")).size().0 / 8;
        let mut tabs = pango::TabArray::new(1, false);
        tabs.set_tab(0, pango::TabAlign::Left, space * width);
        self.set_tabs(&tabs);
    }

    // ── Colors ──

    fn forget_colors(&self, states: bool) {
        for line in self.imp().lines.borrow_mut().iter_mut() {
            line.painted = false;
            line.known &= !states;
        }
        self.paint_soon();
    }

    fn lines_changed(&self, line: i32, removed: i32, added: i32) {
        let mut lines = self.imp().lines.borrow_mut();
        let at = (line as usize).min(lines.len().saturating_sub(1));
        let last = (at + removed as usize).min(lines.len().saturating_sub(1));
        // The state after the last line that changed is kept, to notice where nothing changes any more
        let mut kept = lines[last].clone();
        (kept.known, kept.painted) = (false, false);
        lines.splice(at..=last, std::iter::repeat_n(Line::default(), added as usize).chain([kept]));
    }

    /// Before the next picture on the screen.
    fn paint_soon(&self) {
        if !self.imp().paint_waits.replace(true) {
            let view = self.downgrade();
            glib::idle_add_local_full(glib::Priority::HIGH_IDLE, move || {
                if let Some(view) = view.upgrade() {
                    view.imp().paint_waits.set(false);
                    view.paint();
                }
                glib::ControlFlow::Break
            });
        }
    }

    fn visible_lines(&self) -> Range<i32> {
        let area = self.visible_rect();
        self.line_at_y(area.y()).0.line()..self.line_at_y(area.y() + area.height()).0.line() + 1
    }

    fn line_text(&self, line: i32) -> glib::GString {
        let buffer = self.buffer();
        let start = buffer.iter_at_line(line).unwrap_or_else(|| buffer.end_iter());
        let mut end = start;
        if !end.ends_line() {
            end.forward_to_line_end();
        }
        buffer.slice(&start, &end, true)
    }

    fn paint(&self) {
        let imp = self.imp();
        let Some(tags) = imp.tags.get() else { return };
        let theme = theme();
        if imp.theme.replace(theme.id) != theme.id {
            for (tag, role) in tags.iter().zip(ROLES) {
                tag.set_foreground_rgba(Some(&rgba(theme.code(role))));
            }
            if let Some(plain) = imp.plain.get() {
                plain.set_foreground_rgba(Some(&rgba(theme.color.text)));
            }
            if let Some(quiet) = imp.quiet.get() {
                quiet.set_foreground_rgba(Some(&rgba(theme.color.dim)));
            }
        }
        let buffer = self.buffer();
        let area = self.visible_lines();
        let mut lines = imp.lines.borrow_mut();
        let last = (area.end as usize + 20).min(lines.len());
        let first = (area.start as usize).saturating_sub(20);
        let rows = imp.rows.borrow();
        let row_at = |n: usize| rows.as_ref().and_then(|r| r.get(n));
        if let Some(language) = imp.language.get().filter(|_| row_at(0).is_none_or(|r| r.before.is_none())) {
            // From the first line that is not known, but only as far as the screen
            let mut pieces = Vec::new();
            for n in 0..last {
                if lines[n].known {
                    continue;
                }
                let before = if n > 0 { lines[n - 1].end.clone() } else { State::None };
                pieces.clear();
                let end = color(language, &self.line_text(n as i32), before, &mut pieces);
                if end != lines[n].end
                    && let Some(next) = lines.get_mut(n + 1)
                {
                    (next.known, next.painted) = (false, false);
                }
                (lines[n].end, lines[n].known, lines[n].painted) = (end, true, false);
            }
        }
        for n in first..last {
            if lines[n].painted {
                continue;
            }
            lines[n].painted = true;
            let Some(start) = buffer.iter_at_line(n as i32) else { continue };
            let mut end = start;
            end.forward_line();
            for tag in tags.iter().chain(imp.plain.get()).chain(imp.quiet.get()) {
                buffer.remove_tag(tag, &start, &end);
            }
            if let (Some(Kind::Gap), Some(quiet)) = (row_at(n).map(|r| r.kind), imp.quiet.get()) {
                buffer.apply_tag(quiet, &start, &end);
                continue;
            }
            let Some(language) = imp.language.get() else { continue };
            let known = row_at(n).and_then(|r| r.before.clone());
            let before = known.unwrap_or_else(|| if n > 0 { lines[n - 1].end.clone() } else { State::None });
            let mut pieces = Vec::new();
            color(language, &self.line_text(n as i32), before, &mut pieces);
            for piece in pieces {
                let at = |index: usize| buffer.iter_at_line_index(n as i32, index as i32);
                if let (Some(from), Some(to)) = (at(piece.start), at(piece.end)) {
                    buffer.apply_tag(&tags[piece.role as usize], &from, &to);
                }
            }
            if let (Some(row), Some(plain)) = (row_at(n), imp.plain.get()) {
                for word in &row.words {
                    if let (Some(from), Some(to)) = (buffer.iter_at_line_index(n as i32, word.start as i32), buffer.iter_at_line_index(n as i32, word.end as i32)) {
                        buffer.apply_tag(plain, &from, &to);
                    }
                }
            }
        }
    }

    // ── Marks ──

    pub fn set_found(&self, found: Vec<Span>) {
        self.imp().found.replace(found);
        self.queue_draw();
    }

    pub fn set_same_words(&self, words: Vec<Span>) {
        if !(words.is_empty() && self.imp().same_words.borrow().is_empty()) {
            self.imp().same_words.replace(words);
            self.queue_draw();
        }
    }

    /// The bracket at the cursor and the one that belongs to it. Brackets in strings and comments do not count.
    fn find_brackets(&self) {
        const FAR: usize = 100_000;
        let buffer = self.buffer();
        let tags = self.imp().tags.get();
        let is_text = |at: &gtk::TextIter| tags.is_some_and(|t| at.has_tag(&t[Role::String as usize]) || at.has_tag(&t[Role::Comment as usize]));
        let mut found = Vec::new();
        let cursor = buffer.iter_at_mark(&buffer.get_insert());
        let mut before = cursor;
        let candidates = [Some(cursor), before.backward_char().then_some(before)];
        for start in candidates.into_iter().flatten().filter(|c| !is_text(c)) {
            let own = start.char();
            let (pair, forward) = match (OPENING.find(own), CLOSING.find(own)) {
                (Some(n), _) => (CLOSING.as_bytes()[n] as char, true),
                (_, Some(n)) => (OPENING.as_bytes()[n] as char, false),
                _ => continue,
            };
            let (mut at, mut depth) = (start, 0);
            for _ in 0..FAR {
                let c = at.char();
                if (c == own || c == pair) && !is_text(&at) {
                    depth += if c == own { 1 } else { -1 };
                }
                if depth == 0 {
                    found = vec![start.offset()..start.offset() + 1, at.offset()..at.offset() + 1];
                    break;
                }
                if !(if forward { at.forward_char() } else { at.backward_char() }) {
                    break;
                }
            }
            if !found.is_empty() {
                break;
            }
        }
        self.imp().brackets.replace(found);
    }

    /// The rectangles of a part of the text, one for every line on the screen.
    fn areas(&self, span: &Span) -> Vec<graphene::Rect> {
        let buffer = self.buffer();
        let (mut at, end) = (buffer.iter_at_offset(span.start), buffer.iter_at_offset(span.end));
        let mut areas = Vec::new();
        while at < end && areas.len() < 200 {
            let from = self.iter_location(&at);
            let mut stop = at;
            if !self.forward_display_line_end(&mut stop) || stop > end {
                stop = end;
            }
            if stop <= at {
                stop = end;
            }
            let to = self.iter_location(&stop);
            let width = if to.y() == from.y() { to.x() - from.x() } else { from.width() };
            areas.push(graphene::Rect::new(from.x() as f32, from.y() as f32, width.max(3) as f32, from.height() as f32));
            at = stop;
            // The next line on the screen begins behind the end of this one
            while at < end && self.iter_location(&at).y() == from.y() {
                if !at.forward_char() {
                    return areas;
                }
            }
        }
        areas
    }

    fn draw_marks(&self, snapshot: &gtk::Snapshot) {
        let imp = self.imp();
        let theme = theme();
        let c = &theme.color;
        let buffer = self.buffer();
        let screen = self.visible_rect();
        for (lines, band) in imp.bands.borrow().iter().filter(|b| !b.0.is_empty()) {
            let at = |line: usize| buffer.iter_at_line(line as i32).map(|at| self.line_yrange(&at));
            let (Some((top, _)), Some((last, height))) = (at(lines.start), at(lines.end - 1)) else { continue };
            let fill = c.line(if *band == Band::Mine { c.accent } else { c.warn });
            snapshot.append_color(&rgba(fill), &graphene::Rect::new(screen.x() as f32, top as f32, screen.width() as f32, (last + height - top) as f32));
        }
        if let Some(rows) = imp.rows.borrow().as_ref() {
            for line in self.visible_lines() {
                let Some(row) = rows.get(line as usize) else { break };
                if let Some(at) = buffer.iter_at_line(line).filter(|_| row.kind != Kind::Same) {
                    let (y, height) = self.line_yrange(&at);
                    fill_row(snapshot, c, row.kind, &graphene::Rect::new(screen.x() as f32, y as f32, screen.width() as f32, height as f32));
                }
                let fill = rgba(c.words(if row.kind == Kind::Added { c.good } else { c.bad }));
                for word in &row.words {
                    let at = |index: usize| buffer.iter_at_line_index(line, index as i32).map(|i| i.offset());
                    let (Some(from), Some(to)) = (at(word.start), at(word.end)) else { continue };
                    for area in self.areas(&(from..to)) {
                        snapshot.push_rounded_clip(&gsk::RoundedRect::from_rect(area, 3.0));
                        snapshot.append_color(&fill, &area);
                        snapshot.pop();
                    }
                }
            }
            let selected = self.selection();
            for span in imp.found.borrow().iter() {
                for area in self.areas(span).into_iter().filter(|a| a.y() < (screen.y() + screen.height()) as f32 && a.y() + a.height() > screen.y() as f32) {
                    let area = gsk::RoundedRect::from_rect(area, 3.0);
                    snapshot.push_rounded_clip(&area);
                    snapshot.append_color(&rgba(c.found()), area.bounds());
                    snapshot.pop();
                    if *span == selected {
                        snapshot.append_border(&area, &[2.0; 4], &[rgba(c.accent); 4]);
                    }
                }
            }
            return;
        }
        let cursor = buffer.iter_at_mark(&buffer.get_insert());
        let (y, height) = self.line_yrange(&cursor);
        if !imp.bands.borrow().iter().any(|b| b.0.contains(&(cursor.line() as usize))) {
            snapshot.append_color(&rgba(c.stripe), &graphene::Rect::new(screen.x() as f32, y as f32, screen.width() as f32, height as f32));
        }

        let first = self.line_at_y(screen.y()).0.offset();
        let mut last = self.line_at_y(screen.y() + screen.height()).0;
        last.forward_line();
        let block = |span: &Span, fill: Option<Color>, line: Option<Color>| {
            for area in self.areas(span) {
                let area = gsk::RoundedRect::from_rect(area, 3.0);
                if let Some(fill) = fill {
                    snapshot.push_rounded_clip(&area);
                    snapshot.append_color(&rgba(fill), area.bounds());
                    snapshot.pop();
                }
                if let Some(line) = line {
                    snapshot.append_border(&area, &[1.0; 4], &[rgba(line); 4]);
                }
            }
        };
        let visible = |spans: &[Span]| {
            let from = spans.partition_point(|s| s.end < first);
            let to = spans.partition_point(|s| s.start <= last.offset());
            from..to.max(from)
        };
        let words = imp.same_words.borrow();
        words[visible(&words)].iter().for_each(|s| block(s, None, Some(c.muted)));
        let found = imp.found.borrow();
        // As strong as the texts on it allow
        let mark = c.bg.mix(c.warn, if theme.dark { 0.24 } else { 0.18 });
        found[visible(&found)].iter().for_each(|s| block(s, Some(mark), Some(c.warn)));
        imp.brackets.borrow().iter().for_each(|s| block(s, Some(c.selection_idle), Some(c.accent)));
    }

    /// Points for spaces, arrows for tabulators and a sign at the end of every line.
    fn draw_spaces(&self, snapshot: &gtk::Snapshot) {
        let color = rgba(theme().color.muted).with_alpha(0.7);
        let layout = self.create_pango_layout(None);
        let screen = self.visible_rect();
        let buffer = self.buffer();
        let last_line = buffer.line_count() - 1;
        for line in self.visible_lines() {
            let text = self.line_text(line);
            let signs = text.char_indices().filter_map(|(at, c)| match c {
                ' ' => Some((at, "·")),
                '\t' => Some((at, "→")),
                '\u{A0}' => Some((at, "°")),
                _ => None,
            });
            let end = (line < last_line).then_some((text.len(), "¬"));
            for (at, sign) in signs.chain(end) {
                let Some(at) = buffer.iter_at_line_index(line, at as i32) else { continue };
                let area = self.iter_location(&at);
                if area.x() > screen.x() + screen.width() {
                    break;
                }
                layout.set_text(sign);
                snapshot.save();
                snapshot.translate(&graphene::Point::new(area.x() as f32, area.y() as f32));
                snapshot.append_layout(&layout, &color);
                snapshot.restore();
            }
        }
    }

    // ── Numbers of lines ──

    fn numbers_width(&self) -> i32 {
        if let Some(rows) = self.imp().rows.borrow().as_ref() {
            let last = rows.iter().rev().find_map(|r| r.old.max(r.new)).unwrap_or(0);
            return self.number_columns() * (self.width_of_number(last) + ROW_GAP) + SIGN_WIDTH;
        }
        let digits = self.buffer().line_count().to_string().len().max(3);
        let numbers = if self.imp().has_numbers.get() { self.create_pango_layout(Some(&"0".repeat(digits))).pixel_size().0 + 22 } else { 0 };
        numbers + if self.has_blame() { self.create_pango_layout(Some("WW 2026-12-28")).pixel_size().0 + PEOPLE_GAP } else { 0 }
    }

    fn number_columns(&self) -> i32 {
        if self.imp().is_side.get() { 1 } else { 2 }
    }

    fn width_of_number(&self, number: usize) -> i32 {
        self.create_pango_layout(Some(&"0".repeat(number.to_string().len().max(3)))).pixel_size().0
    }

    fn draw_rows(&self, snapshot: &gtk::Snapshot, rows: &[Row]) {
        let theme = theme();
        let c = &theme.color;
        let layout = self.create_pango_layout(None);
        let width = self.imp().numbers.width() as f32;
        let is_side = self.imp().is_side.get();
        let column = (width - SIGN_WIDTH as f32) / self.number_columns() as f32;
        let current = self.imp().current.borrow();
        snapshot.append_color(&rgba(c.bg), &graphene::Rect::new(0.0, 0.0, width, self.imp().numbers.height() as f32));
        let buffer = self.buffer();
        for line in self.visible_lines() {
            let (Some(at), Some(row)) = (buffer.iter_at_line(line), rows.get(line as usize)) else { break };
            let (top, height) = self.line_yrange(&at);
            let y = self.buffer_to_window_coords(gtk::TextWindowType::Widget, 0, top).1 as f32;
            let area = graphene::Rect::new(0.0, y, width, height as f32);
            fill_row(snapshot, c, row.kind, &area);
            if current.contains(&(line as usize)) {
                snapshot.append_color(&rgba(c.accent), &graphene::Rect::new(0.0, y, 3.0, height as f32));
            }
            if row.kind == Kind::Gap && row.before.is_some() {
                draw_symbol(snapshot, "down", width - 19.0, y + height as f32 / 2.0 - 6.5, 13.0, &rgba(c.dim));
            }
            let sign = match row.kind {
                Kind::Added => Some(("+", c.good)),
                Kind::Removed => Some(("−", c.bad)),
                Kind::Same | Kind::Gap | Kind::Missing => None,
            };
            let number = |n: Option<usize>| n.map(|n| (n.to_string(), c.dim)).unwrap_or_else(|| (String::new(), c.dim));
            let sign = sign.map_or_else(|| (String::new(), c.dim), |(s, color)| (s.to_string(), color));
            let numbers = if is_side { [number(row.old.or(row.new)), number(None)] } else { [number(row.old), number(row.new)] };
            let [first, second] = numbers;
            for (right, (text, color)) in [(column, first), (2.0 * column, second), (width - 4.0, sign)] {
                if !text.is_empty() {
                    layout.set_text(&text);
                    snapshot.save();
                    snapshot.translate(&graphene::Point::new(right - layout.pixel_size().0 as f32, y));
                    snapshot.append_layout(&layout, &rgba(color));
                    snapshot.restore();
                }
            }
        }
    }

    fn draw_numbers(&self, snapshot: &gtk::Snapshot) {
        if let Some(rows) = self.imp().rows.borrow().as_ref() {
            return self.draw_rows(snapshot, rows);
        }
        let theme = theme();
        let c = &theme.color;
        let width = self.imp().numbers.width() as f32;
        let height = self.imp().numbers.height() as f32;
        snapshot.append_color(&rgba(c.surface), &graphene::Rect::new(0.0, 0.0, width, height));
        let buffer = self.buffer();
        let cursor = buffer.iter_at_mark(&buffer.get_insert()).line();
        let layout = self.create_pango_layout(None);
        let blame = self.imp().blame.borrow();
        // Lines that were typed since then have moved the others
        let is_old = buffer.is_modified();
        let lines = self.visible_lines();
        for line in lines.clone() {
            let Some(at) = buffer.iter_at_line(line) else { break };
            let (top, high) = self.line_yrange(&at);
            let y = self.buffer_to_window_coords(gtk::TextWindowType::Widget, 0, top).1;
            if let Some(commit) = blame.as_ref().and_then(|b| b.commit(line as usize)) {
                let shade = |color: Color| if is_old { rgba(c.surface.mix(color, 0.4)) } else { rgba(color) };
                let own = theme.lane(color_of(&commit.email));
                snapshot.append_color(&shade(own), &graphene::Rect::new(0.0, y as f32, 3.0, high as f32));
                let is_first = line == lines.start || line == 0 || blame.as_ref().and_then(|b| b.commit(line as usize - 1)).is_none_or(|b| b.id != commit.id);
                if is_first {
                    let mut x = 9.0;
                    for (text, color) in [(initials(&commit.author), own), (day(commit.time), c.dim)] {
                        layout.set_text(&text);
                        snapshot.save();
                        snapshot.translate(&graphene::Point::new(x, y as f32));
                        snapshot.append_layout(&layout, &shade(color));
                        snapshot.restore();
                        layout.set_text("WW ");
                        x += layout.size().0 as f32 / pango::SCALE as f32;
                    }
                }
            }
            if !self.imp().has_numbers.get() {
                continue;
            }
            layout.set_text(&(line + 1).to_string());
            snapshot.save();
            snapshot.translate(&graphene::Point::new(width - 12.0 - layout.pixel_size().0 as f32, y as f32));
            snapshot.append_layout(&layout, &rgba(if line == cursor { c.text } else { c.dim }));
            snapshot.restore();
        }
    }

    // ── Places in the text ──

    pub fn text(&self) -> glib::GString {
        let (start, end) = self.buffer().bounds();
        self.buffer().text(&start, &end, true)
    }

    /// Without a selection the two are the same.
    pub fn selection(&self) -> Span {
        let buffer = self.buffer();
        match buffer.selection_bounds() {
            Some((start, end)) => start.offset()..end.offset(),
            None => buffer.cursor_position()..buffer.cursor_position(),
        }
    }

    pub fn select(&self, span: &Span) {
        let buffer = self.buffer();
        buffer.select_range(&buffer.iter_at_offset(span.end), &buffer.iter_at_offset(span.start));
    }

    /// Selects a place and brings it to the middle when it is not on the screen.
    pub fn show_place(&self, span: &Span) {
        self.select(span);
        self.jump_to_cursor();
        self.scroll_mark_onscreen(&self.buffer().get_insert());
    }

    /// The same in a text that is not on the screen yet.
    pub fn open_at(&self, span: &Span) {
        self.select(span);
        self.follow_cursor();
    }

    /// Whether the cursor was already on the screen. At once and not in an animation, which misses: lines on the way
    /// get their heights only as it goes on.
    fn jump_to_cursor(&self) -> bool {
        let buffer = self.buffer();
        let (area, screen) = (self.iter_location(&buffer.iter_at_mark(&buffer.get_insert())), self.visible_rect());
        let is_visible = area.y() >= screen.y() && area.y() + area.height() <= screen.y() + screen.height();
        if let Some(vertical) = self.vadjustment().filter(|_| !is_visible) {
            vertical.set_value(area.y() as f64 - vertical.page_size() * 0.4);
        }
        is_visible
    }

    /// Goes with the cursor to the end of a long text, until all lines on the way have their heights.
    fn follow_cursor(&self) {
        let (calm, frames) = (Cell::new(0), Cell::new(0));
        self.add_tick_callback(move |view, _| {
            calm.set(if view.jump_to_cursor() { calm.get() + 1 } else { 0 });
            frames.set(frames.get() + 1);
            if calm.get() > 10 || frames.get() > 120 { glib::ControlFlow::Break } else { glib::ControlFlow::Continue }
        });
    }

    /// The lines that the selection touches, without the end of the last one. A selection that ends at the
    /// beginning of a line does not touch that line.
    pub fn whole_lines(&self) -> (gtk::TextIter, gtk::TextIter) {
        let buffer = self.buffer();
        let span = self.selection();
        let mut start = buffer.iter_at_offset(span.start);
        let mut end = buffer.iter_at_offset(span.end);
        start.set_line_offset(0);
        if end.starts_line() && end > start && span.end > span.start {
            end.backward_char();
        }
        if !end.ends_line() {
            end.forward_to_line_end();
        }
        (start, end)
    }

    /// Replaces a part of the text as one step of undo, and selects the new part when asked.
    pub fn replace(&self, mut start: gtk::TextIter, mut end: gtk::TextIter, text: &str, select: bool) {
        let buffer = self.buffer();
        let from = start.offset();
        if buffer.text(&start, &end, true) == text {
            return;
        }
        buffer.begin_user_action();
        buffer.delete(&mut start, &mut end);
        buffer.insert(&mut start, text);
        buffer.end_user_action();
        if select {
            self.select(&(from..start.offset()));
        } else {
            buffer.place_cursor(&buffer.iter_at_offset(from));
        }
    }
}
