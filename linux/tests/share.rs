//! Copies for somebody else: what may be in them and what may not.

use gtk::gdk_pixbuf::{Colorspace, Pixbuf};
use margib_core::metadata;
use margib_core::share::clean::{clean, is_moving};
use margib_core::share::places::{MOST, Places};
use margib_core::share::{Body, Wish, prepare};
use std::path::{Path, PathBuf};

const CLEAN: Wish = Wish { is_small: false, is_clean: true };

struct Folder(PathBuf);

impl Folder {
    fn new(name: &str) -> Folder {
        let path = std::env::temp_dir().join(format!("margib-share-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        Folder(path)
    }
    fn write(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.0.join(name);
        std::fs::write(&path, bytes).unwrap();
        path
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Orientation, camera, date, and a place on Crete.
fn exif() -> Vec<u8> {
    let mut entries = Vec::new();
    let mut data = Vec::new();
    let entry = |id: u16, kind: u16, count: u32, value: u32| [&id.to_le_bytes()[..], &kind.to_le_bytes(), &count.to_le_bytes(), &value.to_le_bytes()].concat();
    let end = |list: Vec<Vec<u8>>| [&(list.len() as u16).to_le_bytes()[..], &list.concat(), &[0; 4]].concat();
    let data_at = 200u32;
    let mut put = |bytes: &[u8]| {
        let at = data_at + data.len() as u32;
        data.extend_from_slice(bytes);
        at
    };
    let camera = put(b"SecretCam\0\0\0");
    let date = put(b"2026:07:14 12:30:00\0");
    let zone = put(b"+03:00\0\0");
    let degrees = |d: [u32; 6]| d.iter().flat_map(|n| n.to_le_bytes()).collect::<Vec<u8>>();
    let north = put(&degrees([35, 1, 16, 1, 0, 1]));
    let east = put(&degrees([23, 1, 32, 1, 0, 1]));
    entries.extend(b"II*\0\x08\0\0\0");
    let first = 2 + 4 * 12 + 4;
    entries.extend(end(vec![entry(0x010F, 2, 10, camera), entry(0x0112, 3, 1, 6), entry(0x8769, 4, 1, 8 + first), entry(0x8825, 4, 1, 8 + first + 30)]));
    entries.extend(end(vec![entry(0x9003, 2, 20, date), entry(0x9011, 2, 7, zone)]));
    let n = u32::from(b'N');
    let e = u32::from(b'E');
    entries.extend(end(vec![entry(1, 2, 2, n), entry(2, 5, 3, north), entry(3, 2, 2, e), entry(4, 5, 3, east)]));
    entries.resize(data_at as usize, 0);
    entries.extend(data);
    entries
}

fn picture(width: i32, height: i32, has_alpha: bool) -> Pixbuf {
    let picture = Pixbuf::new(Colorspace::Rgb, has_alpha, 8, width, height).unwrap();
    picture.fill(0x336699ff);
    picture.new_subpixbuf(0, 0, width / 2, height / 2).fill(if has_alpha { 0xff000080 } else { 0xff0000ff });
    picture
}

/// A photo as a phone makes it: with its data, a comment, and a film behind the end.
fn photo(width: i32, height: i32) -> Vec<u8> {
    let jpeg = picture(width, height, false).save_to_bufferv("jpeg", &[]).unwrap();
    let head = 4 + usize::from(u16::from_be_bytes([jpeg[4], jpeg[5]]));
    let data = [b"Exif\0\0", &exif()[..]].concat();
    let segment = |mark: u8, data: &[u8]| [&[0xFF, mark], &((data.len() + 2) as u16).to_be_bytes()[..], data].concat();
    [&jpeg[..head], &segment(0xE1, &data), &segment(0xE1, b"http://ns.adobe.com/xap/1.0/\0SECRET"), &segment(0xFE, b"SECRET"), &jpeg[head..], b"SECRET film"].concat()
}

fn has(bytes: &[u8], text: &str) -> bool {
    bytes.windows(text.len()).any(|w| w == text.as_bytes())
}

fn pixels(bytes: &[u8]) -> Vec<u8> {
    let folder = Folder::new(&format!("pixels-{:p}", bytes));
    let path = folder.write("p", bytes);
    Pixbuf::from_file(path).unwrap().read_pixel_bytes().to_vec()
}

fn bytes_of(body: &Body) -> &[u8] {
    match body {
        Body::Bytes(bytes) => bytes,
        Body::Same(_) => panic!("The file itself would be sent"),
    }
}

fn is_same(body: &Body, path: &Path) -> bool {
    matches!(body, Body::Same(p) if p == path)
}

#[test]
fn a_clean_photo_keeps_only_the_picture_the_date_and_how_it_was_held() {
    let photo = photo(64, 40);
    assert!(metadata::place(&photo).is_some(), "The example has to have a place");
    let copy = clean(&photo).unwrap();
    assert!(metadata::place(&copy).is_none());
    assert!(!has(&copy, "Secret") && !has(&copy, "SECRET"));
    assert!(has(&copy, "+03:00"));
    assert_eq!(metadata::taken(&copy), Some([2026, 7, 14, 12, 30, 0]));
    assert_eq!(pixels(&copy), pixels(&photo));
    let folder = Folder::new("held");
    let path = folder.write("a.jpg", &copy);
    assert_eq!(Pixbuf::from_file(&path).unwrap().apply_embedded_orientation().unwrap().width(), 40);
    // Once more there is nothing left to take away
    assert_eq!(clean(&copy).unwrap(), copy);
}

#[test]
fn damaged_files_are_refused_and_never_a_reason_to_stop() {
    let photo = photo(48, 48);
    let png = picture(24, 24, true).save_to_bufferv("png", &[]).unwrap();
    for whole in [&photo, &png] {
        let end = if whole[0] == 0xFF { whole.len() - 14 } else { whole.len() };
        for length in 3..end {
            assert!(clean(&whole[..length]).is_none(), "cut at {length}");
        }
        let mut seed = 1u64;
        for _ in 0..4000 {
            let mut bytes = whole.clone();
            for _ in 0..3 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                let at = (seed >> 33) as usize % bytes.len();
                bytes[at] = (seed >> 20) as u8;
            }
            // Data of the camera that call themselves a table are data for the picture
            let is_table = bytes.windows(10).any(|w| w[0] == 0xFF && matches!(w[1], 0xC0..=0xDF) && w[4..].starts_with(b"Exif"));
            if let Some(copy) = clean(&bytes).filter(|_| !is_table) {
                assert!(!has(&copy, "SecretCam"));
            }
            is_moving(&bytes);
        }
    }
    assert!(clean(b"").is_none() && clean(b"\xFF\xD8\xFF").is_none() && clean(b"RIFF\xFF\xFF\xFF\xFFWEBPVP8 ").is_none());
}

#[test]
fn a_large_photo_becomes_smaller_and_stands_upright() {
    let folder = Folder::new("large");
    let path = folder.write("Beach.jpg", &photo(3000, 1500));
    let before = std::fs::read(&path).unwrap();
    let ready = prepare(&path, Wish { is_small: true, is_clean: true }).unwrap();
    let copy = bytes_of(&ready.body);
    assert_eq!((ready.name.as_str(), ready.has_place), ("Beach.jpg", false));
    let made = Pixbuf::from_file(folder.write("made.jpg", copy)).unwrap();
    assert_eq!((made.width(), made.height()), (1024, 2048));
    assert_eq!(metadata::taken(copy), Some([2026, 7, 14, 12, 30, 0]));
    assert!(!has(copy, "Secret") && metadata::place(copy).is_none());
    // With its data when the user wants that, but turned only once
    let ready = prepare(&path, Wish { is_small: true, is_clean: false }).unwrap();
    let copy = bytes_of(&ready.body);
    assert!(ready.has_place && metadata::place(copy).is_some());
    let made = Pixbuf::from_file(folder.write("made.jpg", copy)).unwrap();
    assert_eq!(made.apply_embedded_orientation().unwrap().width(), 1024);
    assert_eq!(std::fs::read(&path).unwrap(), before);
}

#[test]
fn a_small_photo_is_not_made_anew() {
    let folder = Folder::new("small");
    let path = folder.write("a.jpg", &photo(400, 300));
    let ready = prepare(&path, Wish { is_small: true, is_clean: true }).unwrap();
    assert_eq!(bytes_of(&ready.body), clean(&std::fs::read(&path).unwrap()).unwrap());
    let ready = prepare(&path, Wish { is_small: true, is_clean: false }).unwrap();
    assert!(is_same(&ready.body, &path) && ready.has_place);
}

#[test]
fn other_kinds_become_what_everybody_can_open() {
    let folder = Folder::new("kinds");
    let plain = folder.write("scan.tiff", &picture(50, 30, false).save_to_bufferv("tiff", &[]).unwrap());
    let ready = prepare(&plain, CLEAN).unwrap();
    assert_eq!(ready.name, "scan.jpg");
    assert!(bytes_of(&ready.body).starts_with(&[0xFF, 0xD8]));
    let clear = folder.write("logo.tiff", &picture(50, 30, true).save_to_bufferv("tiff", &[]).unwrap());
    let ready = prepare(&clear, CLEAN).unwrap();
    assert_eq!(ready.name, "logo.png");
    assert!(bytes_of(&ready.body).starts_with(b"\x89PNG"));
    let film = folder.write("film.mp4", b"film");
    assert!(is_same(&prepare(&film, CLEAN).unwrap().body, &film));
    let broken = folder.write("broken.heic", b"no picture");
    assert!(prepare(&broken, CLEAN).is_none());
}

#[test]
fn places_stand_where_the_user_put_them() {
    let mut places = Places::read(&[]);
    assert_eq!(places.chosen.len(), MOST);
    assert!(!places.toggle("telegram"), "There are six already");
    assert!(places.toggle("x") && places.toggle("telegram"));
    places.put("telegram", 0);
    assert_eq!(places.chosen[..2], ["telegram", "messenger"]);
    for wrong in ["http://a.pl", "https://", "javascript:alert(1)", "file:///etc/passwd", "a.pl", "https://a b"] {
        assert!(!places.add("Own", wrong), "{wrong}");
    }
    assert!(places.add("My page", "https://example.org/new") && places.add("Program", "/usr/bin/my program"));
    places.toggle("keep");
    assert!(places.toggle("https://example.org/new"));
    assert_eq!(Places::read(&places.lines()), places);
    places.remove("https://example.org/new");
    assert!(!places.is_chosen("https://example.org/new"));
    // Nothing chosen is also a choice
    places.chosen.clear();
    assert!(Places::read(&places.lines()).chosen.is_empty());
}

#[test]
fn nothing_stays_after_cancelling() {
    let f = Folder::new("cancel");
    let folder = f.0.join("To Send/now");
    std::fs::create_dir_all(&folder).unwrap();
    let (copy, own) = (folder.join("copy.jpg"), f.write("own.jpg", b"x"));
    std::fs::write(&copy, b"y").unwrap();
    margib_core::share::discard(&folder, &[copy, own.clone()]);
    assert!(own.exists(), "the file of the user is no copy");
    assert!(!f.0.join("To Send").exists());

    // What somebody else has put there stays
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("other.txt"), b"z").unwrap();
    margib_core::share::discard(&folder, &[]);
    assert!(folder.join("other.txt").exists());
}
