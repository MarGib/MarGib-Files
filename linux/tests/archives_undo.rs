//! Undo of changes in an archive. The history belongs to the whole program, so this test is alone in it.

use margib_core::archives::place::{self, Changes};
use margib_core::archives::{Options, pack, set_reader};
use margib_core::history::Direction::{Redo, Undo};
use margib_core::place::Place;
use margib_core::{Cancel, history};
use std::path::Path;

#[test]
fn a_change_in_a_zip_is_undone_and_repeated() {
    let reader = std::env::var_os("MARGIB_READ_ARCHIVE").map_or(Path::new(env!("CARGO_TARGET_TMPDIR")).join("read-archive"), Into::into);
    if !reader.exists() {
        return println!("The tests of archives build the reader first");
    }
    set_reader(&reader);
    let folder = std::env::temp_dir().join(format!("margib-undo-{}", std::process::id()));
    std::fs::create_dir_all(folder.join("in")).unwrap();
    std::fs::create_dir_all(folder.join("zip")).unwrap();
    for name in ["a", "b", "c", "d"] {
        std::fs::write(folder.join("in").join(name), name.repeat(100)).unwrap();
    }
    let (archive, link, cancel) = (folder.join("zip/our.zip"), folder.join("link.zip"), Cancel::default());
    pack(&[folder.join("in")], &archive, &Options::default(), &cancel).unwrap();
    // Through a link, which stays one
    std::os::unix::fs::symlink(&archive, &link).unwrap();
    let top = place::path_into(&link);
    assert!(margib_core::place::of(&top).is_some());
    let place = place::of(&top).unwrap();
    let count = || place.read(&top.join("in"), true, &cancel, &|_| ()).items.iter().filter(|i| !i.is_parent).count();
    let mut contents = vec![std::fs::read(&archive).unwrap()];
    for name in ["a", "b", "c"] {
        let done = place.change(&Changes { remove: vec![top.join("in").join(name)], ..Changes::default() }, None, &cancel).unwrap();
        assert!(done.skipped.is_empty());
        history::record(name, vec![done.step]);
        contents.push(std::fs::read(&archive).unwrap());
    }
    for (direction, at) in [(Undo, 2), (Undo, 1), (Undo, 0), (Redo, 1), (Redo, 2), (Undo, 1), (Undo, 0), (Redo, 1), (Redo, 2), (Redo, 3), (Undo, 2)] {
        let (message, is_done) = history::run(direction);
        assert!(is_done && !message.contains('\n'), "{message}");
        assert!(std::fs::read(&archive).unwrap() == contents[at]);
        assert_eq!(count(), 4 - at, "the panel sees it too");
        assert_eq!(folder.join("zip").read_dir().unwrap().count(), 1, "nothing is left beside it");
    }
    assert!(link.is_symlink());
    // What somebody else has written stays
    std::fs::write(&archive, "something else").unwrap();
    assert!(!history::run(Undo).1);
    assert_eq!(std::fs::read(&archive).unwrap(), b"something else");
    std::fs::remove_dir_all(&folder).unwrap();
}
