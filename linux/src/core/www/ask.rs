//! Questions of ssh. It asks them through a small program, and that is this program once more: it hands the question to
//! the one that has started ssh and prints the answer.

use crate::sites::fingerprint;
use openssl::rand;
use std::io::{Read, Write};
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

/// Where the helper finds the program that waits for the question
pub const DOOR: &str = "MARGIB_FILES_DOOR";

#[derive(Clone, Debug, PartialEq)]
pub enum Question {
    /// A server that is not known yet, by the fingerprint of its key
    Key(String),
    /// The certificate of an FTPS server that no authority has signed
    Certificate(String),
    Password,
    /// The password of a key, and the name of the key when it is known
    Passphrase(Option<String>),
    /// A code, or anything else in the words of the server
    Other(String),
}

/// Knows a question by the words of ssh.
pub fn question(text: &str) -> Question {
    let end = text.trim_end().to_lowercase();
    if text.contains("(yes/no") {
        return Question::Key(fingerprint(text).unwrap_or_default().to_string());
    }
    if let Some(rest) = text.strip_prefix("Enter passphrase for key '") {
        return Question::Passphrase(rest.split_once("':").map(|(name, _)| name.to_string()));
    }
    if end.ends_with("password:") && !end.ends_with("new password:") { Question::Password } else { Question::Other(text.trim().to_string()) }
}

/// The computer that wants a password, when the question names it: `jan@example.org's password: `
pub fn asking(text: &str) -> Option<&str> {
    let who = text.strip_prefix('(').and_then(|r| r.split_once(") ")).or_else(|| text.split_once("'s "))?.0;
    who.rsplit_once('@').map(|(_, host)| host)
}

/// Called in a thread of its own; None refuses. The answer to a key or a certificate is any text.
pub type Ask = Arc<dyn Fn(Question) -> Option<String> + Send + Sync>;

/// Random letters for names that nobody can guess.
pub fn random_name() -> String {
    let mut bytes = [0; 8];
    if rand::rand_bytes(&mut bytes).is_err() {
        bytes = (std::process::id() as u64 ^ crate::names::now() as u64).to_le_bytes();
    }
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Open only while a connection is being made, and only for this user.
pub struct Door {
    folder: PathBuf,
    is_closed: Arc<AtomicBool>,
}

impl Door {
    pub fn open(answer: impl Fn(&str) -> Option<String> + Send + 'static) -> std::io::Result<Door> {
        let folder = gtk::glib::user_runtime_dir().join(format!("margib-files-{}", random_name()));
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&folder)?;
        let door = Door { folder, is_closed: Arc::default() };
        let listener = UnixListener::bind(door.path())?;
        let is_closed = door.is_closed.clone();
        std::thread::spawn(move || {
            for guest in listener.incoming() {
                if is_closed.load(Ordering::Relaxed) {
                    break;
                }
                let Ok(mut guest) = guest else { continue };
                let mut text = String::new();
                if guest.read_to_string(&mut text).is_ok()
                    && let Some(answer) = answer(&text)
                {
                    let _ = guest.write_all(format!("={answer}").as_bytes());
                }
            }
        });
        Ok(door)
    }

    pub fn path(&self) -> PathBuf {
        self.folder.join("door")
    }
}

impl Drop for Door {
    fn drop(&mut self) {
        self.is_closed.store(true, Ordering::Relaxed);
        // Wakes the thread that waits for guests
        let _ = UnixStream::connect(self.path());
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

/// The whole work of the program when ssh has started it. None when it was started in the usual way.
pub fn help() -> Option<bool> {
    let door = std::env::var_os(DOOR)?;
    let ask = || -> Option<()> {
        let mut host = UnixStream::connect(door).ok()?;
        host.write_all(std::env::args().nth(1)?.as_bytes()).ok()?;
        host.shutdown(std::net::Shutdown::Write).ok()?;
        let mut answer = String::new();
        host.read_to_string(&mut answer).ok()?;
        writeln!(std::io::stdout(), "{}", answer.strip_prefix('=')?).ok()
    };
    Some(ask().is_some())
}
