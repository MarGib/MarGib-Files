//! The parts of a ZIP file, so that a new one can be made of them without packing anything again. Reading contents is not
//! done here: that is left to the program that reads archives.

use super::damaged;
use crate::{Cancel, Error, Result};
use std::fs::File;
use std::io::{BufWriter, Read, Seek, SeekFrom, Write};
use std::os::unix::fs::FileExt;

const LOCAL: u32 = 0x0403_4b50;
const CENTRAL: u32 = 0x0201_4b50;
const END: u32 = 0x0605_4b50;
const END_64: u32 = 0x0606_4b50;
const WAY_TO_END_64: u32 = 0x0706_4b50;
const DESCRIPTOR: u32 = 0x0807_4b50;
/// In the extra fields: large numbers, and the name in Unicode beside an old one
const LARGE: u16 = 1;
const OTHER_NAME: u16 = 0x7075;
const IS_UNICODE: u16 = 1 << 11;
/// The same limit as in the program that reads
const LONGEST_LIST: u64 = 256 << 20;
const FULL: u32 = u32::MAX;
/// So much is copied between two looks at Cancel
const STEP: u64 = 16 << 20;

fn two(from: &[u8], at: usize) -> u16 {
    u16::from_le_bytes([from[at], from[at + 1]])
}

fn four(from: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([from[at], from[at + 1], from[at + 2], from[at + 3]])
}

fn eight(from: &[u8], at: usize) -> u64 {
    u64::from(four(from, at)) | u64::from(four(from, at + 4)) << 32
}

fn put_two(to: &mut [u8], at: usize, value: u16) {
    to[at..at + 2].copy_from_slice(&value.to_le_bytes());
}

fn put_four(to: &mut [u8], at: usize, value: u64) {
    to[at..at + 4].copy_from_slice(&(value.min(u64::from(FULL)) as u32).to_le_bytes());
}

/// The extra fields with their kinds. Whatever cannot be divided stays in one piece of the kind 0.
fn fields(mut extra: &[u8]) -> Vec<(u16, &[u8])> {
    let mut all = Vec::new();
    while !extra.is_empty() {
        let size = if extra.len() < 4 { usize::MAX } else { 4 + usize::from(two(extra, 2)) };
        let Some((field, rest)) = extra.split_at_checked(size) else {
            all.push((0, extra));
            break;
        };
        all.push((two(field, 0), field));
        extra = rest;
    }
    all
}

/// The extra fields without those of some kinds.
fn without(extra: &[u8], kinds: &[u16]) -> Vec<u8> {
    fields(extra).into_iter().filter(|(kind, _)| !kinds.contains(kind)).flat_map(|(_, field)| field).copied().collect()
}

#[derive(Clone)]
pub(super) struct Part {
    /// The entry in the list at the end, up to its name
    head: [u8; 46],
    pub name: Vec<u8>,
    /// Without the large numbers
    extra: Vec<u8>,
    comment: Vec<u8>,
    size: u64,
    packed: u64,
    /// Where it begins in the file
    start: u64,
}

pub(super) struct Zip {
    /// In the order in which they lie in the file
    pub parts: Vec<Part>,
    comment: Vec<u8>,
    list_start: u64,
}

fn unusual<T>() -> Result<T> {
    Err(Error::Text(String::new()))
}

impl Zip {
    /// Fails for everything that is not quite ordinary: such an archive can be read, but not changed.
    pub fn read(file: &File) -> Result<Zip> {
        let length = file.metadata()?.len();
        let mut tail = vec![0; length.min(22 + 65535) as usize];
        let tail_start = length - tail.len() as u64;
        file.read_exact_at(&mut tail, tail_start)?;
        let is_end = |at: &usize| four(&tail, *at) == END && at + 22 + usize::from(two(&tail, at + 20)) == tail.len();
        let Some(end) = (0..=tail.len().saturating_sub(22)).rev().filter(|_| tail.len() >= 22).find(is_end) else { return unusual() };
        let (mut count, mut size, mut list_start) = (u64::from(two(&tail, end + 10)), u64::from(four(&tail, end + 12)), u64::from(four(&tail, end + 16)));
        let mut list_end = tail_start + end as u64;
        // In several parts
        if (two(&tail, end + 4) | two(&tail, end + 6)) != 0 {
            return unusual();
        }
        if end >= 20 && four(&tail, end - 20) == WAY_TO_END_64 {
            let mut record = [0; 56];
            let at = eight(&tail, end - 12);
            if at.checked_add(76).is_none_or(|e| e > list_end) {
                return unusual();
            }
            file.read_exact_at(&mut record, at)?;
            if four(&record, 0) != END_64 || four(&record, 16) != 0 || four(&record, 20) != 0 {
                return unusual();
            }
            (count, size, list_start, list_end) = (eight(&record, 32), eight(&record, 40), eight(&record, 48), at);
        }
        // Otherwise something lies before the beginning, or a signature behind the list
        if list_start.checked_add(size) != Some(list_end) || size > LONGEST_LIST {
            return unusual();
        }
        let mut list = vec![0; size as usize];
        file.read_exact_at(&mut list, list_start)?;
        let mut parts = Vec::new();
        let mut rest = &list[..];
        while !rest.is_empty() {
            let (part, size) = Part::read(rest)?;
            parts.push(part);
            rest = &rest[size..];
        }
        parts.sort_by_key(|p| p.start);
        let ends = parts.iter().skip(1).map(|p| p.start).chain([list_start]);
        if parts.len() as u64 != count || parts.first().map_or(list_start, |p| p.start) != 0 || parts.iter().zip(ends).any(|(p, end)| p.start + 30 + p.packed > end) {
            return unusual();
        }
        Ok(Zip { parts, comment: tail[end + 22..].to_vec(), list_start })
    }

    /// Whether a change would break a digital signature: of a program, of a document, or of Android.
    pub fn is_signed(&self, file: &File) -> Result<bool> {
        let is_signature = |p: &Part| {
            let name = p.name.to_ascii_uppercase();
            name.starts_with(b"_XMLSIGNATURES/")
                || name == b"META-INF/DOCUMENTSIGNATURES.XML"
                || name == b"META-INF/SIGNATURES.XML"
                || name.starts_with(b"META-INF/") && [&b".RSA"[..], b".DSA", b".EC", b".SF"].iter().any(|end| name.ends_with(end))
        };
        let mut before = [0; 16];
        if self.list_start >= 16 {
            file.read_exact_at(&mut before, self.list_start - 16)?;
        }
        Ok(&before == b"APK Sig Block 42" || self.parts.iter().any(is_signature))
    }

    /// How many bytes of the file belong to a part, with its header and what follows it.
    fn whole(&self, file: &File, n: usize) -> Result<u64> {
        let part = &self.parts[n];
        let next = self.parts.get(n + 1).map_or(self.list_start, |p| p.start);
        let mut head = [0; 30];
        file.read_exact_at(&mut head, part.start)?;
        let end = part.start + 30 + u64::from(two(&head, 26)) + u64::from(two(&head, 28)) + part.packed;
        if four(&head, 0) != LOCAL || end > next {
            return Err(damaged());
        }
        let gap = next - end;
        // Sizes and sums stand behind the contents when the archive was made on the way
        let behind = match two(&head, 6) & 8 {
            0 => 0,
            _ if matches!(gap, 0 | 12 | 16 | 20 | 24) => gap,
            _ => {
                let mut sign = [0; 4];
                file.read_exact_at(&mut sign, end)?;
                let is_large = part.size.max(part.packed) >= u64::from(FULL);
                (if four(&sign, 0) == DESCRIPTOR { 4 } else { 0 }) + if is_large { 20 } else { 12 }
            }
        };
        Ok((end + behind.min(gap)) - part.start)
    }
}

impl Part {
    fn read(from: &[u8]) -> Result<(Part, usize)> {
        let Some(head) = from.first_chunk::<46>().filter(|h| four(&h[..], 0) == CENTRAL) else { return unusual() };
        let lengths = [28, 30, 32].map(|at| usize::from(two(head, at)));
        let size = 46 + lengths.iter().sum::<usize>();
        let Some(rest) = from.get(46..size) else { return unusual() };
        let (name, rest) = rest.split_at(lengths[0]);
        let (extra, comment) = rest.split_at(lengths[1]);
        let mut numbers = [four(head, 24), four(head, 20), four(head, 42)].map(u64::from);
        let large = fields(extra).into_iter().find(|f| f.0 == LARGE).map_or(&[][..], |f| &f.1[4..]);
        let mut pieces = large.chunks_exact(8);
        for number in numbers.iter_mut().filter(|n| **n == u64::from(FULL)) {
            let Some(piece) = pieces.next() else { return unusual() };
            *number = eight(piece, 0);
        }
        let [unpacked, packed, start] = numbers;
        // On another disk, or with a list that is encrypted itself. The limit keeps sums of them from running over
        if two(head, 34) != 0 || two(head, 8) & 1 << 13 != 0 || packed > 1 << 60 || start > 1 << 60 {
            return unusual();
        }
        Ok((Part { head: *head, name: name.into(), extra: without(extra, &[LARGE]), comment: comment.into(), size: unpacked, packed, start }, size))
    }

    pub fn is_folder(&self) -> bool {
        self.name.ends_with(b"/")
    }

    /// Its line in the list at the end.
    fn line(&self, start: u64) -> Vec<u8> {
        let mut head = self.head;
        let numbers = [(24, self.size), (20, self.packed), (42, start)];
        let mut large = Vec::new();
        for (at, number) in numbers {
            put_four(&mut head, at, number);
            if number >= u64::from(FULL) {
                large.extend(number.to_le_bytes());
            }
        }
        let mut extra = self.extra.clone();
        if !large.is_empty() {
            let version = two(&head, 6).max(45);
            put_two(&mut head, 6, version);
            extra.splice(0..0, [&LARGE.to_le_bytes()[..], &(large.len() as u16).to_le_bytes(), &large].concat());
        }
        for (at, length) in [(28, self.name.len()), (30, extra.len()), (32, self.comment.len())] {
            put_two(&mut head, at, length as u16);
        }
        [&head[..], &self.name, &extra, &self.comment].concat()
    }

    /// The new name is Unicode, whatever the old one was.
    fn rename(&mut self, name: &str) {
        self.name = name.into();
        self.extra = without(&self.extra, &[OTHER_NAME]);
        if !name.is_ascii() {
            let flags = two(&self.head, 8) | IS_UNICODE;
            put_two(&mut self.head, 8, flags);
        }
    }

    /// The header before its contents with the name of now, and how long the old one was.
    fn front(&self, file: &File) -> Result<(Vec<u8>, u64)> {
        let mut head = [0; 30];
        file.read_exact_at(&mut head, self.start)?;
        let (name, extra) = (u64::from(two(&head, 26)), usize::from(two(&head, 28)));
        let mut old = vec![0; extra];
        file.read_exact_at(&mut old, self.start + 30 + name)?;
        let extra = without(&old, &[OTHER_NAME]);
        let flags = two(&head, 6) | two(&self.head, 8) & IS_UNICODE;
        put_two(&mut head, 6, flags);
        put_two(&mut head, 26, self.name.len() as u16);
        put_two(&mut head, 28, extra.len() as u16);
        Ok(([&head[..], &self.name, &extra].concat(), 30 + name + old.len() as u64))
    }
}

/// Writes a new ZIP of parts of others.
pub(super) struct Writer<'a> {
    to: BufWriter<&'a File>,
    at: u64,
    list: Vec<u8>,
    count: u64,
    cancel: &'a Cancel,
}

impl<'a> Writer<'a> {
    pub fn new(to: &'a File, cancel: &'a Cancel) -> Self {
        Writer { to: BufWriter::with_capacity(1 << 16, to), at: 0, list: Vec::new(), count: 0, cancel }
    }

    /// Copies the parts for which `name` gives something: their old name, or a new one.
    pub fn copy(&mut self, file: &File, zip: Zip, mut name: impl FnMut(usize, &Part) -> Option<Option<String>>) -> Result<Vec<u8>> {
        // Neighbours are copied together
        let mut run = 0..0;
        for n in 0..zip.parts.len() {
            let Some(new) = name(n, &zip.parts[n]) else { continue };
            let mut part = zip.parts[n].clone();
            let whole = part.start..part.start + zip.whole(file, n)?;
            if new.is_some() || run.end != whole.start {
                self.range(file, std::mem::take(&mut run))?;
                run = whole.start..whole.start;
            }
            let start = self.at + (run.end - run.start);
            if let Some(new) = new {
                part.rename(&new);
                let (front, old) = part.front(file)?;
                self.to.write_all(&front)?;
                self.at += front.len() as u64;
                run = whole.start + old..whole.end;
            } else {
                run.end = whole.end;
            }
            self.list.extend(part.line(start));
            self.count += 1;
        }
        self.range(file, run)?;
        Ok(zip.comment)
    }

    fn range(&mut self, file: &File, range: std::ops::Range<u64>) -> Result<()> {
        let size = range.end - range.start;
        if size == 0 {
            return Ok(());
        }
        let mut from = file;
        from.seek(SeekFrom::Start(range.start))?;
        let mut left = size;
        while left > 0 {
            self.cancel.check()?;
            let step = left.min(STEP);
            // The system copies large pieces by itself, on some disks without copying anything
            let done = std::io::copy(&mut from.take(step), &mut self.to)?;
            if done == 0 {
                return Err(damaged());
            }
            left -= done;
            self.cancel.advance(done as usize);
        }
        self.at += size;
        Ok(())
    }

    /// A folder has no contents, so it is written here.
    pub fn folder(&mut self, name: &str, time: (u16, u16), mode: u32) -> Result<()> {
        let mut head = [0; 46];
        put_four(&mut head, 0, CENTRAL.into());
        // Made on Unix, which gives the rights
        put_two(&mut head, 4, 3 << 8 | 20);
        put_two(&mut head, 6, 20);
        put_two(&mut head, 8, if name.is_ascii() { 0 } else { IS_UNICODE });
        put_two(&mut head, 12, time.0);
        put_two(&mut head, 14, time.1);
        put_four(&mut head, 38, u64::from((0o040000 | mode) << 16 | 0x10));
        let part = Part { head, name: name.into(), extra: Vec::new(), comment: Vec::new(), size: 0, packed: 0, start: 0 };
        self.list.extend(part.line(self.at));
        self.count += 1;
        let mut front = [0; 30];
        put_four(&mut front, 0, LOCAL.into());
        front[4..26].copy_from_slice(&head[6..28]);
        put_two(&mut front, 26, name.len() as u16);
        self.to.write_all(&front)?;
        self.to.write_all(name.as_bytes())?;
        self.at += 30 + name.len() as u64;
        Ok(())
    }

    /// Writes the list.
    pub fn finish(mut self, comment: &[u8]) -> Result<()> {
        let (start, size) = (self.at, self.list.len() as u64);
        self.to.write_all(&self.list)?;
        if self.count >= 0xffff || start >= u64::from(FULL) || size >= u64::from(FULL) {
            let mut record = [0; 76];
            put_four(&mut record, 0, END_64.into());
            record[4..12].copy_from_slice(&44u64.to_le_bytes());
            put_two(&mut record, 12, 3 << 8 | 45);
            put_two(&mut record, 14, 45);
            for (at, value) in [(24, self.count), (32, self.count), (40, size), (48, start), (64, start + size)] {
                record[at..at + 8].copy_from_slice(&value.to_le_bytes());
            }
            put_four(&mut record, 56, WAY_TO_END_64.into());
            put_four(&mut record, 72, 1);
            self.to.write_all(&record)?;
        }
        let mut end = [0; 22];
        put_four(&mut end, 0, END.into());
        let count = self.count.min(0xffff) as u16;
        put_two(&mut end, 8, count);
        put_two(&mut end, 10, count);
        put_four(&mut end, 12, size);
        put_four(&mut end, 16, start);
        put_two(&mut end, 20, comment.len() as u16);
        self.to.write_all(&end)?;
        self.to.write_all(comment)?;
        Ok(self.to.flush()?)
    }
}
