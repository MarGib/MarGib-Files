//! Checks of the work on files, on folders made for each test.

use margib_core::book::draw::PAPERS;
use margib_core::conflicts::{Answer, Decision};
use margib_core::folder::{By, Compared, Folder, Sort, compare, kind_of, mode_text};
use margib_core::history::{self, Direction, Step};
use margib_core::names::*;
use margib_core::patterns::Patterns;
use margib_core::theme::{self, Color, Kind, Theme};
use margib_core::transfer::{Choice, Job, Source};
use margib_core::{Cancel, files, sizes, textfile, trash, unsent};
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, Once};

/// Undo is one list for the whole program, so tests that use files go one after another.
static ORDER: Mutex<()> = Mutex::new(());

struct Place {
    at: PathBuf,
    _order: MutexGuard<'static, ()>,
}

fn place(name: &str) -> Place {
    static HOME: Once = Once::new();
    let order = ORDER.lock().unwrap_or_else(|e| e.into_inner());
    let base = std::env::temp_dir().join(format!("margib-test-{}", std::process::id()));
    HOME.call_once(|| {
        // SAFETY: the first thing that any test does, before a second thread could read the environment
        #[allow(unsafe_code)]
        unsafe {
            std::env::set_var("HOME", &base);
            std::env::set_var("XDG_DATA_HOME", base.join("data"));
            std::env::set_var("XDG_CONFIG_HOME", base.join("config"));
        }
    });
    let at = base.join(name);
    let _ = fs::remove_dir_all(&at);
    fs::create_dir_all(&at).unwrap();
    Place { at, _order: order }
}

impl Place {
    fn path(&self, name: &str) -> PathBuf {
        self.at.join(name)
    }
    fn write(&self, name: &str, text: &str) -> PathBuf {
        let path = self.path(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, text).unwrap();
        path
    }
    fn read(&self, name: &str) -> String {
        fs::read_to_string(self.path(name)).unwrap_or_else(|e| format!("{name}: {e}"))
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.at);
    }
}

fn names(folder: &Folder, by: By, descending: bool) -> Vec<String> {
    folder.order(Sort { by, descending, folders_first: true }).iter().map(|i| folder.name(&folder.items[*i as usize]).into_owned()).collect()
}

fn transfer(from: &[PathBuf], target: &Path, moves: bool, choice: Choice) -> Vec<String> {
    let sources = from.iter().map(|f| Source { from: f.clone(), to: target.join(f.file_name().unwrap()) }).collect();
    Job::new(sources, target, moves, Some(Box::new(move |_| choice.into()))).run()
}

fn key(name: &str) -> Vec<u8> {
    let mut key = Vec::new();
    sort_key(name, &mut key);
    key
}

#[test]
fn names_sort_like_people_expect() {
    let sorted = ["1.txt", "02.txt", "2a.txt", "10.txt", "a", "A2", "a10", "ab", "ą", "b", "łoś", "lz", "z", "żaba"];
    for pair in ["1.txt", "2a.txt", "10.txt", "a", "a2", "a10", "ab", "ą", "b", "z", "żaba"].windows(2) {
        assert!(key(pair[0]) < key(pair[1]), "{pair:?}");
    }
    assert!(sorted.iter().all(|n| !key(n).is_empty()));
    assert_eq!(key("ABC"), key("abc"));
}

#[test]
fn sizes_and_names_are_written_well() {
    assert_eq!(size_text(999), "999 B");
    assert_eq!(size_text(348_672), "340.5 KB");
    assert_eq!(size_text(3 << 30), "3.00 GB");
    // The room on a disk: what is used has the unit of the whole disk
    let gb = 1 << 30;
    assert_eq!((space_text(390 * gb, None), space_text(1000 * gb, None), space_text(gb * 15 / 2, None)), ("390 GB".into(), "1.0 TB".into(), "7.5 GB".into()));
    assert_eq!((space_text(536 * gb, Some(926 * gb)), space_text(gb / 2, Some(2048 * gb))), ("536".into(), "0.0".into()));
    assert_eq!(grouped(1_234_567), "1\u{a0}234\u{a0}567");
    assert_eq!(duration_text(3723.4), "1:02:03");
    assert_eq!(split_name("a.tar.gz"), ("a", ".tar.gz"));
    assert_eq!(split_name(".bashrc"), (".bashrc", ""));
    assert_eq!(strip_diacritics("Zażółć gęślą jaźń, Їжак"), "Zazolc gesla jazn, Їжак");
    assert!(name_problem("a/b").is_some() && name_problem("..").is_some() && name_problem("ok").is_none());
}

#[test]
fn a_folder_is_read_and_sorted() {
    let p = place("read");
    for (name, text) in [("b2.txt", "22"), ("b10.txt", "4444"), ("a.zip", "1"), (".hidden", ""), ("Dir/inside.txt", "123456")] {
        p.write(name, text);
    }
    symlink("Dir", p.path("link")).unwrap();
    symlink("nowhere", p.path("broken")).unwrap();
    let folder = Folder::read(&p.at, false, &Cancel::default());
    assert!(folder.error.is_none());
    assert_eq!(names(&folder, By::Name, false), ["..", "Dir", "link", "a.zip", "b2.txt", "b10.txt", "broken"]);
    assert_eq!(names(&folder, By::Size, true)[..1], [".."]);
    assert_eq!(names(&folder, By::Name, true), ["..", "link", "Dir", "broken", "b10.txt", "b2.txt", "a.zip"]);
    let item = &folder.items[folder.find("a.zip".as_ref()).unwrap()];
    assert_eq!((item.kind, item.size(), folder.extension(item)), (Kind::Zip, 1, "zip"));
    assert_eq!(Folder::read(&p.at, true, &Cancel::default()).items.len(), 8);
    assert!(folder.same_as(&Folder::read(&p.at, false, &Cancel::default())));

    let flat = Folder::read_flat(&p.at, false, &Cancel::default());
    let inside = &flat.items[flat.find("Dir/inside.txt".as_ref()).unwrap()];
    assert_eq!(flat.path_of(inside), p.path("Dir/inside.txt"));

    assert!(Folder::read(&p.path("nothing"), false, &Cancel::default()).error.is_some());
    assert_eq!(sizes::of_tree(&p.at, &Cancel::default()).unwrap(), 13);
    assert_eq!(mode_text(0o4754), "rwsr-xr--");
    assert_eq!(kind_of(Path::new("x.MKV")), Kind::Video);
}

#[test]
fn copying_keeps_everything_and_can_be_undone() {
    let p = place("copy");
    let file = p.write("from/tree/deep/file.txt", "text");
    fs::set_permissions(&file, fs::Permissions::from_mode(0o640)).unwrap();
    symlink("deep/file.txt", p.path("from/tree/link")).unwrap();
    fs::create_dir(p.path("to")).unwrap();
    assert_eq!(transfer(&[p.path("from/tree")], &p.path("to"), false, Choice::Cancel), [""; 0]);
    let copy = p.path("to/tree/deep/file.txt");
    let (a, b) = (file.metadata().unwrap(), copy.metadata().unwrap());
    assert_eq!((p.read("to/tree/deep/file.txt").as_str(), b.mode() & 0o777, a.mtime_nsec()), ("text", 0o640, b.mtime_nsec()));
    assert_eq!(fs::read_link(p.path("to/tree/link")).unwrap(), Path::new("deep/file.txt"));
    assert!(history::run(Direction::Undo).1);
    assert!(!exists(&p.path("to/tree")) && exists(&file));
    assert!(history::run(Direction::Redo).1);
    assert_eq!(p.read("to/tree/deep/file.txt"), "text");
}

#[test]
fn conflicts_follow_the_choice() {
    let p = place("conflicts");
    let source = [p.write("from/a.txt", "new")];
    let to = p.path("to");
    let reset = || p.write("to/a.txt", "old");
    reset();
    transfer(&source, &to, false, Choice::Skip);
    assert_eq!(p.read("to/a.txt"), "old");
    transfer(&source, &to, false, Choice::KeepBoth);
    assert_eq!((p.read("to/a.txt"), p.read("to/a (1).txt")), ("old".into(), "new".into()));
    transfer(&source, &to, false, Choice::ReplaceOlder); // the target is newer
    assert_eq!(p.read("to/a.txt"), "old");
    transfer(&source, &to, false, Choice::Replace);
    assert_eq!(p.read("to/a.txt"), "new");
    history::run(Direction::Undo);
    assert_eq!(p.read("to/a.txt"), "old");
    transfer(&source, &to, true, Choice::Replace);
    assert!(!exists(&source[0]));
    history::run(Direction::Undo);
    assert_eq!((p.read("from/a.txt"), p.read("to/a.txt")), ("new".into(), "old".into()));
}

/// Give a folder on another disk with a Trash in `MARGIB_TEST_DISK`, as the disks of the system have none.
#[test]
fn replaced_files_come_back_with_undo() {
    let disk = std::env::var_os("MARGIB_TEST_DISK").map(PathBuf::from);
    for (moves, is_far) in [(false, false), (true, false), (false, true), (true, true)] {
        let p = place(&format!("back-{moves}-{is_far}"));
        let to = match (&disk, is_far) {
            (_, false) => p.path("to"),
            (Some(disk), _) => disk.join(format!("margib-back-{moves}-{}", std::process::id())),
            (None, _) => continue,
        };
        let sources = [p.write("from/a.txt", "new a"), p.write("from/tree/deep/b.txt", "new b"), p.path("from/tree")];
        fs::create_dir_all(to.join("tree/deep")).unwrap();
        for (name, text) in [("a.txt", "old a"), ("tree/deep/b.txt", "old b"), ("tree/own.txt", "own")] {
            fs::write(to.join(name), text).unwrap();
        }
        let there = |name: &str| fs::read_to_string(to.join(name)).unwrap();
        assert_eq!(transfer(&[sources[0].clone(), sources[2].clone()], &to, moves, Choice::Replace), [""; 0]);
        let new = |when: &str| {
            assert_eq!((there("a.txt"), there("tree/deep/b.txt"), there("tree/own.txt")), ("new a".into(), "new b".into(), "own".into()), "{when}, {moves}, {is_far}");
            assert_eq!(exists(&sources[0]) || exists(&sources[1]), !moves, "{when}, {moves}, {is_far}");
        };
        new("first");
        for _ in 0..2 {
            let (message, _) = history::run(Direction::Undo);
            assert_eq!((there("a.txt"), there("tree/deep/b.txt"), there("tree/own.txt")), ("old a".into(), "old b".into(), "own".into()), "{message}, {moves}, {is_far}");
            assert_eq!((p.read("from/a.txt"), p.read("from/tree/deep/b.txt")), ("new a".into(), "new b".into()), "{message}");
            history::run(Direction::Redo);
            new("again");
        }
        fs::remove_dir_all(&to).unwrap();
    }
}

#[test]
fn moving_merges_folders() {
    let p = place("move");
    p.write("from/d/1.txt", "1");
    p.write("from/d/sub/2.txt", "2");
    p.write("to/d/3.txt", "3");
    p.write("from/whole/x", "x");
    assert_eq!(transfer(&[p.path("from/d"), p.path("from/whole")], &p.path("to"), true, Choice::Replace), [""; 0]);
    assert_eq!((p.read("to/d/1.txt"), p.read("to/d/sub/2.txt"), p.read("to/d/3.txt")), ("1".into(), "2".into(), "3".into()));
    assert!(!exists(&p.path("from/d")) && !exists(&p.path("from/whole")));
    history::run(Direction::Undo);
    assert_eq!((p.read("from/d/sub/2.txt"), p.read("from/whole/x")), ("2".into(), "x".into()));
}

#[test]
fn a_file_never_replaces_itself() {
    use std::os::unix::fs::symlink;
    for moves in [true, false] {
        for hard in [true, false] {
            let place = place(&format!("itself-{moves}-{hard}"));
            let file = place.write("real/sub/file", "precious");
            if hard {
                std::fs::hard_link(&file, place.path("real/other")).unwrap();
            }
            symlink("real", place.path("door")).unwrap();
            symlink("real/sub/file", place.path("file")).unwrap();
            // The file through a link, the folder with it, and a link to the file itself
            for (from, to) in [("door/sub/file", "real/sub"), ("door/sub", "real"), ("real/sub/file", "door/sub"), ("file", "real/sub")] {
                transfer(&[place.path(from)], &place.path(to), moves, Choice::Replace);
                assert_eq!(place.read("real/sub/file"), "precious", "{from}, {moves}, {hard}");
                assert!(!file.is_symlink());
            }
            // A link to a folder where a folder has its name
            place.write("there/door/own", "own");
            assert_eq!(transfer(&[place.path("door")], &place.path("there"), moves, Choice::Replace), [""; 0]);
            assert_eq!((place.read("there/door/own"), place.read("real/sub/file")), ("own".into(), "precious".into()));
            assert_eq!(place.path("door").is_symlink(), !moves);
        }
    }
}

#[test]
fn a_folder_does_not_go_into_itself() {
    let p = place("itself");
    p.write("d/x", "x");
    fs::create_dir(p.path("d/in")).unwrap();
    assert_eq!(transfer(&[p.path("d")], &p.path("d/in"), true, Choice::Replace).len(), 1);
    assert_eq!(p.read("d/x"), "x");
    // A copy next to the original gets a free name
    transfer(&[p.path("d/x")], &p.path("d"), false, Choice::Replace);
    assert_eq!(p.read("d/x (1)"), "x");
}

#[test]
fn another_disk_gets_a_checked_copy() {
    let shm = Path::new("/dev/shm");
    let p = place("disks");
    if margib_core::disks::disk_of(shm) == margib_core::disks::disk_of(&p.at) {
        return;
    }
    let there = shm.join(format!("margib-test-{}", std::process::id()));
    fs::create_dir_all(&there).unwrap();
    let big = "0123456789".repeat(300_000);
    let file = p.write("big", &big);
    // A link goes without what it leads to
    p.write("far/file", "1");
    fs::create_dir_all(p.path("tree/inside")).unwrap();
    symlink("../../far", p.path("tree/inside/link")).unwrap();
    symlink(".", p.path("tree/round")).unwrap();
    let errors = transfer(&[file.clone(), p.path("tree")], &there, true, Choice::Replace);
    let copied = fs::read_to_string(there.join("big"));
    let gone = !exists(&file) && !exists(&p.path("tree"));
    let links = there.join("tree/inside/link").is_symlink() && there.join("tree/round").is_symlink();
    fs::remove_dir_all(&there).unwrap();
    assert!(links && p.read("far/file") == "1");
    assert!(errors.is_empty() && gone && copied.unwrap() == big, "{errors:?}");
}

#[test]
fn the_trash_gives_back() {
    let p = place("trash");
    let odd = p.write("ż ółć%.txt", "1");
    let first = trash::put(&odd).unwrap();
    p.write("ż ółć%.txt", "2");
    let second = trash::put(&odd).unwrap();
    assert!(first != second && !exists(&odd));
    let note = first.ancestors().nth(2).unwrap().join("info/ż ółć%.txt.trashinfo");
    let text = fs::read_to_string(&note).unwrap();
    assert!(text.contains("%C5%BC%20") && text.contains("%25.txt") && text.contains("DeletionDate=20"), "{text}");
    trash::restore(&first, &odd).unwrap();
    assert_eq!(p.read("ż ółć%.txt"), "1");
    assert!(!exists(&note) && trash::restore(&second, &odd).is_err());
}

#[test]
fn deleting_does_not_follow_links() {
    let p = place("delete");
    p.write("keep/x", "x");
    p.write("tree/a/b/c", "c");
    symlink(p.path("keep"), p.path("tree/a/link")).unwrap();
    files::delete(&p.path("tree"), &Cancel::default()).unwrap();
    assert!(!exists(&p.path("tree")) && p.read("keep/x") == "x");
    let cancel = Cancel::default();
    cancel.cancel();
    assert!(files::delete(&p.path("keep"), &cancel).is_err() && p.read("keep/x") == "x");
}

#[test]
fn a_new_file_can_be_undone() {
    let p = place("new");
    let path = p.path("n.txt");
    files::make_empty_file(&path).unwrap();
    history::record("New", vec![Step::created(path.clone(), false)]);
    history::run(Direction::Undo);
    assert!(!exists(&path));
    history::run(Direction::Redo);
    assert!(exists(&path) && files::make_empty_file(&path).is_err());
}

#[test]
fn a_failed_result_leaves_nothing() {
    let p = place("whole");
    let path = p.path("r");
    assert!(files::write_whole(&path, |_| margib_core::fail("Cancelled")).is_err());
    assert_eq!(fs::read_dir(&p.at).unwrap().count(), 0);
}

/// Ends the copying once, and does something before it goes on.
struct Break<'a> {
    at: i64,
    seen: Vec<i64>,
    meanwhile: Option<Box<dyn FnOnce() + 'a>>,
}

impl files::Watch for Break<'_> {
    fn progress(&mut self, done: i64) -> margib_core::Result<()> {
        self.seen.push(done);
        if done >= self.at && self.meanwhile.is_some() { margib_core::fail("Cancelled") } else { Ok(()) }
    }
    fn again(&mut self, why: margib_core::Error) -> margib_core::Result<()> {
        self.meanwhile.take().map(|act| act()).ok_or(why)
    }
}

#[test]
fn an_interrupted_copy_goes_on() {
    const MB: usize = 1 << 20;
    let p = place("again");
    let (from, to, part) = (p.path("big"), p.path("copy"), p.path("copy.mgpart"));
    let text: Vec<u8> = (0..40 * MB).map(|n| (n / 7 + n / 4099) as u8).collect();
    let newer: Vec<u8> = text.iter().map(|b| b ^ 1).collect();
    let copy = |meanwhile: Box<dyn FnOnce() + '_>| {
        fs::write(&from, &text).unwrap();
        let _ = fs::remove_file(&to);
        let mut watch = Break { at: 20 * MB as i64, seen: Vec::new(), meanwhile: Some(meanwhile) };
        files::copy_file(&from, &to, files::Copy::default(), &Cancel::default(), &mut watch).unwrap();
        assert!(fs::read(&to).unwrap() == fs::read(&from).unwrap() && !part.exists());
        watch.seen.windows(2).all(|w| w[0] < w[1])
    };
    assert!(copy(Box::new(|| {})), "goes on from where it ended");
    assert!(!copy(Box::new(|| fs::write(&from, &newer).unwrap())), "another file is copied from its beginning");
    let damage = || {
        let mut bytes = fs::read(&part).unwrap();
        let last = bytes.len() - 9;
        bytes[last] ^= 1;
        fs::write(&part, bytes).unwrap();
    };
    assert!(!copy(Box::new(damage)), "so is one whose copy is damaged");
    assert!(!copy(Box::new(|| fs::remove_file(&part).unwrap())), "or gone");
    // Without anybody who would connect again nothing is left behind
    let mut stop = |done: i64| if done > 0 { margib_core::fail("Cancelled") } else { Ok(()) };
    fs::remove_file(&to).unwrap();
    assert!(files::copy_file(&from, &to, files::Copy::default(), &Cancel::default(), &mut stop).is_err());
    assert!(!to.exists() && !part.exists());
}

#[test]
fn folders_are_compared() {
    let p = place("compare");
    p.write("l/same", "1");
    files::copy_file(&p.path("l/same"), &p.path("same"), files::Copy::default(), &Cancel::default(), &mut |_: i64| Ok(())).unwrap();
    fs::create_dir(p.path("r")).unwrap();
    fs::rename(p.path("same"), p.path("r/same")).unwrap();
    p.write("l/only", "1");
    p.write("l/differs", "1");
    p.write("r/differs", "22");
    let (l, r) = (Folder::read(&p.path("l"), false, &Cancel::default()), Folder::read(&p.path("r"), false, &Cancel::default()));
    let d = compare(&l, &r);
    assert_eq!((d.only_left, d.only_right, d.different), (1, 0, 1));
    assert_eq!(l.items[l.find("only".as_ref()).unwrap()].compared(), Compared::OnlyHere);
}

#[test]
fn every_text_is_readable_in_every_theme() {
    let mut bad = Vec::new();
    let of_programs = theme::GROUPS.iter().copied().flatten().filter(|id| **id != "system").map(|id| (*id, Theme::build(id)));
    let of_books = PAPERS.iter().map(|p| ("page", Theme::around([p.back, p.text, p.dim, p.link])));
    for (id, theme) in of_programs.chain(of_books) {
        assert_eq!(theme.id, id);
        let c = &theme.color;
        let mut check = |what: String, text: Color, on: Color, least: f64| {
            if text.contrast(on) < least {
                bad.push(format!("{id}: {what} {:.2}", text.contrast(on)));
            }
        };
        let grounds = [
            ("bg", c.bg),
            ("chrome", c.chrome),
            ("surface", c.surface),
            ("stripe", c.stripe),
            ("input", c.input),
            ("popup", c.popup),
            ("row_hover", c.row_hover),
            ("hover", c.hover),
        ];
        for (name, on) in grounds {
            for (what, color) in [("text", c.text), ("dim", c.dim), ("muted", c.muted), ("accent", c.accent), ("good", c.good), ("info", c.info), ("warn", c.warn), ("bad", c.bad)]
            {
                check(format!("{what} on {name}"), color, on, 4.5);
            }
        }
        check("selection".into(), c.selection_text, c.selection, 4.5);
        check("button".into(), c.button_text, c.button, 4.5);
        check("button_hover".into(), c.button_text, c.button_hover, 4.5);
        for on in [c.selection_idle, c.unique, c.newer, c.different] {
            check("text on marks".into(), c.text, on, 4.5);
            check("dim on marks".into(), c.dim, on, 4.5);
        }
        // Changes in Git and its history
        for (sign, color) in [("+", c.good), ("−", c.bad), ("a chosen commit", c.accent)] {
            check(format!("text on {sign}"), c.text, c.line(color), 4.5);
            check(format!("dim on {sign}"), c.dim, c.line(color), 4.5);
            check(format!("the sign on {sign}"), color, c.line(color), 4.5);
            check(format!("words on {sign}"), c.text, c.words(color), 4.5);
        }
        check("text on found".into(), c.text, c.found(), 4.5);
        for (what, color) in [("good", c.good), ("warn", c.warn), ("bad", c.bad), ("info", c.info)] {
            check(format!("{what} on a chosen commit"), color, c.line(c.accent), 4.5);
        }
        for n in 0..6 {
            for on in [c.bg, c.stripe, c.line(c.accent)] {
                check(format!("lane {n}"), theme.lane(n), on, 4.5);
            }
        }
        for kind in [Kind::Dir, Kind::Exe, Kind::Img, Kind::Pdf, Kind::Doc, Kind::Sheet, Kind::Zip, Kind::Audio, Kind::Video, Kind::Code, Kind::Link] {
            check(format!("{kind:?}"), theme.kind(kind), c.bg, 4.4);
        }
        for role in margib_core::syntax::ROLES {
            check(format!("{role:?} on bg"), theme.code(role), c.bg, 4.5);
            check(format!("{role:?} on the current line"), theme.code(role), c.stripe, 4.5);
            for (sign, color) in [("+", c.good), ("−", c.bad)] {
                check(format!("{role:?} on a line with {sign}"), theme.code(role), c.line(color), 4.5);
            }
        }
    }
    assert!(bad.is_empty(), "{}", bad.join("\n"));
}

#[test]
fn text_keeps_its_encoding_and_line_ends() {
    use margib_core::textfile::{Encoding, LineEnd, read, save};
    let place = place("text");

    let file = place.path("a.txt");
    for encoding in margib_core::textfile::ENCODINGS {
        for end in [LineEnd::Lf, LineEnd::CrLf] {
            save(&file, "Zażółć\ngęślą śźń\n", encoding, end).unwrap();
            let back = read(&file, 1 << 20, None).unwrap();
            assert_eq!((back.text.as_str(), back.encoding, back.line_end), ("Zażółć\ngęślą śźń\n", encoding, end));
        }
    }
    // The old text stays when the new one does not fit
    assert!(save(&file, "漢", Encoding::Iso8859_2, LineEnd::Lf).is_err());
    assert!(read(&file, 1 << 20, None).unwrap().text.starts_with("Zażółć"));
    // A character cut in half is left out, and permissions and links stay
    std::fs::write(&file, "aż").unwrap();
    let cut = read(&file, 2, None).unwrap();
    assert_eq!((cut.text.as_str(), cut.is_cut), ("a", true));
    std::fs::set_permissions(&file, PermissionsExt::from_mode(0o750)).unwrap();
    let link = place.path("link");
    symlink(&file, &link).unwrap();
    save(&link, "new", Encoding::Utf8, LineEnd::Lf).unwrap();
    assert!(link.is_symlink());
    assert_eq!(file.metadata().unwrap().permissions().mode() & 0o777, 0o750);
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "new");
    std::fs::write(&file, b"a\0b").unwrap();
    assert!(read(&file, 100, None).is_err());
}

#[test]
fn a_link_to_a_server_is_a_server() {
    use margib_core::disks::is_near;
    let p = place("links");
    p.write("folder/file", "1");
    let link = |target: &str, name: &str| std::os::unix::fs::symlink(target, p.at.join(name)).unwrap();
    link("folder", "near");
    link("/run/user/1000/gvfs/sftp:host=example.org", "server");
    link("server", "second");
    link("loop", "loop");
    assert!(is_near(&p.at.join("folder/file")) && is_near(&p.at.join("near/file")) && is_near(&p.at.join("near/../not there")));
    assert!(!is_near(&p.at.join("server/file")) && !is_near(&p.at.join("second")) && !is_near(&p.at.join("near/../second/file")));
    assert!(is_near(&p.at.join("loop")));
}

/// Two changes far from each other in a long text stay two small ones.
#[test]
fn long_texts_are_compared_well() {
    use margib_core::diff::{Kind, compare};
    let old: Vec<String> = (0..12_000).map(|n| if n % 3 == 0 { String::new() } else { format!("line {n}") }).collect();
    let mut new = old.clone();
    new.insert(1, "first".into());
    new.insert(11_000, "last".into());
    new.remove(6_000);
    let lines = |of: &[String]| compare(&old.iter().map(String::as_str).collect::<Vec<_>>(), &of.iter().map(String::as_str).collect::<Vec<_>>());
    let differ: Vec<_> = lines(&new).into_iter().filter(|r| r.kind != Kind::Same).map(|r| (r.kind, r.left, r.right)).collect();
    assert_eq!(differ.len(), 3, "{differ:?}");
}

#[test]
fn files_of_one_name_from_different_folders_all_stay() {
    for moves in [false, true] {
        for choice in [Choice::Replace, Choice::Skip, Choice::ReplaceOlder, Choice::KeepBoth] {
            let p = place("twice");
            for (folder, text) in [("a", "1"), ("b", "2"), ("c", "3")] {
                p.write(&format!("{folder}/x"), text);
                p.write(&format!("{folder}/y"), text);
            }
            // One of the names is taken before
            p.write("to/y", "old");
            let from: Vec<PathBuf> = ["a/x", "b/x", "c/x", "a/y", "b/y", "c/y"].iter().map(|f| p.path(f)).collect();
            assert_eq!(transfer(&from, &p.path("to"), moves, choice), [""; 0]);
            let mut texts: Vec<String> = fs::read_dir(p.path("to")).unwrap().map(|e| fs::read_to_string(e.unwrap().path()).unwrap()).collect();
            texts.sort();
            let mut wanted = vec!["1", "2", "3", "2", "3"];
            wanted.extend(match choice {
                Choice::Replace => vec!["1"],
                Choice::KeepBoth => vec!["1", "old"],
                // The first one gives way to the old file, as the user has said
                _ => vec!["old"],
            });
            if choice == Choice::ReplaceOlder {
                // Both files are of the same moment or the new one is younger
                texts.retain(|t| t != "old" && t != "1");
                wanted.retain(|t| *t != "old" && *t != "1");
            }
            wanted.sort_unstable();
            assert_eq!(texts, wanted, "{choice:?}, moves: {moves}");
            assert_eq!(p.read("to/x"), "1");
        }
    }
}

#[test]
fn folders_of_one_name_from_different_places_stay_apart() {
    for moves in [false, true] {
        for has_old in [false, true] {
            for choice in [Choice::Replace, Choice::Skip, Choice::KeepBoth] {
                let p = place("twice-folders");
                for (folder, text) in [("a", "1"), ("b", "2"), ("c", "3")] {
                    p.write(&format!("{folder}/D/x"), text);
                }
                fs::create_dir_all(p.path("to")).unwrap();
                if has_old {
                    p.write("to/D/x", "old");
                }
                let errors = transfer(&["a/D", "b/D", "c/D"].map(|f| p.path(f)), &p.path("to"), moves, choice);
                let about = format!("{choice:?}, moves: {moves}, old: {has_old}");
                assert_eq!(errors, [""; 0], "{about}");
                // Only the first one joins the folder that was there
                assert_eq!(p.read("to/D/x"), if has_old && choice != Choice::Replace { "old" } else { "1" }, "{about}");
                assert_eq!((p.read("to/D (1)/x"), p.read("to/D (2)/x")), ("2".into(), "3".into()), "{about}");
                if has_old && choice == Choice::KeepBoth {
                    assert_eq!(p.read("to/D/x (1)"), "1");
                }
                assert_eq!(p.path("b/D").exists(), !moves, "{about}");
            }
        }
    }
}

#[test]
fn packing_and_unpacking_can_be_undone() {
    let p = place("undo-zip");
    let file = p.write("in/a/b.txt", "text");
    let zip = p.path("in.zip");
    std::fs::write(&zip, "packed").unwrap();
    history::record("pack", vec![Step::Made { to: zip.clone(), bin: None }]);
    p.write("out/in/a/b.txt", "text");
    history::record("unpack", vec![Step::Made { to: p.path("out"), bin: None }]);
    let there = || (zip.exists(), p.path("out/in/a/b.txt").exists());
    let run = |direction, wanted| {
        assert!(history::run(direction).1);
        assert_eq!(there(), wanted);
    };
    run(Direction::Undo, (true, false));
    run(Direction::Undo, (false, false));
    run(Direction::Redo, (true, false));
    run(Direction::Redo, (true, true));
    assert!(file.exists());
}

#[test]
fn order_is_kept_in_settings() {
    for by in [By::Name, By::Extension, By::Size, By::Modified, By::Kind, By::Mode] {
        for descending in [false, true] {
            let sort = Sort { by, descending, folders_first: true };
            assert_eq!(Sort::read(&sort.write(), true), Some(sort));
        }
    }
    assert_eq!(Sort::read("", true), None);
}

#[test]
fn a_draft_waits_for_its_server() {
    let place = place("draft");
    let path = place.write("two\nlines.txt", "there");
    let before = textfile::modified(&path);
    let draft = unsent::Draft::new(&path, b"mine", before).unwrap();
    assert!(!draft.is_there());
    // As after the next start of the program
    let left = unsent::left().into_iter().find(|d| d.path == path).unwrap();
    assert_eq!((fs::read(left.file()).unwrap(), left.before), (b"mine".to_vec(), before));
    left.send(&path).unwrap();
    assert!(left.is_there());
    left.discard();
    assert!(!draft.file().exists() && unsent::left().iter().all(|d| d.path != path));
}

#[test]
fn only_some_files_with_new_names() {
    let p = place("only");
    p.write("from/a/x.jpg", "x");
    p.write("from/a/y.txt", "y");
    p.write("from/b/z.txt", "z");
    p.write("from/c.jpg", "c");
    let sources = |to: &str| ["a", "b", "c.jpg"].map(|n| Source { from: p.path("from").join(n), to: p.path(to).join(n) }).to_vec();
    let run = |to: &str, moves| {
        let mut job = Job::new(sources(to), &p.path(to), moves, None);
        job.only = Patterns::new("*.jpg", 0).unwrap();
        assert_eq!(job.run(), [""; 0]);
    };
    run("new/deep", false);
    assert_eq!((p.read("new/deep/a/x.jpg"), p.read("new/deep/c.jpg")), ("x".into(), "c".into()));
    assert!(!p.path("new/deep/a/y.txt").exists() && !p.path("new/deep/b").exists(), "no other files and no empty folders");
    history::run(Direction::Undo);
    assert!(!p.path("new").exists(), "the folders made for it go as well");
    run("moved", true);
    assert_eq!((p.read("moved/a/x.jpg"), p.read("from/a/y.txt"), p.read("from/b/z.txt")), ("x".into(), "y".into(), "z".into()));
    assert!(!p.path("from/c.jpg").exists() && !p.path("from/a/x.jpg").exists());
}

#[test]
fn an_answer_for_each_file() {
    let p = place("each");
    for (name, new, old) in [("a", "A", "1"), ("b", "B", "2"), ("c", "C", "3")] {
        p.write(&format!("from/d/{name}"), new);
        p.write(&format!("to/d/{name}"), old);
    }
    p.write("from/f/in/x", "X");
    p.write("to/f", "a file");
    p.write("from/g/x", "G");
    p.write("to/g", "a file");
    p.write("from/h", "a file");
    p.write("to/h/x", "H");
    let (late, target) = (p.path("to/d/late"), p.path("to"));
    p.write("from/d/late", "new");
    let sources = ["d", "f", "g", "h"].map(|n| Source { from: p.path("from").join(n), to: target.join(n) }).to_vec();
    let ask = move |list: Vec<margib_core::transfer::Conflict>| {
        // Another program is faster
        fs::write(&late, "old").unwrap();
        let decide = |c: &margib_core::transfer::Conflict| match c.to.file_name().unwrap().to_str().unwrap() {
            "a" | "h" => Decision::Replace,
            "b" | "g" => Decision::Skip,
            _ => Decision::KeepBoth,
        };
        Answer::Each(list.iter().map(decide).collect())
    };
    assert_eq!(Job::new(sources, &target, false, Some(Box::new(ask))).run(), [""; 0]);
    let there = |list: &[(&str, &str)]| list.iter().for_each(|(name, text)| assert_eq!(p.read(&format!("to/{name}")), *text, "{name}"));
    there(&[("d/a", "A"), ("d/b", "2"), ("d/c", "3"), ("d/c (1)", "C"), ("d/late", "old"), ("d/late (1)", "new")]);
    there(&[("f", "a file"), ("f (1)/in/x", "X"), ("g", "a file"), ("h/x", "H"), ("h (1)", "a file")]);
    assert!(!p.path("to/g (1)").exists());
    history::run(Direction::Undo);
    there(&[("d/a", "1"), ("d/b", "2"), ("d/c", "3"), ("d/late", "old"), ("f", "a file"), ("g", "a file"), ("h/x", "H")]);
    assert!(!p.path("to/d/c (1)").exists() && !p.path("to/f (1)").exists() && !p.path("to/h (1)").exists());
}

#[test]
fn two_files_of_one_name_from_different_folders() {
    let p = place("twice");
    p.write("a/x", "1");
    p.write("b/x", "2");
    fs::create_dir(p.path("to")).unwrap();
    assert_eq!(transfer(&[p.path("a/x"), p.path("b/x")], &p.path("to"), true, Choice::Replace), [""; 0]);
    assert_eq!((p.read("to/x"), p.read("to/x (1)")), ("1".into(), "2".into()));
}

#[test]
fn what_is_in_a_closed_folder_is_told_once() {
    let p = place("closed");
    for name in ["d/a", "d/b", "d/in/c", "e"] {
        p.write(&format!("from/{name}"), "x");
    }
    p.write("to/e", "old");
    let sources = ["d", "e"].map(|n| Source { from: p.path("from").join(n), to: p.path("to").join(n) }).to_vec();
    // Another program puts a file where the folder should be
    let late = p.path("to/d");
    let errors = Job::new(sources, &p.path("to"), false, Some(Box::new(move |_| (fs::write(&late, "late").unwrap(), Choice::Replace).1.into()))).run();
    assert_eq!((errors.len(), p.read("to/d"), p.read("to/e")), (1, "late".into(), "x".into()), "{errors:?}");
}

/// Two parts of the program that write to one file would lose what the other one has kept.
/// The keyboard goes to the panel under a question when the question lets go of it for the time of another window.
#[test]
fn no_question_lets_go_of_the_keyboard() {
    fn look(folder: &Path) {
        for entry in std::fs::read_dir(folder).unwrap().flatten() {
            let path = entry.path();
            if path.is_dir() {
                look(&path);
                continue;
            }
            let code = std::fs::read_to_string(&path).unwrap();
            assert!(!code.contains("set_modal(false)"), "{}", path.display());
            let alone = code.matches("set_transient_for(None").count();
            assert!(alone == usize::from(path.ends_with("ui/dialogs.rs")), "{}: dialogs::stand_alone", path.display());
        }
    }
    look(&Path::new(env!("CARGO_MANIFEST_DIR")).join("src/ui"));
}

#[test]
fn every_file_of_the_program_has_one_owner() {
    fn look(folder: &Path, names: &mut Vec<String>) {
        for entry in std::fs::read_dir(folder).unwrap().flatten() {
            let path = entry.path();
            if path.is_dir() {
                look(&path, names);
            } else {
                let text = std::fs::read_to_string(&path).unwrap_or_default();
                names.extend(text.lines().filter(|l| l.contains("const ")).filter_map(|l| l.split_once(": &str = \"")?.1.strip_suffix(".ini\";").map(String::from)));
            }
        }
    }
    let mut names = Vec::new();
    look(&Path::new(env!("CARGO_MANIFEST_DIR")).join("src"), &mut names);
    names.sort();
    assert!(names.len() >= 10 && names.windows(2).all(|two| two[0] != two[1]), "{names:?}");
}

#[test]
fn a_folder_after_cd_may_have_quotes() {
    use margib_core::places::without_quotes;
    for (typed, folder) in [
        (" \"Moje zdjęcia\" ", "Moje zdjęcia"),
        ("'Moje zdjęcia'", "Moje zdjęcia"),
        (" Moje zdjęcia", "Moje zdjęcia"),
        ("\"~/Moje zdjęcia\"", "~/Moje zdjęcia"),
        ("Bob's", "Bob's"),
        ("\"half", "\"half"),
        ("\"", "\""),
        ("", ""),
    ] {
        assert_eq!(without_quotes(typed), folder);
    }
}
