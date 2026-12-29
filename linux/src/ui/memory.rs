//! Pictures and films take large pieces of memory in many threads. By itself glibc keeps them for each thread,
//! and the program would grow by hundreds of megabytes.

use gtk::{gio, glib};
use std::cell::RefCell;
use std::time::Duration;

#[allow(unsafe_code)]
unsafe extern "C" {
    // SAFETY: both take only numbers, may be called from any thread, and change nothing that is in use
    safe fn mallopt(option: i32, value: i32) -> i32;
    safe fn malloc_trim(keep: usize) -> i32;
}

/// Called when the window is there: large pieces go straight back to the system, and new threads share what the
/// others have. Earlier the many threads that draw the first picture would wait for each other.
/// A list of thousands of files and what draws a picture of the window stay below the limit: taking them from the system
/// each time costs more than reading the list.
pub fn start() {
    const TRIM_THRESHOLD: i32 = -1;
    const MMAP_THRESHOLD: i32 = -3;
    const ARENA_MAX: i32 = -8;
    for (option, value) in [(TRIM_THRESHOLD, 4 << 20), (MMAP_THRESHOLD, 4 << 20), (ARENA_MAX, 4)] {
        mallopt(option, value);
    }
}

/// Gives back the small pieces as well, once the user has stopped going from file to file.
pub fn tidy_soon() {
    thread_local! {
        static WAITS: RefCell<Option<glib::SourceId>> = const { RefCell::new(None) };
    }
    let next = glib::timeout_add_local_once(Duration::from_millis(1500), || {
        WAITS.take();
        gio::spawn_blocking(|| malloc_trim(0));
    });
    if let Some(earlier) = WAITS.replace(Some(next)) {
        earlier.remove();
    }
}
