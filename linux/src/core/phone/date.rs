//! When a photo was taken: from its content, from its name, or from the date of the file.

use crate::metadata;
use gtk::glib;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};

/// Cameras write their data near the beginning
const LOOKED_AT: u64 = 4 << 20;
/// Films count seconds from the year 1904
const FROM_1904: i64 = 2_082_844_800;

/// Seconds of a date as it was on the clock of the camera.
fn local(year: i32, month: i32, day: i32, hour: i32, minute: i32, second: i32) -> Option<i64> {
    let date = glib::DateTime::from_local(year, month, day, hour, minute, second.min(59).into()).ok()?.to_unix();
    is_likely(date).then_some(date)
}

/// From 1990 until tomorrow; other dates are clocks that were never set.
pub fn is_likely(date: i64) -> bool {
    let now = glib::DateTime::now_local().map_or(i64::MAX, |d| d.to_unix());
    (631_152_000..=now.saturating_add(86_400)).contains(&date)
}

/// `20260714_101512`, `IMG-20260714-WA0001`, `Screenshot 2026-07-14 at 10.15.12`
pub fn of_name(name: &str) -> Option<i64> {
    let bytes = name.as_bytes();
    let number = |at: usize, length: usize| -> Option<i32> {
        let digits = bytes.get(at..at + length)?;
        digits.iter().try_fold(0, |all, b| b.is_ascii_digit().then(|| all * 10 + i32::from(b - b'0')))
    };
    let is_digit = |at: usize| bytes.get(at).is_some_and(u8::is_ascii_digit);
    let is_mark = |at: usize| matches!(bytes.get(at), Some(b'-' | b'_' | b'.'));
    (0..bytes.len()).find_map(|at| {
        if at > 0 && is_digit(at - 1) {
            return None;
        }
        let year = number(at, 4)?;
        let step = usize::from(is_mark(at + 4));
        let (month, day) = (number(at + 4 + step, 2)?, number(at + 6 + 2 * step, 2)?);
        let end = at + 8 + 2 * step;
        if step == 1 && !is_mark(at + 7) {
            return None;
        }
        // The time may follow; more digits are a number that only looks like a date
        let time = (end..=end + 4).find(|n| is_digit(*n)).and_then(|t| {
            let step = usize::from(!is_digit(t + 2));
            Some((number(t, 2)?, number(t + 2 + step, 2)?, number(t + 4 + 2 * step, 2)?)).filter(|(h, m, s)| *h < 24 && *m < 60 && *s < 60)
        });
        if is_digit(end) && time.is_none() {
            return None;
        }
        let (hour, minute, second) = time.unwrap_or((12, 0, 0));
        local(year, month, day, hour, minute, second)
    })
}

/// What the camera wrote into the photo or the film.
pub fn of_content(file: &mut File) -> Option<i64> {
    let mut start = Vec::new();
    file.seek(SeekFrom::Start(0)).ok()?;
    file.take(LOOKED_AT).read_to_end(&mut start).ok()?;
    let is_film =
        start.get(4..8) == Some(b"ftyp") && !matches!(start.get(8..12), Some(b"heic" | b"heix" | b"mif1" | b"msf1" | b"avif" | b"hevc")) || start.get(4..8) == Some(b"moov");
    if is_film {
        return film(file);
    }
    let [year, month, day, hour, minute, second] = metadata::taken(&start)?;
    local(year, month, day, hour, minute, second)
}

/// The date in the box `mvhd` inside of `moov`, which often lies at the end of a film.
fn film(file: &mut File) -> Option<i64> {
    let end = file.metadata().ok()?.len();
    let (mut at, mut end) = (0, end);
    // A film has only a few boxes on each of the two levels
    for _ in 0..200 {
        let mut head = [0; 16];
        file.seek(SeekFrom::Start(at)).ok()?;
        file.read_exact(&mut head[..8]).ok()?;
        let mut size = u64::from(u32::from_be_bytes(head[..4].try_into().ok()?));
        let mut inside = at + 8;
        if size == 1 {
            file.read_exact(&mut head[8..]).ok()?;
            size = u64::from_be_bytes(head[8..].try_into().ok()?);
            inside = at + 16;
        }
        match &head[4..8] {
            b"moov" => {
                end = if size == 0 { end } else { at.checked_add(size)?.min(end) };
                at = inside;
                continue;
            }
            b"mvhd" => {
                let mut data = [0; 12];
                file.seek(SeekFrom::Start(inside)).ok()?;
                file.read_exact(&mut data).ok()?;
                let seconds = if data[0] == 1 { u64::from_be_bytes(data[4..12].try_into().ok()?) as i64 } else { u32::from_be_bytes(data[4..8].try_into().ok()?).into() };
                return Some(seconds.checked_sub(FROM_1904)?).filter(|d| is_likely(*d));
            }
            _ => {}
        }
        if size < 8 {
            return None;
        }
        at = at.checked_add(size).filter(|a| *a < end)?;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_in_names() {
        let text = |name: &str| of_name(name).map(|d| glib::DateTime::from_unix_local(d).unwrap().format("%Y-%m-%d %H:%M:%S").unwrap().to_string());
        for (name, date) in [
            ("20250714_101512.jpg", "2025-07-14 10:15:12"),
            ("IMG-20250714-WA0001.jpg", "2025-07-14 12:00:00"),
            ("Screenshot_2025-07-14-10-15-12-123_app.png", "2025-07-14 10:15:12"),
            ("Screenshot 2025-07-14 at 10.15.12.png", "2025-07-14 10:15:12"),
            ("PXL_20250714_101512345.mp4", "2025-07-14 10:15:12"),
            ("signal-2025-07-14-101512.jpeg", "2025-07-14 10:15:12"),
        ] {
            assert_eq!(text(name).as_deref(), Some(date), "{name}");
        }
        for name in ["IMG_1234.JPG", "20251499.jpg", "19010101.jpg", "120250714.jpg", "2025071412.jpg", "99991231_101010.jpg", "", "żółw.jpg"] {
            assert_eq!(text(name), None, "{name}");
        }
    }
}
