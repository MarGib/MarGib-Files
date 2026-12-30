//! Runs the Git of the system. No shell takes part, the program is always named by its whole path, and what comes from
//! the surroundings of this program cannot send Git to another repository.

use super::address::cleaned;
use super::trust::Found;
use super::{Repository, Unfinished};
use crate::Cancel;
use crate::log::{self, Area};
use rustix::process::{Pid, Signal, kill_process, kill_process_group};
use std::ffi::{OsStr, OsString};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdout, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const PLACES: [&str; 2] = ["/usr/bin/git", "/usr/local/bin/git"];
/// The first version with all options that are used here
pub const OLDEST: (u32, u32) = (2, 26);
/// How long Git may tidy up after it was asked to stop
const PATIENCE: Duration = Duration::from_secs(5);
/// How often the wish to stop is looked at
const STEP: Duration = Duration::from_millis(50);

/// The Git that is installed, new enough for this program.
#[derive(Clone, Debug, PartialEq)]
pub struct Git {
    program: PathBuf,
    pub version: (u32, u32),
}

impl Git {
    /// Without one that is new enough, the error is the version of an older one.
    pub fn find() -> std::result::Result<Git, Option<(u32, u32)>> {
        let mut old = None;
        for place in PLACES {
            match Git::at(Path::new(place)) {
                Some(git) if git.version >= OLDEST => return Ok(git),
                Some(git) => old = old.max(Some(git.version)),
                None => {}
            }
        }
        Err(old)
    }

    pub fn at(program: &Path) -> Option<Git> {
        let answer = Command::new(program).arg("--version").current_dir("/").stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
        Some(Git { program: program.into(), version: version(&String::from_utf8_lossy(&answer.stdout))? })
    }
}

/// `git version 2.43.0`, on other systems with something after the numbers.
pub fn version(text: &str) -> Option<(u32, u32)> {
    let mut numbers = text.trim().strip_prefix("git version ")?.split(['.', ' ', '-']).map(|n| n.parse().ok());
    Some((numbers.next()??, numbers.next()??))
}

/// Why something did not work. The window has the words for each, and the words of Git are only details.
#[derive(Debug)]
pub enum Problem {
    Cancelled,
    TooLong,
    /// The user has to agree first
    NotTrusted(Vec<Found>),
    Unfinished(Unfinished),
    /// Files have both versions in them, and the user has to choose
    Conflict,
    /// It is not what the user has seen any more
    ChangedMeanwhile(PathBuf),
    /// These files would lose changes that are not recorded
    WouldOverwrite(Vec<PathBuf>),
    /// An error of the system or of the Trash
    Other(crate::Error),
    Git(Reason, String),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Reason {
    /// The folder belongs to another user of the computer
    NotOwner,
    /// Another program holds the repository
    Busy,
    Login,
    /// The server is not known yet, or its key has changed
    ServerKey,
    Unreachable,
    /// The server has something that is not here yet
    Behind,
    /// Both the server and this computer have something new
    BothSides,
    /// A server has these commits, so they are not written anew
    Sent,
    /// Commits that join branches cannot be moved
    HasMerges,
    /// The server or a hook said no
    Refused,
    NoAuthor,
    /// No server, or no branch to work with
    NoServer,
    /// The address of the server leads to no repository
    Gone,
    Unknown,
}

pub type Result<T> = std::result::Result<T, Problem>;

impl From<std::io::Error> for Problem {
    fn from(e: std::io::Error) -> Self {
        Problem::Other(e.into())
    }
}

impl From<crate::Error> for Problem {
    fn from(e: crate::Error) -> Self {
        if matches!(e, crate::Error::Cancelled) { Problem::Cancelled } else { Problem::Other(e) }
    }
}

/// Knows an error by the English words of Git.
pub fn reason(text: &str) -> Reason {
    const SIGNS: [(Reason, &[&str]); 10] = [
        (Reason::NotOwner, &["detected dubious ownership", "unsafe repository"]),
        (Reason::Busy, &[".lock': File exists"]),
        (Reason::ServerKey, &["Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED"]),
        (
            Reason::Login,
            &[
                "Authentication failed",
                "could not read Username",
                "could not read Password",
                "Permission denied (",
                "Repository not found",
                "returned error: 401",
                "returned error: 403",
            ],
        ),
        (
            Reason::Unreachable,
            &["Could not resolve host", "Failed to connect", "Connection refused", "Connection timed out", "Network is unreachable", "No route to host", "Connection reset"],
        ),
        (Reason::BothSides, &["Not possible to fast-forward"]),
        (Reason::NoAuthor, &["Please tell me who you are", "no email was given", "no name was given", "empty ident name", "useConfigOnly"]),
        (Reason::Gone, &["does not appear to be a git repository", "' not found", "' does not exist"]),
        (Reason::NoServer, &["No configured push destination", "no upstream configured", "HEAD does not point to a branch"]),
        (Reason::Refused, &["hook declined", "protected branch"]),
    ];
    SIGNS.iter().find(|(_, signs)| signs.iter().any(|s| text.contains(s))).map_or(Reason::Unknown, |s| s.0)
}

/// Files in an error about changes that would be lost.
pub fn endangered(text: &str) -> Vec<PathBuf> {
    let is_about = text.contains("would be overwritten by") || text.contains("would be removed by") || text.contains("would lose untracked files");
    text.lines().filter(|_| is_about).filter_map(|l| l.strip_prefix('\t')).map(PathBuf::from).collect()
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Step {
    Preparing,
    Receiving,
    Sending,
    Finishing,
}

/// How far Git is, by its own count.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Progress {
    pub step: Step,
    pub percent: u8,
}

/// `Receiving objects:  45% (45/100), 1.2 MiB | 3 MiB/s`
pub fn progress(line: &str) -> Option<Progress> {
    let (name, rest) = line.strip_prefix("remote: ").unwrap_or(line).split_once(':')?;
    let step = match name {
        "Receiving objects" | "Unpacking objects" => Step::Receiving,
        "Writing objects" => Step::Sending,
        "Resolving deltas" | "Updating files" => Step::Finishing,
        "Enumerating objects" | "Counting objects" | "Compressing objects" => Step::Preparing,
        _ => return None,
    };
    Some(Progress { step, percent: rest.trim_start().split_once('%')?.0.parse().ok().filter(|p| *p <= 100)? })
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Access {
    /// Only reads. No hook runs then.
    Look,
    Change,
}

pub struct Output {
    pub code: i32,
    pub out: Vec<u8>,
    pub err: String,
    /// There was more than was asked for
    pub is_cut: bool,
}

impl Output {
    /// Into the problem log, unless it only needs a password or a decision of the user.
    pub fn log(&self, command: &str) {
        if reason(&self.err) != Reason::Login && endangered(&self.err).is_empty() {
            log::error(Area::Git, &format!("exit:{}", self.code), &[("msg", &format!("{command}: {}", cleaned(self.err.trim())))]);
        }
    }

    pub fn problem(self) -> Problem {
        let files = endangered(&self.err);
        if files.is_empty() { Problem::Git(reason(&self.err), cleaned(self.err.trim())) } else { Problem::WouldOverwrite(files) }
    }
}

type OnProgress<'a> = &'a mut dyn FnMut(Progress);

/// One run of Git.
pub struct Call<'a> {
    repository: &'a Repository,
    folder: PathBuf,
    access: Access,
    arguments: Vec<OsString>,
    input: Vec<u8>,
    limit: Option<Duration>,
    most: usize,
    is_literal: bool,
    is_own: bool,
    more: Vec<(&'static str, OsString)>,
    cancel: Option<&'a Cancel>,
    on_progress: Option<OnProgress<'a>>,
}

enum Event {
    Progress(Progress),
    /// One of the two outputs has ended
    End,
    /// More came out than is wanted
    Enough,
}

impl<'a> Call<'a> {
    pub fn new<S: AsRef<OsStr>>(repository: &'a Repository, folder: &Path, access: Access, arguments: impl IntoIterator<Item = S>) -> Self {
        let arguments = arguments.into_iter().map(|a| a.as_ref().to_os_string()).collect();
        Call {
            repository,
            folder: folder.into(),
            access,
            arguments,
            input: Vec::new(),
            limit: None,
            most: usize::MAX,
            is_literal: true,
            is_own: false,
            more: Vec::new(),
            cancel: None,
            on_progress: None,
        }
    }

    /// Adds `--` and paths, from the folder of the repository.
    pub fn paths<P: AsRef<Path>>(mut self, paths: impl IntoIterator<Item = P>) -> Self {
        self.arguments.push("--".into());
        // An empty path is the whole repository, and Git writes it with a dot
        self.arguments.extend(paths.into_iter().map(|p| if p.as_ref().as_os_str().is_empty() { ".".into() } else { p.as_ref().into() }));
        self
    }

    /// Sends paths where Git reads them, because any number of them fits there.
    pub fn send_paths<P: AsRef<Path>>(mut self, paths: impl IntoIterator<Item = P>) -> Self {
        for path in paths {
            self.input.extend(path.as_ref().as_os_str().as_bytes());
            self.input.push(0);
        }
        self
    }

    pub fn send(mut self, bytes: &[u8]) -> Self {
        self.input.extend_from_slice(bytes);
        self
    }

    pub(super) fn env(mut self, name: &'static str, value: impl Into<OsString>) -> Self {
        self.more.push((name, value.into()));
        self
    }

    /// Written under the name of this program and not of the user.
    pub fn as_program(mut self) -> Self {
        self.is_own = true;
        self
    }

    pub fn limit(mut self, time: Duration) -> Self {
        self.limit = Some(time);
        self
    }

    /// Stops when more bytes than this came out.
    pub fn most(mut self, bytes: usize) -> Self {
        self.most = bytes;
        self
    }

    /// For the one command that refuses to take every path as it is.
    pub fn not_literal(mut self) -> Self {
        self.is_literal = false;
        self
    }

    pub fn cancel(mut self, cancel: &'a Cancel) -> Self {
        self.cancel = Some(cancel);
        self
    }

    pub fn on_progress(mut self, tell: OnProgress<'a>) -> Self {
        self.on_progress = Some(tell);
        self
    }

    /// What Git has printed. Anything but success is a problem.
    pub fn run(self) -> Result<Vec<u8>> {
        // Many questions are answered with an error, and that is no problem
        let command = (self.access == Access::Change).then(|| self.name());
        let answer = self.answer()?;
        if answer.code == 0 || answer.is_cut {
            return Ok(answer.out);
        }
        command.iter().for_each(|c| answer.log(c));
        Err(answer.problem())
    }

    /// The command without its options, which can hold names.
    fn name(&self) -> String {
        let mut words = self.arguments.iter();
        while let Some(word) = words.next() {
            if word == "-c" {
                words.next();
            } else {
                return word.to_string_lossy().into_owned();
            }
        }
        String::new()
    }

    /// For commands that say something with their code.
    pub fn answer(self) -> Result<Output> {
        self.repository.check(self.access)?;
        self.run_unchecked()
    }

    /// Only for reading. Git waits when nobody takes what it has found.
    pub fn stream(self) -> Result<Stream> {
        self.repository.check(self.access)?;
        if self.folder.parent().is_some_and(|p| p.as_os_str().as_bytes().contains(&b':')) {
            self.check_top()?;
        }
        let mut child = self.command().spawn()?;
        if let Some(mut pipe) = child.stdin.take() {
            std::thread::spawn(move || pipe.write_all(&self.input));
        }
        let (tell, err_ended) = channel();
        let err = child.stderr.take().map(|pipe| gather(pipe, 1 << 20, tell, false)).unwrap_or_default();
        let out = BufReader::with_capacity(1 << 16, child.stdout.take().ok_or(Problem::Cancelled)?);
        Ok(Stream { child: Arc::new(Mutex::new(child)), out, err, err_ended, is_done: false })
    }

    fn command(&self) -> Command {
        let program = &self.repository.git.program;
        let mut command = match self.access {
            Access::Look => Command::new(program),
            // Without a terminal of its own nothing can ask in the terminal that this program was started from, and
            // helpers of Git can be stopped together with it
            Access::Change => {
                let mut command = Command::new("/usr/bin/setsid");
                command.arg(program);
                command
            }
        };
        for (name, _) in std::env::vars_os().filter(|(name, _)| name.as_bytes().starts_with(b"GIT_")) {
            command.env_remove(name);
        }
        command.env("GIT_TERMINAL_PROMPT", "0").env("LANGUAGE", "en").current_dir(&self.folder);
        // Git must not go on to a repository above, whose settings nobody has looked at
        command.env("GIT_CEILING_DIRECTORIES", self.folder.parent().unwrap_or(Path::new("/")));
        if self.is_own {
            for who in ["AUTHOR", "COMMITTER"] {
                command.env(format!("GIT_{who}_NAME"), "MarGib Files").env(format!("GIT_{who}_EMAIL"), "margib-files@localhost");
            }
        }
        command.envs(self.more.iter().map(|(name, value)| (name, value)));
        if self.access == Access::Look {
            // Git itself takes ż and Ż for one letter only where the language of the system knows them
            command.env("LC_ALL", "C.UTF-8");
            command.env("GIT_OPTIONAL_LOCKS", "0").arg("--no-optional-locks");
        }
        if self.is_literal {
            command.arg("--literal-pathspecs");
        }
        command.args(["--no-pager", "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit", "-c", "submodule.recurse=false"]);
        command.args(&self.arguments).stdin(if self.input.is_empty() { Stdio::null() } else { Stdio::piped() }).stdout(Stdio::piped()).stderr(Stdio::piped());
        command
    }

    /// Runs until its end and hands on both outputs as one, in the order in which they were written. Gives the code.
    pub(super) fn tell(self, tell: &mut dyn FnMut(&[u8])) -> Result<i32> {
        self.repository.check(self.access)?;
        let (mut out, into) = std::io::pipe()?;
        let mut command = self.command();
        command.stdout(into.try_clone()?).stderr(into);
        let mut child = command.spawn()?;
        // Holds the other end of the pipe, which would never close otherwise
        drop(command);
        let (send, parts) = std::sync::mpsc::sync_channel(8);
        std::thread::spawn(move || {
            loop {
                let mut part = vec![0; 1 << 16];
                match out.read(&mut part) {
                    Ok(size @ 1..) => part.truncate(size),
                    _ => break,
                }
                if send.send(part).is_err() {
                    break;
                }
            }
        });
        let mut stopped: Option<Instant> = None;
        let mut ended: Option<(i32, Instant)> = None;
        loop {
            let is_open = match parts.recv_timeout(STEP) {
                // After a wish to stop nobody wants to see the rest
                Ok(part) => {
                    if stopped.is_none() {
                        tell(&part);
                    }
                    true
                }
                Err(e) => e == RecvTimeoutError::Timeout,
            };
            if ended.is_none() {
                ended = child.try_wait()?.map(|status| (status.code().unwrap_or(-1), Instant::now()));
            }
            // Something that a hook left running can hold the output open for as long as it likes
            if let Some((code, _)) = ended.filter(|(_, since)| !is_open || since.elapsed() > Duration::from_secs(1)) {
                return if stopped.is_some() && code != 0 { Err(Problem::Cancelled) } else { Ok(code) };
            }
            match stopped {
                None if self.cancel.is_some_and(Cancel::is_set) => stopped = Some(stop(&child, self.access, Signal::TERM)),
                Some(since) if since.elapsed() > PATIENCE => drop(stop(&child, self.access, Signal::KILL)),
                _ => {}
            }
            if !is_open {
                std::thread::sleep(Duration::from_millis(2));
            }
        }
    }

    /// Only for the question whether a repository can be trusted.
    pub(super) fn run_unchecked(mut self) -> Result<Output> {
        if self.folder.parent().is_some_and(|p| p.as_os_str().as_bytes().contains(&b':')) {
            self.check_top()?;
        }
        if self.cancel.is_some_and(Cancel::is_set) {
            return Err(Problem::Cancelled);
        }
        let mut child = self.command().spawn()?;
        if let Some(mut pipe) = child.stdin.take() {
            let input = std::mem::take(&mut self.input);
            // Git may end before it has read everything, and that is no error of its own
            std::thread::spawn(move || pipe.write_all(&input));
        }
        let (tell, events) = channel();
        let out = child.stdout.take().map(|pipe| gather(pipe, self.most, tell.clone(), false)).unwrap_or_default();
        let err = child.stderr.take().map(|pipe| gather(pipe, 1 << 20, tell, true)).unwrap_or_default();
        let (code, is_cut) = self.wait(&mut child, &events)?;
        let mut text = std::mem::take(&mut *out.lock().unwrap());
        text.truncate(self.most);
        let err = String::from_utf8_lossy(&err.lock().unwrap()).into_owned();
        Ok(Output { code, out: text, err, is_cut })
    }

    /// A colon divides the folders that Git may not enter, so there it is asked where it would work.
    fn check_top(&self) -> Result<()> {
        let mut command = Call::new(self.repository, &self.folder, Access::Look, ["rev-parse", "--show-toplevel"]).command();
        let answer = command.output()?;
        let top = OsStr::from_bytes(answer.stdout.strip_suffix(b"\n").unwrap_or(&answer.stdout));
        if answer.status.success() && Path::new(top) == self.folder {
            return Ok(());
        }
        let err = String::from_utf8_lossy(&answer.stderr).into_owned();
        Err(Output { code: 1, out: Vec::new(), err, is_cut: false }.problem())
    }

    fn wait(&mut self, child: &mut Child, events: &Receiver<Event>) -> Result<(i32, bool)> {
        let start = Instant::now();
        let mut open = 2;
        let mut is_cut = false;
        // Why it is being stopped, and since when
        let mut stopped: Option<(Option<Problem>, Instant)> = None;
        let mut is_forced = false;
        let mut ended: Option<(i32, Instant)> = None;
        loop {
            match events.recv_timeout(STEP) {
                Ok(Event::Progress(p)) => {
                    if let Some(tell) = &mut self.on_progress {
                        tell(p);
                    }
                }
                Ok(Event::End) => open -= 1,
                Ok(Event::Enough) => {
                    is_cut = true;
                    stopped.get_or_insert_with(|| (None, stop(child, self.access, Signal::TERM)));
                }
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => open = 0,
            }
            if open <= 0 && stopped.is_none() && self.cancel.is_none() && self.limit.is_none() {
                return Ok((child.wait()?.code().unwrap_or(-1), is_cut));
            }
            if ended.is_none() {
                ended = child.try_wait()?.map(|status| (status.code().unwrap_or(-1), Instant::now()));
            }
            // Something that a hook left running can hold the outputs open for as long as it likes
            if let Some((code, _)) = ended.filter(|(_, since)| open <= 0 || since.elapsed() > Duration::from_secs(1)) {
                return match stopped {
                    // What was finished in spite of the wish to stop is finished
                    Some((Some(why), _)) if code != 0 => Err(why),
                    _ => Ok((code, is_cut)),
                };
            }
            if let Some((_, since)) = &stopped {
                if !is_forced && since.elapsed() > PATIENCE {
                    is_forced = true;
                    stop(child, self.access, Signal::KILL);
                }
            } else if ended.is_none() {
                let why = if self.cancel.is_some_and(Cancel::is_set) { Some(Problem::Cancelled) } else { self.limit.filter(|l| start.elapsed() > *l).map(|_| Problem::TooLong) };
                if why.is_some() {
                    stopped = Some((why, stop(child, self.access, Signal::TERM)));
                }
            }
            if open <= 0 && ended.is_none() {
                std::thread::sleep(Duration::from_millis(2));
            }
        }
    }
}

fn stop(child: &Child, access: Access, signal: Signal) -> Instant {
    let process = Pid::from_child(child);
    // It may have ended by itself in the meantime
    let _ = kill_process(process, signal);
    if access == Access::Change {
        let _ = kill_process_group(process, signal);
    }
    Instant::now()
}

/// Collects an output in the background, so that Git never waits for the program.
fn gather(mut pipe: impl Read + Send + 'static, most: usize, tell: Sender<Event>, has_progress: bool) -> Arc<Mutex<Vec<u8>>> {
    let all = Arc::new(Mutex::new(Vec::new()));
    let kept = all.clone();
    std::thread::spawn(move || {
        let mut part = vec![0; 1 << 16];
        let mut line = Vec::new();
        while let Ok(size @ 1..) = pipe.read(&mut part) {
            let mut kept = kept.lock().unwrap();
            if kept.len() <= most {
                kept.extend_from_slice(&part[..size]);
                if kept.len() > most {
                    let _ = tell.send(Event::Enough);
                }
            }
            if has_progress {
                for byte in &part[..size] {
                    if !matches!(byte, b'\r' | b'\n') {
                        line.push(*byte);
                    } else if let Some(p) = progress(&String::from_utf8_lossy(&std::mem::take(&mut line))) {
                        let _ = tell.send(Event::Progress(p));
                    }
                }
            }
        }
        let _ = tell.send(Event::End);
    });
    all
}

/// An output with a zero byte after each part, read only as fast as it is wanted.
pub struct Stream {
    child: Arc<Mutex<Child>>,
    out: BufReader<ChildStdout>,
    err: Arc<Mutex<Vec<u8>>>,
    err_ended: Receiver<Event>,
    is_done: bool,
}

/// Ends the reading from another thread.
#[derive(Clone)]
pub struct Stopper(Arc<Mutex<Child>>);

impl Stopper {
    pub fn stop(&self) {
        let _ = self.0.lock().unwrap().kill();
    }
}

impl Stream {
    /// The output as it is, for commands that tell how long each part will be.
    pub fn raw(&mut self) -> &mut impl BufRead {
        &mut self.out
    }

    pub fn stopper(&self) -> Stopper {
        Stopper(self.child.clone())
    }

    pub fn next(&mut self) -> Result<Option<Vec<u8>>> {
        let mut part = Vec::new();
        if self.is_done || self.out.read_until(0, &mut part)? == 0 {
            if !std::mem::replace(&mut self.is_done, true) {
                let status = self.child.lock().unwrap().wait()?;
                // Without a code it was stopped from here
                if let Some(code @ 1..) = status.code() {
                    let _ = self.err_ended.recv_timeout(Duration::from_secs(1));
                    let err = String::from_utf8_lossy(&self.err.lock().unwrap()).into_owned();
                    return Err(Output { code, out: Vec::new(), err, is_cut: false }.problem());
                }
            }
            return Ok(None);
        }
        part.pop_if(|b| *b == 0);
        Ok(Some(part))
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        let mut child = self.child.lock().unwrap();
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// Paths in an output with a zero byte after each.
pub fn paths(out: &[u8]) -> impl Iterator<Item = PathBuf> {
    out.split(|b| *b == 0).filter(|p| !p.is_empty()).map(|p| OsString::from_vec(p.to_vec()).into())
}
