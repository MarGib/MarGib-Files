//! The archives of `shared/archives/cases`, the same on every system, and what is only on this one.

use margib_core::archives::place::{Changed, Changes};
use margib_core::archives::{Archive, Entry, Format, Kind, Options, Passwords, Strength, is_archive, opens_as_folder, pack, place};
use margib_core::place::{Place, Wish};
use margib_core::text::set_language;
use margib_core::transfer::{Ask, Choice, Conflict, Job, Source};
use margib_core::{Cancel, Error, Result};
use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::LazyLock;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::time::{Duration, Instant};
use tinyjson::JsonValue;

type Json = HashMap<String, JsonValue>;

static CASES: LazyLock<PathBuf> = LazyLock::new(|| Path::new(env!("CARGO_MANIFEST_DIR")).join("../shared/archives/cases").canonicalize().unwrap());

/// The reader is built once and only when it is not there; MARGIB_READ_ARCHIVE names a ready one.
static READER: LazyLock<PathBuf> = LazyLock::new(|| {
    if let Some(ready) = std::env::var_os("MARGIB_READ_ARCHIVE") {
        return ready.into();
    }
    let reader = Path::new(env!("CARGO_TARGET_TMPDIR")).join("read-archive");
    let sources = CASES.parent().unwrap();
    let newest = sources.read_dir().unwrap().flatten().filter_map(|e| e.metadata().ok()?.modified().ok()).max().unwrap();
    if !reader.metadata().is_ok_and(|m| m.modified().unwrap() > newest) {
        assert!(Command::new("sh").arg(sources.join("build.sh")).arg(&reader).status().unwrap().success());
    }
    reader
});

fn json() -> Json {
    let text = std::fs::read_to_string(CASES.join("cases.json")).unwrap();
    text.parse::<JsonValue>().unwrap().try_into().unwrap()
}

fn list<'a>(json: &'a Json, key: &str) -> Vec<&'a Json> {
    json[key].get::<Vec<JsonValue>>().unwrap().iter().map(|v| v.get().unwrap()).collect()
}

fn text<'a>(json: &'a Json, key: &str) -> Option<&'a str> {
    json.get(key)?.get::<String>().map(String::as_str)
}

fn number(json: &Json, key: &str) -> Option<u64> {
    json.get(key)?.get::<f64>().map(|n| *n as u64)
}

fn files(case: &Json) -> Vec<&str> {
    case["files"].get::<Vec<JsonValue>>().unwrap().iter().map(|f| f.get::<String>().unwrap().as_str()).collect()
}

/// An empty folder that disappears at the end.
struct Folder(PathBuf);

impl Folder {
    fn new() -> Self {
        static COUNT: AtomicUsize = AtomicUsize::new(0);
        // A folder inside a folder, so that whatever gets out is found
        let path = std::env::temp_dir().join(format!("margib-archives-{}-{}", std::process::id(), COUNT.fetch_add(1, Relaxed)));
        std::fs::create_dir_all(path.join("inside")).unwrap();
        Folder(path)
    }
    fn inside(&self) -> PathBuf {
        self.0.join("inside")
    }
    /// Everything below, with sizes and sums of files
    fn all(&self) -> BTreeMap<String, Option<(u64, u32)>> {
        let mut found = BTreeMap::new();
        let mut folders = vec![self.0.clone()];
        while let Some(folder) = folders.pop() {
            for entry in folder.read_dir().unwrap().flatten() {
                let (path, info) = (entry.path(), entry.path().symlink_metadata().unwrap());
                if info.is_dir() {
                    folders.push(path.clone());
                }
                let content = info.is_file().then(|| std::fs::read(&path).unwrap()).map(|c| (c.len() as u64, crc32(&c)));
                found.insert(path.strip_prefix(&self.0).unwrap().to_str().unwrap().to_string(), content);
            }
        }
        found.remove("inside");
        found
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn crc32(data: &[u8]) -> u32 {
    !data.iter().fold(!0u32, |mut crc, byte| {
        crc ^= u32::from(*byte);
        (0..8).for_each(|_| crc = crc >> 1 ^ (0xedb8_8320 & (crc & 1).wrapping_neg()));
        crc
    })
}

fn start() {
    static ONCE: LazyLock<()> = LazyLock::new(|| {
        margib_core::archives::set_reader(&READER);
        set_language("en");
        // Everything that asks for a password in a test runs in the thread of the test
        place::set_asker(|name, was_wrong| {
            ASKED.with_borrow_mut(|asked| asked.push((name.to_string(), was_wrong)));
            ANSWERS.with_borrow_mut(Vec::pop)
        });
    });
    LazyLock::force(&ONCE);
}

thread_local! {
    /// The last one comes first
    static ANSWERS: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    static ASKED: RefCell<Vec<(String, bool)>> = const { RefCell::new(Vec::new()) };
}

fn answer(passwords: &[&str]) {
    ANSWERS.set(passwords.iter().rev().map(|p| p.to_string()).collect());
    ASKED.take();
}

fn no_password(name: &str, _: bool) -> Option<String> {
    panic!("asked for the password of {name}");
}

fn open(name: &str, password: Option<&str>) -> Result<Archive> {
    start();
    let cancel = Cancel::default();
    let ask = |_: &str, was_wrong: bool| (!was_wrong).then(|| password.map(String::from)).flatten();
    Archive::open(&CASES.join(name), &Passwords::default(), &ask, &cancel)
}

/// Copies these paths of an archive to a folder, as F5 does, and gives back what went wrong.
fn job(archive: &Path, chosen: &[&str], to: &Path, ask: impl Fn(Vec<Conflict>) -> Choice + Send + Sync + 'static) -> Job {
    let top = place::path_into(archive);
    let source = |path: &&str| Source { from: top.join(path), to: to.join(Path::new(path).file_name().unwrap()) };
    // The whole archive goes to the folder itself
    let sources = if chosen.is_empty() { vec![Source { from: top.clone(), to: to.into() }] } else { chosen.iter().map(source).collect() };
    Job::from_place(place::of(&top).unwrap(), sources, to, Some(Box::new(move |list| ask(list).into())))
}

fn unpack_all(archive: &Path, to: &Path) -> Vec<String> {
    job(archive, &[], to, |_| panic!("nothing is there")).run()
}

/// The content of one file, as a preview gets it.
fn content(archive: &Path, path: &str) -> Result<Vec<u8>> {
    let top = place::path_into(archive);
    let place = place::of(&top).unwrap();
    let list = place.everything(&[top.join(path)], &Cancel::default())?;
    let n = list.items.iter().position(|i| !i.is_parent).unwrap();
    let mut all = Vec::new();
    place.contents(&list, &[n as u32], &Cancel::default(), &mut |_, from| Ok(from.read_to_end(&mut all).map(drop)?))?;
    Ok(all)
}

fn kind_of(name: &str) -> Kind {
    match name {
        "file" => Kind::File,
        "folder" => Kind::Folder,
        "link" => Kind::Link,
        "copy" => Kind::Copy,
        _ => Kind::Special,
    }
}

#[test]
fn every_case_opens_and_unpacks() {
    start();
    let json = json();
    let content = list(&json, "content");
    for case in list(&json, "cases") {
        let files = files(case);
        let name = files[0];
        let password = text(case, "password");
        if let Some(language) = text(case, "language") {
            // A guess for this language, whatever the computer speaks
            let mut archive = open(name, None).unwrap();
            assert!(archive.has_old_names(), "{name}");
            archive.read_names_as(language);
            place::of(&place::path_into(&CASES.join(name))).unwrap().read_names_as(language.to_string().leak());
            check(case, name, &archive, &list(case, "entries"), None);
            continue;
        }
        if text(case, "error").is_some() {
            assert!(!is_archive(&CASES.join(name)), "{name}");
            assert!(matches!(open(name, None), Err(Error::Text(why)) if why == "This is not an archive that can be opened here."), "{name}");
            continue;
        }
        assert!(files.iter().all(|f| opens_as_folder(&CASES.join(f))), "{name}");
        let entries = if text(case, "entries") == Some("content") { content.clone() } else { list(case, "entries") };
        // Any part opens the whole
        for file in &files[1..] {
            assert_eq!(open(file, password).unwrap().entries.len(), entries.len(), "{file}");
        }
        if password.is_some() {
            let needs_it = case.contains_key("names_need_password");
            assert_eq!(matches!(open(name, None), Err(Error::Cancelled)), needs_it, "{name}");
        }
        check(case, name, &open(name, password).unwrap(), &entries, password);
    }
}

fn check(case: &Json, name: &str, archive: &Archive, expected: &[&Json], password: Option<&str>) {
    assert_eq!(Some(archive.format.as_str()), text(case, "format"), "{name}");
    assert_eq!(archive.missing, None, "{name}");
    assert_eq!(archive.unsafe_names.len() as u64, number(case, "unsafe").unwrap_or(0), "{name}: {:?}", archive.unsafe_names);
    let mut found: Vec<&Entry> = archive.entries.iter().collect();
    found.retain(|e| e.number.is_some() || !e.is_folder() || expected.iter().any(|x| text(x, "path") == Some(&e.path) && text(x, "kind") == Some("folder")));
    assert_eq!(found.iter().filter(|e| e.number.is_some()).count(), found.len(), "{name}");
    for entry in expected {
        let path = text(entry, "path").unwrap();
        let at = found.iter().position(|e| e.path == path).unwrap_or_else(|| panic!("{name}: no {path} in {found:?}"));
        let real = found.remove(at);
        assert_eq!(real.kind, kind_of(text(entry, "kind").unwrap()), "{name}: {path}");
        if real.is_folder() {
            continue;
        }
        if entry.contains_key("size") {
            assert_eq!(real.size, number(entry, "size"), "{name}: {path}");
        }
        assert!(real.crc.is_none() || !entry.contains_key("crc") || real.crc.map(u64::from) == number(entry, "crc"), "{name}: {path}");
        if real.kind == Kind::Link || entry.contains_key("target") {
            assert_eq!(Some(real.target.as_str()), text(entry, "target"), "{name}: {path}");
        }
        if let Some(time) = number(entry, "time") {
            // Old formats keep local time, and only every other second
            assert!(real.time.unwrap().abs_diff(time as i64) <= 14 * 3600, "{name}: {path}");
        }
        assert!(real.size == Some(0) || real.is_encrypted == password.is_some(), "{name}: {path}");
    }
    assert!(found.iter().all(|e| e.is_folder()), "{name}: {found:?}");

    let fails = case.get("fails").map(|f| f.get::<Json>().unwrap());
    let bad = archive.test(&|_, wrong| (!wrong).then(|| password.map(String::from)).flatten(), &Cancel::default()).unwrap();
    let folder = Folder::new();
    answer(password.as_slice());
    let errors = unpack_all(&CASES.join(name), &folder.inside());
    let mut on_disk = folder.all();
    assert!(on_disk.keys().all(|k| k.starts_with("inside/") && !k.contains(".mgpart")), "{name}: {on_disk:?}");
    let skipped = number(case, "skipped").unwrap_or(0) + number(case, "unsafe").unwrap_or(0);
    if let Some(fails) = fails {
        assert!(!bad.is_empty() && bad.len() == errors.len(), "{name}: {bad:?} {:?}", errors);
        for (path, why) in fails {
            let words = if why.get::<String>().unwrap() == "damaged" { "damaged" } else { "not supported" };
            assert!(errors.iter().any(|s| s.contains(&path.replace('/', " › ")) && s.contains(words)), "{name}: {:?}", errors);
            assert!(!on_disk.contains_key(&format!("inside/{path}")), "{name}");
        }
        return;
    }
    assert!(bad.is_empty(), "{name}: {bad:?}");
    if case.contains_key("same_names") {
        // Nothing is lost: what has a taken name gets a free one
        assert_eq!((errors.len(), on_disk.len()), (0, 6), "{name}: {errors:?}");
        return;
    }
    assert_eq!(errors.len() as u64, skipped, "{name}: {:?}", errors);
    for entry in expected {
        let path = format!("inside/{}", text(entry, "path").unwrap());
        let is_file = matches!(text(entry, "kind"), Some("file" | "copy")) && entry.contains_key("crc");
        let real = on_disk.remove(&path);
        if is_file && path.split('/').all(|part| part.len() <= 255) {
            let size = number(entry, "size").unwrap_or_else(|| real.flatten().unwrap().0);
            assert_eq!(real, Some(Some((size, number(entry, "crc").unwrap() as u32))), "{name}: {path}");
        }
    }
    let links = case.get("links").map(|l| l.get::<Json>().unwrap().clone()).unwrap_or_default();
    for (path, target) in &links {
        assert_eq!(std::fs::read_link(folder.inside().join(path)).unwrap().to_str(), target.get::<String>().map(String::as_str), "{name}");
    }
    let rights = folder.inside().join("rights.sh");
    if let Ok(info) = rights.metadata() {
        assert_eq!(info.permissions().mode() & 0o7000, 0);
    }
}

/// A file with one wrong byte, or without its end, is never taken for a good one, and nothing waits forever.
#[test]
fn damage_is_always_seen() {
    start();
    let json = json();
    let good: HashMap<String, (u64, u64)> = list(&json, "content")
        .iter()
        .filter(|c| text(c, "kind") == Some("file"))
        .map(|c| (text(c, "path").unwrap().into(), (number(c, "size").unwrap(), number(c, "crc").unwrap())))
        .collect();
    let passwords: HashMap<&str, &str> = list(&json, "cases").iter().filter_map(|c| Some((files(c)[0], text(c, "password")?))).collect();
    let names: Vec<&str> = json["damage"].get::<Vec<JsonValue>>().unwrap().iter().map(|n| n.get::<String>().unwrap().as_str()).collect();
    let next = AtomicUsize::new(0);
    let work = || {
        while let Some(name) = names.get(next.fetch_add(1, Relaxed)) {
            let whole = std::fs::read(CASES.join(name)).unwrap();
            let password = passwords.get(name).copied();
            for turn in 0..24 {
                let mut bytes = whole.clone();
                let at = (whole.len() * (2 * (turn / 2) + 1)) / 24;
                if turn % 2 == 0 {
                    bytes[at] ^= 1 << (turn / 2 % 8)
                } else {
                    bytes.truncate(at)
                }
                let folder = Folder::new();
                let path = folder.0.join(name);
                std::fs::write(&path, &bytes).unwrap();
                let started = Instant::now();
                let asked = AtomicUsize::new(0);
                let ask = |_: &str, _: bool| (asked.fetch_add(1, Relaxed) < 2).then(|| password.map(String::from)).flatten();
                if let Ok(archive) = Archive::open(&path, &Passwords::default(), &ask, &Cancel::default()) {
                    answer(&password.map_or(vec![], |p| vec![p; 2]));
                    let errors = unpack_all(&path, &folder.inside());
                    let mut count = 0;
                    for (path, content) in folder.all() {
                        // A wrong byte in the names or dates is not seen by every format, but it does not touch the content
                        let Some((size, crc)) = content.filter(|_| path.starts_with("inside/")) else { continue };
                        count += 1;
                        let known = good.get(&path["inside/".len()..]);
                        assert!(known.is_none_or(|k| *k == (size, u64::from(crc))), "{name} {turn}: {path} is wrong without a word: {errors:?}");
                    }
                    let files = archive.entries.iter().filter(|e| !e.is_folder()).count();
                    assert!(count + errors.len() >= files || ANSWERS.take().is_empty() && ASKED.take().len() > 2, "{name} {turn}: {files} files, {count} there, {errors:?}");
                }
                assert!(started.elapsed() < Duration::from_secs(20), "{name} {turn}");
            }
        }
    };
    std::thread::scope(|scope| (0..4).for_each(|_| drop(scope.spawn(work))));
}

#[test]
fn a_missing_part_has_its_name() {
    start();
    let folder = Folder::new();
    let copy = |names: &[&str]| {
        let _ = std::fs::remove_dir_all(folder.inside());
        std::fs::create_dir(folder.inside()).unwrap();
        for name in names {
            std::fs::copy(CASES.join(name), folder.inside().join(name)).unwrap();
        }
    };
    let open = |name: &str| Archive::open(&folder.inside().join(name), &Passwords::default(), &|_, wrong| (!wrong).then(|| "Zażółć 7!".into()), &Cancel::default());
    copy(&["parts5.part1.rar", "parts5.part2.rar", "parts5.part4.rar"]);
    let archive = open("parts5.part4.rar").unwrap();
    assert_eq!(archive.missing.as_deref(), Some("parts5.part3.rar"));
    assert!(!archive.entries.is_empty());
    copy(&["parts5.part1.rar"]);
    assert_eq!(open("parts5.part1.rar").unwrap().missing.as_deref(), Some("parts5.part2.rar"));
    copy(&["parts5.part2.rar"]);
    assert!(matches!(open("parts5.part2.rar"), Err(Error::Text(why)) if why == "Part parts5.part1.rar is missing."));
    copy(&["old-parts.rar"]);
    std::fs::write(folder.inside().join("old-parts.r01"), "").unwrap();
    assert_eq!(open("old-parts.r01").unwrap().missing.as_deref(), Some("old-parts.r00"));
    copy(&["parts.7z.001"]);
    std::fs::write(folder.inside().join("parts.7z.003"), "").unwrap();
    assert!(matches!(open("parts.7z.003"), Err(Error::Text(why)) if why == "Part parts.7z.002 is missing."));
    // The files that lie as a whole in the parts that are there can still be used
    copy(&["old-parts.rar"]);
    let to = folder.0.join("to");
    std::fs::create_dir(&to).unwrap();
    let errors = unpack_all(&folder.inside().join("old-parts.rar"), &to);
    assert!(folder.all().iter().any(|(path, content)| path.starts_with("to/") && content.is_some()) && !errors.is_empty(), "{errors:?}");
}

#[test]
fn passwords_are_asked_for_only_when_needed() {
    start();
    let folder = Folder::new();
    // Copies, so that no other test has found the password already
    let copy = |name: &str| {
        let to = folder.0.join(name);
        std::fs::copy(CASES.join(name), &to).unwrap();
        to
    };
    let archive = copy("password4.rar");
    let passwords = Passwords::default();
    let entries = Archive::open(&archive, &passwords, &no_password, &Cancel::default()).unwrap().entries;
    let entry = entries.iter().find(|e| e.name() == "noise.bin").unwrap();
    // No answer ends the work
    let asked = AtomicUsize::new(0);
    let none = |_: &str, _: bool| {
        asked.fetch_add(1, Relaxed);
        None
    };
    let names = copy("hidden-names.7z");
    assert!(matches!(Archive::open(&names, &passwords, &none, &Cancel::default()), Err(Error::Cancelled)));
    assert_eq!(asked.load(Relaxed), 1);
    answer(&["wrong", "Zażółć 7!"]);
    assert_eq!(content(&archive, &entry.path).unwrap().len(), 6000);
    let asked = ASKED.take();
    // Other tests share the passwords that have worked, so there may be nothing to ask
    assert!(asked.is_empty() || asked == [(entry.path.clone(), false), (entry.path.clone(), true)], "{asked:?}");
    // Then nothing asks again, also in another archive
    answer(&[]);
    assert_eq!(content(&archive, &entry.path).unwrap().len(), 6000);
    assert!(unpack_all(&names, &folder.inside()).is_empty());
    assert!(ASKED.take().is_empty());
}

#[test]
fn existing_files_are_asked_about_once() {
    start();
    let folder = Folder::new();
    let to = folder.inside();
    static COUNT: AtomicUsize = AtomicUsize::new(0);
    let unpack = |choice: Choice| {
        let ask = move |conflicts: Vec<Conflict>| {
            COUNT.store(conflicts.len(), Relaxed);
            choice
        };
        job(&CASES.join("plain5.rar"), &["photos/readme.txt", "photos/Święta"], &to, ask).run()
    };
    // As they lie below the folder that is open in the panel
    assert!(unpack(Choice::Cancel).is_empty());
    assert_eq!(COUNT.load(Relaxed), 0);
    assert_eq!(folder.all().keys().map(String::as_str).collect::<Vec<_>>(), ["inside/readme.txt", "inside/Święta", "inside/Święta/noise.bin", "inside/Święta/łódka ż.txt"]);
    std::fs::write(to.join("readme.txt"), "mine").unwrap();
    for choice in [Choice::Cancel, Choice::Skip, Choice::ReplaceOlder] {
        assert!(unpack(choice).is_empty());
        assert_eq!(COUNT.load(Relaxed), 3);
        assert_eq!(std::fs::read(to.join("readme.txt")).unwrap(), b"mine");
        assert_eq!(folder.all().len(), 4);
    }
    assert!(unpack(Choice::KeepBoth).is_empty());
    assert_eq!(folder.all().len(), 7);
    assert!(unpack(Choice::Replace).is_empty());
    assert_eq!(to.join("readme.txt").metadata().unwrap().len(), 1980);
    assert_eq!(folder.all().len(), 7);
}

/// A link that lies in the folder already must not lead the files elsewhere.
#[test]
fn nothing_goes_through_a_link() {
    start();
    let archive = CASES.join("deflate.zip");
    let folder = Folder::new();
    std::fs::create_dir(folder.0.join("elsewhere")).unwrap();
    std::os::unix::fs::symlink("../elsewhere", folder.inside().join("photos")).unwrap();
    assert!(!job(&archive, &[], &folder.inside(), |_| Choice::Replace).run().is_empty());
    assert!(folder.0.join("elsewhere").read_dir().unwrap().next().is_none());
    // A link in the place of a file goes, and what it led to stays
    std::fs::remove_file(folder.inside().join("photos")).unwrap();
    std::fs::create_dir(folder.inside().join("photos")).unwrap();
    std::fs::write(folder.0.join("target"), "mine").unwrap();
    std::os::unix::fs::symlink("../../target", folder.inside().join("photos/readme.txt")).unwrap();
    job(&archive, &[], &folder.inside(), |_| Choice::Replace).run();
    assert_eq!(std::fs::read(folder.0.join("target")).unwrap(), b"mine");
}

/// Cancel works at once, also while the archive gives nothing out, and leaves no half of a file.
#[test]
fn cancel_leaves_no_half_of_a_file() {
    start();
    let folder = Folder::new();
    let path = folder.0.join("lines.gz");
    let made = Command::new("sh").arg("-c").arg("yes | head -c 3000000000 | gzip -1 > \"$1\"").arg("sh").arg(&path).status().unwrap();
    assert!(made.success());
    let archive = Archive::open(&path, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
    assert_eq!((archive.entries.len(), archive.entries[0].path.as_str(), archive.entries[0].size), (1, "lines", None));
    let job = job(&path, &[], &folder.inside(), |_| Choice::Cancel);
    std::thread::scope(|scope| {
        let work = scope.spawn(|| job.run());
        std::thread::sleep(Duration::from_millis(400));
        assert_eq!(folder.inside().read_dir().unwrap().count(), 1);
        job.cancel.cancel();
        let at = Instant::now();
        assert!(work.join().unwrap().is_empty());
        assert!(at.elapsed() < Duration::from_millis(500), "{:?}", at.elapsed());
    });
    assert_eq!(folder.inside().read_dir().unwrap().count(), 0);
}

#[test]
fn times_and_rights_come_along() {
    let archive = open("gzip.tar.gz", None).unwrap();
    assert_eq!(archive.single_folder(), Some("photos"));
    let folder = Folder::new();
    unpack_all(&CASES.join("gzip.tar.gz"), &folder.inside());
    for path in ["photos", "photos/Święta", "photos/readme.txt", "photos/nothing here"] {
        assert_eq!(folder.inside().join(path).metadata().unwrap().mtime(), 1_735_732_800, "{path}");
    }
    unpack_all(&CASES.join("harmful-links.tar"), &folder.inside());
    assert_eq!(folder.inside().join("rights.sh").metadata().unwrap().mode() & 0o7777, 0o755);
    // Two names of one file become two files
    std::fs::write(folder.inside().join("hard"), "changed").unwrap();
    assert_eq!(std::fs::read(folder.inside().join("deep/file.txt")).unwrap(), b"file");
}

#[test]
fn documents_stay_documents() {
    start();
    let folder = Folder::new();
    for (name, enters) in [("a.docx", false), ("a.jar", false), ("a.zip", true), ("no ending", true)] {
        let path = folder.0.join(name);
        std::fs::copy(CASES.join("deflate.zip"), &path).unwrap();
        assert_eq!((is_archive(&path), opens_as_folder(&path)), (true, enters), "{name}");
    }
}

// ── Packing ──

/// Files that a packer could spoil: empty ones, long ones, names of all kinds, links and rights.
fn things_to_pack(folder: &Path) {
    let write = |name: &str, content: &[u8]| {
        let path = folder.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, content).unwrap();
    };
    write("in/Zdjęcia/łąka 1.txt", "ąęśćż repeated text\n".repeat(90_000).as_bytes());
    write("in/Zdjęcia/pusty.txt", b"");
    write("in/run.sh", b"#!/bin/sh\n");
    write("in/日本/絵 🏖.jpg", &noise(700_000));
    write("in/a.bin", &noise(300_000));
    write("in/z.txt", b"last");
    write("in/.DS_Store", b"of a Mac");
    write("in/._z.txt", b"of a Mac");
    std::fs::create_dir(folder.join("in/empty")).unwrap();
    std::os::unix::fs::symlink("Zdjęcia/łąka 1.txt", folder.join("in/link")).unwrap();
    std::fs::set_permissions(folder.join("in/run.sh"), std::fs::Permissions::from_mode(0o755)).unwrap();
    std::fs::File::open(folder.join("in/run.sh")).unwrap().set_modified(std::time::UNIX_EPOCH + Duration::from_secs(1_700_000_001)).unwrap();
}

/// Bytes that no packing makes smaller, always the same.
fn noise(size: usize) -> Vec<u8> {
    let mut state = 1u32;
    let next = |_| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        state as u8
    };
    (0..size).map(next).collect()
}

#[test]
fn every_format_keeps_everything() {
    start();
    let folder = Folder::new();
    let from = folder.inside();
    things_to_pack(&from);
    for format in Format::ALL {
        for strength in [Strength::Fast, Strength::Normal] {
            let target = from.join(format!("in/all.{}", format.ending()));
            let cancel = Cancel::default();
            // The archive grows inside of the packed folder and must not pack itself; a file listed twice comes once
            let skipped = pack(&[from.join("in"), from.join("in/run.sh")], &target, &Options { format, strength, password: None }, &cancel).unwrap();
            assert_eq!((skipped, cancel.percent()), (vec![], Some(100)));
            let archive = Archive::open(&target, &Passwords::default(), &no_password, &cancel).unwrap();
            assert_eq!(archive.format_name(), format.ending().to_uppercase());
            assert!(archive.test(&no_password, &cancel).unwrap().is_empty());
            let out = Folder::new();
            assert_eq!(unpack_all(&target, &out.inside()), Vec::<String>::new());
            std::fs::remove_file(&target).unwrap();
            std::fs::remove_file(from.join("in/.DS_Store")).unwrap();
            std::fs::remove_file(from.join("in/._z.txt")).unwrap();
            assert_eq!(out.all(), folder.all(), "{format:?}");
            std::fs::write(from.join("in/.DS_Store"), b"").unwrap();
            std::fs::write(from.join("in/._z.txt"), b"").unwrap();
            assert_eq!(std::fs::read_link(out.inside().join("in/link")).unwrap(), Path::new("Zdjęcia/łąka 1.txt"));
            let info = out.inside().join("in/run.sh").metadata().unwrap();
            assert_eq!((info.mode() & 0o777, info.mtime()), (0o755, 1_700_000_001), "{format:?}");
        }
    }
}

/// 7z compresses files together, up to 64 MB. The borders must not mix them up.
#[test]
fn large_7z_has_several_blocks() {
    start();
    let folder = Folder::new();
    let from = folder.inside();
    // Sizes at the borders of the blocks: 3 MB each in the fast way, 64 MB for a group of files
    for (n, size) in [64 << 20, 1, 64 << 20, 3 << 20, (3 << 20) - 1, (64 << 20) + 1, 5, 7].into_iter().enumerate() {
        let ending = if n == 1 || n == 6 { "jpg" } else { "txt" };
        std::fs::write(from.join(format!("{n}.{ending}")), format!("line {n} of a text\n").repeat(size / 17 + 1).as_bytes().get(..size).unwrap()).unwrap();
    }
    let target = folder.0.join("large.7z");
    let options = Options { format: Format::Seven, strength: Strength::Fast, password: None };
    let files: Vec<_> = (0..8).map(|n| from.join(format!("{n}.{}", if n == 1 || n == 6 { "jpg" } else { "txt" }))).collect();
    assert!(pack(&files, &target, &options, &Cancel::default()).unwrap().is_empty());
    let out = Folder::new();
    assert!(unpack_all(&target, &out.inside()).is_empty());
    std::fs::remove_file(target).unwrap();
    assert_eq!(out.all(), folder.all());
}

#[test]
fn packing_protects_with_a_password() {
    start();
    for format in [Format::Zip, Format::Seven] {
        let folder = Folder::new();
        things_to_pack(&folder.inside());
        let target = folder.0.join("secret");
        let password = "Zażółć 7!".to_string();
        let options = Options { format, password: Some(password.clone()), ..Options::default() };
        assert!(pack(&[folder.inside().join("in")], &target, &options, &Cancel::default()).unwrap().is_empty());
        let test = |given: &'static str| {
            let ask = move |_: &str, was_wrong: bool| (!was_wrong).then(|| given.to_string());
            Archive::open(&target, &Passwords::default(), &ask, &Cancel::default())?.test(&ask, &Cancel::default())
        };
        assert!(test("Zażółć 7!").unwrap().is_empty());
        assert!(matches!(test("other"), Err(Error::Cancelled)));
        let bytes = std::fs::read(&target).unwrap();
        assert!(!bytes.windows(8).any(|w| w == b"repeated"));
        // 7z hides the names too
        let name: Vec<u8> = "run.sh".encode_utf16().flat_map(u16::to_le_bytes).collect();
        assert_eq!(bytes.windows(6).any(|w| w == b"run.sh"), format == Format::Zip);
        assert!(!bytes.windows(name.len()).any(|w| w == name));
    }
}

#[test]
fn packing_keeps_folders_of_equal_names() {
    start();
    let folder = Folder::new();
    let write = |name: &str| {
        let path = folder.0.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, name).unwrap();
        path
    };
    let files = [write("a/x.txt"), write("b/x.txt"), write("b/y.txt")];
    let target = folder.0.join("t.zip");
    pack(&files, &target, &Options::default(), &Cancel::default()).unwrap();
    let archive = Archive::open(&target, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
    let names: Vec<_> = archive.entries.iter().filter(|e| !e.is_folder()).map(|e| e.path.as_str()).collect();
    assert_eq!(names, ["a/x.txt", "b/x.txt", "y.txt"]);
}

/// A file that is cut while it is read must not look whole; the others stay.
#[test]
fn packing_goes_on_without_a_broken_file() {
    start();
    for format in [Format::Zip, Format::Seven, Format::TarZst] {
        let folder = Folder::new();
        let from = folder.inside();
        std::fs::write(from.join("a.txt"), "first").unwrap();
        std::fs::write(from.join("c.txt"), "last").unwrap();
        let shrinks = std::fs::File::create(from.join("b.bin")).unwrap();
        shrinks.set_len(3 << 30).unwrap();
        let cut = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(150));
            shrinks.set_len(10 << 20).unwrap();
        });
        let target = folder.0.join(format!("t.{}", format.ending()));
        let skipped = pack(&[from], &target, &Options { format, strength: Strength::Fast, password: None }, &Cancel::default()).unwrap();
        cut.join().unwrap();
        assert!(skipped.len() == 1 && skipped[0].contains("b.bin"), "{skipped:?}");
        let archive = Archive::open(&target, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
        assert_eq!(archive.entries.iter().filter(|e| !e.is_folder()).count(), 2);
    }
}

/// Files that do not open are left out in one go, and the archive that was there before stays as it was.
#[test]
fn packing_names_every_file_that_does_not_open() {
    start();
    for format in [Format::Zip, Format::Seven, Format::TarZst] {
        let folder = Folder::new();
        let from = folder.inside();
        for name in ["b.txt", "c.txt", "d.txt"] {
            std::fs::write(from.join(name), name).unwrap();
        }
        // While this one is read, two of the others go
        std::fs::File::create(from.join("a.bin")).unwrap().set_len(1 << 30).unwrap();
        let gone = [from.join("b.txt"), from.join("d.txt")];
        let own = gone.clone();
        let remove = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            own.iter().for_each(|p| std::fs::remove_file(p).unwrap());
        });
        let target = folder.0.join(format!("t.{}", format.ending()));
        let options = Options { format, strength: Strength::Fast, password: None };
        let skipped = pack(std::slice::from_ref(&from), &target, &options, &Cancel::default()).unwrap();
        remove.join().unwrap();
        assert!(skipped.len() == 2 && skipped[0].contains("b.txt") && skipped[1].contains("d.txt"), "{skipped:?}");
        let archive = Archive::open(&target, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
        let names: Vec<_> = archive.entries.iter().filter(|e| !e.is_folder()).map(|e| e.path.as_str()).collect();
        assert_eq!(names, ["inside/a.bin", "inside/c.txt"]);
        assert_eq!(folder.0.read_dir().unwrap().count(), 2, "nothing is left beside it");
    }
}

/// The administrator can read everything, so there it only packs.
#[test]
fn nothing_readable_makes_no_archive() {
    let zip_folder = Folder::new();
    let ours = zip(&zip_folder, None);
    let before = std::fs::read(&ours).unwrap();
    let folder = Folder::new();
    let closed = folder.inside().join("closed.txt");
    std::fs::write(&closed, "secret").unwrap();
    std::fs::set_permissions(&closed, std::fs::Permissions::from_mode(0)).unwrap();
    if std::fs::File::open(&closed).is_ok() {
        return;
    }
    for format in [Format::Zip, Format::Seven, Format::TarGz] {
        for from in [closed.clone(), folder.inside()] {
            let target = folder.0.join(format!("t.{}", format.ending()));
            let options = Options { format, strength: Strength::Fast, password: None };
            let Err(Error::Text(why)) = pack(&[from], &target, &options, &Cancel::default()) else { panic!("an empty archive") };
            assert!(why.contains("closed.txt"), "{why}");
            assert_eq!(folder.0.read_dir().unwrap().count(), 1, "nothing is left");
        }
    }
    assert!(change(&ours, Plan { add: &[(&closed, "in/closed.txt")], ..Plan::default() }).is_err());
    assert!(std::fs::read(&ours).unwrap() == before, "the archive stays as it was");
    is_alone(&ours);
    assert_eq!(closed.metadata().unwrap().len(), 6);
}

#[test]
fn cancelled_packing_leaves_nothing() {
    start();
    let folder = Folder::new();
    let from = folder.inside();
    std::fs::write(from.join("large.txt"), noise(40 << 20)).unwrap();
    let cancel = Cancel::default();
    let own = cancel.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(400));
        own.cancel();
    });
    let begun = Instant::now();
    let options = Options { format: Format::TarXz, strength: Strength::Strong, password: None };
    let result = pack(&[from], &folder.0.join("t.tar.xz"), &options, &cancel);
    assert!(matches!(result, Err(Error::Cancelled)));
    assert!(begun.elapsed() < Duration::from_millis(1000), "{:?}", begun.elapsed());
    assert_eq!(folder.0.read_dir().unwrap().count(), 1);
}

#[test]
fn endings_and_formats_belong_together() {
    for (name, format) in
        [("a.zip", Some(Format::Zip)), ("A.TAR.GZ", Some(Format::TarGz)), ("a.tgz", Some(Format::TarGz)), ("a.tar", None), ("zip", None), ("a.b.7z", Some(Format::Seven))]
    {
        assert_eq!(Format::of(name), format, "{name}");
    }
}

/// Changes an archive the way the panel does. The paths are those in the archive.
#[derive(Default)]
struct Plan<'a> {
    remove: &'a [&'a str],
    rename: &'a [(&'a str, &'a str)],
    folders: &'a [&'a str],
    add: &'a [(&'a Path, &'a str)],
}

fn change(archive: &Path, plan: Plan) -> Result<Changed> {
    let top = place::path_into(archive);
    let changes = Changes {
        remove: plan.remove.iter().map(|p| top.join(p)).collect(),
        rename: plan.rename.iter().map(|(from, to)| (top.join(from), top.join(to))).collect(),
        folders: plan.folders.iter().map(|p| top.join(p)).collect(),
        add: plan.add.iter().map(|(from, to)| Source { from: from.into(), to: top.join(to) }).collect(),
        version: None,
    };
    place::of(&top).unwrap();
    place::of(&top).and_then(|_| margib_core::archives::place::of(&top)).unwrap().change(&changes, None, &Cancel::default())
}

/// Every entry with what is in it. Another program looks at the archive too, when it is there.
fn state(archive: &Path) -> BTreeMap<String, Option<Vec<u8>>> {
    let open = Archive::open(archive, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
    if !open.is_encrypted()
        && !open.entries.is_empty()
        && let Ok(look) = Command::new("unzip").arg("-tqq").arg(archive).output()
    {
        assert!(look.status.success(), "{}", String::from_utf8_lossy(&look.stdout));
    }
    let entries = open.entries.iter().filter(|e| e.number.is_some());
    let state: BTreeMap<_, _> = entries.clone().map(|e| (e.path.clone(), (!e.is_folder()).then(|| content(archive, &e.path).unwrap()))).collect();
    assert_eq!(state.len(), entries.count(), "names are there once");
    state
}

fn names(archive: &Path) -> Vec<String> {
    state(archive).into_keys().collect()
}

/// `things_to_pack` as a ZIP, alone in a folder.
fn zip(folder: &Folder, password: Option<&str>) -> PathBuf {
    start();
    things_to_pack(&folder.inside());
    std::fs::create_dir(folder.0.join("zip")).unwrap();
    let target = folder.0.join("zip/our.zip");
    let options = Options { password: password.map(str::to_string), ..Options::default() };
    assert!(pack(&[folder.inside().join("in")], &target, &options, &Cancel::default()).unwrap().is_empty());
    target
}

fn is_alone(file: &Path) {
    assert_eq!(file.parent().unwrap().read_dir().unwrap().count(), 1, "nothing is left beside it");
}

#[test]
fn a_zip_changes_without_losing_anything() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    std::fs::set_permissions(&archive, std::fs::Permissions::from_mode(0o640)).unwrap();
    let mut expected = state(&archive);
    let now = |expected: &BTreeMap<_, _>| {
        assert_eq!(&state(&archive), expected);
        is_alone(&archive);
    };

    change(&archive, Plan { rename: &[("in/z.txt", "in/ostatni 🏁.txt"), ("in/Zdjęcia", "in/Photos")], ..Plan::default() }).unwrap();
    expected = expected.into_iter().map(|(name, content)| (name.replace("in/z.txt", "in/ostatni 🏁.txt").replace("in/Zdjęcia", "in/Photos"), content)).collect();
    now(&expected);

    change(&archive, Plan { remove: &["in/Photos", "in/a.bin"], ..Plan::default() }).unwrap();
    expected.retain(|name, _| !name.starts_with("in/Photos") && name != "in/a.bin");
    now(&expected);

    change(&archive, Plan { folders: &["in/Nowy", "głęboko/w środku"], ..Plan::default() }).unwrap();
    expected.extend([("in/Nowy".into(), None), ("głęboko/w środku".into(), None)]);
    now(&expected);

    let (new, more) = (folder.0.join("nowy.txt"), folder.0.join("more"));
    std::fs::write(&new, "new contents").unwrap();
    std::fs::create_dir_all(more.join("sub")).unwrap();
    std::fs::write(more.join("sub/x"), "x").unwrap();
    change(&archive, Plan { add: &[(&new, "in/run.sh"), (&new, "głęboko/ż.txt"), (&more, "in/Nowy"), (&more, "more")], ..Plan::default() }).unwrap();
    for (name, content) in [("in/run.sh", "new contents"), ("głęboko/ż.txt", "new contents"), ("in/Nowy/sub/x", "x"), ("more/sub/x", "x")] {
        expected.insert(name.into(), Some(content.into()));
    }
    expected.extend(["in/Nowy/sub", "more", "more/sub"].map(|name| (name.into(), None)));
    now(&expected);
    assert_eq!(archive.metadata().unwrap().mode() & 0o777, 0o640);
}

#[test]
fn a_saved_file_in_a_zip_keeps_its_rights() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    let mut expected = state(&archive);
    let top = place::path_into(&archive);
    margib_core::place::of(&top).unwrap();
    let place = place::of(&top).unwrap();
    let before = place.mark_of(&top.join("in/run.sh"));
    place.save(&top.join("in/run.sh"), b"echo new", &Cancel::default()).unwrap();
    expected.insert("in/run.sh".into(), Some("echo new".into()));
    assert_eq!(state(&archive), expected);
    let list = place.read(&top.join("in"), true, &Cancel::default(), &|_| ());
    assert_eq!(list.items.iter().find(|i| list.path_of(i).ends_with("run.sh")).unwrap().mode & 0o777, 0o755);
    assert_ne!(place.mark_of(&top.join("in/run.sh")), before);
}

#[test]
fn emptied_folders_of_a_zip_stay() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    // Without entries of folders, as many programs write it
    let bare = folder.0.join("zip/bare.zip");
    let made = Command::new("zip").current_dir(folder.inside()).args(["-qrD"]).arg(&bare).args(["in/a.bin", "in/日本"]).status();
    if made.is_err() {
        return;
    }
    std::fs::remove_file(&archive).unwrap();
    assert_eq!(names(&bare), ["in/a.bin", "in/日本/絵 🏖.jpg"]);
    change(&bare, Plan { remove: &["in/日本/絵 🏖.jpg"], ..Plan::default() }).unwrap();
    assert_eq!(names(&bare), ["in/a.bin", "in/日本"]);
    change(&bare, Plan { remove: &["in"], ..Plan::default() }).unwrap();
    assert!(names(&bare).is_empty());
    change(&bare, Plan { add: &[(&folder.inside().join("in/z.txt"), "z.txt")], ..Plan::default() }).unwrap();
    assert_eq!(state(&bare)["z.txt"].as_deref(), Some(&b"last"[..]));
}

#[test]
fn a_refused_change_leaves_the_zip_alone() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    let before = std::fs::read(&archive).unwrap();
    let file = folder.inside().join("in/z.txt");
    let plans = [
        Plan { rename: &[("in/z.txt", "in/a.bin")], ..Plan::default() },
        Plan { rename: &[("in/z.txt", "in/empty")], ..Plan::default() },
        Plan { rename: &[("in", "in/deeper")], ..Plan::default() },
        Plan { rename: &[("in/no", "in/yes")], ..Plan::default() },
        Plan { remove: &["in/no"], ..Plan::default() },
        Plan { folders: &["in/empty"], ..Plan::default() },
        Plan { folders: &["in/z.txt"], ..Plan::default() },
        Plan { add: &[(&file, "in/empty")], ..Plan::default() },
        Plan { add: &[(&file, "in/z.txt/deeper")], ..Plan::default() },
        Plan { add: &[(&folder.inside(), "in/z.txt")], ..Plan::default() },
    ];
    for (n, plan) in plans.into_iter().enumerate() {
        assert!(change(&archive, plan).is_err(), "plan {n}");
        assert!(std::fs::read(&archive).unwrap() == before, "plan {n}");
        is_alone(&archive);
    }
}

#[test]
fn taken_names_in_a_zip_are_asked_about() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    let before = state(&archive);
    let new = folder.0.join("new/in");
    std::fs::create_dir_all(new.join("a.bin")).unwrap();
    std::fs::create_dir_all(new.join("empty")).unwrap();
    for (name, content) in [("a.bin/deep", "deep"), ("empty/x", "x"), ("z.txt", "newer"), ("run.sh", "other")] {
        std::fs::write(new.join(name), content).unwrap();
    }
    let top = place::path_into(&archive);
    margib_core::place::of(&top).unwrap();
    let changes = Changes { add: vec![Source { from: new.clone(), to: top.join("in") }], ..Changes::default() };
    let put = |choice: Choice| {
        let ask: Ask = Box::new(move |list| {
            assert!(list.iter().any(|c| c.to.ends_with("in/z.txt")));
            assert!(!list.iter().any(|c| c.from_folder && c.to_folder), "folders that meet are one");
            choice.into()
        });
        place::of(&top).unwrap().change(&changes, Some(&ask), &Cancel::default())
    };
    assert!(matches!(put(Choice::Cancel), Err(Error::Cancelled)));
    assert_eq!(state(&archive), before);
    assert!(put(Choice::Skip).unwrap().whole.is_empty(), "something stayed behind");
    let mut expected = before;
    expected.insert("in/empty/x".into(), Some("x".into()));
    assert_eq!(state(&archive), expected);
    assert_eq!(put(Choice::KeepBoth).unwrap().whole, std::slice::from_ref(&new));
    for (name, content) in [("in/a (1).bin/deep", "deep"), ("in/z (1).txt", "newer"), ("in/run (1).sh", "other"), ("in/empty/x (1)", "x")] {
        expected.insert(name.into(), Some(content.into()));
    }
    expected.insert("in/a (1).bin".into(), None);
    assert_eq!(state(&archive), expected);
}

#[test]
fn new_files_in_a_locked_zip_are_locked_too() {
    let folder = Folder::new();
    let archive = zip(&folder, Some("Tylko tutaj ł 8"));
    let new = folder.0.join("new.txt");
    std::fs::write(&new, "very secret ".repeat(100)).unwrap();
    // Without the password nothing happens
    answer(&["wrong"]);
    let refused = change(&archive, Plan { add: &[(&new, "new.txt")], ..Plan::default() });
    assert!(matches!(refused, Err(Error::Cancelled)), "{:?} {:?}", refused.err(), ASKED.take());
    answer(&["Tylko tutaj ł 8"]);
    change(&archive, Plan { add: &[(&new, "new.txt")], rename: &[("in", "inside")], ..Plan::default() }).unwrap();
    let open = Archive::open(&archive, &Passwords::default(), &no_password, &Cancel::default()).unwrap();
    assert!(open.entries.iter().all(|e| e.is_encrypted || e.is_folder() || e.kind == Kind::Link || e.size == Some(0)), "{:?}", open.entries);
    let ask = |_: &str, was_wrong: bool| (!was_wrong).then(|| "Tylko tutaj ł 8".to_string());
    assert!(open.test(&ask, &Cancel::default()).unwrap().is_empty());
}

#[test]
fn every_zip_of_the_cases_changes_or_says_no() {
    start();
    let folder = Folder::new();
    for case in CASES.read_dir().unwrap().flatten() {
        let name = case.file_name().into_string().unwrap();
        if !opens_as_folder(&case.path()) || name.contains("part") {
            continue;
        }
        let archive = folder.inside().join(&name);
        std::fs::copy(case.path(), &archive).unwrap();
        answer(&[]);
        let Ok(before) = Archive::open(&archive, &Passwords::default(), &|_, _| None, &Cancel::default()) else { continue };
        let top = place::path_into(&archive);
        let list = place::of(&top).unwrap().read(&top, true, &Cancel::default(), &|_| ());
        assert!(list.error.is_none(), "{name}");
        let refusal = margib_core::place::of(&top).unwrap().refuses(Wish::Rename);
        assert_eq!(refusal.is_none(), before.format == "zip", "{name}: {refusal:?}");
        let made = change(&archive, Plan { folders: &["new folder ż"], ..Plan::default() });
        assert_eq!(made.is_ok(), refusal.is_none(), "{name}: {:?}", made.err());
        if refusal.is_some() {
            assert!(std::fs::read(&archive).unwrap() == std::fs::read(case.path()).unwrap());
            continue;
        }
        let after = Archive::open(&archive, &Passwords::default(), &|_, _| None, &Cancel::default()).unwrap();
        let told = |a: &Archive| a.entries.iter().filter(|e| e.number.is_some()).map(|e| (e.path.clone(), e.size, e.crc, e.time, e.is_encrypted)).collect::<Vec<_>>();
        let (old, mut new) = (told(&before), told(&after));
        assert_eq!(new.pop().unwrap().0, "new folder ż", "{name}");
        assert_eq!(old, new, "{name}");
        println!("{name} changed");
    }
}

#[test]
fn signed_archives_are_only_read() {
    let folder = Folder::new();
    let archive = zip(&folder, None);
    std::fs::create_dir_all(folder.0.join("META-INF")).unwrap();
    std::fs::write(folder.0.join("META-INF/CERT.RSA"), "signature").unwrap();
    change(&archive, Plan { add: &[(&folder.0.join("META-INF"), "META-INF")], ..Plan::default() }).unwrap();
    let Err(why) = change(&archive, Plan { remove: &["in"], ..Plan::default() }) else { panic!("a signature was broken") };
    assert!(why.to_string().contains("signed"), "{why}");
}

#[test]
fn texts_are_found_in_archives() {
    start();
    for format in [Format::Zip, Format::Seven, Format::TarZst] {
        let folder = Folder::new();
        std::fs::create_dir_all(folder.inside().join("in/deep")).unwrap();
        for (name, content) in [("one.txt", "Ala ma ŁÓDKĘ i psa"), ("deep/two.md", "nic"), ("deep/three.txt", "łódkę widać"), ("four.bin", "\0\0łódkę")] {
            std::fs::write(folder.inside().join("in").join(name), content).unwrap();
        }
        let target = folder.0.join("t");
        pack(&[folder.inside().join("in")], &target, &Options { format, ..Options::default() }, &Cancel::default()).unwrap();
        let find = |name: &str, text: &str| {
            let found = std::sync::Mutex::new(Vec::new());
            margib_core::search::find_in_place(&place::path_into(&target), name, text, &Cancel::default(), &found).unwrap();
            let mut names: Vec<_> = found.into_inner().unwrap().into_iter().map(|f| f.path.to_string_lossy().into_owned()).collect();
            names.sort_unstable();
            names
        };
        assert_eq!(find("", "Łódkę"), ["in/deep/three.txt", "in/one.txt"]);
        assert_eq!(find("one", "łódkę"), ["in/one.txt"]);
        assert_eq!(find("*.md", ""), ["in/deep/two.md"]);
        assert!(find("", "nowhere").is_empty());
    }
}
