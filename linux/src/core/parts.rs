//! Large files cut into parts (name.001, name.002, …) and put together again.

use crate::files::write_whole;
use crate::{Cancel, Result};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

pub const MOST: u64 = 999;

fn copy(from: &mut impl Read, to: &mut File, cancel: &Cancel) -> Result<u64> {
    let mut buffer = vec![0; 1 << 18];
    let mut count = 0;
    loop {
        cancel.check()?;
        let n = from.read(&mut buffer)?;
        if n == 0 {
            return Ok(count);
        }
        to.write_all(&buffer[..n])?;
        cancel.advance(n);
        count += n as u64;
    }
}

fn part(folder: &Path, name: &str, number: usize) -> PathBuf {
    folder.join(format!("{name}.{number:03}"))
}

/// Writes the parts into a folder, never over an existing one. After an error nothing of them stays.
pub fn split(from: &Path, folder: &Path, size: u64, cancel: &Cancel) -> Result<usize> {
    let mut source = File::open(from)?;
    let name = from.file_name().unwrap_or_default().to_string_lossy();
    let length = source.metadata()?.len();
    cancel.expect(length);
    let count = length.div_ceil(size).max(1) as usize;
    let mut made = Vec::new();
    let result = (1..=count).try_for_each(|number| {
        let path = part(folder, &name, number);
        let mut to = File::create_new(&path)?;
        made.push(path);
        copy(&mut Read::by_ref(&mut source).take(size), &mut to, cancel)?;
        Ok(())
    });
    if result.is_err() {
        made.iter().for_each(|p| drop(std::fs::remove_file(p)));
    }
    result.map(|()| count)
}

/// "film.mkv.001" gives "film.mkv"; None for a name that is not one of a part.
pub fn whole_name(name: &str) -> Option<&str> {
    let (stem, number) = name.rsplit_once('.')?;
    (!stem.is_empty() && number.len() == 3 && number.bytes().all(|b| b.is_ascii_digit())).then_some(stem)
}

/// Puts together all parts that lie next to the given one and gives back how many there were.
pub fn join(any: &Path, to: &Path, cancel: &Cancel) -> Result<usize> {
    let folder = any.parent().unwrap_or(Path::new("/"));
    let name = any.file_name().unwrap_or_default().to_string_lossy();
    let stem = whole_name(&name).unwrap_or(&name);
    cancel.expect((1..=MOST as usize).map_while(|n| part(folder, stem, n).metadata().ok()).map(|m| m.len()).sum());
    let mut count = 0;
    write_whole(to, |file| {
        // The first one has to be there
        let mut next = File::open(part(folder, stem, 1))?;
        loop {
            copy(&mut next, file, cancel)?;
            count += 1;
            match File::open(part(folder, stem, count + 1)) {
                Ok(file) => next = file,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
                Err(e) => return Err(e.into()),
            }
        }
    })?;
    Ok(count)
}
