//! Sending many files: with several at a time, pause, and going on by itself after the connection was interrupted.

use super::compare::{Row, State};
use super::kept::How;
use super::send::{Allowed, Sender, turn};
use super::server::{Problem, Remote, Result};
use super::site::{Books, Website};
use crate::Cancel;
use crate::log::{self, Area};
use crate::names::{decimal, now, size_text};
use crate::text::{t, tf};
use crate::transfer::{self, Work};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// Seconds before each attempt to connect again
pub const PAUSES: [u64; 4] = [2, 5, 15, 30];

/// Connects to the server. The user is asked for something only when the first one says so.
pub type Open = Box<dyn Fn(bool, &Cancel) -> Result<Arc<dyn Remote>> + Send + Sync>;

type Slot = Mutex<Option<Arc<dyn Remote>>>;

/// The connections to the server of one website. SFTP does everything over one of them; with FTP a long file would
/// hold up every look at the server, so there it has one of its own.
pub struct Line {
    open: Open,
    slots: [Slot; 2],
    is_shared: bool,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

impl Line {
    pub fn new(site: &Website, open: Open) -> Line {
        Line { open, slots: Default::default(), is_shared: site.server.protocol == "SFTP" }
    }

    fn get(&self, slot: usize, asks: bool, cancel: &Cancel) -> Result<Arc<dyn Remote>> {
        // Others wait here, so nobody connects twice
        let mut own = lock(&self.slots[if self.is_shared { 0 } else { slot }]);
        cancel.check()?;
        if let Some(server) = own.as_ref().filter(|s| s.is_open()) {
            return Ok(server.clone());
        }
        *own = None;
        let server = (self.open)(asks, cancel)?;
        *own = Some(server.clone());
        Ok(server)
    }

    pub fn to_look(&self, asks: bool, cancel: &Cancel) -> Result<Arc<dyn Remote>> {
        self.get(0, asks, cancel)
    }

    pub fn to_send(&self, asks: bool, cancel: &Cancel) -> Result<Arc<dyn Remote>> {
        self.get(1, asks, cancel)
    }

    pub fn is_open(&self) -> bool {
        self.slots.iter().any(|s| s.try_lock().map_or(true, |s| s.as_ref().is_some_and(|s| s.is_open())))
    }

    pub fn close(&self) {
        self.slots.iter().for_each(|s| *lock(s) = None);
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Task {
    Send,
    Delete,
    Fetch,
    /// Puts the version with this sum on the server
    Restore(String),
}

#[derive(Default)]
struct Shown {
    detail: String,
    speed: String,
    paused: bool,
    is_cut_off: bool,
    finished: bool,
    failed: bool,
    /// For the speed: when it was counted last, and how much was done then
    counted: Option<(Instant, u64)>,
}

/// What did not work, by the path of the file.
pub type Problems = Vec<(PathBuf, Problem)>;

pub struct Job {
    title: String,
    pub site: Website,
    books: Arc<Books>,
    line: Arc<Line>,
    pub how: How,
    pub allowed: Allowed,
    /// Without it the first broken connection ends the work
    pub is_patient: bool,
    tasks: Vec<(Task, Row)>,
    pub cancel: Cancel,
    shown: Mutex<Shown>,
    changed: Condvar,
    /// Bytes of files that are over
    finished: AtomicU64,
    total: u64,
}

impl Job {
    pub fn new(title: String, site: Website, books: Arc<Books>, line: Arc<Line>, how: How, tasks: Vec<(Task, Row)>) -> Job {
        let size = |(task, row): &(Task, Row)| match task {
            Task::Send => row.here.map_or(0, |h| h.size),
            Task::Fetch => row.there.map_or(0, |t| t.size),
            _ => 0,
        };
        // Every file counts a little, or a thousand empty ones would show nothing
        let total = tasks.iter().map(|t| size(t) + 1000).sum();
        let allowed = Allowed { direct: site.direct, ..Default::default() };
        let cancel = Cancel::default();
        cancel.expect(total);
        Job { title, site, books, line, how, allowed, is_patient: true, tasks, cancel, shown: Default::default(), changed: Condvar::new(), finished: AtomicU64::new(0), total }
    }

    /// Everything that a look has found to send.
    pub fn sending(site: Website, books: Arc<Books>, line: Arc<Line>, how: How, rows: Vec<Row>) -> Job {
        let title = tf("Sending to {0}", &[&site.name]);
        Job::new(title, site, books, line, how, rows.into_iter().map(|r| (if r.here.is_some() { Task::Send } else { Task::Delete }, r)).collect())
    }

    pub fn count(&self) -> usize {
        self.tasks.len()
    }

    fn say(&self, detail: String) {
        lock(&self.shown).detail = detail;
    }

    /// Waits as long as it is paused, at most as long as given.
    fn rest(&self, time: Option<Duration>) -> Result<()> {
        let start = Instant::now();
        let mut shown = lock(&self.shown);
        while shown.paused || time.is_some_and(|t| start.elapsed() < t) {
            self.cancel.check()?;
            shown = self.changed.wait_timeout(shown, Duration::from_millis(100)).unwrap_or_else(|e| e.into_inner()).0;
        }
        Ok(self.cancel.check()?)
    }

    /// The server for the next file. After an interruption one waits for it and the others wait for that one.
    fn connect(&self, reconnecting: &Mutex<bool>) -> Result<Arc<dyn Remote>> {
        let mut was_cut = lock(reconnecting);
        let mut asks = !std::mem::replace(&mut *was_cut, true) && self.is_patient;
        loop {
            let mut why = match self.line.to_send(asks, &self.cancel) {
                Err(e) if self.is_patient && !matches!(e, Problem::Cancelled) => e,
                answer => return answer,
            };
            for seconds in PAUSES {
                if !why.is_passing() {
                    break;
                }
                self.say(t("The connection was interrupted. Connecting again…").into());
                self.rest(Some(Duration::from_secs(seconds)))?;
                match self.line.to_send(false, &self.cancel) {
                    Err(Problem::Cancelled) => return Err(Problem::Cancelled),
                    Err(e) => why = e,
                    server => return server,
                }
            }
            let mut shown = lock(&self.shown);
            (shown.paused, shown.is_cut_off, shown.detail) = (true, true, why.to_string());
            drop(shown);
            self.rest(None)?;
            asks = true;
        }
    }

    fn do_one(&self, sender: &Sender, task: &Task, row: &Row) -> Result<()> {
        match task {
            Task::Send => sender.send(row, &self.cancel),
            Task::Delete => sender.delete(row, &self.cancel),
            Task::Fetch => sender.fetch(row, &self.cancel),
            Task::Restore(sum) => sender.restore(row, sum, &self.cancel),
        }
    }

    /// Works until everything is done or refused. One bad file does not stop the others.
    pub fn run(&self) -> Problems {
        let _doing = log::doing(Area::Sync);
        let problems = Mutex::new(Vec::new());
        // Pages come after what they show
        for part in 0..3 {
            let tasks: Vec<_> = self.tasks.iter().filter(|(task, row)| if *task == Task::Send { turn(&row.path) == part } else { part == 2 }).collect();
            if !tasks.is_empty() {
                self.run_part(&tasks, &problems);
            }
        }
        let problems = problems.into_inner().unwrap_or_else(|e| e.into_inner());
        problems.iter().for_each(|(path, why)| why.log(Area::Sync, &self.site.here.join(path)));
        self.books.record().keep();
        let mut shown = lock(&self.shown);
        let is_cancelled = self.cancel.is_set();
        shown.failed = is_cancelled || !problems.is_empty();
        shown.detail = if is_cancelled { t("Cancelled").into() } else { problems.first().map_or(String::new(), |(path, why)| format!("{}: {why}", path.display())) };
        shown.finished = true;
        problems
    }

    fn run_part(&self, tasks: &[&(Task, Row)], problems: &Mutex<Problems>) {
        let (next, reconnecting) = (AtomicUsize::new(0), Mutex::new(false));
        let group = now();
        let folders = Arc::default();
        let lane = || {
            while let Some((task, row)) = tasks.get(next.fetch_add(1, Relaxed)) {
                let mut left = 6;
                let result = loop {
                    if let Err(e) = self.rest(None) {
                        break Err(e);
                    }
                    let server = match self.connect(&reconnecting) {
                        Ok(server) => server,
                        Err(e) => break Err(e),
                    };
                    self.say(row.path.display().to_string());
                    let mut sender = Sender::new(&self.site, &self.books, &*server, self.how);
                    let hold = || drop(self.rest(None));
                    (sender.group, sender.allowed, sender.hold, sender.folders) = (group, self.allowed, &hold, Arc::clone(&folders));
                    match self.do_one(&sender, task, row) {
                        // The same file may be the reason why the server always goes away
                        Err(e) if e.is_passing() && self.is_patient && left > 0 => {
                            left -= 1;
                            self.cancel.restart(self.total);
                            self.cancel.advance(self.finished.load(Relaxed) as usize);
                        }
                        result => break result,
                    }
                };
                let size = row.here.map_or(0, |h| h.size) + 1000;
                self.finished.fetch_add(size, Relaxed);
                self.cancel.advance(1000);
                match result {
                    Ok(()) => {}
                    Err(Problem::Cancelled) => return,
                    // The others would fail in the same way
                    Err(e @ (Problem::Lost(_) | Problem::Login | Problem::NeedsUser | Problem::KeyChanged | Problem::NoSftp)) => {
                        let mut problems = lock(problems);
                        problems.push((row.path.clone(), e));
                        next.store(tasks.len(), Relaxed);
                        return;
                    }
                    Err(e) => lock(problems).push((row.path.clone(), e)),
                }
            }
        };
        let lanes = self.line.to_send(self.is_patient, &self.cancel).map_or(1, |s| s.lanes()).min(tasks.len());
        std::thread::scope(|scope| {
            for _ in 1..lanes {
                scope.spawn(lane);
            }
            lane();
        });
    }
}

impl Work for Job {
    fn title(&self) -> &str {
        &self.title
    }

    fn state(&self) -> transfer::State {
        let mut shown = lock(&self.shown);
        let done = self.cancel.done();
        match shown.counted {
            Some((when, before)) if when.elapsed() >= Duration::from_secs(1) => {
                let speed = done.saturating_sub(before) as f64 / when.elapsed().as_secs_f64();
                shown.speed = if speed < 1.0 { String::new() } else { format!("{}/s", size_text(speed as i64)) };
                shown.counted = Some((Instant::now(), done));
            }
            None => shown.counted = Some((Instant::now(), done)),
            _ => {}
        }
        let part = if shown.finished && !shown.failed { 1.0 } else { (done as f64 / self.total.max(1) as f64).min(0.99) };
        let transfer_speed = if shown.finished { String::new() } else { decimal(shown.speed.clone()) };
        transfer::State {
            part,
            speed: transfer_speed,
            detail: shown.detail.clone(),
            paused: shown.paused,
            is_cut_off: shown.is_cut_off,
            finished: shown.finished,
            failed: shown.failed,
        }
    }

    fn pause(&self, pause: bool) {
        let mut shown = lock(&self.shown);
        shown.paused = pause;
        shown.is_cut_off &= pause;
        drop(shown);
        self.changed.notify_all();
    }

    fn cancel(&self) {
        self.cancel.cancel();
        self.changed.notify_all();
    }

    fn uses(&self, path: &Path) -> bool {
        !lock(&self.shown).finished && self.tasks.iter().any(|(_, row)| path == self.site.here.join(&row.here_path))
    }
}

/// Rows that the user may send together without looking at each of them.
pub fn to_send(rows: &[Row]) -> Vec<Row> {
    rows.iter().filter(|r| matches!(r.state, State::New | State::Changed)).cloned().collect()
}
