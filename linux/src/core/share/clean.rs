//! The copy of a photo without what nobody has to know. Only what is listed here goes into it, everything else stays
//! behind, and the picture itself is not touched:
//!   JPEG: picture data, color profile, orientation, date taken
//!   PNG and WebP: picture data, color, transparency, animation

use crate::metadata::{ORIENTATION, Tiff};
use std::ops::Range;

const EXIF: &[u8] = b"Exif\0\0";
const MORE: u32 = 0x8769;
const TAKEN: u32 = 0x9003;
const TIME_ZONE: u32 = 0x9011;

/// The two texts and the orientation that may stay.
#[derive(Default, Clone, PartialEq, Debug)]
pub struct Kept {
    pub orientation: Option<u16>,
    taken: Option<Vec<u8>>,
    time_zone: Option<Vec<u8>>,
}

impl Kept {
    /// Anything odd counts as missing.
    pub fn read(tiff: &[u8]) -> Kept {
        let mut kept = Kept::default();
        let Some(tiff) = Tiff::of(tiff) else { return kept };
        let text = |entry: usize, size: u32| {
            let is_right = tiff.number(entry + 2, 2) == Some(2) && tiff.number(entry + 4, 4) == Some(size);
            let at = tiff.number(entry + 8, 4).filter(|_| is_right)? as usize;
            let text = tiff.bytes.get(at..at.checked_add(size as usize)?)?;
            text.iter().all(|c| b"0123456789: +-\0".contains(c)).then(|| text.to_vec())
        };
        let Some(first) = tiff.number(4, 4) else { return kept };
        for (id, entry) in tiff.entries(first as usize) {
            let kind = tiff.number(entry + 2, 2);
            if id == ORIENTATION && kind == Some(3) {
                kept.orientation = tiff.number(entry + 8, 2).filter(|v| (2..=8).contains(v)).map(|v| v as u16);
            } else if id == MORE && kind == Some(4) {
                for (id, entry) in tiff.entries(tiff.number(entry + 8, 4).unwrap_or(u32::MAX) as usize) {
                    match id {
                        TAKEN => kept.taken = text(entry, 20),
                        TIME_ZONE => kept.time_zone = text(entry, 7),
                        _ => {}
                    }
                }
            }
        }
        kept
    }

    /// A new, small block with nothing but these fields.
    fn block(&self) -> Vec<u8> {
        let texts: Vec<_> = [(TAKEN, &self.taken), (TIME_ZONE, &self.time_zone)].into_iter().filter_map(|(id, text)| Some((id, text.as_ref()?))).collect();
        let entry = |id: u32, kind: u16, count: u32, value: [u8; 4]| [&(id as u16).to_be_bytes()[..], &kind.to_be_bytes(), &count.to_be_bytes(), &value].concat();
        let mut first = Vec::new();
        if let Some(turned) = self.orientation {
            let [high, low] = turned.to_be_bytes();
            first.push(entry(ORIENTATION, 3, 1, [high, low, 0, 0]));
        }
        let second = 8 + 2 + 12 * (first.len() + usize::from(!texts.is_empty())) + 4;
        if !texts.is_empty() {
            first.push(entry(MORE, 4, 1, (second as u32).to_be_bytes()));
        }
        if first.is_empty() {
            return Vec::new();
        }
        let mut out = [b"MM\0*\0\0\0\x08", &(first.len() as u16).to_be_bytes()[..], &first.concat(), &[0; 4]].concat();
        if !texts.is_empty() {
            let (data_at, mut entries, mut data) = (second + 2 + 12 * texts.len() + 4, Vec::new(), Vec::new());
            for (id, text) in &texts {
                entries.extend(entry(*id, 2, text.len() as u32, ((data_at + data.len()) as u32).to_be_bytes()));
                data.extend_from_slice(text);
                data.resize(data.len().next_multiple_of(2), 0);
            }
            out = [&out[..], &(texts.len() as u16).to_be_bytes(), &entries, &[0; 4], &data].concat();
        }
        out
    }
}

/// None when the file cannot be read safely. Then it must not be sent.
pub fn clean(bytes: &[u8]) -> Option<Vec<u8>> {
    match bytes {
        [0xFF, 0xD8, 0xFF, ..] => jpeg(bytes),
        [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1A, b'\n', ..] => png(bytes),
        _ if is_webp(bytes) => webp(bytes),
        _ => None,
    }
}

pub fn is_webp(bytes: &[u8]) -> bool {
    bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP")
}

/// A picture that moves cannot be made smaller here.
pub fn is_moving(bytes: &[u8]) -> bool {
    match bytes {
        [b'G', b'I', b'F', b'8', ..] => true,
        [0x89, b'P', b'N', b'G', ..] => chunks(bytes).map_while(Result::ok).any(|c| c.0 == *b"acTL"),
        _ => is_webp(bytes) && bytes.get(12..16) == Some(b"VP8X") && bytes.get(20).is_some_and(|flags| flags & 2 != 0),
    }
}

/// A segment with its mark, or the picture data. None where the file is damaged.
struct Segment {
    mark: u8,
    all: Range<usize>,
}

/// The segments of a JPEG up to its end mark. Behind that, phones add films, second pictures and their own data.
fn segments(bytes: &[u8]) -> Option<Vec<Segment>> {
    let (mut list, mut at) = (Vec::new(), 2);
    loop {
        while bytes.get(at..at + 2)? == [0xFF, 0xFF] {
            at += 1;
        }
        let mark = *bytes.get(at + 1).filter(|_| bytes[at] == 0xFF)?;
        let size = usize::from(u16::from_be_bytes([*bytes.get(at + 2)?, *bytes.get(at + 3)?]));
        if size < 2 || mark == 0xD9 || at + 2 + size > bytes.len() {
            return None;
        }
        list.push(Segment { mark, all: at..at + 2 + size });
        at += 2 + size;
        if mark != 0xDA {
            continue;
        }
        let start = at;
        let next = loop {
            at += bytes.get(at..)?.iter().position(|b| *b == 0xFF)?;
            match *bytes.get(at + 1)? {
                0 | 0xD0..=0xD7 => at += 2,
                0xFF => at += 1,
                next => break next,
            }
        };
        list.push(Segment { mark: 0, all: start..at });
        if next == 0xD9 {
            return Some(list);
        }
    }
}

fn jpeg(bytes: &[u8]) -> Option<Vec<u8>> {
    let (mut head, mut body, mut kept) = (Vec::new(), Vec::new(), Kept::default());
    for Segment { mark, all } in segments(bytes)? {
        let segment = &bytes[all];
        let content = segment.get(4..).unwrap_or_default();
        let is_kept = match mark {
            0xE1 if content.starts_with(EXIF) && kept == Kept::default() => {
                kept = Kept::read(&content[6..]);
                false
            }
            0xE0 if content.starts_with(b"JFIF\0") && head.is_empty() => {
                // Without the small picture inside
                head = [b"\xFF\xE0\0\x10", content.get(..12)?, &[0; 2]].concat();
                false
            }
            0xE2 => content.starts_with(b"ICC_PROFILE\0"),
            0xEE => content.starts_with(b"Adobe"),
            // Tables, sizes and the picture data
            _ => matches!(mark, 0 | 0xC0..=0xCF | 0xDA..=0xDF),
        };
        if is_kept {
            body.extend_from_slice(segment);
        }
    }
    Some([&[0xFF, 0xD8], &head[..], &segment_of(&kept.block()), &body, &[0xFF, 0xD9]].concat())
}

fn segment_of(tiff: &[u8]) -> Vec<u8> {
    if tiff.is_empty() {
        return Vec::new();
    }
    [&[0xFF, 0xE1], &((tiff.len() + EXIF.len() + 2) as u16).to_be_bytes()[..], EXIF, tiff].concat()
}

/// The data of the camera in a JPEG, as they are.
pub fn exif_of(bytes: &[u8]) -> Option<&[u8]> {
    segments(bytes)?.into_iter().filter(|s| s.mark == 0xE1).find_map(|s| bytes[s.all].get(4..)?.strip_prefix(EXIF))
}

/// Gives a JPEG that was just made what a photo tells about itself: either what may stay, or everything.
pub fn add_exif(jpeg: &[u8], tiff: &[u8], all: bool) -> Vec<u8> {
    let tiff = if all {
        // The picture was turned already
        let mut tiff = tiff[..tiff.len().min(65_000)].to_vec();
        let turned = Tiff::of(&tiff).and_then(|t| Some((t.entries(t.number(4, 4)? as usize).find(|e| e.0 == ORIENTATION)?.1 + 8, t.is_big_first)));
        if let Some((at, is_big_first)) = turned
            && let Some(value) = tiff.get_mut(at..at + 2)
        {
            value.copy_from_slice(&if is_big_first { [0, 1] } else { [1, 0] });
        }
        tiff
    } else {
        Kept { orientation: None, ..Kept::read(tiff) }.block()
    };
    let head = match jpeg {
        [0xFF, 0xD8, 0xFF, 0xE0, high, low, ..] => 4 + usize::from(u16::from_be_bytes([*high, *low])),
        _ => 2,
    };
    [&jpeg[..head], &segment_of(&tiff), &jpeg[head..]].concat()
}

/// The pieces of a PNG: the name, and everything of it.
fn chunks(bytes: &[u8]) -> impl Iterator<Item = Result<([u8; 4], &[u8]), ()>> {
    let (mut at, mut is_over) = (8, false);
    std::iter::from_fn(move || {
        if is_over {
            return None;
        }
        let chunk = || {
            let head: [u8; 8] = bytes.get(at..at + 8)?.try_into().ok()?;
            let size = u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as usize;
            Some(([head[4], head[5], head[6], head[7]], bytes.get(at..at + 12 + size)?))
        };
        let found = chunk().ok_or(());
        at += found.map_or(0, |c| c.1.len());
        is_over = found.is_err() || found.is_ok_and(|c| c.0 == *b"IEND");
        Some(found)
    })
}

fn png(bytes: &[u8]) -> Option<Vec<u8>> {
    const KEPT: [&[u8; 4]; 15] = [b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"gAMA", b"cHRM", b"sRGB", b"iCCP", b"cICP", b"sBIT", b"pHYs", b"acTL", b"fcTL", b"fdAT"];
    let mut out = bytes[..8].to_vec();
    for chunk in chunks(bytes) {
        let (name, all) = chunk.ok()?;
        if KEPT.contains(&&name) {
            out.extend_from_slice(all);
        } else if name == *b"eXIf" && Kept::read(&all[8..all.len() - 4]).orientation.is_some() {
            // The picture would lie on its side without it, so it has to be made anew
            return None;
        }
    }
    Some(out)
}

fn webp(bytes: &[u8]) -> Option<Vec<u8>> {
    let mut out = bytes[..12].to_vec();
    let end = 8 + u32::from_le_bytes(bytes.get(4..8)?.try_into().ok()?) as usize;
    let mut at = 12;
    while at < end {
        let size = u32::from_le_bytes(bytes.get(at + 4..at + 8)?.try_into().ok()?) as usize;
        let chunk = bytes.get(at..at + 8 + size.next_multiple_of(2))?;
        match &chunk[..4] {
            b"VP8X" => {
                out.extend_from_slice(chunk);
                // It says which of the other pieces are there
                let flags = out.len() - chunk.len() + 8;
                *out.get_mut(flags)? &= !0b1100;
            }
            b"VP8 " | b"VP8L" | b"ALPH" | b"ICCP" | b"ANIM" | b"ANMF" => out.extend_from_slice(chunk),
            _ => {}
        }
        at += chunk.len();
    }
    let size = (out.len() - 8) as u32;
    out[4..8].copy_from_slice(&size.to_le_bytes());
    Some(out)
}
