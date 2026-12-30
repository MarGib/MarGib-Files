//! Copies to clouds, on made-up folders. No program of a cloud takes part.

use margib_core::backup::copy::{Act, Copier, Fault, Run, chosen, has_room, open_records, repair, tasks};
use margib_core::backup::look::{Alarm, Group, Look, Wait, look};
use margib_core::backup::plan::{Backup, Target, folder_name, try_password};
use margib_core::backup::sending::{Sending, ask_with};
use margib_core::backup::versions::{as_of, free, moment, old, restore, stamp};
use margib_core::crypt::{self, Key};
use margib_core::projects::{Entry, Fields};
use margib_core::transfer::Work;
use margib_core::www::compare::State;
use margib_core::www::record::{Begun, Here};
use margib_core::{Cancel, Error};
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

struct Place {
    top: PathBuf,
    backup: Backup,
}

impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.top);
    }
}

fn write(path: &Path, text: &str, age: u64) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
    File::options().write(true).open(path).unwrap().set_modified(SystemTime::now() - Duration::from_secs(age)).unwrap();
}

impl Place {
    /// Two folders of the user and as many clouds as asked for.
    fn new(name: &str, clouds: usize) -> Place {
        let top = std::env::temp_dir().join(format!("margib-backup-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&top);
        let sources = ["home/Projekty", "home/Obrazy"].map(|s| top.join(s));
        write(&sources[0].join("Budżet.txt"), "one", 5000);
        write(&sources[0].join("Umowy/najem.pdf"), "contract", 6000);
        write(&sources[1].join("Zima/0412.jpg"), "picture", 7000);
        let mut backup = Backup::new("Ważne pliki", &sources);
        for n in 0..clouds {
            let path = top.join(format!("cloud{n}"));
            fs::create_dir_all(&path).unwrap();
            backup.targets.push(Target { id: format!("c{n}"), name: format!("Cloud {n}"), service: "Dropbox".into(), path, is_disk: false });
        }
        Place { top, backup }
    }
    fn memory(&self) -> PathBuf {
        self.top.join("memory")
    }
    fn home(&self, path: &str) -> PathBuf {
        self.top.join("home").join(path)
    }
    fn cloud(&self, n: usize, path: &str) -> PathBuf {
        self.backup.base(&self.backup.targets[n]).join(path)
    }
    fn look(&self) -> Look {
        look(&self.backup, &self.memory(), &mut open_records(&self.backup, &self.memory()).unwrap(), &Cancel::default()).unwrap()
    }
    fn copy_with(&self, tasks: Vec<margib_core::backup::copy::Task>, key: Option<&Key>) -> Vec<(usize, PathBuf, Fault)> {
        let mut run = Run::new(&self.backup, tasks);
        run.leaves_room = false;
        let report = run.run(&self.memory(), key, &mut open_records(&self.backup, &self.memory()).unwrap());
        assert!(run.state().finished);
        report.faults
    }
    /// What happens by itself.
    fn copy(&self) -> Vec<(usize, PathBuf, Fault)> {
        self.copy_with(tasks(&self.look()), None)
    }
    fn states(&self) -> Vec<(String, Vec<Option<State>>)> {
        self.look().lines.iter().map(|l| (l.path.display().to_string(), l.each.iter().map(|c| c.as_ref().map(|c| c.state)).collect())).collect()
    }
    /// All files under a folder.
    fn all(&self, folder: &Path) -> Vec<String> {
        let mut found = Vec::new();
        let mut folders = vec![folder.to_path_buf()];
        while let Some(at) = folders.pop() {
            for entry in fs::read_dir(at).into_iter().flatten().flatten() {
                if entry.path().is_dir() { folders.push(entry.path()) } else { found.push(entry.path().strip_prefix(folder).unwrap().display().to_string()) }
            }
        }
        found.sort();
        found
    }
    fn versions(&self, n: usize) -> Vec<String> {
        // Without the folder of the moment
        let mut all: Vec<String> = self.all(&self.cloud(n, &self.backup.versions)).iter().map(|p| p.split_once('/').unwrap().1.to_string()).collect();
        all.sort();
        all
    }
}

fn read(path: PathBuf) -> String {
    fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

#[test]
fn a_backup_is_read_as_written() {
    let mut p = Place::new("plan", 2);
    p.backup.copies_secrets = Some(false);
    p.backup.salt = Some([7; 16]);
    p.backup.add(&p.home("Praca/Obrazy"));
    assert_eq!(p.backup.sources[2].name, "Obrazy (Praca)");
    assert!(!p.backup.add(&p.home("Obrazy/Zima")) && !p.backup.add(&p.home("Obrazy")) && !p.backup.add(&p.top));
    assert_eq!(Backup::read(&p.backup.write()), Some(p.backup.clone()));
    for (field, value) in
        [("salt", "".to_string()), ("folder", "/etc".into()), ("folder", "../x".into()), ("versions", "..".into()), ("versions", "".into()), ("id", "../x".into())]
    {
        let mut fields: Fields = p.backup.write();
        fields.insert(field.into(), value.clone().into());
        assert_eq!(Backup::read(&fields), None, "{field}={value}");
    }
    assert_eq!(["a:b/c", " x. ", "..", "ŻÓŁĆ"].map(folder_name), ["a-b-c", "x", margib_core::text::t("Backup"), "ŻÓŁĆ"]);
}

#[test]
fn a_copy_would_not_copy_itself() {
    let mut p = Place::new("inside", 1);
    assert!(p.backup.problem().is_none());
    p.backup.sources[0].path = p.top.clone();
    assert!(p.backup.problem().is_some());
    p.backup.sources[0].path = p.cloud(0, "x");
    fs::create_dir_all(p.cloud(0, "x")).unwrap();
    assert!(p.backup.problem().is_some());
    p.backup.sources[0].path = p.home("none");
    assert!(p.backup.problem().is_some());
}

#[test]
fn files_are_copied_and_older_ones_kept() {
    let p = Place::new("copy", 2);
    let first = p.look();
    assert_eq!((first.files, first.lines.len(), first.to_copy(0).0, first.count(Group::ToCopy)), (3, 3, 3, 3));
    assert!(p.copy().is_empty());
    let own = ["Obrazy/Zima/0412.jpg", "Projekty/Budżet.txt", "Projekty/Umowy/najem.pdf"];
    for n in 0..2 {
        assert_eq!(p.all(&p.cloud(n, "")), own);
        let time = |path: PathBuf| path.metadata().unwrap().modified().unwrap();
        assert_eq!(time(p.cloud(n, own[1])), time(p.home(own[1])));
    }
    let second = p.look();
    assert_eq!((second.lines.len(), second.same), (0, 3));
    // Changed, new, and deleted here
    write(&p.home("Projekty/Budżet.txt"), "two", 100);
    write(&p.home("Projekty/nowy.txt"), "new", 100);
    fs::remove_file(p.home("Obrazy/Zima/0412.jpg")).unwrap();
    write(&p.home("Obrazy/a.jpg"), "a", 100);
    assert_eq!(p.look().count(Group::DeletedHere), 1);
    assert!(p.copy().is_empty());
    for n in 0..2 {
        assert_eq!(read(p.cloud(n, "Projekty/Budżet.txt")), "two");
        assert_eq!(read(p.cloud(n, "Obrazy/Zima/0412.jpg")), "picture");
        assert_eq!(p.versions(n), ["Projekty/Budżet.txt"]);
    }
    // Only a chosen deletion goes to the cloud, and it keeps the file
    let look = p.look();
    let task = chosen(&look.lines[0]).unwrap();
    assert_eq!((look.lines.len(), &task.act), (1, &Act::Remove));
    std::thread::sleep(Duration::from_millis(1100));
    assert!(p.copy_with(vec![task], None).is_empty());
    assert!(!p.cloud(1, "Obrazy/Zima/0412.jpg").exists());
    assert_eq!(p.versions(1), ["Obrazy/Zima/0412.jpg", "Projekty/Budżet.txt"]);
    assert!(p.look().lines.is_empty());
    assert!(p.all(&p.memory()).iter().all(|f| f.ends_with(".record")));
}

#[test]
fn a_touched_file_is_the_same() {
    let p = Place::new("touch", 1);
    p.copy();
    write(&p.home("Projekty/Budżet.txt"), "one", 10);
    // The program of the cloud has changed the time
    write(&p.cloud(0, "Projekty/Umowy/najem.pdf"), "contract", 10);
    assert!(p.look().lines.is_empty());
    assert!(p.look().lines.is_empty() && p.versions(0).is_empty());
}

#[test]
fn a_change_in_the_cloud_is_never_overwritten() {
    let p = Place::new("there", 2);
    p.copy();
    write(&p.cloud(0, "Projekty/Budżet.txt"), "THEIRS", 50);
    fs::remove_file(p.cloud(1, "Obrazy/Zima/0412.jpg")).unwrap();
    write(&p.home("Projekty/Budżet.txt"), "mine", 40);
    write(&p.cloud(0, "Projekty/obcy.txt"), "x", 40);
    let states = p.states();
    let of = |path: &str| states.iter().find(|s| s.0 == path).unwrap().1.clone();
    assert_eq!(of("Projekty/Budżet.txt"), [Some(State::Both), Some(State::Changed)]);
    assert_eq!(of("Obrazy/Zima/0412.jpg"), [Some(State::Same), Some(State::DeletedThere)]);
    assert_eq!(of("Projekty/obcy.txt"), [Some(State::OnlyThere), None]);
    assert!(p.look().needs_user());
    assert!(p.copy().is_empty());
    assert_eq!(read(p.cloud(0, "Projekty/Budżet.txt")), "THEIRS");
    assert_eq!(read(p.cloud(1, "Projekty/Budżet.txt")), "mine");
    assert!(!p.cloud(1, "Obrazy/Zima/0412.jpg").exists());
    // The user wants it so
    let look = p.look();
    let line = look.lines.iter().find(|l| l.path.ends_with("Budżet.txt")).unwrap();
    // It changes once more before it is replaced
    write(&p.cloud(0, "Projekty/Budżet.txt"), "LATEST", 5);
    assert!(matches!(p.copy_with(vec![chosen(line).unwrap()], None)[..], [(0, _, Fault::ChangedThere)]));
    assert_eq!(read(p.cloud(0, "Projekty/Budżet.txt")), "LATEST");
    let look = p.look();
    assert!(p.copy_with(look.lines.iter().filter_map(chosen).collect(), None).is_empty());
    assert_eq!(read(p.cloud(0, "Projekty/Budżet.txt")), "mine");
    assert_eq!(read(p.cloud(0, "Projekty/obcy.txt")), "x");
    assert_eq!(p.versions(0), ["Projekty/Budżet.txt"]);
}

#[test]
fn a_missing_cloud_or_disk_deletes_nothing() {
    let p = Place::new("missing", 3);
    p.copy();
    write(&p.home("Projekty/nowy.txt"), "new", 40);
    fs::rename(p.top.join("cloud0"), p.top.join("away")).unwrap();
    fs::remove_dir_all(p.top.join("cloud1")).unwrap();
    fs::create_dir(p.top.join("cloud1")).unwrap();
    let look = p.look();
    assert_eq!(look.waits, [Some(Wait::Away), Some(Wait::Emptied), None]);
    assert!(p.copy().is_empty());
    assert!(!p.top.join("cloud0").exists() && p.all(&p.top.join("cloud1")).is_empty());
    assert_eq!(read(p.cloud(2, "Projekty/nowy.txt")), "new");
    // A task from before the cloud went away
    let mut late = chosen(&look.lines[0]).unwrap();
    late.to = vec![(0, None), (2, None)];
    assert!(matches!(p.copy_with(vec![late], None)[..], [(0, _, Fault::Cloud(Wait::Away)), (2, _, Fault::ChangedThere)]));
    assert!(!p.top.join("cloud0").exists());
    // It is back
    fs::rename(p.top.join("away"), p.top.join("cloud0")).unwrap();
    assert!(p.copy().is_empty());
    assert_eq!(read(p.cloud(0, "Projekty/nowy.txt")), "new");
    // The disk of the user is not there, first without its folder and then with an empty one
    fs::rename(p.home("Projekty"), p.home("p")).unwrap();
    for _ in 0..2 {
        let look = p.look();
        assert!(look.lines.iter().all(|l| l.group() != Group::DeletedHere && !l.path.starts_with("Projekty")), "{:?}", look.lines);
        assert_eq!(look.closed, [Path::new("Projekty")]);
        fs::create_dir_all(p.home("Projekty")).unwrap();
    }
    // The user begins again in the empty cloud
    fs::remove_dir(p.home("Projekty")).unwrap();
    fs::rename(p.home("p"), p.home("Projekty")).unwrap();
    let look = p.look();
    p.copy_with(look.lines.iter().filter_map(chosen).collect(), None);
    assert_eq!(p.all(&p.cloud(1, "")).len(), 4);
    assert!(p.look().lines.is_empty());
}

#[test]
fn a_full_cloud_does_not_stop_the_others() {
    assert!(has_room(20 << 30, 100 << 30, 10 << 30) && !has_room(20 << 30, 100 << 30, 16 << 30));
    assert!(!has_room(20 << 30, 500 << 30, 1) && !has_room(1 << 30, 10 << 30, 0));
    let Ok(full) = std::env::var("MARGIB_FULL_DISK").map(PathBuf::from) else { return };
    let mut p = Place::new("full", 3);
    p.backup.targets[1].path = full.clone();
    p.backup.targets[1].is_disk = true;
    write(&p.home("Projekty/big"), &"x".repeat(3 << 20), 10);
    let faults = p.copy();
    assert!(matches!(faults[..], [(1, _, Fault::Cloud(Wait::Other(_)))]), "{faults:?}");
    for n in [0, 2] {
        assert_eq!(p.all(&p.cloud(n, "")).len(), 4);
    }
    assert!(!p.all(&full).iter().any(|f| f.contains(".mg-")));
}

#[test]
fn after_an_interruption_everything_is_whole() {
    let p = Place::new("cut", 1);
    p.copy();
    write(&p.home("Projekty/Budżet.txt"), "two", 100);
    let path = Path::new("Projekty/Budżet.txt");
    let file = p.cloud(0, "Projekty/Budżet.txt");
    let version = p.cloud(0, &p.backup.versions).join("2026-12-30 10.00.00").join(path);
    let begin = || {
        let mut records = open_records(&p.backup, &p.memory()).unwrap();
        let begun = Begun { part: file.with_file_name(".mg-0123456789abcdef.part"), here: Here::of(&p.home("Projekty/Budżet.txt").metadata().unwrap()), sum: None };
        records[0].begin(path, begun);
    };
    // While the new file was written, on both places where it may be
    begin();
    fs::write(file.with_file_name(".mg-0123456789abcdef.part"), "tw").unwrap();
    fs::create_dir_all(p.memory().join("parts")).unwrap();
    fs::write(p.memory().join("parts/.mg-0123456789abcdef.part"), "tw").unwrap();
    assert_eq!(p.states(), [("Projekty/Budżet.txt".into(), vec![Some(State::Changed)])]);
    assert!(!p.all(&p.top).iter().any(|f| f.contains(".mg-")));
    // The old one has gone to the earlier versions and nothing came in its place
    begin();
    fs::create_dir_all(version.parent().unwrap()).unwrap();
    fs::rename(&file, &version).unwrap();
    assert_eq!(p.states(), [("Projekty/Budżet.txt".into(), vec![Some(State::Changed)])]);
    assert_eq!(read(file.clone()), "one");
    // Everything was done but the record
    begin();
    fs::rename(&file, &version).unwrap();
    write(&file, "two", 100);
    let time = p.home("Projekty/Budżet.txt").metadata().unwrap().modified().unwrap();
    File::options().write(true).open(&file).unwrap().set_modified(time).unwrap();
    assert!(p.states().is_empty());
    assert_eq!((read(file), read(version)), ("two".into(), "one".into()));
}

#[test]
fn a_file_that_changes_while_it_is_read_waits() {
    let p = Place::new("busy", 1);
    let look = p.look();
    let task = tasks(&look).into_iter().find(|t| t.path.ends_with("Budżet.txt")).unwrap();
    let mut records = open_records(&p.backup, &p.memory()).unwrap();
    let home = p.home("Projekty/Budżet.txt");
    let hold = || {
        write(&home, "changed", 1);
        Ok(())
    };
    let cancel = Cancel::default();
    let memory = p.memory();
    let copier = Copier { backup: &p.backup, memory: &memory, key: None, stamp: "2026-12-30 10.00.00".into(), cancel: &cancel, leaves_room: false, hold: &hold };
    assert!(matches!(copier.copy(&task, &p.backup.targets[0], None, &mut records[0]), Err(Fault::Busy)));
    assert!(!p.cloud(0, "Projekty/Budżet.txt").exists() && records[0].begun.is_empty() && p.all(&p.top.join("cloud0")).is_empty());
    repair(&p.backup, &p.backup.targets[0], &p.memory(), &mut records[0]);
    drop(records);
    assert!(p.copy().is_empty());
    assert_eq!(read(p.cloud(0, "Projekty/Budżet.txt")), "changed");
}

#[test]
fn a_lost_record_is_found_again() {
    for password in [None, Some("secret")] {
        let mut p = Place::new(if password.is_some() { "lost-coded" } else { "lost" }, 1);
        let key = password.map(|w| Key::new(w, [3; 16]).unwrap());
        p.backup.salt = key.as_ref().map(|k| k.salt);
        assert!(p.copy_with(tasks(&p.look()), key.as_ref()).is_empty());
        fs::remove_dir_all(p.memory()).unwrap();
        write(&p.home("Projekty/Umowy/najem.pdf"), "CONTRACT", 10);
        write(&p.home("Obrazy/Zima/0412.jpg"), "longer picture than before", 10);
        let states = p.states();
        let is_same_size = if password.is_some() { State::Differs } else { State::Unchecked };
        assert!(states.iter().any(|s| s.0.ends_with("0412.jpg") && s.1 == [Some(State::Differs)]), "{states:?}");
        assert!(states.iter().any(|s| s.0.ends_with("najem.pdf") && (s.1 == [Some(is_same_size)] || s.1 == [Some(State::Unchecked)])), "{states:?}");
        assert_eq!(states.len(), 2);
        assert!(tasks(&p.look()).is_empty());
    }
}

#[test]
fn encrypted_copies_open_with_the_password() {
    let mut p = Place::new("coded", 2);
    p.backup.salt = Some(Key::random_salt().unwrap());
    let key = Key::new("zażółć", p.backup.salt.unwrap()).unwrap();
    try_password(&p.memory(), &key, "zażółć").unwrap();
    assert!(try_password(&p.memory(), &key, "other").is_err());
    assert!(margib_core::backup::plan::fits_password(&p.backup, &p.memory(), "zażółć").unwrap());
    assert!(margib_core::backup::plan::fits_password(&p.backup, &p.memory(), "nie").is_err());
    // Without a key nothing readable gets there
    assert!(p.copy_with(tasks(&p.look()), None).is_empty());
    assert!(p.all(&p.top.join("cloud0")).is_empty());
    assert!(p.copy_with(tasks(&p.look()), Some(&key)).is_empty());
    assert_eq!(p.all(&p.cloud(1, "")), ["Obrazy/Zima/0412.jpg.mgenc", "Projekty/Budżet.txt.mgenc", "Projekty/Umowy/najem.pdf.mgenc"]);
    let coded = p.cloud(0, "Projekty/Budżet.txt.mgenc");
    crypt::decrypt(&coded, &p.top.join("back"), "zażółć", &Cancel::default()).unwrap();
    assert_eq!(read(p.top.join("back")), "one");
    assert_eq!(coded.metadata().unwrap().len(), crypt::coded_size(3));
    assert!(p.look().lines.is_empty());
    // Only the time has changed there, then the contents
    File::options().write(true).open(&coded).unwrap().set_modified(SystemTime::now()).unwrap();
    assert!(p.look().lines.is_empty());
    let mut bytes = fs::read(&coded).unwrap();
    *bytes.last_mut().unwrap() ^= 1;
    fs::write(&coded, bytes).unwrap();
    File::options().write(true).open(&coded).unwrap().set_modified(SystemTime::now() + Duration::from_secs(60)).unwrap();
    assert_eq!(p.states(), [("Projekty/Budżet.txt".into(), vec![Some(State::Newer), Some(State::Same)])]);
    // And back
    let files = as_of(&p.backup, &p.backup.targets[1], None, None, &Cancel::default()).unwrap();
    let to = p.top.join("restored");
    assert!(restore(&files, &to, Some("zażółć"), &Cancel::default()).unwrap().is_empty());
    assert_eq!(p.all(&to), ["Obrazy/Zima/0412.jpg", "Projekty/Budżet.txt", "Projekty/Umowy/najem.pdf"]);
    assert_eq!(read(to.join("Projekty/Budżet.txt")), "one");
    assert_eq!(restore(&files, &p.top.join("wrong"), Some("no"), &Cancel::default()).unwrap().len(), 3);
    assert!(p.all(&p.top.join("wrong")).is_empty());
}

#[test]
fn files_come_back_as_they_were() {
    let p = Place::new("back", 1);
    p.copy();
    // As if the first copy was long ago
    let record = p.memory().join("c0.record");
    let text = read(record.clone());
    let old_time = moment("2026-01-01 10.00.00").unwrap();
    let lines: Vec<String> = text
        .lines()
        .filter(|l| l.starts_with('='))
        .map(|l| {
            let mut words: Vec<&str> = l.splitn(11, ' ').collect();
            let at = old_time.to_string();
            words[9] = &at;
            words.join(" ") + "\n"
        })
        .collect();
    fs::write(&record, lines.concat()).unwrap();
    write(&p.home("Projekty/Budżet.txt"), "two", 100);
    write(&p.home("Projekty/później.txt"), "later", 100);
    std::thread::sleep(Duration::from_millis(1100));
    p.copy();
    let cancel = Cancel::default();
    let target = &p.backup.targets[0];
    let versions = old(&p.backup, target, &cancel).unwrap();
    assert_eq!((versions.len(), versions[0].size(), versions[0].files.len()), (1, 3, 1));
    assert_eq!(stamp(versions[0].at), versions[0].stamp);
    let records = open_records(&p.backup, &p.memory()).unwrap();
    let before = as_of(&p.backup, target, Some(&versions[0].stamp), Some(&records[0]), &cancel).unwrap();
    assert_eq!(before.iter().map(|b| b.path.display().to_string()).collect::<Vec<_>>(), ["Obrazy/Zima/0412.jpg", "Projekty/Budżet.txt", "Projekty/Umowy/najem.pdf"]);
    let to = p.top.join("Przywrócone");
    assert!(restore(&before, &to, None, &cancel).unwrap().is_empty());
    assert_eq!(read(to.join("Projekty/Budżet.txt")), "one");
    assert!(restore(&before, &to, None, &cancel).is_err());
    assert_eq!(as_of(&p.backup, target, None, None, &cancel).unwrap().len(), 4);
    // Making room deletes only what stands on the list
    let extra = p.cloud(0, &p.backup.versions).join(&versions[0].stamp).join("Projekty/other.txt");
    write(&extra, "came later", 1);
    assert_eq!(free(&p.backup, target, &versions, &cancel).unwrap(), 3);
    assert!(extra.exists());
    fs::remove_file(&extra).unwrap();
    assert_eq!(p.all(&p.cloud(0, "")).len(), 4);
    assert!(moment("Projekty").is_none() && moment("2026-13-01 00.00.00").is_none() && moment("..").is_none());
}

#[test]
fn many_changes_at_once_stop_the_copy() {
    let p = Place::new("alarm", 1);
    for n in 0..100 {
        write(&p.home(&format!("Projekty/{n}.doc")), "document", 1000);
    }
    assert_eq!(p.look().alarm, None);
    p.copy();
    for n in 0..21 {
        write(&p.home(&format!("Projekty/{n}.doc")), "DOCUMENT", 10);
    }
    // One fifth is still ordinary work
    assert_eq!(p.look().alarm, None);
    for n in 0..40 {
        write(&p.home(&format!("Projekty/{n}.doc")), "DOCUMENT", 10);
    }
    assert_eq!(p.look().alarm, Some(Alarm::Changed(40, 103)));
    for n in 0..40 {
        write(&p.home(&format!("Projekty/{n}.doc")), "document", 1000);
    }
    for n in 0..25 {
        let ending = if n % 2 == 0 { "doc.locked" } else { "locked" };
        fs::rename(p.home(&format!("Projekty/{n}.doc")), p.home(&format!("Projekty/{n}.{ending}"))).unwrap();
    }
    let look = p.look();
    assert_eq!(look.alarm, Some(Alarm::Ending(25, ".locked".into())));
    assert!(look.needs_user());
}

#[test]
fn names_links_and_passwords_are_shown() {
    let mut p = Place::new("names", 2);
    p.backup.targets[1].service = "OneDrive".into();
    write(&p.home("Projekty/a:b.txt"), "x", 10);
    write(&p.home("Projekty/CON.txt"), "x", 10);
    write(&p.home("Projekty/line\nbreak"), "x", 10);
    write(&p.home("Projekty/.env.local"), "PASSWORD=1", 10);
    write(&p.home("Projekty/node_modules/x.js"), "x", 10);
    std::os::unix::fs::symlink(p.home("Obrazy"), p.home("Projekty/link")).unwrap();
    std::os::unix::fs::symlink("/etc/passwd", p.home("Projekty/file link")).unwrap();
    let look = p.look();
    assert_eq!(look.refused.iter().map(|r| (r.0, r.1.display().to_string())).collect::<Vec<_>>(), [(1, "Projekty/CON.txt".into()), (1, "Projekty/a:b.txt".into())]);
    assert_eq!((look.links, look.odd.len()), (2, 1));
    assert_eq!(look.secrets, [Path::new("Projekty/.env.local")]);
    assert_eq!(look.skipped, [Path::new("Projekty/node_modules")]);
    assert!(look.needs_user());
    p.copy();
    // They wait for an answer
    assert!(!p.cloud(0, "Projekty/.env.local").exists());
    p.backup.copies_secrets = Some(true);
    p.copy();
    assert!(p.cloud(0, "Projekty/.env.local").exists());
    assert!(p.cloud(0, "Projekty/a:b.txt").exists() && !p.cloud(1, "Projekty/a:b.txt").exists());
    assert!(!p.cloud(0, "Projekty/link").exists() && !p.cloud(0, "Projekty/file link").exists());
    // Passwords that are not copied any more do not count as deleted
    p.backup.copies_secrets = Some(false);
    let look = p.look();
    assert!(look.secrets.is_empty() && look.skipped.len() == 2);
    assert!(look.lines.iter().all(|l| !l.path.ends_with(".env.local")), "{:?}", look.lines);
}

/// A cloud that is attached like a disk loads each file that is read. Comparing reads none.
#[test]
fn files_in_the_account_are_not_loaded() {
    let mut p = Place::new("online", 1);
    p.copy();
    p.backup.targets[0].is_disk = true;
    // Its folder is on an ordinary disk here, so the look does not go there by itself
    assert_eq!(p.look().waits, [Some(Wait::Away)]);
    p.backup.targets[0].is_disk = false;
    write(&p.cloud(0, "Projekty/Umowy/najem.pdf"), "contract", 10);
    let before = p.cloud(0, "Projekty/Budżet.txt").metadata().unwrap().accessed().unwrap();
    assert!(p.look().lines.is_empty());
    assert_eq!(p.cloud(0, "Projekty/Budżet.txt").metadata().unwrap().accessed().unwrap(), before);
}

#[test]
fn it_can_be_stopped() {
    let p = Place::new("stop", 1);
    let mut run = Run::new(&p.backup, tasks(&p.look()));
    run.leaves_room = false;
    run.cancel();
    let report = run.run(&p.memory(), None, &mut open_records(&p.backup, &p.memory()).unwrap());
    assert!(report.copied[0].is_empty() && run.state().failed && p.all(&p.top.join("cloud0")).is_empty());
    let mut run = Run::new(&p.backup, tasks(&p.look()));
    run.leaves_room = false;
    run.finish_file();
    assert_eq!(run.run(&p.memory(), None, &mut open_records(&p.backup, &p.memory()).unwrap()).copied[0].len(), 1);
    assert_eq!(run.left(), 2);
    let cancel = Cancel::default();
    cancel.cancel();
    assert!(matches!(look(&p.backup, &p.memory(), &mut open_records(&p.backup, &p.memory()).unwrap(), &cancel), Err(Error::Cancelled)));
}

/// For measuring: cargo test --test backup -- --ignored --nocapture
#[test]
#[ignore]
fn twenty_thousand_files() {
    let p = Place::new("many", 2);
    for n in 0..20_000 {
        write(&p.home(&format!("Projekty/{}/{n}.txt", n / 100)), "some text", 1000);
    }
    let time = |name: &str, what: &dyn Fn()| {
        let start = std::time::Instant::now();
        what();
        println!("{name}: {:?}", start.elapsed());
    };
    time("first look", &|| assert_eq!(p.look().lines.len(), 20_003));
    time("copy to two clouds", &|| assert!(p.copy().is_empty()));
    time("next look", &|| assert!(p.look().lines.is_empty()));
}

#[test]
fn what_is_left_alone_waits_for_the_next_change() {
    let p = Place::new("leave", 2);
    p.copy();
    write(&p.cloud(0, "Projekty/Budżet.txt"), "THEIRS", 50);
    fs::remove_file(p.cloud(1, "Projekty/Budżet.txt")).unwrap();
    let found = p.look();
    margib_core::backup::look::leave(&p.backup, &found.lines[0], &mut open_records(&p.backup, &p.memory()).unwrap(), &Cancel::default()).unwrap();
    assert!(p.look().lines.is_empty() && p.look().lines.is_empty());
    write(&p.home("Projekty/Budżet.txt"), "mine", 5);
    assert_eq!(p.states(), [("Projekty/Budżet.txt".into(), vec![Some(State::Changed), Some(State::New)])]);
    assert!(p.copy().is_empty());
    assert_eq!((read(p.cloud(0, "Projekty/Budżet.txt")), read(p.cloud(1, "Projekty/Budżet.txt"))), ("mine".into(), "mine".into()));
    assert_eq!(p.versions(0), ["Projekty/Budżet.txt"]);
}

/// What the settings do when the password is changed.
fn change_password(p: &mut Place, password: &str, n: usize) -> Key {
    let old = p.backup.folder.clone();
    let key = Key::new(password, Key::random_salt().unwrap()).unwrap();
    p.backup.id = format!("backup{n}");
    p.backup.targets.iter_mut().enumerate().for_each(|(c, t)| t.id = format!("c{c}-{n}"));
    p.backup.salt = Some(key.salt);
    p.backup.take_folder(&p.top.join("folders"), &[old], n == 0).unwrap();
    key
}

#[test]
fn every_password_begins_a_new_folder() {
    // With a copy after each change, without any, and with a cloud that is away meanwhile
    std::thread::scope(|all| {
        all.spawn(|| change_passwords("passwords", [true; 5], false));
        all.spawn(|| change_passwords("passwords-none", [false, false, false, false, true], false));
        all.spawn(|| change_passwords("passwords-away", [true; 5], true));
    });
}

fn change_passwords(name: &str, copies: [bool; 5], is_away: bool) {
    let mut p = Place::new(name, 2);
    p.backup.folder = p.backup.folder.with_file_name("other");
    let mut folders: Vec<(PathBuf, &str)> = Vec::new();
    for (n, password) in ["first", "second", "third", "first", "fourth"].into_iter().enumerate() {
        let hidden = p.top.join("hidden");
        if is_away {
            fs::rename(&p.backup.targets[1].path, &hidden).unwrap();
        }
        let key = change_password(&mut p, password, n);
        if is_away {
            fs::rename(&hidden, &p.backup.targets[1].path).unwrap();
        }
        assert!(!folders.iter().any(|f| f.0 == p.backup.folder), "{:?} again", p.backup.folder);
        folders.push((p.backup.folder.clone(), password));
        if !copies[n] {
            continue;
        }
        write(&p.home(&format!("Projekty/new{n}.txt")), password, 10);
        assert_eq!(tasks(&p.look()).len(), 4 + n.min(if copies[0] { n } else { 0 }), "a whole copy");
        assert!(p.copy_with(tasks(&p.look()), Some(&key)).is_empty());
        assert!(p.look().lines.is_empty());
        // Every folder so far opens with its own password and with no other
        for (at, (folder, own)) in folders.iter().enumerate().filter(|(at, _)| copies[*at]) {
            let plan = Backup { folder: folder.clone(), ..p.backup.clone() };
            for target in 0..2 {
                let files = as_of(&plan, &plan.targets[target], None, None, &Cancel::default()).unwrap();
                let to = p.top.join(format!("back-{n}-{at}-{target}"));
                assert!(restore(&files, &to, Some(own), &Cancel::default()).unwrap().is_empty());
                assert_eq!(read(to.join(format!("Projekty/new{at}.txt"))), *own);
                if *own != password && target == 0 {
                    assert_eq!(restore(&files, &to.join("wrong"), Some(password), &Cancel::default()).unwrap().len(), files.len());
                }
            }
        }
    }
}

#[test]
fn a_removed_backup_leaves_its_folder() {
    for has_settings in [true, false] {
        let mut p = Place::new(if has_settings { "removed" } else { "removed-settings" }, 2);
        let list = p.top.join("folders");
        let mut before: Option<(PathBuf, Vec<String>)> = None;
        for (n, password) in ["first", "second", "first"].into_iter().enumerate() {
            // Removed from the list, or the program was removed with all its settings. Then a new one with the same name
            let _ = fs::remove_dir_all(p.memory());
            if !has_settings {
                let _ = fs::remove_file(&list);
            }
            p.backup.folder = Backup::new("Ważne pliki", &[]).folder;
            p.backup.id = format!("backup{n}");
            let key = Key::new(password, Key::random_salt().unwrap()).unwrap();
            p.backup.salt = Some(key.salt);
            p.backup.take_folder(&list, &[], true).unwrap();
            assert!(!p.cloud(0, "").exists());
            assert_eq!(tasks(&p.look()).len(), 3, "a whole copy");
            assert!(p.copy_with(tasks(&p.look()), Some(&key)).is_empty());
            if let Some((folder, files)) = &before {
                assert_eq!(p.all(folder), *files);
            }
            before = Some((p.cloud(0, ""), p.all(&p.cloud(0, ""))));
            let files = as_of(&p.backup, &p.backup.targets[1], None, None, &Cancel::default()).unwrap();
            assert!(restore(&files, &p.top.join(format!("back{n}")), Some(password), &Cancel::default()).unwrap().is_empty());
        }
    }
}

#[test]
fn passwords_never_share_a_folder() {
    let mut p = Place::new("foreign", 2);
    let first = change_password(&mut p, "first", 0);
    assert!(p.copy_with(tasks(&p.look()), Some(&first)).is_empty());
    let before = p.all(&p.cloud(0, ""));
    // The folder is used again with another password, as 3.5.1 did it. The other cloud goes on
    let second = Key::new("second", Key::random_salt().unwrap()).unwrap();
    p.backup.salt = Some(second.salt);
    p.backup.targets.iter_mut().for_each(|t| t.id += "x");
    fs::remove_dir_all(p.cloud(1, "")).unwrap();
    let seen = tasks(&p.look());
    assert_eq!(p.look().waits, [Some(Wait::Foreign), None]);
    assert!(seen.iter().all(|t| t.to.len() == 1 && t.to[0].0 == 1));
    // The files came after the look
    fs::rename(p.cloud(0, ""), p.top.join("aside")).unwrap();
    let all = tasks(&p.look());
    fs::rename(p.top.join("aside"), p.cloud(0, "")).unwrap();
    write(&p.home("Projekty/new.txt"), "new", 10);
    let faults = p.copy_with(all, Some(&second));
    assert!(faults.iter().all(|f| f.0 == 0) && matches!(faults[0].2, Fault::Cloud(Wait::Foreign)), "{faults:?}");
    assert_eq!(p.all(&p.cloud(0, "")), before);
    assert_eq!(p.all(&p.cloud(1, "")).len(), 3);
    // A record that has once taken such files for its own does not hide them
    for (path, sent) in open_records(&p.backup, &p.memory()).unwrap()[1].sent.clone() {
        open_records(&p.backup, &p.memory()).unwrap()[0].set(&path, margib_core::www::record::Sent { sum: String::new(), ..sent });
    }
    assert_eq!(p.look().waits, [Some(Wait::Foreign), None]);
    // A key that does not belong to the backup writes nothing
    let to_new = tasks(&p.look());
    assert!(!to_new.is_empty());
    p.copy_with(to_new, Some(&first));
    assert_eq!(p.all(&p.cloud(1, "")).len(), 3);
}

#[test]
fn a_copy_tells_its_password() {
    let mut p = Place::new("tells", 1);
    let key = change_password(&mut p, "first", 0);
    let fits = |p: &Place, word: &str| margib_core::backup::plan::fits_password(&p.backup, &p.memory(), word);
    assert!(!fits(&p, "any").unwrap());
    assert!(p.copy_with(tasks(&p.look()), Some(&key)).is_empty());
    // As on another computer
    fs::remove_dir_all(p.memory()).unwrap();
    assert!(fits(&p, "first").unwrap());
    assert!(fits(&p, "second").is_err());
}

#[test]
fn a_readable_copy_goes_on_in_its_folder() {
    let mut p = Place::new("goes-on", 1);
    let (name, list) = (p.backup.folder.clone(), p.top.join("folders"));
    p.backup.take_folder(&list, &[], true).unwrap();
    assert!(p.copy_with(tasks(&p.look()), None).is_empty());
    p.backup.take_folder(&list, &[], true).unwrap();
    assert_eq!(p.backup.folder, name);
    // Encrypted ones never go there, and readable ones never to them
    change_password(&mut p, "first", 0);
    let coded = p.backup.folder.clone();
    assert_ne!(coded, name);
    p.backup.salt = None;
    p.backup.take_folder(&list, &[coded.clone()], false).unwrap();
    assert!(p.backup.folder != name && p.backup.folder != coded);
}

/// A program that answers like the one of Dropbox: "syncing" for the names in the file `slow`.
fn stand_in(p: &Place) -> PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let program = p.top.join("dropbox");
    let slow = p.top.join("slow");
    write(&slow, "nothing\n", 0);
    let text = format!(
        "#!/bin/sh\nshift\nfor f; do\necho \"$f\" >> '{0}/asked'\nif [ ! -e \"$f\" ]; then echo \"$f: File doesn't exist\"\nelif grep -qxF \"${{f##*/}}\" '{1}'; then echo \"$f: syncing\"\nelse echo \"$f: up to date\"; fi\ndone\n",
        p.top.display(),
        slow.display()
    );
    fs::write(&program, text).unwrap();
    fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).unwrap();
    program
}

impl Place {
    fn sending(&self, program: &Path, n: usize) -> Sending {
        ask_with(program, &self.backup, &self.backup.targets[n], &mut self.look().arrived[n])
    }
}

#[test]
fn sent_means_every_file_of_the_copy() {
    let mut p = Place::new("sent", 2);
    p.backup.targets[1].service = "Nextcloud".into();
    let program = stand_in(&p);
    assert_eq!(p.sending(&program, 0), Sending::Unknown, "nothing was copied yet");
    assert!(p.copy().is_empty());
    assert_eq!([0, 1].map(|n| p.sending(&program, n)), [Sending::Sent, Sending::Unknown]);
    let missing = |p: &Place| p.look().arrived.iter().map(|a| a.missing).collect::<Vec<_>>();
    assert_eq!(missing(&p), [0, 0]);

    // Cancelled after an earlier success: one of two files has come there
    write(&p.home("Projekty/Film.mp4"), "film", 100);
    write(&p.home("Projekty/Budżet.txt"), "longer", 50);
    let film = tasks(&p.look()).into_iter().filter(|t| t.path.ends_with("Film.mp4")).collect();
    assert_eq!(missing(&p), [2, 2]);
    assert!(p.copy_with(film, None).is_empty());
    assert_eq!(missing(&p), [1, 1]);
    assert_eq!(p.sending(&program, 0), Sending::Unknown);
    fs::write(p.top.join("slow"), "Film.mp4\n").unwrap();
    assert_eq!(p.sending(&program, 0), Sending::Left(1), "the new file is asked about, too");

    // Everything is copied, but not yet sent. What is confirmed is not asked about again
    assert!(p.copy().is_empty());
    let mut arrived = p.look().arrived.remove(0);
    assert!(arrived.is_whole && arrived.files.len() == 4);
    let ask = |arrived: &mut _| ask_with(&program, &p.backup, &p.backup.targets[0], arrived);
    assert_eq!(ask(&mut arrived), Sending::Left(1));
    assert_eq!(arrived.files, [Path::new("Projekty/Film.mp4")]);
    fs::write(p.top.join("slow"), "").unwrap();
    assert_eq!(ask(&mut arrived), Sending::Sent);

    // Somebody deletes one file there, and then all of them
    assert!(p.look().is_complete());
    fs::remove_file(p.cloud(0, "Projekty/Film.mp4")).unwrap();
    assert!(!p.look().is_complete());
    assert_eq!(p.sending(&program, 0), Sending::Unknown);
    fs::remove_dir_all(p.cloud(0, "Projekty")).unwrap();
    fs::remove_dir_all(p.cloud(0, "Obrazy")).unwrap();
    assert_eq!(missing(&p), [4, 0]);
    assert_eq!(p.sending(&program, 0), Sending::Unknown);

    // Deleted between the look and the question
    let p = Place::new("sent-later", 1);
    let program = stand_in(&p);
    assert!(p.copy().is_empty());
    let mut arrived = p.look().arrived.remove(0);
    fs::remove_file(p.cloud(0, "Projekty/Budżet.txt")).unwrap();
    assert_eq!(ask_with(&program, &p.backup, &p.backup.targets[0], &mut arrived), Sending::Unknown);
}

#[test]
fn what_cannot_be_copied_is_not_sent() {
    let mut p = Place::new("sent-holes", 1);
    let program = stand_in(&p);
    assert!(p.copy().is_empty());
    // Links are no part of the copy
    std::os::unix::fs::symlink("/etc", p.home("Projekty/link")).unwrap();
    assert_eq!(p.sending(&program, 0), Sending::Sent);
    // A file with passwords waits for an answer
    write(&p.home("Projekty/.env"), "KEY=1", 10);
    assert_eq!(p.sending(&program, 0), Sending::Unknown);
    assert!(!p.look().is_complete());
    p.backup.copies_secrets = Some(false);
    assert_eq!(p.sending(&program, 0), Sending::Sent);
    // The user has left the cloud without this file
    write(&p.home("Projekty/Notatki.md"), "notes", 10);
    assert!(p.copy().is_empty());
    fs::remove_file(p.cloud(0, "Projekty/Notatki.md")).unwrap();
    let mut records = open_records(&p.backup, &p.memory()).unwrap();
    let found = p.look();
    found.lines.iter().for_each(|l| margib_core::backup::look::leave(&p.backup, l, &mut records, &Cancel::default()).unwrap());
    records.iter().for_each(margib_core::www::record::Record::keep);
    assert!(p.look().lines.is_empty() && p.look().arrived[0].missing == 1);
    assert_eq!(p.sending(&program, 0), Sending::Unknown);
    fs::remove_file(p.home("Projekty/Notatki.md")).unwrap();
    assert_eq!(p.sending(&program, 0), Sending::Sent);
    // A folder of the user is not there now
    fs::rename(p.home("Obrazy"), p.home("Elsewhere")).unwrap();
    assert!(!p.look().arrived[0].is_whole);
    assert_eq!(p.sending(&program, 0), Sending::Unknown);
}

#[test]
fn encrypted_files_are_asked_about_by_their_names_there() {
    let mut p = Place::new("sent-coded", 1);
    let key = Key::new("password", [3; 16]).unwrap();
    p.backup.salt = Some(key.salt);
    let program = stand_in(&p);
    assert!(p.copy_with(tasks(&p.look()), Some(&key)).is_empty());
    assert_eq!(p.sending(&program, 0), Sending::Sent);
    assert!(read(p.top.join("asked")).lines().all(|l| l.ends_with(".mgenc")));
}
