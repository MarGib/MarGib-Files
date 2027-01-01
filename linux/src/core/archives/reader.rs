//! The other side of the program that reads and makes archives. It is a process of its own, because damaged and harmful archives
//! are common: it can be ended at any time, and has no way to write a file. Its protocol is in shared/archives/README.md.

use crate::text::{t, tf};
use crate::{Cancel, Error, Result};
use std::io::{BufReader, ErrorKind, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

const INSTALLED: &str = "/usr/libexec/margib-files/read-archive";
/// It tells about its progress all the time, so silence means that something harmful keeps it busy.
const SILENCE: Duration = Duration::from_secs(30);
/// How long Cancel may take
const LOOK: Duration = Duration::from_millis(100);
/// No frame is larger, and a wrong length must not take all memory
const LARGEST: usize = 1 << 24;

/// Why reading ended.
pub(super) enum Failure {
    NeedsPassword,
    WrongPassword,
    Other(Error),
}

impl<E: Into<Error>> From<E> for Failure {
    fn from(e: E) -> Self {
        Failure::Other(e.into())
    }
}

/// The words for a code of the reader; `None` means that all is well.
fn failure(code: u8, detail: &str) -> Option<Failure> {
    Some(Failure::Other(match code {
        0 => return None,
        3 => return Some(Failure::NeedsPassword),
        4 => return Some(Failure::WrongPassword),
        1 => text(t("This is not an archive that can be opened here.")),
        5 => match detail.rsplit_once(['(', ':']) {
            // The name of the method helps to find another program for it
            Some((_, method)) if detail.contains("method") => Error::Text(tf("This way of compression is not supported: {0}", &[&method.trim_matches([')', ' '])])),
            _ => text(t("This way of compression is not supported.")),
        },
        6 => text(t("The archive could not be read from the disk.")),
        7 => text(t("This archive needs more memory than an archive may take.")),
        8 => text(t("There are too many files in this archive.")),
        _ => text(t("The archive is damaged.")),
    }))
}

fn text(words: &str) -> Error {
    Error::Text(words.to_string())
}

/// What the archive says about one entry.
pub(super) struct Header {
    pub number: u32,
    pub kind: u8,
    pub is_encrypted: bool,
    pub size: Option<u64>,
    pub time: Option<(i64, u32)>,
    pub crc: Option<u32>,
    pub mode: u16,
    pub name: Vec<u8>,
    pub link: Vec<u8>,
}

pub(super) enum Frame<'a> {
    About {
        is_part_missing: bool,
        format: String,
        filter: String,
    },
    Entry(Header),
    Data(&'a [u8]),
    /// The content of an entry is over, well or not
    End(u32, Option<Failure>),
    /// Bytes of the archive read so far, and all of them
    Progress(u64, u64),
    /// All entries were read, so many
    Done(u32),
}

/// Ends the process when the user or a long silence says so.
struct Watched {
    child: Mutex<Child>,
    is_over: AtomicBool,
    is_silent: AtomicBool,
    /// Milliseconds from the start since when an answer is awaited, or 0 while it is the program that is busy
    waits_since: AtomicU64,
    start: Instant,
}

impl Watched {
    fn kill(&self) {
        let _ = self.child.lock().unwrap_or_else(PoisonError::into_inner).kill();
    }

    fn watch(&self, cancel: &Cancel) {
        while !self.is_over.load(Relaxed) {
            let since = self.waits_since.load(Relaxed);
            let is_silent = since > 0 && self.start.elapsed().saturating_sub(Duration::from_millis(since)) > SILENCE;
            if is_silent || cancel.is_set() {
                self.is_silent.store(is_silent, Relaxed);
                return self.kill();
            }
            std::thread::park_timeout(LOOK);
        }
    }
}

/// Lets no process stay behind.
pub(super) struct Guard {
    watched: Arc<Watched>,
    watcher: Option<JoinHandle<()>>,
}

impl Guard {
    pub fn new(child: Child, cancel: &Cancel) -> Self {
        let watched = Arc::new(Watched {
            child: Mutex::new(child),
            is_over: AtomicBool::new(false),
            is_silent: AtomicBool::new(false),
            waits_since: AtomicU64::new(0),
            start: Instant::now(),
        });
        let watcher = std::thread::spawn({
            let (watched, cancel) = (watched.clone(), cancel.clone());
            move || watched.watch(&cancel)
        });
        Guard { watched, watcher: Some(watcher) }
    }

    /// For a process that has closed its outputs.
    pub fn wait(&self) -> std::io::Result<ExitStatus> {
        self.watched.child.lock().unwrap_or_else(PoisonError::into_inner).wait()
    }

    /// Whether the process has something to do for this one.
    fn waits(&self, waits: bool) {
        self.watched.waits_since.store(if waits { self.watched.start.elapsed().as_millis().max(1) as u64 } else { 0 }, Relaxed);
    }
}

pub(super) struct Reader {
    guard: Guard,
    out: BufReader<ChildStdout>,
    cancel: Cancel,
    /// The body of the last frame, and how much of the buffer it takes
    buffer: Vec<u8>,
    size: usize,
}

static PROGRAM: OnceLock<PathBuf> = OnceLock::new();

/// Another place of the reader than the installed one, for tests and for a program that runs from its build folder.
pub fn set_reader(path: &Path) {
    let _ = PROGRAM.set(path.to_path_buf());
}

fn program() -> &'static Path {
    PROGRAM.get().map_or(Path::new(INSTALLED), PathBuf::as_path)
}

pub(super) fn program_is_missing() -> Error {
    text(t("The part of the program that reads archives is missing. Install the program again."))
}

/// Knows nothing about the rest of the system but the local time, which ZIP keeps.
pub(super) fn start(command: &str) -> Command {
    let mut start = Command::new(program());
    start.arg(command).env_clear().current_dir("/");
    if let Some(zone) = std::env::var_os("TZ") {
        start.env("TZ", zone);
    }
    start
}

pub(super) fn send(to: &mut ChildStdin, kind: u8, body: &[u8]) -> std::io::Result<()> {
    to.write_all(&[kind])?;
    to.write_all(&(body.len() as u32).to_le_bytes())?;
    to.write_all(body)
}

impl Reader {
    /// `command` is "list", "read" or "test". `numbers` are the entries to read, in order; none means all.
    pub fn start(command: &str, parts: &[PathBuf], password: Option<&str>, numbers: Option<&[u32]>, cancel: &Cancel) -> Result<Self> {
        cancel.check()?;
        let mut child = match start(command).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn() {
            Err(e) if e.kind() == ErrorKind::NotFound => return Err(program_is_missing()),
            child => child?,
        };
        let (Some(mut input), Some(output)) = (child.stdin.take(), child.stdout.take()) else { return Err(std::io::Error::from(ErrorKind::BrokenPipe).into()) };
        let reader = Reader { guard: Guard::new(child, cancel), out: BufReader::with_capacity(1 << 16, output), cancel: cancel.clone(), buffer: Vec::new(), size: 0 };
        let mut ask = || -> std::io::Result<()> {
            for part in parts {
                send(&mut input, b'F', std::path::absolute(part)?.as_os_str().as_bytes())?;
            }
            if let Some(password) = password {
                send(&mut input, b'P', password.as_bytes())?;
            }
            if let Some(numbers) = numbers {
                send(&mut input, b'N', &numbers.iter().flat_map(|n| n.to_le_bytes()).collect::<Vec<u8>>())?;
            }
            send(&mut input, b'G', b"")
        };
        match ask() {
            // It ended early and its answer says why
            Err(e) if e.kind() != ErrorKind::BrokenPipe => Err(e.into()),
            _ => Ok(reader),
        }
    }

    fn fill(&mut self) -> std::io::Result<u8> {
        let mut head = [0; 5];
        self.out.read_exact(&mut head)?;
        let size = u32::from_le_bytes([head[1], head[2], head[3], head[4]]) as usize;
        if size > LARGEST {
            return Err(ErrorKind::InvalidData.into());
        }
        if self.buffer.len() < size {
            self.buffer.resize(size, 0);
        }
        self.out.read_exact(&mut self.buffer[..size])?;
        self.size = size;
        Ok(head[0])
    }

    /// The next frame as it comes: its kind and its content.
    pub fn frame(&mut self) -> Result<(u8, &[u8])> {
        self.cancel.check()?;
        self.guard.waits(true);
        let kind = self.fill();
        self.guard.waits(false);
        self.cancel.check()?;
        // It was ended for its silence, or something in the file broke it
        let Ok(kind) = kind else { return Err(text(t("The archive is damaged."))) };
        Ok((kind, &self.buffer[..self.size]))
    }

    pub fn next(&mut self) -> std::result::Result<Frame<'_>, Failure> {
        let (kind, body) = self.frame()?;
        let damaged = || Failure::from(text(t("The archive is damaged.")));
        let words = |bytes: &[u8]| String::from_utf8_lossy(bytes).into_owned();
        Ok(match kind {
            b'D' => Frame::Data(body),
            b'E' => Frame::Entry(header(body).ok_or_else(damaged)?),
            b'Z' => {
                let (number, rest) = body.split_first_chunk().ok_or_else(damaged)?;
                let (code, detail) = rest.split_first().ok_or_else(damaged)?;
                Frame::End(u32::from_le_bytes(*number), failure(*code, &words(detail)))
            }
            b'P' => {
                let (done, rest) = body.split_first_chunk().ok_or_else(damaged)?;
                Frame::Progress(u64::from_le_bytes(*done), u64::from_le_bytes(*rest.first_chunk().ok_or_else(damaged)?))
            }
            b'A' => {
                let (flags, names) = body.split_first().ok_or_else(damaged)?;
                let mut names = names.split(|b| *b == 0).map(words);
                Frame::About { is_part_missing: flags & 1 != 0, format: names.next().unwrap_or_default(), filter: names.next().unwrap_or_default() }
            }
            b'Q' => Frame::Done(body.first_chunk().map_or(0, |n| u32::from_le_bytes(*n))),
            b'X' => {
                let (code, detail) = body.split_first().ok_or_else(damaged)?;
                return failure(*code, &words(detail)).map_or(Ok(Frame::Done(0)), Err);
            }
            _ => return Err(damaged()),
        })
    }
}

/// The content of one entry while it comes out of the reader.
pub(super) struct Content<'a> {
    reader: &'a mut Reader,
    /// What is left of the last piece
    rest: std::ops::Range<usize>,
    /// The entry is over, and the bytes of the next one follow
    is_over: bool,
    why: Option<Failure>,
}

impl<'a> Content<'a> {
    /// Waits for the first piece: a password that does not fit is mostly known by then.
    pub fn open(reader: &'a mut Reader) -> std::result::Result<Self, Failure> {
        let mut content = Content { reader, rest: 0..0, is_over: false, why: None };
        content.fill()?;
        match content.why.take_if(|why| !matches!(why, Failure::Other(_))) {
            Some(why) => Err(why),
            None => Ok(content),
        }
    }

    /// The next piece, or the end.
    fn fill(&mut self) -> std::result::Result<(), Failure> {
        while self.rest.is_empty() && !self.is_over {
            match self.reader.next()? {
                Frame::Data(data) => self.rest = 0..data.len(),
                Frame::End(_, why) => (self.is_over, self.why) = (true, why),
                Frame::Progress(..) => {}
                _ => return Err(text(t("The archive is damaged.")).into()),
            }
        }
        Ok(())
    }

    /// Goes past what nobody has read.
    pub fn skip(mut self) -> std::result::Result<(), Failure> {
        while !self.is_over {
            self.rest = 0..0;
            self.fill()?;
        }
        Ok(())
    }
}

impl Read for Content<'_> {
    fn read(&mut self, to: &mut [u8]) -> std::io::Result<usize> {
        let why = self.fill().err().or_else(|| if self.rest.is_empty() { self.why.take() } else { None });
        match why {
            None => {}
            Some(Failure::Other(Error::Cancelled)) => return Err(ErrorKind::Interrupted.into()),
            Some(Failure::Other(Error::Io(e))) => return Err(e),
            Some(Failure::Other(e)) => return Err(std::io::Error::other(e.to_string())),
            Some(_) => return Err(std::io::Error::other(t("The password does not fit this file."))),
        }
        let count = to.len().min(self.rest.len());
        to[..count].copy_from_slice(&self.reader.buffer[self.rest.start..][..count]);
        self.rest.start += count;
        Ok(count)
    }
}

fn header(body: &[u8]) -> Option<Header> {
    let (head, rest) = body.split_first_chunk::<40>()?;
    let short = |at: usize| u32::from_le_bytes([head[at], head[at + 1], head[at + 2], head[at + 3]]);
    let long = |at: usize| u64::from(short(at)) | u64::from(short(at + 4)) << 32;
    let has = |flag: u8| head[5] & flag != 0;
    let (name, link) = rest.split_at_checked(short(32) as usize)?;
    Some(Header {
        number: short(0),
        kind: head[4],
        is_encrypted: has(1),
        size: has(2).then(|| long(8)),
        time: has(4).then(|| (long(16) as i64, short(24))),
        crc: has(8).then(|| short(28)),
        mode: u16::from_le_bytes([head[6], head[7]]),
        name: name.to_vec(),
        link: link.get(..short(36) as usize)?.to_vec(),
    })
}

impl Drop for Guard {
    fn drop(&mut self) {
        self.watched.is_over.store(true, Relaxed);
        self.watched.kill();
        if let Some(watcher) = self.watcher.take() {
            watcher.thread().unpark();
            let _ = watcher.join();
        }
        let _ = self.wait();
    }
}

/// Whether the reader is there at all.
pub fn is_installed() -> bool {
    program().is_file()
}
