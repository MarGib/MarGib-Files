//! One copying of a phone from its beginning to the report, for the window and for the list of transfers.

use super::erase::{Checked, Erased};
use super::import::{Control, End, Import, Now, PAUSES, Progress};
use super::journal::{self, History, Journal};
use super::line::Line;
use super::order::Order;
use super::target::RealDisk;
use super::{Away, Item};
use crate::log::{self, Area};
use crate::names::{decimal, display_name, grouped, size_text};
use crate::text::{t, tf};
use crate::transfer::{State, Work};
use std::collections::VecDeque;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const AVERAGED: Duration = Duration::from_secs(30);
/// Before that the time left would only jump
const SETTLED: Duration = Duration::from_secs(20);

/// Opening a file takes as long as so many bytes: while they are copied, and while the copies are read again.
/// Without that a thousand small photos would make the films after them seem endless.
const OPENING: [u64; 2] = [2 << 20, 128 << 10];

/// Speed over the last half a minute.
#[derive(Default)]
struct Pace {
    started: Option<Instant>,
    /// With the bytes and the files at that time
    marks: VecDeque<(Instant, u64, u64)>,
}

impl Pace {
    fn add(&mut self, bytes: u64, files: u64) {
        let now = Instant::now();
        self.started.get_or_insert(now);
        if self.marks.back().is_none_or(|m| now.duration_since(m.0) > Duration::from_millis(250)) {
            self.marks.push_back((now, bytes, files));
        }
        while self.marks.front().is_some_and(|m| now.duration_since(m.0) > AVERAGED) {
            self.marks.pop_front();
        }
    }

    /// Bytes in a second, with so many more for every file.
    fn speed(&self, opening: u64) -> Option<f64> {
        let (first, last) = (self.marks.front()?, self.marks.back()?);
        let time = last.0.duration_since(first.0).as_secs_f64();
        (time > 0.5).then(|| (last.1.saturating_sub(first.1) + opening * last.2.saturating_sub(first.2)) as f64 / time)
    }

    fn left(&self, bytes: u64, files: u64, opening: u64) -> Option<Duration> {
        self.started.filter(|s| s.elapsed() > SETTLED)?;
        self.speed(opening).filter(|s| *s > 1.0).map(|s| Duration::from_secs_f64(((bytes + opening * files) as f64 / s).min(1e7)))
    }
}

/// What the window shows.
#[derive(Clone, Default)]
pub struct View {
    pub progress: Progress,
    /// The last state of the copying, while the copies are read again
    pub copied: Option<Progress>,
    pub speed: Option<f64>,
    pub left: Option<Duration>,
}

pub struct Outcome {
    pub end: End,
    pub checked: Vec<Checked>,
    pub journal: Journal,
    /// What was deleted from the phone afterwards
    pub erased: Option<Erased>,
}

#[derive(Default)]
struct Inside {
    view: View,
    pace: Pace,
    outcome: Option<Arc<Outcome>>,
}

pub struct Task {
    pub title: String,
    pub phone: String,
    pub phone_name: String,
    pub line: Arc<Line>,
    pub control: Control,
    /// Ended by the user, so it does not begin again by itself
    is_ended: AtomicBool,
    inside: Mutex<Inside>,
}

/// "about 14 min"
pub fn time_text(left: Duration) -> String {
    let minutes = left.as_secs().div_ceil(60);
    if minutes < 60 { tf("about {0} min", &[&minutes]) } else { tf("about {0} h {1} min", &[&(minutes / 60), &(minutes % 60)]) }
}

pub fn away_text(now: Now) -> Option<&'static str> {
    Some(match now {
        Now::Phone(Away::Missing) => t("The phone was disconnected. Plug it in and copying continues by itself."),
        Now::Phone(Away::Locked) => t("Unlock the phone and allow access to its files."),
        Now::Phone(Away::Frozen) => t("The phone stopped answering. Unplug the cable, wait 5 seconds and plug it in again. Nothing is lost."),
        Now::Phone(Away::Busy) => t("Another program is using the phone. Close it, and copying continues by itself."),
        Now::Listing => t("The phone is still preparing its list of photos. Copying continues by itself."),
        Now::Disk => t("The disk with the copies is not there. Connect it and copying continues by itself."),
        Now::Copying | Now::Checking | Now::Paused => return None,
    })
}

impl View {
    pub fn percent(&self) -> f64 {
        let p = &self.progress;
        if p.bytes > 0 { p.bytes_done as f64 / p.bytes as f64 } else { f64::from(u8::from(p.files > 0 && p.files_done >= p.files)) }.min(1.0)
    }

    /// "4 102 of 9 075 files, 96.2 of 192.4 GB. 38.1 MB/s, about 42 min left"
    pub fn detail(&self) -> String {
        let p = &self.progress;
        // The list of an unfinished task is read first
        if p.files == 0 {
            return t("Reading…").into();
        }
        let (files, all) = (grouped(p.files_done as i64), grouped(p.files as i64));
        let mut text = tf("{0} of {1} files, {2} of {3}", &[&files, &all, &size_text(p.bytes_done as i64), &size_text(p.bytes as i64)]);
        if let Some(speed) = self.speed {
            text += &decimal(format!("  •  {:.1} MB/s", speed / 1_048_576.0));
        }
        if let Some(left) = self.left {
            text += &format!("  •  {}", time_text(left));
        }
        text
    }
}

impl Task {
    pub fn new(line: Arc<Line>, phone: &str, phone_name: &str, target: &Path) -> Arc<Self> {
        let title = format!("{phone_name} → {}", display_name(target));
        let (phone, phone_name) = (phone.into(), phone_name.into());
        Arc::new(Task { title, phone, phone_name, line, control: Control::default(), is_ended: AtomicBool::new(false), inside: Mutex::default() })
    }

    pub fn view(&self) -> View {
        self.inside.lock().unwrap().view.clone()
    }

    pub fn outcome(&self) -> Option<Arc<Outcome>> {
        self.inside.lock().unwrap().outcome.clone()
    }

    fn tell(&self, progress: &Progress) {
        let mut inside = self.inside.lock().unwrap();
        let was = inside.view.progress.now;
        let is_working = matches!(progress.now, Now::Copying | Now::Checking);
        if progress.now != was {
            if progress.now == Now::Checking && was == Now::Copying {
                inside.view.copied = Some(std::mem::take(&mut inside.view.progress));
            }
            if is_working {
                inside.pace = Pace::default();
            }
        }
        // The time left stands still while the work waits
        if is_working {
            let opening = OPENING[usize::from(progress.now == Now::Checking)];
            let files = progress.files.saturating_sub(progress.files_done) as u64;
            inside.pace.add(progress.bytes_done, progress.files_done as u64);
            inside.view.speed = inside.pace.speed(0);
            inside.view.left = inside.pace.left(progress.bytes.saturating_sub(progress.bytes_done), files, opening);
        }
        inside.view.progress = progress.clone();
    }

    /// Begins with files, or goes on with a journal. Takes hours, so it needs a thread of its own.
    pub fn run(&self, journal: std::io::Result<Journal>) {
        let _doing = log::doing(Area::Phone);
        let mut journal = match journal {
            Ok(journal) => journal,
            Err(e) => return self.end(End::Disk(e), Vec::new(), None),
        };
        let (order, rest) = journal.head.memo.split_once('\n').unwrap_or((&journal.head.memo, ""));
        let (order, keeps_repeated) = (Order::from_text(order), rest == "keep");
        let mut earlier = journal::all(&journal::folder());
        earlier.retain(|j| j.path != journal.path);
        let history = History::of(&earlier, &journal.head.phone);
        let (mut end, checked) = Import {
            line: &self.line,
            disk: &RealDisk,
            journal: &mut journal,
            history: &history,
            earlier: &earlier,
            order: &order,
            keeps_repeated,
            checks: true,
            control: &self.control,
            tell: &|p| self.tell(p),
            pauses: &PAUSES,
        }
        .run();
        if matches!(end, End::Cancelled)
            && self.is_ended.load(Relaxed)
            && let Err(e) = journal.stop(true)
        {
            end = End::Disk(e);
        }
        self.end(end, checked, Some(journal));
    }

    fn end(&self, end: End, checked: Vec<Checked>, journal: Option<Journal>) {
        match &end {
            End::Disk(e) => log::problem(Area::Phone, None, None, &std::io::Error::from(e.kind()).into()),
            End::Full | End::BadDisk => log::error(Area::Phone, &format!("{end:?}"), &[]),
            End::Done | End::Cancelled => {}
        }
        let journal = journal.unwrap_or_else(Journal::empty);
        for file in &journal.files {
            if let journal::State::Failed(why) = &file.state {
                log::error(Area::Phone, "app", &[("path", &file.item.path), ("msg", why)]);
            }
        }
        self.inside.lock().unwrap().outcome = Some(Arc::new(Outcome { end, checked, journal, erased: None }));
    }

    /// Goes on after the next start of the program.
    pub fn leave(&self) {
        self.control.stop();
    }
}

/// The order and the choices of a task for its journal.
pub fn memo(order: &Order, keeps_repeated: bool) -> String {
    format!("{}\n{}", order.to_text(), if keeps_repeated { "keep" } else { "" })
}

impl Outcome {
    pub fn failed(&self) -> impl Iterator<Item = (&Item, &str)> {
        self.journal.files.iter().filter_map(|f| if let journal::State::Failed(why) = &f.state { Some((&f.item, why.as_str())) } else { None })
    }
}

impl Work for Task {
    fn title(&self) -> &str {
        &self.title
    }

    fn state(&self) -> State {
        let inside = self.inside.lock().unwrap();
        let view = &inside.view;
        let detail = away_text(view.progress.now).map_or_else(|| view.detail(), str::to_string);
        let mut state = State { part: view.percent(), detail, paused: self.control.is_paused(), ..Default::default() };
        if view.progress.now == Now::Checking {
            state.speed = t("Verifying the copy").into();
        }
        if let Some(outcome) = &inside.outcome {
            state.finished = true;
            state.speed.clear();
            state.failed = !matches!(outcome.end, End::Done) || outcome.failed().next().is_some();
            state.detail = outcome.whole_text();
        }
        state
    }

    fn pause(&self, pause: bool) {
        self.control.pause(pause);
    }

    fn cancel(&self) {
        self.is_ended.store(true, Relaxed);
        self.control.stop();
    }

    fn is_resumed_later(&self) -> bool {
        true
    }
}

impl Outcome {
    /// For the list of transfers: also what was not copied.
    pub fn whole_text(&self) -> String {
        match self.failed().count() {
            0 => self.text(),
            failed => format!("{}. {}", self.text().trim_end_matches('.'), tf("Not copied: {0}", &[&grouped(failed as i64)])),
        }
    }

    /// One sentence about the end.
    pub fn text(&self) -> String {
        if let Some(erased) = &self.erased {
            let bytes: u64 = erased.deleted.iter().map(|i| i.size).sum();
            return tf("Deleted from the phone: {0} ({1} freed)", &[&grouped(erased.deleted.len() as i64), &size_text(bytes as i64)]);
        }
        match &self.end {
            End::Done if self.checked.is_empty() => t("Copied, but not verified.").into(),
            End::Done => tf("{0} files have a verified copy", &[&grouped(self.checked.len() as i64)]),
            End::Cancelled => t("Stopped. You can finish it later.").into(),
            End::Full => t("The disk is full.").into(),
            End::Disk(e) => crate::Error::from(std::io::Error::new(e.kind(), e.to_string())).to_string(),
            End::BadDisk => t("This disk does not store data correctly. Do not delete anything from the phone and choose another disk.").into(),
        }
    }
}
