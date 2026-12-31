//! Sending and bringing single files. A file on the server is always whole, the old one or the new one, and what somebody
//! else has changed is never replaced.

use super::ask::random_name;
use super::compare::Row;
use super::ftp::aside;
use super::kept::{Event, How, MOST, TEXT, hex};
use super::record::{Begun, Here, Sent, There};
use super::server::{Entry, Kind, Problem, Remote, Result};
use super::site::{Books, Website};
use crate::names::now;
use crate::{Cancel, links, trash};
use openssl::sha::Sha256;
use std::collections::HashSet;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Smaller files are sent from their beginning again
const WORTH_RESUMING: u64 = 5 << 20;

/// What the user agreed to.
#[derive(Clone, Copy, Debug, Default)]
pub struct Allowed {
    /// A large file is replaced although there is no copy of it here
    pub no_copy: bool,
    /// Files are written where they are
    pub direct: bool,
}

/// Sends files of one website that belong together.
pub struct Sender<'a> {
    pub site: &'a Website,
    pub books: &'a Books,
    pub server: &'a dyn Remote,
    pub how: How,
    /// One number for all files that go together
    pub group: i64,
    pub allowed: Allowed,
    /// Waits as long as the user has paused the work
    pub hold: &'a (dyn Fn() + Sync),
    /// Folders that are there for sure
    pub folders: Arc<Mutex<HashSet<PathBuf>>>,
}

/// Reads a file and counts its sum on the way.
struct Reader<'a> {
    file: &'a mut File,
    sum: Sha256,
    hold: &'a (dyn Fn() + Sync),
}

impl Read for Reader<'_> {
    fn read(&mut self, into: &mut [u8]) -> std::io::Result<usize> {
        (self.hold)();
        let size = self.file.read(into)?;
        self.sum.update(&into[..size]);
        Ok(size)
    }
}

/// Images and fonts first and pages last, so that no visitor sees a page that points to a file that is not there yet.
pub fn turn(path: &Path) -> usize {
    let ending = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    match ending.as_str() {
        "css" | "js" | "mjs" | "map" | "json" | "wasm" => 1,
        "html" | "htm" | "xhtml" | "php" | "phtml" | "asp" | "aspx" | "jsp" | "cgi" | "shtml" => 2,
        _ if path.file_name().is_some_and(|n| n == ".htaccess") => 2,
        _ => 0,
    }
}

fn is_same(seen: Option<&There>, found: Option<&Entry>) -> bool {
    match (seen, found) {
        (None, None) => true,
        (Some(seen), Some(found)) => found.kind == Kind::File && There::of(found).is_same(seen),
        _ => false,
    }
}

impl<'a> Sender<'a> {
    pub fn new(site: &'a Website, books: &'a Books, server: &'a dyn Remote, how: How) -> Self {
        let allowed = Allowed { no_copy: false, direct: site.direct };
        Sender { site, books, server, how, group: now(), allowed, hold: &|| (), folders: Arc::default() }
    }

    /// Makes the folders above a file.
    fn make_way(&self, path: &Path, cancel: &Cancel) -> Result<()> {
        let Some(folder) = path.parent().filter(|f| !f.as_os_str().is_empty()) else { return Ok(()) };
        // Other files may need the same one right now
        let mut known = self.folders.lock().unwrap_or_else(|e| e.into_inner());
        if known.contains(folder) {
            return Ok(());
        }
        let missing: Vec<&Path> = folder.ancestors().filter(|f| !f.as_os_str().is_empty()).collect();
        for part in missing.into_iter().rev() {
            if known.contains(part) {
                continue;
            }
            let whole = self.site.there.join(part);
            match self.server.look(&whole, cancel)? {
                None => self.server.make_folder(&whole, cancel)?,
                Some(entry) if entry.kind == Kind::Folder => {}
                // Never through a link: nobody knows where it leads
                Some(_) => return Err(Problem::Changed),
            }
            known.insert(part.into());
        }
        Ok(())
    }

    /// The version that is on the server now comes here before it is replaced or deleted.
    fn keep(&self, path: &Path, row: &Row, there: &Entry, cancel: &Cancel) -> Result<Option<String>> {
        let known = self.books.record().sent.get(&row.path).filter(|s| s.there.is_same(&There::of(there))).map(|s| s.sum.clone());
        if let Some(sum) = known.filter(|s| self.books.kept.has(s)) {
            return Ok(Some(sum));
        }
        if there.size > MOST {
            return if self.allowed.no_copy { Ok(None) } else { Err(Problem::TooLarge) };
        }
        let sum = self.books.kept.keep(cancel, |file| {
            self.server.fetch(path, file, &cancel.quiet())?;
            // Cut short without a word of the server
            if file.metadata()?.len() == there.size { Ok(()) } else { Err(Problem::Changed) }
        })?;
        Ok(Some(sum))
    }

    /// What a broken attempt has left on the server. Only files from the record of this computer are touched.
    fn tidy(&self, row: &Row, target: &Path, cancel: &Cancel) -> Result<()> {
        let Some(begun) = self.books.record().begun.get(&row.path).cloned() else { return Ok(()) };
        let part = self.site.there.join(&begun.part);
        let old = aside(&part);
        if self.server.look(&old, cancel)?.is_some() {
            // The old file had stepped aside, and the new one has not come
            if self.server.look(target, cancel)?.is_none() { self.server.rename(&old, target, cancel)? } else { self.server.remove(&old, cancel)? }
        }
        Ok(())
    }

    /// Sends one file as it is now. `row` holds what the server had when the user or the record saw it.
    pub fn send(&self, row: &Row, cancel: &Cancel) -> Result<()> {
        let source = self.site.here.join(&row.here_path);
        let mut file = File::open(&source).map_err(|e| Problem::Here(e.into()))?;
        let here = Here::of(&file.metadata()?);
        // It was quiet when it was chosen, and somebody may be writing it again
        if self.how == How::AtOnce && row.here != Some(here) {
            return Err(Problem::Moving);
        }
        if here.size <= TEXT {
            // Its text stays here, for showing differences later
            let mut bytes = Vec::new();
            file.read_to_end(&mut bytes)?;
            file.rewind()?;
            self.books.kept.keep_text(&bytes)?;
        }
        self.put(row, &mut file, here, Some(&source), cancel)
    }

    /// Puts an earlier version on the server again. The file here stays as it is.
    pub fn restore(&self, row: &Row, sum: &str, cancel: &Cancel) -> Result<()> {
        let mut file = File::open(self.books.kept.path(sum))?;
        let size = file.metadata()?.len();
        self.put(row, &mut file, Here { size, time: now().saturating_mul(1_000_000_000) }, None, cancel)
    }

    fn put(&self, row: &Row, file: &mut File, here: Here, source: Option<&Path>, cancel: &Cancel) -> Result<()> {
        let (server, target) = (self.server, self.site.there.join(&row.there_path));
        self.tidy(row, &target, cancel)?;
        let start = Instant::now();
        let old = server.look(&target, cancel)?;
        if !is_same(row.there.as_ref(), old.as_ref()) {
            self.books.now_there(row, old.as_ref().filter(|e| e.kind == Kind::File).map(There::of));
            return self.is_there_already(row, &target, old.as_ref(), here, cancel);
        }
        let before = match &old {
            Some(entry) => self.keep(&target, row, entry, cancel)?,
            None => {
                self.make_way(&row.there_path, cancel)?;
                None
            }
        };
        let mode = old.as_ref().map_or(Some(0o644), |e| e.mode);
        // A server that refuses the first of them refuses the others as well
        let sum =
            match if self.allowed.direct && old.is_some() { Err(Problem::NoSwap) } else { self.put_whole(row, file, here, source, &target, old.as_ref(), mode, start, cancel) } {
                Err(Problem::NoSwap | Problem::Denied) if self.allowed.direct && old.is_some() && (before.is_some() || self.allowed.no_copy) => {
                    file.rewind()?;
                    let mut reader = Reader { file, sum: Sha256::new(), hold: self.hold };
                    server.store(&mut reader, &target, 0, cancel)?;
                    server.dress(&target, None, Some(here.seconds()), cancel)?;
                    hex(&reader.sum.finish())
                }
                Err(Problem::Denied) if old.is_some() => return Err(Problem::NoSwap),
                sum => sum?,
            };
        let there = server.look(&target, cancel)?.filter(|e| e.kind == Kind::File && e.size == here.size).ok_or(Problem::Changed)?;
        let at = now();
        let after = Some(sum.clone()).filter(|s| self.books.kept.has(s));
        // Files from the history are not the ones that are here, and the next look has to see that
        self.books.record().set(&row.path, Sent { here, sum, there: There::of(&there), at });
        self.books.now_there(row, Some(There::of(&there)));
        self.books.kept.note(&Event { at, group: self.group, how: self.how, before, after, path: row.path.clone() });
        Ok(())
    }

    /// Next to its place under another name first, and then into its place in one step.
    #[allow(clippy::too_many_arguments)]
    fn put_whole(
        &self,
        row: &Row,
        file: &mut File,
        here: Here,
        source: Option<&Path>,
        target: &Path,
        old: Option<&Entry>,
        mode: Option<u32>,
        start: Instant,
        cancel: &Cancel,
    ) -> Result<String> {
        let server = self.server;
        let begun = self.books.record().begun.get(&row.path).cloned();
        let mut from = 0;
        let part = match begun {
            Some(begun) => {
                let part = self.site.there.join(&begun.part);
                if let Some(entry) = server.look(&part, cancel)? {
                    if begun.here == here && here.size >= WORTH_RESUMING && entry.size <= here.size && source.is_some() {
                        from = entry.size;
                    } else {
                        server.remove(&part, cancel)?;
                    }
                }
                begun.part
            }
            None => row.there_path.with_file_name(format!(".mg-{}.part", random_name())),
        };
        self.books.record().begin(&row.path, Begun { part: part.clone(), here, sum: None });
        let whole = self.site.there.join(&part);
        let mut reader = Reader { file, sum: Sha256::new(), hold: self.hold };
        if from > 0 {
            std::io::copy(&mut (&mut reader).take(from), &mut std::io::sink())?;
            cancel.advance(from as usize);
        }
        let give_up = |problem: Problem| -> Problem {
            // A broken connection goes on later. Everything else is tidied up at once
            if !matches!(problem, Problem::Lost(_)) && (server.is_open() && server.remove(&whole, &Cancel::default()).is_ok()) {
                self.books.record().end(&row.path);
            }
            problem
        };
        let sent = server.store(&mut reader, &whole, from, cancel);
        if let Err(Problem::Denied | Problem::Server(_)) = &sent
            && old.is_some()
            && server.look(&whole, cancel)?.is_none()
        {
            // Nothing new can be made in this folder
            self.books.record().end(&row.path);
            return Err(Problem::NoSwap);
        }
        sent.map_err(give_up)?;
        let sum = hex(&reader.sum.finish());
        if source.is_some_and(|s| s.metadata().map(|m| Here::of(&m)).ok() != Some(here)) {
            return Err(give_up(Problem::Moving));
        }
        server.dress(&whole, mode, Some(here.seconds()), cancel).map_err(give_up)?;
        if server.look(&whole, cancel)?.is_none_or(|e| e.size != here.size) {
            return Err(give_up(Problem::Lost(String::new())));
        }
        // It took a while, and somebody else may have been there
        if start.elapsed() > Duration::from_secs(1) && !is_same(row.there.as_ref(), server.look(target, cancel)?.as_ref()) {
            return Err(give_up(Problem::Changed));
        }
        let begun = Begun { part, here, sum: Some(sum.clone()) };
        self.books.record().begin(&row.path, begun);
        match old {
            Some(_) => server.swap(&whole, target, cancel),
            None => server.rename(&whole, target, cancel),
        }
        .map_err(give_up)?;
        // The record of the attempt stays until the file has been looked at in its place
        Ok(sum)
    }

    /// The connection may have broken after the last step, when the new file had its place already.
    fn is_there_already(&self, row: &Row, target: &Path, found: Option<&Entry>, here: Here, cancel: &Cancel) -> Result<()> {
        let sum = self.books.record().begun.get(&row.path).filter(|b| b.here == here).and_then(|b| b.sum.clone());
        let (Some(sum), Some(found)) = (sum, found.filter(|e| e.kind == Kind::File && e.size == here.size)) else { return Err(Problem::Changed) };
        let mut count = Sum(Sha256::new());
        self.server.fetch(target, &mut count, &cancel.quiet())?;
        if hex(&count.0.finish()) != sum {
            return Err(Problem::Changed);
        }
        let at = now();
        let after = Some(sum.clone()).filter(|s| self.books.kept.has(s));
        let mut record = self.books.record();
        let before = record.sent.get(&row.path).map(|s| s.sum.clone()).filter(|s| self.books.kept.has(s));
        record.set(&row.path, Sent { here, sum, there: There::of(found), at });
        drop(record);
        self.books.now_there(row, Some(There::of(found)));
        self.books.kept.note(&Event { at, group: self.group, how: self.how, before, after, path: row.path.clone() });
        Ok(())
    }

    /// Deletes a file on the server. Its last version stays here.
    pub fn delete(&self, row: &Row, cancel: &Cancel) -> Result<()> {
        let target = self.site.there.join(&row.there_path);
        let found = self.server.look(&target, cancel)?;
        if let Some(entry) = &found {
            if !is_same(row.there.as_ref(), found.as_ref()) {
                return Err(Problem::Changed);
            }
            let before = self.keep(&target, row, entry, cancel)?;
            self.server.remove(&target, cancel)?;
            self.books.kept.note(&Event { at: now(), group: self.group, how: How::Deleted, before, after: None, path: row.path.clone() });
        }
        self.books.record().forget(&row.path);
        self.books.now_there(row, None);
        Ok(())
    }

    /// Brings a file from the server. The one that is here goes to the Trash.
    pub fn fetch(&self, row: &Row, cancel: &Cancel) -> Result<()> {
        let from = self.site.there.join(&row.there_path);
        let to = links::real(&self.site.here.join(&row.here_path));
        let found = self.server.look(&from, cancel)?.ok_or(Problem::NotThere)?;
        if !is_same(row.there.as_ref(), Some(&found)) {
            return Err(Problem::Changed);
        }
        let is_as_seen = || to.metadata().ok().map(|m| Here::of(&m)) == row.here;
        if !is_as_seen() {
            return Err(Problem::Moving);
        }
        if let Some(folder) = to.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let part = to.with_file_name(format!(".mg-{}.part", random_name()));
        let bring = || -> Result<()> {
            let mut file = File::options().read(true).write(true).create_new(true).open(&part)?;
            self.server.fetch(&from, &mut file, cancel)?;
            if file.metadata()?.len() != found.size {
                return Err(Problem::Changed);
            }
            if found.time > 0 && !found.is_rough {
                file.set_modified(std::time::UNIX_EPOCH + Duration::from_secs(found.time as u64))?;
            }
            file.sync_all()?;
            let mut sum = Sum(Sha256::new());
            file.rewind()?;
            let mut bytes = Vec::new();
            if found.size <= TEXT {
                file.read_to_end(&mut bytes)?;
                self.books.kept.keep_text(&bytes)?;
                file.seek(SeekFrom::Start(0))?;
            }
            std::io::copy(&mut file, &mut sum)?;
            let here = Here::of(&file.metadata()?);
            if !is_as_seen() {
                return Err(Problem::Moving);
            }
            if row.here.is_some() {
                let rights = to.metadata()?.permissions();
                file.set_permissions(rights)?;
                trash::put(&to)?;
            }
            crate::files::rename(&part, &to)?;
            self.books.record().set(&row.path, Sent { here, sum: hex(&sum.0.finish()), there: There::of(&found), at: now() });
            Ok(())
        };
        let result = bring();
        if result.is_err() {
            let _ = std::fs::remove_file(&part);
        }
        result
    }
}

struct Sum(Sha256);

impl Write for Sum {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.update(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}
