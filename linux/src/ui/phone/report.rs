//! What became of every file, as a table and as a file for other programs.

use crate::ui::dialogs::{self, frame};
use crate::ui::style::{background, spawn};
use crate::ui::table::{Table, column, number};
use gtk::prelude::*;
use margib_core::names::size_text;
use margib_core::phone::journal::{Record, State};
use margib_core::phone::task::Outcome;
use margib_core::text::t;
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

/// The kinds of rows, in the order of the filter
const KINDS: [&str; 7] = ["Copied and verified", "Copied", "Already there", "Same as another file", "Not copied", "Deleted from the phone", "Staying on the phone"];

fn kind_of(file: &Record, is_checked: bool) -> (usize, String) {
    match &file.state {
        State::Copied(place) => (usize::from(!is_checked), place.clone()),
        State::Found(place) => (2, place.clone()),
        State::Same(place) => (3, place.clone()),
        State::Failed(why) => (4, why.clone()),
        State::Waiting => (4, t("Stopped. You can finish it later.").into()),
        State::Deleting(place) | State::Deleted(place) => (5, place.clone()),
    }
}

struct Line {
    kind: usize,
    path: String,
    size: u64,
    more: String,
}

fn lines(outcome: &Outcome) -> Vec<Line> {
    let staying: HashMap<&str, &str> = outcome.erased.iter().flat_map(|e| &e.staying).map(|(i, why)| (i.path.as_str(), why.text())).collect();
    let checked: HashSet<&str> = outcome.checked.iter().map(|c| c.item.path.as_str()).collect();
    let line = |file: &Record| {
        let (kind, more) = match staying.get(file.item.path.as_str()) {
            Some(why) => (6, why.to_string()),
            None => kind_of(file, checked.contains(file.item.path.as_str())),
        };
        Line { kind, path: file.item.path.clone(), size: file.item.size, more }
    };
    outcome.journal.files.iter().map(line).collect()
}

/// For spreadsheets. The mark at the beginning tells them that the text is UTF-8.
fn csv(lines: &[Line]) -> String {
    let quoted = |s: &str| {
        // A name must not become a formula
        let guard = if s.starts_with(['=', '+', '-', '@']) { "'" } else { "" };
        format!("\"{guard}{}\"", s.replace('"', "\"\""))
    };
    let mut text = String::from("\u{feff}");
    for line in lines {
        text += &format!("{},{},{},{}\r\n", quoted(&line.path), line.size, quoted(t(KINDS[line.kind])), quoted(&line.more));
    }
    text
}

pub fn show(parent: &gtk::Window, outcome: &Arc<Outcome>, only_failed: bool) {
    let (window, content) = frame(parent, t("Report"), 860);
    window.set_resizable(true);
    window.set_default_height(480);
    let table = Table::new(t("Report"), &[column(t("Name"), 0), number(t("Size"), 90), column(t("Result"), 210), column(t("Details"), 300)], false);
    let all = Rc::new(lines(outcome));
    let kinds: Vec<usize> = (0..KINDS.len()).filter(|k| all.iter().any(|l| l.kind == *k)).collect();
    let titles: Vec<&str> = std::iter::once(t("All files")).chain(kinds.iter().map(|k| t(KINDS[*k]))).collect();
    let filter = gtk::DropDown::from_strings(&titles);
    filter.set_halign(gtk::Align::Start);
    content.append(&filter);
    content.append(&table.root);
    let fill = {
        let (all, kinds) = (all.clone(), RefCell::new(kinds.clone()));
        move |chosen: u32| {
            let kind = (chosen as usize).checked_sub(1).map(|k| kinds.borrow()[k]);
            let rows = all.iter().filter(|l| kind.is_none_or(|k| l.kind == k));
            table.set(rows.map(|l| vec![l.path.clone(), size_text(l.size as i64), t(KINDS[l.kind]).to_string(), l.more.clone()]));
        }
    };
    let failed = kinds.iter().position(|k| *k == 4).filter(|_| only_failed).map_or(0, |k| k as u32 + 1);
    filter.set_selected(failed);
    fill(failed);
    filter.connect_selected_notify(move |f| fill(f.selected()));

    let line = gtk::Box::builder().spacing(8).halign(gtk::Align::End).build();
    let save = gtk::Button::builder().label(t("Save…")).css_classes(["button"]).build();
    let own = window.clone();
    save.connect_clicked(move |_| {
        let (window, all) = (own.clone(), all.clone());
        spawn(async move {
            let dialog = gtk::FileDialog::builder().title(t("Save…")).initial_name("report.csv").build();
            let Some(path) = dialog.save_future(Some(&window)).await.ok().and_then(|f| f.path()) else { return };
            let text = csv(&all);
            if let Err(e) = background(move || std::fs::write(path, text)).await {
                dialogs::info(&window, t("Report"), &margib_core::Error::from(e).to_string());
            }
        });
    });
    let close = gtk::Button::builder().label(t("Close")).css_classes(["primary"]).build();
    let own = window.downgrade();
    close.connect_clicked(move |_| {
        if let Some(window) = own.upgrade() {
            window.close();
        }
    });
    line.append(&save);
    line.append(&close);
    content.append(&line);
    window.present();
}
