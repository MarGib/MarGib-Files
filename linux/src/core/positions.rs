//! Where films and music were stopped, so that they go on from there next time.

use crate::store;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

const KEPT: usize = 200;
const FILE: &str = "positions.ini";

fn key(path: &Path) -> String {
    openssl::sha::sha256(path.as_os_str().as_bytes())[..12].iter().map(|b| format!("{b:02X}")).collect::<String>() + "="
}

/// In seconds.
pub fn get(path: &Path) -> Option<f64> {
    let key = key(path);
    store::read_lines(FILE).iter().find_map(|line| line.strip_prefix(&key)?.parse().ok())
}

/// The very beginning and the end are not worth remembering.
pub fn set(path: &Path, seconds: f64, duration: f64) {
    let key = key(path);
    let mut lines = store::read_lines(FILE);
    let before = lines.len();
    lines.retain(|line| !line.starts_with(&key));
    let keep = seconds > 20.0 && seconds < duration - 20.0;
    if keep {
        lines.insert(0, format!("{key}{seconds:.1}"));
        lines.truncate(KEPT);
    }
    if keep || lines.len() != before {
        store::write_lines(FILE, lines);
    }
}

/// The place follows a file that gets another name.
pub fn moved(from: &Path, to: &Path) {
    let old = key(from);
    let mut lines = store::read_lines(FILE);
    let Some(place) = lines.iter().find_map(|line| line.strip_prefix(&old).map(str::to_string)) else { return };
    let new = key(to);
    lines.retain(|line| !line.starts_with(&old) && !line.starts_with(&new));
    lines.insert(0, new + &place);
    store::write_lines(FILE, lines);
}
