//! The problem log: what went wrong, in a file that stays on this computer. It never stops any work and never shows
//! an error of its own. The format is the same on the three systems.

use crate::Error;
use crate::disks::mount_of;
use crate::names::readable;
use gtk::glib;
use rustix::fs::{FlockOperation, flock};
use rustix::io::Errno;
use std::cell::Cell;
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, Read, Write};
use std::marker::PhantomData;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Then the file becomes the old one, and the one before goes away
const LARGEST: u64 = 512 << 10;
const OLDEST: Duration = Duration::from_secs(30 * 24 * 3600);
/// So many entries of one kind are written in full within this time. The others are only counted
const MOST_ALIKE: u32 = 20;
const ALIKE: Duration = Duration::from_secs(600);
const MOST_WAITING: usize = 1000;
const LONGEST: usize = 500;
/// The end of the program does not wait longer for the disk
const PATIENCE: Duration = Duration::from_millis(300);
/// The system needs a moment to write its report about a crash, and the start of the program should be quick
const LOOK_AFTER: Duration = Duration::from_secs(3);
const REPORTS: &str = "/var/crash";
const FILES: [&str; 2] = ["log-old.txt", "log.txt"];
/// The date of the report that stands in the log already
const TOLD: &str = "told.txt";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Area {
    App,
    Copy,
    Move,
    Delete,
    Sync,
    Undo,
    Archive,
    Media,
    Preview,
    Server,
    Cloud,
    Phone,
    Git,
    Update,
    Other,
}

impl Area {
    fn word(self) -> String {
        format!("{self:?}").to_lowercase()
    }
}

// ── The text ──

/// Addresses without the user, the password, and everything from `?` or `#` on.
fn clean(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find("://") {
        let (before, after) = (&rest[..at], &rest[at + 3..]);
        out += &rest[..at + 3];
        let scheme = before.rsplit(|c: char| !(c.is_ascii_alphanumeric() || "+.-".contains(c))).next().unwrap_or_default();
        rest = after;
        if scheme.contains(|c: char| c.is_ascii_alphabetic()) {
            let end = after.find(|c: char| c.is_whitespace() || "\"'<>".contains(c)).unwrap_or(after.len());
            let address = after[..end].split(['?', '#']).next().unwrap_or_default();
            let host = address.split('/').next().unwrap_or_default();
            out += &address[host.rfind('@').map_or(0, |at| at + 1)..];
            rest = &after[end..];
        }
    }
    out + rest
}

fn quoted(text: &str) -> String {
    let text = clean(text);
    let mut out = String::from("\"");
    for (n, c) in text.chars().enumerate() {
        match c {
            _ if n == LONGEST => {
                out.push('…');
                break;
            }
            '\\' => out += "\\\\",
            '"' => out += "\\\"",
            '\n' => out += "\\n",
            '\t' => out += "\\t",
            c if c.is_ascii_control() => out.push(' '),
            c => out.push(c),
        }
    }
    out + "\""
}

/// One entry. Only the quoted fields may hold names, so that they can be hidden.
pub fn line(time: &str, kind: &str, area: &str, fields: &[(&str, &str)]) -> String {
    let mut line = format!("{time} {kind} {area}");
    for (key, value) in fields {
        let value = match *key {
            "path" | "to" | "server" | "msg" => quoted(value),
            _ => value.chars().map(|c| if c.is_ascii_alphanumeric() || "._:+/-".contains(c) { c } else { '_' }).collect(),
        };
        line += &format!(" {key}={value}");
    }
    line
}

/// The same text with numbers instead of names, and without the messages, because systems write paths into them.
pub fn hide(text: &str) -> String {
    let mut known: HashMap<&str, usize> = HashMap::new();
    let lines = text.split('\n').map(|line| if line.starts_with("    ") { line.to_string() } else { hidden(line, &mut known) });
    lines.collect::<Vec<_>>().join("\n")
}

fn hidden<'a>(line: &'a str, known: &mut HashMap<&'a str, usize>) -> String {
    let (mut out, mut rest) = (String::new(), line);
    while let Some((before, after)) = rest.split_once("=\"") {
        let mut is_escaped = false;
        let is_end = |c| {
            let is_end = c == '"' && !is_escaped;
            is_escaped = c == '\\' && !is_escaped;
            is_end
        };
        let end = after.find(is_end).unwrap_or(after.len());
        let (value, key) = (&after[..end], before.rsplit(' ').next().unwrap_or_default());
        rest = after.get(end + 1..).unwrap_or_default();
        if key == "msg" {
            out += before.strip_suffix(" msg").unwrap_or_default();
            continue;
        }
        let next = known.len() + 1;
        let number = known.entry(value).or_insert(next);
        out += &format!("{before}=\"<{number}>{}\"", if key == "server" { "" } else { ending(value) });
    }
    out + rest
}

fn ending(path: &str) -> &str {
    let Some(at) = path.rfind('.') else { return "" };
    let is_short = (2..=6).contains(&(path.len() - at)) && path[at + 1..].bytes().all(|b| b.is_ascii_alphanumeric());
    if is_short && !matches!(path[..at].chars().next_back(), None | Some('/' | '\\' | '.')) { &path[at..] } else { "" }
}

// ── What the program tells ──

#[derive(Default)]
struct State {
    is_on: bool,
    /// Whether the thread that writes has been started
    is_begun: bool,
    is_ending: bool,
    is_ended: bool,
    is_writing: bool,
    /// Entries, and what has begun and ended, on their way to the disk
    lines: Vec<String>,
    marks: String,
    alike: HashMap<(Area, String), Alike>,
}

struct Alike {
    since: Instant,
    written: u32,
    counted: u64,
}

static STATE: Mutex<Option<State>> = Mutex::new(None);
static WAKE: Condvar = Condvar::new();
static DONE: Condvar = Condvar::new();
static FOLDER: OnceLock<PathBuf> = OnceLock::new();

thread_local!(static DOING: Cell<Option<Area>> = const { Cell::new(None) });

type Shared = MutexGuard<'static, Option<State>>;

fn with<T>(look: impl FnOnce(&mut State) -> T) -> T {
    look(lock().get_or_insert_default())
}

fn lock() -> Shared {
    STATE.lock().unwrap_or_else(|e| e.into_inner())
}

fn now() -> String {
    glib::DateTime::now_local().and_then(|n| n.format("%Y-%m-%d %H:%M:%S")).map_or_else(|_| "-".into(), Into::into)
}

/// An entry about something that did not work. Asks no disk and waits for none.
pub fn error(area: Area, code: &str, fields: &[(&str, &str)]) {
    with(|state| {
        if !state.is_on {
            return;
        }
        let is_full = state.lines.len() >= MOST_WAITING;
        let alike = state.alike.entry((area, code.into())).or_insert_with(|| Alike { since: Instant::now(), written: 0, counted: 0 });
        if alike.written == MOST_ALIKE || is_full {
            alike.counted += 1;
            // The first one of them tells the thread when to write their number
            if alike.counted > 1 {
                return;
            }
        } else {
            alike.written += 1;
            let fields: Vec<_> = std::iter::once(("code", code)).chain(fields.iter().copied()).filter(|f| !f.1.is_empty()).collect();
            state.lines.push(line(&now(), "error", &area.word(), &fields));
        }
        WAKE.notify_one();
    });
}

/// The name of an error of the system, which is the same in every language.
fn name_of(e: &std::io::Error) -> String {
    macro_rules! names {
        ($($name:ident)*) => { [$((Errno::$name, stringify!($name))),*] };
    }
    let names = names!(ACCESS AGAIN BADF BUSY CONNABORTED CONNREFUSED CONNRESET DQUOT EXIST FBIG HOSTDOWN HOSTUNREACH INTR INVAL IO ISDIR LOOP MFILE
        NAMETOOLONG NETDOWN NETUNREACH NFILE NODEV NOENT NOEXEC NOMEM NOSPC NOSYS NOTCONN NOTDIR NOTEMPTY NOTSUP NXIO OVERFLOW PERM PIPE PROTO ROFS
        SPIPE STALE TIMEDOUT TXTBSY XDEV);
    let Some(own) = Errno::from_io_error(e) else {
        let of_glib = e.get_ref().and_then(|e| e.downcast_ref::<glib::Error>());
        return of_glib.map_or_else(|| format!("{:?}", e.kind()), |e| format!("gio:{}", e.code()));
    };
    match names.iter().find(|n| n.0 == own) {
        Some((Errno::ACCESS, _)) => "EACCES".into(),
        Some((_, name)) => format!("E{name}"),
        None => format!("errno:{}", own.raw_os_error()),
    }
}

/// The error of a file, and of the place it was on its way to. The area is that of the work that this thread does.
pub fn file(path: &Path, to: Option<&Path>, why: &Error) {
    problem(DOING.get().unwrap_or(Area::Other), Some(path), to, why);
}

pub fn problem(area: Area, path: Option<&Path>, to: Option<&Path>, why: &Error) {
    let code = match why {
        Error::Cancelled => return,
        Error::Io(e) => name_of(e),
        Error::Text(_) => "app".into(),
    };
    // The rest takes a moment, and of many errors only the first ones need it
    if !is_wanted(area, &code) {
        return error(area, &code, &[]);
    }
    let text = |path: Option<&Path>| path.map(readable).unwrap_or_default();
    let disk = to.or(path).filter(|p| p.is_absolute()).and_then(mount_of).map(|m| m.kind).unwrap_or_default();
    error(area, &code, &[("path", &text(path)), ("to", &text(to)), ("msg", &why.to_string()), ("disk", &disk)]);
}

fn is_wanted(area: Area, code: &str) -> bool {
    with(|s| s.is_on && s.alike.get(&(area, code.to_string())).is_none_or(|a| a.written < MOST_ALIKE))
}

/// For results that go on to the user.
pub trait Noted {
    fn noted(self, area: Area, path: &Path) -> Self;
}

impl<T> Noted for crate::Result<T> {
    fn noted(self, area: Area, path: &Path) -> Self {
        self.inspect_err(|e| problem(area, Some(path), None, e))
    }
}

/// While it lives, this thread works on files. After a crash the log can tell what was being done.
pub struct Doing {
    area: Area,
    before: Option<Area>,
    stays_in_its_thread: PhantomData<*const ()>,
}

pub fn doing(area: Area) -> Doing {
    mark('+', area);
    Doing { area, before: DOING.replace(Some(area)), stays_in_its_thread: PhantomData }
}

impl Drop for Doing {
    fn drop(&mut self) {
        DOING.set(self.before);
        mark('-', self.area);
    }
}

fn mark(sign: char, area: Area) {
    with(|state| {
        if state.is_begun {
            state.marks += &format!("{sign}{}\n", area.word());
            WAKE.notify_one();
        }
    });
}

/// Begins or stops to write. What is there stays. `tell` is called in the main thread when there are traces of a crash.
pub fn set_on(is_on: bool, tell: fn()) {
    let folder = std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).filter(|p| p.is_absolute());
    begin(is_on, folder.unwrap_or_else(|| glib::home_dir().join(".local/state")).join("margib-files"), Path::new(REPORTS), tell);
}

pub fn begin(is_on: bool, folder: PathBuf, reports: &Path, tell: fn()) {
    let is_first = with(|state| {
        state.is_on = is_on;
        is_on && !std::mem::replace(&mut state.is_begun, true)
    });
    let folder = FOLDER.get_or_init(|| folder);
    if is_first {
        note_panics();
        let reports = reports.to_path_buf();
        let thread = std::thread::Builder::new().name("log".into()).spawn(move || {
            if Writer::new(folder, reports, tell).and_then(Writer::work).is_err() {
                with(|state| (state.is_on, state.is_begun) = (false, false));
            }
            with(|state| (state.is_ended, state.is_writing) = (true, false));
            DONE.notify_all();
        });
        with(|state| state.is_on = thread.is_ok());
    }
}

/// Called when the program has ended in the usual way.
pub fn finish() {
    let mut state = lock();
    if let Some(own) = state.as_mut().filter(|s| s.is_begun) {
        own.is_ending = true;
        WAKE.notify_one();
        drop(DONE.wait_timeout_while(state, PATIENCE, |s| s.as_ref().is_some_and(|s| !s.is_ended)));
    }
}

/// Everything that is recorded, the oldest first, and how many errors have only been counted until now.
pub fn read() -> String {
    let is_busy = |s: &mut Option<State>| s.as_ref().is_some_and(|s| s.is_on && (s.is_writing || !s.lines.is_empty()));
    drop(DONE.wait_timeout_while(lock(), PATIENCE, is_busy));
    let read = |name| FOLDER.get().and_then(|f| std::fs::read(f.join(name)).ok()).unwrap_or_default();
    let counted: String = with(|state| state.alike.iter().filter(|a| a.1.counted > 0).map(|((area, code), a)| more(*area, code, a)).collect());
    FILES.map(|name| String::from_utf8_lossy(&read(name)).into_owned()).concat() + &counted
}

fn more(area: Area, code: &str, alike: &Alike) -> String {
    line(&now(), "more", &area.word(), &[("code", code), ("count", &alike.counted.to_string())]) + "\n"
}

pub fn delete() {
    with(|state| state.alike.values_mut().for_each(|a| a.counted = 0));
    if let Some(folder) = FOLDER.get() {
        FILES.iter().for_each(|name| drop(std::fs::remove_file(folder.join(name))));
    }
}

/// The place and the words of a panic go into a file of their own at once. Then everything goes on as without the log.
fn note_panics() {
    let usual = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |panic| {
        if let Some(folder) = FOLDER.get() {
            let place = panic.location().map_or(String::new(), |l| {
                let file = l.file();
                // Without the folders of the computer that made the package
                format!("{}:{}", file.rfind("src/").map_or("", |at| &file[at..]), l.line())
            });
            let words = panic.payload();
            let words = words.downcast_ref::<&str>().copied().or_else(|| words.downcast_ref::<String>().map(String::as_str)).unwrap_or_default();
            let path = folder.join(format!("crash-{}.txt", std::process::id()));
            let file = File::options().write(true).create(true).truncate(true).mode(0o600).open(path);
            let _ = file.and_then(|mut f| f.write_all(format!("{place}\n{words}").as_bytes()));
        }
        usual(panic);
    }));
}

// ── The thread that writes ──

/// A run of the program that did not end in the usual way.
struct Dead {
    started: u64,
    version: String,
    is_other_boot: bool,
    doing: String,
    panic: Option<(String, String)>,
}

struct Writer {
    folder: &'static Path,
    reports: PathBuf,
    tell: fn(),
    /// Locked as long as the program lives, however it ends
    running: File,
    dead: Vec<Dead>,
    look_at: Option<Instant>,
}

fn boot() -> String {
    std::fs::read_to_string("/proc/sys/kernel/random/boot_id").unwrap_or_default().trim().into()
}

impl Writer {
    fn new(folder: &'static Path, reports: PathBuf, tell: fn()) -> std::io::Result<Writer> {
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(folder)?;
        for name in FILES {
            let path = folder.join(name);
            if path.metadata().and_then(|m| m.modified()).is_ok_and(|m| m.elapsed().is_ok_and(|e| e > OLDEST)) {
                std::fs::remove_file(path)?;
            }
        }
        let dead = std::fs::read_dir(folder)?.flatten().filter_map(|e| find_dead(folder, e.file_name().to_str()?.strip_prefix("running-")?)).collect();
        let path = folder.join(format!("running-{}", std::process::id()));
        let mut running = File::options().read(true).append(true).create(true).mode(0o600).open(path)?;
        flock(&running, FlockOperation::NonBlockingLockExclusive)?;
        let started = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        running.write_all(format!("{started}\n{}\n{}\n", crate::update::VERSION, boot()).as_bytes())?;
        Ok(Writer { folder, reports, tell, running, dead, look_at: None })
    }

    fn work(mut self) -> std::io::Result<()> {
        let system = ["ID", "VERSION_ID"].map(|k| glib::os_info(k).unwrap_or_default()).join("-");
        let previous = match self.dead.iter().max_by_key(|d| d.started) {
            None => "",
            Some(d) if d.panic.is_some() || self.report(d).is_some() => "crash",
            Some(d) if d.is_other_boot => "restart",
            Some(_) => "unknown",
        };
        let fields = [("version", crate::update::VERSION), ("system", &system), ("previous", previous)];
        let mut text = line(&now(), "start", "app", &fields[..if previous.is_empty() { 2 } else { 3 }]) + "\n";
        self.look_at = (!self.dead.is_empty()).then(|| Instant::now() + LOOK_AFTER);
        loop {
            self.write(&text)?;
            let (lines, marks, is_ending) = self.wait();
            text = lines;
            self.running.write_all(marks.as_bytes())?;
            if self.look_at.is_some_and(|at| is_ending || at <= Instant::now()) {
                self.look_at = None;
                text += &self.look();
            }
            if is_ending {
                self.write(&(text + &line(&now(), "end", "app", &[]) + "\n"))?;
                for name in ["running-", "crash-"].map(|n| format!("{n}{}", std::process::id())) {
                    let _ = std::fs::remove_file(self.folder.join(&name)).or_else(|_| std::fs::remove_file(self.folder.join(name + ".txt")));
                }
                return Ok(());
            }
        }
    }

    /// Sleeps until there is something to write. Without errors nothing wakes it.
    fn wait(&self) -> (String, String, bool) {
        let mut state = lock();
        loop {
            let own = state.get_or_insert_default();
            let is_over = |a: &Alike| a.since.elapsed() >= ALIKE;
            let mut lines: String = own.lines.drain(..).map(|l| l + "\n").collect();
            let is_ending = own.is_ending;
            own.alike.retain(|(area, code), alike| {
                let is_done = is_ending || is_over(alike);
                if is_done && alike.counted > 0 {
                    lines += &more(*area, code, alike);
                }
                !is_done
            });
            let marks = std::mem::take(&mut own.marks);
            let next = own.alike.values().filter(|a| a.counted > 0).map(|a| a.since + ALIKE).chain(self.look_at).min();
            let time = next.map(|n| n.saturating_duration_since(Instant::now()));
            own.is_writing = !lines.is_empty();
            if own.is_writing || !marks.is_empty() || is_ending || self.look_at.is_some_and(|at| at <= Instant::now()) {
                return (lines, marks, is_ending);
            }
            DONE.notify_all();
            state = match time {
                Some(time) => WAKE.wait_timeout(state, time).unwrap_or_else(|e| e.into_inner()).0,
                None => WAKE.wait(state).unwrap_or_else(|e| e.into_inner()),
            };
        }
    }

    fn write(&self, text: &str) -> std::io::Result<()> {
        if text.is_empty() {
            return Ok(());
        }
        let path = self.folder.join(FILES[1]);
        let mut file = File::options().append(true).create(true).mode(0o600).open(&path)?;
        file.write_all(text.as_bytes())?;
        if file.metadata()?.len() > LARGEST { std::fs::rename(path, self.folder.join(FILES[0])) } else { Ok(()) }
    }

    /// The signal from the report of the system about a run, and the date of the report, when there is one.
    fn report(&self, dead: &Dead) -> Option<[String; 2]> {
        let path = self.reports.join(format!("_usr_bin_margib-files.{}.crash", rustix::process::getuid().as_raw()));
        let file = File::open(path).ok()?;
        if file.metadata().ok()?.mtime() < dead.started as i64 {
            return None;
        }
        let report = read_report(file);
        // The system can still write to it when the next run has already begun
        let is_told = !report[1].is_empty() && std::fs::read_to_string(self.folder.join(TOLD)).is_ok_and(|told| told == report[1]);
        (!is_told).then_some(report)
    }

    /// The entries about crashes. Without a trace of one there is none.
    fn look(&self) -> String {
        let mut text = String::new();
        let mut is_told = false;
        for dead in &self.dead {
            let mut signal = String::from("signal:");
            let more = [("doing", dead.doing.as_str()), ("version", &dead.version)];
            let more = more.into_iter().filter(|m| !m.1.is_empty());
            let fields: Vec<(&str, &str)> = if let Some((place, words)) = &dead.panic {
                [("code", "panic"), ("at", place), ("msg", words)].into_iter().chain(more).collect()
            } else if let Some([name, date]) = self.report(dead).filter(|_| !is_told) {
                is_told = true;
                signal += &name;
                let _ = std::fs::write(self.folder.join(TOLD), date);
                std::iter::once(("code", signal.as_str())).chain(more).collect()
            } else {
                continue;
            };
            text += &(line(&now(), "crash", "app", &fields) + "\n");
        }
        if !text.is_empty() {
            glib::MainContext::default().invoke(self.tell);
        }
        text
    }
}

/// Only the signal and the date: the rest is about the memory of the program. The list of its libraries comes before the signal.
fn read_report(report: File) -> [String; 2] {
    let mut found = ["unknown".to_string(), String::new()];
    for line in std::io::BufReader::new(report.take(1 << 20)).split(b'\n').map_while(Result::ok).take_while(|l| !l.starts_with(b"CoreDump:")) {
        for (name, value) in [&b"Signal: "[..], b"Date: "].iter().zip(&mut found) {
            if let Some(rest) = line.strip_prefix(*name) {
                *value = String::from_utf8_lossy(rest).into_owned();
            }
        }
    }
    found
}

/// What a run has left, when it does not live any more. Its files go away.
fn find_dead(folder: &Path, id: &str) -> Option<Dead> {
    let path = folder.join(format!("running-{id}"));
    let mut file = File::open(&path).ok()?;
    flock(&file, FlockOperation::NonBlockingLockExclusive).ok()?;
    let mut text = String::new();
    file.read_to_string(&mut text).ok()?;
    let mut lines = text.lines();
    // One that begins just now has written nothing yet
    let (started, version, own_boot) = (lines.next()?.parse().ok()?, lines.next()?.to_string(), lines.next()?);
    let mut doing: Vec<&str> = Vec::new();
    for mark in lines {
        match mark.split_at_checked(1) {
            Some(("+", area)) => doing.push(area),
            Some(("-", area)) => drop(doing.iter().rposition(|d| *d == area).map(|at| doing.remove(at))),
            _ => {}
        }
    }
    let doing = doing.join("+");
    let trace = folder.join(format!("crash-{id}.txt"));
    let panic = std::fs::read(&trace).ok().map(|t| String::from_utf8_lossy(&t).into_owned());
    let panic = panic.map(|t| t.split_once('\n').map_or((t.clone(), String::new()), |(place, words)| (place.into(), words.into())));
    let _ = (std::fs::remove_file(trace), std::fs::remove_file(path));
    Some(Dead { started, version, is_other_boot: own_boot != boot(), doing, panic })
}
