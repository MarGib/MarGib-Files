//! For servers with SSH but without SFTP: the commands that every such server has. The user signs in once, and every
//! command goes through that one connection.

use super::ask::{Ask, random_name};
use super::ftp::entry_of_line;
use super::server::{Entry, Kind, Problem, Remote, Result, is_fit};
use super::sftp::{SSH, STEP, Ssh, helper, host, lost};
use crate::Cancel;
use crate::names::now;
use crate::sites::Site;
use gtk::glib;
use std::ffi::{OsStr, OsString};
use std::io::{Read, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::Mutex;
use std::sync::mpsc::{Receiver, RecvTimeoutError, TrySendError, sync_channel};
use std::time::Duration;

const PIECE: usize = 64 << 10;
/// Bytes of one command. Servers take at least twice as much
const LONGEST: usize = 60 << 10;

pub struct Shell {
    ssh: Mutex<Ssh>,
    /// The connection ends when nobody holds this
    _hold: ChildStdin,
    /// Where the commands find the connection
    path: PathBuf,
    host: String,
    /// The `ls` of the server can tell seconds
    has_seconds: bool,
}

/// A command. Names go into it only as quoted words.
struct Script(Vec<u8>);

impl Script {
    fn new(words: &str) -> Self {
        Script(words.into())
    }
    fn and(mut self, words: &str) -> Self {
        self.0.extend(words.bytes());
        self
    }
    /// One word for the shell, whatever is in it.
    fn word(mut self, text: &[u8]) -> Self {
        self.0.push(b'\'');
        for byte in text {
            if *byte == b'\'' { self.0.extend(br"'\''") } else { self.0.push(*byte) }
        }
        self.0.push(b'\'');
        self
    }
    fn path(self, path: &Path) -> Self {
        self.word(path.as_os_str().as_bytes())
    }
    /// Any shell of the user hands it to the one that we know.
    fn whole(self) -> OsString {
        OsString::from_vec(Script::new("exec /bin/sh -c ").word(&self.0).0)
    }
}

fn pieces(mut from: impl Read + Send + 'static) -> Receiver<Vec<u8>> {
    let (to, pieces) = sync_channel(4);
    std::thread::spawn(move || {
        let mut piece = vec![0; PIECE];
        while let Ok(size @ 1..) = from.read(&mut piece) {
            if to.send(piece[..size].to_vec()).is_err() {
                return;
            }
        }
    });
    pieces
}

/// Waits for the next piece, but not after the wish to stop. None is the end.
fn next(pieces: &Receiver<Vec<u8>>, cancel: &Cancel) -> Result<Option<Vec<u8>>> {
    loop {
        match pieces.recv_timeout(STEP) {
            Ok(piece) => return Ok(Some(piece)),
            Err(RecvTimeoutError::Timeout) => cancel.check()?,
            Err(RecvTimeoutError::Disconnected) => return Ok(None),
        }
    }
}

/// Everything before the sign is what the server greets with.
fn after<'a>(sign: &str, bytes: &'a [u8]) -> Option<&'a [u8]> {
    let at = bytes.windows(sign.len()).position(|w| w == sign.as_bytes())?;
    bytes.get(at + sign.len()..)
}

/// Ends the command here also when nobody waits for its end.
struct Running(Child);

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// In the words of the server, which speaks English to us.
fn problem(words: &str) -> Problem {
    let has = |sign: &str| words.contains(sign);
    if has("No such file") {
        Problem::NotThere
    } else if has("Permission denied") || has("not permitted") {
        Problem::Denied
    } else {
        Problem::Server(words.trim().lines().last().unwrap_or_default().to_string())
    }
}

impl Shell {
    pub fn connect(site: &Site, password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Shell> {
        Self::connect_with(site, &helper(), &[], password, ask, cancel)
    }

    pub fn connect_with(site: &Site, helper: &Path, more: &[String], password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Shell> {
        // Short, because the path of a socket has a limit
        let path = glib::user_runtime_dir().join(format!("mg-{}", random_name()));
        let sign = format!("mg{}=", random_name());
        let place = [OsStr::new("-oControlPath="), path.as_os_str()].join(OsStr::new(""));
        // The last command waits for as long as the connection is wanted
        let first = Script::new(&format!("LC_ALL=C ls -land --time-style='+Jan 1 @%s' / >/dev/null 2>&1; echo {sign}$?.; exec cat >/dev/null")).whole();
        let tail = [OsStr::new("-T"), OsStr::new("-oControlMaster=yes"), &place, OsStr::new("-oControlPersist=no"), OsStr::new("--"), OsStr::new(host(site)), &first];
        let (mut ssh, hold, from) = Ssh::start(site, helper, more, &tail, password, ask)?;
        let answers = pieces(from);
        let mut greeting = Vec::new();
        let has_seconds = loop {
            if let Some([code, .., b'.']) = after(&sign, &greeting).and_then(|a| a.split_inclusive(|b| *b == b'.').next()) {
                break *code == b'0';
            }
            match next(&answers, cancel) {
                Ok(Some(piece)) if greeting.len() < LONGEST => greeting.extend(piece),
                _ => return Err(ssh.why(cancel)),
            }
        };
        ssh.is_in();
        Ok(Shell { ssh: Mutex::new(ssh), _hold: hold, path, host: host(site).to_string(), has_seconds })
    }

    /// Runs a command on the server. `out` gets what it writes.
    fn run(&self, script: Script, feed: Option<&mut dyn Read>, out: &mut dyn FnMut(&[u8]) -> Result<()>, cancel: &Cancel) -> Result<()> {
        cancel.check()?;
        let sign = format!("mg{}=", random_name());
        let whole = Script([format!("LC_ALL=C TZ=UTC0; export LC_ALL TZ; echo {sign}; ").as_bytes(), &script.0].concat()).whole();
        let mut child = Command::new(SSH)
            // Without the connection it must not make one of its own
            .args(["-T", "-oControlMaster=no", "-oProxyCommand=false", "-oBatchMode=yes", "-oRemoteCommand=none", "-S"])
            .arg(&self.path)
            .args(["--", &self.host])
            .arg(whole)
            .current_dir("/")
            .stdin(if feed.is_some() { Stdio::piped() } else { Stdio::null() })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let (Some(from), Some(err)) = (child.stdout.take(), child.stderr.take()) else { return Err(lost()) };
        let (mut to, mut child) = (child.stdin.take(), Running(child));
        let (answers, words) = (
            pieces(from),
            std::thread::spawn(move || {
                let mut words = Vec::new();
                pieces(err).iter().for_each(|piece| {
                    if words.len() < PIECE {
                        words.extend(piece)
                    }
                });
                String::from_utf8_lossy(&words).into_owned()
            }),
        );
        if let (Some(mut to), Some(feed)) = (to.take(), feed) {
            let (line, letters) = sync_channel::<Vec<u8>>(4);
            std::thread::spawn(move || letters.iter().all(|letter| to.write_all(&letter).is_ok()));
            let mut piece = vec![0; PIECE];
            'feed: loop {
                let size = feed.read(&mut piece)?;
                let mut letter = piece[..size].to_vec();
                while size > 0 {
                    match line.try_send(letter) {
                        Ok(()) => {
                            cancel.advance(size);
                            continue 'feed;
                        }
                        Err(TrySendError::Full(back)) => letter = back,
                        // The command has ended, and it says why
                        Err(TrySendError::Disconnected(_)) => break,
                    }
                    cancel.check()?;
                    std::thread::sleep(Duration::from_millis(2));
                }
                break;
            }
        }
        // What comes before the sign is not from the command
        let mut before = Some(Vec::new());
        while let Some(piece) = next(&answers, cancel)? {
            match &mut before {
                None => out(&piece)?,
                Some(bytes) => {
                    bytes.extend(piece);
                    if let Some(rest) = after(&format!("{sign}\n"), bytes) {
                        if !rest.is_empty() {
                            out(rest)?;
                        }
                        before = None;
                    }
                }
            }
        }
        let code = loop {
            match child.0.try_wait()? {
                Some(code) => break code.code(),
                None => cancel.check()?,
            }
            std::thread::sleep(Duration::from_millis(2));
        };
        match code {
            Some(0) if before.is_none() => Ok(()),
            // Of ssh itself
            Some(255) | None => Err(lost()),
            _ => Err(problem(&words.join().unwrap_or_default())),
        }
    }

    fn tell(&self, script: Script, cancel: &Cancel) -> Result<()> {
        self.run(script, None, &mut |_| Ok(()), cancel)
    }

    fn answer(&self, script: Script, cancel: &Cancel) -> Result<Vec<u8>> {
        let mut all = Vec::new();
        let mut add = |piece: &[u8]| {
            all.extend(piece);
            Ok(())
        };
        self.run(script, None, &mut add, cancel)?;
        Ok(all)
    }

    fn style(&self) -> &str {
        if self.has_seconds { "--time-style='+Jan 1 @%s'" } else { "" }
    }
}

fn entries(lines: &[u8]) -> Vec<Entry> {
    let now = now();
    lines.split(|b| *b == b'\n').filter_map(|line| entry_of_line(line, now)).filter(|e| is_fit(&e.name)).collect()
}

/// Fails when there is something already, also a link that leads nowhere.
fn free(path: &Path) -> Script {
    Script::new("p=").path(path).and("; [ ! -e \"$p\" ] && [ ! -L \"$p\" ] && ")
}

impl Remote for Shell {
    fn list(&self, folder: &Path, cancel: &Cancel) -> Result<Vec<Entry>> {
        let script = Script::new(&format!("ls -lan {} -- ", self.style())).path(&folder.join("."));
        Ok(entries(&self.answer(script, cancel)?))
    }

    /// A whole level of folders in one command: one after another, a server far away would need minutes.
    fn walk(&self, top: &Path, cancel: &Cancel, enter: &mut dyn FnMut(&Path, &Entry) -> bool) -> Result<Vec<PathBuf>> {
        let mut closed = Vec::new();
        let mut folders = Vec::new();
        let mut take = |folder: &Path, entries: Vec<Entry>, folders: &mut Vec<PathBuf>| {
            for entry in entries {
                let path = folder.join(&entry.name);
                if enter(&path, &entry) && entry.kind == Kind::Folder {
                    folders.push(path);
                }
            }
        };
        take(Path::new(""), self.list(top, cancel)?, &mut folders);
        while !folders.is_empty() {
            let sign = format!("mg{}=", random_name());
            let mut script = Script::new(&format!("l() {{ ls -lan {} -- \"$1/.\" 2>/dev/null; echo {sign}$?; }}; ", self.style()));
            let mut asked = Vec::new();
            while script.0.len() < LONGEST
                && let Some(folder) = folders.pop()
            {
                script = script.and("l ").path(&top.join(&folder)).and("; ");
                asked.push(folder);
            }
            let answer = self.answer(script.and("true"), cancel)?;
            let mut rest = &answer[..];
            for folder in asked {
                let Some(at) = rest.windows(sign.len()).position(|w| w == sign.as_bytes()) else { return Err(lost()) };
                let (lines, end) = (&rest[..at], &rest[at + sign.len()..]);
                // A list with something missing would say that files are not there
                if end.starts_with(b"0\n") {
                    take(&folder, entries(lines), &mut folders)
                } else {
                    closed.push(folder)
                }
                rest = end;
            }
        }
        Ok(closed)
    }

    fn look(&self, path: &Path, cancel: &Cancel) -> Result<Option<Entry>> {
        match self.answer(Script::new(&format!("ls -land {} -- ", self.style())).path(path), cancel) {
            Err(Problem::NotThere) => Ok(None),
            answer => match entry_of_line(answer?.trim_ascii_end(), now()) {
                Some(entry) => Ok(Some(Entry { name: path.file_name().unwrap_or_default().into(), ..entry })),
                None => Err(Problem::Server("ls?".into())),
            },
        }
    }

    fn fetch(&self, path: &Path, out: &mut dyn Write, cancel: &Cancel) -> Result<()> {
        let mut write = |piece: &[u8]| {
            cancel.advance(piece.len());
            Ok(out.write_all(piece)?)
        };
        self.run(Script::new("exec cat -- ").path(path), None, &mut write, cancel)
    }

    fn store(&self, from: &mut dyn Read, path: &Path, start: u64, cancel: &Cancel) -> Result<()> {
        self.run(Script::new(if start == 0 { "umask 077; exec cat > " } else { "exec cat >> " }).path(path), Some(from), &mut |_| Ok(()), cancel)
    }

    fn dress(&self, path: &Path, mode: Option<u32>, time: Option<i64>, cancel: &Cancel) -> Result<()> {
        let mut script = Script::new("p=").path(path).and("; ");
        if let Some(mode) = mode {
            script = script.and(&format!("chmod {mode:o} -- \"$p\"; "));
        }
        if let Some(time) = time.and_then(|t| glib::DateTime::from_unix_utc(t).ok()).and_then(|t| t.format("%Y%m%d%H%M.%S").ok()) {
            script = script.and(&format!("touch -c -t {time} -- \"$p\"; "));
        }
        self.tell(script.and("true"), cancel)
    }

    fn set_mode(&self, path: &Path, mode: u32, cancel: &Cancel) -> Result<()> {
        self.tell(Script::new(&format!("chmod {mode:o} -- ")).path(path), cancel)
    }

    fn swap(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        // Into a folder it would move without a word
        self.tell(Script::new("p=").path(to).and("; [ ! -d \"$p\" ] && mv -f -- ").path(from).and(" \"$p\""), cancel)
    }

    fn rename(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        // A second name is never given over a file that came in the meantime. Where there are none, only the look is left
        let script = free(to).and("{ { ln -- ").path(from).and(" \"$p\" 2>/dev/null && rm -f -- ").path(from).and("; } || { [ ! -e \"$p\" ] && mv -- ").path(from);
        self.tell(script.and(" \"$p\"; }; }"), cancel)
    }

    fn remove(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Script::new("rm -- ").path(path), cancel)
    }

    fn make_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Script::new("mkdir -m 755 -- ").path(path), cancel)
    }

    fn remove_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.tell(Script::new("rmdir -- ").path(path), cancel)
    }

    /// Servers usually allow ten commands at a time, and the first one waits all the while.
    fn lanes(&self) -> usize {
        4
    }

    fn is_open(&self) -> bool {
        !self.ssh.lock().unwrap().has_ended()
    }
}
