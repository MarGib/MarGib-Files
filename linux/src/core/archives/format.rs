//! What an archive is, told by its first bytes, and which files belong to it.

use crate::names::{display_name, exists};
use crate::text::tf;
use crate::{Error, Result, fail};
use std::ffi::OsStr;
use std::fs::File;
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

/// Files that are archives inside, but belong to another program.
const DOCUMENTS: &[&str] = &[
    "docx", "docm", "dotx", "xlsx", "xlsm", "xltx", "pptx", "pptm", "ppsx", "potx", "vsdx", "odt", "ods", "odp", "odg", "odf", "ott", "ots", "otp", "epub", "jar", "war", "ear",
    "apk", "aab", "xapk", "ipa", "xpi", "crx", "vsix", "nupkg", "whl", "appx", "msix", "kra", "ora", "sketch", "fig", "xmind", "kmz", "3mf", "fcstd", "usdz", "gbk", "svgz", "emz",
    "wmz", "a", "lib",
];

/// Endings of files with only one other file inside.
const PACKED: &[&str] = &["gz", "bz2", "xz", "zst", "lz", "lzma", "z"];

/// Endings of files with others inside.
const WHOLE: &[&str] = &["zip", "rar", "7z", "tar", "iso", "cab", "lha", "lzh", "cpio", "deb", "tgz", "tbz", "tbz2", "txz", "tzst", "tlz", "taz"];

const ISO_START: u64 = 0x8000;

fn ending(name: &str) -> String {
    name.rsplit_once('.').map_or(String::new(), |(_, end)| end.to_ascii_lowercase())
}

/// Reads as much as there is, up to the size of the buffer.
fn read_start(file: &mut File, buffer: &mut [u8]) -> std::io::Result<usize> {
    let mut count = 0;
    while count < buffer.len() {
        match file.read(&mut buffer[count..]) {
            Ok(0) => break,
            Ok(n) => count += n,
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(count)
}

/// TAR from before 1988 has no mark, only a sum of its first block.
fn is_tar(start: &[u8]) -> bool {
    if start.len() < 512 {
        return false;
    }
    if &start[257..262] == b"ustar" {
        return true;
    }
    let digits: String = start[148..156].iter().map(|b| *b as char).filter(|c| ('0'..='7').contains(c)).collect();
    let sum: u32 = start.iter().enumerate().map(|(i, b)| if (148..156).contains(&i) { 32 } else { u32::from(*b) }).sum();
    start[0] != 0 && u32::from_str_radix(&digits, 8) == Ok(sum)
}

/// Whether the file is an archive that can be opened, whatever its name says.
pub fn is_archive(path: &Path) -> bool {
    const MARKS: &[&[u8]] = &[
        b"PK\x03\x04",
        b"PK\x05\x06",
        b"PK\x07\x08",
        b"Rar!\x1a\x07",
        b"7z\xbc\xaf\x27\x1c",
        b"\x1f\x8b\x08",
        b"\xfd7zXZ\0",
        b"\x28\xb5\x2f\xfd",
        b"LZIP\x01",
        b"\x1f\x9d",
        b"MSCF\0\0\0\0",
        b"070701",
        b"070702",
        b"070707",
        b"!<arch>\ndebian-binary",
    ];
    let mut start = [0; 512];
    let Ok(mut file) = File::open(path) else { return false };
    let Ok(count) = read_start(&mut file, &mut start) else { return false };
    let start = &start[..count];
    let end = ending(&path.to_string_lossy());
    if MARKS.iter().any(|mark| start.starts_with(mark)) || is_tar(start) {
        return true;
    }
    if start.starts_with(b"BZh") && start.get(4..10) == Some(b"1AY&SY") {
        return true;
    }
    if count > 6 && &start[2..5] == b"-lh" && start[6] == b'-' {
        return true;
    }
    if end == "lzma" || end == "tlz" {
        return start.first() == Some(&0x5d);
    }
    // The first 32 KB of a disc are free for its own use
    let mut mark = [0; 6];
    file.seek(SeekFrom::Start(ISO_START)).is_ok() && read_start(&mut file, &mut mark).is_ok() && &mark[1..] == b"CD001"
}

/// Whether Enter goes inside: documents and programs that are ZIP files stay what they are.
pub fn opens_as_folder(path: &Path) -> bool {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    !DOCUMENTS.contains(&ending(&name).as_str()) && is_archive(&first_part(path).unwrap_or_else(|| path.to_path_buf()))
}

/// Whether it is an archive inside that belongs to another program.
pub fn is_document(name: &OsStr) -> bool {
    DOCUMENTS.contains(&ending(&name.to_string_lossy()).as_str())
}

/// The same by the name alone, for a file that cannot be asked yet.
pub fn is_archive_name(name: &OsStr) -> bool {
    let name = name.to_string_lossy();
    let is_part = matches!(cut(&name).1, Numbers::Part(_) | Numbers::Old(_) | Numbers::Plain(_));
    let end = ending(&name);
    is_part || PACKED.contains(&end.as_str()) || WHOLE.contains(&end.as_str())
}

/// The name without what the archive added: "photos.tar.gz", "photos.part2.rar" and "photos.7z.001" give "photos".
pub fn stem(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let (mut stem, _) = cut(&name);
    for _ in 0..2 {
        let Some((before, end)) = stem.rsplit_once('.') else { break };
        let end = end.to_ascii_lowercase();
        if before.is_empty() || !WHOLE.contains(&end.as_str()) && !PACKED.contains(&end.as_str()) {
            break;
        }
        stem = before;
        if !PACKED.contains(&end.as_str()) {
            break;
        }
    }
    if stem.is_empty() { name.into_owned() } else { stem.to_string() }
}

/// The name of the only file in a .gz and the like.
pub(super) fn packed_name(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let (name, _) = cut(&name);
    match name.rsplit_once('.') {
        Some((before, end)) if !before.is_empty() && PACKED.contains(&end.to_ascii_lowercase().as_str()) => before.to_string(),
        Some((before, end)) if !before.is_empty() && ["tgz", "tbz", "tbz2", "txz", "tzst", "tlz", "taz"].contains(&end.to_ascii_lowercase().as_str()) => format!("{before}.tar"),
        _ => format!("{name}.out"),
    }
}

// ── Parts ──

/// How the parts of one archive are numbered.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Numbers {
    None,
    /// name.part1.rar, name.part02.rar
    Part(usize),
    /// name.rar, name.r00, …, name.r99, name.s00; and name.zip, name.z01, which is another thing
    Old(usize),
    /// name.7z.001
    Plain(usize),
}

/// Takes the number of a part off a name.
fn cut(name: &str) -> (&str, Numbers) {
    let number = |digits: &str| digits.bytes().all(|b| b.is_ascii_digit()).then(|| digits.parse().ok()).flatten();
    let Some((before, end)) = name.rsplit_once('.').filter(|(before, _)| !before.is_empty()) else { return (name, Numbers::None) };
    if end.len() >= 3
        && let Some(n) = number(end)
    {
        return (before, Numbers::Plain(n));
    }
    if end.eq_ignore_ascii_case("rar") {
        if let Some((first, part)) = before.rsplit_once('.')
            && !first.is_empty()
            && part.get(..4).is_some_and(|p| p.eq_ignore_ascii_case("part"))
            && let Some(n) = number(&part[4..])
        {
            return (first, Numbers::Part(n));
        }
        return (before, Numbers::Old(0));
    }
    let bytes = end.as_bytes();
    if bytes.len() == 3
        && (b'r'..=b'y').contains(&bytes[0].to_ascii_lowercase())
        && let Some(n) = number(&end[1..])
    {
        return (before, Numbers::Old((bytes[0].to_ascii_lowercase() - b'r') as usize * 100 + n + 1));
    }
    (name, Numbers::None)
}

/// The files of one archive next to the given one, in order. `missing` is the first one that is not there.
pub(super) struct Parts {
    pub paths: Vec<PathBuf>,
    pub missing: Option<String>,
}

fn first_part(path: &Path) -> Option<PathBuf> {
    parts_of(path).ok()?.paths.into_iter().next()
}

/// Any part leads to the whole archive.
pub(super) fn parts_of(path: &Path) -> Result<Parts> {
    let path = &std::path::absolute(path)?;
    let alone = || Ok(Parts { paths: vec![path.to_path_buf()], missing: None });
    let Some(name) = path.file_name().and_then(|n| n.to_str()) else { return alone() };
    if ending(name) == "zip" && exists(&path.with_extension("z01")) || is_zip_part(name) {
        return fail("A ZIP archive cut into files .z01, .z02 cannot be opened. Join it first with the program that made it.");
    }
    let (stem, numbers) = cut(name);
    if numbers == Numbers::None {
        return alone();
    }
    let kind = std::mem::discriminant(&numbers);
    let folder = path.parent().unwrap_or(Path::new("/"));
    let mut found: Vec<(usize, PathBuf)> = Vec::new();
    for entry in folder.read_dir()?.flatten() {
        let other = entry.file_name();
        let Some(other) = other.to_str() else { continue };
        // Cheap first: a folder can have a hundred thousand names
        if !other.get(..stem.len()).is_some_and(|s| s.eq_ignore_ascii_case(stem)) {
            continue;
        }
        let (their_stem, theirs) = cut(other);
        let number = match theirs {
            Numbers::Part(n) | Numbers::Old(n) | Numbers::Plain(n) => n,
            Numbers::None => continue,
        };
        if std::mem::discriminant(&theirs) == kind && their_stem.len() == stem.len() {
            found.push((number, entry.path()));
        }
    }
    found.sort();
    found.dedup_by_key(|f| f.0);
    let start = usize::from(!matches!(numbers, Numbers::Old(_)));
    let count = found.iter().zip(start..).take_while(|((n, _), expected)| n == expected).count();
    let gap = count < found.len();
    let missing = gap.then(|| name_of(name, stem, numbers, start + count));
    if count == 0 {
        return Err(Error::Text(tf("Part {0} is missing.", &[&missing.unwrap_or_else(|| display_name(path))])));
    }
    found.truncate(count);
    Ok(Parts { paths: found.into_iter().map(|f| f.1).collect(), missing })
}

fn is_zip_part(name: &str) -> bool {
    let end = ending(name);
    end.len() == 3 && end.starts_with('z') && end[1..].bytes().all(|b| b.is_ascii_digit())
}

/// The name that the part with another number has.
fn name_of(like: &str, stem: &str, numbers: Numbers, number: usize) -> String {
    match numbers {
        Numbers::None => like.to_string(),
        Numbers::Plain(_) => format!("{stem}.{number:0width$}", width = like.len() - stem.len() - 1),
        Numbers::Part(_) => {
            let digits = like.len() - stem.len() - ".part.rar".len();
            format!("{stem}{}{number:0digits$}{}", &like[stem.len()..stem.len() + 5], &like[like.len() - 4..])
        }
        Numbers::Old(0) => format!("{stem}.rar"),
        Numbers::Old(_) if number == 0 => format!("{stem}.rar"),
        Numbers::Old(_) => format!("{stem}.{}{:02}", (b'r' + ((number - 1) / 100) as u8) as char, (number - 1) % 100),
    }
}

/// The name of the part that follows the last one that is there.
pub(super) fn next_name(paths: &[PathBuf]) -> Option<String> {
    let last = paths.last()?.file_name()?.to_str()?;
    let (stem, numbers) = cut(last);
    match numbers {
        Numbers::None => None,
        // Before RAR 3 and with its old names the first file has no number
        Numbers::Old(0) => Some(format!("{stem}.r00")),
        Numbers::Part(n) | Numbers::Old(n) | Numbers::Plain(n) => Some(name_of(last, stem, numbers, n + 1)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_without_the_archive() {
        for (name, stem_of, packed) in [
            ("photos.tar.gz", "photos", "photos.tar"),
            ("photos.tgz", "photos", "photos.tar"),
            ("notes.txt.xz", "notes.txt", "notes.txt"),
            ("photos.part02.rar", "photos", "photos.out"),
            ("photos.7z.001", "photos", "photos.7z.out"),
            ("v1.2.zip", "v1.2", "v1.2.zip.out"),
            (".zip", ".zip", ".zip.out"),
            ("no ending", "no ending", "no ending.out"),
        ] {
            assert_eq!((stem(Path::new(name)), packed_name(Path::new(name))), (stem_of.into(), packed.into()), "{name}");
        }
    }

    #[test]
    fn names_of_parts() {
        for (name, next) in [
            ("a.part1.rar", "a.part2.rar"),
            ("a.PART09.RAR", "a.PART10.RAR"),
            ("a.part9.rar", "a.part10.rar"),
            ("a.rar", "a.r00"),
            ("a.r99", "a.s00"),
            ("a.7z.001", "a.7z.002"),
            ("a.zip.0999", "a.zip.1000"),
        ] {
            assert_eq!(next_name(&[name.into()]).as_deref(), Some(next));
        }
        assert_eq!(cut("part1.rar"), ("part1", Numbers::Old(0)));
        assert_eq!(cut("ż.rar").0, "ż");
        assert_eq!(cut("a.żó"), ("a.żó", Numbers::None));
    }
}
