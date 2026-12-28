//! A phone that has just been connected shows only a part of its files for a while.

use super::line::{Line, Rank};
use super::{Entry, Tried, Trouble};
use crate::Cancel;
use std::time::Duration;

/// So many times in a row the list has to be as long as before
const SAME: usize = 4;

/// Reads a folder until everything that is looked for is there, or until its list grows no more.
/// None is a folder that cannot be read.
pub fn entries(
    line: &Line,
    cancel: &Cancel,
    folder: &str,
    is_whole: &dyn Fn(&[Entry]) -> bool,
    pauses: &[Duration],
    sleep: &dyn Fn(Duration) -> Tried<()>,
) -> Tried<Option<Vec<Entry>>> {
    let (mut before, mut same) = (None, 0);
    loop {
        let path = folder.to_string();
        let now = match line.ask(Rank::Copy, cancel, move |link| link.folder(&path)) {
            Ok(entries) => Some(entries),
            Err(Trouble::File(_)) => None,
            Err(other) => return Err(other),
        };
        if now.as_deref().is_some_and(is_whole) {
            return Ok(now);
        }
        let count = Some(now.as_ref().map(Vec::len));
        same = if before == count { same + 1 } else { 0 };
        before = count;
        if same == SAME {
            return Ok(now);
        }
        sleep(pauses[same.min(pauses.len() - 1)])?;
    }
}
