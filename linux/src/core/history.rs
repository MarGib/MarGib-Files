//! Undo and redo of file operations. Only paths are kept; nothing is overwritten, and what is removed goes to the Trash.

use crate::files::{self, Copy, Mark};
use crate::log::{self, Area};
use crate::names::exists;
use crate::text::t;
use crate::{Cancel, Result, fail, trash};
use std::collections::VecDeque;
use std::fs::File;
use std::io::Seek;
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
    /// A file that was written anew. The one before has no name any more and lives as long as it is open here.
    Swapped {
        path: PathBuf,
        other: File,
        /// Of the file that is there now
        mark: Mark,
    },
}

impl Step {
    pub(crate) fn swapped(path: &Path, before: File) -> Result<Self> {
        Ok(Step::Swapped { path: path.into(), other: before, mark: files::mark(&path.metadata()?) })
    }
    pub fn created(to: PathBuf, is_folder: bool) -> Self {
        Step::Created { from: None, to, is_folder, bin: None }
    }
}

/// Puts the other version of a file in the place of the one that is there.
fn swap(path: &Path, other: &mut File, mark: &mut Mark) -> Result<()> {
    let now = File::open(path)?;
    if files::mark(&now.metadata()?) != *mark {
        return fail("Another program has changed this file in the meantime, so nothing was written.");
    }
    let before = other.metadata()?;
    other.rewind()?;
    files::replace_open(path, &now, |to, _| {
        std::io::copy(other, to)?;
        Ok(to.set_modified(before.modified()?)?)
    })?;
    *mark = files::mark(&path.metadata()?);
    *other = now;
    // The steps before and after this one know the same contents as another file
    let mut history = HISTORY.lock().unwrap();
    let History { undo, redo, .. } = &mut *history;
    for step in undo.iter_mut().chain(redo).flat_map(|a| &mut a.steps) {
        if let Step::Swapped { mark: known, .. } = step
            && *known == files::mark(&before)
        {
            *known = *mark;
        }
    }
    Ok(())
}

/// Files without a name take room on the disk, so only a few of them stay: the last one, and those before it as long as
/// there is little of them.
const MOST_SWAPPED: usize = 10;
const LARGEST_SWAPPED: u64 = 1 << 30;

impl History {
    fn forget_swapped(&mut self, is_kept: impl Fn(&Path, usize, u64) -> bool) {
        let (mut count, mut size) = (0, 0);
        let mut keep = |action: &Action| {
            action.steps.iter().all(|step| {
                let Step::Swapped { path, other, .. } = step else { return true };
                size += other.metadata().map_or(0, |m| m.len());
                count += 1;
                is_kept(path, count, size)
            })
        };
        // From the last one back
        let kept: Vec<bool> = self.undo.iter().rev().map(&mut keep).collect();
        let mut kept = kept.into_iter().rev();
        self.undo.retain(|_| kept.next().unwrap_or(true));
        self.redo.retain(keep);
    }
}

/// The versions of an archive go when nobody looks at it any more.
pub fn forget_versions(of: &Path) {
    let mut history = HISTORY.lock().unwrap();
    history.forget_swapped(|path, _, _| path != of);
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
    history.forget_swapped(|_, count, size| count == 1 || count <= MOST_SWAPPED && size <= LARGEST_SWAPPED);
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
        Step::Swapped { path, other, mark } => swap(path, other, mark),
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
        Step::Swapped { path, other, mark } => swap(path, other, mark),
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
    let _doing = log::doing(Area::Undo);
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
            log::problem(Area::Undo, None, None, &e);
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
