//! Websites against servers of this computer. The one for SFTP is started here; for FTP give the address of one:
//! `MARGIB_FTP=ftp://user:password@localhost:2121/folder cargo test --test www -- --ignored`

use margib_core::Cancel;
use margib_core::sites::Site;
use margib_core::www::ask::{Ask, Question, question};
use margib_core::www::compare::{Row, State, Survey};
use margib_core::www::kept::How;
use margib_core::www::send::Sender;
use margib_core::www::server::{Entry, Kind, Problem, Remote};
use margib_core::www::sftp::{Sftp, ending};
use margib_core::www::site::{Books, Website};
use margib_core::www::{ask, compare, server};
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tinyjson::JsonValue;

struct Sshd {
    child: Child,
    folder: PathBuf,
    port: u16,
}

impl Sshd {
    /// None where the server is not installed.
    fn start(name: &str) -> Option<Sshd> {
        let program = Path::new("/usr/sbin/sshd");
        program.exists().then_some(())?;
        let folder = std::env::temp_dir().join(format!("margib-www-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir_all(folder.join("site")).unwrap();
        for key in ["host", "own"] {
            let made = Command::new("/usr/bin/ssh-keygen").args(["-q", "-t", "ed25519", "-N", "", "-f"]).arg(folder.join(key)).status().unwrap();
            assert!(made.success());
        }
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let of = |file: &str| folder.join(file).display().to_string();
        fs::write(
            folder.join("sshd"),
            format!(
                "ListenAddress 127.0.0.1\nPort {port}\nHostKey {}\nAuthorizedKeysFile {}\nStrictModes no\nUsePAM no\nPidFile none\nPasswordAuthentication no\nPermitRootLogin yes\nSubsystem sftp internal-sftp\n",
                of("host"),
                of("own.pub")
            ),
        )
        .unwrap();
        // A command of the user in these settings must not hurt
        fs::write(folder.join("ssh"), format!("IdentityFile {}\nIdentitiesOnly yes\nUserKnownHostsFile {}\nRemoteCommand echo no\n", of("own"), of("known"))).unwrap();
        let _ = fs::create_dir("/run/sshd");
        let child = Command::new(program).args(["-D", "-f"]).arg(folder.join("sshd")).stderr(Stdio::null()).spawn().unwrap();
        let start = Instant::now();
        while std::net::TcpStream::connect(("127.0.0.1", port)).is_err() {
            assert!(start.elapsed() < Duration::from_secs(5));
            std::thread::sleep(Duration::from_millis(20));
        }
        Some(Sshd { child, folder, port })
    }

    fn connect(&self, ask: Ask) -> server::Result<Sftp> {
        let site = Site { protocol: "SFTP".into(), host: "127.0.0.1".into(), port: self.port, ..Default::default() };
        Sftp::connect_with(&site, env!("CARGO_BIN_EXE_margib-files").as_ref(), &["-F".into(), self.folder.join("ssh").display().to_string()], None, ask, &Cancel::default())
    }

    fn known(&self) -> Sftp {
        self.connect(Arc::new(|q| matches!(q, Question::Key(_)).then(String::new))).unwrap()
    }
}

impl Drop for Sshd {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = fs::remove_dir_all(&self.folder);
    }
}

fn is(value: &JsonValue, key: &str) -> Option<String> {
    value.get::<std::collections::HashMap<String, JsonValue>>()?.get(key)?.get::<String>().cloned()
}

#[test]
fn questions_of_ssh() {
    let all: JsonValue = include_str!("data/ssh-prompts.json").parse().unwrap();
    for one in all["prompts"].get::<Vec<_>>().unwrap() {
        let (kind, text) = (is(one, "kind").unwrap(), is(one, "text").unwrap());
        let wanted = match kind.as_str() {
            "hostkey" => Question::Key(is(one, "fingerprint").unwrap()),
            "password" => Question::Password,
            "passphrase" => Question::Passphrase(is(one, "key")),
            _ => Question::Other(text.trim().into()),
        };
        assert_eq!(question(&text), wanted, "{text}");
    }
    for one in all["ends"].get::<Vec<_>>().unwrap() {
        let (kind, text) = (is(one, "kind").unwrap(), is(one, "text").unwrap());
        let found = match ending(&text, false, false) {
            Problem::KeyChanged => "changedKey",
            Problem::Cancelled => "refusedByUser",
            Problem::Login => "wrongLogin",
            Problem::Lost(_) => "noAnswer",
            Problem::NoSftp => "noSftp",
            other => panic!("{other:?}"),
        };
        assert_eq!(found, kind);
    }
    assert_eq!(ask::asking("jan@example.org's password: "), Some("example.org"));
    assert_eq!(ask::asking("(jan@example.org) Password: "), Some("example.org"));
    assert_eq!(ask::asking("Password: "), None);
}

#[test]
fn unknown_and_changed_keys() {
    let Some(sshd) = Sshd::start("keys") else { return };
    let asked = Arc::new(Mutex::new(Vec::new()));
    let own = asked.clone();
    let refuse: Ask = Arc::new(move |q| {
        own.lock().unwrap().push(q);
        None
    });
    assert!(matches!(sshd.connect(refuse.clone()), Err(Problem::Cancelled)));
    assert!(matches!(&asked.lock().unwrap()[..], [Question::Key(key)] if key.starts_with("SHA256:")));
    drop(sshd.known());
    // Known now, so nobody is asked
    drop(sshd.connect(refuse.clone()).unwrap());
    assert_eq!(asked.lock().unwrap().len(), 1);
    let known = fs::read_to_string(sshd.folder.join("known")).unwrap();
    let other = fs::read_to_string(sshd.folder.join("own.pub")).unwrap();
    fs::write(sshd.folder.join("known"), format!("{} {other}", known.split(' ').next().unwrap())).unwrap();
    assert!(matches!(sshd.connect(refuse), Err(Problem::KeyChanged)));
    assert_eq!(asked.lock().unwrap().len(), 1);
}

/// The same for every kind of server. `disk` is the folder as this computer sees it, when it can.
fn all_works(server: &dyn Remote, folder: &Path, disk: Option<&Path>) {
    let none = Cancel::default();
    let top = folder.join(format!("trial {}", std::process::id()));
    server.make_folder(&top, &none).unwrap();
    assert!(server.look(&top, &none).unwrap().unwrap().kind == Kind::Folder);
    assert!(server.look(&top.join("nothing"), &none).unwrap().is_none());
    assert!(server.look(&top.join("no/nothing"), &none).unwrap().is_none());

    // Longer than one request and than all that are under way
    let long: Vec<u8> = (0..9_000_001u32).map(|n| (n * 7 / 3) as u8).collect();
    for (name, text) in [("empty", &b""[..]), ("zdjęcie 'a' \"b\" %20 #1", b"small"), ("-x a*", b"x"), ("long", &long)] {
        let path = top.join(name);
        server.store(&mut &text[..], &path, 0, &none).unwrap();
        server.dress(&path, Some(0o640), Some(1_700_000_001), &none).unwrap();
        let entry = server.look(&path, &none).unwrap().unwrap();
        assert_eq!((entry.kind, entry.size, entry.name.to_str()), (Kind::File, text.len() as u64, Some(name)));
        let mut back = Vec::new();
        server.fetch(&path, &mut back, &none).unwrap();
        assert!(back == text, "{name}");
        if let Some(disk) = disk {
            use std::os::unix::fs::MetadataExt;
            let there = fs::metadata(disk.join(top.file_name().unwrap()).join(name)).unwrap();
            assert_eq!((there.mode() & 0o777, there.mtime()), (0o640, 1_700_000_001));
        }
    }
    // Goes on where it was broken off
    server.store(&mut &long[..5_000_000], &top.join("half"), 0, &none).unwrap();
    server.store(&mut &long[5_000_000..], &top.join("half"), 5_000_000, &none).unwrap();
    let mut back = Vec::new();
    server.fetch(&top.join("half"), &mut back, &none).unwrap();
    assert!(back == long);

    assert!(server.rename(&top.join("empty"), &top.join("long"), &none).is_err());
    assert_eq!(server.look(&top.join("long"), &none).unwrap().unwrap().size, long.len() as u64);
    server.swap(&top.join("empty"), &top.join("long"), &none).unwrap();
    assert_eq!(server.look(&top.join("long"), &none).unwrap().unwrap().size, 0);
    assert!(server.look(&top.join("empty"), &none).unwrap().is_none());
    server.rename(&top.join("half"), &top.join("whole"), &none).unwrap();

    for n in 0..40 {
        let folder = top.join(format!("f{n}"));
        server.make_folder(&folder, &none).unwrap();
        server.make_folder(&folder.join("in side"), &none).unwrap();
        server.store(&mut &b"1"[..], &folder.join("in side/.hidden"), 0, &none).unwrap();
    }
    let mut found = Vec::new();
    let closed = server
        .walk(&top, &none, &mut |path, entry| {
            found.push((path.to_path_buf(), entry.kind));
            path != Path::new("f0")
        })
        .unwrap();
    assert!(closed.is_empty() && found.contains(&("f39/in side/.hidden".into(), Kind::File)) && !found.iter().any(|f| f.0.starts_with("f0") && f.0 != Path::new("f0")));
    assert_eq!(found.len(), 4 + 40 + 39 * 2);
    assert!(server.walk(&top.join("nothing"), &none, &mut |_, _| true).is_err());

    for n in 0..40 {
        server.remove(&top.join(format!("f{n}/in side/.hidden")), &none).unwrap();
        server.remove_folder(&top.join(format!("f{n}/in side")), &none).unwrap();
        server.remove_folder(&top.join(format!("f{n}")), &none).unwrap();
    }
    for entry in server.list(&top, &none).unwrap() {
        server.remove(&top.join(entry.name), &none).unwrap();
    }
    server.remove_folder(&top, &none).unwrap();
    assert!(server.is_open());
}

#[test]
fn everything_over_sftp() {
    let Some(sshd) = Sshd::start("all") else { return };
    let site = sshd.folder.join("site");
    let server = sshd.known();
    all_works(&server, &site, Some(&site));

    // A link is seen as a link and never entered
    fs::create_dir(sshd.folder.join("far")).unwrap();
    fs::write(sshd.folder.join("far/file"), "1").unwrap();
    std::os::unix::fs::symlink("../far", site.join("link")).unwrap();
    fs::write(site.join("a\nb"), "").unwrap();
    let mut found = Vec::new();
    server
        .walk(&site, &Cancel::default(), &mut |path, entry| {
            found.push((path.to_path_buf(), entry.kind));
            true
        })
        .unwrap();
    assert_eq!(found, [("link".into(), Kind::Link)]);
}

#[test]
fn a_silent_server_holds_up_nobody() {
    let Some(sshd) = Sshd::start("silent") else { return };
    let server = Arc::new(sshd.known());
    let signal = |name: &str| {
        // The part of the server that serves this connection
        let children = Command::new("pkill").args([name, "-P", &sshd.child.id().to_string()]).status();
        assert!(children.is_ok());
    };
    signal("-STOP");
    let cancel = Cancel::default();
    let (own, stop, path) = (server.clone(), cancel.clone(), sshd.folder.join("site"));
    let work = std::thread::spawn(move || own.list(&path, &stop));
    std::thread::sleep(Duration::from_millis(300));
    let start = Instant::now();
    cancel.cancel();
    assert!(matches!(work.join().unwrap(), Err(Problem::Cancelled)));
    assert!(start.elapsed() < Duration::from_millis(200));
    signal("-KILL");
    assert!(matches!(server.list(Path::new("/"), &Cancel::default()), Err(Problem::Lost(_))));
    assert!(!server.is_open());
}

#[test]
#[ignore = "needs a server"]
fn everything_over_ftp() {
    let address = std::env::var("MARGIB_FTP").expect("MARGIB_FTP");
    let (scheme, rest) = address.split_once("://").unwrap();
    let (login, rest) = rest.split_once('@').unwrap();
    let (user, password) = login.split_once(':').unwrap();
    let (host, folder) = rest.split_once('/').unwrap();
    let (host, port) = host.split_once(':').unwrap();
    let site = Site { protocol: scheme.to_uppercase(), host: host.into(), port: port.parse().unwrap(), user: user.into(), ..Default::default() };
    let accept: Ask = Arc::new(|q| matches!(q, Question::Certificate(_)).then(String::new));
    let server = server::connect(&site, Some(password.into()), accept.clone(), &Cancel::default()).unwrap();
    all_works(&*server, &Path::new("/").join(folder), None);
    assert!(matches!(server::connect(&site, Some("wrong".into()), accept, &Cancel::default()), Err(Problem::Login)));
}

/// A server whose connection breaks after some calls.
struct Breaking<'a> {
    server: &'a dyn Remote,
    left: Mutex<usize>,
    /// The server still does the last one, but nobody hears about it
    is_done: bool,
}

impl Breaking<'_> {
    fn call<T>(&self, work: impl FnOnce(&dyn Remote) -> server::Result<T>) -> server::Result<T> {
        let mut left = self.left.lock().unwrap();
        match *left {
            0 => return Err(Problem::Lost("0".into())),
            1 if self.is_done => {
                *left = 0;
                let _ = work(self.server);
                return Err(Problem::Lost("1".into()));
            }
            _ => *left -= 1,
        }
        work(self.server)
    }
}

impl Remote for Breaking<'_> {
    fn list(&self, folder: &Path, cancel: &Cancel) -> server::Result<Vec<Entry>> {
        self.call(|s| s.list(folder, cancel))
    }
    fn look(&self, path: &Path, cancel: &Cancel) -> server::Result<Option<Entry>> {
        self.call(|s| s.look(path, cancel))
    }
    fn fetch(&self, path: &Path, out: &mut dyn Write, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.fetch(path, out, cancel))
    }
    fn store(&self, from: &mut dyn Read, path: &Path, start: u64, cancel: &Cancel) -> server::Result<()> {
        // Half of it arrives
        if *self.left.lock().unwrap() == 1 {
            let _ = self.server.store(&mut from.take(6_000_000), path, start, cancel);
        }
        self.call(|s| s.store(from, path, start, cancel))
    }
    fn dress(&self, path: &Path, mode: Option<u32>, time: Option<i64>, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.dress(path, mode, time, cancel))
    }
    fn set_mode(&self, path: &Path, mode: u32, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.set_mode(path, mode, cancel))
    }
    fn swap(&self, from: &Path, to: &Path, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.swap(from, to, cancel))
    }
    fn rename(&self, from: &Path, to: &Path, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.rename(from, to, cancel))
    }
    fn remove(&self, path: &Path, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.remove(path, cancel))
    }
    fn make_folder(&self, path: &Path, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.make_folder(path, cancel))
    }
    fn remove_folder(&self, path: &Path, cancel: &Cancel) -> server::Result<()> {
        self.call(|s| s.remove_folder(path, cancel))
    }
    fn lanes(&self) -> usize {
        1
    }
    fn is_open(&self) -> bool {
        *self.left.lock().unwrap() > 0
    }
}

/// A website whose server side is a folder next to the one here.
struct Trial {
    sshd: Sshd,
    server: Sftp,
    site: Website,
    books: Books,
}

impl Trial {
    fn start(name: &str) -> Option<Trial> {
        let sshd = Sshd::start(name)?;
        fs::create_dir(sshd.folder.join("here")).unwrap();
        let server = Site { protocol: "SFTP".into(), folder: sshd.folder.join("site").display().to_string(), ..Default::default() };
        let site = Website::new("trial", &sshd.folder.join("here"), server);
        let books = Books::open_at(&sshd.folder.join("books")).unwrap();
        Some(Trial { server: sshd.known(), site, books, sshd })
    }

    fn look(&self) -> Survey {
        compare::survey(&self.site.here, &self.site.there, &self.site.skip, &mut self.books.record(), &self.server, &Cancel::default(), &mut |_| {}).unwrap()
    }

    fn states(&self) -> Vec<(String, State)> {
        self.look().rows.into_iter().map(|r| (r.path.display().to_string(), r.state)).collect()
    }

    fn row(&self, path: &str) -> Row {
        self.look().rows.into_iter().find(|r| r.path == Path::new(path)).unwrap()
    }

    fn sender<'a>(&'a self, server: &'a dyn Remote) -> Sender<'a> {
        Sender::new(&self.site, &self.books, server, How::ByHand)
    }

    fn send_all(&self) {
        for row in self.look().rows.iter().filter(|r| r.state.is_to_send()) {
            self.sender(&self.server).send(row, &Cancel::default()).unwrap();
        }
    }

    fn here(&self, path: &str, text: impl AsRef<[u8]>) {
        write(&self.site.here.join(path), text.as_ref());
    }

    fn there(&self, path: &str, text: impl AsRef<[u8]>) {
        write(&self.site.there.join(path), text.as_ref());
    }

    fn is_there(&self, path: &str) -> Option<Vec<u8>> {
        fs::read(self.site.there.join(path)).ok()
    }

    fn left_overs(&self) -> usize {
        fs::read_dir(&self.site.there).unwrap().filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().starts_with(".mg-")).count()
    }
}

fn write(path: &Path, text: &[u8]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    // Another time also when it happens within the same second
    let before = path.metadata().and_then(|m| m.modified()).ok();
    fs::write(path, text).unwrap();
    if let Some(before) = before {
        fs::File::options().write(true).open(path).unwrap().set_modified(before + Duration::from_secs(2)).unwrap();
    }
}

#[test]
fn a_website_from_the_first_look_on() {
    let Some(trial) = Trial::start("first") else { return };
    trial.here("index.html", "new");
    trial.here("posts/a b ż.html", "post");
    trial.here("same.css", "same");
    trial.here("other.css", "1234");
    trial.here("size.css", "12345");
    trial.here(".env", "password");
    trial.here(".git/config", "x");
    trial.there("same.css", "same");
    trial.there("other.css", "4321");
    trial.there("size.css", "1");
    trial.there("upload/photo.jpg", "from a visitor");
    let of = |list: &[(&str, State)]| list.iter().map(|(p, s)| (p.to_string(), *s)).collect::<Vec<_>>();
    let first = [
        ("index.html", State::New),
        ("other.css", State::Unchecked),
        ("posts/a b ż.html", State::New),
        ("same.css", State::Unchecked),
        ("size.css", State::Differs),
        ("upload/photo.jpg", State::OnlyThere),
    ];
    let mut survey = trial.look();
    let mut found: Vec<_> = survey.rows.iter().map(|r| (r.path.display().to_string(), r.state)).collect();
    found.sort_by(|a, b| a.0.cmp(&b.0));
    assert_eq!(found, of(&first));
    assert_eq!(survey.skipped, [".env", ".git"].map(PathBuf::from));
    assert_eq!(survey.small_unchecked(), (2, 8));
    compare::check_contents(&trial.site.here, &trial.site.there, &mut survey, &mut trial.books.record(), &trial.server, &|_| true, &Cancel::default()).unwrap();
    assert_eq!((survey.same, survey.count(|s| s == State::Differs), survey.count(|s| s == State::Unchecked)), (1, 2, 0));

    trial.send_all();
    assert_eq!(trial.is_there("posts/a b ż.html").unwrap(), b"post");
    assert!(trial.is_there(".env").is_none() && trial.is_there(".git/config").is_none());
    let states = trial.states();
    assert!(states.len() == 3 && !states.iter().any(|s| s.1.is_to_send()));

    // Only touched: nothing to send
    trial.here("index.html", "new");
    assert_eq!(trial.states(), states);
    trial.here("index.html", "newer");
    trial.there("same.css", "somebody else");
    trial.here("posts/a b ż.html", "mine");
    trial.there("posts/a b ż.html", "theirs");
    let find = |path: &str| trial.row(path).state;
    assert_eq!([find("index.html"), find("same.css"), find("posts/a b ż.html")], [State::Changed, State::Newer, State::Both]);
    fs::remove_file(trial.site.here.join("index.html")).unwrap();
    assert_eq!(find("index.html"), State::DeletedHere);

    // Deleting leaves a copy here, and it can come back
    let none = Cancel::default();
    trial.sender(&trial.server).delete(&trial.row("index.html"), &none).unwrap();
    assert!(trial.is_there("index.html").is_none());
    let last = trial.books.kept.history().remove(0);
    assert_eq!((last.how, trial.books.kept.read(&last.before.unwrap()).unwrap()), (How::Deleted, b"new".to_vec()));

    // From the server, and what was here is in the Trash or nothing happens at all
    let row = trial.row("upload/photo.jpg");
    trial.sender(&trial.server).fetch(&row, &none).unwrap();
    assert_eq!(fs::read(trial.site.here.join("upload/photo.jpg")).unwrap(), b"from a visitor");
    let row = trial.row("same.css");
    if trial.sender(&trial.server).fetch(&row, &none).is_err() {
        assert_eq!(fs::read(trial.site.here.join("same.css")).unwrap(), b"same");
    }

    // A disk that is not there is not a deleted website
    fs::remove_dir_all(&trial.site.here).unwrap();
    let look = || compare::survey(&trial.site.here, &trial.site.there, &trial.site.skip, &mut trial.books.record(), &trial.server, &none, &mut |_| {});
    assert!(look().is_err());
    fs::create_dir(&trial.site.here).unwrap();
    assert!(matches!(look(), Err(Problem::Here(_))));
}

#[test]
fn a_broken_connection_never_leaves_half_a_file() {
    let Some(trial) = Trial::start("broken") else { return };
    let none = Cancel::default();
    let text = |n: usize| format!("{n} ").repeat(if n % 3 == 0 { 3_000_000 } else { 10 }).into_bytes();
    trial.here("page", text(0));
    trial.send_all();
    let mut old = text(0);
    let mut n = 0;
    for is_done in [false, true] {
        for left in 1.. {
            n += 1;
            let new = text(n);
            trial.here("page", &new);
            let row = trial.row("page");
            let breaking = Breaking { server: &trial.server, left: Mutex::new(left), is_done };
            let result = trial.sender(&breaking).send(&row, &none);
            let found = trial.is_there("page").unwrap();
            assert!(found == old || found == new, "{left}");
            let is_over = result.is_ok();
            if !is_over {
                assert!(matches!(result, Err(Problem::Lost(_))), "{left} {result:?}");
                trial.sender(&trial.server).send(&row, &none).unwrap();
            }
            assert!(trial.is_there("page").unwrap() == new, "{left}");
            assert_eq!(trial.left_overs(), 0, "{left}");
            assert_eq!(trial.states(), []);
            old = new;
            if is_over {
                assert!(left >= 6);
                break;
            }
        }
    }
}

#[test]
fn changes_of_others_are_never_replaced() {
    let Some(trial) = Trial::start("others") else { return };
    let none = Cancel::default();
    trial.here("page", "one");
    trial.send_all();
    trial.here("page", "mine now");
    let row = trial.row("page");
    // After the look and before the sending
    trial.there("page", "theirs");
    assert!(matches!(trial.sender(&trial.server).send(&row, &none), Err(Problem::Changed)));
    assert!(matches!(trial.sender(&trial.server).delete(&row, &none), Err(Problem::Changed)));
    trial.here("fresh", "mine");
    let row = trial.row("fresh");
    trial.there("fresh", "theirs");
    assert!(matches!(trial.sender(&trial.server).send(&row, &none), Err(Problem::Changed)));
    assert!(trial.is_there("page").unwrap() == b"theirs" && trial.is_there("fresh").unwrap() == b"theirs" && trial.left_overs() == 0);

    // The user has seen both and keeps this one. The other one stays here
    trial.sender(&trial.server).send(&trial.row("page"), &none).unwrap();
    assert_eq!(trial.is_there("page").unwrap(), b"mine now");
    let last = trial.books.kept.history().remove(0);
    assert_eq!(trial.books.kept.read(last.before.as_ref().unwrap()).unwrap(), b"theirs");

    // Put back, and the file here is the one to send again
    let sent = trial.books.record().sent[Path::new("page")].clone();
    let row = Row { path: "page".into(), here_path: "page".into(), there_path: "page".into(), here: Some(sent.here), there: Some(sent.there), state: State::Same };
    trial.sender(&trial.server).restore(&row, &last.before.unwrap(), &none).unwrap();
    assert_eq!(trial.is_there("page").unwrap(), b"theirs");
    assert_eq!(trial.row("page").state, State::Changed);

    // Rights stay, and a new file can be read by the server
    use std::os::unix::fs::PermissionsExt;
    let mode = |path: &str| fs::metadata(trial.site.there.join(path)).unwrap().permissions().mode() & 0o7777;
    fs::set_permissions(trial.site.there.join("page"), fs::Permissions::from_mode(0o755)).unwrap();
    trial.here("deep/er/new", "1");
    trial.send_all();
    assert_eq!((mode("page"), mode("deep/er/new"), mode("deep/er")), (0o755, 0o644, 0o755));
    // Never through a link that somebody has made there
    std::os::unix::fs::symlink(trial.sshd.folder.join("here"), trial.site.there.join("door")).unwrap();
    trial.here("door/x", "1");
    let (states, x) = (trial.states(), Row { path: "door/x".into(), here_path: "door/x".into(), there_path: "door/x".into(), here: None, there: None, state: State::New });
    assert!(states.iter().all(|s| !s.0.starts_with("door")));
    assert!(matches!(trial.sender(&trial.server).send(&x, &none), Err(Problem::Changed)));
}
