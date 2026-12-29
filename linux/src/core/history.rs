//! Undo and redo of file operations. Only paths are kept; nothing is overwritten, and what is removed goes to the Trash.

use crate::files::{self, Copy};
use crate::names::exists;
use crate::text::t;
use crate::{Cancel, Result, trash};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const DEPTH: usize = 40;

pub enum Step {
    Moved {
        from: PathBuf,
        to: PathBuf,
    },
    /// `to` is new: a copy of `from`, or empty without it. Undo leaves it in the Trash, in `bin`.
    Created {
        from: Option<PathBuf>,
        to: PathBuf,
        is_folder: bool,
        bin: Option<PathBuf>,
    },
    /// Made of other files, so it comes back only from the Trash.
    Made {
        to: PathBuf,
        bin: Option<PathBuf>,
    },
    /// Made on the way while copying; undone only when nothing is left in it.
    CreatedFolder(PathBuf),
    Trashed {
        from: PathBuf,
        bin: PathBuf,
    },
}

impl Step {
    pub fn created(to: PathBuf, is_folder: bool) -> Self {
        Step::Created { from: None, to, is_folder, bin: None }
    }
}

struct Action {
    number: u64,
    title: String,
    steps: Vec<Step>,
}

#[derive(Default)]
struct History {
    undo: VecDeque<Action>,
    redo: Vec<Action>,
    last: u64,
}

static HISTORY: Mutex<History> = Mutex::new(History { undo: VecDeque::new(), redo: Vec::new(), last: 0 });

/// Remembers an action, if it did anything. Gives its number, or 0.
pub fn record(title: impl Into<String>, steps: Vec<Step>) -> u64 {
    if steps.is_empty() {
        return 0;
    }
    let mut history = HISTORY.lock().unwrap();
    history.redo.clear();
    history.last += 1;
    let number = history.last;
    history.undo.push_back(Action { number, title: title.into(), steps });
    if history.undo.len() > DEPTH {
        history.undo.pop_front();
    }
    number
}

/// The number of the action that would be undone or repeated now.
pub fn last(direction: Direction) -> Option<u64> {
    let history = HISTORY.lock().unwrap();
    if direction == Direction::Undo { history.undo.back() } else { history.redo.last() }.map(|a| a.number)
}

fn move_path(from: &Path, to: &Path) -> Result<()> {
    if let Some(folder) = to.parent() {
        std::fs::create_dir_all(folder)?;
    }
    match files::rename(from, to) {
        Err(e) if files::is_other_disk(&e) && !from.is_dir() => files::move_to_other_disk(from, to, false, &Cancel::default(), &mut |_: i64| Ok(()))?,
        result => result?,
    }
    crate::naming::moved(from, to);
    Ok(())
}

fn undo(step: &mut Step) -> Result<()> {
    match step {
        Step::Moved { from, to } => move_path(to, from),
        Step::Created { to, bin, .. } | Step::Made { to, bin } => {
            *bin = Some(trash::put(to)?);
            Ok(())
        }
        Step::CreatedFolder(path) => {
            let _ = std::fs::remove_dir(path);
            Ok(())
        }
        Step::Trashed { from, bin } => trash::restore(bin, from),
    }
}

fn redo(step: &mut Step) -> Result<()> {
    match step {
        Step::Moved { from, to } => move_path(from, to),
        Step::CreatedFolder(path) => Ok(std::fs::create_dir_all(path)?),
        Step::Trashed { from, bin } => {
            *bin = trash::put(from)?;
            Ok(())
        }
        Step::Made { to, bin } => bin.take().map_or(Ok(()), |bin| trash::restore(&bin, to)),
        // What undo has put into the Trash comes back with everything in it
        Step::Created { to, bin, from, is_folder } => match (bin.take().filter(|b| exists(b)), from) {
            (Some(bin), _) => trash::restore(&bin, to),
            (None, _) if *is_folder => files::make_folder(to),
            (None, Some(from)) => files::copy_file(from, to, Copy::default(), &Cancel::default(), &mut |_: i64| Ok(())),
            (None, None) => files::make_empty_file(to),
        },
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Direction {
    Undo,
    Redo,
}

/// Undoes or repeats the last action. Tells what happened, and whether anything changed.
pub fn run(direction: Direction) -> (String, bool) {
    let back = direction == Direction::Undo;
    let next = {
        let mut history = HISTORY.lock().unwrap();
        if back { history.undo.pop_back() } else { history.redo.pop() }
    };
    let Some(Action { number, title, mut steps }) = next else {
        return (t(if back { "Nothing to undo." } else { "Nothing to redo." }).to_string(), false);
    };
    let mut message = format!("{}: {title}", t(if back { "Undo" } else { "Redo" }));
    if back {
        steps.reverse();
    }
    let mut problem = None;
    // What failed cannot be turned the other way
    steps.retain_mut(|step| match if back { undo(step) } else { redo(step) } {
        Ok(()) => true,
        Err(e) => {
            problem.get_or_insert_with(|| e.to_string());
            false
        }
    });
    if back {
        steps.reverse();
    }
    if let Some(problem) = problem {
        message = format!("{message}\n{problem}");
    }
    let any = !steps.is_empty();
    if any {
        let mut history = HISTORY.lock().unwrap();
        let action = Action { number, title, steps };
        if back { history.redo.push(action) } else { history.undo.push_back(action) }
    }
    (message, any)
}
