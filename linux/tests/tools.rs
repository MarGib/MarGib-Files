//! Checks of archives, checksums, searching and new names for many files.

use margib_core::archive::{self, Archive};
use margib_core::rename::{self, Rules};
use margib_core::search::{self, Found};
use margib_core::{Cancel, checksums};
use std::collections::HashSet;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

struct Place(PathBuf);

impl Place {
    fn new(name: &str) -> Self {
        let at = std::env::temp_dir().join(format!("margib-tools-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        Place(at)
    }
    fn write(&self, name: &str, text: &str) -> PathBuf {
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

fn has(tool: &str) -> bool {
    std::process::Command::new(tool).arg("--version").output().is_ok()
}

#[test]
fn archive_keeps_files_links_and_rights() {
    let p = Place::new("zip");
    let long = "ąęśćż repeated text\n".repeat(40_000);
    p.write("in/Zdjęcia/łąka 1.txt", &long);
    p.write("in/Zdjęcia/pusty.txt", "");
    let script = p.write("in/run.sh", "#!/bin/sh\n");
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    fs::create_dir(p.0.join("in/empty")).unwrap();
    symlink("Zdjęcia/łąka 1.txt", p.0.join("in/link")).unwrap();
    fs::File::open(&script).unwrap().set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_700_000_000)).unwrap();

    let target = p.0.join("in/all.zip");
    // The archive grows inside of the packed folder and must not pack itself; a file listed twice comes once
    let skipped = archive::pack(&[p.0.join("in"), p.0.join("in/run.sh")], &target, &Cancel::default()).unwrap();
    assert!(skipped.is_empty(), "{skipped:?}");
    assert!(target.metadata().unwrap().len() < 20_000);
    let mut zip = Archive::open(&target).unwrap();
    let names: Vec<_> = zip.entries().into_iter().map(|e| e.name).collect();
    assert_eq!(names.len(), 7, "{names:?}");

    let out = p.0.join("out");
    assert!(zip.unpack(&out, None, &Cancel::default()).unwrap().skipped.is_empty());
    assert_eq!(fs::read_to_string(out.join("in/Zdjęcia/łąka 1.txt")).unwrap(), long);
    assert_eq!(fs::read_link(out.join("in/link")).unwrap(), Path::new("Zdjęcia/łąka 1.txt"));
    assert!(out.join("in/empty").is_dir());
    let info = out.join("in/run.sh").metadata().unwrap();
    assert_eq!((info.mode() & 0o777, info.mtime()), (0o755, 1_700_000_000));

    // One entry again, next to the file that is there already
    let one = zip.entries().iter().find(|e| e.name.ends_with("run.sh")).unwrap().index;
    let again = zip.unpack(&out, Some(&HashSet::from([one])), &Cancel::default()).unwrap();
    assert_eq!(again.made, HashSet::from([out.join("in/run (1).sh")]));
    let fresh = zip.unpack(&p.0.join("a/b"), None, &Cancel::default()).unwrap();
    assert_eq!(fresh.made, HashSet::from([p.0.join("a")]));
    assert!(out.join("in/run (1).sh").exists());
    if has("python3") {
        let ok = std::process::Command::new("python3").args(["-I", "-m", "zipfile", "-t"]).arg(&target).output().unwrap();
        assert!(ok.status.success());
    }
}

#[test]
fn archive_keeps_folders_of_equal_names() {
    let p = Place::new("names");
    let (a, b, c) = (p.write("a/x.txt", "1"), p.write("b/x.txt", "2"), p.write("b/y.txt", "3"));
    let target = p.0.join("t.zip");
    let watched = Cancel::default();
    archive::pack(&[a, b, c.clone()], &target, &watched).unwrap();
    assert_eq!(watched.percent(), Some(100));
    let watched = Cancel::default();
    archive::pack(&[p.0.join("a"), c], &p.0.join("t2.zip"), &watched).unwrap();
    assert_eq!(watched.percent(), Some(100));
    let names: Vec<_> = Archive::open(&target).unwrap().entries().into_iter().map(|e| e.name).collect();
    assert_eq!(names, ["a/x.txt", "b/x.txt", "y.txt"]);
}

/// Names from an old program for Windows: Polish letters in code page 852, one name in Unicode that is not marked.
#[test]
fn archive_without_unicode_shows_its_letters() {
    margib_core::text::set_language("pl");
    let p = Place::new("old");
    let mut zip = zip::ZipWriter::new(std::io::Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default().system(zip::System::Dos);
    for name in ["za1234.txt", "zdj56cia/7lub.txt", "89.txt"] {
        zip.start_file(name, options).unwrap();
        zip.write_all(b"text").unwrap();
    }
    let mut bytes = zip.finish().unwrap().into_inner();
    for (plain, raw) in [(&b"za1234"[..], &b"za\xbe\xa2\x88\x86"[..]), (b"zdj56cia/7lub", b"zdj\xa9\x5fcia\\\x98lub"), (b"89.txt", "ł.txt".as_bytes())] {
        let places: Vec<_> = (0..bytes.len() - plain.len()).filter(|at| bytes[*at..].starts_with(plain)).collect();
        assert_eq!(places.len(), 2);
        places.into_iter().for_each(|at| bytes[at..at + raw.len()].copy_from_slice(raw));
    }
    let path = p.0.join("old.zip");
    fs::write(&path, bytes).unwrap();
    let mut zip = Archive::open(&path).unwrap();
    let mut names: Vec<_> = zip.entries().into_iter().map(|e| e.name).collect();
    names.sort();
    assert_eq!(names, ["zażółć.txt", "zdję_cia/ślub.txt", "ł.txt"]);
    let out = p.0.join("out");
    assert!(zip.unpack(&out, None, &Cancel::default()).unwrap().skipped.is_empty());
    assert!(names.iter().all(|n| fs::read(out.join(n)).unwrap() == b"text"));
}

#[test]
fn harmful_archive_stays_in_its_folder() {
    let p = Place::new("bad");
    let options = zip::write::SimpleFileOptions::default();
    let mut zip = zip::ZipWriter::new(fs::File::create(p.0.join("bad.zip")).unwrap());
    for name in ["../out.txt", "/abs.txt", "fine.txt", "way/file.txt"] {
        zip.start_file(name, options).unwrap();
        zip.write_all(b"text").unwrap();
    }
    zip.add_symlink("way2", "../..", options).unwrap();
    zip.add_symlink("way3", "/etc", options).unwrap();
    zip.start_file("way2/file.txt", options).unwrap();
    zip.finish().unwrap();
    let skipped = Archive::open(&p.0.join("bad.zip")).unwrap().unpack(&p.0.join("out"), None, &Cancel::default()).unwrap().skipped;
    assert_eq!(skipped.len(), 3, "{skipped:?}");
    assert!(!p.0.join("out.txt").exists());
    assert!(p.0.join("out/abs.txt").exists() && p.0.join("out/fine.txt").exists());
    assert!(!p.0.join("out/way3").exists() && p.0.join("out/way2").is_dir() && !p.0.join("out/way2").is_symlink());

    assert!(Archive::open(&p.write("no.zip", "not an archive")).is_err());
    let cancel = Cancel::default();
    cancel.cancel();
    assert!(archive::pack(&[p.0.join("out")], &p.0.join("c.zip"), &cancel).is_err());
    assert!(fs::read_dir(&p.0).unwrap().flatten().all(|e| !e.file_name().to_string_lossy().starts_with("c.zip")));
}

#[test]
fn checksums_are_right() {
    let p = Place::new("sums");
    let abc = p.write("abc.txt", "abc");
    let (sha, md5) = checksums::both(&abc, &Cancel::default()).unwrap();
    assert_eq!(sha, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    assert_eq!(md5, "900150983cd24fb0d6963f7d28e17f72");
    p.write("a\\b\nc", "odd");
    p.write("łódź.txt", "1");
    let list = p.0.join("checksums.sha256");
    assert_eq!(checksums::create_list(&p.0, &list, &Cancel::default()).unwrap(), 3);
    let tool = std::process::Command::new("sha256sum").arg("-c").arg(&list).current_dir(&p.0).output().unwrap();
    assert!(tool.status.success(), "{}", String::from_utf8_lossy(&tool.stderr));
    assert_eq!(checksums::verify_list(&list, &Cancel::default()).unwrap().correct, 3);
    p.write("abc.txt", "abd");
    fs::remove_file(p.0.join("łódź.txt")).unwrap();
    let verdict = checksums::verify_list(&list, &Cancel::default()).unwrap();
    assert_eq!((verdict.correct, verdict.changed, verdict.missing), (1, vec!["abc.txt".into()], vec!["łódź.txt".into()]));
    // The form that Windows writes
    let windows = p.write("w.sha256", &format!("\u{feff}{}  abc.txt\r\n", "00".repeat(32)));
    assert_eq!(checksums::verify_list(&windows, &Cancel::default()).unwrap().changed.len(), 1);
    assert!(checksums::verify_list(&abc, &Cancel::default()).is_err());
}

#[test]
fn search_finds_names_and_texts() {
    let p = Place::new("search");
    p.write("a/Raport 2026.txt", "Zażółć gęślą JAŹŃ");
    p.write("a/b/c/raport.pdf", "x");
    p.write("a/b/photo.JPG", &"x".repeat(3000));
    p.write(".hidden/raport.md", "Hello World");
    fs::write(p.0.join("old.txt"), b"za\xbf\xf3\xb3\xe6").unwrap(); // Windows-1250
    symlink(&p.0, p.0.join("a/loop")).unwrap();
    let find = |name: &str, text: &str| {
        let found: Mutex<Vec<Found>> = Mutex::default();
        search::find(&p.0, name, text, &Cancel::default(), &found);
        let mut names: Vec<_> = found.lock().unwrap().iter().map(|f| f.path.to_string_lossy().into_owned()).collect();
        names.sort();
        names
    };
    assert_eq!(find("RAPORT", ""), [".hidden/raport.md", "a/Raport 2026.txt", "a/b/c/raport.pdf"]);
    assert_eq!(find("*.jpg", ""), ["a/b/photo.JPG"]);
    assert_eq!(find(">2KB", ""), ["a/b/photo.JPG"]);
    assert_eq!(find("", "gęślą jaźń"), ["a/Raport 2026.txt"]);
    assert_eq!(find("", "zażółć"), ["a/Raport 2026.txt", "old.txt"]);
    assert_eq!(find("*.md", "world"), [".hidden/raport.md"]);
    assert_eq!(find("b", ""), ["a/b"]);
}

#[test]
fn many_files_get_names() {
    let p = Place::new("many");
    let list: Vec<_> = ["a.txt", "b.txt", "zażółć.tar.gz"].iter().map(|n| (p.write(n, n), false)).collect();
    let rules = |find: &str, replace: &str, prefix: &str, plain_letters| Rules { find: find.into(), replace: replace.into(), prefix: prefix.into(), plain_letters };
    let names = |rules: &Rules| rename::plan(&list, rules).into_iter().map(|r| r.name).collect::<Vec<_>>();
    assert_eq!(names(&rules("", "", "Trip_[C]_", true)), ["Trip_01_a.txt", "Trip_02_b.txt", "Trip_03_zazolc.tar.gz"]);
    assert!(rename::problem(&rename::plan(&list, &rules("a", "b", "", false))).is_some_and(|p| p.contains("b.txt")) || names(&rules("a", "b", "", false))[0] == "b.txt");
    assert!(rename::problem(&rename::plan(&list, &rules("a", "x/y", "", false))).is_some());

    // Two files that swap their names
    // Capital and small letters are the same, also those that take another number of bytes
    let one = |name: &str, find: &str, to: &str| rename::plan(&[(name.into(), false)], &rules(find, to, "", false))[0].name.clone();
    assert_eq!(one("/x/IMG_1 img_2.IMG", "img_", "Rome "), "Rome 1 Rome 2.IMG");
    assert_eq!(one("/x/ŁÓDŹ łódź.txt", "łódź", "x"), "x x.txt");
    assert_eq!(one("/x/aab.txt", "ab", ""), "a.txt");
    assert_eq!(one("/x/İx.txt", "i", "y"), "İx.txt");
    let mut plan = rename::plan(&list[..2], &Rules::default());
    (plan[0].name, plan[1].name) = ("b.txt".into(), "a.txt".into());
    assert_eq!(rename::problem(&plan), None);
    assert_eq!(rename::run(&plan), (2, Vec::new()));
    assert_eq!(fs::read_to_string(p.0.join("a.txt")).unwrap(), "b.txt");
}
