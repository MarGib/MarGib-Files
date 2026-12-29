//! What a file tells about itself, and what a camera wrote into a photo.

use crate::Result;
use crate::folder::mode_text;
use crate::names::{date_text_long, grouped, size_text};
use crate::text::t;
use gtk::gdk_pixbuf::Pixbuf;
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

/// Cameras write their data near the beginning
const LOOKED_AT: u64 = 4 << 20;
pub const ORIENTATION: u32 = 0x0112;

/// Names and values, as they are shown.
pub type Rows = Vec<(String, String)>;

/// What a photo tells about itself.
#[derive(Default, Clone, Debug)]
pub struct Photo {
    /// As it was held
    pub size: (i32, i32),
    /// "JPEG"
    pub format: String,
    /// "2026-07-14 12:30:00", on the clock of the camera
    pub taken: String,
    pub rows: Rows,
    pub place: Option<(f64, f64)>,
}

pub fn file(path: &Path) -> Result<Rows> {
    let info = path.metadata()?;
    let mut list = vec![(t("Size").into(), format!("{} ({} B)", size_text(info.len() as i64), grouped(info.len() as i64)))];
    let created = info.created().ok().and_then(|c| c.duration_since(std::time::UNIX_EPOCH).ok());
    if let Some(created) = created {
        list.push((t("Created").into(), date_text_long(created.as_secs() as i64)));
    }
    list.push((t("Modified").into(), date_text_long(info.mtime())));
    list.push((t("Permissions").into(), mode_text(info.mode())));
    Ok(list)
}

/// None for what is not a picture.
pub fn photo(path: &Path) -> Option<Photo> {
    let (format, width, height) = Pixbuf::file_info(path)?;
    let mut bytes = Vec::new();
    File::open(path).ok()?.take(LOOKED_AT).read_to_end(&mut bytes).ok()?;
    let is_heif = format.name().is_some_and(|n| n.starts_with("heif"));
    let mut photo = Photo { size: (width, height), format: format.name().unwrap_or_default().to_uppercase(), ..Photo::default() };
    if let Some(tiff) = find(&bytes).and_then(Tiff::of) {
        photo.read(&tiff);
    }
    if is_heif {
        // One name for three kinds of files
        let ending = path.extension().unwrap_or_default().to_string_lossy().to_uppercase();
        photo.format = if ending == "AVIF" || ending == "HEIC" { ending } else { "HEIF".into() };
    }
    let words = keywords(&bytes);
    if !words.is_empty() {
        photo.rows.push((t("Keywords").into(), words));
    }
    Some(photo)
}

/// Where a photo was taken, from its bytes.
pub fn place(bytes: &[u8]) -> Option<(f64, f64)> {
    let tiff = Tiff::of(find(bytes)?)?;
    let entry = tiff.entries(tiff.number(4, 4)? as usize).find(|e| e.0 == 0x8825)?.1;
    tiff.place(tiff.number(entry + 8, 4)? as usize)
}

/// "35.514200, 24.018000", as maps on the internet read it
pub fn place_text((north, east): (f64, f64)) -> String {
    format!("{north:.6}, {east:.6}")
}

/// Text from a file is written by strangers: no control characters, and not without an end.
pub fn clean(text: &str) -> String {
    text.chars().filter(|c| !c.is_control()).take(500).collect::<String>().trim().to_string()
}

/// The words that programs for photos write into them.
fn keywords(bytes: &[u8]) -> String {
    let at = |from: usize, what: &[u8]| bytes[from..].windows(what.len()).position(|w| w == what).map(|n| from + n);
    let Some(start) = at(0, b"<dc:subject>") else { return String::new() };
    let Some(end) = at(start, b"</dc:subject>") else { return String::new() };
    let text = String::from_utf8_lossy(&bytes[start..end]);
    let words = text.split("<rdf:li>").skip(1).filter_map(|w| w.split('<').next());
    let words = words.map(|w| w.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&amp;", "&"));
    clean(&words.collect::<Vec<_>>().join(", "))
}

/// Year, month, day, hour, minute and second on the clock of the camera, from the beginning of a photo.
pub fn taken(bytes: &[u8]) -> Option<[i32; 6]> {
    let tiff = Tiff::of(find(bytes)?)?;
    let first = tiff.number(4, 4)? as usize;
    let more = tiff.entries(first).find(|e| e.0 == 0x8769).and_then(|e| tiff.number(e.1 + 8, 4))?;
    let entry = tiff.entries(more as usize).find(|e| e.0 == 0x9003)?.1;
    let Value::Text(text) = tiff.value(entry)? else { return None };
    let mut numbers = text.split([':', ' ', '-']).map(str::parse);
    let mut all = [0; 6];
    for one in &mut all {
        *one = numbers.next()?.ok()?;
    }
    Some(all)
}

fn is_start(bytes: &[u8]) -> bool {
    bytes.starts_with(b"II*\0") || bytes.starts_with(b"MM\0*")
}

/// The data are a small TIFF file, in a TIFF by itself, and in other pictures behind the word "Exif".
pub fn find(bytes: &[u8]) -> Option<&[u8]> {
    if is_start(bytes) {
        return Some(bytes);
    }
    bytes.windows(4).enumerate().filter(|(_, w)| w.eq_ignore_ascii_case(b"exif")).find_map(|(at, _)| (at + 4..at + 16).map_while(|n| bytes.get(n..)).find(|b| is_start(b)))
}

/// Numbers and texts with a table in front of them. Nothing in it can be trusted.
pub struct Tiff<'a> {
    pub bytes: &'a [u8],
    pub is_big_first: bool,
}

enum Value {
    Text(String),
    Number(f64),
}

impl<'a> Tiff<'a> {
    pub fn of(bytes: &'a [u8]) -> Option<Self> {
        is_start(bytes).then(|| Tiff { bytes, is_big_first: bytes[0] == b'M' })
    }

    pub fn number(&self, at: usize, size: usize) -> Option<u32> {
        let bytes = self.bytes.get(at..at.checked_add(size)?)?;
        let add = |all: u32, b: &u8| all << 8 | u32::from(*b);
        Some(if self.is_big_first { bytes.iter().fold(0, add) } else { bytes.iter().rev().fold(0, add) })
    }

    /// The entries of one directory: their numbers, and where they lie.
    pub fn entries(&self, at: usize) -> impl Iterator<Item = (u32, usize)> + '_ {
        let count = self.number(at, 2).unwrap_or(0) as usize;
        (0..count).map_while(move |n| {
            let entry = at + 2 + n * 12;
            Some((self.number(entry, 2)?, entry))
        })
    }

    fn value(&self, entry: usize) -> Option<Value> {
        let count = self.number(entry + 4, 4)? as usize;
        match self.number(entry + 2, 2)? {
            2 => {
                let at = if count > 4 { self.number(entry + 8, 4)? as usize } else { entry + 8 };
                let text = String::from_utf8_lossy(self.bytes.get(at..at.checked_add(count.min(1000))?)?).into_owned();
                Some(Value::Text(text.split('\0').next()?.trim().to_string())).filter(|v| !matches!(v, Value::Text(t) if t.is_empty()))
            }
            3 => Some(Value::Number(self.number(entry + 8, 2)?.into())),
            4 => Some(Value::Number(self.number(entry + 8, 4)?.into())),
            5 => {
                let at = self.number(entry + 8, 4)? as usize;
                let (above, below) = (self.number(at, 4)?, self.number(at + 4, 4)?);
                (above > 0 && below > 0).then(|| Value::Number(f64::from(above) / f64::from(below)))
            }
            _ => None,
        }
    }
}

impl Tiff<'_> {
    /// Where the photo was taken: degrees north and east.
    fn place(&self, directory: usize) -> Option<(f64, f64)> {
        let entries: Vec<_> = self.entries(directory).collect();
        let find = |id: u32| entries.iter().find(|e| e.0 == id).map(|e| e.1);
        // Degrees, minutes and seconds as three fractions; the entry before them names the half of the globe
        let degrees = |id: u32, minus: u32, most: f64| {
            let at = self.number(find(id)? + 8, 4)? as usize;
            let part = |n: usize| {
                let (above, below) = (self.number(at + n * 8, 4)?, self.number(at + n * 8 + 4, 4)?);
                (below > 0).then(|| f64::from(above) / f64::from(below))
            };
            let value = part(0)? + part(1)? / 60.0 + part(2)? / 3600.0;
            let is_minus = self.number(find(id - 1)? + 8, 1)? == minus;
            (value <= most).then_some(if is_minus { -value } else { value })
        };
        Some((degrees(2, u32::from(b'S'), 90.0)?, degrees(4, u32::from(b'W'), 180.0)?))
    }
}

impl Photo {
    fn read(&mut self, tiff: &Tiff) {
        let Some(first) = tiff.number(4, 4) else { return };
        let mut entries: Vec<(u32, usize)> = tiff.entries(first as usize).collect();
        if let Some(Value::Number(more)) = entries.iter().find(|e| e.0 == 0x8769).and_then(|e| tiff.value(e.1)) {
            entries.extend(tiff.entries(more as usize));
        }
        let find = |id: u32| entries.iter().find(|e| e.0 == id).and_then(|e| tiff.value(e.1));
        let known: [(u32, &str, fn(f64) -> String); 9] = [
            (0x9003, t("Date taken"), |_| String::new()),
            (0x010F, t("Camera make"), |_| String::new()),
            (0x0110, t("Camera model"), |_| String::new()),
            (0xA434, t("Lens"), |_| String::new()),
            (0x829A, t("Exposure"), |s| if s < 1.0 { format!("1/{:.0} s", 1.0 / s) } else { format!("{} s", (s * 10.0).round() / 10.0) }),
            (0x829D, t("Aperture"), |f| format!("f/{f:.1}")),
            (0x8827, "ISO", |iso| format!("{iso}")),
            (0x920A, t("Focal length"), |mm| format!("{} mm", (mm * 10.0).round() / 10.0)),
            (0x010E, t("Description"), |_| String::new()),
        ];
        for (id, name, show) in known {
            let text = match find(id) {
                // Cameras write 2026:07:14 12:30:00
                Some(Value::Text(text)) if id == 0x9003 => {
                    self.taken = clean(&text.replacen(':', "-", 2));
                    self.taken.clone()
                }
                Some(Value::Text(text)) => clean(&text),
                Some(Value::Number(number)) => show(number),
                None => continue,
            };
            if !text.is_empty() {
                self.rows.push((name.to_string(), text));
            }
        }
        if let Some(Value::Number(at)) = find(0x8825) {
            self.place = tiff.place(at as usize);
        }
        // Five to eight lie on a side. What reads HEIF has turned them already.
        if !self.format.starts_with("HEIF")
            && let Some(Value::Number(5.0..=8.0)) = find(ORIENTATION)
        {
            self.size = (self.size.1, self.size.0);
        }
    }
}
