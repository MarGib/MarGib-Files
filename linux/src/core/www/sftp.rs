//! SFTP, version 3, over the ssh of the system. Keys, the agent and the user's settings of ssh work by themselves.

use super::ask::{Ask, DOOR, Door, Question, asking, question};
use super::server::{Entry, Kind, Problem, Remote, Result, is_fit};
use crate::Cancel;
use crate::sites::Site;
use rustix::process::{Pid, Signal, kill_process, kill_process_group};
use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

pub const SSH: &str = "/usr/bin/ssh";
/// Requests under way at the same time
const MANY: usize = 32;
/// The wish to stop is looked at this often
pub const STEP: Duration = Duration::from_millis(50);

const OPEN: u8 = 3;
const CLOSE: u8 = 4;
const READ: u8 = 5;
const WRITE: u8 = 6;
const LSTAT: u8 = 7;
const SETSTAT: u8 = 9;
const OPENDIR: u8 = 11;
const READDIR: u8 = 12;
const REMOVE: u8 = 13;
const MKDIR: u8 = 14;
const RMDIR: u8 = 15;
const RENAME: u8 = 18;
const EXTENDED: u8 = 200;
const STATUS: u8 = 101;
const HANDLE: u8 = 102;
const DATA: u8 = 103;
const NAME: u8 = 104;
const ATTRS: u8 = 105;

type Reply = (u32, u8, Vec<u8>);

#[derive(Default)]
struct Waiting {
    last: u32,
    open: HashMap<u32, Sender<Reply>>,
    is_over: bool,
}

impl Waiting {
    fn end(&mut self) {
        self.is_over = true;
        self.open.clear();
    }
}

pub struct Sftp {
    ssh: Ssh,
    out: Sender<Vec<u8>>,
    waiting: Arc<Mutex<Waiting>>,
    can_swap: bool,
    /// Bytes in one request
    piece: usize,
}

/// Builds one request.
struct Message(Vec<u8>);

impl Message {
    fn new(kind: u8) -> Self {
        // The length and the number are filled in when it is sent
        Message(vec![0, 0, 0, 0, kind, 0, 0, 0, 0])
    }
    fn number(mut self, n: u32) -> Self {
        self.0.extend(n.to_be_bytes());
        self
    }
    fn long(mut self, n: u64) -> Self {
        self.0.extend(n.to_be_bytes());
        self
    }
    fn text(mut self, text: &[u8]) -> Self {
        self.0.extend((text.len() as u32).to_be_bytes());
        self.0.extend(text);
        self
    }
    fn path(self, path: &Path) -> Self {
        self.text(path.as_os_str().as_bytes())
    }
}

/// Takes an answer apart. A server that sends nonsense gets None.
struct Parts<'a>(&'a [u8]);

impl<'a> Parts<'a> {
    fn take(&mut self, size: usize) -> Option<&'a [u8]> {
        let (part, rest) = self.0.split_at_checked(size)?;
        self.0 = rest;
        Some(part)
    }
    fn number(&mut self) -> Option<u32> {
        Some(u32::from_be_bytes(self.take(4)?.try_into().ok()?))
    }
    fn long(&mut self) -> Option<u64> {
        Some(u64::from_be_bytes(self.take(8)?.try_into().ok()?))
    }
    fn text(&mut self) -> Option<&'a [u8]> {
        let size = self.number()?;
        self.take(size as usize)
    }
    fn entry(&mut self, name: &[u8]) -> Option<Entry> {
        let flags = self.number()?;
        let size = if flags & 1 != 0 { self.long()? } else { 0 };
        if flags & 2 != 0 {
            self.long()?;
        }
        let mode = if flags & 4 != 0 { Some(self.number()?) } else { None };
        let time = if flags & 8 != 0 { (self.number()?, self.number()?).1 } else { 0 };
        if flags & 0x8000_0000 != 0 {
            for _ in 0..self.number()? {
                (self.text()?, self.text()?);
            }
        }
        let kind = match mode.map(|m| m & 0o170000) {
            Some(0o040000) => Kind::Folder,
            Some(0o120000) => Kind::Link,
            Some(0o100000) | None => Kind::File,
            _ => Kind::Other,
        };
        Some(Entry { name: OsStr::from_bytes(name).into(), kind, size, time: time.into(), is_rough: false, exact: None, mode: mode.map(|m| m & 0o7777) })
    }
    fn names(&mut self) -> Option<Vec<Entry>> {
        let count = self.number()?;
        (0..count)
            .map(|_| {
                let name = self.text()?;
                self.text()?;
                self.entry(name)
            })
            .collect()
    }
}

fn nonsense<T>() -> Result<T> {
    Err(Problem::Server("SFTP?".into()))
}

pub fn lost() -> Problem {
    Problem::Lost(String::new())
}

/// What an answer with a code means.
fn status(body: &[u8]) -> Result<()> {
    let mut parts = Parts(body);
    let (code, words) = (parts.number(), parts.text().unwrap_or_default());
    match code {
        Some(0) => Ok(()),
        Some(2) => Err(Problem::NotThere),
        Some(3) => Err(Problem::Denied),
        Some(6 | 7) => Err(lost()),
        _ => Err(Problem::Server(String::from_utf8_lossy(words).trim().to_string())),
    }
}

fn is_end(body: &[u8]) -> bool {
    Parts(body).number() == Some(1)
}

/// Why ssh has ended.
pub fn ending(words: &str, was_refused: bool, needs_user: bool) -> Problem {
    let has = |sign: &str| words.contains(sign);
    if has("REMOTE HOST IDENTIFICATION HAS CHANGED") {
        Problem::KeyChanged
    } else if has("subsystem request failed") || (has("sftp") && ["not found", "No such file"].into_iter().any(has)) {
        Problem::NoSftp
    } else if needs_user {
        Problem::NeedsUser
    } else if has("Host key verification failed") {
        // The user has seen the key and said no
        Problem::Cancelled
    } else if was_refused || has("Permission denied") || has("Too many authentication failures") {
        Problem::Login
    } else {
        Problem::Lost(words.trim().lines().last().unwrap_or_default().to_string())
    }
}

/// Arguments of ssh for a server, without what it should do there.
pub fn arguments(site: &Site) -> Vec<String> {
    let mut all: Vec<String> = ["-oRemoteCommand=none", "-oForwardAgent=no", "-oForwardX11=no", "-oPermitLocalCommand=no", "-oClearAllForwardings=yes"].map(String::from).into();
    // The usual port would win over the user's settings of ssh
    if site.port != 22 {
        all.extend(["-p".into(), site.port.to_string()]);
    }
    if !site.user.is_empty() {
        all.extend(["-l".into(), site.user.clone()]);
    }
    all
}

pub fn host(site: &Site) -> &str {
    site.host.trim_start_matches('[').trim_end_matches(']')
}

/// The settings of ssh can give a server another name.
fn is_same_host(site: &Site, more: &[String], asking: &str) -> bool {
    if asking == host(site) {
        return true;
    }
    let answer = Command::new(SSH).arg("-G").args(more).args(arguments(site)).arg("--").arg(host(site)).stdin(Stdio::null()).stderr(Stdio::null()).output();
    answer.is_ok_and(|a| {
        String::from_utf8_lossy(&a.stdout).lines().filter_map(|l| l.split_once(' ')).any(|(key, value)| matches!(key, "hostname" | "hostkeyalias") && value == asking)
    })
}

#[derive(Default)]
struct Asked {
    password: Option<String>,
    was_asked: bool,
    was_refused: bool,
    needs_user: bool,
}

/// This very program answers ssh, also after an update has replaced its file.
pub fn helper() -> PathBuf {
    format!("/proc/{}/exe", std::process::id()).into()
}

/// ssh on its way to a server, and then for as long as the connection lasts.
pub struct Ssh {
    child: Child,
    words: Option<JoinHandle<String>>,
    asked: Arc<Mutex<Asked>>,
    door: Option<Door>,
}

impl Ssh {
    /// `tail` is what comes after the options that every connection has.
    pub fn start(site: &Site, helper: &Path, more: &[String], tail: &[&OsStr], password: Option<String>, ask: Ask) -> Result<(Ssh, ChildStdin, ChildStdout)> {
        let asked = Arc::new(Mutex::new(Asked { password: password.filter(|p| !p.is_empty()), ..Default::default() }));
        let (own, about, options) = (asked.clone(), site.clone(), more.to_vec());
        let door = Door::open(move |text| {
            let mut kind = question(text);
            if kind == Question::Password && asking(text).is_some_and(|other| !is_same_host(&about, &options, other)) {
                // A server on the way there wants its own password
                kind = Question::Other(text.trim().to_string());
            }
            if kind == Question::Password {
                let mut own = own.lock().unwrap();
                // ssh asks once more in another way, but the password stays the same
                if std::mem::replace(&mut own.was_asked, true) {
                    own.was_refused = true;
                    return None;
                }
                if let Some(password) = own.password.take() {
                    return Some(password);
                }
            }
            let is_key = matches!(kind, Question::Key(_));
            let answer = ask(kind);
            // Without an answer about a key of the user, ssh tries the next way
            own.lock().unwrap().needs_user |= answer.is_none() && !is_key;
            answer.map(|a| if is_key { "yes".into() } else { a })
        })?;

        let mut child = Command::new("/usr/bin/setsid")
            .arg(SSH)
            .args(["-oNumberOfPasswordPrompts=1", "-oConnectTimeout=10", "-oServerAliveInterval=15", "-oServerAliveCountMax=2", "-oStrictHostKeyChecking=ask"])
            .args(more)
            .args(arguments(site))
            .args(tail)
            .env("SSH_ASKPASS", helper)
            .env("SSH_ASKPASS_REQUIRE", "force")
            .env(DOOR, door.path())
            .env("DISPLAY", std::env::var_os("DISPLAY").unwrap_or(":0".into()))
            .current_dir("/")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let (Some(to), Some(from), Some(mut err)) = (child.stdin.take(), child.stdout.take(), child.stderr.take()) else { return Err(lost()) };
        let words = std::thread::spawn(move || {
            let mut words = Vec::new();
            let _ = err.by_ref().take(1 << 16).read_to_end(&mut words);
            let rest = std::io::copy(&mut err, &mut std::io::sink());
            drop(rest);
            String::from_utf8_lossy(&words).into_owned()
        });
        Ok((Ssh { child, words: Some(words), asked, door: Some(door) }, to, from))
    }

    /// Nothing is asked any more.
    pub fn is_in(&mut self) {
        self.door = None;
    }

    pub fn has_ended(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(Some(_)))
    }

    /// Why there is no connection.
    pub fn why(&mut self, cancel: &Cancel) -> Problem {
        self.stop();
        if let Err(e) = cancel.check() {
            return e.into();
        }
        let words = self.words.take().and_then(|w| w.join().ok()).unwrap_or_default();
        let asked = self.asked.lock().unwrap();
        ending(&words, asked.was_refused, asked.needs_user)
    }

    fn stop(&mut self) {
        let process = Pid::from_child(&self.child);
        if !self.has_ended() {
            // The helpers of ssh on the way to the server end with it
            let _ = kill_process_group(process, Signal::TERM);
            let _ = kill_process(process, Signal::KILL);
            let _ = self.child.wait();
        }
    }
}

impl Drop for Ssh {
    fn drop(&mut self) {
        self.stop();
    }
}

impl Sftp {
    pub fn connect(site: &Site, password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Sftp> {
        Self::connect_with(site, &helper(), &[], password, ask, cancel)
    }

    /// With more options for ssh, because trials must not touch the user's settings, and with another helper.
    pub fn connect_with(site: &Site, helper: &Path, more: &[String], password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Sftp> {
        let (ssh, mut to, mut from) = Ssh::start(site, helper, more, &["-s", "--", host(site), "sftp"].map(OsStr::new), password, ask)?;
        // A server that has stopped reading must not hold up anybody but this thread
        let (out, letters) = channel::<Vec<u8>>();
        let waiting = Arc::new(Mutex::new(Waiting::default()));
        let own = waiting.clone();
        std::thread::spawn(move || {
            letters.iter().all(|letter| to.write_all(&letter).is_ok());
            // Known before the next letter is refused, or a broken connection would still pass for an open one
            own.lock().unwrap().end();
        });

        let (hello, greeting) = channel();
        // The number of the first answer is the version
        waiting.lock().unwrap().open.insert(3, hello);
        let own = waiting.clone();
        std::thread::spawn(move || {
            read_answers(&mut from, &own);
            own.lock().unwrap().end();
        });
        let _ = out.send(vec![0, 0, 0, 5, 1, 0, 0, 0, 3]);
        let mut server = Sftp { ssh, out, waiting, can_swap: false, piece: 32 << 10 };
        let Ok((_, 2, extensions)) = take(&greeting, cancel) else {
            return Err(server.ssh.why(cancel));
        };
        server.ssh.is_in();
        let mut parts = Parts(&extensions);
        let mut has_limits = false;
        while let (Some(name), Some(value)) = (parts.text(), parts.text()) {
            server.can_swap |= name == b"posix-rename@openssh.com" && value == b"1";
            has_limits |= name == b"limits@openssh.com";
        }
        if has_limits && let Ok((_, 201, limits)) = server.ask(Message::new(EXTENDED).text(b"limits@openssh.com"), cancel) {
            let mut parts = Parts(&limits);
            if let (Some(_), Some(read), Some(write)) = (parts.long(), parts.long(), parts.long()) {
                let known = [read, write].into_iter().filter(|n| *n > 0).min().unwrap_or(0) as usize;
                server.piece = known.clamp(32 << 10, 128 << 10);
            }
        }
        Ok(server)
    }

    /// Sends a request. The answer comes into `to`.
    fn send(&self, message: Message, to: &Sender<Reply>) -> Result<u32> {
        let mut letter = message.0;
        let size = letter.len() as u32 - 4;
        letter[..4].copy_from_slice(&size.to_be_bytes());
        let mut waiting = self.waiting.lock().unwrap();
        if waiting.is_over {
            return Err(lost());
        }
        waiting.last = waiting.last.wrapping_add(1);
        let number = waiting.last;
        waiting.open.insert(number, to.clone());
        drop(waiting);
        letter[5..9].copy_from_slice(&number.to_be_bytes());
        self.out.send(letter).map_err(|_| lost())?;
        Ok(number)
    }

    fn ask(&self, message: Message, cancel: &Cancel) -> Result<Reply> {
        let (to, from) = channel();
        self.send(message, &to)?;
        // Only the connection holds the other end now, and it lets go of it when it breaks
        drop(to);
        take(&from, cancel)
    }

    /// For requests that are only done or refused.
    fn tell(&self, message: Message, cancel: &Cancel) -> Result<()> {
        match self.ask(message, cancel)? {
            (_, STATUS, body) => status(&body),
            _ => nonsense(),
        }
    }

    fn open(&self, message: Message, cancel: &Cancel) -> Result<Handle<'_>> {
        match self.ask(message, cancel)? {
            (_, HANDLE, body) => match Parts(&body).text() {
                Some(handle) => Ok(Handle { server: self, bytes: handle.to_vec(), is_open: true }),
                None => nonsense(),
            },
            (_, STATUS, body) => status(&body).and_then(|()| nonsense()),
            _ => nonsense(),
        }
    }
}

/// Waits for an answer, but not after the wish to stop.
fn take(from: &Receiver<Reply>, cancel: &Cancel) -> Result<Reply> {
    loop {
        match from.recv_timeout(STEP) {
            Ok(reply) => return Ok(reply),
            Err(RecvTimeoutError::Timeout) => cancel.check()?,
            Err(RecvTimeoutError::Disconnected) => return Err(lost()),
        }
    }
}

fn read_answers(from: &mut impl Read, waiting: &Mutex<Waiting>) {
    let mut head = [0; 9];
    while from.read_exact(&mut head).is_ok() {
        let size = u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as usize;
        let number = u32::from_be_bytes([head[5], head[6], head[7], head[8]]);
        if !(5..=4 << 20).contains(&size) {
            return;
        }
        let mut body = vec![0; size - 5];
        if from.read_exact(&mut body).is_err() {
            return;
        }
        // Nobody may be waiting any more
        let to = waiting.lock().unwrap().open.remove(&number);
        if let Some(to) = to {
            let _ = to.send((number, head[4], body));
        }
    }
}

/// An open file on the server, closed at the end also when nobody waits for the answer.
struct Handle<'a> {
    server: &'a Sftp,
    bytes: Vec<u8>,
    is_open: bool,
}

impl Handle<'_> {
    /// Some servers tell only now that the disk is full.
    fn close(mut self, cancel: &Cancel) -> Result<()> {
        self.is_open = false;
        self.server.tell(Message::new(CLOSE).text(&self.bytes), cancel)
    }
}

impl Drop for Handle<'_> {
    fn drop(&mut self) {
        if self.is_open {
            let _ = self.server.send(Message::new(CLOSE).text(&self.bytes), &channel().0);
        }
    }
}

impl Remote for Sftp {
    fn list(&self, folder: &Path, cancel: &Cancel) -> Result<Vec<Entry>> {
        let handle = self.open(Message::new(OPENDIR).path(folder), cancel)?;
        let mut all = Vec::new();
        loop {
            match self.ask(Message::new(READDIR).text(&handle.bytes), cancel)? {
                (_, NAME, body) => match Parts(&body).names() {
                    Some(names) => all.extend(names.into_iter().filter(|e| is_fit(&e.name))),
                    None => return nonsense(),
                },
                (_, STATUS, body) if is_end(&body) => return Ok(all),
                (_, STATUS, body) => status(&body)?,
                _ => return nonsense(),
            }
        }
    }

    /// Many folders at the same time: one after another, a server far away would need minutes.
    fn walk(&self, top: &Path, cancel: &Cancel, enter: &mut dyn FnMut(&Path, &Entry) -> bool) -> Result<Vec<PathBuf>> {
        let mut closed = Vec::new();
        let mut folders = vec![PathBuf::new()];
        // Folders being opened or read, by the number of the request
        let mut under_way: HashMap<u32, (PathBuf, Option<Handle>)> = HashMap::new();
        let (to, from) = channel();
        loop {
            while under_way.len() < MANY
                && let Some(folder) = folders.pop()
            {
                let whole = if folder.as_os_str().is_empty() { top.to_path_buf() } else { top.join(&folder) };
                under_way.insert(self.send(Message::new(OPENDIR).path(&whole), &to)?, (folder, None));
            }
            if under_way.is_empty() {
                return Ok(closed);
            }
            let (number, kind, body) = loop {
                match from.recv_timeout(STEP) {
                    Ok(reply) => break reply,
                    // This end is held here as well, so a broken connection shows only there
                    Err(_) if !self.is_open() => return Err(lost()),
                    Err(_) => cancel.check()?,
                }
            };
            let Some((folder, handle)) = under_way.remove(&number) else { continue };
            let handle = match (kind, handle) {
                (HANDLE, None) => match Parts(&body).text() {
                    Some(bytes) => Handle { server: self, bytes: bytes.to_vec(), is_open: true },
                    None => return nonsense(),
                },
                (NAME, Some(handle)) => {
                    let Some(names) = Parts(&body).names() else { return nonsense() };
                    for entry in names.into_iter().filter(|e| is_fit(&e.name)) {
                        let path = folder.join(&entry.name);
                        if enter(&path, &entry) && entry.kind == Kind::Folder {
                            folders.push(path);
                        }
                    }
                    handle
                }
                (STATUS, Some(_)) if is_end(&body) => continue,
                (STATUS, _) => match status(&body) {
                    Err(Problem::Denied | Problem::NotThere | Problem::Server(_)) if !folder.as_os_str().is_empty() => {
                        closed.push(folder);
                        continue;
                    }
                    answer => return answer.and_then(|()| nonsense()),
                },
                _ => return nonsense(),
            };
            under_way.insert(self.send(Message::new(READDIR).text(&handle.bytes), &to)?, (folder, Some(handle)));
        }
    }

    fn look(&self, path: &Path, cancel: &Cancel) -> Result<Option<Entry>> {
        match self.ask(Message::new(LSTAT).path(path), cancel)? {
            (_, ATTRS, body) => match Parts(&body).entry(path.file_name().unwrap_or_default().as_bytes()) {
                Some(entry) => Ok(Some(entry)),
                None => nonsense(),
            },
            (_, STATUS, body) => match status(&body) {
                Err(Problem::NotThere) => Ok(None),
                answer => answer.and_then(|()| nonsense()),
            },
            _ => nonsense(),
        }
    }

    fn fetch(&self, path: &Path, out: &mut dyn Write, cancel: &Cancel) -> Result<()> {
        let handle = self.open(Message::new(OPEN).path(path).number(1).number(0), cancel)?;
        let read = |at: u64, size: usize| -> Result<Receiver<Reply>> {
            let (to, from) = channel();
            self.send(Message::new(READ).text(&handle.bytes).long(at).number(size as u32), &to)?;
            Ok(from)
        };
        let mut under_way = VecDeque::new();
        let (mut next, mut is_at_end) = (0, false);
        // Small files need only a few questions, large ones soon have many under way
        let mut most = 2;
        loop {
            while !is_at_end && under_way.len() < most {
                under_way.push_back((next, self.piece, read(next, self.piece)?));
                next += self.piece as u64;
            }
            let Some((at, size, from)) = under_way.pop_front() else { return handle.close(cancel) };
            match take(&from, cancel)? {
                (_, DATA, body) => {
                    let Some(data) = Parts(&body).text().filter(|d| !d.is_empty() && d.len() <= size) else { return nonsense() };
                    if is_at_end {
                        // It has grown in the meantime
                        return Err(Problem::Changed);
                    }
                    out.write_all(data)?;
                    cancel.advance(data.len());
                    if data.len() < size {
                        let (at, size) = (at + data.len() as u64, size - data.len());
                        under_way.push_front((at, size, read(at, size)?));
                    }
                    most = (most * 2).min(MANY);
                }
                (_, STATUS, body) if is_end(&body) => is_at_end = true,
                (_, STATUS, body) => status(&body)?,
                _ => return nonsense(),
            }
        }
    }

    fn store(&self, from: &mut dyn Read, path: &Path, start: u64, cancel: &Cancel) -> Result<()> {
        // To write and to create, and from the beginning also to empty
        let flags = if start == 0 { 2 | 8 | 16 } else { 2 };
        let handle = self.open(Message::new(OPEN).path(path).number(flags).number(4).number(0o600), cancel)?;
        let mut under_way: VecDeque<(usize, Receiver<Reply>)> = VecDeque::new();
        let mut at = start;
        let mut piece = vec![0; self.piece];
        let mut is_at_end = false;
        while !is_at_end || !under_way.is_empty() {
            if !is_at_end && under_way.len() < MANY {
                let mut size = 0;
                while size < piece.len() {
                    match from.read(&mut piece[size..])? {
                        0 => break,
                        more => size += more,
                    }
                }
                is_at_end = size < piece.len();
                if size > 0 {
                    let (to, answer) = channel();
                    self.send(Message::new(WRITE).text(&handle.bytes).long(at).text(&piece[..size]), &to)?;
                    under_way.push_back((size, answer));
                    at += size as u64;
                }
                continue;
            }
            let Some((size, answer)) = under_way.pop_front() else { break };
            match take(&answer, cancel)? {
                (_, STATUS, body) => status(&body)?,
                _ => return nonsense(),
            }
            cancel.advance(size);
        }
        handle.close(cancel)
    }

    fn dress(&self, path: &Path, mode: Option<u32>, time: Option<i64>, cancel: &Cancel) -> Result<()> {
        let time = time.and_then(|t| u32::try_from(t).ok());
        let mut message = Message::new(SETSTAT).path(path).number(if mode.is_some() { 4 } else { 0 } | if time.is_some() { 8 } else { 0 });
        if let Some(mode) = mode {
            message = message.number(mode);
        }
        if let Some(time) = time {
            message = message.number(time).number(time);
        }
        match self.tell(message, cancel) {
            Err(Problem::Denied | Problem::Server(_)) => Ok(()),
            answer => answer,
        }
    }

    fn set_mode(&self, path: &Path, mode: u32, cancel: &Cancel) -> Result<()> {
        self.tell(Message::new(SETSTAT).path(path).number(4).number(mode), cancel)
    }

    fn swap(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        if !self.can_swap {
            return Err(Problem::NoSwap);
        }
        self.tell(Message::new(EXTENDED).text(b"posix-rename@openssh.com").path(from).path(to), cancel)
    }

    fn rename(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Message::new(RENAME).path(from).path(to), cancel)
    }

    fn remove(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Message::new(REMOVE).path(path), cancel)
    }

    fn make_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Message::new(MKDIR).path(path).number(4).number(0o755), cancel)
    }

    fn remove_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Message::new(RMDIR).path(path), cancel)
    }

    fn lanes(&self) -> usize {
        8
    }

    fn is_open(&self) -> bool {
        !self.waiting.lock().unwrap().is_over
    }
}
