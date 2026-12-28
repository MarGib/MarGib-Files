//! Shows what has changed in one file: the text with numbers of lines before and after.

use super::code::{CodeView, Row};
use super::{App, label};
use gtk::prelude::*;
use margib_core::git::changes::{Diff, Kind, changed_words};
use margib_core::git::status::{Change, Sign};
use margib_core::names::size_text;
use margib_core::syntax;
use margib_core::text::{t, tf};
use std::rc::Rc;

/// Without the characters that would begin another line on the screen.
pub fn one_line(text: &str) -> String {
    text.replace(['\r', '\0', '\u{2028}', '\u{2029}', '\u{b}', '\u{c}', '\u{85}'], " ")
}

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

    pub fn say(&self, text: &str) {
        self.head.set_visible(false);
        self.note.set_visible(false);
        self.show_message(text);
    }

    fn show_message(&self, text: &str) {
        self.message.set_text(text);
        self.pages.set_visible_child(&self.message);
    }

    pub fn show(&self, change: &Change, diff: &Diff, keep_place: bool) {
        self.head.set_visible(true);
        self.name.set_text(&change.path.to_string_lossy());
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
        let texts: Vec<String> = diff
            .lines
            .iter()
            .enumerate()
            .map(|(n, line)| match line.kind {
                Kind::Gap => {
                    let next = diff.lines.get(n + 1).and_then(|l| l.new.or(l.old)).unwrap_or(0);
                    tf("@@ next: line {0}", &[&next])
                }
                _ => one_line(&line.text),
            })
            .collect();
        let words = changed_words(&diff.lines.iter().zip(&texts).map(|(l, text)| (l.kind, text.as_str())).collect::<Vec<_>>());
        let place = keep_place.then(|| self.scroll.vadjustment().value());
        self.view.set_language(None);
        self.view.buffer().set_text(&texts.join("\n"));
        self.view.set_language(syntax::detect(&change.path.file_name().unwrap_or_default().to_string_lossy(), diff.lines.first().map_or("", |l| l.text.as_str())));
        self.view.set_rows(diff.lines.iter().zip(words).map(|(l, words)| Row { kind: l.kind, old: l.old, new: l.new, words, before: None }).collect());
        self.pages.set_visible_child(&self.scroll);
        let scroll = self.scroll.clone();
        gtk::glib::idle_add_local_once(move || {
            scroll.vadjustment().set_value(place.unwrap_or(0.0));
            scroll.hadjustment().set_value(0.0);
        });
    }
}
