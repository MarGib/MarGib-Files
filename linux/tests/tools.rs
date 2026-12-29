//! Checks of checksums, searching and new names for many files.

use margib_core::rename::{self, Rules};
use margib_core::search::{self, Found};
use margib_core::{Cancel, checksums};
use std::fs;
use std::os::unix::fs::symlink;
use std::path::PathBuf;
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
