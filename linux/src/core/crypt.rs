//! Encrypted files, the same on all systems: "MGFILES2", salt, start vector, AES-256-CBC, and HMAC-SHA256 over all of it.
//! The key comes from the password through PBKDF2.

use crate::files::{set_rights, write_whole};
use crate::{Cancel, Error, Result, fail};
use gtk::glib;
use openssl::hash::MessageDigest;
use openssl::pkey::PKey;
use openssl::sign::Signer;
use openssl::symm::{Cipher, Crypter, Mode};
use openssl::{memcmp, pkcs5, rand};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

/// What an encrypted file ends with
pub const EXTENSION: &str = ".mgenc";
/// Files made before version 3.2, which can still be opened
const OLD_EXTENSION: &str = ".ncenc";

const MAGIC: &[u8; 8] = b"MGFILES2";
const SALT: usize = 16;
const START: usize = 16;
const TAG: usize = 32;
const HEAD: usize = MAGIC.len() + SALT + START;
const ROUNDS: usize = 600_000;
const OLD_ROUNDS: usize = 100_000;
const CHUNK: usize = 1 << 18;

/// The name without the ending, or None for a file that is not encrypted.
pub fn plain_name(name: &str) -> Option<&str> {
    let at = name.len().checked_sub(EXTENSION.len()).filter(|at| *at > 0 && name.is_char_boundary(*at))?;
    let (stem, end) = name.split_at(at);
    (end.eq_ignore_ascii_case(EXTENSION) || end.eq_ignore_ascii_case(OLD_EXTENSION)).then_some(stem)
}

/// A secret that is wiped from the memory at the end.
struct Secret(Vec<u8>);

impl Drop for Secret {
    fn drop(&mut self) {
        self.0.fill(0);
        std::hint::black_box(&self.0);
    }
}

fn failed(e: openssl::error::ErrorStack) -> Error {
    Error::Text(e.to_string())
}

fn wrong<T>() -> Result<T> {
    fail("Wrong password or damaged file.")
}

fn derive(password: &[u8], salt: &[u8], rounds: usize, size: usize) -> Result<Secret> {
    let mut key = Secret(vec![0; size]);
    pkcs5::pbkdf2_hmac(password, salt, rounds, MessageDigest::sha256(), &mut key.0).map_err(failed)?;
    Ok(key)
}

/// The same letter can be written as one character or as two; all systems use the first way.
fn usual_form(password: &str) -> Secret {
    Secret(glib::normalize(password, glib::NormalizeMode::DefaultCompose).as_bytes().to_vec())
}

/// Reads until the buffer is full or the file ends.
fn read_some(file: &mut impl Read, buffer: &mut [u8]) -> Result<usize> {
    let mut count = 0;
    while count < buffer.len() {
        match file.read(&mut buffer[count..]) {
            Ok(0) => break,
            Ok(n) => count += n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(count)
}

/// Whoever could read the old file can read the new one, and nobody else.
fn keep_rights(from: &File, to: &File) -> Result<()> {
    let mode = from.metadata()?.permissions().mode() & 0o666;
    Ok(set_rights(to, mode | 0o600)?)
}

pub type Salt = [u8; SALT];

/// What a password and a salt make. Counting it takes a part of a second, so many files share one.
pub struct Key {
    pub salt: Salt,
    secret: Secret,
}

impl Key {
    pub fn new(password: &str, salt: Salt) -> Result<Key> {
        Ok(Key { salt, secret: derive(&usual_form(password).0, &salt, ROUNDS, 64)? })
    }

    pub fn random_salt() -> Result<Salt> {
        let mut salt = [0; SALT];
        rand::rand_bytes(&mut salt).map_err(failed)?;
        Ok(salt)
    }
}

/// How large a file gets.
pub fn coded_size(size: u64) -> u64 {
    (HEAD + TAG) as u64 + (size / 16 + 1) * 16
}

/// The end of a file, which no other contents have.
pub fn mark(path: &Path) -> Result<i64> {
    let mut file = File::open(path)?;
    file.seek(SeekFrom::End(-8))?;
    let mut end = [0; 8];
    file.read_exact(&mut end)?;
    Ok(i64::from_le_bytes(end))
}

/// The salt of an encrypted file of today's form.
pub fn salt_of(path: &Path) -> Option<Salt> {
    let mut head = [0; HEAD];
    File::open(path).ok()?.read_exact(&mut head).ok()?;
    head.starts_with(MAGIC).then(|| head[MAGIC.len()..][..SALT].try_into().ok())?
}

pub fn encrypt(from: &Path, to: &Path, password: &str, cancel: &Cancel) -> Result<()> {
    let mut source = File::open(from)?;
    let key = Key::new(password, Key::random_salt()?)?;
    cancel.expect(source.metadata()?.len());
    write_whole(to, |file| {
        keep_rights(&source, file)?;
        encrypt_into(&mut source, file, &key, cancel, &mut |_| {})
    })
}

/// `seen` gets the bytes as they were.
pub fn encrypt_into(source: &mut File, file: &mut File, key: &Key, cancel: &Cancel, seen: &mut dyn FnMut(&[u8])) -> Result<()> {
    let mut head = [0; HEAD];
    let (magic, rest) = head.split_at_mut(MAGIC.len());
    let (salt, start) = rest.split_at_mut(SALT);
    magic.copy_from_slice(MAGIC);
    salt.copy_from_slice(&key.salt);
    rand::rand_bytes(start).map_err(failed)?;
    let (aes_key, mac_key) = key.secret.0.split_at(32);
    let mut aes = Crypter::new(Cipher::aes_256_cbc(), Mode::Encrypt, aes_key, Some(start)).map_err(failed)?;
    let mac_key = PKey::hmac(mac_key).map_err(failed)?;
    let mut mac = Signer::new(MessageDigest::sha256(), &mac_key).map_err(failed)?;
    file.write_all(&head)?;
    mac.update(&head).map_err(failed)?;
    let (mut plain, mut coded) = (Secret(vec![0; CHUNK]), vec![0; CHUNK + 32]);
    loop {
        cancel.check()?;
        let n = read_some(source, &mut plain.0)?;
        seen(&plain.0[..n]);
        cancel.advance(n);
        let size = if n > 0 { aes.update(&plain.0[..n], &mut coded) } else { aes.finalize(&mut coded) }.map_err(failed)?;
        file.write_all(&coded[..size])?;
        mac.update(&coded[..size]).map_err(failed)?;
        if n == 0 {
            break;
        }
    }
    Ok(file.write_all(&mac.sign_to_vec().map_err(failed)?)?)
}

struct Coded<'a> {
    source: File,
    /// Where the coded bytes begin and end
    begin: u64,
    end: u64,
    start: [u8; START],
    cancel: &'a Cancel,
}

impl Coded<'_> {
    fn check_tag(&mut self, key: &[u8]) -> Result<()> {
        let key = PKey::hmac(key).map_err(failed)?;
        let mut mac = Signer::new(MessageDigest::sha256(), &key).map_err(failed)?;
        self.source.seek(SeekFrom::Start(0))?;
        let mut left = self.end;
        let mut buffer = vec![0; CHUNK];
        while left > 0 {
            self.cancel.check()?;
            let size = left.min(CHUNK as u64) as usize;
            if read_some(&mut self.source, &mut buffer[..size])? < size {
                return wrong();
            }
            mac.update(&buffer[..size]).map_err(failed)?;
            self.cancel.advance(size);
            left -= size as u64;
        }
        let mut there = [0; TAG];
        let is_whole = read_some(&mut self.source, &mut there)? == TAG;
        let own = mac.sign_to_vec().map_err(failed)?;
        if is_whole && own.len() == TAG && memcmp::eq(&own, &there) { Ok(()) } else { wrong() }
    }

    fn write(&mut self, to: &Path, key: &[u8]) -> Result<()> {
        write_whole(to, |file| {
            keep_rights(&self.source, file)?;
            let mut aes = Crypter::new(Cipher::aes_256_cbc(), Mode::Decrypt, key, Some(&self.start)).map_err(failed)?;
            self.source.seek(SeekFrom::Start(self.begin))?;
            let mut left = self.end - self.begin;
            let (mut coded, mut plain) = (vec![0; CHUNK], Secret(vec![0; CHUNK + 32]));
            while left > 0 {
                self.cancel.check()?;
                let size = left.min(CHUNK as u64) as usize;
                if read_some(&mut self.source, &mut coded[..size])? < size {
                    return wrong();
                }
                let n = aes.update(&coded[..size], &mut plain.0).or_else(|_| wrong())?;
                file.write_all(&plain.0[..n])?;
                self.cancel.advance(size);
                left -= size as u64;
            }
            let n = aes.finalize(&mut plain.0).or_else(|_| wrong())?;
            Ok(file.write_all(&plain.0[..n])?)
        })
    }
}

pub fn decrypt(from: &Path, to: &Path, password: &str, cancel: &Cancel) -> Result<()> {
    decrypt_with(from, to, password, &mut None, cancel)
}

/// The new form is checked as a whole before anything is written. The key of the last file is used again when it fits.
pub fn decrypt_with(from: &Path, to: &Path, password: &str, last: &mut Option<Key>, cancel: &Cancel) -> Result<()> {
    let mut source = File::open(from)?;
    let size = source.metadata()?.len();
    let mut head = [0; HEAD];
    let n = read_some(&mut source, &mut head)?;
    let secret = usual_form(password);
    if head.starts_with(MAGIC) && size >= (HEAD + 16 + TAG) as u64 {
        // It is read twice
        cancel.expect(size * 2);
        let (salt, start) = head[MAGIC.len()..].split_at(SALT);
        let mut file = Coded { source, begin: HEAD as u64, end: size - TAG as u64, start: start.try_into().unwrap_or_default(), cancel };
        let salt = salt.try_into().unwrap_or_default();
        let key = match last {
            Some(key) if key.salt == salt => key,
            _ => last.insert(Key { salt, secret: derive(&secret.0, &salt, ROUNDS, 64)? }),
        };
        file.check_tag(&key.secret.0[32..])?;
        return file.write(to, &key.secret.0[..32]);
    }
    let begin = SALT + START;
    if n < begin || size < (begin + 16) as u64 {
        return wrong();
    }
    let mut file = Coded { source, begin: begin as u64, end: size, start: head[SALT..begin].try_into().unwrap_or_default(), cancel };
    cancel.expect(size);
    let mut open = |password: &[u8]| file.write(to, &derive(password, &head[..SALT], OLD_ROUNDS, 32)?.0);
    match open(&secret.0) {
        // Older versions used the password as it was typed
        Err(Error::Text(_)) if secret.0 != password.as_bytes() => open(password.as_bytes()),
        result => result,
    }
}
