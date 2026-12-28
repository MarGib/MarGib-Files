//! Subtitles from a file: SRT, VTT, ASS/SSA, MicroDVD, MPL2 and TMPlayer, in any encoding.

use crate::textfile;
use std::path::{Path, PathBuf};

pub const EXTENSIONS: [&str; 6] = ["srt", "vtt", "ass", "ssa", "sub", "txt"];
const LARGEST: u64 = 8 << 20;

struct Cue {
    start: f64,
    end: f64,
    text: String,
}

pub struct Subtitles {
    pub path: PathBuf,
    cues: Vec<Cue>,
}

/// Files next to the film whose names begin with its name: "Film.srt", "Film.pl.srt".
pub fn beside(film: &Path) -> Vec<PathBuf> {
    let (Some(folder), Some(name)) = (film.parent(), film.file_stem()) else { return Vec::new() };
    let name = name.to_string_lossy().to_lowercase();
    let mut found: Vec<PathBuf> = std::fs::read_dir(folder)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            let extension = path.extension().map(|e| e.to_string_lossy().to_lowercase());
            let own = path.file_stem().map(|s| s.to_string_lossy().to_lowercase()).unwrap_or_default();
            extension.is_some_and(|e| EXTENSIONS.contains(&e.as_str())) && own.strip_prefix(&name).is_some_and(|rest| rest.is_empty() || rest.starts_with('.'))
        })
        .collect();
    found.sort_by_key(|path| (path.as_os_str().len(), path.clone()));
    found
}

impl Subtitles {
    /// None when the file holds no subtitles.
    pub fn load(path: &Path) -> Option<Subtitles> {
        if path.metadata().ok()?.len() > LARGEST {
            return None;
        }
        let text = textfile::decode_any(std::fs::read(path).ok()?).replace("\r\n", "\n").replace('\r', "\n");
        let mut cues = [blocks, dialogues, lines].into_iter().map(|read| read(&text)).find(|cues| !cues.is_empty())?;
        cues.sort_by(|a, b| a.start.total_cmp(&b.start));
        Some(Subtitles { path: path.to_path_buf(), cues })
    }

    /// The text to show at this second.
    pub fn at(&self, seconds: f64) -> String {
        // The last one that has begun, and those shown together with it
        let begun = self.cues.partition_point(|c| c.start <= seconds);
        let shown = self.cues[begun.saturating_sub(4)..begun].iter().filter(|c| c.end > seconds);
        shown.map(|c| c.text.as_str()).collect::<Vec<_>>().join("\n")
    }
}

/// "1:02:03,5" or "02:03.5".
fn seconds(time: &str) -> Option<f64> {
    if !time.contains(':') {
        return None;
    }
    time.replace(',', ".").split(':').try_fold(0.0, |sum, part| Some(sum * 60.0 + part.parse::<f64>().ok()?))
}

fn add(cues: &mut Vec<Cue>, start: f64, end: f64, text: &str) {
    let text = without_tags(text).replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&");
    if !text.trim().is_empty() {
        cues.push(Cue { start, end, text: text.trim().to_string() });
    }
}

/// Leaves out <i>, {\an8} and {y:i}.
fn without_tags(text: &str) -> String {
    let mut plain = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find(['<', '{']) {
        plain += &rest[..at];
        let tag = &rest[at..];
        let mut inside = tag[1..].chars();
        let is_tag = tag.starts_with('<') || matches!((inside.next(), inside.next()), (Some('\\'), _) | (Some('a'..='z' | 'A'..='Z'), Some(':')));
        let close = if tag.starts_with('<') { '>' } else { '}' };
        match tag.find([close, '\n']).filter(|&end| is_tag && tag[end..].starts_with(close)) {
            Some(end) => rest = &tag[end + 1..],
            None => {
                plain += &tag[..1];
                rest = &tag[1..];
            }
        }
    }
    plain + rest
}

/// SRT and VTT: a line with two times, then the text up to an empty line.
fn blocks(text: &str) -> Vec<Cue> {
    let mut cues = Vec::new();
    let mut lines = text.split('\n');
    while let Some(line) = lines.next() {
        let Some((from, to)) = line.split_once("-->") else { continue };
        let times = (seconds(from.trim()), to.split_whitespace().next().and_then(seconds));
        let (Some(start), Some(end)) = times else { continue };
        let words: Vec<&str> = lines.by_ref().take_while(|l| !l.trim().is_empty()).collect();
        add(&mut cues, start, end, &words.join("\n"));
    }
    cues
}

fn dialogues(text: &str) -> Vec<Cue> {
    let mut cues = Vec::new();
    for line in text.lines().filter_map(|l| l.strip_prefix("Dialogue:")) {
        let parts: Vec<&str> = line.splitn(10, ',').collect();
        if let [_, start, end, .., words] = parts[..]
            && parts.len() == 10
            && let (Some(start), Some(end)) = (seconds(start.trim()), seconds(end.trim()))
        {
            add(&mut cues, start, end, &words.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " "));
        }
    }
    cues
}

/// "{12}{34}words" with the given brackets.
fn numbered(line: &str, open: char, close: char) -> Option<(f64, Option<f64>, &str)> {
    let (start, rest) = line.strip_prefix(open)?.split_once(close)?;
    let (end, words) = rest.strip_prefix(open)?.split_once(close)?;
    let end = if end.is_empty() { None } else { Some(end.parse::<u32>().ok()? as f64) };
    Some((start.parse::<u32>().ok()? as f64, end, words))
}

/// "0:01:02:words", also with "=" or ",1=" before the words.
fn timed(line: &str) -> Option<(f64, &str)> {
    let mut parts = line.splitn(3, ':');
    let (hours, minutes, rest) = (parts.next()?, parts.next()?, parts.next()?);
    let (secs, rest) = rest.split_at_checked(2)?;
    let words = match rest.strip_prefix([':', '=']) {
        Some(words) => words,
        None => rest.strip_prefix(',')?.trim_start_matches(|c: char| c.is_ascii_digit()).strip_prefix('=')?,
    };
    let number = |s: &str| s.parse::<u32>().ok().map(f64::from);
    Some((number(hours)? * 3600.0 + number(minutes)? * 60.0 + number(secs)?, words))
}

/// The Polish formats with one line for each text; "|" begins a new line on the screen.
fn lines(text: &str) -> Vec<Cue> {
    let mut found: Vec<(f64, Option<f64>, &str)> = Vec::new();
    // Unless the first line says otherwise
    let mut rate = 23.976;
    for line in text.lines() {
        if let Some((start, end, words)) = numbered(line, '{', '}') {
            match words.trim().parse::<f64>() {
                Ok(given) if start <= 1.0 && given > 5.0 => rate = given,
                _ => found.push((start / rate, end.map(|e| e / rate), words)),
            }
        } else if let Some((start, end, words)) = numbered(line, '[', ']') {
            found.push((start / 10.0, end.map(|e| e / 10.0), words));
        } else if let Some((start, words)) = timed(line) {
            found.push((start, None, words));
        }
    }
    let mut cues = Vec::new();
    for (i, &(start, end, words)) in found.iter().enumerate() {
        // Without an end a text stays until the next one, but not longer than it takes to read
        let next = found.get(i + 1).map_or(f64::MAX, |n| n.0.max(start + 0.5));
        let end = end.unwrap_or((start + 2.0 + words.chars().count() as f64 * 0.07).min(next));
        add(&mut cues, start, end, &words.split('|').map(|w| w.trim_start_matches('/')).collect::<Vec<_>>().join("\n"));
    }
    cues
}
