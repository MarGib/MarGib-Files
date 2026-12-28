//! The only way to the phone. It does one thing at a time, so everything goes through one thread with a queue.
//!
//! A call that does not come back is stopped, and when even that does not help, its thread is left alone and a new
//! one begins with a new connection. Whatever the old one still brings is thrown away.

use super::{Away, Entry, Phone, Session, Tried, Trouble};
use crate::Cancel;
use gtk::gio;
use gtk::prelude::CancellableExt;
use std::collections::{BTreeMap, HashSet};
use std::io::{ErrorKind, Read};
use std::sync::mpsc::{Receiver, RecvTimeoutError, channel};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

/// What comes first when several things wait.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Rank {
    Check,
    /// An opened folder, a small picture, a photo to look at
    Look,
    Copy,
    /// Little pictures around the chosen one, free space
    Rest,
}

#[derive(Clone, Copy)]
pub struct Patience {
    /// Without a single byte
    pub quiet: Duration,
    /// After it was stopped
    pub stopped: Duration,
}

impl Default for Patience {
    fn default() -> Self {
        Patience { quiet: Duration::from_secs(45), stopped: Duration::from_secs(15) }
    }
}

/// Bytes in a second from a slow device
const SLOWEST: u64 = 2 << 20;

type Job = Box<dyn FnOnce(&mut Link) + Send>;

struct Running {
    number: u64,
    rank: Rank,
    stop: gio::Cancellable,
    leave: Cancel,
    beat: Beat,
    is_stopped: bool,
}

#[derive(Default)]
struct Queue {
    jobs: BTreeMap<(Rank, u64), Job>,
    count: u64,
    /// Grows when a thread is left alone
    thread: u64,
    running: Option<Running>,
    lost: HashSet<u64>,
    is_closed: bool,
    has_thread: bool,
    /// Looking at files waits so long while others are being copied
    rests_until: Option<Instant>,
}

struct Shared {
    phone: Arc<dyn Phone>,
    patience: Patience,
    queue: Mutex<Queue>,
    wake: Condvar,
}

impl Shared {
    fn queue(&self) -> MutexGuard<'_, Queue> {
        self.queue.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// When the last byte came.
#[derive(Clone)]
struct Beat(Arc<Mutex<Instant>>);

impl Beat {
    fn new() -> Self {
        Beat(Arc::new(Mutex::new(Instant::now())))
    }
    fn now(&self) {
        *self.0.lock().unwrap() = Instant::now();
    }
    /// Silence is right for so long.
    fn later(&self, time: Duration) {
        *self.0.lock().unwrap() = Instant::now() + time;
    }
    /// Nothing while silence is still right.
    fn age(&self) -> Duration {
        Instant::now().saturating_duration_since(*self.0.lock().unwrap())
    }
}

struct Stream {
    path: String,
    at: u64,
    from: Box<dyn Read>,
}

/// The connection, for the work that has its turn.
pub struct Link {
    phone: Arc<dyn Phone>,
    session: Option<Box<dyn Session>>,
    stream: Option<Stream>,
    /// Ends a call that does not come back. The phone may not answer again after it.
    stop: gio::Cancellable,
    /// Nobody waits any more: the call under way comes to its end, but no other one begins
    leave: Cancel,
    beat: Beat,
}

impl Link {
    fn session(&mut self) -> Tried<(&mut dyn Session, &gio::Cancellable)> {
        self.beat.now();
        if self.session.is_none() {
            self.session = Some(self.phone.connect(&self.stop)?);
            self.beat.now();
        }
        match &mut self.session {
            Some(session) => Ok((&mut **session, &self.stop)),
            None => Err(Trouble::Silent),
        }
    }

    /// The next call begins a new conversation.
    pub fn renew(&mut self) {
        self.stream = None;
        self.session = None;
    }

    pub fn folder(&mut self, path: &str) -> Tried<Vec<Entry>> {
        self.stream = None;
        let has_storages = self.phone.cable().is_some() && !self.phone.opens_whole();
        let (session, stop) = self.session()?;
        let entries = session.folder(path, stop)?;
        session.stayed(stop)?;
        // A storage of an Android phone always has folders. While another program keeps the phone busy, it may show
        // nothing at all and no error. A card may be empty, but not everything.
        if entries.is_empty() && !path.is_empty() && !path.contains('/') && has_storages {
            for storage in session.folder("", stop)?.iter().filter(|e| e.name != path) {
                if !storage.is_folder || !session.folder(&storage.name, stop)?.is_empty() {
                    return Ok(entries);
                }
            }
            return Err(Trouble::Away(Away::Busy));
        }
        Ok(entries)
    }

    pub fn look(&mut self, path: &str) -> Tried<Option<Entry>> {
        self.stream = None;
        let (session, stop) = self.session()?;
        let found = session.look(path, stop)?;
        if found.is_none() {
            session.stayed(stop)?;
        }
        Ok(found)
    }

    pub fn delete(&mut self, path: &str) -> Tried<()> {
        self.stream = None;
        let (session, stop) = self.session()?;
        session.delete(path, stop)
    }

    pub fn space(&mut self, path: &str) -> Tried<Option<(u64, u64)>> {
        self.stream = None;
        let (session, stop) = self.session()?;
        session.space(path, stop)
    }

    /// A piece of a file; a shorter one only at its end. The next piece goes on in the same stream when nothing
    /// else came between.
    /// `size` is the size of the whole file.
    pub fn read(&mut self, path: &str, size: u64, at: u64, length: usize) -> Tried<Vec<u8>> {
        let mut stream = match self.stream.take() {
            Some(stream) if stream.path == path && stream.at == at => stream,
            _ => {
                let (beat, opens_whole) = (self.beat.clone(), self.phone.opens_whole());
                let (session, stop) = self.session()?;
                if opens_whole {
                    beat.later(Duration::from_secs(size / SLOWEST));
                }
                Stream { path: path.into(), at, from: session.open(path, at, stop)? }
            }
        };
        let mut bytes = Vec::with_capacity(length);
        let mut buffer = vec![0; length.min(1 << 20)];
        while bytes.len() < length {
            self.beat.now();
            if self.stop.is_cancelled() {
                return Err(Trouble::Silent);
            }
            if self.leave.is_set() {
                return Err(Trouble::Cancelled);
            }
            let most = buffer.len().min(length - bytes.len());
            match stream.from.read(&mut buffer[..most]) {
                Ok(0) => return Ok(bytes),
                Ok(n) => bytes.extend_from_slice(&buffer[..n]),
                Err(e) if e.kind() == ErrorKind::Interrupted => {}
                Err(e) => return Err(Trouble::File(e.to_string())),
            }
        }
        stream.at += bytes.len() as u64;
        self.stream = Some(stream);
        Ok(bytes)
    }
}

pub struct Line(Arc<Shared>);

impl Drop for Line {
    fn drop(&mut self) {
        let mut queue = self.0.queue();
        queue.is_closed = true;
        queue.jobs.clear();
        if let Some(running) = &queue.running {
            running.leave.cancel();
        }
        self.0.wake.notify_all();
    }
}

/// Something that was asked for and comes later.
pub struct Ticket<T> {
    shared: Arc<Shared>,
    number: u64,
    rank: Rank,
    answer: Receiver<Tried<T>>,
}

fn serve(shared: &Arc<Shared>, thread: u64) {
    let mut link = Link { phone: shared.phone.clone(), session: None, stream: None, stop: gio::Cancellable::new(), leave: Cancel::default(), beat: Beat::new() };
    loop {
        let job = {
            let mut queue = shared.queue();
            loop {
                if queue.is_closed || queue.thread != thread {
                    return;
                }
                if let Some(((rank, number), job)) = queue.jobs.pop_first() {
                    if link.stop.is_cancelled() {
                        link.renew();
                        link.stop = gio::Cancellable::new();
                    }
                    link.leave = Cancel::default();
                    link.beat.now();
                    queue.running = Some(Running { number, rank, stop: link.stop.clone(), leave: link.leave.clone(), beat: link.beat.clone(), is_stopped: false });
                    break job;
                }
                queue = shared.wake.wait(queue).unwrap_or_else(|e| e.into_inner());
            }
        };
        job(&mut link);
        let mut queue = shared.queue();
        if queue.thread != thread {
            return;
        }
        queue.running = None;
    }
}

impl Line {
    pub fn new(phone: Arc<dyn Phone>, patience: Patience) -> Self {
        let shared = Arc::new(Shared { phone, patience, queue: Mutex::default(), wake: Condvar::new() });
        Line(shared)
    }

    pub fn phone(&self) -> &dyn Phone {
        &*self.0.phone
    }

    /// Puts work into the queue and goes on.
    pub fn begin<T: Send + 'static>(&self, rank: Rank, job: impl FnOnce(&mut Link) -> Tried<T> + Send + 'static) -> Ticket<T> {
        let (sender, answer) = channel();
        let mut queue = self.0.queue();
        queue.count += 1;
        let number = queue.count;
        let job = move |link: &mut Link| {
            let result = job(link);
            // A stopped call says anything; a lost phone needs a new conversation
            let result = if link.stop.is_cancelled() { Err(Trouble::Silent) } else { result };
            if matches!(result, Err(Trouble::Silent | Trouble::Away(_))) {
                link.renew();
            }
            let _ = sender.send(result);
        };
        queue.jobs.insert((rank, number), Box::new(job));
        if !std::mem::replace(&mut queue.has_thread, true) {
            let own = self.0.clone();
            thread::spawn(move || serve(&own, 0));
        }
        self.0.wake.notify_all();
        Ticket { shared: self.0.clone(), number, rank, answer }
    }

    /// For files that someone looks at. While others are being copied, it takes a fifth of the time at most.
    pub fn look<T: Send + 'static>(&self, cancel: &Cancel, job: impl FnOnce(&mut Link) -> Tried<T> + Send + 'static) -> Tried<T> {
        while let Some(rest) = self.rest() {
            if cancel.is_set() {
                return Err(Trouble::Cancelled);
            }
            thread::sleep(rest.min(Duration::from_millis(50)));
        }
        let timed = move |link: &mut Link| {
            let start = Instant::now();
            Ok((job(link)?, start.elapsed()))
        };
        let (result, time) = self.ask(Rank::Look, cancel, timed)?;
        self.0.queue().rests_until = Some(Instant::now() + 4 * time);
        Ok(result)
    }

    fn rest(&self) -> Option<Duration> {
        let queue = self.0.queue();
        let ranks = queue.jobs.keys().map(|k| k.0).chain(queue.running.iter().map(|r| r.rank));
        let is_copying = ranks.into_iter().any(|r| r == Rank::Copy);
        queue.rests_until.filter(|_| is_copying)?.checked_duration_since(Instant::now())
    }

    pub fn ask<T: Send + 'static>(&self, rank: Rank, cancel: &Cancel, job: impl FnOnce(&mut Link) -> Tried<T> + Send + 'static) -> Tried<T> {
        self.begin(rank, job).wait(cancel)
    }
}

impl<T> Ticket<T> {
    pub fn wait(self, cancel: &Cancel) -> Tried<T> {
        let step = (self.shared.patience.quiet / 8).min(Duration::from_millis(100));
        loop {
            match self.answer.recv_timeout(step) {
                Ok(result) => return result,
                Err(RecvTimeoutError::Disconnected) => return Err(Trouble::Silent),
                Err(RecvTimeoutError::Timeout) => {}
            }
            let mut queue = self.shared.queue();
            if queue.lost.remove(&self.number) {
                return Err(Trouble::Silent);
            }
            if cancel.is_set() {
                queue.jobs.remove(&(self.rank, self.number));
                if let Some(running) = queue.running.as_ref().filter(|r| r.number == self.number) {
                    running.leave.cancel();
                }
                return Err(Trouble::Cancelled);
            }
            self.watch(&mut queue);
        }
    }

    /// Whoever waits also looks after the call that has its turn, because it stands in the way.
    fn watch(&self, queue: &mut Queue) {
        let Patience { quiet, stopped } = self.shared.patience;
        let Some(running) = &mut queue.running else { return };
        if !running.is_stopped {
            if running.beat.age() > quiet {
                running.is_stopped = true;
                running.stop.cancel();
            }
        } else if running.beat.age() > quiet + stopped {
            queue.lost.insert(running.number);
            queue.running = None;
            queue.thread += 1;
            let (shared, thread) = (self.shared.clone(), queue.thread);
            thread::spawn(move || serve(&shared, thread));
        }
    }
}
