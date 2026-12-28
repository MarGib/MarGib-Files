//! Free space on the phone: what would go, the question in a window of its own, and the deleting.

use super::{App, Source, is_phone};
use crate::ui::dialogs::{self, Answer, frame};
use crate::ui::label;
use crate::ui::phone::window::{notice, place_text};
use crate::ui::style::background;
use gtk::prelude::*;
use margib_core::names::{grouped, size_text};
use margib_core::phone::choice::{Kind, kind_of};
use margib_core::phone::erase::{Erase, Erased, Plan};
use margib_core::phone::import::{End, PAUSES};
use margib_core::phone::journal::{self, Journal};
use margib_core::phone::target::RealDisk;
use margib_core::phone::task::Outcome;
use margib_core::text::{t, tf};
use margib_core::{Error, disks};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

/// Files done and all of them, for whoever shows it.
#[derive(Default)]
pub struct Count {
    pub done: AtomicUsize,
    pub all: AtomicUsize,
}

fn missing() -> Error {
    std::io::Error::from(std::io::ErrorKind::NotFound).into()
}

/// Whether the program knows checked copies of all these files on two disks.
pub fn has_second_copy(outcome: &Outcome) -> bool {
    let journals = journal::all(&journal::folder());
    let mut volumes: HashMap<&str, HashSet<&str>> = HashMap::new();
    for journal in journals.iter().filter(|j| j.head.phone == outcome.journal.head.phone) {
        for file in journal.files.iter().filter(|f| f.length.is_some() && f.state.place().is_some()) {
            volumes.entry(&file.item.path).or_default().insert(&journal.head.volume);
        }
    }
    outcome.checked.iter().all(|c| volumes.get(c.item.path.as_str()).is_some_and(|v| v.len() > 1))
}

/// Enter and Escape cancel; the red button names what it does and how many files it takes.
async fn agrees(parent: &gtk::Window, outcome: &Outcome, plan: &Plan) -> bool {
    let head = &outcome.journal.head;
    let has_second = {
        // The question must not wait for the journals longer than it takes to read them
        let journal = outcome.journal.path.clone();
        let checked = outcome.checked.clone();
        background(move || Journal::open(&journal).is_some_and(|journal| has_second_copy(&Outcome { end: End::Done, checked, journal, erased: None }))).await
    };
    let (window, content) = frame(parent, &tf("Delete files from the phone {0}?", &[&head.phone_name]), 560);
    window.set_modal(true);
    content.append(&notice("bad", "warning", t("This cannot be undone."), t("Files deleted over the cable do not go to the Trash of the phone.")));
    let count = |kind: Option<Kind>| plan.ready.iter().filter(|i| kind_of(i.name()) == kind).count();
    let (photos, films) = (count(Some(Kind::Photo)), count(Some(Kind::Film)));
    let bytes: u64 = plan.ready.iter().map(|i| i.size).sum();
    let staying = outcome.journal.files.len().saturating_sub(plan.ready.len());
    let number = |n: usize| (n > 0).then(|| grouped(n as i64));
    let rows = [
        (t("Photos"), number(photos)),
        (t("Videos"), number(films)),
        (t("Other files"), number(plan.ready.len() - photos - films)),
        (t("Freed on the phone"), Some(size_text(bytes as i64))),
        (t("Verified copy"), Some(place_text(&head.target))),
        (t("Staying on the phone"), number(staying)),
    ];
    let table = gtk::Box::builder().orientation(gtk::Orientation::Vertical).css_classes(["box", "steps"]).build();
    for (title, value) in rows.into_iter().filter_map(|(title, value)| Some((title, value?))) {
        let row = gtk::Box::builder().spacing(24).css_classes(["step-row"]).build();
        row.append(&label(title, "plain"));
        let value = gtk::Label::builder().label(value).hexpand(true).xalign(1.0).ellipsize(gtk::pango::EllipsizeMode::Start).css_classes(["strong"]).build();
        row.append(&value);
        table.append(&row);
    }
    content.append(&table);
    content.append(&notice(
        "warn",
        "warning",
        t("Gallery with a cloud"),
        t("If the phone synchronizes its photos, for example with OneDrive, they may disappear there too. The copy on the disk stays."),
    ));
    if !has_second {
        content.append(&notice("info", "disk", t("This is the only copy that the program knows about."), t("A second one on another disk protects you when this disk breaks.")));
    }
    let (answer, receiver) = Answer::new(&window);
    let made =
        dialogs::buttons(&content, &answer, &[(&tf("Delete from the phone: {0}", &[&grouped(plan.ready.len() as i64)]), "danger", Some(())), (t("Cancel"), "primary", None)]);
    window.present();
    made[1].grab_focus();
    receiver.await.is_ok()
}

impl App {
    /// Deletes files with a checked copy after the user has seen how many and said yes. Gives back the new result.
    pub(super) async fn free_phone(self: &Rc<Self>, parent: &gtk::Window, outcome: &Arc<Outcome>, count: Arc<Count>) -> Option<Arc<Outcome>> {
        let head = outcome.journal.head.clone();
        let line = self.line_to(&Source { title: head.phone_name.clone(), is_phone: is_phone(&head.phone), address: head.phone.clone() });
        let place = self.phones.place(&PathBuf::from(margib_core::phone::place::key_of(&head.phone)))?;
        let (own, known) = (line.clone(), outcome.clone());
        let plan = self
            .work(&head.phone_name, t("Reading the list of the phone…"), move |cancel| {
                let mut journal = Journal::open(&known.journal.path).ok_or_else(missing)?;
                let mut erase = Erase { line: &own, disk: &RealDisk, journal: &mut journal, checked: &known.checked, cancel, pauses: &PAUSES, tell: &|_, _| {} };
                erase.plan().map_err(|e| Error::Text(place.why(e)))
            })
            .await?;
        if plan.ready.is_empty() {
            let mut reasons: Vec<&str> = plan.staying.iter().map(|s| s.1.text()).collect();
            reasons.sort_unstable();
            reasons.dedup();
            dialogs::info(parent, &head.phone_name, &format!("{}\n\n{}", t("None of these files can be deleted from the phone now."), reasons.join("\n")));
            return None;
        }
        // The window was closed while the list was read
        if !parent.is_visible() || !agrees(parent, outcome, &plan).await {
            return None;
        }
        let (known, own) = (outcome.clone(), count.clone());
        let result = self
            .work(&head.phone_name, t("Deleting from the phone…"), move |cancel| {
                let mut journal = Journal::open(&known.journal.path).ok_or_else(missing)?;
                let consent = plan.ready.into_iter().collect();
                cancel.expect(known.checked.len() as u64);
                let tell = |done: usize, all: usize| {
                    cancel.advance(done.saturating_sub(own.done.swap(done, Relaxed)));
                    own.all.store(all, Relaxed);
                };
                let erased: Erased = Erase { line: &line, disk: &RealDisk, journal: &mut journal, checked: &known.checked, cancel, pauses: &PAUSES, tell: &tell }.run(&consent);
                Ok(Arc::new(Outcome { end: End::Done, checked: known.checked.clone(), journal, erased: Some(erased) }))
            })
            .await;
        if let Some(place) = self.phones.place(&PathBuf::from(margib_core::phone::place::key_of(&head.phone))) {
            place.forget_media();
        }
        self.refresh_both(self.active(), Default::default()).await;
        result
    }

    /// After F6 everything is copied and checked; now comes the question. It waits until someone is there.
    pub(super) async fn finish_move(self: &Rc<Self>, outcome: &Arc<Outcome>) {
        let window = self.window.clone().upcast::<gtk::Window>();
        let Some(result) = self.free_phone(&window, outcome, Arc::default()).await else { return };
        let Some(erased) = &result.erased else { return };
        if erased.is_whole() {
            self.toast(&result.text());
        } else {
            super::report::show(&window, &result, false);
            dialogs::info(&window, &outcome.journal.head.phone_name, &format!("{}\n\n{}", result.text(), erased.text()));
        }
    }
}

/// A disk that is taken out later has to be let go first.
pub fn safely_out(outcome: &Outcome) -> Option<&'static str> {
    (!disks::is_built_in(&outcome.journal.head.target)).then(|| t("Eject the disk with the copies before you unplug it."))
}
