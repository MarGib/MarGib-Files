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
use margib_core::www::shell::Shell;
use margib_core::www::site::{Books, Website};
use margib_core::www::watch::{Phase, Reason, Watcher, Why};
use margib_core::www::work::{Job, Line};
use margib_core::www::{ask, compare, server};
use std::collections::HashSet;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tinyjson::JsonValue;

struct Sshd {
    child: Child,
    folder: PathBuf,
    port: u16,
}

fn connect(folder: &Path, port: u16, ask: Ask) -> server::Result<Sftp> {
    let site = Site { protocol: "SFTP".into(), host: "127.0.0.1".into(), port, ..Default::default() };
    Sftp::connect_with(&site, env!("CARGO_BIN_EXE_margib-files").as_ref(), &["-F".into(), folder.join("ssh").display().to_string()], None, ask, &Cancel::default())
}

impl Sshd {
    /// None where the server is not installed.
    fn start(name: &str) -> Option<Sshd> {
        Self::start_with(name, "Subsystem sftp internal-sftp")
    }

    fn start_with(name: &str, more: &str) -> Option<Sshd> {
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
                "ListenAddress 127.0.0.1\nPort {port}\nHostKey {}\nAuthorizedKeysFile {}\nStrictModes no\nUsePAM no\nPidFile none\nPasswordAuthentication no\nPermitRootLogin yes\n{more}\n",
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
        connect(&self.folder, self.port, ask)
    }

    fn signal(&self, name: &str) {
        // The part of the server that serves a connection
        assert!(Command::new("pkill").args([name, "-P", &self.child.id().to_string()]).status().is_ok());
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

/// A server without SFTP, once with an `ls` that tells seconds and once with a poorer one.
#[test]
fn everything_over_a_shell() {
    for is_poor in [false, true] {
        let name = if is_poor { "poor" } else { "shell" };
        let bin = std::env::temp_dir().join(format!("margib-www-{name}-{}/bin", std::process::id()));
        let Some(sshd) = Sshd::start_with(name, &if is_poor { format!("SetEnv PATH={}:/usr/bin:/bin", bin.display()) } else { String::new() }) else { return };
        if is_poor {
            use std::os::unix::fs::PermissionsExt;
            fs::create_dir(&bin).unwrap();
            fs::write(bin.join("ls"), "#!/bin/sh\ncase \"$*\" in *--time*) exit 2;; esac\nexec /bin/ls \"$@\"\n").unwrap();
            fs::set_permissions(bin.join("ls"), fs::Permissions::from_mode(0o755)).unwrap();
        }
        let ask: Ask = Arc::new(|q| matches!(q, Question::Key(_)).then(String::new));
        assert!(matches!(sshd.connect(ask.clone()), Err(Problem::NoSftp)));
        let host = Site { protocol: "SFTP".into(), host: "127.0.0.1".into(), port: sshd.port, ..Default::default() };
        let more = ["-F".into(), sshd.folder.join("ssh").display().to_string()];
        let server = Shell::connect_with(&host, env!("CARGO_BIN_EXE_margib-files").as_ref(), &more, None, ask, &Cancel::default()).unwrap();
        let site = sshd.folder.join("site");
        all_works(&server, &site, Some(&site));

        fs::write(site.join("page"), "1").unwrap();
        server.dress(&site.join("page"), None, Some(1_700_000_001), &Cancel::default()).unwrap();
        std::os::unix::fs::symlink("page", site.join("link -> x")).unwrap();
        let mut found = server.list(&site, &Cancel::default()).unwrap();
        found.sort_by(|a, b| a.name.cmp(&b.name));
        assert_eq!((found[0].kind, found[1].kind, found[1].is_rough), (Kind::Link, Kind::File, is_poor));
        assert_eq!(found[1].time, if is_poor { 1_700_000_000 / 86_400 * 86_400 } else { 1_700_000_001 });
        // Nothing is asked of a server that has gone
        sshd.signal("-KILL");
        let start = Instant::now();
        assert!(matches!(server.list(&site, &Cancel::default()), Err(Problem::Lost(_))) && start.elapsed() < Duration::from_secs(3));
    }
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
    sshd.signal("-STOP");
    let cancel = Cancel::default();
    let (own, stop, path) = (server.clone(), cancel.clone(), sshd.folder.join("site"));
    let work = std::thread::spawn(move || own.list(&path, &stop));
    std::thread::sleep(Duration::from_millis(300));
    let start = Instant::now();
    cancel.cancel();
    assert!(matches!(work.join().unwrap(), Err(Problem::Cancelled)));
    assert!(start.elapsed() < Duration::from_millis(200));
    sshd.signal("-KILL");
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
    books: Arc<Books>,
}

impl Trial {
    fn start(name: &str) -> Option<Trial> {
        let sshd = Sshd::start(name)?;
        fs::create_dir(sshd.folder.join("here")).unwrap();
        let server = Site { protocol: "SFTP".into(), folder: sshd.folder.join("site").display().to_string(), ..Default::default() };
        let site = Website::new("trial", &sshd.folder.join("here"), server);
        let books = Arc::new(Books::open_at(&sshd.folder.join("books")).unwrap());
        Some(Trial { server: sshd.known(), site, books, sshd })
    }

    fn look(&self) -> Survey {
        self.try_to_look().unwrap()
    }

    fn try_to_look(&self) -> margib_core::Result<Survey> {
        let theirs = compare::look_there(&self.site.there, &self.site.skip, &self.server, &Cancel::default(), &mut |_| {}).unwrap();
        compare::survey(&self.site.here, &self.site.skip, &theirs, &mut self.books.record(), &Cancel::default())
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
    compare::check_contents(&trial.site.here, &trial.site.there, &mut survey, &trial.books.record, &trial.server, &|_| true, &Cancel::default()).unwrap();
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
    assert!(trial.try_to_look().is_err());
    fs::create_dir(&trial.site.here).unwrap();
    assert!(trial.try_to_look().is_err());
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

impl Trial {
    fn line(&self) -> Arc<Line> {
        self.counted_line(Arc::default())
    }

    /// Counts how many times it has connected.
    fn counted_line(&self, count: Arc<AtomicUsize>) -> Arc<Line> {
        let (folder, port) = (self.sshd.folder.clone(), self.sshd.port);
        let open = move |_, _: &Cancel| {
            count.fetch_add(1, Ordering::Relaxed);
            Ok(Arc::new(connect(&folder, port, Arc::new(|_| None))?) as Arc<dyn Remote>)
        };
        Arc::new(Line::new(&self.site, Box::new(open)))
    }
}

fn wait(what: &str, is: impl Fn() -> bool) {
    let start = Instant::now();
    while !is() {
        assert!(start.elapsed() < Duration::from_secs(8), "{what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn many_files_go_together_and_go_on_after_a_break() {
    let Some(trial) = Trial::start("many") else { return };
    for n in 0..300 {
        trial.here(&format!("f{}/page{n}.html", n % 7), format!("{n}").repeat(20_000));
        trial.here(&format!("img/{n}.png"), format!("{n}").repeat(20_000));
    }
    let connected = Arc::<AtomicUsize>::default();
    let job = Arc::new(Job::sending(trial.site.clone(), trial.books.clone(), trial.counted_line(connected.clone()), How::ByHand, trial.look().rows));
    let own = job.clone();
    let work = std::thread::spawn(move || own.run());
    // While some files are there and others are not
    wait("started", || trial.site.there.join("img").read_dir().is_ok_and(|d| d.count() > 20));
    trial.sshd.signal("-KILL");
    let problems = work.join().unwrap();
    assert!(problems.is_empty(), "{problems:?}");
    assert_eq!(connected.load(Ordering::Relaxed), 2);
    let server = trial.sshd.known();
    let theirs = compare::look_there(&trial.site.there, &trial.site.skip, &server, &Cancel::default(), &mut |_| {}).unwrap();
    let survey = compare::survey(&trial.site.here, &trial.site.skip, &theirs, &mut trial.books.record(), &Cancel::default()).unwrap();
    assert_eq!((survey.rows.len(), survey.same, trial.left_overs()), (0, 600, 0));
    assert_eq!(trial.books.kept.history().len(), 600);
}

#[test]
fn saved_files_go_at_once() {
    let Some(trial) = Trial::start("once") else { return };
    trial.here("index.html", "one");
    trial.here("theirs.html", "one");
    trial.here("old/page.html", "one");
    trial.here(".git/HEAD", "ref: refs/heads/main\n");
    trial.here(".git/config", "");
    fs::create_dir_all(trial.site.here.join(".git/refs")).unwrap();
    fs::create_dir_all(trial.site.here.join(".git/objects")).unwrap();
    trial.send_all();
    // Changed before it was switched on, so it waits
    trial.here("early.html", "early");
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    std::thread::sleep(Duration::from_millis(300));
    let there = |path: &str| trial.is_there(path);
    let is = |path: &str, text: &str| there(path).is_some_and(|t| t == text.as_bytes());

    let start = Instant::now();
    trial.here("index.html", "two");
    wait("saved", || is("index.html", "two"));
    assert!(start.elapsed() < Duration::from_secs(2));
    wait("ready", || watcher.status().phase == Phase::Ready);
    assert_eq!(watcher.status().last.unwrap().0, Path::new("index.html"));

    // As editors do it, in a new folder, and a whole folder at once
    fs::write(trial.site.here.join("x.new"), "three").unwrap();
    fs::rename(trial.site.here.join("x.new"), trial.site.here.join("index.html")).unwrap();
    trial.here("a/b/c.css", "css");
    fs::create_dir_all(trial.sshd.folder.join("whole/in")).unwrap();
    fs::write(trial.sshd.folder.join("whole/in/x.js"), "js").unwrap();
    fs::rename(trial.sshd.folder.join("whole"), trial.site.here.join("whole")).unwrap();
    wait("three", || is("index.html", "three") && is("a/b/c.css", "css") && is("whole/in/x.js", "js"));
    trial.here("whole/in/x.js", "js 2");
    wait("in a new folder", || is("whole/in/x.js", "js 2"));

    // Nothing is deleted there, and a change of somebody else stays
    trial.there("theirs.html", "not mine");
    trial.here("theirs.html", "mine, longer");
    fs::rename(trial.site.here.join("old"), trial.site.here.join("new")).unwrap();
    trial.here("empty.css", "");
    trial.here("conflict.php", "a\n<<<<<<< HEAD\nb\n");
    trial.here(".env", "password");
    wait("moved", || is("new/page.html", "one") && watcher.status().held.len() == 4);
    let held = watcher.status().held;
    let why = |path: &str| held[Path::new(path)].clone();
    assert_eq!([why("theirs.html"), why("old/page.html"), why("empty.css"), why("conflict.php")], [Why::Both, Why::Gone, Why::Empty, Why::Conflict]);
    assert!(is("theirs.html", "not mine") && is("old/page.html", "one") && there(".env").is_none() && there("early.html").is_none());

    // Written all the time, and the last one counts. In the middle the server stops answering for a moment
    for n in 0..1000 {
        fs::write(trial.site.here.join(format!("busy{}.txt", n % 10)), n.to_string()).unwrap();
        std::thread::sleep(Duration::from_millis(2));
        if n == 300 || n == 600 {
            trial.sshd.signal(if n == 300 { "-STOP" } else { "-CONT" });
        }
    }
    wait("busy", || (0..10).all(|n| is(&format!("busy{n}.txt"), &(990 + n).to_string())));

    // Without the server, and then with it again
    trial.sshd.signal("-KILL");
    trial.here("index.html", "four");
    wait("four", || is("index.html", "four"));
    wait("ready again", || watcher.status().phase == Phase::Ready);

    // Another branch, and too much at once
    watcher.go_on();
    wait("held", || watcher.status().held.is_empty());
    trial.here("index.html", "five");
    trial.here(".git/HEAD", "ref: refs/heads/new look\n");
    let stopped = || matches!(watcher.status().phase, Phase::Stopped(_));
    wait("branch", stopped);
    assert_eq!(watcher.status().phase, Phase::Stopped(Reason::Many(1, Some(("main".into(), "new look".into())))));
    watcher.go_on();
    wait("goes on", || !stopped());
    for n in 0..25 {
        trial.here(&format!("many/{n}.html"), "1");
    }
    wait("many", stopped);
    std::thread::sleep(Duration::from_millis(800));
    assert!(is("index.html", "four") && there("many/0.html").is_none());
    watcher.go_on();
    wait("goes on", || !stopped());

    // The disk goes away
    fs::rename(&trial.site.here, trial.sshd.folder.join("away")).unwrap();
    wait("no folder", || watcher.status().phase == Phase::Stopped(Reason::NoFolder));
    assert!(is("index.html", "four"));
    // And comes back: what was saved meanwhile is sent, what is missing now is not deleted, and everything goes on
    let away = trial.sshd.folder.join("away");
    fs::write(away.join("index.html"), "six").unwrap();
    fs::remove_file(away.join("busy1.txt")).unwrap();
    fs::rename(&away, &trial.site.here).unwrap();
    wait("back", || is("index.html", "six"));
    trial.here("new/page.html", "after");
    wait("goes on", || is("new/page.html", "after"));
    assert!(there("busy1.txt").is_some());
    // A question that waited before still waits
    for n in 0..25 {
        trial.here(&format!("more/{n}.html"), "1");
    }
    wait("more", stopped);
    let question = watcher.status().phase;
    fs::rename(&trial.site.here, &away).unwrap();
    wait("no folder again", || watcher.status().phase == Phase::Stopped(Reason::NoFolder));
    fs::rename(&away, &trial.site.here).unwrap();
    wait("the question", || watcher.status().phase == question);
    std::thread::sleep(Duration::from_millis(800));
    assert!(there("more/0.html").is_none());
}

/// Eight files are written slowly, again and again, while others are sent. Only whole ones may come to the server.
fn only_whole_files_are_sent(trial: &Trial, watcher: &Watcher, rounds: usize) {
    const PARTS: usize = 6;
    let text = |round: usize, part: usize| format!("{round}:{part};").repeat(100 + round);
    let whole = |round: usize| (0..PARTS).map(|part| text(round, part)).collect::<String>();
    let all: HashSet<String> = (0..rounds).map(whole).collect();
    let is_over = std::sync::atomic::AtomicBool::new(false);
    std::thread::scope(|scope| {
        scope.spawn(|| {
            // What comes there takes its place in one step, so each look sees one version
            while !is_over.load(Ordering::Relaxed) {
                for n in 0..8 {
                    if let Some(there) = trial.is_there(&format!("slow{n}/page.html")) {
                        assert!(all.contains(std::str::from_utf8(&there).unwrap()), "slow{n}: {} bytes that nobody has finished", there.len());
                    }
                }
                std::thread::sleep(Duration::from_millis(3));
            }
        });
        let writers: Vec<_> = (0..8)
            .map(|n| {
                scope.spawn(move || {
                    let folder = trial.site.here.join(format!("slow{n}"));
                    for round in 0..rounds {
                        std::thread::sleep(Duration::from_millis((n * 137 + round * 61) as u64 % 500));
                        fs::create_dir_all(&folder).unwrap();
                        let mut file = fs::File::create(folder.join("page.html")).unwrap();
                        for part in 0..PARTS {
                            file.write_all(text(round, part).as_bytes()).unwrap();
                            std::thread::sleep(Duration::from_millis(350));
                        }
                        drop(file);
                        std::thread::sleep(Duration::from_millis(900));
                    }
                })
            })
            .collect();
        writers.into_iter().for_each(|w| w.join().unwrap());
        let last = whole(rounds - 1);
        let start = Instant::now();
        while !(0..8).all(|n| trial.is_there(&format!("slow{n}/page.html")).is_some_and(|t| t == last.as_bytes())) && start.elapsed() < Duration::from_secs(15) {
            std::thread::sleep(Duration::from_millis(50));
        }
        is_over.store(true, Ordering::Relaxed);
        for n in 0..8 {
            assert!(trial.is_there(&format!("slow{n}/page.html")).is_some_and(|t| t == last.as_bytes()), "slow{n}: {:?}", watcher.status());
        }
    });
}

#[test]
fn a_file_that_is_being_written_waits() {
    let Some(trial) = Trial::start("slowly") else { return };
    trial.here("index.html", "one");
    trial.send_all();
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    std::thread::sleep(Duration::from_millis(300));
    only_whole_files_are_sent(&trial, &watcher, 3);
}

/// The same where the system watches no more folders. It takes all watchers of this user away for a moment, so run it alone.
#[test]
#[ignore]
fn a_file_that_is_being_written_waits_without_the_help_of_the_system() {
    use rustix::fs::inotify::{CreateFlags, init};
    let Some(trial) = Trial::start("looking") else { return };
    trial.here("index.html", "one");
    trial.send_all();
    let taken: Vec<_> = std::iter::from_fn(|| init(CreateFlags::CLOEXEC).ok()).collect();
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    wait("looking", || watcher.status().is_looking);
    drop(taken);
    only_whole_files_are_sent(&trial, &watcher, 6);
}

/// Between the look at a file and its turn an editor has begun to write it again.
#[test]
fn at_once_only_the_file_that_was_quiet() {
    let Some(trial) = Trial::start("turn") else { return };
    trial.here("page.html", "one");
    trial.send_all();
    trial.here("page.html", "all of two");
    let row = trial.row("page.html");
    trial.here("page.html", "half");
    let mut sender = trial.sender(&trial.server);
    sender.how = How::AtOnce;
    assert!(matches!(sender.send(&row, &Cancel::default()), Err(Problem::Moving)));
    assert!(trial.is_there("page.html").is_some_and(|t| t == b"one") && trial.left_overs() == 0);
}

/// Some files of a new folder are found by a look through it and others by an event. They count together.
#[test]
fn too_many_in_a_new_folder_wait_together() {
    let Some(trial) = Trial::start("together") else { return };
    trial.here("index.html", "one");
    trial.send_all();
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    std::thread::sleep(Duration::from_millis(300));
    for round in 0..6 {
        for n in 0..25 {
            trial.here(&format!("new{round}/{n}.html"), "1");
            std::thread::sleep(Duration::from_millis(round));
        }
        wait("many", || matches!(watcher.status().phase, Phase::Stopped(Reason::Many(..))));
        std::thread::sleep(Duration::from_millis(300));
        assert!(!trial.site.there.join(format!("new{round}")).exists(), "round {round}");
        watcher.go_on();
        wait("goes on", || watcher.status().phase == Phase::Ready);
    }
}

/// A whole folder comes with one event of the system, whatever is in it.
#[test]
fn a_folder_that_was_moved_here_is_counted_as_a_whole() {
    let Some(trial) = Trial::start("moved") else { return };
    trial.here("index.html", "one");
    trial.send_all();
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    std::thread::sleep(Duration::from_millis(300));
    let aside = trial.site.here.with_file_name("aside");
    let run = |line: &[&std::ffi::OsStr]| assert!(Command::new(line[0]).args(&line[1..]).status().unwrap().success());
    let stops = |name: &str| {
        wait(name, || matches!(watcher.status().phase, Phase::Stopped(Reason::Many(..))));
        std::thread::sleep(Duration::from_millis(400));
        assert!(!trial.site.there.join(name).exists(), "{name}");
        watcher.go_on();
        wait("goes on", || watcher.status().phase == Phase::Ready);
    };
    for round in 0..4 {
        for (kind, folders) in [("flat", vec![""]), ("deep", vec!["", "a", "a/b", "a/b/c", "d"]), ("below", vec!["a/b", "c/d/e"])] {
            let name = format!("{kind}{round}");
            for n in 0..25 {
                let folder = aside.join(&name).join(folders[n % folders.len()]);
                std::fs::create_dir_all(&folder).unwrap();
                std::fs::write(folder.join(format!("{n}.html")), "1").unwrap();
            }
            std::fs::rename(aside.join(&name), trial.site.here.join(&name)).unwrap();
            stops(&name);
            let (from, copy, new) = (trial.site.here.join(&name), format!("copy-{name}"), format!("new-{name}"));
            run(&["cp".as_ref(), "-a".as_ref(), from.as_ref(), trial.site.here.join(&copy).as_ref()]);
            stops(&copy);
            std::fs::rename(&from, trial.site.here.join(&new)).unwrap();
            stops(&new);
        }
    }
}

/// Real Git changes few files at a time here, and none of them is work to be sent.
#[test]
fn nothing_that_git_does_is_sent() {
    let Some(trial) = Trial::start("git") else { return };
    let git = |line: &str| {
        let list = ["-c", "user.name=a", "-c", "user.email=a@example.org"].into_iter().chain(line.split(' '));
        Command::new("git").current_dir(&trial.site.here).args(list).stdout(Stdio::null()).stderr(Stdio::null()).status().unwrap();
    };
    git("init -q -b main");
    trial.here("page.html", "one");
    git("add .");
    git("commit -qm one");
    git("checkout -qb new");
    trial.here("page.html", "new");
    git("commit -qam new");
    git("checkout -q main");
    trial.here("page.html", "main");
    git("commit -qam main");
    trial.send_all();
    let watcher = Watcher::start(trial.site.clone(), trial.books.clone(), trial.line(), || ()).unwrap();
    let is = |text: &str| trial.is_there("page.html").is_some_and(|t| t == text.as_bytes());
    let stopped = || matches!(watcher.status().phase, Phase::Stopped(_));
    let go_on = || {
        watcher.go_on();
        wait("goes on", || !stopped());
    };
    std::thread::sleep(Duration::from_millis(300));
    trial.here("page.html", "work");
    wait("saved", || is("work"));
    for (line, reason) in [("stash", Reason::Many(1, None)), ("checkout -q new", Reason::Many(1, Some(("main".into(), "new".into())))), ("merge main", Reason::Unfinished)] {
        git(line);
        wait(line, stopped);
        assert_eq!(watcher.status().phase, Phase::Stopped(reason));
        assert!(is("work"));
        go_on();
    }
    git("merge --abort");
    git("checkout -q main");
    wait("back", stopped);
    go_on();
    assert!(is("work"));
    // Commits do not stop anything
    trial.here("page.html", "more");
    git("commit -qam more");
    wait("more", || is("more"));
    trial.here("page.html", "after");
    wait("after", || is("after"));
}

/// F5 and the rights in a panel: only what was chosen, and nothing that is always left out below it.
#[test]
fn chosen_by_hand() {
    use margib_core::www::pick;
    use std::os::unix::fs::PermissionsExt;
    let Some(trial) = Trial::start("pick") else { return };
    let none = Cancel::default();
    let (here, there) = (&trial.site.here, &trial.site.there);
    fs::create_dir_all(here.join("a/node_modules")).unwrap();
    fs::create_dir_all(there.join("a/deep")).unwrap();
    for (file, text) in [("a/one", "1"), ("a/.env", "x"), ("a/node_modules/m", "m"), ("other", "o")] {
        fs::write(here.join(file), text).unwrap();
    }
    std::os::unix::fs::symlink("/usr", here.join("a/far")).unwrap();
    fs::write(there.join("a/one"), "one").unwrap();
    fs::write(there.join("a/deep/two"), "2").unwrap();

    let names = |rows: &[Row]| rows.iter().map(|r| r.path.display().to_string()).collect::<Vec<_>>();
    let chosen = [PathBuf::from("a")];
    let up = pick::rows(&trial.site, &trial.books, &trial.server, &chosen, false, &none).unwrap();
    assert_eq!((names(&up), up[0].there.is_some()), (vec!["a/one".to_string()], true));
    let mut down = names(&pick::rows(&trial.site, &trial.books, &trial.server, &chosen, true, &none).unwrap());
    down.sort();
    assert_eq!(down, ["a/deep/two", "a/one"]);
    assert_eq!(pick::secrets(here, &chosen, &none).unwrap(), [PathBuf::from("a/.env")]);

    assert!(pick::set_rights(&trial.site, &trial.server, &chosen, 0o750, true, &none).unwrap().is_empty());
    let mode = |path: &str| fs::metadata(there.join(path)).unwrap().permissions().mode() & 0o777;
    assert_eq!((mode("a"), mode("a/deep"), mode("a/deep/two")), (0o750, 0o750, 0o640));
}
