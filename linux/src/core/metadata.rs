//! What a file tells about itself, and what a camera wrote into a photo.

use crate::Result;
use crate::folder::mode_text;
use crate::names::{date_text_long, display_name, grouped, size_text};
use crate::text::t;
use gtk::gdk_pixbuf::Pixbuf;
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

/// Cameras write their data near the beginning
const LOOKED_AT: u64 = 4 << 20;

pub fn read(path: &Path) -> Result<Vec<(String, String)>> {
    let info = path.metadata()?;
    let mut list = vec![
        (t("Name").into(), display_name(path)),
        (t("Folder").into(), path.parent().unwrap_or(path).display().to_string()),
        (t("Size").into(), format!("{} ({} B)", size_text(info.len() as i64), grouped(info.len() as i64))),
    ];
    let created = info.created().ok().and_then(|c| c.duration_since(std::time::UNIX_EPOCH).ok());
    if let Some(created) = created {
        list.push((t("Created").into(), date_text_long(created.as_secs() as i64)));
    }
    list.push((t("Modified").into(), date_text_long(info.mtime())));
    list.push((t("Permissions").into(), mode_text(info.mode())));
    if let Some((_, width, height)) = Pixbuf::file_info(path) {
        list.push((t("Dimensions").into(), format!("{width} × {height} px")));
        let mut bytes = Vec::new();
        if File::open(path)?.take(LOOKED_AT).read_to_end(&mut bytes).is_ok() {
            list.extend(photo(&bytes));
        }
    }
    Ok(list)
}

/// Year, month, day, hour, minute and second on the clock of the camera, from the beginning of a photo.
pub fn taken(bytes: &[u8]) -> Option<[i32; 6]> {
    let tiff = Tiff::of(find(bytes)?);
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

/// The data are a small TIFF file, in a TIFF by itself, and in other pictures behind the word "Exif".
fn find(bytes: &[u8]) -> Option<&[u8]> {
    let is_start = |b: &[u8]| b.starts_with(b"II*\0") || b.starts_with(b"MM\0*");
    if is_start(bytes) {
        return Some(bytes);
    }
    bytes.windows(4).enumerate().filter(|(_, w)| w.eq_ignore_ascii_case(b"exif")).find_map(|(at, _)| (at + 4..at + 16).map_while(|n| bytes.get(n..)).find(|b| is_start(b)))
}

struct Tiff<'a> {
    bytes: &'a [u8],
    is_big_first: bool,
}

enum Value {
    Text(String),
    Number(f64),
}

impl<'a> Tiff<'a> {
    fn of(bytes: &'a [u8]) -> Self {
        Tiff { bytes, is_big_first: bytes[0] == b'M' }
    }

    fn number(&self, at: usize, size: usize) -> Option<u32> {
        let bytes = self.bytes.get(at..at.checked_add(size)?)?;
        let add = |all: u32, b: &u8| all << 8 | u32::from(*b);
        Some(if self.is_big_first { bytes.iter().fold(0, add) } else { bytes.iter().rev().fold(0, add) })
    }

    /// The entries of one directory: their numbers, and where they lie.
    fn entries(&self, at: usize) -> impl Iterator<Item = (u32, usize)> + '_ {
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
    /// Where the photo was taken, as maps on the internet read it.
    fn place(&self, directory: usize) -> Option<String> {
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
        Some(format!("{:.6}, {:.6}", degrees(2, u32::from(b'S'), 90.0)?, degrees(4, u32::from(b'W'), 180.0)?))
    }
}

fn photo(bytes: &[u8]) -> Vec<(String, String)> {
    let Some(bytes) = find(bytes) else { return Vec::new() };
    let tiff = Tiff::of(bytes);
    let Some(first) = tiff.number(4, 4) else { return Vec::new() };
    let mut entries: Vec<(u32, usize)> = tiff.entries(first as usize).collect();
    if let Some(Value::Number(more)) = entries.iter().find(|e| e.0 == 0x8769).and_then(|e| tiff.value(e.1)) {
        entries.extend(tiff.entries(more as usize));
    }
    let known: [(u32, &str, fn(f64) -> String); 8] = [
        (0x9003, t("Date taken"), |_| String::new()),
        (0x010F, t("Camera make"), |_| String::new()),
        (0x0110, t("Camera model"), |_| String::new()),
        (0xA434, t("Lens"), |_| String::new()),
        (0x829A, t("Exposure"), |s| if s < 1.0 { format!("1/{:.0} s", 1.0 / s) } else { format!("{} s", (s * 10.0).round() / 10.0) }),
        (0x829D, t("Aperture"), |f| format!("f/{f:.1}")),
        (0x8827, "ISO", |iso| format!("{iso}")),
        (0x920A, t("Focal length"), |mm| format!("{} mm", (mm * 10.0).round() / 10.0)),
    ];
    let one = |(id, name, show): &(u32, &str, fn(f64) -> String)| {
        let text = match tiff.value(entries.iter().find(|e| e.0 == *id)?.1)? {
            // Cameras write 2026:07:14 12:30:00
            Value::Text(text) if *id == 0x9003 => text.replacen(':', "-", 2),
            Value::Text(text) => text,
            Value::Number(number) => show(number),
        };
        (!text.is_empty()).then(|| (name.to_string(), text))
    };
    let place = entries.iter().find(|e| e.0 == 0x8825).and_then(|e| match tiff.value(e.1)? {
        Value::Number(at) => tiff.place(at as usize),
        Value::Text(_) => None,
    });
    known.iter().filter_map(one).chain(place.map(|p| (t("Coordinates").to_string(), p))).collect()
}
