//! The archives of `shared/archives/cases`, the same on every system, and what is only on this one.

use margib_core::archives::{Archive, Entry, Kind, Passwords, Unpacked, is_archive, opens_as_folder};
use margib_core::text::set_language;
use margib_core::transfer::{Choice, Conflict};
use margib_core::{Cancel, Error, Result};
use std::collections::{BTreeMap, HashMap};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{LazyLock, Mutex};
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
    });
    LazyLock::force(&ONCE);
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

fn unpack_all(archive: &Archive, to: &Path, password: Option<&str>) -> Unpacked {
    let ask = |_: &str, was_wrong: bool| (!was_wrong).then(|| password.map(String::from)).flatten();
    archive.unpack(&archive.below(&[]), "", to, &ask, None, &Cancel::default()).unwrap()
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
    let unpacked = unpack_all(archive, &folder.inside(), password);
    assert!(unpacked.ended_by.is_none(), "{name}");
    let mut on_disk = folder.all();
    assert!(on_disk.keys().all(|k| k.starts_with("inside/") && !k.contains(".mgpart")), "{name}: {on_disk:?}");
    let skipped = number(case, "skipped").unwrap_or(0) + number(case, "unsafe").unwrap_or(0);
    if let Some(fails) = fails {
        assert!(!bad.is_empty() && bad.len() == unpacked.skipped.len(), "{name}: {bad:?} {:?}", unpacked.skipped);
        for (path, why) in fails {
            let words = if why.get::<String>().unwrap() == "damaged" { "damaged" } else { "not supported" };
            assert!(unpacked.skipped.iter().any(|s| s.starts_with(path.as_str()) && s.contains(words)), "{name}: {:?}", unpacked.skipped);
            assert!(!on_disk.contains_key(&format!("inside/{path}")), "{name}");
        }
        return;
    }
    assert!(bad.is_empty(), "{name}: {bad:?}");
    if case.contains_key("same_names") {
        // Nothing is lost: what has a taken name gets a free one
        assert_eq!((unpacked.files, on_disk.len()), (5, 6), "{name}: {unpacked:?}");
        return;
    }
    assert_eq!(unpacked.skipped.len() as u64, skipped, "{name}: {:?}", unpacked.skipped);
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
    for made in &unpacked.made {
        assert!(made.symlink_metadata().is_ok(), "{name}: {made:?}");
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
                if let Ok(archive) = Archive::open(&path, &Passwords::default(), &ask, &Cancel::default())
                    && let Ok(unpacked) = archive.unpack(&archive.below(&[]), "", &folder.inside(), &ask, None, &Cancel::default())
                {
                    let mut count = 0;
                    for (path, content) in folder.all() {
                        // A wrong byte in the names or dates is not seen by every format, but it does not touch the content
                        let Some((size, crc)) = content.filter(|_| path.starts_with("inside/")) else { continue };
                        count += 1;
                        let known = good.get(&path["inside/".len()..]);
                        assert!(known.is_none_or(|k| *k == (size, u64::from(crc))), "{name} {turn}: {path} is wrong without a word: {unpacked:?}");
                    }
                    assert_eq!(count, unpacked.files, "{name} {turn}");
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
    let archive = open("old-parts.rar").unwrap();
    let to = folder.0.join("to");
    let unpacked = archive.unpack(&archive.below(&[]), "", &to, &no_password, None, &Cancel::default()).unwrap();
    assert!(unpacked.files > 0 && !unpacked.skipped.is_empty(), "{unpacked:?}");
}

#[test]
fn passwords_are_asked_for_only_when_needed() {
    start();
    let asked = Mutex::new(Vec::new());
    let answers = Mutex::new(vec!["Zażółć 7!", "wrong"]);
    let ask = |name: &str, was_wrong: bool| {
        asked.lock().unwrap().push((name.to_string(), was_wrong));
        answers.lock().unwrap().pop().map(String::from)
    };
    let passwords = Passwords::default();
    let cancel = Cancel::default();
    let archive = Archive::open(&CASES.join("password4.rar"), &passwords, &ask, &cancel).unwrap();
    assert!(asked.lock().unwrap().is_empty());
    let entry = archive.entries.iter().find(|e| e.name() == "noise.bin").unwrap();
    let (content, is_all) = archive.read(entry, 1 << 20, &ask, &cancel).unwrap();
    assert_eq!((content.len(), is_all), (6000, true));
    assert_eq!(*asked.lock().unwrap(), [("noise.bin".to_string(), false), ("noise.bin".to_string(), true)]);
    assert_eq!(archive.read(entry, 100, &no_password, &cancel).unwrap(), (content[..100].to_vec(), false));
    // Another archive tries what worked before
    let other = Archive::open(&CASES.join("hidden-names.7z"), &passwords, &no_password, &cancel).unwrap();
    assert!(other.test(&no_password, &cancel).unwrap().is_empty());
    // No answer ends the work
    let alone = Archive::open(&CASES.join("password.7z"), &Passwords::default(), &no_password, &cancel).unwrap();
    assert!(matches!(alone.read(alone.below(&["photos/readme.txt"])[0], 10, &|_, _| None, &cancel), Err(Error::Cancelled)));
}

#[test]
fn existing_files_are_asked_about_once() {
    let archive = open("plain5.rar", None).unwrap();
    let folder = Folder::new();
    let to = folder.inside();
    let chosen = archive.below(&["photos/readme.txt", "photos/Święta"]);
    let count = AtomicUsize::new(0);
    let unpack = |choice: Choice| {
        let ask = |conflicts: Vec<Conflict>| {
            count.store(conflicts.len(), Relaxed);
            choice
        };
        archive.unpack(&chosen, "photos", &to, &no_password, Some(&ask), &Cancel::default())
    };
    // As they lie below the folder that is open in the panel
    assert_eq!(unpack(Choice::Cancel).unwrap().files, 3);
    assert_eq!(count.load(Relaxed), 0);
    assert_eq!(folder.all().keys().map(String::as_str).collect::<Vec<_>>(), ["inside/readme.txt", "inside/Święta", "inside/Święta/noise.bin", "inside/Święta/łódka ż.txt"]);
    std::fs::write(to.join("readme.txt"), "mine").unwrap();
    assert!(matches!(unpack(Choice::Cancel), Err(Error::Cancelled)));
    assert_eq!(count.load(Relaxed), 3);
    assert_eq!(unpack(Choice::Skip).unwrap().files, 0);
    assert_eq!(unpack(Choice::ReplaceOlder).unwrap().files, 0);
    assert_eq!(std::fs::read(to.join("readme.txt")).unwrap(), b"mine");
    assert_eq!(unpack(Choice::KeepBoth).unwrap().files, 3);
    assert_eq!(folder.all().len(), 7);
    let replaced = unpack(Choice::Replace).unwrap();
    assert_eq!((replaced.files, replaced.made.len()), (3, 0));
    assert_eq!(to.join("readme.txt").metadata().unwrap().len(), 1980);
    assert_eq!(folder.all().len(), 7);
}

/// A link that lies in the folder already must not lead the files elsewhere.
#[test]
fn nothing_goes_through_a_link() {
    let archive = open("deflate.zip", None).unwrap();
    let folder = Folder::new();
    std::fs::create_dir(folder.0.join("elsewhere")).unwrap();
    std::os::unix::fs::symlink("../elsewhere", folder.inside().join("photos")).unwrap();
    let unpacked = unpack_all(&archive, &folder.inside(), None);
    assert_eq!(unpacked.files, 0);
    assert!(folder.0.join("elsewhere").read_dir().unwrap().next().is_none());
    // A link in the place of a file is no file that could be replaced
    std::fs::remove_file(folder.inside().join("photos")).unwrap();
    std::fs::create_dir(folder.inside().join("photos")).unwrap();
    std::fs::write(folder.0.join("target"), "mine").unwrap();
    std::os::unix::fs::symlink("../../target", folder.inside().join("photos/readme.txt")).unwrap();
    let all = archive.below(&[]);
    archive.unpack(&all, "", &folder.inside(), &no_password, Some(&|_| Choice::Replace), &Cancel::default()).unwrap();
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
    let cancel = Cancel::default();
    let stopped = std::thread::scope(|scope| {
        let work = scope.spawn(|| archive.unpack(&archive.below(&[]), "", &folder.inside(), &no_password, None, &cancel));
        std::thread::sleep(Duration::from_millis(400));
        cancel.cancel();
        let at = Instant::now();
        let unpacked = work.join().unwrap().unwrap();
        assert!(at.elapsed() < Duration::from_millis(500), "{:?}", at.elapsed());
        unpacked
    });
    assert!(matches!(stopped.ended_by, Some(Error::Cancelled)));
    assert_eq!(folder.inside().read_dir().unwrap().count(), 0);
    assert!(cancel.percent().is_some());
}

#[test]
fn times_and_rights_come_along() {
    let archive = open("gzip.tar.gz", None).unwrap();
    assert_eq!(archive.single_folder(), Some("photos"));
    let folder = Folder::new();
    unpack_all(&archive, &folder.inside(), None);
    for path in ["photos", "photos/Święta", "photos/readme.txt", "photos/nothing here"] {
        assert_eq!(folder.inside().join(path).metadata().unwrap().mtime(), 1_735_732_800, "{path}");
    }
    let archive = open("harmful-links.tar", None).unwrap();
    unpack_all(&archive, &folder.inside(), None);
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
