//! "Send at once": watches the folder of a website and sends every file that was saved. When something looks unusual it
//! stops and waits for the user.

use super::compare::{Row, State, files_here, is_changed};
use super::kept::{How, is_text};
use super::record::{Here, key};
use super::server::Problem;
use super::site::{Books, Website};
use super::work::{Job, Line};
use crate::git::{self, Head};
use crate::{Cancel, disks};
use rustix::event::{PollFd, PollFlags, Timespec, poll};
use rustix::fs::inotify::{self, CreateFlags, ReadFlags, Reader, WatchFlags};
use rustix::io::Errno;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::mem::MaybeUninit;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// Editors write a file in several steps
const QUIET: Duration = Duration::from_millis(600);
/// Something that never stops writing does not hold up the other files
const LONGEST: Duration = Duration::from_secs(3);
/// More files than this at a time are no work in an editor
const MANY: usize = 20;
const TOGETHER: Duration = Duration::from_secs(10);
const LARGE: u64 = 100 << 20;
/// Where the system cannot watch so many folders
const LOOK: Duration = Duration::from_secs(5);
const RETRIES: [u64; 5] = [2, 5, 15, 30, 60];

/// Why a single file waits.
#[derive(Clone, Debug, PartialEq)]
pub enum Why {
    /// Changed here and there
    Both,
    /// Deleted or moved here. It is never deleted there without the user
    Gone,
    Empty,
    Large,
    /// With the signs of a conflict of Git in it
    Conflict,
    Failed(String),
}

/// Why everything waits.
#[derive(Clone, Debug, PartialEq)]
pub enum Reason {
    /// So many files at a time, and the branches when it is the work of Git
    Many(usize, Option<(String, String)>),
    /// Git is in the middle of joining, and files can be half done
    Unfinished,
    Server(String),
    /// Somebody has to sign in
    Login,
    /// Files can only be written where they are, and nobody has agreed to it
    Direct,
    NoFolder,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub enum Phase {
    #[default]
    Ready,
    Sending(String),
    NoConnection,
    Stopped(Reason),
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Status {
    pub phase: Phase,
    pub held: HashMap<PathBuf, Why>,
    /// The last file that arrived, and when
    pub last: Option<(PathBuf, i64)>,
    /// The folders are looked through every few seconds, because the system cannot watch so many
    pub is_looking: bool,
}

#[derive(Default)]
struct Orders {
    is_over: bool,
    goes_on: bool,
    /// Tries at once, and may ask the user
    connect: bool,
}

struct Shared {
    orders: Mutex<Orders>,
    status: Mutex<Status>,
}

/// Ends the watching when it is dropped.
pub struct Watcher {
    shared: Arc<Shared>,
    wake: std::io::PipeWriter,
    cancel: Cancel,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

/// Whether the folder is one where the system tells about changes.
pub fn can_watch(folder: &Path) -> bool {
    disks::is_near(folder)
}

impl Watcher {
    /// `tell` is called after each change of the status, in another thread.
    pub fn start(site: Website, books: Arc<Books>, line: Arc<Line>, tell: impl Fn() + Send + 'static) -> std::io::Result<Watcher> {
        let (sleep, wake) = std::io::pipe()?;
        let shared = Arc::new(Shared { orders: Mutex::default(), status: Mutex::default() });
        let cancel = Cancel::default();
        let work = Work {
            site,
            books,
            line,
            shared: shared.clone(),
            tell: Box::new(tell),
            cancel: cancel.clone(),
            folders: HashMap::new(),
            snapshot: HashMap::new(),
            dirty: HashMap::new(),
            recent: VecDeque::new(),
            head: (None, 0),
            last_event: Instant::now(),
            before: Phase::Ready,
            next_try: None,
            tries: 0,
        };
        std::thread::Builder::new().name("website".into()).spawn(move || work.run(sleep))?;
        Ok(Watcher { shared, wake, cancel })
    }

    pub fn status(&self) -> Status {
        lock(&self.shared.status).clone()
    }

    fn order(&self, change: impl FnOnce(&mut Orders)) {
        change(&mut lock(&self.shared.orders));
        let _ = (&self.wake).write_all(&[1]);
    }

    /// The user has decided about everything that was held. What was not sent waits until it is saved again.
    pub fn go_on(&self) {
        self.order(|o| o.goes_on = true);
    }

    pub fn connect(&self) {
        self.order(|o| o.connect = true);
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        self.cancel.cancel();
        self.order(|o| o.is_over = true);
    }
}

struct Work {
    site: Website,
    books: Arc<Books>,
    line: Arc<Line>,
    shared: Arc<Shared>,
    tell: Box<dyn Fn() + Send>,
    cancel: Cancel,
    /// Watched folders by their numbers
    folders: HashMap<i32, PathBuf>,
    /// Files as they were at the last look, so that a look through all of them finds what is new
    snapshot: HashMap<PathBuf, (PathBuf, Here)>,
    /// What has changed, since when, when the last time, and how the file was then
    dirty: HashMap<PathBuf, (Instant, Instant, Option<Here>)>,
    /// Files of the last seconds
    recent: VecDeque<(Instant, PathBuf)>,
    /// The branch, and the size of the list of what `git stash` has put aside
    head: (Option<Head>, u64),
    last_event: Instant,
    /// What the user has to decide also when the folder was away in between
    before: Phase,
    next_try: Option<Instant>,
    tries: usize,
}

enum Sort {
    Nothing,
    /// Still being written
    NotYet,
    Send(Row),
    Hold(Why),
}

impl Work {
    fn run(mut self, mut sleep: std::io::PipeReader) {
        let listen = || inotify::init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK).ok();
        let mut watch = listen();
        self.head = self.git_head();
        self.snapshot = self.look_through();
        let mut is_watching = watch.as_ref().is_some_and(|w| self.watch(w, Path::new("")));
        self.set(|s| s.is_looking = !is_watching);
        if !self.site.here.is_dir() {
            self.go_away();
        }
        let mut buffer = [MaybeUninit::uninit(); 1 << 14];
        loop {
            let wait = if !self.dirty.is_empty() {
                Some(Duration::from_millis(100))
            } else {
                let to_try = self.next_try.map(|t| t.saturating_duration_since(Instant::now()));
                let to_look = (!is_watching || self.is_away()).then_some(LOOK);
                [to_try, to_look].into_iter().flatten().min()
            };
            let time = wait.and_then(|w| Timespec::try_from(w).ok());
            let mut ends = vec![PollFd::new(&sleep, PollFlags::IN)];
            ends.extend(watch.as_ref().map(|w| PollFd::new(w, PollFlags::IN)));
            let answer = poll(&mut ends, time.as_ref());
            if ends[0].revents().contains(PollFlags::IN) {
                let _ = sleep.read(&mut [0; 64]);
            }
            let orders = std::mem::take(&mut *lock(&self.shared.orders));
            if orders.is_over {
                return;
            }
            if orders.goes_on {
                self.before = Phase::Ready;
            }
            if orders.goes_on && !self.is_away() {
                self.head = self.git_head();
                self.recent.clear();
                self.next_try = None;
                self.set(|s| (s.phase, s.held) = (Phase::Ready, HashMap::new()));
            }
            if orders.connect {
                self.next_try = Some(Instant::now());
            }
            if self.is_away() {
                if !self.site.here.is_dir() {
                    continue;
                }
                // The folder is back. The old watches belong to another one, or to nothing
                self.folders.clear();
                watch = listen();
                is_watching = watch.as_ref().is_some_and(|w| self.watch(w, Path::new("")));
                let before = std::mem::replace(&mut self.before, Phase::Ready);
                self.set(|s| (s.phase, s.is_looking) = (before, !is_watching));
                self.come_back();
            } else if let Some(watch) = watch.as_ref().filter(|_| is_watching) {
                is_watching = self.read_events(watch, &mut buffer);
                if !is_watching {
                    self.set(|s| s.is_looking = true);
                }
            } else if matches!(answer, Ok(0)) && self.dirty.is_empty() {
                self.look_for_changes();
            }
            self.send_what_is_ready(orders.connect);
        }
    }

    fn set(&self, change: impl FnOnce(&mut Status)) {
        let mut status = lock(&self.shared.status);
        let before = status.clone();
        change(&mut status);
        let is_new = *status != before;
        drop(status);
        if is_new {
            (self.tell)();
        }
    }

    fn phase(&self) -> Phase {
        lock(&self.shared.status).phase.clone()
    }

    fn git_place(&self) -> Option<git::Place> {
        git::find(&self.site.here)
    }

    fn git_head(&self) -> (Option<Head>, u64) {
        let Some(place) = self.git_place() else { return (None, 0) };
        (Some(place.glance().head), place.common.join("logs/refs/stash").metadata().map_or(0, |m| m.len()))
    }

    fn look_through(&self) -> HashMap<PathBuf, (PathBuf, Here)> {
        files_here(&self.site.here, &self.site.skip, true, &self.cancel).map(|f| f.files).unwrap_or_default()
    }

    /// False when the system cannot watch any more folders.
    fn watch(&mut self, watch: &OwnedFd, folder: &Path) -> bool {
        let flags = WatchFlags::CLOSE_WRITE
            | WatchFlags::MODIFY
            | WatchFlags::CREATE
            | WatchFlags::DELETE
            | WatchFlags::MOVE
            | WatchFlags::MOVE_SELF
            | WatchFlags::ATTRIB
            | WatchFlags::ONLYDIR
            | WatchFlags::DONT_FOLLOW;
        let mut folders = vec![folder.to_path_buf()];
        while let Some(folder) = folders.pop() {
            let whole = self.site.here.join(&folder);
            match inotify::add_watch(watch, &whole, flags) {
                Ok(number) => drop(self.folders.insert(number, folder.clone())),
                Err(Errno::NOSPC | Errno::MFILE | Errno::NOMEM) => return false,
                // It has gone again, or cannot be read
                Err(_) => continue,
            }
            for entry in std::fs::read_dir(&whole).into_iter().flatten().flatten() {
                let path = folder.join(entry.file_name());
                if entry.file_type().is_ok_and(|k| k.is_dir()) && !self.site.skip.has(&path) {
                    folders.push(path);
                }
            }
        }
        true
    }

    /// `here` is what a look through the folder has found. After an event the file is looked at when it has become quiet.
    fn touch(&mut self, path: PathBuf, here: Option<Here>) {
        if self.site.skip.has_within(&path) {
            return;
        }
        let now = Instant::now();
        self.last_event = now;
        let entry = self.dirty.entry(path).or_insert((now, now, None));
        (entry.1, entry.2) = (now, here);
    }

    fn is_away(&self) -> bool {
        self.phase() == Phase::Stopped(Reason::NoFolder)
    }

    /// Without the folder nothing was deleted.
    fn go_away(&mut self) {
        self.dirty.clear();
        if let phase @ Phase::Stopped(_) = self.phase()
            && !self.is_away()
        {
            self.before = phase;
        }
        self.set(|s| s.phase = Phase::Stopped(Reason::NoFolder));
    }

    /// What was saved while nobody watched is sent. What is missing may still be on its way, and only the comparison shows it.
    fn come_back(&mut self) {
        let found = self.look_through();
        let changed: Vec<_> = found.iter().filter(|(name, new)| self.snapshot.get(*name).is_none_or(|old| old.1 != new.1)).map(|(_, new)| new.clone()).collect();
        // It was not there at the start either, and then nothing is sent by itself
        let is_first = std::mem::replace(&mut self.snapshot, found).is_empty();
        changed.into_iter().filter(|_| !is_first).for_each(|(path, here)| self.touch(path, Some(here)));
    }

    /// Everything that is not as it was at the last look.
    fn look_for_changes(&mut self) {
        if !self.site.here.is_dir() {
            return self.go_away();
        }
        let found = self.look_through();
        let changed: Vec<_> = found.iter().filter(|(name, new)| self.snapshot.get(*name).is_none_or(|old| old.1 != new.1)).map(|(_, new)| new.clone()).collect();
        let gone: Vec<PathBuf> = self.snapshot.iter().filter(|(name, _)| !found.contains_key(*name)).map(|(_, old)| old.0.clone()).collect();
        changed.into_iter().for_each(|(path, here)| self.touch(path, Some(here)));
        gone.into_iter().for_each(|path| self.touch(path, None));
    }

    fn read_events(&mut self, watch: &OwnedFd, buffer: &mut [MaybeUninit<u8>]) -> bool {
        let mut reader = Reader::new(watch, buffer);
        let mut is_watching = true;
        let mut missed = false;
        loop {
            let event = match reader.next() {
                Ok(event) => event,
                Err(Errno::INTR) => continue,
                Err(_) => break,
            };
            let flags = event.events();
            if flags.contains(ReadFlags::QUEUE_OVERFLOW) {
                missed = true;
                continue;
            }
            if flags.intersects(ReadFlags::IGNORED | ReadFlags::MOVE_SELF | ReadFlags::UNMOUNT) {
                if flags.contains(ReadFlags::IGNORED) {
                    self.folders.remove(&event.wd());
                }
                missed |= !self.site.here.is_dir();
                continue;
            }
            let Some(folder) = self.folders.get(&event.wd()) else { continue };
            let Some(name) = event.file_name() else { continue };
            let path = folder.join(OsStr::from_bytes(name.to_bytes()));
            if !flags.contains(ReadFlags::ISDIR) {
                self.touch(path, None);
                continue;
            }
            if self.site.skip.has_within(&path) {
                continue;
            }
            if flags.intersects(ReadFlags::MOVED_FROM | ReadFlags::DELETE) {
                // Under its new name it is watched anew
                let old: Vec<i32> = self.folders.iter().filter(|(_, f)| f.starts_with(&path)).map(|(n, _)| *n).collect();
                for number in old {
                    self.folders.remove(&number);
                    let _ = inotify::remove_watch(watch, number);
                }
                missed = true;
            } else if flags.intersects(ReadFlags::MOVED_TO | ReadFlags::CREATE) {
                is_watching &= self.watch(watch, &path);
                // Files can be there already
                missed = true;
            }
        }
        if missed {
            self.look_for_changes();
        }
        is_watching
    }

    /// Whether a file is the same twice, with some time between.
    fn is_settled(&mut self, path: &Path) -> bool {
        let here = self.site.here.join(path).metadata().ok().filter(|m| m.is_file()).as_ref().map(Here::of);
        let Some(entry) = self.dirty.get_mut(path).filter(|e| here.is_some() && e.2 != here) else { return true };
        if std::mem::replace(&mut entry.2, here).is_some() {
            // Written without an event, so the time of quiet begins again
            entry.1 = Instant::now();
        }
        false
    }

    /// What a changed file means.
    fn sort(&mut self, path: &Path) -> Sort {
        let whole = self.site.here.join(path);
        let name = key(path);
        let sent = self.books.record().sent.get(&name).cloned();
        let about = whole.metadata().ok().filter(|m| m.is_file());
        let Some(here) = about.as_ref().map(Here::of) else {
            self.snapshot.remove(&name);
            return if sent.is_some() { Sort::Hold(Why::Gone) } else { Sort::Nothing };
        };
        if self.dirty.get(path).is_some_and(|entry| entry.2 != Some(here)) {
            return Sort::NotYet;
        }
        self.snapshot.insert(name.clone(), (path.into(), here));
        if let Some(sent) = &sent {
            match is_changed(sent, here, &whole, &self.cancel) {
                Ok(true) => {}
                Ok(false) => {
                    if here != sent.here {
                        self.books.record().set(&name, super::record::Sent { here, ..sent.clone() });
                    }
                    self.set(|s| drop(s.held.remove(&name)));
                    return Sort::Nothing;
                }
                Err(_) => return Sort::NotYet,
            }
        }
        if here.size > LARGE {
            return Sort::Hold(Why::Large);
        }
        let ending = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
        if here.size == 0 && matches!(ending.as_str(), "html" | "htm" | "php" | "css" | "js") && sent.as_ref().is_none_or(|s| s.here.size > 0) {
            return Sort::Hold(Why::Empty);
        }
        if here.size < 2 << 20
            && let Ok(bytes) = std::fs::read(&whole)
            && is_text(&bytes)
            && bytes.split(|b| *b == b'\n').any(|line| line.starts_with(b"<<<<<<<"))
        {
            return Sort::Hold(Why::Conflict);
        }
        let there_path = self.books.theirs().as_ref().and_then(|t| t.files.get(&name).map(|f| f.0.clone())).unwrap_or_else(|| path.into());
        let state = if sent.is_some() { State::Changed } else { State::New };
        Sort::Send(Row { path: name, here_path: path.into(), there_path, here: Some(here), there: sent.map(|s| s.there), state })
    }

    fn send_what_is_ready(&mut self, asks: bool) {
        let phase = self.phase();
        if matches!(phase, Phase::Stopped(Reason::Login)) && asks {
            match self.line.to_send(true, &self.cancel) {
                Ok(_) => self.set(|s| s.phase = Phase::Ready),
                Err(_) => return,
            }
        } else if matches!(phase, Phase::Stopped(_)) {
            // The numbers next to the switch come from a look at the whole folder
            self.dirty.clear();
            return (self.tell)();
        }
        if self.dirty.is_empty() || self.next_try.is_some_and(|t| t > Instant::now()) {
            return;
        }
        let is_quiet = self.last_event.elapsed() >= QUIET;
        let ready: Vec<PathBuf> =
            self.dirty.iter().filter(|(_, (since, last, _))| last.elapsed() >= QUIET && (is_quiet || since.elapsed() > LONGEST)).map(|(path, _)| path.clone()).collect();
        if ready.is_empty() {
            return;
        }
        if !self.site.here.is_dir() {
            return self.go_away();
        }
        let place = self.git_place();
        if place.as_ref().is_some_and(|p| p.own.join("index.lock").exists()) {
            return;
        }
        // All or none, so that too many at a time are counted together
        if ready.iter().filter(|path| !self.is_settled(path)).count() > 0 {
            return;
        }
        let mut rows = Vec::new();
        let mut held = Vec::new();
        for path in ready {
            match self.sort(&path) {
                Sort::NotYet => continue,
                Sort::Nothing => {}
                Sort::Send(row) => rows.push(row),
                Sort::Hold(why) => held.push((key(&path), why)),
            }
            self.dirty.remove(&path);
        }
        let changed = rows.len() + held.len();
        if changed == 0 {
            return;
        }
        let unfinished = place.as_ref().is_some_and(|p| ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"].iter().any(|f| p.own.join(f).exists()));
        let head = self.git_head();
        let now = Instant::now();
        self.recent.retain(|(when, _)| when.elapsed() < TOGETHER);
        for path in rows.iter().map(|r| &r.path).chain(held.iter().map(|h| &h.0)) {
            self.recent.push_back((now, path.clone()));
        }
        let many = self.recent.iter().map(|r| &r.1).collect::<HashSet<_>>().len();
        let branch = |head: &Option<Head>| match head {
            Some(Head::Branch(name) | Head::Commit(name)) => name.clone(),
            _ => "…".into(),
        };
        let reason = if unfinished {
            Some(Reason::Unfinished)
        } else if head != self.head {
            Some(Reason::Many(changed, (head.0 != self.head.0).then(|| (branch(&self.head.0), branch(&head.0)))))
        } else {
            (many > MANY).then_some(Reason::Many(many, None))
        };
        if let Some(reason) = reason {
            // Files that wait for a decision are found again by the look at the whole folder
            return self.set(|s| s.phase = Phase::Stopped(reason));
        }
        self.set(|s| s.held.extend(held));
        if !rows.is_empty() {
            self.send(rows);
        }
    }

    fn send(&mut self, rows: Vec<Row>) {
        self.set(|s| s.phase = Phase::Sending(rows[0].path.display().to_string()));
        let mut job = Job::sending(self.site.clone(), self.books.clone(), self.line.clone(), How::AtOnce, rows.clone());
        (job.is_patient, job.cancel) = (false, self.cancel.clone());
        let mut problems: HashMap<PathBuf, Problem> = job.run().into_iter().collect();
        if self.cancel.is_set() {
            return;
        }
        let mut phase = Phase::Ready;
        let mut last = None;
        for row in rows {
            // What was not tried is not in the record either
            let is_sent = self.books.record().sent.get(&row.path).is_some_and(|s| Some(s.here) == row.here);
            let problem = problems.remove(&row.path);
            if is_sent && problem.is_none() {
                last = Some((row.path.clone(), crate::names::now()));
                self.set(|s| drop(s.held.remove(&row.path)));
                continue;
            }
            let why = match problem.unwrap_or(Problem::Lost(String::new())) {
                Problem::Changed => Why::Both,
                Problem::TooLarge => Why::Large,
                again @ (Problem::Lost(_) | Problem::Moving) => {
                    if again.is_passing() && phase == Phase::Ready {
                        phase = Phase::NoConnection;
                    }
                    let now = Instant::now();
                    self.dirty.entry(row.here_path).or_insert((now, now, None));
                    continue;
                }
                Problem::Login | Problem::NeedsUser => {
                    phase = Phase::Stopped(Reason::Login);
                    continue;
                }
                Problem::NoSwap => {
                    phase = Phase::Stopped(Reason::Direct);
                    continue;
                }
                e @ (Problem::KeyChanged | Problem::NoSftp) => {
                    phase = Phase::Stopped(Reason::Server(e.to_string()));
                    continue;
                }
                e => Why::Failed(e.to_string()),
            };
            self.set(|s| drop(s.held.insert(row.path.clone(), why)));
        }
        if phase == Phase::NoConnection {
            self.next_try = Some(Instant::now() + Duration::from_secs(RETRIES[self.tries.min(RETRIES.len() - 1)]));
            self.tries += 1;
        } else {
            (self.next_try, self.tries) = (None, 0);
        }
        self.set(|s| {
            s.phase = phase;
            s.last = last.or(s.last.take());
        });
    }
}
