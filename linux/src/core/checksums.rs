//! Checksums of files, and lists of them in the form of the sha256sum program.

use crate::files::{is_special, replace_whole};
use crate::folder::{entries, open_dir};
use crate::names::sort_key;
use crate::{Cancel, Error, Result, fail};
use openssl::hash::{Hasher, MessageDigest};
use std::ffi::OsStr;
use std::fmt::Write;
use std::fs::File;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

fn hash(path: &Path, kind: MessageDigest, cancel: &Cancel) -> Result<String> {
    let failed = |e: openssl::error::ErrorStack| Error::Text(e.to_string());
    let mut file = File::open(path)?;
    let mut hasher = Hasher::new(kind).map_err(failed)?;
    let mut buffer = vec![0; 1 << 18];
    loop {
        cancel.check()?;
        match file.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => {
                hasher.update(&buffer[..n]).map_err(failed)?;
                cancel.advance(n);
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(hasher.finish().map_err(failed)?.iter().fold(String::new(), |mut text, byte| {
        let _ = write!(text, "{byte:02x}");
        text
    }))
}

pub fn sha256(path: &Path, cancel: &Cancel) -> Result<String> {
    hash(path, MessageDigest::sha256(), cancel)
}

/// SHA-256 and MD5 of a file.
pub fn both(path: &Path, cancel: &Cancel) -> Result<(String, String)> {
    cancel.expect(path.metadata()?.len() * 2);
    count_both(path, cancel)
}

/// The same for many files. One that cannot be read does not stop the others.
pub fn of_files(files: &[PathBuf], cancel: &Cancel) -> Result<Vec<Result<(String, String)>>> {
    cancel.expect(files.iter().filter_map(|f| f.metadata().ok()).map(|m| m.len() * 2).sum());
    let one = |file: &PathBuf| match count_both(file, cancel) {
        Err(Error::Cancelled) => Err(Error::Cancelled),
        sums => Ok(sums),
    };
    files.iter().map(one).collect()
}

/// Both are counted at the same time.
fn count_both(path: &Path, cancel: &Cancel) -> Result<(String, String)> {
    std::thread::scope(|scope| {
        let md5 = scope.spawn(|| hash(path, MessageDigest::md5(), cancel));
        let sha = sha256(path, cancel)?;
        Ok((sha, md5.join().unwrap_or(Err(Error::Cancelled))?))
    })
}

/// Writes the sums of all files of a folder into a list and gives back how many there are.
pub fn create_list(folder: &Path, list: &Path, cancel: &Cancel) -> Result<usize> {
    let mut names = Vec::new();
    let mut dir = open_dir(folder)?;
    for entry in entries(&mut dir) {
        let name = entry?.0;
        let path = folder.join(OsStr::from_bytes(name.to_bytes()));
        if path != list && path.is_file() && !is_special(&path) {
            let mut key = Vec::new();
            sort_key(&name.to_string_lossy(), &mut key);
            names.push((key, name));
        }
    }
    names.sort();
    let size = |name: &[u8]| folder.join(OsStr::from_bytes(name)).metadata().map_or(0, |m| m.len());
    cancel.expect(names.iter().map(|(_, name)| size(name.to_bytes())).sum());
    let mut out = Vec::new();
    for (_, name) in &names {
        let name = name.to_bytes();
        let sum = sha256(&folder.join(OsStr::from_bytes(name)), cancel)?;
        // Names with a new line or a backslash are written as the sha256sum program does it
        let is_odd = name.iter().any(|b| matches!(b, b'\n' | b'\\'));
        if is_odd {
            out.push(b'\\');
        }
        out.extend_from_slice(format!("{sum}  ").as_bytes());
        for b in name {
            match b {
                b'\n' => out.extend_from_slice(b"\\n"),
                b'\\' => out.extend_from_slice(b"\\\\"),
                b => out.push(*b),
            }
        }
        out.push(b'\n');
    }
    replace_whole(list, &out)?;
    Ok(names.len())
}

#[derive(Default, PartialEq, Debug)]
pub struct Verdict {
    pub correct: usize,
    pub changed: Vec<String>,
    pub missing: Vec<String>,
}

/// The sum and the name from one line of a list.
fn parse(line: &[u8]) -> Option<(String, Vec<u8>)> {
    let (is_odd, line) = line.strip_prefix(b"\\").map_or((false, line), |rest| (true, rest));
    let (sum, rest) = line.split_at_checked(64)?;
    let name = rest.strip_prefix(b" ")?;
    let name = name.strip_prefix(b" ").or(name.strip_prefix(b"*")).unwrap_or(name);
    if !sum.iter().all(u8::is_ascii_hexdigit) || name.is_empty() {
        return None;
    }
    let mut plain = Vec::with_capacity(name.len());
    let mut bytes = name.iter();
    while let Some(b) = bytes.next() {
        plain.push(match b {
            b'\\' if is_odd => bytes.next().map_or(b'\\', |b| if *b == b'n' { b'\n' } else { *b }),
            b => *b,
        });
    }
    Some((String::from_utf8_lossy(sum).to_ascii_lowercase(), plain))
}

/// Compares the files next to a list with what the list says.
pub fn verify_list(list: &Path, cancel: &Cancel) -> Result<Verdict> {
    const LARGEST: u64 = 64 << 20;
    let mut text = Vec::new();
    File::open(list)?.take(LARGEST).read_to_end(&mut text)?;
    let text = text.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(&text);
    let folder = list.parent().unwrap_or(Path::new("/"));
    let mut verdict = Verdict::default();
    let lines: Vec<_> = text.split(|b| *b == b'\n').map(|l| l.strip_suffix(b"\r").unwrap_or(l)).filter_map(parse).collect();
    if lines.is_empty() {
        return fail("This is not a SHA-256 list.");
    }
    cancel.expect(lines.iter().filter_map(|(_, name)| folder.join(OsStr::from_bytes(name)).metadata().ok()).filter(|m| m.is_file()).map(|m| m.len()).sum());
    for (sum, name) in lines {
        let path = folder.join(OsStr::from_bytes(&name));
        let shown = String::from_utf8_lossy(&name).into_owned();
        if !path.is_file() {
            verdict.missing.push(shown);
            continue;
        }
        match sha256(&path, cancel) {
            Ok(now) if now == sum => verdict.correct += 1,
            Err(Error::Cancelled) => return Err(Error::Cancelled),
            _ => verdict.changed.push(shown),
        }
    }
    Ok(verdict)
}
