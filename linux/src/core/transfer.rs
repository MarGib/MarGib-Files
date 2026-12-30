//! Copying and moving with progress, pause and undo. One bad file does not stop the rest.

use crate::conflicts::{Answer, Decision, Detours, Finder};
use crate::connection::{self, Contact};
use crate::copyto;
use crate::disks::{disk_of, is_attached, is_built_in, is_near, same_disk, space};
use crate::files::{self, Copy, is_same_file};
use crate::folder::{open_dir, with_path, with_paths};
use crate::history::{self, Step};
use crate::log::{self, Area};
use crate::names::{decimal, display_name, duration_text, exists, free_name, numbered, readable, size_text};
use crate::patterns::Patterns;
use crate::place::{self, Place};
use crate::text::{plain, t, tf};
use crate::{Cancel, Error, Result, links, sizes, store, trash};
use rustix::fs::{AtFlags, CWD, FileType, Timespec, Timestamps, UTIME_OMIT};
use std::collections::{HashSet, VecDeque};
use std::ffi::OsStr;
use std::fs::Metadata;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Condvar, LazyLock, Mutex, mpsc};
use std::time::{Duration, Instant};

mod bring;

pub use crate::conflicts::Conflict;

/// In KB/s, 0 means no limit. Works at once, also for jobs under way.
static SPEED_LIMIT: AtomicU32 = AtomicU32::new(0);

pub fn set_speed_limit(megabytes: f64) {
    SPEED_LIMIT.store((megabytes * 1024.0) as u32, Relaxed);
}

pub fn speed_limit() -> f64 {
    SPEED_LIMIT.load(Relaxed) as f64 / 1024.0
}

/// One file or folder, and the full path it gets.
#[derive(Clone, Debug)]
pub struct Source {
    pub from: PathBuf,
    pub to: PathBuf,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Choice {
    KeepBoth,
    Replace,
    ReplaceOlder,
    Skip,
    Cancel,
}

/// What the user sees of a job.
#[derive(Clone, Default, Debug)]
pub struct State {
    /// From 0 to 1
    pub part: f64,
    pub speed: String,
    pub detail: String,
    pub paused: bool,
    /// A server went away and did not come back, so the job waits for the user
    pub is_cut_off: bool,
    pub finished: bool,
    pub failed: bool,
}

/// Something in the list of transfers.
pub trait Work: Send + Sync {
    fn title(&self) -> &str;
    fn state(&self) -> State;
    fn pause(&self, pause: bool);
    fn cancel(&self);
    /// It goes on by itself when the program starts again
    fn is_resumed_later(&self) -> bool {
        false
    }
    /// It reads or changes this file now
    fn uses(&self, _: &Path) -> bool {
        false
    }
}

impl Work for Job {
    fn title(&self) -> &str {
        &self.title
    }
    fn state(&self) -> State {
        self.state.lock().unwrap().clone()
    }
    fn pause(&self, pause: bool) {
        let mut state = self.state.lock().unwrap();
        state.paused = pause;
        state.is_cut_off &= pause;
        drop(state);
        self.changed.notify_all();
    }
    fn cancel(&self) {
        self.cancel.cancel();
        self.changed.notify_all();
    }
    fn uses(&self, path: &Path) -> bool {
        !self.state().finished && self.sources.iter().any(|s| path.starts_with(&s.from) || path.starts_with(&s.to))
    }
}

/// Asks about all conflicts at once, in the thread of the job, and waits for the answer.
pub type Ask = Box<dyn Fn(Vec<Conflict>) -> Answer + Send + Sync>;

/// Why a server could not be connected again.
pub struct Refusal {
    pub why: String,
    /// It would not help to try again without the user
    pub is_final: bool,
}

/// Connects a server again, in the thread of the job. The user is asked for a password only after pressing the button.
pub type Connect = Box<dyn Fn(&Path, bool) -> std::result::Result<(), Refusal> + Send + Sync>;

/// Seconds before each attempt to connect again
const PAUSES: [u64; 4] = [2, 5, 15, 30];

pub struct Job {
    pub title: String,
    pub moves: bool,
    pub sources: Vec<Source>,
    pub target: PathBuf,
    /// Only these files; without patterns all of them
    pub only: Patterns,
    pub cancel: Cancel,
    /// In the history, when it is over; 0 when nothing was done
    pub number: AtomicU64,
    /// Files that got another name, because theirs was taken after the question
    pub renamed: Mutex<Vec<String>>,
    ask: Option<Ask>,
    /// Where the files come from when they are on no disk
    place: Option<Arc<dyn Place>>,
    connect: Option<Connect>,
    /// Grows as long as something happens
    beat: AtomicU32,
    state: Mutex<State>,
    changed: Condvar,
}

impl Job {
    /// Without `ask` existing files are replaced through the Trash.
    pub fn new(sources: Vec<Source>, target: &Path, moves: bool, ask: Option<Ask>) -> Self {
        let what = match &sources[..] {
            [one] => display_name(&one.from),
            many => many.len().to_string(),
        };
        let title = format!("{}: {what} → {}", plain(if moves { "Move:" } else { "Copy:" }), display_name(target));
        let state = State { detail: "…".into(), ..Default::default() };
        Job {
            title,
            moves,
            sources,
            target: target.to_path_buf(),
            only: Patterns::default(),
            cancel: Cancel::default(),
            number: AtomicU64::default(),
            renamed: Mutex::default(),
            ask,
            place: None,
            connect: None,
            beat: AtomicU32::new(0),
            state: Mutex::new(state),
            changed: Condvar::new(),
        }
    }

    /// Copies files out of a place.
    pub fn from_place(place: Arc<dyn Place>, sources: Vec<Source>, target: &Path, ask: Option<Ask>) -> Self {
        Job { place: Some(place), ..Job::new(sources, target, false, ask) }
    }

    pub fn only(mut self, only: Patterns) -> Self {
        self.only = only;
        self
    }

    /// Without it the job gives up everything on a server that goes away.
    pub fn connecting(mut self, connect: Connect) -> Self {
        self.connect = Some(connect);
        self
    }

    /// The servers of the job, when it can connect them again.
    fn servers(&self) -> HashSet<PathBuf> {
        let paths = self.sources.iter().map(|s| s.from.as_path()).chain([self.target.as_path()]);
        paths.filter_map(connection::server_with).filter(|_| self.connect.is_some()).collect()
    }

    /// A server that does not say that it has gone would be waited for forever.
    fn watch(&self, ended: &mpsc::Receiver<()>) {
        const SILENCE: Duration = Duration::from_secs(10);
        let servers = self.servers();
        let mut last = None;
        while !servers.is_empty() && matches!(ended.recv_timeout(SILENCE), Err(mpsc::RecvTimeoutError::Timeout)) {
            let beat = Some(self.beat.load(Relaxed));
            if beat == std::mem::replace(&mut last, beat) && !self.state().paused {
                servers.iter().filter(|s| connection::contact(s) == Contact::Silent).for_each(|s| connection::cut(s));
            }
        }
    }

    fn say(&self, detail: String) {
        let mut state = self.state.lock().unwrap();
        state.speed.clear();
        state.detail = detail;
    }

    /// Does everything and gives back what went wrong. Blocks, so it needs a thread of its own.
    pub fn run(&self) -> Vec<String> {
        std::thread::scope(|scope| {
            let (_end, ended) = mpsc::channel();
            if !self.servers().is_empty() {
                scope.spawn(move || self.watch(&ended));
            }
            self.do_everything()
        })
    }

    fn do_everything(&self) -> Vec<String> {
        let _doing = log::doing(if self.moves { Area::Move } else { Area::Copy });
        let mut run = Run {
            job: self,
            tasks: Vec::new(),
            undo: Vec::new(),
            errors: Vec::new(),
            total: 0,
            done: 0,
            lost: 0,
            later: Vec::new(),
            pair: None,
            files: 0,
            files_done: 0,
            started: Instant::now(),
            waited: Duration::ZERO,
            pace: (0, 0, 0.0),
            reported: None,
            broke_at: -1,
        };
        let turn = Turn::take(self);
        let result = run.everything();
        drop(turn);
        // Temporary files for another program are nothing to undo
        if !self.target.starts_with(place::cache()) {
            self.number.store(history::record(&self.title, std::mem::take(&mut run.undo)), Relaxed);
        }
        sizes::forget(&self.target);
        for source in &self.sources {
            sizes::forget(&source.to);
            if self.moves {
                sizes::forget(&source.from);
            }
        }
        let mut errors = run.errors;
        let mut state = self.state.lock().unwrap();
        state.speed.clear();
        state.finished = true;
        match result {
            Ok(done) => {
                state.failed = !errors.is_empty();
                state.part = if state.failed { (run.done - run.lost) as f64 / run.total.max(1) as f64 } else { 1.0 };
                let words = if errors.is_empty() { t("Done").to_string() } else { format!("{}: {}", t("Errors"), errors.len()) };
                state.detail = format!("{words} • {done}");
            }
            Err(e) => {
                state.failed = true;
                state.detail = e.to_string();
                if !matches!(e, Error::Cancelled) {
                    log::file(&self.target, None, &e);
                    errors.push(e.to_string());
                }
            }
        }
        errors
    }
}

struct Task {
    from: PathBuf,
    to: PathBuf,
    size: i64,
    info: Metadata,
    /// Where it leads, when it is a link on a server. It looks like the folder or the file itself
    link: Option<PathBuf>,
    /// The whole folder only gets a new path
    whole: bool,
    /// This job has created the folder
    made: bool,
    /// Set when something had this name before the job began, and no other file of the job takes its place
    decision: Option<Decision>,
}

impl Task {
    fn is_folder(&self) -> bool {
        self.info.is_dir() && self.link.is_none()
    }
}

struct Run<'a> {
    job: &'a Job,
    tasks: Vec<Task>,
    undo: Vec<Step>,
    errors: Vec<String>,
    total: i64,
    done: i64,
    /// Bytes of files that could not be copied
    lost: i64,
    /// Files that are copied and have yet to be deleted where they were
    later: Vec<PathBuf>,
    /// The last two folders between which a file was replaced, and whether they are one
    pair: Option<(PathBuf, PathBuf, bool)>,
    files: usize,
    files_done: usize,
    started: Instant,
    waited: Duration,
    /// The limit of the speed, with the bytes and the seconds when it began
    pace: (u32, i64, f64),
    reported: Option<Instant>,
    /// How far the job was when a connection failed for the last time
    broke_at: i64,
}

/// The copying of one file.
struct OneFile<'a, 'b> {
    run: &'a mut Run<'b>,
    from: &'a Path,
    to: &'a Path,
    before: i64,
}

impl files::Watch for OneFile<'_, '_> {
    fn progress(&mut self, done: i64) -> Result<()> {
        self.run.progress(self.from, self.before + done)
    }
    fn again(&mut self, why: Error) -> Result<()> {
        self.run.again(why, &[self.from, self.to])
    }
}

/// What the system says when the connection with a server ends in the middle of something.
fn is_broken(e: &std::io::Error) -> bool {
    use rustix::io::Errno;
    matches!(
        Errno::from_io_error(e),
        Some(
            Errno::IO
                | Errno::NOTCONN
                | Errno::TIMEDOUT
                | Errno::NODEV
                | Errno::STALE
                | Errno::HOSTUNREACH
                | Errno::NETUNREACH
                | Errno::CONNRESET
                | Errno::CONNREFUSED
                | Errno::PIPE
        )
    )
}

/// A folder of a server that went away in the middle can look like one with fewer files.
fn is_whole(folder: &Path) -> Result<()> {
    if is_attached(folder) { Ok(()) } else { Err(rustix::io::Errno::NOTCONN.into()) }
}

impl Run<'_> {
    fn everything(&mut self) -> Result<String> {
        let result = if let Some(place) = &self.job.place { self.bring(&**place) } else { self.copy() };
        // When the job says that it is done, a stick can be pulled out
        if !is_built_in(&self.job.target)
            && let Ok(folder) = std::fs::File::open(&self.job.target)
        {
            let _ = rustix::fs::syncfs(&folder);
        }
        result?;
        Ok(format!("{}/{} • {}", self.files_done, self.files, size_text(self.done - self.lost)))
    }

    fn copy(&mut self) -> Result<()> {
        if self.job.ask.is_some() {
            self.job.say(t("Looking for files with the same names…").into());
        }
        for source in &self.job.sources {
            self.plan(source)?;
        }
        if !self.job.only.is_empty() {
            self.leave_out();
        }
        self.total = self.tasks.iter().map(|t| t.size).sum::<i64>().max(1);
        self.files = self.tasks.iter().filter(|t| !t.is_folder()).count();
        self.check_space()?;
        self.ask()?;
        self.started = Instant::now();
        self.make_target()?;
        let mut tasks = std::mem::take(&mut self.tasks);
        let result = self.work(&mut tasks);
        self.delete_originals(&tasks);
        self.finish_folders(&tasks);
        result
    }

    /// The folder to copy to may be new.
    fn make_target(&mut self) -> Result<()> {
        for folder in copyto::missing_folders(&self.job.target) {
            files::make_folder(&folder)?;
            self.undo.push(Step::CreatedFolder(folder));
        }
        Ok(())
    }

    fn work(&mut self, tasks: &mut [Task]) -> Result<()> {
        let count = tasks.len();
        // Nothing can get into a folder that could not be made
        let mut closed: Vec<PathBuf> = Vec::new();
        for (n, task) in tasks.iter_mut().enumerate() {
            self.go_on()?;
            let before = self.done;
            if closed.iter().any(|folder| task.to.starts_with(folder)) {
                self.done += task.size;
                self.lost += task.size;
                continue;
            }
            let mut result = if task.is_folder() { self.do_folder(task) } else { self.do_file(task) };
            // What fails before a file is copied has changed nothing yet
            while let Err(why) = result {
                self.done = before;
                result = match self.again(why, &[&task.from, &task.to]) {
                    Ok(()) if task.is_folder() => self.do_folder(task),
                    Ok(()) => self.do_file(task),
                    Err(why) => {
                        result = Err(why);
                        break;
                    }
                };
            }
            match result {
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                Err(e) => {
                    self.errors.push(with_paths(&task.from, Some(&task.to), connection::reason(&task.to, e)));
                    self.lost += (before + task.size - self.done).clamp(0, task.size);
                    if task.is_folder() {
                        closed.push(task.to.clone());
                    }
                }
                Ok(()) => self.files_done += !task.is_folder() as usize,
            }
            self.done = before + task.size;
            self.report(&task.from, n + 1 == count);
        }
        self.job.cancel.check()
    }

    // ── What has to be done, listed before anything is touched ──

    fn add(&mut self, from: PathBuf, to: PathBuf, info: Metadata, link: Option<PathBuf>) {
        // A copy of a link to a file on a server is a copy of the file. The one that is moved stays a link, because its file may be gone by then
        let link = link.filter(|_| self.job.moves || !info.is_file());
        let size = if info.is_file() && link.is_none() { info.len() as i64 } else { 0 };
        self.tasks.push(Task { from, to, size, info, link, whole: false, made: false, decision: None });
    }

    fn plan(&mut self, source: &Source) -> Result<()> {
        let both = || Ok((source.from.symlink_metadata()?, links::target(&source.from)?));
        let (info, link) = match self.keep(&source.from, both) {
            Ok(both) => both,
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            Err(e) => {
                self.errors.push(with_path(&source.from, e));
                return Ok(());
            }
        };
        let is_folder = info.is_dir() && link.is_none();
        let mut to = source.to.clone();
        if is_same_file(&source.from, &to) {
            if self.job.moves {
                return Ok(());
            }
            to = free_name(&source.to);
        } else if is_folder
            && let (Ok(real), Some(target)) = (source.from.canonicalize(), to.ancestors().skip(1).find_map(|p| p.canonicalize().ok()))
            && target.starts_with(real)
        {
            return crate::fail("A folder cannot be put inside itself.");
        }
        let first = self.tasks.len();
        // Two folders that arrive with one name stay apart
        if is_folder {
            let is_arriving = |path: &Path| self.tasks.iter().any(|t| t.to.as_os_str().eq_ignore_ascii_case(path));
            if is_arriving(&to) {
                let free = numbered(&to).find(|p| !exists(p) && !is_arriving(p));
                to = free.unwrap_or(to);
            }
        }
        // On the same disk a folder that is not there yet only gets a new path
        let whole = is_folder && self.job.moves && self.job.only.is_empty() && !exists(&to) && same_disk(&source.from, &to);
        self.add(source.from.clone(), to, info, link);
        self.tasks[first].whole = whole;
        if !is_folder || whole {
            return Ok(());
        }
        let mut folders = VecDeque::from([first]);
        while let Some(at) = folders.pop_front() {
            self.job.cancel.check()?;
            let (from, to) = (self.tasks[at].from.clone(), self.tasks[at].to.clone());
            let names = || {
                let names = links::inside(&from, &mut open_dir(&from)?).into_iter().collect::<Result<Vec<_>>>()?;
                is_whole(&from).map(|()| names)
            };
            let names = match self.keep(&from, names) {
                Ok(names) => names,
                Err(Error::Cancelled) => return Err(Error::Cancelled),
                Err(e) => {
                    self.errors.push(with_path(&from, e));
                    continue;
                }
            };
            for (name, kind) in names {
                let name = OsStr::from_bytes(name.to_bytes());
                let path = from.join(name);
                match self.keep(&path, || Ok((path.symlink_metadata()?, if kind == FileType::Symlink { links::target(&path)? } else { None }))) {
                    Ok((info, link)) => {
                        if info.is_dir() && link.is_none() {
                            folders.push_back(self.tasks.len());
                        }
                        self.add(path, to.join(name), info, link);
                    }
                    Err(Error::Cancelled) => return Err(Error::Cancelled),
                    Err(e) => self.errors.push(with_path(&path, e)),
                }
            }
        }
        Ok(())
    }

    fn check_space(&self) -> Result<()> {
        let stays = |t: &Task| self.job.moves && same_disk(&t.from, &t.to);
        // All files of one source are on the same side, so one of them is asked for each folder
        let mut needed = 0;
        let mut last: Option<(&Path, bool)> = None;
        for task in self.tasks.iter().filter(|t| t.size > 0) {
            let folder = task.from.parent().unwrap_or(&task.from);
            let free = match last {
                Some((path, stays)) if path == folder => stays,
                _ => stays(task),
            };
            last = Some((folder, free));
            needed += if free { 0 } else { task.size };
        }
        self.check_room(needed)
    }

    fn check_room(&self, needed: i64) -> Result<()> {
        match self.job.target.ancestors().find(|p| exists(p)).and_then(space) {
            Some(space) if needed > space.free => {
                let values: [&dyn std::fmt::Display; 3] = [&readable(&self.job.target), &size_text(needed), &size_text(space.free)];
                Err(Error::Text(tf("Not enough space on {0}: {1} needed, {2} free. Nothing was copied.", &values)))
            }
            _ => Ok(()),
        }
    }

    /// Leaves only the files that are wanted, and the folders around them.
    fn leave_out(&mut self) {
        let list: Vec<_> = self.tasks.iter().map(|t| (t.to.as_path(), !t.is_folder() && copyto::takes(&self.job.only, &t.from, &t.info))).collect();
        let mut needed = copyto::needed(&list).into_iter();
        self.tasks.retain(|_| needed.next().unwrap_or(true));
    }

    fn ask(&mut self) -> Result<()> {
        let mut finder = Finder::default();
        let (mut numbers, mut conflicts) = (Vec::new(), Vec::new());
        for (n, task) in self.tasks.iter().enumerate() {
            self.job.cancel.check()?;
            if let Some(conflict) = finder.meet(|| task.from.clone(), &task.to, task.is_folder(), task.size, task.info.mtime()) {
                numbers.push(n);
                conflicts.push(conflict);
            }
        }
        let (decisions, detours) = self.choose(conflicts)?;
        for (n, decision) in numbers.into_iter().zip(decisions) {
            self.tasks[n].decision = Some(decision);
        }
        if let Some(detours) = detours {
            self.tasks.retain_mut(|task| detours.target(std::mem::take(&mut task.to)).map(|to| task.to = to).is_some());
        }
        Ok(())
    }

    /// What becomes of each file, and where folders go that would land on files.
    fn choose(&self, conflicts: Vec<Conflict>) -> Result<(Vec<Decision>, Option<Detours>)> {
        if conflicts.is_empty() {
            return Ok((Vec::new(), None));
        }
        let answer = self.job.ask.as_ref().map_or(Answer::All(Choice::Replace), |ask| ask(conflicts.clone()));
        let decisions = answer.decisions(&conflicts).ok_or(Error::Cancelled)?;
        self.job.cancel.check()?;
        let detours = conflicts.iter().any(|c| c.from_folder).then(|| Detours::new(&conflicts, &decisions));
        Ok((decisions, detours))
    }

    // ── One step ──

    fn do_folder(&mut self, task: &mut Task) -> Result<()> {
        let (from, to) = (task.from.clone(), task.to.clone());
        if task.whole {
            self.rename(&from, &to, false)?;
            store::move_tags(&from, &to);
            self.undo.push(Step::Moved { from, to });
            return Ok(());
        }
        let mut was_asked = false;
        let made = self.keep(&to, || {
            // The server may have made it before it went away
            if to.is_dir() {
                return Ok(was_asked);
            }
            was_asked = true;
            files::make_folder(&to).map(|()| true)
        })?;
        if made {
            task.made = true;
            self.undo.push(Step::CreatedFolder(to));
        }
        Ok(())
    }

    fn do_file(&mut self, task: &Task) -> Result<()> {
        let moves = self.job.moves;
        let landed = self.land(Some(task), &task.to, task.decision, |run, to, replace| run.put(task, to, replace))?;
        let Some(to) = landed else { return Ok(()) };
        if moves {
            store::move_tags(&task.from, &to);
            self.undo.push(Step::Moved { from: task.from.clone(), to });
        } else {
            self.undo.push(Step::Created { from: Some(task.from.clone()), to, is_folder: false, bin: None });
        }
        Ok(())
    }

    /// Finds the name under which a file arrives, puts aside what it replaces, and lets `put` write it there. Nothing
    /// when the file is left out. `task` is there when the file comes from a disk or a server.
    fn land(&mut self, task: Option<&Task>, to: &Path, decision: Option<Decision>, put: impl FnOnce(&mut Self, &Path, bool) -> Result<()>) -> Result<Option<PathBuf>> {
        let mut to = to.to_path_buf();
        let (mut replace, mut is_new) = (false, false);
        if let Ok(there) = to.symlink_metadata() {
            if decision == Some(Decision::Skip) || task.is_some_and(|task| is_same_file(&task.from, &to)) {
                return Ok(None);
            }
            // What came during the job was not part of the question, so it stays
            if decision != Some(Decision::Replace) || there.is_dir() || task.is_some_and(|task| self.leads_to(task, &there)) {
                to = free_name(&to);
                is_new = decision.is_none();
            } else {
                replace = true;
            }
        }
        // One file can be on two disks for the system, when a server is this computer or a disk is attached twice
        if replace
            && let Some(task) = task
            && task.info.dev() != to.symlink_metadata()?.dev()
            && self.is_itself(&task.from, &to)?
        {
            return Ok(None);
        }
        // The file that is replaced waits in the Trash where its disk has one, otherwise it is swapped in one step
        let mut kept = None;
        if replace && let Ok(bin) = trash::put(&to) {
            kept = Some(bin.clone());
            self.undo.push(Step::Trashed { from: to.clone(), bin });
            replace = false;
        }
        // Without a Trash nothing would bring the file back if it was the one that is being moved
        if replace
            && self.job.moves
            && let Some(task) = task
            && self.is_itself(&task.from, &to)?
        {
            return Ok(None);
        }
        if let Err(e) = put(self, &to, replace) {
            // What was put aside comes back
            if kept.is_some_and(|bin| trash::restore(&bin, &to).is_ok()) {
                self.undo.pop();
            }
            return Err(e);
        }
        if is_new {
            self.job.renamed.lock().unwrap().push(display_name(&to));
        }
        Ok(Some(to))
    }

    /// Whether a link would take the place of the file that it leads to. With a server nobody can tell, so any file stays.
    fn leads_to(&self, task: &Task, there: &Metadata) -> bool {
        if there.is_symlink() || !(task.info.is_symlink() || task.link.is_some()) {
            return false;
        }
        let is_target = task.from.metadata().is_ok_and(|m| (m.dev(), m.ino()) == (there.dev(), there.ino()));
        is_target || !(is_near(&task.from) && is_near(&task.to)) && !matches!(links::target(&task.to), Ok(Some(_)))
    }

    /// Whether a file would replace itself, which the system does not know when it has it under two paths.
    fn is_itself(&mut self, from: &Path, to: &Path) -> Result<bool> {
        let (Some(a), Some(b)) = (from.parent(), to.parent()) else { return Ok(false) };
        if self.pair.as_ref().is_none_or(|(x, y, _)| (x.as_path(), y.as_path()) != (a, b)) {
            self.pair = Some((a.into(), b.into(), files::is_hidden_same_folder(a, b)?));
        }
        let is_one = self.pair.as_ref().is_some_and(|p| p.2);
        if is_one && from.file_name() == to.file_name() {
            return Ok(true);
        }
        // Capital letters, or a link that looks like a file, can still be the reason
        Ok((is_one || !(links::are_known(from) && links::are_known(to))) && files::is_hidden_same(from, to)?)
    }

    fn put(&mut self, task: &Task, to: &Path, replace: bool) -> Result<()> {
        let from = &task.from;
        let cancel = self.job.cancel.clone();
        let before = self.done;
        let moves = self.job.moves;
        if let Some(target) = &task.link {
            if moves && same_disk(from, to) && links::rename(from, to, replace).is_ok() {
                return Ok(());
            }
            return files::copy_link(from, target, to, Copy { replace, ..Copy::default() }, moves);
        }
        if moves && !links::may_be_hidden(from) {
            match self.rename(from, to, replace) {
                Err(e) if files::is_other_disk(&e) => {}
                result => return result,
            }
            let mut step = OneFile { run: self, from, to, before };
            return files::move_to_other_disk(from, to, replace, &cancel, &mut step);
        }
        let mut step = OneFile { run: self, from, to, before };
        if !moves {
            return files::copy_file(from, to, Copy { replace, verify: false }, &cancel, &mut step);
        }
        // What is in a hidden link belongs to another folder. Which folders are links comes out when they are deleted
        files::copy_file(from, to, Copy { replace, verify: true }, &cancel, &mut step)?;
        self.later.push(from.clone());
        Ok(())
    }

    /// A new path on the same disk. A server that went away may have done it before.
    fn rename(&mut self, from: &Path, to: &Path, replace: bool) -> Result<()> {
        let mut was_asked = false;
        self.keep(from, || {
            if std::mem::replace(&mut was_asked, true) && !links::is_there(from)? && links::is_there(to)? {
                return Ok(());
            }
            if replace { Ok(std::fs::rename(from, to)?) } else { files::rename(from, to) }
        })
    }

    /// Folders go first. A server deletes one with files in it only when it is a link, and then what it leads to has to stay.
    fn delete_originals(&mut self, tasks: &[Task]) {
        let mut gone = HashSet::new();
        let is_gone = |gone: &HashSet<&Path>, path: &Path| path.ancestors().any(|p| gone.contains(p));
        let later = std::mem::take(&mut self.later);
        if later.is_empty() {
            return;
        }
        for task in tasks.iter().filter(|t| t.is_folder() && !t.whole && self.job.only.is_empty()) {
            if !is_gone(&gone, &task.from) && task.to.is_dir() && links::delete_alone(&task.from) {
                gone.insert(task.from.as_path());
            }
        }
        for from in later.iter().filter(|p| !is_gone(&gone, p)) {
            let mut was_asked = false;
            let deleted = self.keep(from, || if std::mem::replace(&mut was_asked, true) && !links::is_there(from)? { Ok(()) } else { files::delete(from, &Cancel::default()) });
            if let Err(e) = deleted {
                self.errors.push(with_path(from, connection::reason(from, e)));
            }
        }
    }

    /// Folders get their dates and rights when nothing more is put into them; those that were moved away are removed when empty.
    fn finish_folders(&self, tasks: &[Task]) {
        for task in tasks.iter().rev().filter(|t| t.is_folder() && !t.whole) {
            if task.made {
                let times = Timestamps {
                    last_access: Timespec { tv_sec: 0, tv_nsec: UTIME_OMIT },
                    last_modification: Timespec { tv_sec: task.info.mtime(), tv_nsec: task.info.mtime_nsec() },
                };
                let _ = rustix::fs::utimensat(CWD, &task.to, &times, AtFlags::empty());
                let _ = std::fs::set_permissions(&task.to, std::fs::Permissions::from_mode(task.info.mode() & 0o7777));
            }
            if self.job.moves && self.job.only.is_empty() {
                let is_gone = std::fs::remove_dir(&task.from).is_ok(); // refuses when something is still inside
                // An empty folder that a server shows under both paths went away with its other name
                if is_gone && !task.made && links::is_there(&task.to).is_ok_and(|there| !there) {
                    let _ = files::make_folder(&task.to);
                }
            }
        }
    }

    // ── Servers that go away ──

    /// Does something that may be repeated when the server went away meanwhile.
    fn keep<T>(&mut self, path: &Path, mut work: impl FnMut() -> Result<T>) -> Result<T> {
        loop {
            match work() {
                Err(why) => self.again(why, &[path])?,
                done => return done,
            }
        }
    }

    /// Ok when it makes sense to try again: the server had gone away and is back.
    fn again(&mut self, why: Error, paths: &[&Path]) -> Result<()> {
        let servers: HashSet<PathBuf> = paths.iter().filter_map(|p| connection::server_with(p)).collect();
        if servers.is_empty() || self.job.connect.is_none() || matches!(why, Error::Cancelled) {
            return Err(why);
        }
        if servers.iter().all(|s| connection::contact(s) == Contact::Here) {
            // Somebody else may have connected it already. The same place does not fail twice for this reason
            let is_new = self.done > self.broke_at && matches!(&why, Error::Io(e) if is_broken(e));
            self.broke_at = self.done;
            return if is_new { Ok(()) } else { Err(why) };
        }
        self.broke_at = self.done;
        let since = Instant::now();
        let result = self.connect_again(&servers);
        self.waited += since.elapsed();
        result
    }

    fn connect_again(&self, servers: &HashSet<PathBuf>) -> Result<()> {
        let mut asks = false;
        loop {
            let mut why = String::new();
            for (n, seconds) in PAUSES.into_iter().enumerate() {
                let asks = asks && n == 0;
                self.job.say(t("The connection was interrupted. Connecting again…").into());
                if !asks {
                    self.rest(Some(Duration::from_secs(seconds)))?;
                }
                match servers.iter().try_for_each(|s| self.connect(s, asks)) {
                    Ok(()) => return Ok(()),
                    Err(refusal) => {
                        why = refusal.why;
                        if refusal.is_final {
                            break;
                        }
                    }
                }
            }
            self.job.say(why);
            let mut state = self.job.state.lock().unwrap();
            (state.paused, state.is_cut_off) = (true, true);
            drop(state);
            self.rest(None)?;
            asks = true;
        }
    }

    fn connect(&self, server: &Path, asks: bool) -> std::result::Result<(), Refusal> {
        match connection::contact(server) {
            Contact::Here => return Ok(()),
            Contact::Silent => connection::cut(server),
            Contact::Gone => {}
        }
        if let Some(connect) = &self.job.connect {
            connect(server, asks)?;
        }
        // Some servers count as attached all the time
        let silent = || Refusal { why: t("The server does not answer. Check the address, the port and the network.").into(), is_final: false };
        if connection::contact(server) == Contact::Here { Ok(()) } else { Err(silent()) }
    }

    /// Waits this long, and always while the job is paused.
    fn rest(&self, time: Option<Duration>) -> Result<()> {
        let end = Instant::now() + time.unwrap_or_default();
        let mut state = self.job.state.lock().unwrap();
        loop {
            self.job.cancel.check()?;
            let left = end.saturating_duration_since(Instant::now());
            if !state.paused && left.is_zero() {
                return Ok(());
            }
            let left = if state.paused { Duration::from_secs(1) } else { left };
            state = self.job.changed.wait_timeout(state, left).unwrap().0;
        }
    }

    // ── Progress ──

    fn seconds(&self) -> f64 {
        (self.started.elapsed().saturating_sub(self.waited)).as_secs_f64()
    }

    /// Waits while the job is paused.
    fn go_on(&mut self) -> Result<()> {
        self.job.beat.fetch_add(1, Relaxed);
        let mut state = self.job.state.lock().unwrap();
        if state.paused {
            let since = Instant::now();
            while state.paused && !self.job.cancel.is_set() {
                state = self.job.changed.wait(state).unwrap();
            }
            self.waited += since.elapsed();
        }
        self.job.cancel.check()
    }

    fn progress(&mut self, path: &Path, done: i64) -> Result<()> {
        self.go_on()?;
        self.done = done;
        loop {
            self.report(path, false);
            let limit = SPEED_LIMIT.load(Relaxed);
            let now = self.seconds();
            // Counted from the moment when the limit was set: what was copied before does not have to be waited for
            if self.pace.0 != limit {
                self.pace = (limit, done, now);
            }
            let ahead = if limit == 0 { 0.0 } else { (done - self.pace.1) as f64 / 1024.0 / limit as f64 - (now - self.pace.2) };
            if ahead < 0.01 {
                return Ok(());
            }
            std::thread::sleep(Duration::from_secs_f64(ahead.min(0.2)));
            self.go_on()?;
        }
    }

    fn report(&mut self, path: &Path, now: bool) {
        if !now && self.reported.is_some_and(|r| r.elapsed() < Duration::from_millis(90)) {
            return;
        }
        self.reported = Some(Instant::now());
        let took = self.seconds();
        let speed = self.done as f64 / took.max(0.1);
        let left = if speed > 1024.0 && self.total > self.done && took > 1.5 { format!(" • {}", duration_text((self.total - self.done) as f64 / speed)) } else { String::new() };
        // An archive does not always tell how much is in it
        let all = if self.done > self.total { String::new() } else { format!(" / {}", size_text(self.total)) };
        let detail = format!("{}/{} • {}{all}{left} • {}", self.files_done, self.files, size_text(self.done), display_name(path));
        let mut state = self.job.state.lock().unwrap();
        state.part = if self.done > self.total { 0.0 } else { (self.done - self.lost) as f64 / self.total.max(1) as f64 };
        state.speed = decimal(format!("{:.1} MB/s", speed / 1048576.0));
        state.detail = detail;
    }
}

/// Jobs on the same slow disk go one after another, which is faster for all of them.
struct Turn(Option<u64>);

static BUSY: LazyLock<(Mutex<HashSet<u64>>, Condvar)> = LazyLock::new(Default::default);

impl Turn {
    fn take(job: &Job) -> Turn {
        if is_built_in(&job.target) {
            return Turn(None);
        }
        let Some(disk) = disk_of(&job.target) else { return Turn(None) };
        let (busy, freed) = &*BUSY;
        let mut busy = busy.lock().unwrap();
        if busy.contains(&disk) {
            job.say(format!("{} {}", t("Waiting for"), readable(&job.target)));
        }
        while !busy.insert(disk) {
            if job.cancel.is_set() {
                return Turn(None);
            }
            busy = freed.wait_timeout(busy, Duration::from_millis(300)).unwrap().0;
        }
        Turn(Some(disk))
    }
}

impl Drop for Turn {
    fn drop(&mut self) {
        if let Some(disk) = self.0 {
            BUSY.0.lock().unwrap().remove(&disk);
            BUSY.1.notify_all();
        }
    }
}
