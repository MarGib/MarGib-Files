//! Patterns, going to places, new names and settings of Total Commander. The cases are shared with macOS and Windows.

use margib_core::goto::{Entry, Finder, Kind, View};
use margib_core::patterns::Patterns;
use margib_core::places::{self, Label};
use margib_core::sites::Site;
use margib_core::{Cancel, commander, copyto, store};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use tinyjson::JsonValue;

/// A value of the file with the cases. What is not there is null.
#[derive(Clone, Copy)]
struct Case<'a>(&'a JsonValue);

impl<'a> Case<'a> {
    fn get(self, key: &str) -> Case<'a> {
        Case(self.0.get::<HashMap<String, JsonValue>>().unwrap().get(key).unwrap_or(&JsonValue::Null))
    }
    fn list(self) -> Vec<Case<'a>> {
        self.0.get::<Vec<JsonValue>>().unwrap().iter().map(Case).collect()
    }
    fn maybe(self) -> Option<&'a str> {
        self.0.get::<String>().map(String::as_str)
    }
    fn text(self) -> &'a str {
        self.maybe().unwrap_or_else(|| panic!("{:?}", self.0))
    }
    fn number(self) -> Option<i64> {
        self.0.get::<f64>().map(|n| *n as i64)
    }
    fn texts(self) -> Option<Vec<&'a str>> {
        self.0.get::<Vec<JsonValue>>().map(|l| l.iter().map(|v| Case(v).text()).collect())
    }
}

fn cases() -> JsonValue {
    include_str!("data/comfort-cases.json").parse().unwrap()
}

fn each(all: &JsonValue, section: &str, check: impl Fn(Case)) {
    let list = Case(all).get(section).list();
    assert!(!list.is_empty());
    for case in list {
        println!("{section}: {}", case.get("why").text());
        check(case);
    }
}

const NOW: i64 = 1_800_000_000;

#[test]
fn patterns() {
    let all = cases();
    let files = Case(&all).get("files").list();
    each(&all, "patterns", |case| {
        let text = case.get("pattern").text();
        let patterns = if case.get("part").0.get() == Some(&true) { Ok(Patterns::filter(text, NOW)) } else { Patterns::new(text, NOW) };
        let fits = |p: Patterns| {
            let is_in = |f: &&Case| p.matches(f.get("name").text(), f.get("size").number(), f.get("age").number().map(|a| NOW - a));
            files.iter().filter(is_in).map(|f| f.get("name").text()).collect::<Vec<_>>()
        };
        assert_eq!(patterns.ok().map(fits), case.get("expect").texts());
    });
}

#[test]
fn going_to_places() {
    let all = cases();
    let entry = |case: &Case| {
        let kind = match case.get("kind").text() {
            "bookmark" => Kind::Bookmark,
            "tab" => Kind::Tab,
            "folder" => Kind::Folder,
            "server" => Kind::Server,
            "command" => Kind::Command,
            other => panic!("{other}"),
        };
        let mut entry = Entry::new(kind, case.get("name").text().into(), case.get("path").maybe().unwrap_or_default().into());
        entry.letter = case.get("letter").maybe().and_then(|l| l.chars().next());
        if let Some(days) = case.get("days").number() {
            let visit = places::Visit { path: PathBuf::new(), count: case.get("visits").number().unwrap() as u32, last: NOW - days * 86400 };
            entry.often = places::often(&visit, NOW);
            entry.last = visit.last;
        }
        entry
    };
    let finder = Finder::new(Case(&all).get("places").list().iter().map(entry).collect());
    each(&all, "goto", |case| {
        let names: Vec<_> = finder.find(case.get("text").text(), View::All).into_iter().map(|n| finder.entries[n].name.as_str()).collect();
        assert_eq!(names, case.get("expect").texts().unwrap());
    });
}

#[test]
fn completing_paths() {
    let all = cases();
    each(&all, "complete", |case| {
        let names = case.get("folders").texts().unwrap().iter().map(|n| n.to_string()).collect();
        let (text, names) = places::agree(case.get("typed").text(), names);
        let expect = case.get("expect").list();
        assert_eq!((text.as_str(), names.iter().map(String::as_str).collect()), (expect[0].text(), expect[1].texts().unwrap()));
    });
}

#[test]
fn new_names() {
    let all = cases();
    each(&all, "names", |case| {
        let files: Vec<_> = case.get("names").texts().unwrap().into_iter().map(|n| (n, false)).collect();
        let names = copyto::new_names(case.get("template").text(), &files);
        assert_eq!(names.as_ref().map(|n| n.iter().map(String::as_str).collect()), case.get("expect").texts());
    });
}

#[test]
fn settings_of_total_commander() {
    let all = cases();
    each(&all, "encoding", |case| {
        let hex = case.get("hex").text();
        let bytes: Vec<u8> = (0..hex.len()).step_by(2).map(|n| u8::from_str_radix(&hex[n..n + 2], 16).unwrap()).collect();
        assert_eq!(commander::text_of(&bytes, &case.get("page").text().to_uppercase()).replace("\r\n", "\n"), case.get("expect").text());
    });
    let same_file = |case: Case, section: &str| {
        let other = commander::redirect(case.get("ini").text(), section);
        assert_eq!(other.as_deref(), case.get("expect").get("redirect").maybe());
        other.is_none()
    };
    each(&all, "bookmarks", |case| {
        if !same_file(case, "dirmenu") {
            return;
        }
        let variables: Vec<_> = case.get("environment").0.get::<HashMap<String, JsonValue>>().into_iter().flatten().map(|(k, v)| (k.as_str(), Case(v).text())).collect();
        let (taken, skipped) = commander::favourites(case.get("ini").text(), &variables);
        let expect: Vec<_> = case.get("expect").get("taken").list().iter().map(|t| (t.get("name").text(), t.get("path").text(), t.get("letter").text().chars().next())).collect();
        assert_eq!(taken.iter().map(|t| (t.name.as_str(), t.path.as_str(), t.letter)).collect::<Vec<_>>(), expect);
        assert_eq!(skipped, case.get("expect").get("skipped").texts().unwrap());
    });
    each(&all, "servers", |case| {
        if !same_file(case, "connections") {
            return;
        }
        // The active mode is a matter of the system here
        let site = |s: &Case| Site {
            name: s.get("name").text().into(),
            protocol: s.get("protocol").text().to_uppercase(),
            host: s.get("host").text().into(),
            port: s.get("port").number().unwrap() as u16,
            user: s.get("user").text().into(),
            folder: s.get("folder").text().into(),
            keeps_password: false,
        };
        let taken = commander::servers(case.get("ini").text());
        assert_eq!(taken, case.get("expect").get("taken").list().iter().map(site).collect::<Vec<_>>());
        let mut sites = taken.clone();
        assert_eq!(commander::add_servers(&mut sites, taken), 0, "a second time nothing is added");
    });
}

#[test]
fn servers_with_the_same_name() {
    let text = "[connections]\n1=A\n[A]\nhost=x.example.com\npassword=AA00BB\ndirectory=www\n";
    let mut sites = vec![Site { name: "A".into(), ..Default::default() }, Site { name: "A (2)".into(), ..Default::default() }];
    assert_eq!(commander::add_servers(&mut sites, commander::servers(text)), 1);
    assert_eq!((sites[2].name.as_str(), sites[2].uri().as_str()), ("A (3)", "ftp://x.example.com/www"));
    assert!(!format!("{:?}", commander::servers(text)).contains("AA00"));
}

/// The only test here that uses files.
#[test]
fn files_of_the_program() {
    let base = std::env::temp_dir().join(format!("margib-comfort-{}", std::process::id()));
    // SAFETY: no other test of this file asks for a folder of the user
    #[allow(unsafe_code)]
    unsafe {
        std::env::set_var("HOME", &base);
        std::env::set_var("XDG_CONFIG_HOME", base.join("config"));
    }
    let folder = |path: &str| {
        fs::create_dir_all(base.join(path)).unwrap();
        base.join(path)
    };

    // Visits
    let (a, b) = (folder("Zdjęcia/a\tb"), folder("Zdjęcia/Ślub"));
    for (path, now) in [(&a, 10), (&b, 20), (&a, 30)] {
        places::visit(path, now);
    }
    places::visit(Path::new("/x\ny"), 40);
    places::save();
    store::finish();
    let file = store::config_path("places.ini");
    assert_eq!(fs::read_to_string(&file).unwrap(), format!("30\t2\t{}\n20\t1\t{}\n", a.display(), b.display()));
    assert_eq!(std::os::unix::fs::PermissionsExt::mode(&fs::metadata(&file).unwrap().permissions()) & 0o777, 0o600);
    places::forget(&a);
    assert_eq!(places::visits().len(), 1);
    for n in 0..300 {
        places::visit(Path::new(&format!("/{n}")), n);
    }
    assert_eq!((places::visits().len(), places::visits()[0].path.to_str()), (200, Some("/299")));
    places::forget_all();
    places::save();
    store::finish();
    assert!(!file.exists() && places::visits().is_empty());

    // Names of bookmarks
    store::toggle_bookmark(&a);
    store::toggle_bookmark(&b);
    store::finish();
    let before = fs::read(store::config_path("bookmarks.ini")).unwrap();
    let label = |path: &Path, name: &str, letter| Label { path: path.into(), name: name.into(), letter };
    places::set_labels(vec![label(&b, "Nasz ślub", Some('ś')), label(Path::new("/none"), "x", None)]);
    assert_eq!(places::labels(), [label(&b, "Nasz ślub", Some('Ś'))], "only bookmarks have names");
    store::toggle_bookmark(&folder("c"));
    places::set_labels(vec![label(&folder("c"), "", Some('Ś'))]);
    assert_eq!(places::labels(), [label(&b, "Nasz ślub", None), label(&folder("c"), "", Some('Ś'))], "the letter moves over");
    assert!(fs::read(store::config_path("bookmarks.ini")).unwrap().starts_with(&before), "older versions still read them");

    // Paths
    let complete = |text: &str| places::complete(text, &places::full_path(places::folder_part(text), &base), &Cancel::default()).unwrap();
    fs::write(base.join("Zdjęcia/Ślady.txt"), "").unwrap();
    std::os::unix::fs::symlink(&b, base.join("Zdjęcia/Śl")).unwrap();
    assert_eq!(complete("zdj"), ("Zdjęcia/".into(), vec!["Zdjęcia".into()]));
    assert_eq!(complete("~/Zdjęcia/ś"), ("~/Zdjęcia/Śl".into(), vec!["Śl".into(), "Ślub".into()]));
    assert_eq!(complete("~").0, "~/");
    assert!(places::complete("none/x", &base.join("none"), &Cancel::default()).is_err());
    assert_eq!(places::full_path("~/a/", &a), base.join("a"));
    assert_eq!(places::full_path("./x/", Path::new("/y")).to_str(), Some("/y/x"));

    // What a copy needs
    let target = base.join("c/new/deep");
    assert_eq!(copyto::missing_folders(&target), [base.join("c/new"), target.clone()]);
    fs::write(b.join("a.jpg"), "12345").unwrap();
    fs::write(b.join("a.txt"), "1").unwrap();
    let measure = |only: &str| copyto::measure(std::slice::from_ref(&base.join("Zdjęcia")), &Patterns::new(only, NOW).unwrap(), &Cancel::default()).unwrap();
    assert_eq!((measure(""), measure("*.jpg")), ((4, 6), (1, 5)));

    // Disks of Windows that are attached
    let disks = [folder("disk1"), folder("disk2")];
    let photos = folder("disk1/Praca/Foto");
    assert_eq!(commander::attached(r"D:\Praca\Foto", &disks), Some(photos));
    folder("disk2/Praca/Foto");
    assert_eq!(commander::attached(r"D:\Praca\Foto", &disks), None, "it is not clear which one");
    assert_eq!(commander::attached(r"D:\", &disks), None);

    let settings = base.join("wincmd.ini");
    fs::write(&settings, b"[DirMenu]\nmenu1=Zdj\xeacia\ncmd1=cd D:\\Foto\n").unwrap();
    let text = commander::text_of(&commander::read(&settings).unwrap(), commander::page_of("pl"));
    assert_eq!(commander::favourites(&text, &[]).0[0].name, "Zdjęcia");
    fs::write(&settings, vec![b'x'; (4 << 20) + 1]).unwrap();
    assert!(commander::read(&settings).is_err());
    // The settings are written by a thread of their own
    store::finish();
    fs::remove_dir_all(&base).unwrap();
}

/// What runs with every key has to be ready long before the next picture of the screen, also in a slow build.
#[test]
fn ten_thousand_at_once() {
    let limit = Duration::from_millis(if cfg!(debug_assertions) { 120 } else { 16 });
    let names: Vec<String> = (0..10_000).map(|n| if n % 4 == 0 { format!("Zdjęcie {n}.jpg") } else { format!("IMG_{n}.JPG") }).collect();
    let timed = |what: &str, work: &dyn Fn() -> usize| {
        let best = (0..5).map(|_| {
            let start = Instant::now();
            std::hint::black_box(work());
            start.elapsed()
        });
        let best = best.min().unwrap();
        println!("{what}: {best:?}, {} found", work());
        assert!(best < limit, "{what}: {best:?}");
    };
    let filter = Patterns::filter("*.jpg; *.png; !kopia*; >1MB; <7d", NOW);
    timed("filter", &|| names.iter().filter(|n| filter.matches(n, Some(5 << 20), Some(NOW))).count());
    let finder = Finder::new(names.iter().map(|n| Entry::new(Kind::Folder, n.clone(), format!("/home/jan/Obrazy/Wakacje/{n}"))).collect());
    timed("go to, one letter", &|| finder.find("z", View::All).len());
    timed("go to, words", &|| finder.find("zdj 12 wak", View::All).len());
    let files: Vec<_> = names.iter().map(|n| (n.as_str(), false)).collect();
    timed("new names", &|| copyto::new_names("Lato [C] [N]", &files).unwrap().len());
    let fresh = copyto::new_names("Lato [C]", &files).unwrap();
    timed("wrong names", &|| copyto::problem(&fresh, true).is_none() as usize);
}
