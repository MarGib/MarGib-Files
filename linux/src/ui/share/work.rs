//! Prepares the copies while the user still chooses where they go. At most two at a time, and they stay in the memory
//! until they are wanted.

use super::super::memory;
use super::super::style::{background, spawn};
use futures_channel::oneshot;
use margib_core::Cancel;
use margib_core::share::{Ready, Wish, prepare};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;

/// None when the copy could not be made.
type Made = Option<Arc<Ready>>;

pub struct Work {
    pub wish: Wish,
    paths: Rc<[PathBuf]>,
    /// In the order of the files; empty where nothing is known yet
    made: RefCell<Vec<Option<Made>>>,
    next: Cell<usize>,
    left: Cell<usize>,
    pub cancel: Cancel,
    waiting: RefCell<Vec<oneshot::Sender<()>>>,
}

impl Work {
    /// `changed` is called after each file.
    pub fn start(paths: &Rc<[PathBuf]>, wish: Wish, changed: impl Fn() + 'static) -> Rc<Work> {
        let work = Rc::new(Work {
            wish,
            paths: paths.clone(),
            made: RefCell::new(vec![None; paths.len()]),
            next: Cell::default(),
            left: Cell::new(paths.len()),
            cancel: Cancel::default(),
            waiting: RefCell::default(),
        });
        let changed = Rc::new(changed);
        for _ in 0..2.min(paths.len()) {
            let (work, changed) = (work.clone(), changed.clone());
            spawn(async move {
                while let Some(path) = work.paths.get(work.next.replace(work.next.get() + 1)).filter(|_| !work.cancel.is_set()).cloned() {
                    let n = work.next.get() - 1;
                    let made = background(move || prepare(&path, wish)).await.map(Arc::new);
                    if work.cancel.is_set() {
                        return;
                    }
                    work.made.borrow_mut()[n] = Some(made);
                    work.left.set(work.left.get() - 1);
                    if work.is_done() {
                        work.waiting.take();
                    }
                    changed();
                }
            });
        }
        work
    }

    pub fn is_done(&self) -> bool {
        self.left.get() == 0
    }

    pub fn done(&self) -> usize {
        self.paths.len() - self.left.get()
    }

    /// All copies, or None when it was cancelled.
    pub async fn all(&self) -> Option<Vec<Made>> {
        if !self.is_done() && !self.cancel.is_set() {
            let (sender, waits) = oneshot::channel::<()>();
            self.waiting.borrow_mut().push(sender);
            // The sender is dropped at the end
            let _ = waits.await;
        }
        (!self.cancel.is_set()).then(|| self.made.borrow().iter().cloned().map(Option::flatten).collect())
    }

    pub fn stop(&self) {
        self.cancel.cancel();
        self.waiting.take();
        self.made.borrow_mut().fill(None);
        memory::tidy_soon();
    }

    /// Of what is ready: all bytes, and in how many files a place is written.
    pub fn sum(&self) -> (u64, usize) {
        let made = self.made.borrow();
        let ready = || made.iter().flatten().flatten();
        (ready().map(|r| r.size).sum(), ready().filter(|r| r.had_place).count())
    }
}
