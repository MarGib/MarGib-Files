//! FTP and FTPS over one connection that stays open. Encryption is the one of OpenSSL, which the program uses already.

use super::ask::{Ask, Question};
use super::server::{Entry, Kind, Problem, Remote, Result, is_fit};
use crate::Cancel;
use crate::sites::Site;
use gtk::glib;
use openssl::hash::MessageDigest;
use openssl::ssl::{ConnectConfiguration, HandshakeError, SslConnector, SslMethod, SslSession, SslStream, SslVerifyMode};
use openssl::x509::{X509, X509VerifyResult};
use std::ffi::OsStr;
use std::io::{ErrorKind, Read, Write};
use std::net::{Shutdown, TcpStream, ToSocketAddrs};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// The wish to stop is looked at this often
const STEP: Duration = Duration::from_millis(100);
/// How long a server may say nothing
const PATIENCE: Duration = Duration::from_secs(45);
const TO_CONNECT: Duration = Duration::from_secs(10);

enum Line {
    Plain(TcpStream),
    Encrypted(Box<SslStream<TcpStream>>),
}

impl Line {
    fn socket(&self) -> &TcpStream {
        match self {
            Line::Plain(s) => s,
            Line::Encrypted(s) => s.get_ref(),
        }
    }

    /// One attempt after another until something moves.
    fn patiently(&mut self, cancel: &Cancel, mut work: impl FnMut(&mut Self) -> std::io::Result<usize>) -> Result<usize> {
        let start = Instant::now();
        loop {
            cancel.check()?;
            match work(self) {
                Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted) && start.elapsed() < PATIENCE => {}
                answer => return answer.map_err(|e| Problem::Lost(e.to_string())),
            }
        }
    }

    fn read(&mut self, into: &mut [u8], cancel: &Cancel) -> Result<usize> {
        self.patiently(cancel, |line| match line {
            Line::Plain(s) => s.read(into),
            Line::Encrypted(s) => s.read(into),
        })
    }

    fn write(&mut self, mut bytes: &[u8], cancel: &Cancel) -> Result<()> {
        while !bytes.is_empty() {
            let size = self.patiently(cancel, |line| match line {
                Line::Plain(s) => s.write(bytes),
                Line::Encrypted(s) => s.write(bytes),
            })?;
            if size == 0 {
                return Err(Problem::Lost(String::new()));
            }
            bytes = &bytes[size..];
        }
        Ok(())
    }

    /// The end of a file that was sent. What the server has sent beside it has to be read, or closing would throw away
    /// the last part of the file on its way.
    fn finish(mut self, cancel: &Cancel) -> Result<()> {
        if let Line::Encrypted(s) = &mut self {
            let _ = s.shutdown();
        }
        let _ = self.socket().shutdown(Shutdown::Write);
        let mut rest = [0; 4096];
        loop {
            match self.read(&mut rest, cancel) {
                Err(Problem::Cancelled) => return Err(Problem::Cancelled),
                Ok(1..) => {}
                _ => return Ok(()),
            }
        }
    }
}

fn dial(host: &str, port: u16, cancel: &Cancel) -> Result<TcpStream> {
    let lost = |e: std::io::Error| Problem::Lost(e.to_string());
    let mut why = Problem::Lost(String::new());
    for address in (host, port).to_socket_addrs().map_err(lost)? {
        cancel.check()?;
        match TcpStream::connect_timeout(&address, TO_CONNECT) {
            Ok(socket) => {
                socket.set_read_timeout(Some(STEP))?;
                socket.set_write_timeout(Some(STEP))?;
                socket.set_nodelay(true)?;
                return Ok(socket);
            }
            Err(e) => why = lost(e),
        }
    }
    Err(why)
}

struct Safe {
    connector: SslConnector,
    host: String,
    /// Sessions of this connection. Many servers want to see one of them again on every line for data, and with TLS 1.3
    /// each can be shown only once
    sessions: Arc<Mutex<Vec<SslSession>>>,
    /// The certificate that the user or an authority has accepted
    accepted: Option<X509>,
}

impl Safe {
    fn new(host: &str) -> Result<Safe> {
        let failed = |_| Problem::Lost("TLS".into());
        let mut builder = SslConnector::builder(SslMethod::tls_client()).map_err(failed)?;
        // What is wrong with a certificate is looked at after the greeting, so that the user can be asked
        builder.set_verify_callback(SslVerifyMode::PEER, |_, _| true);
        let sessions = Arc::new(Mutex::new(Vec::new()));
        let own = sessions.clone();
        builder.set_session_cache_mode(openssl::ssl::SslSessionCacheMode::CLIENT);
        builder.set_new_session_callback(move |_, session| own.lock().unwrap().push(session));
        Ok(Safe { connector: builder.build(), host: host.into(), sessions, accepted: None })
    }

    /// The oldest one, but the last one stays: before TLS 1.3 it can be shown again.
    fn session(&self) -> Option<SslSession> {
        let mut all = self.sessions.lock().unwrap();
        if all.len() > 1 { Some(all.remove(0)) } else { all.first().cloned() }
    }

    fn greet(&self, socket: TcpStream, is_data: bool, cancel: &Cancel) -> Result<Box<SslStream<TcpStream>>> {
        let lost = |e: &dyn std::fmt::Display| Problem::Lost(e.to_string());
        let mut setup: ConnectConfiguration = self.connector.configure().map_err(|e| lost(&e))?;
        if is_data && let Some(session) = self.session() {
            // The session comes from the same connector
            #[allow(unsafe_code)]
            unsafe {
                setup.set_session(&session).map_err(|e| lost(&e))?;
            }
        }
        let start = Instant::now();
        let mut answer = setup.connect(&self.host, socket);
        loop {
            match answer {
                Ok(stream) => return Ok(Box::new(stream)),
                Err(HandshakeError::WouldBlock(half)) if start.elapsed() < PATIENCE => {
                    cancel.check()?;
                    answer = half.handshake();
                }
                Err(e) => return Err(lost(&e)),
            }
        }
    }

    /// For commands. Asks about a certificate that nobody has signed.
    fn first(&mut self, socket: TcpStream, ask: &Ask, cancel: &Cancel) -> Result<Line> {
        let stream = self.greet(socket, false, cancel)?;
        let Some(certificate) = stream.ssl().peer_certificate() else { return Err(Problem::KeyChanged) };
        if stream.ssl().verify_result() != X509VerifyResult::OK {
            let print = certificate.digest(MessageDigest::sha256()).map_err(|_| Problem::KeyChanged)?;
            let print = print.iter().map(|b| format!("{b:02X}")).collect::<Vec<_>>().join(":");
            ask(Question::Certificate(print)).ok_or(Problem::NeedsUser)?;
        }
        self.accepted = Some(certificate);
        Ok(Line::Encrypted(stream))
    }

    fn next(&self, socket: TcpStream, cancel: &Cancel) -> Result<Line> {
        let stream = self.greet(socket, true, cancel)?;
        // A resumed session may leave the certificate out, and only the same server can resume it
        let is_same = stream.ssl().session_reused() || stream.ssl().peer_certificate() == self.accepted;
        if is_same { Ok(Line::Encrypted(stream)) } else { Err(Problem::KeyChanged) }
    }
}

struct Talk {
    line: Line,
    /// Received, but not read yet
    rest: Vec<u8>,
    safe: Option<Safe>,
    has_list: bool,
    can_set_time: bool,
    can_set_mode: bool,
    /// Without it only the older way to open a line for data
    has_long_port: bool,
    is_broken: bool,
}

struct Answer {
    code: u16,
    text: Vec<u8>,
}

impl Answer {
    fn words(&self) -> String {
        String::from_utf8_lossy(&self.text).trim().to_string()
    }
    fn is_good(&self) -> bool {
        (200..400).contains(&self.code)
    }
    fn problem(&self) -> Problem {
        match self.code {
            530 | 430 => Problem::Login,
            421 | 425 | 426 => Problem::Lost(self.words()),
            // It can be anything: the file is not there, or may not be touched
            _ => Problem::Server(self.words()),
        }
    }
    fn good(self) -> Result<Answer> {
        if self.is_good() { Ok(self) } else { Err(self.problem()) }
    }
}

impl Talk {
    fn answer(&mut self, cancel: &Cancel) -> Result<Answer> {
        let mut all = Vec::new();
        let mut code = None;
        loop {
            while let Some(end) = self.rest.iter().position(|b| *b == b'\n') {
                let line: Vec<u8> = self.rest.drain(..=end).collect();
                let line = line.trim_ascii_end();
                let number = line.get(..3).and_then(|n| std::str::from_utf8(n).ok()?.parse::<u16>().ok());
                let is_last = number.is_some() && line.get(3).is_none_or(|b| *b == b' ') && (code.is_none() || code == number);
                code = code.or(number);
                all.extend(if number.is_some() && (is_last || line.get(3) == Some(&b'-')) { line.get(4..).unwrap_or_default() } else { line });
                if is_last {
                    return Ok(Answer { code: code.unwrap_or_default(), text: all });
                }
                all.push(b'\n');
            }
            let mut part = [0; 4096];
            let size = self.line.read(&mut part, cancel)?;
            if size == 0 || self.rest.len() + all.len() > 1 << 20 {
                return Err(Problem::Lost(String::new()));
            }
            self.rest.extend(&part[..size]);
        }
    }

    fn say(&mut self, command: &str, argument: &[u8], cancel: &Cancel) -> Result<Answer> {
        // A new line in a name would be another command
        if argument.iter().any(|b| matches!(b, b'\r' | b'\n' | 0)) {
            return Err(Problem::Denied);
        }
        let space: &[u8] = if argument.is_empty() { b"" } else { b" " };
        self.line.write(&[command.as_bytes(), space, argument, b"\r\n"].concat(), cancel)?;
        self.answer(cancel)
    }

    fn data(&mut self, cancel: &Cancel) -> Result<TcpStream> {
        let peer = self.line.socket().peer_addr()?.ip();
        // Only the port is taken from the answer: behind a router the address is often a wrong one
        if self.has_long_port {
            let answer = self.say("EPSV", b"", cancel)?;
            let port = || answer.words().split('|').nth(3)?.parse().ok();
            if answer.code == 229
                && let Some(port) = port()
            {
                return dial(&peer.to_string(), port, cancel);
            }
            self.has_long_port = false;
        }
        let answer = self.say("PASV", b"", cancel)?.good()?;
        let words = answer.words();
        let numbers: Vec<u16> = words.rsplit('(').next().unwrap_or_default().split(|c: char| !c.is_ascii_digit()).filter_map(|n| n.parse().ok()).collect();
        match numbers[..] {
            [_, _, _, _, high, low, ..] if high < 256 && low < 256 => dial(&peer.to_string(), high * 256 + low, cancel),
            _ => Err(Problem::Server(words)),
        }
    }

    /// A command with a line for data beside it.
    fn transfer(&mut self, start: u64, command: &str, argument: &[u8], cancel: &Cancel, work: &mut dyn FnMut(&mut Line) -> Result<()>) -> Result<()> {
        let socket = self.data(cancel)?;
        if start > 0 {
            self.say("REST", start.to_string().as_bytes(), cancel)?.good()?;
        }
        let answer = self.say(command, argument, cancel)?;
        if !(100..200).contains(&answer.code) {
            return Err(if answer.is_good() { Problem::Lost(String::new()) } else { answer.problem() });
        }
        let mut line = match &self.safe {
            Some(safe) => safe.next(socket, cancel)?,
            None => Line::Plain(socket),
        };
        work(&mut line)?;
        line.finish(cancel)?;
        self.answer(cancel)?.good().map(drop)
    }

    fn receive(&mut self, command: &str, argument: &[u8], cancel: &Cancel, out: &mut dyn FnMut(&[u8]) -> Result<()>) -> Result<()> {
        let mut part = vec![0; 1 << 16];
        self.transfer(0, command, argument, cancel, &mut |line| {
            loop {
                match line.read(&mut part, cancel)? {
                    0 => return Ok(()),
                    size => out(&part[..size])?,
                }
            }
        })
    }
}

/// `type=file;size=9;modify=20261228140200;UNIX.mode=0644; name`
fn entry_of_facts(line: &[u8]) -> Option<Entry> {
    let at = line.windows(1).position(|b| b == b" ")?;
    let facts = std::str::from_utf8(&line[..at]).ok()?;
    let fact = |name: &str| facts.split(';').filter_map(|f| f.split_once('=')).find(|(key, _)| key.eq_ignore_ascii_case(name)).map(|(_, value)| value);
    let kind = match fact("type")?.to_ascii_lowercase().as_str() {
        "file" => Kind::File,
        "dir" => Kind::Folder,
        "cdir" | "pdir" => return None,
        other if other.contains("link") => Kind::Link,
        _ => Kind::Other,
    };
    Some(Entry {
        name: OsStr::from_bytes(&line[at + 1..]).into(),
        kind,
        size: fact("size").and_then(|s| s.parse().ok()).unwrap_or(0),
        time: fact("modify").and_then(moment).unwrap_or(0),
        is_rough: false,
        exact: None,
        mode: fact("UNIX.mode").and_then(|m| u32::from_str_radix(m, 8).ok()).map(|m| m & 0o7777),
    })
}

fn seconds(year: i32, month: i32, day: i32, hour: i32, minute: i32, second: f64) -> Option<i64> {
    glib::DateTime::from_utc(year, month, day, hour, minute, second).ok().map(|d| d.to_unix())
}

/// `20261228140200`, sometimes with parts of a second.
fn moment(text: &str) -> Option<i64> {
    let part = |from: usize, to: usize| text.get(from..to)?.parse::<i32>().ok();
    seconds(part(0, 4)?, part(4, 6)?, part(6, 8)?, part(8, 10)?, part(10, 12)?, part(12, 14)?.into())
}

/// `-rwxr-xr-x`
fn mode_of(letters: &str) -> u32 {
    let bit = |n: usize| letters.as_bytes().get(n + 1).is_some_and(|b| !matches!(b, b'-' | b'S' | b'T'));
    (0..9).filter(|n| bit(*n)).map(|n| 0o400 >> n).sum()
}

/// A line that was made for people: as `ls -l` writes it, or as Windows does.
pub fn entry_of_line(line: &[u8], now: i64) -> Option<Entry> {
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    // Each word with the place where it ends
    let mut words: Vec<(&str, usize)> = Vec::new();
    let mut at = 0;
    while words.len() < 10 && at < line.len() {
        let start = at + line[at..].iter().position(|b| *b != b' ')?;
        let end = line[start..].iter().position(|b| *b == b' ').map_or(line.len(), |n| start + n);
        // The name does not have to be a text
        words.push((std::str::from_utf8(&line[start..end]).unwrap_or("?"), end));
        at = end;
    }
    let entry = |name: &[u8], kind, size, time, mode| Entry { name: OsStr::from_bytes(name).into(), kind, size, time, is_rough: true, exact: None, mode };
    let name_after = |n: usize| line.get(words[n].1 + 1..).filter(|name| !name.is_empty());
    let first = words.first()?.0;
    if first.starts_with(|c: char| c.is_ascii_digit()) {
        // 12-28-26  02:02PM       <DIR>          images
        let mut date = first.split('-').map(|n| n.parse::<i32>().ok());
        let (month, day, year) = (date.next()??, date.next()??, date.next()??);
        let (clock, size) = (words.get(1)?.0, words.get(2)?.0);
        let hour: i32 = clock.get(..2)?.parse().ok()?;
        let hour = if clock.ends_with("PM") {
            hour % 12 + 12
        } else if clock.ends_with("AM") {
            hour % 12
        } else {
            hour
        };
        let time = seconds(if year < 100 { year + 2000 } else { year }, month, day, hour, clock.get(3..5)?.parse().ok()?, 0.0)?;
        let is_folder = size.eq_ignore_ascii_case("<dir>");
        let name = line[words[2].1..].trim_ascii_start();
        return Some(entry(name, if is_folder { Kind::Folder } else { Kind::File }, size.parse().unwrap_or(0), time, None));
    }
    let kind = match first.as_bytes().first()? {
        b'-' => Kind::File,
        b'd' => Kind::Folder,
        b'l' => Kind::Link,
        b'b' | b'c' | b'p' | b's' => Kind::Other,
        _ => return None,
    };
    let month_at = (2..words.len().saturating_sub(2)).find(|n| MONTHS.contains(&words[*n].0) && words[n - 1].0.parse::<u64>().is_ok())?;
    let month = MONTHS.iter().position(|m| *m == words[month_at].0)? as i32 + 1;
    let day = words[month_at + 1].0.parse().ok()?;
    let clock = words[month_at + 2].0;
    // Only a shell that was asked for seconds writes them
    let exact = clock.strip_prefix('@').and_then(|c| c.parse().ok());
    let time = match clock.split_once(':') {
        _ if exact.is_some() => exact?,
        // Without a year it is the last such day. The clock of the server may be a day ahead
        Some((hour, minute)) => {
            let this = glib::DateTime::from_unix_utc(now).ok()?.year();
            [this + 1, this, this - 1].into_iter().filter_map(|y| seconds(y, month, day, hour.parse().ok()?, minute.parse().ok()?, 0.0)).find(|t| *t <= now + 86_400)?
        }
        None => seconds(clock.parse().ok()?, month, day, 0, 0, 0.0)?,
    };
    let name = name_after(month_at + 2)?;
    let name = if kind == Kind::Link { name.windows(4).position(|w| w == b" -> ").map_or(name, |n| &name[..n]) } else { name };
    let mode = mode_of(first);
    Some(Entry { is_rough: exact.is_none(), ..entry(name, kind, words[month_at - 1].0.parse().ok()?, time, Some(mode)) })
}

pub struct Ftp {
    talk: Mutex<Talk>,
}

impl Ftp {
    pub fn connect(site: &Site, password: Option<String>, ask: Ask, cancel: &Cancel) -> Result<Ftp> {
        let host = site.host.trim_start_matches('[').trim_end_matches(']');
        let socket = dial(host, site.port, cancel)?;
        let mut safe = if site.protocol == "FTPS" { Some(Safe::new(host)?) } else { None };
        let is_safe_at_once = site.port == 990;
        let line = match &mut safe {
            Some(safe) if is_safe_at_once => safe.first(socket, &ask, cancel)?,
            _ => Line::Plain(socket),
        };
        let mut talk = Talk { line, rest: Vec::new(), safe: None, has_list: false, can_set_time: false, can_set_mode: true, has_long_port: true, is_broken: false };
        talk.answer(cancel)?.good()?;
        if let Some(mut safe) = safe {
            if !is_safe_at_once {
                // Never goes on without encryption
                talk.say("AUTH", b"TLS", cancel)?.good()?;
                // What came before the encryption is worth nothing
                talk.rest.clear();
                let Line::Plain(socket) = &talk.line else { return Err(Problem::KeyChanged) };
                talk.line = safe.first(socket.try_clone()?, &ask, cancel)?;
            }
            talk.safe = Some(safe);
        }
        let user = if site.is_anonymous() { "anonymous" } else { &site.user };
        let answer = talk.say("USER", user.as_bytes(), cancel)?;
        if answer.code == 331 {
            let password = match password.filter(|p| !p.is_empty()) {
                Some(password) => password,
                None if site.is_anonymous() => "anonymous@".into(),
                None => ask(Question::Password).ok_or(Problem::NeedsUser)?,
            };
            let answer = talk.say("PASS", password.as_bytes(), cancel)?;
            if (500..600).contains(&answer.code) {
                return Err(Problem::Login);
            }
            answer.good()?;
        } else {
            answer.good()?;
        }
        if talk.safe.is_some() {
            talk.say("PBSZ", b"0", cancel)?.good()?;
            talk.say("PROT", b"P", cancel)?.good()?;
        }
        let features = talk.say("FEAT", b"", cancel)?;
        let features = if features.is_good() { features.words().to_uppercase() } else { String::new() };
        let has = |name: &str| features.lines().any(|l| l.split_whitespace().next() == Some(name));
        talk.has_list = has("MLSD") || has("MLST");
        talk.can_set_time = has("MFMT");
        if has("UTF8") {
            talk.say("OPTS", b"UTF8 ON", cancel)?;
        }
        talk.say("TYPE", b"I", cancel)?.good()?;
        Ok(Ftp { talk: Mutex::new(talk) })
    }

    /// After a broken answer nobody knows what the next one belongs to.
    fn with<T>(&self, work: impl FnOnce(&mut Talk) -> Result<T>) -> Result<T> {
        let mut talk = self.talk.lock().unwrap_or_else(|e| e.into_inner());
        if talk.is_broken {
            return Err(Problem::Lost(String::new()));
        }
        // Stays so when the work ends in the middle
        talk.is_broken = true;
        let answer = work(&mut talk);
        talk.is_broken = !matches!(answer, Ok(_) | Err(Problem::Server(_) | Problem::NotThere | Problem::Denied | Problem::NoSwap));
        answer
    }

    fn simple(&self, command: &str, path: &Path, cancel: &Cancel) -> Result<()> {
        self.with(|talk| talk.say(command, path.as_os_str().as_bytes(), cancel)?.good().map(drop))
    }
}

fn read_list(talk: &mut Talk, folder: &Path, cancel: &Cancel) -> Result<Vec<Entry>> {
    let mut text = Vec::new();
    let mut keep = |part: &[u8]| {
        text.extend(part);
        if text.len() > 256 << 20 { Err(Problem::Lost(String::new())) } else { Ok(()) }
    };
    let path = folder.as_os_str().as_bytes();
    if talk.has_list {
        talk.receive("MLSD", path, cancel, &mut keep)?;
    } else {
        // Options and names with spaces do not go together
        talk.say("CWD", path, cancel)?.good()?;
        talk.receive("LIST", b"-a", cancel, &mut keep)?;
    }
    let now = crate::names::now();
    let has_facts = talk.has_list;
    let lines = text.split(|b| *b == b'\n').map(|l| l.strip_suffix(b"\r").unwrap_or(l));
    Ok(lines.filter_map(|l| if has_facts { entry_of_facts(l) } else { entry_of_line(l, now) }).filter(|e| is_fit(&e.name)).collect())
}

impl Remote for Ftp {
    fn list(&self, folder: &Path, cancel: &Cancel) -> Result<Vec<Entry>> {
        self.with(|talk| read_list(talk, folder, cancel))
    }

    fn look(&self, path: &Path, cancel: &Cancel) -> Result<Option<Entry>> {
        self.with(|talk| {
            let (Some(folder), Some(name)) = (path.parent(), path.file_name()) else {
                let root = Entry { name: "/".into(), kind: Kind::Folder, size: 0, time: 0, is_rough: true, exact: None, mode: None };
                return Ok(Some(root));
            };
            // One answer tells about one file, but not whether it is missing or something else went wrong
            if talk.has_list {
                let answer = talk.say("MLST", path.as_os_str().as_bytes(), cancel)?;
                let line = answer.text.split(|b| *b == b'\n').find(|l| l.contains(&b';') && l.contains(&b'='));
                if let Some(mut entry) = line.filter(|_| answer.code == 250).and_then(|l| entry_of_facts(l.trim_ascii_start())) {
                    entry.name = name.into();
                    return Ok(Some(entry));
                }
            }
            let mut found = match read_list(talk, folder, cancel) {
                // A folder that is not there holds nothing, one that is closed does
                Err(Problem::Server(words)) => {
                    let Some(above) = folder.parent() else { return Err(Problem::Server(words)) };
                    let is_there = read_list(talk, above, cancel).map(|all| all.iter().any(|e| Some(e.name.as_os_str()) == folder.file_name()));
                    return if is_there? { Err(Problem::Server(words)) } else { Ok(None) };
                }
                answer => answer?.into_iter().find(|e| e.name == name),
            };
            if let Some(entry) = found.as_mut().filter(|e| e.is_rough && e.kind == Kind::File) {
                let answer = talk.say("MDTM", path.as_os_str().as_bytes(), cancel)?;
                entry.exact = Some(answer).filter(|a| a.code == 213).and_then(|a| moment(&a.words()));
            }
            Ok(found)
        })
    }

    fn fetch(&self, path: &Path, out: &mut dyn Write, cancel: &Cancel) -> Result<()> {
        self.with(|talk| {
            talk.receive("RETR", path.as_os_str().as_bytes(), cancel, &mut |part| {
                out.write_all(part)?;
                cancel.advance(part.len());
                Ok(())
            })
        })
    }

    fn store(&self, from: &mut dyn Read, path: &Path, start: u64, cancel: &Cancel) -> Result<()> {
        self.with(|talk| {
            let mut part = vec![0; 1 << 16];
            talk.transfer(start, "STOR", path.as_os_str().as_bytes(), cancel, &mut |line| {
                loop {
                    let size = from.read(&mut part)?;
                    if size == 0 {
                        return Ok(());
                    }
                    line.write(&part[..size], cancel)?;
                    cancel.advance(size);
                }
            })
        })
    }

    fn dress(&self, path: &Path, mode: Option<u32>, time: Option<i64>, cancel: &Cancel) -> Result<()> {
        self.with(|talk| {
            let name = path.as_os_str().as_bytes();
            if let Some(mode) = mode.filter(|_| talk.can_set_mode) {
                let answer = talk.say("SITE CHMOD", &[format!("{:o} ", mode & 0o7777).as_bytes(), name].concat(), cancel)?;
                talk.can_set_mode = !matches!(answer.code, 500..=504);
            }
            if let Some(time) = time.filter(|_| talk.can_set_time).and_then(|t| glib::DateTime::from_unix_utc(t).ok()?.format("%Y%m%d%H%M%S").ok()) {
                talk.say("MFMT", &[time.as_bytes(), b" ", name].concat(), cancel)?;
            }
            Ok(())
        })
    }

    fn set_mode(&self, path: &Path, mode: u32, cancel: &Cancel) -> Result<()> {
        self.with(|talk| talk.say("SITE CHMOD", &[format!("{mode:o} ").as_bytes(), path.as_os_str().as_bytes()].concat(), cancel)?.good().map(drop))
    }

    fn swap(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        let is_done = |talk: &mut Talk, from: &Path, to: &Path| {
            Ok::<_, Problem>(talk.say("RNFR", from.as_os_str().as_bytes(), cancel)?.is_good() && talk.say("RNTO", to.as_os_str().as_bytes(), cancel)?.is_good())
        };
        self.with(|talk| {
            if is_done(talk, from, to)? {
                return Ok(());
            }
            // This server never replaces, so the old file steps aside for a moment
            let aside = aside(from);
            if !is_done(talk, to, &aside)? {
                return Err(Problem::NoSwap);
            }
            if is_done(talk, from, to)? {
                talk.say("DELE", aside.as_os_str().as_bytes(), cancel)?;
                return Ok(());
            }
            is_done(talk, &aside, to)?;
            Err(Problem::NoSwap)
        })
    }

    fn rename(&self, from: &Path, to: &Path, cancel: &Cancel) -> Result<()> {
        // Some servers replace without a word
        if self.look(to, cancel)?.is_some() {
            return Err(Problem::Changed);
        }
        self.with(|talk| {
            talk.say("RNFR", from.as_os_str().as_bytes(), cancel)?.good()?;
            talk.say("RNTO", to.as_os_str().as_bytes(), cancel)?.good().map(drop)
        })
    }

    fn remove(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.simple("DELE", path, cancel)
    }

    fn make_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.simple("MKD", path, cancel)
    }

    fn remove_folder(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        self.simple("RMD", path, cancel)
    }

    fn lanes(&self) -> usize {
        1
    }

    fn is_open(&self) -> bool {
        // Who holds it is working
        self.talk.try_lock().map_or(true, |t| !t.is_broken)
    }
}

/// Where the old file waits while a new one takes its place.
pub fn aside(new: &Path) -> PathBuf {
    let mut name = new.as_os_str().to_os_string().into_vec();
    name.truncate(name.strip_suffix(b".part").map_or(name.len(), <[u8]>::len));
    name.extend(b".old");
    std::ffi::OsString::from_vec(name).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_for_people() {
        let now = moment("20261230120000").unwrap();
        let of = |line: &str| entry_of_line(line.as_bytes(), now).map(|e| (e.name.into_string().unwrap(), e.kind, e.size, e.time, e.mode));
        let time = |text| moment(text).unwrap();
        assert_eq!(
            of("-rw-r--r--    1 1000     1000         9700 Dec 28 14:02 mój plik  a.html"),
            Some(("mój plik  a.html".into(), Kind::File, 9700, time("20261228140200"), Some(0o644)))
        );
        assert_eq!(of("drwxr-x--x 2 www Jan 12 Mar 03  2024  x"), Some((" x".into(), Kind::Folder, 12, time("20240303000000"), Some(0o751))));
        // In January the last December is meant, and a clock ahead by some hours is no next year
        assert_eq!(of("-rw------- 1 a 5 Dec 31 01:00 b").unwrap().3, time("20261231010000"));
        assert_eq!(of("-rw------- 1 a 5 Jan 02 01:00 b").unwrap().3, time("20260102010000"));
        assert_eq!(of("lrwxrwxrwx 1 a b 3 Dec 28 14:02 far -> ../x").map(|e| (e.0, e.1)), Some(("far".into(), Kind::Link)));
        assert_eq!(of("12-28-26  02:02PM       <DIR>          my images"), Some(("my images".into(), Kind::Folder, 0, time("20261228140200"), None)));
        assert_eq!(of("12-28-2026  12:02AM  117 a.txt").map(|e| (e.2, e.3)), Some((117, time("20261228000200"))));
        assert!(of("total 12").is_none() && of("").is_none() && of("-rw-r--r--").is_none());
    }

    #[test]
    fn lists_with_facts() {
        let entry = entry_of_facts(b"Type=file;Size=9;Modify=20261228140200.123;UNIX.mode=0644; a b; c").unwrap();
        assert_eq!((entry.name.to_str(), entry.kind, entry.size, entry.mode), (Some("a b; c"), Kind::File, 9, Some(0o644)));
        assert_eq!(entry.time, moment("20261228140200").unwrap());
        assert!(entry_of_facts(b"type=cdir;; .").is_none());
        assert_eq!(aside(Path::new("/w/.mg-1.part")), Path::new("/w/.mg-1.old"));
    }
}
