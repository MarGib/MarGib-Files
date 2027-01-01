//! What is not shown any more is forgotten, but never under the hands of somebody who reads it. Forgetting belongs to the
//! whole program, so this test is alone in it.

use margib_core::archives::place;
use margib_core::archives::{Options, pack, set_reader};
use margib_core::{Cancel, place as places};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::time::Duration;

const ROUNDS: usize = 150;

#[test]
#[allow(unsafe_code, reason = "no other thread runs yet")]
fn an_archive_in_an_archive_stays_while_it_is_read() {
    let reader = std::env::var_os("MARGIB_READ_ARCHIVE").map_or(Path::new(env!("CARGO_TARGET_TMPDIR")).join("read-archive"), Into::into);
    if !reader.exists() {
        return println!("The tests of archives build the reader first");
    }
    set_reader(&reader);
    let folder = std::env::temp_dir().join(format!("margib-in-use-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    // The copies lie in the cache, and this one is empty at the beginning
    unsafe { std::env::set_var("XDG_CACHE_HOME", folder.join("cache")) };
    let cancel = Cancel::default();
    std::fs::write(folder.join("a.txt"), "a".repeat(1000)).unwrap();
    pack(&[folder.join("a.txt")], &folder.join("inner.zip"), &Options::default(), &cancel).unwrap();
    pack(&[folder.join("inner.zip")], &folder.join("outer.zip"), &Options::default(), &cancel).unwrap();
    let top = place::path_into(&place::path_into(&folder.join("outer.zip")).join("inner.zip"));

    let is_done = AtomicBool::new(false);
    let read = || {
        let place = places::of(&top).unwrap();
        let list = place.everything(&[top.join("a.txt")], &Cancel::default()).map_err(|e| e.to_string())?;
        let n = list.items.iter().position(|i| !i.is_parent).unwrap();
        let mut size = 0;
        let each = &mut |_, from: &mut dyn std::io::Read| Ok(size = std::io::copy(from, &mut std::io::sink())?);
        place.contents(&list, &[n as u32], &Cancel::default(), each).map_err(|e| e.to_string())?;
        if size == 1000 { Ok(()) } else { Err(format!("{size} bytes")) }
    };
    let failed: Vec<String> = std::thread::scope(|scope| {
        scope.spawn(|| {
            while !is_done.load(Relaxed) {
                place::forget_unused(&[]);
                std::thread::sleep(Duration::from_micros(300));
            }
        });
        let readers: Vec<_> = (0..4).map(|_| scope.spawn(|| (0..ROUNDS).filter_map(|_| read().err()).collect::<Vec<_>>())).collect();
        let failed = readers.into_iter().flat_map(|r| r.join().unwrap()).collect();
        is_done.store(true, Relaxed);
        failed
    });
    assert!(failed.is_empty(), "{} of {} failed: {}", failed.len(), 4 * ROUNDS, failed[0]);

    // And nothing stays behind
    place::forget_unused(&[]);
    let left = || places::cache().read_dir().map_or(0, |list| list.count());
    (0..100).take_while(|_| left() > 0).for_each(|_| std::thread::sleep(Duration::from_millis(20)));
    assert_eq!(left(), 0, "copies that nobody uses are gone");
    std::fs::remove_dir_all(&folder).unwrap();
}
