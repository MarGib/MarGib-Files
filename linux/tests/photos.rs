//! Photos from a phone or a card, with folders in their place.

use gtk::gio;
use gtk::prelude::*;
use margib_core::photos::{Import, Progress, Report, Source, is_photo};
use std::cell::RefCell;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

struct Place(PathBuf);

impl Place {
    fn new(name: &str) -> Self {
        let at = std::env::temp_dir().join(format!("margib-photos-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        Place(at)
    }
    /// July 14, 2026, at noon
    fn write(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.0.join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, bytes).unwrap();
        fs::File::options().write(true).open(&path).unwrap().set_modified(UNIX_EPOCH + Duration::from_secs(1_784_030_400)).unwrap();
        path
    }
    fn names(&self, folder: &str) -> Vec<String> {
        let mut names: Vec<_> = fs::read_dir(self.0.join(folder)).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect();
        names.sort();
        names
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn import(from: &Path, to: &Path, is_phone: bool, tell: &dyn Fn(Progress)) -> Report {
    let source = Source { address: gio::File::for_path(from).uri().into(), is_phone, is_connected: Default::default() };
    source.is_connected.store(true, std::sync::atomic::Ordering::Relaxed);
    let cancel = gio::Cancellable::new();
    let mut import = Import::new(&source, to, true, tell, &cancel);
    import.pause = Duration::from_millis(50);
    import.run().unwrap()
}

#[test]
fn photos_go_to_months_once() {
    let p = Place::new("months");
    let (from, to) = (p.0.join("card"), p.0.join("to"));
    p.write("card/DCIM/100/IMG_1.JPG", b"first photo");
    p.write("card/DCIM/101/IMG_1.JPG", b"another photo with the same name");
    p.write("card/DCIM/101/film.mov", b"a film");
    p.write("card/DCIM/.thumbnails/IMG_1.JPG", b"small");
    p.write("card/notes.txt", b"no photo");
    // The beginning of this one is already there, so only the rest is read
    p.write("to/2026-07/film.mov.6.part", b"A f");
    let report = import(&from, &to, false, &|_| {});
    assert_eq!((report.copied, report.skipped, report.missed.len()), (3, 0, 0));
    assert_eq!(p.names("to/2026-07"), ["IMG_1 (1).JPG", "IMG_1.JPG", "film.mov"]);
    assert_eq!(fs::read(to.join("2026-07/film.mov")).unwrap(), b"A film");
    let report = import(&from, &to, false, &|_| {});
    assert_eq!((report.copied, report.skipped), (0, 3));
}

#[test]
fn only_folders_with_photos_of_a_phone() {
    let p = Place::new("phone");
    p.write("phone/Internal storage/DCIM/Camera/a.jpg", b"1");
    p.write("phone/Internal storage/Pictures/b.png", b"2");
    p.write("phone/Internal storage/Android/icon.png", b"3");
    p.write("phone/Card/other/c.jpg", b"4");
    let report = import(&p.0.join("phone"), &p.0.join("to"), true, &|_| {});
    assert_eq!((report.copied, p.names("to/2026-07")), (3, ["a.jpg", "b.png", "c.jpg"].map(String::from).to_vec()));
}

#[test]
fn waits_for_a_loose_cable() {
    let p = Place::new("cable");
    let (card, away) = (p.0.join("card"), p.0.join("away"));
    (0..40).for_each(|n| drop(p.write(&format!("card/{n:02}.jpg"), &[n; 5000])));
    fs::rename(&card, &away).unwrap();
    let waited = RefCell::new(0);
    // Comes back after it was asked for twice
    let report = import(&card, &p.0.join("to"), false, &|progress| {
        if progress.is_waiting {
            *waited.borrow_mut() += 1;
            if *waited.borrow() == 2 {
                fs::rename(&away, &card).unwrap();
            }
        }
    });
    assert_eq!((report.copied, *waited.borrow()), (40, 2));
}

#[test]
fn stops_when_told() {
    let p = Place::new("stop");
    p.write("card/a.jpg", b"1");
    let source = Source { address: gio::File::for_path(p.0.join("card")).uri().into(), is_phone: false, is_connected: Default::default() };
    let cancel = gio::Cancellable::new();
    cancel.cancel();
    assert!(Import::new(&source, &p.0.join("to"), false, &|_| {}, &cancel).run().unwrap().is_cancelled);
}

#[test]
fn names_of_photos() {
    assert!(is_photo("a.HEIC") && is_photo("b.jpeg") && !is_photo("c.txt") && !is_photo(".d.jpg") && !is_photo("jpg"));
}
