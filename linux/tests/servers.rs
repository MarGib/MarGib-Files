//! Work on a real server, which the system has to show as a folder. Open it with SFTP in Files and give the path of a folder there:
//! `MARGIB_SERVER=/run/user/1000/gvfs/sftp:host=…/home/user/trial cargo test --test servers -- --ignored`
//! `MARGIB_DISK` is the same folder on this computer, when the server is this one.

use margib_core::transfer::{Job, Source};
use margib_core::unsent::Draft;
use margib_core::{Cancel, files, links, textfile};
use std::fs;
use std::path::{Path, PathBuf};

/// A tree with links to a folder next to it, to itself, to a file and to nowhere.
fn make(server: &Path) -> PathBuf {
    let (tree, precious) = (server.join("tree"), server.join("precious/inside"));
    fs::create_dir_all(tree.join("a/b")).unwrap();
    fs::create_dir_all(&precious).unwrap();
    for file in [precious.join("file"), tree.join("file"), tree.join("a/b/file")] {
        fs::write(file, "1").unwrap();
    }
    for (target, link) in [("../precious", "far"), ("../../precious", "a/far"), (".", "round"), ("file", "to file"), ("nowhere", "broken")] {
        links::make(Path::new(target), &tree.join(link)).unwrap();
    }
    tree
}

fn copy(from: &Path, folder: &Path, moves: bool) -> Vec<String> {
    let to = folder.join(from.file_name().unwrap());
    Job::new(vec![Source { from: from.into(), to }], folder, moves, None).run()
}

#[test]
#[ignore = "needs a server"]
fn links_to_folders_are_never_entered() {
    let server = PathBuf::from(std::env::var_os("MARGIB_SERVER").expect("MARGIB_SERVER")).join(format!("trial {}", std::process::id()));
    let here = std::env::temp_dir().join(format!("margib-server-{}", std::process::id()));
    fs::create_dir_all(&here).unwrap();
    fs::create_dir(&server).unwrap();
    let is_safe = || assert_eq!(fs::read(server.join("precious/inside/file")).unwrap(), b"1");

    let tree = make(&server);
    assert_eq!(copy(&tree, &here, false), [""; 0]);
    assert_eq!(fs::read_link(here.join("tree/a/far")).unwrap(), Path::new("../../precious"));
    assert_eq!(fs::read_link(here.join("tree/round")).unwrap(), Path::new("."));
    is_safe();

    fs::create_dir_all(server.join("into/tree")).unwrap();
    assert_eq!(copy(&tree, &server.join("into"), true), [""; 0]);
    assert!(!tree.exists() && server.join("into/tree/a/b/file").exists());
    is_safe();

    fs::remove_dir_all(here.join("tree")).unwrap();
    assert_eq!(copy(&server.join("into/tree"), &here, true), [""; 0]);
    assert!(here.join("tree/a/b/file").exists() && !server.join("into/tree").exists());
    is_safe();

    // The same folder on a server and on a disk
    if let Some(disk) = std::env::var_os("MARGIB_DISK").map(|d| PathBuf::from(d).join(server.file_name().unwrap())) {
        for (from, to) in [(&server, &disk), (&disk, &server)] {
            for moves in [true, false] {
                copy(&from.join("precious/inside/file"), &to.join("precious/inside"), moves);
                is_safe();
                copy(&from.join("precious/inside"), &to.join("precious"), moves);
                is_safe();
            }
        }
    }

    // The same folder under another path
    for moves in [true, false] {
        fs::create_dir_all(server.join("into/precious")).unwrap();
        let door = server.join("into/door");
        links::make(&Path::new("..").join("precious"), &door).unwrap();
        copy(&door.join("inside/file"), &server.join("precious/inside"), moves);
        is_safe();
        copy(&door.join("inside"), &server.join("precious"), moves);
        is_safe();
        // A link and the file that it leads to
        links::make(Path::new("../precious/inside/file"), &server.join("into/file")).unwrap();
        copy(&server.join("into/file"), &server.join("precious/inside"), moves);
        is_safe();
        files::delete(&server.join("into"), &Cancel::default()).unwrap();
        is_safe();
    }

    let tree = make(&server);
    files::replace_whole(&tree.join("to file"), b"changed").unwrap();
    assert!(fs::read(tree.join("file")).unwrap() == b"changed" && links::target(&tree.join("to file")).unwrap().is_some());
    files::delete(&tree.join("far"), &Cancel::default()).unwrap();
    is_safe();
    files::delete(&tree, &Cancel::default()).unwrap();
    assert!(!tree.exists());
    is_safe();
    files::delete(&server, &Cancel::default()).unwrap();
    fs::remove_dir_all(&here).unwrap();
}

/// FTP servers without the command for rights refuse to set them, and that is not a reason to lose the text.
#[test]
#[ignore = "needs a server"]
fn a_text_is_saved_on_a_server() {
    let folder = PathBuf::from(std::env::var_os("MARGIB_SERVER").expect("MARGIB_SERVER")).join(format!("text {}", std::process::id()));
    fs::create_dir(&folder).unwrap();
    let file = folder.join("page.html");
    fs::write(&file, "old").unwrap();
    let draft = Draft::new(&file, "new and longer".as_bytes(), textfile::modified(&file)).unwrap();
    draft.send(&file).unwrap();
    assert!(draft.is_there());
    draft.discard();
    assert_eq!(fs::read(&file).unwrap(), b"new and longer");
    assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);

    // What really fails is told
    assert!(files::replace_whole(&folder.join("missing/page.html"), b"new").is_err());
    fs::remove_file(&file).unwrap();
    fs::remove_dir(&folder).unwrap();
}
