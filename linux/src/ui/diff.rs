//! Shows what has changed in one file: the text with numbers of lines before and after.

use super::code::{CodeView, Row};
use super::{App, label};
use gtk::prelude::*;
use margib_core::git::changes::{Diff, Kind, Line, changed_words};
use margib_core::git::status::{Change, Sign};
use margib_core::names::size_text;
use margib_core::syntax;
use margib_core::text::{t, tf};
use std::borrow::Cow;
use std::cell::{Cell, RefCell};
use std::rc::Rc;

/// Without the characters that would begin another line on the screen.
pub fn one_line(text: &str) -> String {
    text.replace(['\r', '\0', '\u{2028}', '\u{2029}', '\u{b}', '\u{c}', '\u{85}'], " ")
}

/// With more parts than this, only the whole file can be chosen
const MOST_BOXES: usize = 200;

pub struct DiffPane {
    pub root: gtk::Box,
    /// Name of the file, numbers of lines and buttons
    head: gtk::Box,
    name: gtk::Label,
    added: gtk::Label,
    removed: gtk::Label,
    /// Something to know about the file
    note: gtk::Label,
    pages: gtk::Stack,
    view: CodeView,
    scroll: gtk::ScrolledWindow,
    message: gtk::Label,
    /// Boxes of the parts that can be chosen
    boxes: RefCell<Vec<gtk::CheckButton>>,
    on_part: RefCell<Option<Rc<dyn Fn(usize, bool)>>>,
    is_filling: Rc<Cell<bool>>,
}

impl DiffPane {
    pub fn new(app: &Rc<App>, buttons: &[&gtk::Button]) -> Self {
        let pane = DiffPane {
            root: gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["card"]).hexpand(true).overflow(gtk::Overflow::Hidden).build(),
            head: gtk::Box::builder().spacing(10).css_classes(["diffhead"]).build(),
            name: label("", "diffname"),
            added: label("", "added"),
            removed: label("", "removed"),
            note: gtk::Label::builder().xalign(0.0).wrap(true).css_classes(["diffnote"]).visible(false).build(),
            pages: gtk::Stack::builder().vexpand(true).build(),
            view: CodeView::default(),
            scroll: gtk::ScrolledWindow::new(),
            message: gtk::Label::builder().wrap(true).justify(gtk::Justification::Center).css_classes(["note"]).build(),
            boxes: Default::default(),
            on_part: Default::default(),
            is_filling: Default::default(),
        };
        for part in [&pane.name, &pane.added, &pane.removed] {
            pane.head.append(part);
        }
        pane.name.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        pane.name.set_width_chars(10);
        // In a narrow window a long title of a button gives way to the name
        buttons.iter().filter_map(|b| b.child().and_downcast::<gtk::Label>()).for_each(|l| l.set_ellipsize(gtk::pango::EllipsizeMode::End));
        pane.head.append(&gtk::Box::builder().hexpand(true).build());
        buttons.iter().for_each(|b| pane.head.append(*b));
        pane.root.append(&pane.head);
        pane.root.append(&pane.note);
        pane.view.set_editable(false);
        pane.view.set_cursor_visible(false);
        pane.view.set_look(&app.options().code);
        pane.view.set_tab(4);
        pane.scroll.set_child(Some(&pane.view));
        pane.pages.add_child(&pane.scroll);
        pane.pages.add_child(&pane.message);
        pane.root.append(&pane.pages);
        pane
    }

    /// Something of its own between the name of the file and its text.
    pub fn put_below_head(&self, widget: &impl IsA<gtk::Widget>) {
        self.root.insert_child_after(widget, Some(&self.head));
    }

    pub fn say(&self, text: &str) {
        self.head.set_visible(false);
        self.note.set_visible(false);
        self.show_message(text);
    }

    fn show_message(&self, text: &str) {
        self.message.set_text(text);
        self.pages.set_visible_child(&self.message);
    }

    /// Called with the number of a part when its box was changed.
    pub fn on_part(&self, run: impl Fn(usize, bool) + 'static) {
        self.on_part.replace(Some(Rc::new(run)));
    }

    /// Checks the boxes of these parts.
    pub fn choose(&self, chosen: impl Fn(usize) -> bool) {
        self.is_filling.set(true);
        self.boxes.borrow().iter().enumerate().for_each(|(n, check)| check.set_active(chosen(n)));
        self.is_filling.set(false);
    }

    /// Puts a box in front of each part. Their lines are empty so far.
    fn add_boxes(&self, lines: &[Line]) {
        let buffer = self.view.buffer();
        let heads: Vec<usize> = lines.iter().enumerate().filter(|(_, l)| l.kind == Kind::Gap).map(|(n, _)| n).collect();
        for (n, line) in heads.iter().enumerate() {
            let Some(mut at) = buffer.iter_at_line(*line as i32) else { break };
            let first = lines.get(line + 1).and_then(|l| l.new.or(l.old)).unwrap_or(0);
            let check = gtk::CheckButton::builder().label(tf("Part {0} of {1}, from line {2}", &[&(n + 1), &heads.len(), &first])).css_classes(["part"]).build();
            let (run, is_filling) = (self.on_part.borrow().clone(), self.is_filling.clone());
            check.connect_toggled(move |check| {
                if let Some(run) = run.as_ref().filter(|_| !is_filling.get()) {
                    run(n, check.is_active());
                }
            });
            self.view.add_child_at_anchor(&check, &buffer.create_child_anchor(&mut at));
            self.boxes.borrow_mut().push(check);
        }
    }

    pub fn show(&self, change: &Change, diff: &Diff, keep_place: bool) {
        self.boxes.borrow_mut().clear();
        self.head.set_visible(true);
        self.name.set_text(&change.path.to_string_lossy());
        self.view.update_property(&[gtk::accessible::Property::Label(&change.path.to_string_lossy())]);
        let count = |kind: Kind| diff.lines.iter().filter(|l| l.kind == kind).count();
        let (added, removed) = (count(Kind::Added), count(Kind::Removed));
        self.added.set_text(&if added > 0 { format!("+{added}") } else { String::new() });
        self.removed.set_text(&if removed > 0 { format!("−{removed}") } else { String::new() });
        let notes = [
            change.from.as_ref().map(|from| tf("Name before: {0}", &[&from.display()])),
            change.is_partly_prepared.then(|| t("Another program has prepared only a part of the changes. The whole file will be committed.").to_string()),
            diff.is_cut.then(|| t("The file is large, so only its beginning is shown.").to_string()),
        ];
        let notes = notes.into_iter().flatten().collect::<Vec<_>>().join("\n");
        self.note.set_text(&notes);
        self.note.set_visible(!notes.is_empty());
        if diff.is_binary {
            let text = match diff.sizes {
                Some((before, after)) => tf("This is not a text file. Size before: {0}, now: {1}.", &[&size_text(before as i64), &size_text(after as i64)]),
                None => t("This is not a text file.").to_string(),
            };
            return self.show_message(&text);
        }
        if diff.lines.is_empty() {
            return self.show_message(t(match change.sign {
                _ if change.is_folder => "This folder is a repository of its own.",
                Sign::Renamed => "Only the name has changed.",
                Sign::New | Sign::Deleted => "The file is empty.",
                _ => "The contents are the same. Only the permissions or the ends of lines have changed.",
            }));
        }
        // One part is the whole file, which has a box of its own in the list
        let has_boxes = self.on_part.borrow().is_some() && (2..=MOST_BOXES).contains(&diff.parts(change));
        let mut lines = Cow::Borrowed(&diff.lines);
        if has_boxes {
            lines.to_mut().insert(0, Line { kind: Kind::Gap, old: None, new: None, text: String::new() });
        }
        let texts: Vec<String> = lines
            .iter()
            .enumerate()
            .map(|(n, line)| match line.kind {
                Kind::Gap if has_boxes => String::new(),
                Kind::Gap => {
                    let next = lines.get(n + 1).and_then(|l| l.new.or(l.old)).unwrap_or(0);
                    tf("@@ next: line {0}", &[&next])
                }
                _ => one_line(&line.text),
            })
            .collect();
        let words = changed_words(&lines.iter().zip(&texts).map(|(l, text)| (l.kind, text.as_str())).collect::<Vec<_>>());
        let place = keep_place.then(|| self.scroll.vadjustment().value());
        self.view.set_language(None);
        self.view.buffer().set_text(&texts.join("\n"));
        self.view.set_language(syntax::detect(&change.path.file_name().unwrap_or_default().to_string_lossy(), diff.lines.first().map_or("", |l| l.text.as_str())));
        self.view.set_rows(lines.iter().zip(words).map(|(l, words)| Row { kind: l.kind, old: l.old, new: l.new, words, before: None }).collect());
        if has_boxes {
            self.add_boxes(&lines);
        }
        self.pages.set_visible_child(&self.scroll);
        let scroll = self.scroll.clone();
        gtk::glib::idle_add_local_once(move || {
            scroll.vadjustment().set_value(place.unwrap_or(0.0));
            scroll.hadjustment().set_value(0.0);
        });
    }
}
