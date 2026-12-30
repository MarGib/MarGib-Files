//! Checks of encryption, parts, comparing, duplicates, metadata and lists.

use margib_core::diff::{Kind, compare, words};
use margib_core::folder::{By, Folder, Sort};
use margib_core::twins::{self, Reason};
use margib_core::{Cancel, crypt, export, metadata, parts};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

struct Place(PathBuf);

impl Place {
    fn new(name: &str) -> Self {
        let at = std::env::temp_dir().join(format!("margib-convert-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        Place(at)
    }
    fn write(&self, name: &str, text: impl AsRef<[u8]>) -> PathBuf {
        let path = self.0.join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, text).unwrap();
        path
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn blob(size: usize) -> Vec<u8> {
    (0..size as u64).map(|n| (n.wrapping_mul(0x9e37_79b9_7f4a_7c15) >> 40) as u8).collect()
}

fn unbase64(text: &str) -> Vec<u8> {
    openssl::base64::decode_block(text).unwrap()
}

#[test]
fn encrypted_files_come_back() {
    let p = Place::new("crypt");
    let no = Cancel::default();
    for size in [0, 1, 15, 16, 17, 1 << 18, (1 << 18) + 5] {
        let (plain, coded, back) = (p.write("c", blob(size)), p.0.join("c.mgenc"), p.0.join("c2"));
        crypt::encrypt(&plain, &coded, "pass", &no).unwrap();
        assert_eq!(fs::metadata(&coded).unwrap().len() as usize, 40 + (size / 16 + 1) * 16 + 32);
        assert!(crypt::decrypt(&coded, &back, "wrong", &no).is_err() && !back.exists());
        crypt::decrypt(&coded, &back, "pass", &no).unwrap();
        assert!(fs::read(&back).unwrap() == blob(size), "{size}");
        // Nothing is written over an existing file
        assert!(crypt::decrypt(&coded, &back, "pass", &no).is_err() && crypt::encrypt(&plain, &coded, "pass", &no).is_err());
        [&coded, &back].iter().for_each(|f| fs::remove_file(f).unwrap());
    }
}

#[test]
fn damage_is_noticed() {
    let p = Place::new("damage");
    let no = Cancel::default();
    let (plain, coded, back) = (p.write("d", "a text of several blocks, forty characters"), p.0.join("d.mgenc"), p.0.join("d2"));
    crypt::encrypt(&plain, &coded, "pass", &no).unwrap();
    let whole = fs::read(&coded).unwrap();
    for at in (0..whole.len()).step_by(9) {
        let mut hurt = whole.clone();
        hurt[at] ^= 1;
        assert!(crypt::decrypt(&p.write("hurt", hurt), &back, "pass", &no).is_err(), "byte {at}");
    }
    for size in [0, 8, 39, whole.len() - 16, whole.len() - 1] {
        assert!(crypt::decrypt(&p.write("hurt", &whole[..size]), &back, "pass", &no).is_err(), "{size} bytes");
    }
    assert!(!back.exists());
    let cancel = Cancel::default();
    cancel.cancel();
    assert!(crypt::encrypt(&plain, &p.0.join("e"), "pass", &cancel).is_err());
    assert_eq!(fs::read_dir(&p.0).unwrap().count(), 3, "no half of a file stays");
}

#[test]
fn files_of_the_other_systems_open() {
    let p = Place::new("systems");
    let open = |from: &Path, password: &str| {
        let to = p.0.join("out");
        let _ = fs::remove_file(&to);
        crypt::decrypt(from, &to, password, &Cancel::default()).unwrap();
        fs::read_to_string(&to).unwrap()
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let windows = open(&root.join("windows/Samples/encrypted-on-windows.txt.mgenc"), "Zażółć gęślą jaźń 2026");
    assert!(windows.starts_with("This file was encrypted with MarGib Files on Windows."));
    // The same letters in the other of the two ways that Unicode allows
    let password = "zaz\u{307}o\u{301}łc\u{301} ge\u{328}s\u{301}la\u{328} jaz\u{301}n\u{301}";
    let mac = open(&root.join("macos/Tests/Samples/written-on-mac.mgenc"), password);
    assert_eq!(mac, "Pchnąć w tę łódź jeża lub ośm skrzyń fig.\n");
    // The form from before version 3.2
    let old = unbase64("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh/tgJOUEMcv2ebNp20p286IAGAqD189M8ev0QYY2Jrctw==");
    assert_eq!(open(&p.write("old", old), "secret"), "hello from windows");

    assert_eq!(crypt::plain_name("a.txt.mgenc"), Some("a.txt"));
    assert_eq!(crypt::plain_name("ż.MGENC"), Some("ż"));
    assert_eq!((crypt::plain_name(".mgenc"), crypt::plain_name("a.txt"), crypt::plain_name("żółć")), (None, None, None));
}

#[test]
fn parts_join_again() {
    let p = Place::new("parts");
    let no = Cancel::default();
    let whole = p.write("film.mkv", blob(2500));
    let folder = p.0.join("out");
    fs::create_dir(&folder).unwrap();
    let watched = Cancel::default();
    assert_eq!(watched.percent(), None);
    assert_eq!(parts::split(&whole, &folder, 1000, &watched).unwrap(), 3);
    assert_eq!(watched.percent(), Some(100));
    assert_eq!(fs::metadata(folder.join("film.mkv.003")).unwrap().len(), 500);
    assert_eq!(parts::join(&folder.join("film.mkv.002"), &p.0.join("back"), &no).unwrap(), 3);
    assert_eq!(fs::read(p.0.join("back")).unwrap(), blob(2500));
    // The error names what is missing, and no file is made
    let (part, aside) = (folder.join("film.mkv.002"), p.0.join("aside"));
    fs::rename(&part, &aside).unwrap();
    let error = parts::join(&folder.join("film.mkv.001"), &p.0.join("no"), &no).unwrap_err();
    assert!(error.to_string().contains("film.mkv.002") && !p.0.join("no").exists());
    fs::rename(&aside, &part).unwrap();
    // An old part is never replaced, and nothing new stays next to it
    fs::remove_file(folder.join("film.mkv.001")).unwrap();
    fs::remove_file(folder.join("film.mkv.003")).unwrap();
    assert!(parts::split(&whole, &folder, 1000, &no).is_err());
    assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);
    assert!(parts::join(&folder.join("film.mkv.002"), &p.0.join("no"), &no).is_err() && !p.0.join("no").exists());
    assert_eq!((parts::whole_name("a.001"), parts::whole_name("a.01"), parts::whole_name(".001"), parts::whole_name("a.txt")), (Some("a"), None, None, None));
    assert_eq!(parts::split(&p.write("exact", blob(2000)), &p.0, 1000, &no).unwrap(), 2);
    assert_eq!(parts::split(&p.write("empty", ""), &p.0, 1000, &no).unwrap(), 1);
}

#[test]
fn differences_of_texts() {
    let look = |a: &str, b: &str| {
        let (a, b): (Vec<_>, Vec<_>) = (a.chars().map(|c| c.to_string()).collect(), b.chars().map(|c| c.to_string()).collect());
        let (a, b): (Vec<&str>, Vec<&str>) = (a.iter().map(String::as_str).collect(), b.iter().map(String::as_str).collect());
        let rows = compare(&a, &b);
        assert!(rows.iter().filter_map(|r| r.left).eq(0..a.len()) && rows.iter().filter_map(|r| r.right).eq(0..b.len()));
        rows.iter()
            .map(|r| match r.kind {
                Kind::Same => '=',
                Kind::Changed => '~',
                Kind::OnlyLeft => '<',
                Kind::OnlyRight => '>',
            })
            .collect::<String>()
    };
    assert_eq!(look("abc", "abc"), "===");
    assert_eq!(look("abc", "abXc"), "==>=");
    assert_eq!(look("abc", "ac"), "=<=");
    assert_eq!(look("abc", "aXc"), "=~=");
    assert_eq!(look("aa", "aaa"), "==>");
    assert_eq!((look("", ""), look("", "ab"), look("ab", "")), (String::new(), ">>".into(), "<<".into()));
    assert_eq!(look("abcdef", "axcdyzf"), "=~==~>=");
    // Too much for the exact way
    let (a, b): (Vec<String>, Vec<String>) = ((0..6000).map(|n| format!("a{n}")).collect(), (0..6001).map(|n| format!("b{n}")).collect());
    let rows = compare(&a.iter().map(String::as_str).collect::<Vec<_>>(), &b.iter().map(String::as_str).collect::<Vec<_>>());
    assert_eq!((rows.len(), rows[6000].kind), (6001, Kind::OnlyRight));
}

fn set_time(path: &Path, seconds: u64) {
    fs::File::options().write(true).open(path).unwrap().set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(seconds)).unwrap();
}

#[test]
fn folders_side_by_side() {
    let p = Place::new("sync");
    for (name, text, time) in [
        ("l/same", "1", 1000),
        ("r/same", "1", 1002),
        ("l/new", "12", 2000),
        ("r/new", "1", 1000),
        ("l/old", "1", 1000),
        ("r/old", "1", 1010),
        ("l/file10", "", 1),
        ("l/file9", "", 1),
        ("r/Only", "x", 1),
        ("l/.hidden", "", 1),
    ] {
        set_time(&p.write(name, text), time);
    }
    p.write("l/both/a", "");
    p.write("r/both/b", "");
    p.write("r/folder/b", "");
    std::os::unix::fs::symlink("same", p.0.join("l/link")).unwrap();
    // A link and a file of the same name have nothing to do with each other
    std::os::unix::fs::symlink("same", p.0.join("l/mix")).unwrap();
    p.write("r/mix", "");
    let look = |l: &str, r: &str, hidden| twins::differences(&p.0.join(l), &p.0.join(r), hidden, None, &Cancel::default());
    let all = look("l", "r", true).unwrap();
    assert!(all.hidden == 0 && all.list.iter().any(|d| d.name == ".hidden"));
    let found = look("l", "r", false).unwrap();
    assert_eq!((found.hidden, found.links), (1, 2));
    let list = &found.list;
    let short: Vec<_> = list.iter().map(|d| format!("{}{}{}", if d.to_right { ">" } else { "<" }, d.name, if d.replaces() { "!" } else { "" })).collect();
    assert_eq!(short, [">both", ">file9", ">file10", "<folder", ">new!", "<old!", "<Only"]);
    assert_eq!(list[0].reason, Reason::Inside(2));
    let list = &list[1..];
    assert!(list[2].size.is_none() && list[2].source.from == p.0.join("r/folder") && list[2].source.to == p.0.join("l/folder"));
    assert!(look("l", "nothing", false).is_err());
}

#[test]
fn folders_are_compared_to_the_bottom() {
    let p = Place::new("deep");
    let look = |hidden, until| twins::differences(&p.0.join("l"), &p.0.join("r"), hidden, until, &Cancel::default()).unwrap();
    let reasons = |found: &twins::Differences| found.list.iter().map(|d| (d.name.clone(), d.reason)).collect::<Vec<_>>();
    for side in ["l", "r"] {
        for name in ["one/two/three/same", ".git/config", "closed/file", "size"] {
            set_time(&p.write(&format!("{side}/{name}"), "1"), 1000);
        }
    }
    let found = look(false, None);
    assert!(found.list.is_empty() && found.hidden + found.links == 0);

    // Three levels down: a file missing, one of another size, a whole folder that counts as one, a file against a folder
    p.write("l/one/two/three/more", "");
    set_time(&p.write("r/one/two/three/same", "22"), 1000);
    p.write("r/one/two/new/a", "");
    p.write("r/one/two/new/b", "");
    p.write("l/one/mix", "");
    p.write("r/one/mix/a", "");
    p.write("r/.git/index", "");
    p.write("r/one/.hidden", "");
    p.write("l/mix", "");
    p.write("r/mix/a", "");
    // One date and two sizes: nobody knows which file is good
    set_time(&p.write("r/size", "22"), 1001);
    // A way back up must not end in a loop
    std::os::unix::fs::symlink("../..", p.0.join("l/one/up")).unwrap();
    std::os::unix::fs::symlink("../..", p.0.join("r/one/up")).unwrap();
    let found = look(false, None);
    assert_eq!(reasons(&found), [("mix".into(), Reason::OtherKind), ("one".into(), Reason::Inside(4)), ("size".into(), Reason::SameDate)]);
    assert_eq!((found.hidden, found.links), (2, 1));
    assert_eq!(found.list.iter().map(|d| d.can_be_copied()).collect::<Vec<_>>(), [false, false, true]);
    let found = look(true, None);
    assert_eq!(reasons(&found)[0], (".git".into(), Reason::Inside(1)));
    assert_eq!(found.hidden, 0);

    // What there was no time for makes no row
    let found = look(false, Some(std::time::Instant::now() - std::time::Duration::from_secs(1)));
    assert!(found.is_late && found.list.len() == 2);
    let cancel = Cancel::default();
    cancel.cancel();
    assert!(twins::differences(&p.0.join("l"), &p.0.join("r"), false, None, &cancel).is_err());
}

#[test]
fn folders_that_cannot_be_read_are_named() {
    use std::os::unix::fs::PermissionsExt;
    let p = Place::new("closed");
    p.write("l/closed/a", "");
    p.write("r/closed/a", "");
    let closed = p.0.join("r/closed");
    std::fs::set_permissions(&closed, std::fs::Permissions::from_mode(0)).unwrap();
    // The administrator can read everything
    let can_read = std::fs::read_dir(&closed).is_ok();
    let found = twins::differences(&p.0.join("l"), &p.0.join("r"), false, None, &Cancel::default()).unwrap();
    std::fs::set_permissions(&closed, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert!(can_read || found.list.len() == 1 && found.list[0].reason == Reason::Unread);
}

#[test]
fn files_from_many_folders_go_folder_by_folder() {
    let mut paths = ["/a/b2/x", "/a/b10/x", "/a/z", "/a/b2/c/a", "/a/file10", "/a/file9", "/a/b2/y"].map(std::path::Path::new);
    paths.sort_by_cached_key(|p| margib_core::names::path_key(p));
    assert_eq!(paths.map(|p| p.to_str().unwrap()), ["/a/file9", "/a/file10", "/a/z", "/a/b2/x", "/a/b2/y", "/a/b2/c/a", "/a/b10/x"]);
}

#[test]
fn same_contents() {
    let p = Place::new("twins");
    for (name, text) in [
        ("l/a", "same text"),
        ("l/b", "other one"),
        ("r/c", "same text"),
        ("r/d", "x"),
        ("l/big1", "large text here"),
        ("r/big2", "large text here"),
        ("l/empty", ""),
        ("r/empty", ""),
    ] {
        p.write(name, text);
    }
    fs::hard_link(p.0.join("l/b"), p.0.join("l/b2")).unwrap();
    std::os::unix::fs::symlink("a", p.0.join("l/link")).unwrap();
    let no = Cancel::default();
    let folders = ["l", "r"].map(|f| Folder::read(&p.0.join(f), false, &no));
    let names = |list: &[&Folder]| -> Vec<Vec<String>> {
        let groups = twins::same_files(list, &no).unwrap();
        groups.iter().map(|g| g.iter().map(|t| t.path.file_name().unwrap().to_string_lossy().into_owned()).collect()).collect()
    };
    assert_eq!(names(&[&folders[0], &folders[1]]), [["big1", "big2"], ["a", "c"]]);
    // Both panels in one folder: a file is not its own copy
    assert!(names(&[&folders[0], &folders[0]]).is_empty());
}

#[test]
fn photos_tell_about_the_camera() {
    let p = Place::new("exif");
    // A TIFF directory made by hand: camera, model, and a directory of a photo with an exposure of 1/250 s, f/2.8, ISO 200
    let mut tiff = b"MM\0*\0\0\0\x08".to_vec();
    let entry = |id: u16, kind: u16, count: u32, value: u32| [&id.to_be_bytes()[..], &kind.to_be_bytes(), &count.to_be_bytes(), &value.to_be_bytes()].concat();
    tiff.extend(4u16.to_be_bytes());
    tiff.extend(entry(0x010F, 2, 6, 100));
    tiff.extend(entry(0x0110, 2, 4, u32::from_be_bytes(*b"X1\0\0")));
    tiff.extend(entry(0x8769, 4, 1, 120));
    tiff.extend(entry(0x8825, 4, 1, 240));
    tiff.resize(100, 0);
    tiff.extend(b"Kamera\0");
    tiff.resize(120, 0);
    tiff.extend(5u16.to_be_bytes());
    tiff.extend(entry(0x9003, 2, 20, 216));
    tiff.extend(entry(0x829A, 5, 1, 200));
    tiff.extend(entry(0x829D, 5, 1, 208));
    tiff.extend(entry(0x8827, 3, 1, 200 << 16));
    tiff.extend(entry(0x920A, 5, 1, 90_000)); // points outside
    tiff.resize(200, 0);
    [1u32, 250, 28, 10].iter().for_each(|n| tiff.extend(n.to_be_bytes()));
    tiff.extend(b"2026:07:14 12:30:00\0");
    tiff.resize(240, 0);
    tiff.extend(4u16.to_be_bytes());
    tiff.extend(entry(1, 2, 2, u32::from_be_bytes(*b"N\0\0\0")));
    tiff.extend(entry(2, 5, 3, 300));
    tiff.extend(entry(3, 2, 2, u32::from_be_bytes(*b"W\0\0\0")));
    tiff.extend(entry(4, 5, 3, 324));
    tiff.resize(300, 0);
    [52u32, 1, 30, 1, 0, 1, 21, 1, 0, 1, 36, 1].iter().for_each(|n| tiff.extend(n.to_be_bytes()));
    let mut jpeg = fs::read(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/data/dot.jpg")).unwrap();
    let mut part = b"\xff\xe1".to_vec();
    part.extend((tiff.len() as u16 + 8).to_be_bytes());
    part.extend(b"Exif\0\0");
    part.extend(&tiff);
    jpeg.splice(2..2, part);
    let photo = metadata::photo(&p.write("photo.jpg", &jpeg)).unwrap();
    let list = photo.rows;
    let has = |name: &str, value: &str| assert!(list.iter().any(|(n, v)| n == name && v == value), "{name}: {list:?}");
    assert_eq!((photo.size, photo.format.as_str()), ((3, 2), "JPEG"));
    assert_eq!(photo.taken, "2026-07-14 12:30:00");
    has("Camera make", "Kamera");
    has("Camera model", "X1");
    has("Exposure", "1/250 s");
    has("Aperture", "f/2.8");
    has("ISO", "200");
    has("Date taken", "2026-07-14 12:30:00");
    assert_eq!(photo.place.map(metadata::place_text).unwrap(), "52.500000, -21.010000");
    assert!(!list.iter().any(|(n, _)| n == "Focal length"));
    // Damaged anywhere, it still must not end the program
    for at in (0..jpeg.len()).step_by(3) {
        let mut hurt = jpeg.clone();
        hurt[at] = 0xff;
        let _ = metadata::photo(&p.write("hurt.jpg", &hurt));
        let _ = metadata::photo(&p.write("hurt.jpg", &jpeg[..at]));
    }
    assert!(metadata::photo(&p.write("a.txt", "abc")).is_none());
    let mut told = jpeg.clone();
    told.extend(b"<x><dc:subject><rdf:Bag><rdf:li>Sea</rdf:li>\n<rdf:li>Sun &amp; sand</rdf:li></rdf:Bag></dc:subject></x>");
    let words = metadata::photo(&p.write("told.jpg", &told)).unwrap().rows;
    assert!(words.contains(&("Keywords".to_string(), "Sea, Sun & sand".to_string())), "{words:?}");
}

#[test]
fn list_of_files() {
    let p = Place::new("list");
    p.write("a \"b\".txt", "abc");
    p.write("c|d.md", "");
    p.write("folder/x", "");
    let folder = Folder::read(&p.0, false, &Cancel::default());
    let order = folder.order(Sort { by: By::Name, descending: false, folders_first: true });
    let made = |name: &str| {
        let to = p.0.join(name);
        export::write(&folder, &order, &to).unwrap();
        fs::read_to_string(to).unwrap()
    };
    let csv = made("list.csv");
    assert!(csv.contains("\"a \"\"b\"\".txt\",\"TXT\",3,") || csv.contains("\"a \"\"b\"\".txt\",\"txt\",3,"), "{csv}");
    assert_eq!(csv.lines().count(), 4);
    assert!(made("list.md").contains("| c\\|d.md |"));
    assert!(made("list.txt").lines().any(|l| l.ends_with("  a \"b\".txt")));
}

#[test]
fn words_that_differ_are_found() {
    let marked = |left: &str, right: &str| {
        words(left, right).map(|parts| {
            let of = |text: &str, parts: &[std::ops::Range<usize>]| parts.iter().map(|p| text[p.clone()].to_string()).collect::<Vec<_>>().join("|");
            (of(left, &parts[0]), of(right, &parts[1]))
        })
    };
    let both = |a: &str, b: &str| Some((a.to_string(), b.to_string()));
    assert_eq!(marked("<h1>Mój blog</h1>", "<h1>Blog Alex</h1>"), both("Mój blog", "Blog Alex"));
    assert_eq!(marked("let a = 1;", "let a = 12;"), both("1", "12"));
    assert_eq!(marked("a b c", "a b c d"), both("", " d"));
    assert_eq!(marked("wholly different", "Zażółć gęślą jaźń"), None);
    assert_eq!(marked("x", &"x".repeat(5000)), None);
}
