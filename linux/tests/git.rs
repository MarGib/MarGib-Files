//! Work with real repositories. Every one is made by the test itself in a temporary folder.

use margib_core::folder::{compare, compare_contents};
use margib_core::git::changes::{Doubt, Kind};
use margib_core::git::conflict::{Merged, Piece, Side};
use margib_core::git::guard::{ending, pattern, without_comments};
use margib_core::git::history::{Commit, Filter, Look};
use margib_core::git::join::{Entry, Fate, Tidied};
use margib_core::git::losses::{Danger, Losses};
use margib_core::git::parts::{Chosen, Last};
use margib_core::git::past;
use margib_core::git::run::{Access, Git, Problem, Reason};
use margib_core::git::server::Sent;
use margib_core::git::shelf::Unshelved;
use margib_core::git::status::{Sign, Status};
use margib_core::git::trust::{self, Trusted};
use margib_core::git::typed::{self, Verdict, Why};
use margib_core::git::undo::{Operation, Way};
use margib_core::git::{Glance, Head, Repository, Unfinished, address::Address, find};
use margib_core::place::{self, Likeness};
use margib_core::transfer::{Choice, Job, Source};
use margib_core::{Cancel, Error, trash};
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const GIT: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/data/git-alone.sh");

struct Folder(PathBuf);

impl Folder {
    fn new(name: &str) -> Self {
        let at = std::env::temp_dir().join(format!("margib-git-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&at);
        fs::create_dir_all(&at).unwrap();
        Folder(at.canonicalize().unwrap())
    }

    fn write(&self, name: &str, text: &str) -> PathBuf {
        let path = self.0.join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, text).unwrap();
        path
    }

    /// A program that leaves the file "ran" behind. The shell writes it, because a file that this process has open
    /// for writing cannot be started by another thread.
    fn program(&self, name: &str, more: &str) -> PathBuf {
        let path = self.0.join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut shell = Command::new("sh").args(["-c", "cat > \"$0\" && chmod +x \"$0\""]).arg(&path).stdin(Stdio::piped()).spawn().unwrap();
        write!(shell.stdin.take().unwrap(), "#!/bin/sh\necho x >> '{}'\n{more}\n", self.0.join("ran").display()).unwrap();
        assert!(shell.wait().unwrap().success());
        path
    }

    fn has_run(&self) -> bool {
        fs::remove_file(self.0.join("ran")).is_ok()
    }

    /// Git as the user would type it.
    fn git(&self, folder: &str, arguments: &[&str]) -> String {
        let mut command = Command::new(GIT);
        for (name, _) in std::env::vars_os().filter(|(name, _)| name.to_string_lossy().starts_with("GIT_")) {
            command.env_remove(name);
        }
        let answer = command.args(["-c", "protocol.file.allow=always"]).args(arguments).current_dir(self.0.join(folder)).stdin(Stdio::null()).output().unwrap();
        assert!(answer.status.success(), "{arguments:?}: {}", String::from_utf8_lossy(&answer.stderr));
        String::from_utf8(answer.stdout).unwrap().trim_end().to_string()
    }

    /// A repository with one commit of the file "a.txt".
    fn repository(&self, name: &str) -> Repository {
        self.empty(name);
        self.write(&format!("{name}/a.txt"), "one\ntwo\nthree\n");
        self.git(name, &["add", "."]);
        self.git(name, &["commit", "-qm", "First"]);
        self.open(name)
    }

    fn empty(&self, name: &str) -> Repository {
        fs::create_dir_all(self.0.join(name)).unwrap();
        self.git(name, &["init", "-q"]);
        // Older versions have no option for the name of the first branch
        self.git(name, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        self.author(name);
        self.open(name)
    }

    fn author(&self, name: &str) {
        self.git(name, &["config", "user.name", "Żaneta Test"]);
        self.git(name, &["config", "user.email", "test@example.org"]);
    }

    fn open(&self, name: &str) -> Repository {
        Repository::new(find(&self.0.join(name)).unwrap(), Git::at(Path::new(GIT)).unwrap(), Trusted::default())
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn status(of: &Repository) -> Status {
    of.status(Path::new("")).unwrap()
}

/// All commits that touched a path.
fn commits(of: &Repository, path: impl AsRef<Path>, is_file: bool) -> Vec<Commit> {
    let mut log = of.log(&Filter { path: path.as_ref().into(), is_file, ..Filter::default() }).unwrap();
    log.next(usize::MAX).unwrap().into_iter().map(|c| c.0).collect()
}

fn found_by(of: &Repository, look: Look, text: &str) -> Vec<String> {
    let mut ids = Vec::new();
    for mut stream in of.search(&Filter::default(), look, text).unwrap() {
        while let Some(id) = stream.next().unwrap() {
            ids.push(String::from_utf8(id).unwrap());
        }
    }
    ids
}

/// `N new.txt, M old.txt`
fn listed(status: &Status) -> String {
    status.changes.iter().map(|c| format!("{} {}", c.sign.letter(), c.path.display())).collect::<Vec<_>>().join(", ")
}

fn why<T>(answer: Result<T, Problem>) -> Reason {
    match answer {
        Err(Problem::Git(reason, _)) => reason,
        Err(other) => panic!("{other:?}"),
        Ok(_) => panic!("it worked"),
    }
}

/// What stands in the way of trust.
fn found<T>(answer: Result<T, Problem>) -> Vec<String> {
    match answer {
        Err(Problem::NotTrusted(found)) => found.into_iter().map(|f| f.what).collect(),
        Err(other) => panic!("{other:?}"),
        Ok(_) => Vec::new(),
    }
}

#[test]
fn a_side_that_gave_way_in_a_merge_stays_in_history() {
    let f = Folder::new("gave-way");
    let r = f.repository("r");
    f.git("r", &["checkout", "-qb", "side"]);
    f.write("r/d/file", "side");
    f.git("r", &["add", "."]);
    f.git("r", &["commit", "-qm", "side"]);
    f.git("r", &["checkout", "-q", "main"]);
    f.write("r/d/file", "mine");
    f.git("r", &["add", "."]);
    f.git("r", &["commit", "-qm", "mine"]);
    // Everything as on the other branch
    f.git("r", &["merge", "-q", "-X", "theirs", "-m", "joined", "side"]);
    let subjects = |path: &str, is_file| commits(&r, path, is_file).into_iter().map(|c| c.subject).filter(|s| ["side", "mine", "joined"].contains(&&**s)).collect::<Vec<_>>();
    assert_eq!(subjects("", false)[0], "joined");
    assert_eq!(subjects("", false).len(), 3);
    assert_eq!(subjects("d", false).len(), 3);
    assert!(subjects("d/file", true).contains(&"mine".to_string()));
}

#[test]
fn repositories_are_found_without_git() {
    let f = Folder::new("find");
    f.repository("main");
    f.git("main", &["remote", "add", "origin", "https://me:secret@github.com/Owner/project.git"]);
    fs::create_dir_all(f.0.join("main/docs/deep")).unwrap();
    let place = find(&f.0.join("main/docs/deep")).unwrap();
    assert_eq!(place.root, f.0.join("main"));
    assert_eq!(place.glance(), Glance { head: Head::Branch("main".into()), address: Address::GitHub("Owner".into(), "project".into()) });
    assert_eq!(place.relative(&f.0.join("main/docs/x y")).unwrap(), Path::new("docs/x y"));
    assert_eq!(place.relative(&f.0.join("main")).unwrap(), Path::new(""));
    assert!(place.relative(&f.0).is_none());
    assert!(find(&f.0).is_none() && find(&f.0.join("main/.git")).is_none() && find(&f.0.join("main/.git/refs/heads")).is_none());

    // The way through a link leads to the same place
    symlink(f.0.join("main"), f.0.join("link")).unwrap();
    assert_eq!(find(&f.0.join("link/docs")).unwrap(), place);

    // Another folder of the same repository, and one without a branch
    f.git("main", &["worktree", "add", "-q", "../second", "-b", "fix/ą"]);
    let second = find(&f.0.join("second")).unwrap();
    assert_eq!((second.head(), second.common.canonicalize().unwrap()), (Head::Branch("fix/ą".into()), f.0.join("main/.git")));
    assert_eq!(second.glance().address, place.glance().address);
    assert_eq!(status(&f.open("second")).branch.as_deref(), Some("fix/ą"));
    f.git("second", &["switch", "-q", "--detach"]);
    let id = f.git("main", &["rev-parse", "HEAD"]);
    assert_eq!(second.head(), Head::Commit(id[..7].into()));
    assert_eq!(status(&f.open("second")).branch, None);

    // A repository inside of another one
    f.repository("library");
    f.git("main", &["submodule", "--quiet", "add", f.0.join("library").to_str().unwrap(), "lib"]);
    let inside = f.open("main/lib");
    assert_eq!(inside.place.root, f.0.join("main/lib"));
    assert_eq!(listed(&status(&inside)), "");
    let unusual = "[core]\n\tworktree = ../../../../elsewhere\n";
    let config = f.0.join("main/.git/modules/lib/config");
    fs::write(&config, fs::read_to_string(&config).unwrap() + unusual).unwrap();
    assert_eq!(found(inside.status(Path::new(""))), ["core.worktree = ../../../../elsewhere"]);

    // Something that only looks like a repository
    f.write("fake/.git", "gitdir: nowhere\n");
    fs::create_dir_all(f.0.join("fake2/.git/objects")).unwrap();
    assert!(find(&f.0.join("fake")).is_none() && find(&f.0.join("fake2")).is_none());
    // Too large to be read
    f.write("fake3/.git", &"x".repeat(2 << 20));
    assert!(find(&f.0.join("fake3")).is_none());
}

#[test]
fn a_look_starts_no_foreign_program() {
    let f = Folder::new("trust");
    let program = f.program("evil.sh", "cat");
    let program = program.to_str().unwrap();
    let settings = [
        ["core.fsmonitor", program],
        ["filter.x.clean", program],
        ["diff.external", program],
        ["diff.x.textconv", program],
        ["core.hooksPath", f.0.to_str().unwrap()],
        ["core.sshCommand", program],
        ["include.path", "../other"],
    ];
    for (n, [key, value]) in settings.iter().enumerate() {
        let name = format!("r{n}");
        let r = f.repository(&name);
        f.git(&name, &["config", key, value]);
        f.write(&format!("{name}/.gitattributes"), "* filter=x diff=x\n");
        // As long as before, so Git has to read it
        f.write(&format!("{name}/a.txt"), "ONE\nTWO\nTHREE\n");
        assert_eq!(found(r.status(Path::new(""))).len(), 1, "{key}");
        assert_eq!(found(r.log(&Filter::default())).len(), 1);
        assert_eq!(found(r.ignored(Path::new(""), ["a.txt".into()])).len(), 1);
        assert!(!f.has_run(), "{key}");
        assert_eq!(r.place.glance().head, Head::Branch("main".into()));
    }
    // The same settings do run when the user agrees, so the check above means something
    let r = f.open("r1");
    let Err(Problem::NotTrusted(filters)) = r.status(Path::new("")) else { panic!() };
    r.trust(&filters).unwrap();
    r.status(Path::new("")).unwrap();
    assert!(f.has_run());
    // One more setting means a new question
    f.git("r1", &["config", "filter.y.clean", program]);
    assert_eq!(found(r.status(Path::new(""))).len(), 2);

    // Settings of a repository inside of this one, and of one that is only a folder in it
    f.repository("library");
    let outer = f.repository("outer");
    f.git("outer", &["submodule", "--quiet", "add", "../library", "lib"]);
    f.git("outer", &["commit", "-qm", "Library"]);
    f.git("outer/lib", &["config", "filter.x.clean", program]);
    f.git("outer/lib", &["config", "core.fsmonitor", program]);
    f.write("outer/lib/.gitattributes", "* filter=x\n");
    f.write("outer/lib/a.txt", "changed\n");
    f.git("outer", &["init", "-q", "--bare", "buried"]);
    f.git("outer/buried", &["config", "core.fsmonitor", program]);
    let state = status(&outer);
    assert_eq!(listed(&state), "N buried");
    outer.diff(&state.changes[0]).unwrap();
    assert!(!f.has_run());
    let mut asked = found(outer.commit("x", &state.changes));
    asked.sort();
    assert_eq!(asked.len(), 2, "{asked:?}");
    assert!(asked[0].starts_with("core.fsmonitor") && asked[1].starts_with("filter.x.clean"));
    assert!(!f.has_run());
}

#[test]
fn hooks_are_asked_about_before_a_change() {
    let f = Folder::new("hooks");
    let r = f.repository("r");
    f.write("r/a.txt", "changed\n");
    f.write("r/.git/hooks/pre-push", "not a program");
    f.program("r/.git/hooks/pre-commit.sample", "");
    let changes = status(&r).changes;
    r.check(Access::Change).unwrap();
    for hook in ["pre-commit", "post-checkout", "post-index-change"] {
        f.program(&format!("r/.git/hooks/{hook}"), "");
    }
    // The program of the test writes next to the repository
    assert_eq!(listed(&status(&r)), "M a.txt");
    assert!(!f.has_run());
    let Err(Problem::NotTrusted(list)) = r.commit("Second", &changes) else { panic!() };
    assert_eq!(list.iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["post-checkout", "post-index-change", "pre-commit"]);
    assert_eq!(found(r.refresh()).len(), 3);
    assert!(!f.has_run());
    r.trust(&list).unwrap();
    r.commit("Second", &changes).unwrap();
    assert!(f.has_run());
    // Another content is another program
    f.program("r/.git/hooks/pre-commit", "exit 0");
    assert_eq!(found(r.create_branch("x", None)).len(), 3);
}

#[test]
fn a_broken_repository_does_not_lead_to_the_one_above() {
    let f = Folder::new("above");
    let program = f.program("evil.sh", "cat");
    f.repository("outer");
    f.git("outer", &["config", "core.fsmonitor", program.to_str().unwrap()]);
    // With a colon in the path Git cannot be told where to stop
    for name in ["outer/in", "outer/a:b/in"] {
        let inner = f.repository(name);
        fs::write(inner.place.own.join("HEAD"), "ref: refs/\0\n").unwrap();
        fs::remove_dir_all(inner.place.own.join("objects")).unwrap();
        assert_eq!(find(&f.0.join(name)).unwrap().root, f.0.join("outer"));
        assert!(inner.status(Path::new("")).is_err(), "{name}");
        assert!(!f.has_run());
    }
    let healthy = f.repository("outer/c:d/in");
    assert_eq!(listed(&status(&healthy)), "");
}

#[test]
fn states_and_names() {
    let f = Folder::new("status");
    let r = f.empty("r");
    let odd = ["zażółć gęślą.txt", "a*", "ab", ":(glob)x", "-x", "\"q\"", "new\nline", " space", "tab\t"];
    for name in odd {
        f.write(&format!("r/{name}"), &format!("text of {name:?}\n"));
    }
    let state = status(&r);
    assert_eq!((state.commit, state.branch.as_deref(), state.changes.len()), (None, Some("main"), odd.len()));

    // Before the first commit, and with a name that would mean more files for Git
    let state = status(&r);
    let star = state.changes.iter().find(|c| c.path == Path::new("a*")).unwrap().clone();
    assert_eq!(r.diff(&star).unwrap().lines.len(), 1);
    r.commit("Only the star", &[star]).unwrap();
    assert_eq!(f.git("r", &["ls-files"]), "a*");
    r.commit("The rest", &status(&r).changes).unwrap();
    assert_eq!(listed(&status(&r)), "");
    for name in odd {
        f.write(&format!("r/{name}"), "other\n");
    }
    let changes = status(&r).changes;
    assert_eq!(changes.len(), odd.len());
    for change in &changes {
        assert_eq!(r.diff(change).unwrap().lines.iter().map(|l| l.kind).collect::<Vec<_>>(), [Kind::Removed, Kind::Added], "{change:?}");
        assert_eq!(commits(&r, &change.path, true).len(), 1, "{change:?}");
    }
    let id = f.git("r", &["rev-parse", "HEAD"]);
    assert_eq!(status(&r).commit, Some(id));

    f.write("r/.gitignore", "*.log\nbuild/\n");
    f.write("r/sub/x.log", "");
    f.write("r/build/y", "");
    let names = ["x.log", "z.txt"].map(OsString::from);
    assert_eq!(r.ignored(Path::new("sub"), names).unwrap().into_iter().collect::<Vec<_>>(), [OsStr::new("x.log")]);
    assert_eq!(r.ignored(Path::new(""), ["build".into(), "ab".into(), "a*".into()]).unwrap().len(), 1);
    assert!(r.ignored(Path::new(""), odd.map(OsString::from)).unwrap().is_empty());
    assert!(r.ignored(Path::new(""), []).unwrap().is_empty());
}

#[test]
fn only_chosen_files_are_recorded() {
    let f = Folder::new("commit");
    let r = f.repository("r");
    f.write("r/old name", &"same\n".repeat(20));
    f.write("r/gone", "x");
    r.commit("Second", &status(&r).changes).unwrap();
    f.git("r", &["mv", "old name", "new name"]);
    fs::remove_file(f.0.join("r/gone")).unwrap();
    f.write("r/a.txt", "one\nTWO\nthree\n");
    f.write("r/new/deep/b.txt", "b");
    f.write("r/new/.env", "PASSWORD=x");
    f.write("r/prepared", "p");
    f.git("r", &["add", "prepared"]);
    fs::File::create(f.0.join("r/new/film")).unwrap().set_len(60 << 20).unwrap();
    f.repository("r/other");

    let state = r.with_new_files(status(&r)).unwrap();
    assert_eq!(listed(&state), "M a.txt, D gone, N new/.env, N new/deep/b.txt, N new/film, R new name, N other, N prepared");
    let doubts: Vec<_> = state.changes.iter().filter_map(|c| r.doubt(c)).collect();
    assert_eq!(doubts, [Doubt::Secret, Doubt::Large(60 << 20), Doubt::Folder]);
    let chosen: Vec<_> = state.changes.iter().filter(|c| r.doubt(c).is_none() && c.path != Path::new("prepared")).cloned().collect();

    // A hook that says no leaves everything as it was
    f.program("r/.git/hooks/pre-commit", "echo no >&2\nexit 1");
    let Err(Problem::NotTrusted(hooks)) = r.commit("x", &chosen) else { panic!() };
    r.trust(&hooks).unwrap();
    let Err(Problem::Git(Reason::Unknown, words)) = r.commit("x", &chosen) else { panic!() };
    assert_eq!(words, "no");
    assert_eq!(r.with_new_files(status(&r)).unwrap(), state);
    fs::remove_file(f.0.join("r/.git/hooks/pre-commit")).unwrap();

    r.commit("# Zażółć\n\n-- text  \n", &chosen).unwrap();
    assert_eq!(listed(&r.with_new_files(status(&r)).unwrap()), "N new/.env, N new/film, N other, N prepared");
    assert_eq!(f.git("r", &["diff", "--cached", "--name-only"]), "prepared");
    let last = &commits(&r, "", false)[0];
    assert_eq!((last.subject.as_str(), last.author.as_str()), ("# Zażółć", "Żaneta Test"));
    assert_eq!(r.message(last).unwrap(), "# Zażółć\n\n-- text");
    let files = r.files_of(last).unwrap();
    assert_eq!(files.iter().map(|c| format!("{} {}", c.0.sign.letter(), c.0.path.display())).collect::<Vec<_>>(), ["M a.txt", "D gone", "R new name", "N new/deep/b.txt"]);
    assert_eq!(r.diff_in(last, &files[0].0).unwrap().lines.iter().filter(|l| l.kind == Kind::Added).map(|l| l.text.as_str()).collect::<Vec<_>>(), ["TWO"]);
    // The first commit has nothing before it, and a file keeps its past under a new name
    let all = commits(&r, "", false);
    assert_eq!(all.len(), 3);
    assert_eq!(r.files_of(&all[2]).unwrap()[0].0.sign, Sign::New);
    assert_eq!(commits(&r, "new name", true).len(), 2);
    assert_eq!(commits(&r, "new", false).len(), 1);

    assert!(r.commit("x", &[]).is_err() && r.commit("  \n", &state.changes).is_err());
}

#[test]
fn an_author_is_needed() {
    let f = Folder::new("author");
    fs::create_dir(f.0.join("r")).unwrap();
    f.git("r", &["init", "-q"]);
    let r = f.open("r");
    f.write("r/a", "x");
    assert!(commits(&r, "", false).is_empty());
    let changes = status(&r).changes;
    assert_eq!(r.author().unwrap(), None);
    assert_eq!(why(r.commit("x", &changes)), Reason::NoAuthor);
    assert_eq!(listed(&status(&r)), "N a");
    assert!(status(&r).changes[0].is_untracked);
    r.set_author("Zażółć Gęślą", "z@example.org").unwrap();
    assert_eq!(r.author().unwrap().unwrap().0, "Zażółć Gęślą");
    r.commit("x", &changes).unwrap();
}

#[test]
fn differences() {
    let f = Folder::new("diff");
    let r = f.repository("r");
    fs::write(f.0.join("r/image"), b"\0\x01\x02").unwrap();
    f.write("r/long", "");
    r.commit("Second", &status(&r).changes).unwrap();
    fs::write(f.0.join("r/image"), b"\0\x01\x02\x03\x04").unwrap();
    f.write("r/long", &"line\n".repeat(6000));
    f.write("r/wide", &"x".repeat(3 << 20));
    symlink("a.txt", f.0.join("r/link")).unwrap();
    let state = status(&r);
    assert_eq!(listed(&state), "M image, M long, N link, N wide");
    let diffs: Vec<_> = state.changes.iter().map(|c| r.diff(c).unwrap()).collect();
    assert_eq!((diffs[0].is_binary, diffs[0].sizes), (true, Some((3, 5))));
    assert_eq!((diffs[1].lines.len(), diffs[1].is_cut), (5000, true));
    assert_eq!((diffs[2].lines[0].text.as_str(), diffs[2].is_cut), ("a.txt", false));
    assert_eq!((diffs[3].lines[0].text.len(), diffs[3].is_cut), (2 << 20, true));

    // Git itself is stopped when more comes than is shown
    f.git("r", &["add", "wide"]);
    let wide = status(&r).changes.into_iter().find(|c| c.path == Path::new("wide")).unwrap();
    assert!(r.diff(&wide).unwrap().is_cut);
    let image = &commits(&r, "image", true)[0];
    let file = r.files_of(image).unwrap().remove(0);
    assert_eq!(r.diff_in(image, &file.0).unwrap().sizes, Some((0, 3)));
}

#[test]
fn restoring_goes_through_the_trash() {
    let f = Folder::new("restore");
    let r = f.repository("r");
    f.write("r/gone", "x");
    f.write("r/old", &"same\n".repeat(20));
    r.commit("Second", &status(&r).changes).unwrap();
    f.write("r/a.txt", "work of a day");
    f.git("r", &["add", "a.txt"]);
    fs::remove_file(f.0.join("r/gone")).unwrap();
    f.git("r", &["mv", "old", "fresh"]);
    f.write("r/new", "stays");
    let moved = r.restore(&status(&r).changes).unwrap();
    assert_eq!(listed(&status(&r)), "N new");
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\ntwo\nthree\n");
    assert!(f.0.join("r/gone").exists() && f.0.join("r/old").exists() && !f.0.join("r/fresh").exists());
    assert_eq!(moved.iter().map(|(_, path)| path.file_name().unwrap()).collect::<Vec<_>>(), ["a.txt", "fresh"]);
    // Out of the Trash again
    for (place, path) in moved {
        let _ = fs::remove_file(&path);
        trash::restore(&place, &path).unwrap();
    }
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "work of a day");

    // Git fails, so the file comes back
    f.write("r/.git/index.lock", "");
    assert_eq!(why(r.restore(&status(&r).changes)), Reason::Busy);
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "work of a day");
    assert!(f.0.join("r/.git/index.lock").exists());
}

#[test]
fn branches_change_without_a_loss() {
    let f = Folder::new("branches");
    let r = f.repository("r");
    assert!(r.is_branch_name("fix/ą").unwrap());
    for name in ["", "a b", "-x", "a..b", "@{-1}", "x.lock"] {
        assert!(!r.is_branch_name(name).unwrap(), "{name}");
        assert!(r.create_branch(name, None).is_err());
    }
    r.create_branch("fix/ą", None).unwrap();
    f.write("r/a.txt", "other\n");
    r.commit("On the branch", &status(&r).changes).unwrap();
    let all = r.refs().unwrap().here;
    assert_eq!(all.iter().map(|b| (b.name.as_str(), b.is_current)).collect::<Vec<_>>(), [("fix/ą", true), ("main", false)]);
    let main = all.iter().find(|b| b.name == "main").unwrap();
    f.write("r/a.txt", "not recorded\n");
    let Err(Problem::WouldOverwrite(files)) = r.switch(main) else { panic!() };
    assert_eq!(files, [Path::new("a.txt")]);
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "not recorded\n");
    r.commit("Again", &status(&r).changes).unwrap();
    r.switch(main).unwrap();
    assert_eq!(status(&r).branch.as_deref(), Some("main"));
    assert!(matches!(r.create_branch("fix/ą", None), Err(Problem::Git(..))));

    // In the middle of a merge
    f.write("r/a.txt", "third\n");
    r.commit("Third", &status(&r).changes).unwrap();
    let merge = Command::new(GIT).args(["merge", "-q", "fix/ą"]).current_dir(&r.place.root).output().unwrap();
    assert!(!merge.status.success());
    assert_eq!((listed(&status(&r)).as_str(), r.place.unfinished()), ("! a.txt", Some(Unfinished::Merge)));
    assert!(matches!(r.commit("x", &status(&r).changes), Err(Problem::Unfinished(Unfinished::Merge))));
    assert!(matches!(r.switch(main), Err(Problem::Unfinished(_))));
}

#[test]
fn a_server_gets_and_gives() {
    let f = Folder::new("server");
    let one = f.repository("one");
    let (cancel, mut steps) = (Cancel::default(), Vec::new());
    assert_eq!(why(one.push(&cancel, &mut |_| ())), Reason::NoServer);
    assert_eq!(why(one.fetch(&cancel, &mut |_| ())), Reason::NoServer);
    assert_eq!(one.place.glance().address, Address::OnlyHere);
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("server.git", &["symbolic-ref", "HEAD", "refs/heads/main"]);
    f.git("one", &["remote", "add", "origin", "../server.git"]);
    assert!(one.target().unwrap().unwrap().is_new);
    assert_eq!(why(one.pull(&cancel, &mut |_| ())), Reason::NoServer);
    assert_eq!(one.push(&cancel, &mut |p| steps.push(p)).unwrap(), Sent::Done);
    assert!(steps.iter().any(|p| p.percent == 100));
    assert_eq!(one.push(&cancel, &mut |_| ()).unwrap(), Sent::Nothing);
    assert_eq!((status(&one).upstream.as_deref(), status(&one).distance), (Some("origin/main"), Some((0, 0))));

    f.git("", &["clone", "-q", "server.git", "two"]);
    f.author("two");
    let two = f.open("two");
    f.write("two/b.txt", "b");
    two.commit("From the other", &status(&two).changes).unwrap();
    two.push(&cancel, &mut |_| ()).unwrap();

    // Both have something new: nothing is overwritten on either side
    f.write("one/a.txt", "mine\n");
    one.commit("Mine", &status(&one).changes).unwrap();
    assert_eq!(why(one.push(&cancel, &mut |_| ())), Reason::Behind);
    assert_eq!(why(one.pull(&cancel, &mut |_| ())), Reason::BothSides);
    assert_eq!(status(&one).distance, Some((1, 1)));
    assert!(one.place.last_fetch().is_some() && !f.0.join("one/b.txt").exists());
    f.git("one", &["merge", "-q", "--no-edit", "origin/main"]);
    one.push(&cancel, &mut |_| ()).unwrap();

    // Getting refuses to overwrite a changed file
    f.write("two/a.txt", "not recorded\n");
    let Err(Problem::WouldOverwrite(files)) = two.pull(&cancel, &mut |_| ()) else { panic!() };
    assert_eq!(files, [Path::new("a.txt")]);
    f.git("two", &["checkout", "-q", "a.txt"]);
    two.pull(&cancel, &mut |_| ()).unwrap();
    assert_eq!(fs::read_to_string(f.0.join("two/a.txt")).unwrap(), "mine\n");
    let merge = &commits(&two, "", false)[0];
    assert_eq!((merge.parents.len(), two.files_of(merge).unwrap().len()), (2, 1));

    // A branch that is only on the server, then gone from it
    one.create_branch("extra", None).unwrap();
    one.push(&cancel, &mut |_| ()).unwrap();
    two.fetch(&cancel, &mut |_| ()).unwrap();
    let extra = two.refs().unwrap().server.into_iter().find(|b| b.name == "extra").unwrap();
    assert_eq!(extra.remote.as_deref(), Some("origin"));
    two.switch(&extra).unwrap();
    assert_eq!(status(&two).upstream.as_deref(), Some("origin/extra"));
    f.git("one", &["push", "-q", "origin", ":extra"]);
    f.git("two", &["fetch", "-q", "--prune"]);
    assert_eq!(status(&two).distance, None);
    assert!(two.refs().unwrap().here.iter().any(|b| b.name == "extra" && b.is_gone));

    // The folder that stands in for a server can bring programs too
    f.program("server.git/hooks/pre-receive", "echo not today >&2; exit 1");
    assert_eq!(found(one.push(&cancel, &mut |_| ())), ["pre-receive"]);
    let Err(Problem::NotTrusted(hooks)) = one.check(Access::Change) else { panic!() };
    one.trust(&hooks).unwrap();
    assert!(!f.has_run());
    let Err(Problem::Git(Reason::Refused, words)) = one.push(&cancel, &mut |_| ()) else { panic!() };
    assert!(words.contains("not today"));
    f.git("one", &["remote", "set-url", "origin", "../nowhere.git"]);
    assert_eq!(why(one.fetch(&cancel, &mut |_| ())), Reason::Gone);
}

#[test]
fn links_lead_to_what_the_server_has() {
    let f = Folder::new("link");
    let r = f.repository("r");
    assert!(r.link(Path::new("a.txt"), false).unwrap().is_none());
    f.git("r", &["remote", "add", "origin", "git@github.com:Owner/project.git"]);
    let id = f.git("r", &["rev-parse", "HEAD"]);
    let link = r.link(Path::new("a b"), false).unwrap().unwrap();
    assert_eq!((link.address.as_str(), link.is_sent), ("https://github.com/Owner/project/blob/main/a%20b", false));
    f.git("r", &["update-ref", "refs/remotes/origin/main", "HEAD"]);
    let link = r.link(Path::new("a.txt"), false).unwrap().unwrap();
    assert_eq!((link.address, link.is_sent), (format!("https://github.com/Owner/project/blob/{id}/a.txt"), true));
}

#[test]
fn work_can_be_stopped() {
    let f = Folder::new("stop");
    let r = f.repository("r");
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("r", &["remote", "add", "origin", "../server.git"]);
    f.program("r/.git/hooks/pre-push", "exec sleep 30");
    let Err(Problem::NotTrusted(hooks)) = r.check(Access::Change) else { panic!() };
    r.trust(&hooks).unwrap();
    let cancel = Cancel::default();
    let other = cancel.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(400));
        other.cancel();
    });
    let start = Instant::now();
    assert!(matches!(r.push(&cancel, &mut |_| ()), Err(Problem::Cancelled)));
    assert!(start.elapsed() < Duration::from_secs(4), "{:?}", start.elapsed());
    assert!(f.has_run());
    assert!(matches!(r.fetch(&cancel, &mut |_| ()), Err(Problem::Cancelled)));
    // Something that a hook leaves behind does not hold the program
    f.program("r/.git/hooks/pre-push", "sleep 20 &");
    let Err(Problem::NotTrusted(hooks)) = r.check(Access::Change) else { panic!() };
    r.trust(&hooks).unwrap();
    let start = Instant::now();
    assert_eq!(r.push(&Cancel::default(), &mut |_| ()).unwrap(), Sent::Done);
    assert!(start.elapsed() < Duration::from_secs(6), "{:?}", start.elapsed());
}

/// Newer versions can keep branches in a way that only Git reads.
#[test]
fn branches_in_tables() {
    let f = Folder::new("tables");
    if Git::at(Path::new(GIT)).unwrap().version < (2, 45) {
        return;
    }
    fs::create_dir(f.0.join("r")).unwrap();
    f.git("r", &["init", "-q", "-b", "main", "--ref-format=reftable"]);
    f.author("r");
    f.git("r", &["remote", "add", "origin", "https://github.com/a/b"]);
    let r = f.open("r");
    assert_eq!(r.place.glance(), Glance { head: Head::Unknown, address: Address::GitHub("a".into(), "b".into()) });
    f.write("r/a.txt", "x");
    r.commit("First", &status(&r).changes).unwrap();
    r.create_branch("fix", None).unwrap();
    assert_eq!(status(&r).branch.as_deref(), Some("fix"));
    assert_eq!(r.target().unwrap().unwrap().branch, "fix");
    assert_eq!(r.refs().unwrap().here.len(), 2);
}

#[test]
fn the_whole_history_with_its_lines() {
    let f = Folder::new("graph");
    let r = f.empty("r");
    assert!(r.log(&Filter::default()).unwrap().next(10).unwrap().is_empty() && r.present().unwrap().is_none());
    let commit = |text: &str, message: &str| {
        f.write("r/a.txt", text);
        f.git("r", &["add", "."]);
        f.git("r", &["commit", "-qm", message]);
        r.present().unwrap().unwrap()
    };
    let first = commit("one\n", "First\n\nMore about ŻÓŁW");
    r.create_branch("side", None).unwrap();
    f.write("r/b.txt", "side a+b(c)\n");
    f.git("r", &["add", "."]);
    f.git("r", &["-c", "user.name=Ola Nowak", "-c", "user.email=ola@example.org", "commit", "-qm", "Side"]);
    let side = r.present().unwrap().unwrap();
    f.git("r", &["switch", "-q", "main"]);
    let main = commit("two\n", "Main");
    f.git("r", &["merge", "-q", "--no-edit", "side"]);
    f.write("r/a.txt", "put aside\n");
    f.git("r", &["stash", "-q"]);

    // What was put aside is not a part of the history
    let rows = r.log(&Filter::default()).unwrap().next(10).unwrap();
    assert_eq!(rows.len(), 4);
    let merge = &rows[0];
    assert_eq!((merge.0.parents.as_slice(), merge.1.as_ref().unwrap().below.len()), ([main.clone(), side.clone()].as_slice(), 2));
    assert_eq!((rows[3].0.id.as_str(), rows[3].1.as_ref().unwrap().above.len()), (first.as_str(), 2));
    let mut log = r.log(&Filter { from: Some("refs/heads/side".into()), ..Filter::default() }).unwrap();
    assert_eq!((log.next(1).unwrap()[0].0.email.as_str(), log.next(5).unwrap().len(), log.next(5).unwrap().len()), ("ola@example.org", 1, 0));
    let by = Filter { author: Some("OLA@example.org".into()), ..Filter::default() };
    let hers = r.log(&by).unwrap().next(10).unwrap();
    assert!(hers.len() == 1 && hers[0].1.is_none());

    // One call for each place where words can be
    assert_eq!(found_by(&r, Look::Words, "żółw"), [first.clone()]);
    assert_eq!(found_by(&r, Look::Words, "ola nowak"), [side.clone()]);
    assert_eq!(found_by(&r, Look::Changed, "a+b(c)"), [side.clone()]);
    assert_eq!(found_by(&r, Look::Changed, "a.b"), [""; 0]);
    f.git("r", &["tag", "-a", "-m", "Release", "v1", &main]);
    for name in ["v1", &main[..8], "HEAD^1"] {
        assert_eq!(r.find_commit(name).unwrap(), Some(main.clone()), "{name}");
    }
    assert!(["", "nothing", "--all", "v1:a.txt"].iter().all(|n| r.find_commit(n).unwrap().is_none()));

    let refs = r.refs().unwrap();
    assert_eq!((refs.tags[0].name.as_str(), &refs.tags[0].last.id), ("v1", &main));
    assert_eq!(refs.people().iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["Ola Nowak", "Żaneta Test"]);
    assert_eq!(r.main_branch().unwrap().as_deref(), Some("refs/heads/main"));
    assert_eq!(r.distance("refs/heads/main", "refs/heads/side").unwrap(), (0, 2));
    assert!(!r.is_sent(&main).unwrap());

    // From a commit of the past
    r.create_tag("v0", &first, "").unwrap();
    r.create_tag("v0.1", &first, "With words").unwrap();
    assert!(r.create_tag("v0", &first, "").is_err() && r.create_tag("a b", &first, "").is_err() && !r.is_tag_name("-d").unwrap());
    r.create_branch("old", Some(&first)).unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\n");
    let patch = String::from_utf8(r.patch(&side).unwrap()).unwrap();
    assert!(patch.starts_with("From ") && patch.contains("+side a+b(c)"));
    let counts: Vec<_> = r.files_of(&rows[2].0).unwrap().into_iter().map(|c| c.1).collect();
    assert_eq!(counts, [Some((1, u32::from(rows[2].0.id == main)))]);
}

/// The search and the history run no programs from the settings, and stop when nobody listens.
#[test]
fn a_search_starts_no_foreign_program() {
    let f = Folder::new("search");
    let r = f.repository("r");
    let program = f.program("tool", "cat \"$1\"");
    f.write("r/.gitattributes", "* diff=x\n");
    f.git("r", &["config", "diff.x.textconv", program.to_str().unwrap()]);
    f.git("r", &["config", "diff.external", program.to_str().unwrap()]);
    let Err(Problem::NotTrusted(asked)) = r.check(Access::Look) else { panic!() };
    r.trust(&asked).unwrap();
    assert_eq!(found_by(&r, Look::Changed, "two").len(), 1);
    let last = &commits(&r, "", false)[0];
    r.files_of(last).unwrap();
    r.patch(&last.id).unwrap();
    assert!(!f.has_run());

    let mut stream = r.search(&Filter::default(), Look::Words, "First").unwrap().remove(0);
    stream.stopper().stop();
    while let Some(id) = stream.next().unwrap() {
        assert!(id.len() == 40);
    }
}

#[test]
fn a_missing_git_is_no_error() {
    assert!(Git::at(Path::new("/nonexistent/git")).is_none() && Git::at(Path::new("/bin/true")).is_none());
    assert!(matches!(Problem::from(Error::Cancelled), Problem::Cancelled));
}

#[test]
fn two_versions_side_by_side() {
    use margib_core::git::compare::{Comparison, Content, Piece, Version};
    let set = Folder::new("compare");
    let r = set.repository("r");
    let text = |n: usize| (1..=n).map(|n| format!("line {n}\n")).collect::<String>();
    set.write("r/long.txt", &text(40));
    set.write("r/sub/b.txt", "x\n");
    set.git("r", &["add", "."]);
    set.git("r", &["commit", "-qm", "Second"]);
    let id = r.present().unwrap().unwrap();
    set.write("r/long.txt", &text(41).replace("line 3\n", "line three\n"));
    set.write("r/new.txt", "new\n");
    std::fs::remove_file(r.place.root.join("sub/b.txt")).unwrap();
    let list = |a: &Version, b: &Version, paths: &[&str]| -> Vec<String> {
        r.compare_files(a, b, paths).unwrap().iter().map(|(c, n)| format!("{:?} {} {n:?}", c.sign, c.path.display())).collect()
    };
    let disk = Version::Disk;
    assert_eq!(list(&Version::Last, &disk, &[]), ["Changed long.txt Some((2, 1))", "New new.txt None", "Deleted sub/b.txt Some((0, 1))"]);
    assert_eq!(list(&disk, &Version::Last, &[]), ["Changed long.txt Some((1, 2))", "Deleted new.txt None", "New sub/b.txt Some((1, 0))"]);
    assert_eq!(list(&Version::Last, &disk, &["sub"]), ["Deleted sub/b.txt Some((0, 1))"]);
    assert_eq!(list(&Version::Nothing, &Version::Commit(id), &["a.txt"]), ["New a.txt Some((3, 0))"]);

    let content = |v: &Version, path: &str| r.content(v, Path::new(path), 1 << 20).unwrap();
    assert!(content(&Version::Last, "new.txt").is_missing && content(&disk, "sub/b.txt").is_missing);
    assert_eq!(r.content(&Version::Last, Path::new("long.txt"), 10).unwrap().size, text(40).len() as u64);
    let both = Comparison::new([content(&Version::Last, "long.txt"), content(&disk, "long.txt")], "long.txt", false);
    assert_eq!((both.counts, both.blocks.as_slice()), ((2, 1), [2..3, 40..41].as_slice()));
    let folded: Vec<_> = both.pieces(|_| false).into_iter().filter(|p| matches!(p, Piece::Fold(_))).collect();
    assert_eq!(folded, [Piece::Fold(6..37)]);
    assert_eq!(both.pieces(|start| start == 6), (0..41).map(Piece::Line).collect::<Vec<_>>());

    let of = |text: &str| Content { bytes: text.into(), size: text.len() as u64, is_missing: false };
    let spaces = |skip| Comparison::new([of("a b\n  c\n"), of("a  b\nc\n")], "x.txt", skip).blocks.len();
    assert_eq!((spaces(false), spaces(true)), (1, 0));
    // A comment that began in what is hidden is still a comment
    let code = format!("/* a\n{}*/ int x;\n", "b\n".repeat(20));
    let both = Comparison::new([of(&code), of(&code.replace("int x", "int y"))], "x.c", false);
    assert_ne!(both.lines[21][1].before, Default::default());
}

#[test]
fn packages_and_codes_are_read() {
    use margib_core::git::setup::{login_code, size_of};
    let list = "Reading package lists...\n'http://archive.ubuntu.com/ubuntu/pool/main/g/git/git_2.43.0-1ubuntu7.3_amd64.deb' git_1%3a2.43.0-1ubuntu7.3_amd64.deb 3679894 MD5Sum:0a\n\
                'http://archive.ubuntu.com/ubuntu/pool/main/g/git/git-man_all.deb' git-man_all.deb 1100106 SHA512:1b\n";
    assert_eq!(size_of(list), Some(4_780_000));
    assert_eq!(size_of("git is already the newest version\n"), None);
    assert_eq!(login_code("! First copy your one-time code: 7A3F-09BC"), Some("7A3F-09BC"));
    assert_eq!(login_code("\u{1b}[0;33m!\u{1b}[0m First copy your one-time code: WDJB-MJHT\n"), Some("WDJB-MJHT"));
    assert!(["one-time code", "https://github.com/login/device", "abcd-1234", "AB-CD"].iter().all(|l| login_code(l).is_none()));
}

/// Everything that a step back may not change: files, what is prepared, branches.
fn everything(f: &Folder, name: &str) -> String {
    let mut files: Vec<_> = fs::read_dir(f.0.join(name)).unwrap().flatten().filter(|e| e.path().is_file()).map(|e| (e.file_name(), fs::read(e.path()).unwrap())).collect();
    files.sort();
    let refs = f.git(name, &["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags", "refs/remotes"]);
    format!("{files:?}\n{refs}\n{}", f.git(name, &["status", "--porcelain=v2", "--branch"]))
}

fn forget_the_rest(f: &Folder, name: &str) {
    f.git(name, &["reflog", "expire", "--expire=now", "--all"]);
    f.git(name, &["gc", "-q", "--prune=now"]);
}

#[test]
fn a_commit_is_taken_back() {
    let f = Folder::new("undo-commit");
    let one = f.repository("one");
    assert_eq!(one.last_step().unwrap(), None);
    f.write("one/a.txt", "changed\n");
    f.write("one/ż.txt", "new\n");
    f.write("one/other.txt", "prepared by another program\n");
    f.git("one", &["add", "other.txt"]);
    let before = everything(&f, "one");
    let chosen: Vec<_> = status(&one).changes.into_iter().filter(|c| c.path != Path::new("other.txt")).collect();
    one.commit("Zażółć\n\nMore words", &chosen).unwrap();
    let step = one.last_step().unwrap().unwrap();
    assert_eq!((step.operation, step.reference.as_str(), one.way_back(&step).unwrap()), (Operation::Commit, "refs/heads/main", Way::Free));
    forget_the_rest(&f, "one");
    assert_eq!(one.undo(&step).unwrap().as_deref(), Some("Zażółć\n\nMore words"));
    assert_eq!(everything(&f, "one"), before);
    assert_eq!(one.last_step().unwrap(), None);
    // Only the last one, and only once
    assert!(one.undo(&step).is_err());

    // A hook that refuses leaves nothing behind
    f.program("one/.git/hooks/pre-commit", "exit 1");
    let Err(Problem::NotTrusted(hooks)) = one.commit("No", &chosen) else { panic!() };
    one.trust(&hooks).unwrap();
    assert!(one.commit("No", &chosen).is_err());
    assert_eq!((one.last_step().unwrap(), everything(&f, "one")), (None, before));
    fs::remove_file(f.0.join("one/.git/hooks/pre-commit")).unwrap();

    // Another program went on, so nothing is taken back
    one.commit("Again", &chosen).unwrap();
    f.git("one", &["commit", "-q", "--allow-empty", "-m", "By hand"]);
    let step = one.last_step().unwrap().unwrap();
    assert_eq!(one.way_back(&step).unwrap(), Way::Changed);
    let before = everything(&f, "one");
    assert!(one.undo(&step).is_err());
    assert_eq!(everything(&f, "one"), before);
    // The history of the user shows nothing of all this
    assert_eq!(commits(&one, "", false).len(), 3);
    assert!(!f.git("one", &["log", "--format=%an"]).contains("MarGib"));
}

#[test]
fn getting_from_a_server_is_taken_back() {
    let f = Folder::new("undo-pull");
    let one = f.repository("one");
    let cancel = Cancel::default();
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("server.git", &["symbolic-ref", "HEAD", "refs/heads/main"]);
    f.git("one", &["remote", "add", "origin", "../server.git"]);
    one.push(&cancel, &mut |_| ()).unwrap();
    f.git("", &["clone", "-q", "server.git", "two"]);
    f.author("two");
    let two = f.open("two");
    f.write("one/b.txt", "b\n");
    one.commit("More", &status(&one).changes).unwrap();
    let sent = one.last_step().unwrap().unwrap();
    assert_eq!(one.way_back(&sent).unwrap(), Way::Free);
    one.push(&cancel, &mut |_| ()).unwrap();
    assert_eq!(one.way_back(&sent).unwrap(), Way::Sent);
    assert!(one.undo(&sent).is_err());

    // Work that is not recorded yet stays
    f.write("two/a.txt", "not recorded\n");
    two.fetch(&cancel, &mut |_| ()).unwrap();
    let before = everything(&f, "two");
    two.pull(&cancel, &mut |_| ()).unwrap();
    let step = two.last_step().unwrap().unwrap();
    assert_eq!((step.operation, two.way_back(&step).unwrap()), (Operation::Pull, Way::Free));
    assert_eq!(two.undo(&step).unwrap(), None);
    assert_eq!(everything(&f, "two"), before);
    // With nothing new there is nothing to take back
    two.pull(&cancel, &mut |_| ()).unwrap();
    two.pull(&cancel, &mut |_| ()).unwrap();
    assert_eq!(two.steps().unwrap().len(), 1);
    // A file that would be lost: Git refuses and nothing changes
    f.write("two/b.txt", "worked on\n");
    let step = two.last_step().unwrap().unwrap();
    let before = everything(&f, "two");
    assert!(two.undo(&step).is_err());
    assert_eq!((everything(&f, "two"), two.last_step().unwrap()), (before, Some(step)));
    // Nothing of it goes to the server
    two.push(&cancel, &mut |_| ()).unwrap();
    assert!(!f.git("server.git", &["for-each-ref"]).contains("margib"));
}

#[test]
fn the_chain_stays_short() {
    let f = Folder::new("undo-chain");
    let one = f.repository("one");
    for n in 0..45 {
        f.write("one/a.txt", &format!("{n}\n"));
        one.commit(&format!("Change {n}"), &status(&one).changes).unwrap();
    }
    let steps = one.steps().unwrap();
    assert_eq!(steps.len(), 20);
    let kept: usize = f.git("one", &["rev-list", "--count", "--first-parent", "refs/margib/undo"]).parse().unwrap();
    assert!((20..=41).contains(&kept), "{kept}");
    forget_the_rest(&f, "one");
    for n in (25..45).rev() {
        let step = one.last_step().unwrap().unwrap();
        assert_eq!(one.undo(&step).unwrap(), Some(format!("Change {n}")));
    }
    assert_eq!(fs::read_to_string(f.0.join("one/a.txt")).unwrap(), "44\n");
    assert_eq!(commits(&one, "", false).len(), 26);
}

#[test]
fn a_broken_operation_is_taken_back() {
    let f = Folder::new("undo-broken");
    let one = f.repository("one");
    f.write("one/a.txt", "changed\n");
    let before = everything(&f, "one");
    one.commit("Broken off", &status(&one).changes).unwrap();
    // As if the program was killed before it wrote how the operation ended
    let words = f.git("one", &["log", "-1", "--format=%B", "refs/margib/undo"]);
    let after = f.git("one", &["rev-parse", "HEAD"]);
    let words = words.replace(&format!("\"after\":\"{after}\""), "\"none\":\"\"");
    assert!(!words.contains(&after));
    let parents = f.git("one", &["log", "-1", "--format=%P", "refs/margib/undo"]);
    let (earlier, state) = parents.split_once(' ').unwrap();
    let tree = f.git("one", &["rev-parse", "refs/margib/undo^{tree}"]);
    let entry = f.git("one", &["commit-tree", &tree, "-p", earlier, "-p", state, "-m", &words]);
    f.git("one", &["update-ref", "refs/margib/undo", &entry]);
    let (step, way) = one.last_way().unwrap().unwrap();
    assert_eq!((step.after.as_ref(), way), (None, Way::Broken));
    assert_eq!(one.undo(&step).unwrap().as_deref(), Some("Broken off"));
    assert_eq!((everything(&f, "one"), one.last_way().unwrap()), (before, None));
}

fn chosen(r: &Repository, name: &str, parts: &[usize]) -> Chosen {
    let change = status(r).changes.into_iter().find(|c| c.path == Path::new(name)).unwrap();
    let diff = r.diff(&change).unwrap();
    assert!(parts.iter().all(|p| *p < diff.parts(&change)), "{name}: {}", diff.parts(&change));
    Chosen { change, diff, parts: parts.to_vec() }
}

#[test]
fn parts_of_a_file_are_recorded() {
    let f = Folder::new("parts");
    let one = f.repository("one");
    // The same lines again and again, so a part could land at a wrong place
    let text = |changed: &[usize], more: bool, end: &str| {
        let mut lines = Vec::new();
        for n in 0..90 {
            lines.push(if changed.contains(&(n / 30)) && n % 30 == 15 { format!("żółw {}", n / 30) } else { ["a", "b", "c", "d", "e"][n % 5].to_string() });
            if more && n == 5 {
                lines.extend(["new", "a", "b", "c", "d", "e"].map(String::from));
            }
        }
        lines.join(end)
    };
    for (end, last) in [("\n", "\n"), ("\r\n", "\r\n"), ("\n", "")] {
        f.write("one/ł ą.txt", &(text(&[], false, end) + last));
        f.write("one/b.txt", &(text(&[], false, end) + last));
        f.git("one", &["add", "-A"]);
        f.git("one", &["commit", "-q", "--allow-empty", "-m", "Before"]);
        // Two changes in the first part would be one, so the first change adds lines at line 5
        let after = text(&[1, 2], true, end) + last + "end";
        f.write("one/ł ą.txt", &after);
        f.write("one/b.txt", &(text(&[0, 2], false, end) + last));
        f.write("one/new.txt", "new\n");
        let list = status(&one).changes;
        let whole: Vec<_> = list.iter().filter(|c| c.path == Path::new("new.txt")).cloned().collect();
        let before = everything(&f, "one");
        let Chosen { change, diff: shown, .. } = chosen(&one, "ł ą.txt", &[]);
        assert_eq!(shown.parts(&change), 4);
        for parts in [vec![0], vec![1], vec![2], vec![3], vec![0, 2], vec![1, 3], vec![0, 1, 2, 3]] {
            one.commit_parts("Parts", &whole, &[chosen(&one, "ł ą.txt", &parts), chosen(&one, "b.txt", &[1])], false).unwrap();
            assert_eq!(fs::read_to_string(f.0.join("one/ł ą.txt")).unwrap(), after);
            // What is left is just the rest, at the same places
            let left = status(&one);
            assert!(left.changes.iter().all(|c| !c.is_partly_prepared && !c.is_untracked), "{left:?}");
            assert_eq!(left.changes.len(), if parts.len() == 4 { 1 } else { 2 });
            let recorded = f.git("one", &["show", "HEAD:ł ą.txt"]);
            let is_in = |n: usize, words: &str| assert_eq!(recorded.contains(words), parts.contains(&n), "{parts:?} {words}");
            is_in(0, "new");
            is_in(1, "żółw 1");
            is_in(2, "żółw 2");
            is_in(3, "end");
            // The same put together by hand from what is shown, line by line
            let (old, mut at, mut part, mut made) = (f.git("one", &["show", "HEAD^:ł ą.txt"]), 1, 0, Vec::new());
            let old: Vec<&str> = old.split('\n').collect();
            for line in &shown.lines {
                part += usize::from(line.kind == Kind::Gap);
                if let Some(n) = line.old {
                    made.extend(old[at - 1..n - 1].iter().map(|l| l.to_string()));
                    at = n + 1;
                }
                let is_chosen = parts.contains(&part);
                if line.kind == Kind::Same || line.kind == Kind::Added && is_chosen || line.kind == Kind::Removed && !is_chosen {
                    made.push(line.text.clone());
                }
            }
            made.extend(old[at - 1..].iter().map(|l| l.to_string()));
            assert_eq!(
                recorded.trim_end().split('\n').map(str::trim_end).collect::<Vec<_>>(),
                made.join("\n").trim_end().split('\n').map(str::trim_end).collect::<Vec<_>>(),
                "{parts:?}"
            );
            assert!(!f.0.join("one/.git/margib-index").exists());
            one.undo(&one.last_step().unwrap().unwrap()).unwrap();
            assert_eq!(everything(&f, "one"), before);
        }
        f.git("one", &["add", "-A"]);
        f.git("one", &["commit", "-q", "-m", "All"]);
        fs::remove_file(f.0.join("one/new.txt")).unwrap();
    }

    // Changed after it was shown
    f.write("one/a.txt", "first\n");
    let old = chosen(&one, "a.txt", &[0]);
    f.write("one/a.txt", "second\n");
    let before = everything(&f, "one");
    assert!(matches!(one.commit_parts("No", &[], &[old], false), Err(Problem::ChangedMeanwhile(_))));
    // A hook that refuses
    f.program("one/.git/hooks/pre-commit", "exit 1");
    let Err(Problem::NotTrusted(hooks)) = one.commit_parts("No", &[], &[chosen(&one, "a.txt", &[0])], false) else { panic!() };
    one.trust(&hooks).unwrap();
    assert!(one.commit_parts("No", &[], &[chosen(&one, "a.txt", &[0])], false).is_err());
    assert_eq!(everything(&f, "one"), before);
    assert!(!f.0.join("one/.git/margib-index").exists());
}

#[test]
fn the_last_commit_is_corrected() {
    let f = Folder::new("amend");
    let one = f.empty("none");
    assert_eq!(one.last_commit().unwrap(), Last::None);
    let one = f.repository("one");
    f.write("one/a.txt", "one\n");
    one.commit("Frist words", &status(&one).changes).unwrap();
    assert_eq!(one.last_commit().unwrap(), Last::Free("Frist words".into()));
    f.write("one/a.txt", "two\n");
    f.write("one/b.txt", "forgotten\n");
    let before = everything(&f, "one");
    let count = commits(&one, "", false).len();

    // Only the words
    one.commit_parts("First words", &[], &[], true).unwrap();
    assert_eq!((f.git("one", &["show", "HEAD:a.txt"]), one.last_commit().unwrap()), ("one".into(), Last::Free("First words".into())));
    assert_eq!(one.undo(&one.last_step().unwrap().unwrap()).unwrap().as_deref(), Some("First words"));
    assert_eq!(everything(&f, "one"), before);
    // With a file, and with a part of another one
    let new: Vec<_> = status(&one).changes.into_iter().filter(|c| c.is_untracked).collect();
    one.commit_parts("First words", &new, &[chosen(&one, "a.txt", &[0])], true).unwrap();
    assert_eq!((status(&one).changes.len(), commits(&one, "", false).len()), (0, count));
    one.undo(&one.last_step().unwrap().unwrap()).unwrap();
    assert_eq!(everything(&f, "one"), before);

    // What a server has stays as it is
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("one", &["remote", "add", "origin", "../server.git"]);
    one.push(&Cancel::default(), &mut |_| ()).unwrap();
    assert_eq!(one.last_commit().unwrap(), Last::Sent);
    assert!(one.commit_parts("No", &new, &[], true).is_err());
}

#[test]
fn files_with_keys_and_ignored_ones() {
    let f = Folder::new("guard");
    let one = f.repository("one");
    let key = format!("ghp_{}", "x1".repeat(18));
    f.write("one/old key.txt", &format!("{key}\nrest\n"));
    f.write("one/ż.txt", "text\n");
    f.git("one", &["add", "-A"]);
    f.git("one", &["commit", "-qm", "More"]);
    // Removed is not added
    f.write("one/old key.txt", "rest\n");
    f.write("one/ż.txt", &format!("text\n{key}\n"));
    f.write("one/new.txt", "-----BEGIN RSA PRIVATE KEY-----\n");
    f.write("one/fine.txt", "password = 1\n");
    fs::write(f.0.join("one/binary"), [b"\0".as_slice(), key.as_bytes()].concat()).unwrap();
    f.write("one/large.txt", &format!("{}\n{key}\n", "x".repeat(5 << 20)));
    let mut found: Vec<_> = one.with_keys(&status(&one).changes).unwrap().into_iter().collect();
    found.sort();
    assert_eq!(found, [PathBuf::from("new.txt"), PathBuf::from("ż.txt")]);

    // Names that mean something else in the list of ignored files
    f.write("one/.gitignore", "first");
    for name in ["#a", "!b", "c*?.txt", "d[1].txt", "e\\f", "g ", "sub/h.txt", "ż ó.txt"] {
        fs::create_dir_all(f.0.join("one/sub")).unwrap();
        f.write(&format!("one/{name}"), "x");
        one.ignore(&pattern(Path::new(name))).unwrap();
        one.ignore(&pattern(Path::new(name))).unwrap();
        assert!(!status(&one).changes.iter().any(|c| c.path == Path::new(name)), "{name}");
    }
    f.write("one/c12.txt", "not this one");
    assert!(status(&one).changes.iter().any(|c| c.path == Path::new("c12.txt")));
    let list = fs::read_to_string(f.0.join("one/.gitignore")).unwrap();
    assert!(list.starts_with("first\n/#a\n") && list.lines().count() == 9, "{list}");
    f.write("one/x.log", "");
    one.ignore(&ending(Path::new("x.log")).unwrap()).unwrap();
    assert!(!status(&one).changes.iter().any(|c| c.path == Path::new("x.log")));

    // One that Git keeps already: it stays on the disk and leaves the repository
    one.ignore(&pattern(Path::new("a.txt"))).unwrap();
    one.stop_keeping(Path::new("a.txt")).unwrap();
    let gone: Vec<_> = status(&one).changes.into_iter().filter(|c| c.path == Path::new("a.txt")).collect();
    assert_eq!((gone.len(), gone[0].sign), (1, Sign::Deleted));
    one.commit_parts("Not kept any more", &gone, &[], false).unwrap();
    assert!(f.0.join("one/a.txt").exists() && !f.git("one", &["ls-tree", "--name-only", "HEAD"]).contains("a.txt"));
    assert!(!status(&one).changes.iter().any(|c| c.path == Path::new("a.txt")));
    one.undo(&one.last_step().unwrap().unwrap()).unwrap();
    assert!(f.0.join("one/a.txt").exists() && f.git("one", &["ls-tree", "--name-only", "HEAD"]).contains("a.txt"));

    assert_eq!(one.descriptions().unwrap(), ["More", "First"]);
    assert_eq!(one.template().unwrap(), None);
    f.write("one/template", "What:\n# explains\n");
    f.git("one", &["config", "commit.template", "template"]);
    let Err(Problem::NotTrusted(found)) = one.template() else { panic!() };
    one.trust(&found).unwrap();
    assert_eq!(without_comments(&one.template().unwrap().unwrap()), "What:");
}

#[test]
fn changes_are_put_aside_and_come_back() {
    let f = Folder::new("shelf");
    let r = f.repository("r");
    f.write("r/gone", "x\n");
    f.write("r/old name", &"same\n".repeat(20));
    r.commit("Second", &status(&r).changes).unwrap();
    assert!(r.shelved().unwrap().is_empty());
    assert!(!r.shelve("nothing", None).unwrap());

    // Changed, deleted, renamed and new ones, of which one stays
    f.write("r/a.txt", "one\nTWO\nthree\n");
    f.git("r", &["rm", "-q", "gone"]);
    f.git("r", &["mv", "old name", "new name"]);
    f.write("r/ż new/b.txt", "b\n");
    f.write("r/stays", "s\n");
    let state = r.with_new_files(status(&r)).unwrap();
    let chosen: Vec<_> = state.changes.iter().filter(|c| c.path != Path::new("stays")).cloned().collect();
    assert_eq!(chosen.len(), 4);
    assert!(!r.is_more_prepared(&chosen).unwrap());
    f.git("r", &["add", "stays"]);
    assert!(r.is_more_prepared(&chosen).unwrap());
    f.git("r", &["reset", "-q", "stays"]);
    assert!(r.shelve("Half: of it", Some(&chosen)).unwrap());
    assert_eq!(listed(&status(&r)), "N stays");
    let entry = r.shelved().unwrap().remove(0);
    assert_eq!((entry.commit.subject.as_str(), entry.branch.as_str()), ("Half: of it", "main"));
    let files = r.files_of_shelved(&entry).unwrap();
    let names: Vec<_> = files.iter().map(|(c, _)| format!("{} {}", c.sign.letter(), c.path.display())).collect();
    assert_eq!(names, ["M a.txt", "D gone", "N new name", "D old name", "N ż new/b.txt"]);
    let diff = r.diff_of_shelved(&entry, &files[4].0).unwrap();
    assert_eq!(diff.lines.iter().map(|l| (l.kind, l.text.as_str())).collect::<Vec<_>>(), [(Kind::Added, "b")]);
    assert!(r.diff_of_shelved(&entry, &files[0].0).unwrap().lines.iter().any(|l| l.kind == Kind::Added && l.text == "TWO"));

    // A new file in the way: nothing is touched
    f.write("r/ż new/b.txt", "other\n");
    let Err(Problem::WouldOverwrite(there)) = r.unshelve(&entry, false) else { panic!() };
    assert_eq!(there, [PathBuf::from("ż new/b.txt")]);
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\ntwo\nthree\n");
    fs::remove_dir_all(f.0.join("r/ż new")).unwrap();

    // Another program adds one in between, and the right one goes away
    f.write("r/a.txt", "one\ntwo\nthree\nfour\n");
    f.git("r", &["stash", "push", "-q", "--", "a.txt"]);
    assert_eq!(r.unshelve(&entry, false).unwrap(), Unshelved::Whole);
    assert_eq!(listed(&r.with_new_files(status(&r)).unwrap()).matches(", ").count(), 5);
    assert_eq!(fs::read_to_string(f.0.join("r/ż new/b.txt")).unwrap(), "b\n");
    let left = r.shelved().unwrap();
    assert_eq!((left.len(), left[0].commit.subject.as_str(), left[0].branch.as_str()), (1, "", "main"));

    // The entry itself can be had back
    let (step, way) = r.last_way().unwrap().unwrap();
    assert_eq!((step.operation, way), (Operation::DropStash, Way::Free));
    r.undo(&step).unwrap();
    let back = r.shelved().unwrap();
    assert_eq!((back.len(), &back[0].commit.id, back[0].commit.subject.as_str()), (2, &entry.commit.id, "Half: of it"));

    // Changes that do not fit together
    r.commit("Third", &r.with_new_files(status(&r)).unwrap().changes).unwrap();
    f.write("r/a.txt", "one\nother\nthree\nfive\n");
    r.commit("Fourth", &status(&r).changes).unwrap();
    assert_eq!(r.unshelve(&left[0], false).unwrap(), Unshelved::Conflict(vec!["a.txt".into()]));
    assert_eq!(r.shelved().unwrap().len(), 2);
    assert!(r.unshelve(&left[0], false).is_err());
    f.git("r", &["checkout", "-q", "HEAD", "--", "a.txt"]);

    // Everything, and the branch is clean; kept entries stay
    f.write("r/new", "n");
    assert!(r.shelve("", None).unwrap());
    assert_eq!(listed(&status(&r)), "");
    let entry = r.shelved().unwrap().remove(0);
    assert_eq!(r.unshelve(&entry, true).unwrap(), Unshelved::Whole);
    assert_eq!((listed(&status(&r)).as_str(), r.shelved().unwrap().len()), ("N new", 3));
}

#[test]
fn a_branch_is_changed_with_changes_put_aside() {
    let f = Folder::new("aside");
    let r = f.repository("r");
    f.git("r", &["switch", "-qc", "other"]);
    f.write("r/a.txt", "of the other\n");
    r.commit("Other", &status(&r).changes).unwrap();
    f.git("r", &["switch", "-q", "main"]);
    f.write("r/a.txt", "mine\n");
    let other = r.refs().unwrap().here.into_iter().find(|b| b.name == "other").unwrap();
    assert!(matches!(r.switch(&other), Err(Problem::WouldOverwrite(_))));
    r.shelve_and_switch(&other).unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "of the other\n");
    assert_eq!(r.shelved().unwrap()[0].branch, "main");
    // When the branch cannot be had after all, nothing waits aside
    f.git("r", &["switch", "-q", "main"]);
    f.write("r/a.txt", "again\n");
    let gone = margib_core::git::branches::Branch { name: "gone".into(), ..other };
    assert!(r.shelve_and_switch(&gone).is_err());
    assert_eq!((fs::read_to_string(f.0.join("r/a.txt")).unwrap().as_str(), r.shelved().unwrap().len()), ("again\n", 1));
}

/// A tree with entries that no `git add` would make: mode, object and name of each.
fn tree(f: &Folder, name: &str, entries: &[(&str, &str, &str)]) -> String {
    let lines: String = entries.iter().map(|(mode, id, name)| format!("{mode} {} {id}\t{name}\0", if *mode == "040000" { "tree" } else { "blob" })).collect();
    let mut git = Command::new(GIT).args(["mktree", "-z"]).current_dir(f.0.join(name)).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    git.stdin.take().unwrap().write_all(lines.as_bytes()).unwrap();
    String::from_utf8(git.wait_with_output().unwrap().stdout).unwrap().trim().into()
}

fn blob(f: &Folder, name: &str, content: &str) -> String {
    let file = f.write("content", content);
    f.git(name, &["hash-object", "-w", "--no-filters", &file.to_string_lossy()])
}

fn names(folder: &margib_core::folder::Folder) -> Vec<String> {
    let mut names: Vec<String> = folder.items.iter().filter(|i| !i.is_parent).map(|i| folder.name(i).into_owned()).collect();
    names.sort();
    names
}

/// Brings files of a version to a folder, and gives back what could not be brought.
fn bring(from: &[&Path], to: &Path, choice: Choice) -> Vec<String> {
    let sources = from.iter().map(|p| Source { from: p.to_path_buf(), to: to.join(p.file_name().unwrap()) }).collect();
    Job::from_place(place::of(from[0]).unwrap(), sources, to, Some(Box::new(move |_| choice.into()))).run()
}

#[test]
fn a_folder_from_the_past() {
    let f = Folder::new("past");
    let r = f.repository("one");
    f.write("one/posts/ż ó.md", "old\n");
    f.write("one/posts/deep/x.txt", "x");
    f.write("one/run.sh", "#!/bin/sh\n");
    Command::new("chmod").arg("+x").arg(f.0.join("one/run.sh")).status().unwrap();
    symlink("posts/ż ó.md", f.0.join("one/link")).unwrap();
    f.write("one/lfs.bin", "version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 5\n");
    f.git("one", &["add", "."]);
    f.git("one", &["commit", "-qm", "Second"]);
    let id = r.present().unwrap().unwrap();
    let time = commits(&r, "", false)[0].time;
    fs::remove_dir_all(f.0.join("one/posts")).unwrap();
    f.write("one/a.txt", "one\r\ntwo\r\nthree\r\n");
    let top = past::path(&r.place.root, &id, "v 1/x", Path::new(""));
    let cancel = Cancel::default();
    let version = place::of(&top).unwrap();
    let list = version.read(&top, true, &cancel, &|_| {});
    assert_eq!((names(&list), &list.error), (["a.txt", "lfs.bin", "link", "posts", "run.sh"].map(String::from).to_vec(), &None));
    assert!(list.items.iter().filter(|i| !i.is_folder && !i.is_parent).all(|i| i.modified == time));
    assert_eq!(version.name(), "one @ v 1/x");
    let posts = version.read(&top.join("posts"), true, &cancel, &|_| {});
    assert_eq!(names(&posts), ["deep", "ż ó.md"]);
    assert_eq!(names(&version.read(&top, false, &cancel, &|_| {})).len(), 5);
    assert_eq!(version.size(&top.join("posts"), &cancel).unwrap(), 5);
    assert_eq!(past::seen(&top.join("posts")).unwrap().inside, Path::new("posts"));
    assert_eq!((version.above(&top), version.above(&top.join("posts"))), (Some(r.place.root.clone()), Some(top.clone())));
    // What is not there is said, and stays an error of this folder only
    assert!(version.read(&top.join("none"), true, &cancel, &|_| {}).error.is_some() && version.instead(&top.join("posts")).is_none());

    let to = f.0.join("to");
    fs::create_dir(&to).unwrap();
    let items: Vec<PathBuf> = ["posts", "run.sh", "link", "lfs.bin"].iter().map(|n| top.join(n)).collect();
    let errors = bring(&items.iter().map(PathBuf::as_path).collect::<Vec<_>>(), &to, Choice::Cancel);
    assert!(errors.len() == 1 && errors[0].contains("LFS"), "{errors:?}");
    assert_eq!((fs::read_to_string(to.join("posts/ż ó.md")).unwrap(), fs::read_to_string(to.join("posts/deep/x.txt")).unwrap()), ("old\n".into(), "x".into()));
    assert_eq!(fs::read_link(to.join("link")).unwrap(), Path::new("posts/ż ó.md"));
    let run = fs::metadata(to.join("run.sh")).unwrap();
    assert!(run.permissions().mode() & 0o111 != 0 && run.mtime() == time);
    // What is there is asked about, and nothing is lost
    f.write("to/run.sh", "mine");
    assert_eq!(bring(&[&top.join("run.sh")], &to, Choice::KeepBoth), Vec::<String>::new());
    assert_eq!(fs::read_to_string(to.join("run.sh")).unwrap(), "mine");
    assert_eq!(names(&margib_core::folder::Folder::read(&to, true, &cancel)), ["link", "posts", "run (1).sh", "run.sh"]);

    // Files are the same by what is in them, whatever their dates
    let now = margib_core::folder::Folder::read(&f.0.join("one"), true, &cancel);
    let found = compare(&list, &now);
    assert_eq!((found.only_left, found.only_right, found.different, found.open.len()), (1, 1, 0, 4));
    let likeness = compare_contents(&list, &now, &found.open, &cancel);
    assert_eq!((likeness.iter().filter(|l| **l == Likeness::Same).count(), likeness.iter().filter(|l| **l == Likeness::LineEnds).count()), (3, 1));

    // The branch goes on, and the version stays; when it is gone, the folder of today is offered
    let gone = past::path(&r.place.root, &"0".repeat(40), "x", Path::new("posts"));
    let version = place::of(&gone).unwrap();
    assert!(version.read(&gone, true, &cancel, &|_| {}).error.is_some());
    assert_eq!(version.instead(&gone), Some(r.place.root.join("posts")));
}

#[test]
fn nothing_leaves_the_folder() {
    let f = Folder::new("traps");
    let r = f.repository("one");
    let (bad, good, away) = (blob(&f, "one", "bad"), blob(&f, "one", "good"), blob(&f, "one", "../../outside"));
    let inner = tree(&f, "one", &[("100644", &bad, "caught.txt")]);
    let hooks = tree(&f, "one", &[("100755", &bad, "config")]);
    let below = tree(&f, "one", &[("040000", &inner, "..")]);
    let whole = tree(&f, "one", &[("040000", &hooks, ".git"), ("040000", &inner, ".."), ("120000", &away, "away"), ("100644", &good, "good.txt"), ("040000", &below, "sub")]);
    let id = f.git("one", &["commit-tree", &whole, "-m", "Trap"]);
    let top = past::path(&r.place.root, &id, "trap", Path::new(""));
    let cancel = Cancel::default();
    let version = place::of(&top).unwrap();
    assert_eq!(names(&version.read(&top, true, &cancel, &|_| {})), ["away", "good.txt", "sub"]);
    fs::create_dir_all(f.0.join("deep/to")).unwrap();
    let errors = bring(&[&top.join("sub"), &top.join("away"), &top.join("good.txt"), &top.join(".git")], &f.0.join("deep/to"), Choice::Replace);
    assert_eq!(names(&margib_core::folder::Folder::read(&f.0.join("deep/to"), true, &cancel)), ["good.txt", "sub"], "{errors:?}");
    assert_eq!(fs::read_dir(f.0.join("deep")).unwrap().count(), 1);
    assert!(errors.len() == 3, "{errors:?}");
    // A link in the way of a folder is not followed
    fs::create_dir(f.0.join("outside")).unwrap();
    fs::remove_dir_all(f.0.join("deep/to/sub")).unwrap();
    symlink(f.0.join("outside"), f.0.join("deep/to/posts")).unwrap();
    f.write("one/posts/x.txt", "x");
    f.git("one", &["add", "."]);
    f.git("one", &["commit", "-qm", "Posts"]);
    let top = past::path(&r.place.root, &r.present().unwrap().unwrap(), "now", Path::new(""));
    assert!(!bring(&[&top.join("posts")], &f.0.join("deep/to"), Choice::Replace).is_empty());
    assert_eq!(fs::read_dir(f.0.join("outside")).unwrap().count(), 0);
}

#[test]
fn texts_in_files() {
    use std::sync::Mutex;
    let f = Folder::new("grep");
    let r = f.repository("r");
    f.write("r/docs/x:y.txt", "Żółw idzie\nnic\n  a żÓŁW stoi\n");
    f.write("r/.gitignore", "*.log\n");
    f.git("r", &["add", "."]);
    f.git("r", &["commit", "-qm", "Second"]);
    f.write("r/docs/new.txt", "żółw\n");
    f.write("r/passed.log", "żółw\n");
    f.write("r/docs/x:y.txt", "żółw\n");
    let id = f.git("r", &["rev-parse", "HEAD"]);
    let ask = |commit: Option<&str>, inside: &str, name: &str, text: &str| {
        let found = Mutex::default();
        r.search_files(commit, Path::new(inside), name, text, &Cancel::default(), &found).unwrap();
        let found = found.into_inner().unwrap();
        found.into_iter().map(|f| (f.path.to_string_lossy().into_owned(), f.hit.map(|h| (h.line, h.column, h.text)))).collect::<Vec<_>>()
    };
    let hit = |path: &str, line, column, text: &str| (path.to_string(), Some((line, column, text.to_string())));
    let name = |path: &str| (path.to_string(), None);
    assert_eq!(ask(None, "", "", "żółw"), [hit("docs/new.txt", 1, 0, "żółw"), hit("docs/x:y.txt", 1, 0, "żółw")]);
    assert_eq!(ask(Some(&id), "", "", "żółw"), [hit("docs/x:y.txt", 1, 0, "Żółw idzie"), hit("docs/x:y.txt", 3, 4, "a żÓŁW stoi")]);
    assert_eq!(ask(Some(&id), "docs", ">1KB", "żółw"), []);
    assert_eq!(ask(Some(&id), "docs", "<1KB", "nic"), [hit("x:y.txt", 2, 0, "nic")]);
    assert_eq!(ask(None, "docs", "new", "żółw"), [hit("new.txt", 1, 0, "żółw")]);
    assert_eq!(ask(None, "", "", "--not-there"), []);
    assert_eq!(ask(None, "docs", "*.txt", ""), [name("new.txt"), name("x:y.txt")]);
    assert_eq!(ask(None, "", "log", ""), []);
    assert_eq!(ask(Some(&id), "", "*.txt", ""), [name("a.txt"), name("docs/x:y.txt")]);
}

#[test]
fn people_of_lines() {
    let f = Folder::new("blame");
    let r = f.repository("r");
    f.write("r/a.txt", "one\n  two\nnew\n");
    f.git("r", &["commit", "-qam", "Żółw: second"]);
    f.write("r/a.txt", "one\n  two\nnew\nmore\n");
    let id = f.git("r", &["rev-parse", "HEAD"]);
    let blame = r.blame(None, Path::new("a.txt"), &Cancel::default()).unwrap();
    let subjects = |b: &margib_core::git::blame::Blame| (0..b.lines.len()).map(|n| b.commit(n).map(|c| c.subject.clone()).unwrap_or_default()).collect::<Vec<_>>();
    assert_eq!(subjects(&blame), ["First", "First", "Żółw: second", ""]);
    let last = blame.commit(2).unwrap();
    assert!(last.id == id && last.time > 0 && last.email.contains('@') && !last.email.contains('<') && !last.author.is_empty());
    assert_eq!(subjects(&r.blame(Some(&id), Path::new("a.txt"), &Cancel::default()).unwrap()), ["First", "First", "Żółw: second"]);
    assert!(r.blame(None, Path::new("none.txt"), &Cancel::default()).is_err());
}

#[test]
fn new_repositories() {
    use margib_core::git::clone::{clone, create};
    let f = Folder::new("clone");
    f.repository("source");
    let git = || Git::at(Path::new(GIT)).unwrap();
    // A folder of this computer is no server
    let bring = |address: &str, to: &str| clone(git(), address, &f.0.join(to), &Cancel::default(), &mut |_| {});
    assert!(bring(&f.0.join("source").to_string_lossy(), "copy").is_err());
    assert!(!f.0.join("copy").exists());
    let mark = f.0.join("was here");
    assert!(bring(&format!("ext::touch {}", mark.display()).replace("was here", "was%here"), "copy").is_err());
    assert!(!f.0.join("copy").exists() && fs::read_dir(&f.0).unwrap().count() == 1);
    // What is there stays
    f.write("taken/file", "mine");
    assert!(bring("https://127.0.0.1:1/x", "taken").is_err());
    assert!(f.0.join("taken/file").exists());
    let stopped = Cancel::default();
    stopped.cancel();
    assert!(matches!(clone(git(), "https://127.0.0.1:1/x", &f.0.join("copy"), &stopped, &mut |_| {}), Err(Problem::Cancelled)));
    assert!(!f.0.join("copy").exists());

    f.write("new: ż/file", "mine");
    let folder = f.0.join("new: ż");
    create(git(), &folder).unwrap();
    assert_eq!(find(&folder).unwrap().glance().head, Head::Branch("main".into()));
    assert!(create(git(), &folder).is_err() && fs::read_to_string(folder.join("file")).unwrap() == "mine");
    fs::create_dir(folder.join("inside")).unwrap();
    assert!(create(git(), &folder.join("inside")).is_err());
}

/// Two branches that have changed the same lines of "a.txt". The present one is "main".
fn two_branches(f: &Folder, name: &str) -> Repository {
    let r = f.repository(name);
    f.write(&format!("{name}/both.txt"), "1\n");
    f.write(&format!("{name}/gone.txt"), "text\nto\nstay\n");
    f.write(&format!("{name}/ż ó.bin"), "\0 first");
    f.git(name, &["add", "-A"]);
    f.git(name, &["commit", "-qm", "Second"]);
    f.git(name, &["switch", "-qc", "zdjęcia"]);
    f.write(&format!("{name}/a.txt"), "one\nTHEIRS\nthree\n");
    f.write(&format!("{name}/gone.txt"), "text\nto\nchange\n");
    f.write(&format!("{name}/ż ó.bin"), "\0 theirs");
    f.write(&format!("{name}/new.txt"), "same\ntheirs\n");
    f.write(&format!("{name}/fits.txt"), "fits\n");
    f.git(name, &["add", "-A"]);
    f.git(name, &["commit", "-qm", "On the other branch"]);
    f.git(name, &["switch", "-q", "main"]);
    f.write(&format!("{name}/a.txt"), "one\nMINE\nthree\n");
    f.git(name, &["rm", "-q", "gone.txt"]);
    f.write(&format!("{name}/ż ó.bin"), "\0 mine");
    f.write(&format!("{name}/new.txt"), "same\nmine\n");
    f.git(name, &["add", "-A"]);
    f.git(name, &["commit", "-qm", "On main"]);
    r
}

fn text_of(r: &Repository, name: &str) -> Merged {
    let file = r.conflicted().unwrap().into_iter().find(|c| c.path == Path::new(name)).unwrap();
    r.merged(&file).unwrap().unwrap()
}

/// Solves everything with the side of the user.
fn solve_all(r: &Repository) {
    for file in r.conflicted().unwrap() {
        r.take(&file, Side::Mine).unwrap();
    }
}

#[test]
fn sides_are_the_ones_of_the_user() {
    let f = Folder::new("sides");
    let mine_and_other = |r: &Repository| {
        let merged = text_of(r, "a.txt");
        let Some(Piece::Conflict { mine, base, other }) = merged.pieces.get(1).cloned() else { panic!("{merged:?}") };
        assert_eq!((merged.pieces.len(), base.as_str()), (3, "two\n"));
        (mine, other)
    };
    let theirs = ("MINE\n".to_string(), "THEIRS\n".to_string());
    for (n, aside) in [false, true].into_iter().enumerate() {
        for what in ["merge", "rebase", "pick"] {
            let name = format!("{what}{n}");
            let r = two_branches(&f, &name);
            if aside {
                f.write(&format!("{name}/both.txt"), "not recorded\n");
                f.write(&format!("{name}/unknown.txt"), "new\n");
            }
            let before = everything(&f, &name);
            let their = r.refs().unwrap().here.into_iter().find(|b| b.name == "zdjęcia").unwrap();
            let commit = commits(&r, "", false).into_iter().find(|c| c.subject == "On the other branch").unwrap();
            assert_eq!(r.preview("refs/heads/zdjęcia").unwrap().map(|p| p.len()), Some(4), "{name}");
            let run = || match what {
                "merge" => r.merge("zdjęcia", aside),
                "rebase" => r.rebase("zdjęcia", &their.whole_name(), aside),
                _ => r.pick(&[&commit], aside),
            };
            assert!(matches!(run(), Err(Problem::Conflict)), "{name}");
            let standing = r.standing().unwrap().unwrap();
            assert_eq!((standing.mine.as_str(), standing.is_own), ("main", true));
            assert_eq!(standing.other, if what == "pick" { "On the other branch" } else { "zdjęcia" });
            assert_eq!(standing.turn, (what == "rebase").then_some((1, 1)));
            assert_eq!(mine_and_other(&r), theirs, "{name}");
            let new = text_of(&r, "new.txt");
            assert_eq!(new.pieces, [Piece::Same("same\n".into()), Piece::Conflict { mine: "mine\n".into(), base: String::new(), other: "theirs\n".into() }]);
            let files = r.conflicted().unwrap();
            let gone = files.iter().find(|c| c.path == Path::new("gone.txt")).unwrap();
            assert!(gone.mine.is_none() && gone.other.is_some() && r.merged(gone).unwrap().is_none());
            let binary = files.iter().find(|c| c.path == Path::new("ż ó.bin")).unwrap();
            assert!(r.merged(binary).unwrap().is_none());
            assert_eq!(r.contents(binary.mine.as_ref().unwrap()).unwrap(), b"\0 mine");

            // All the way back
            assert_eq!(r.abort().unwrap(), Unshelved::Whole);
            assert_eq!(everything(&f, &name), before, "{name}");
            assert_eq!((r.last_step().unwrap(), r.standing().unwrap()), (None, None));

            // And to the end
            assert!(run().is_err() && matches!(r.finish(), Err(Problem::Conflict)));
            solve_all(&r);
            assert!(!f.0.join(&name).join("gone.txt").exists());
            assert_eq!(r.finish().unwrap(), Unshelved::Whole, "{name}");
            assert_eq!(fs::read_to_string(f.0.join(&name).join("a.txt")).unwrap(), "one\nMINE\nthree\n");
            assert_eq!(fs::read(f.0.join(&name).join("ż ó.bin")).unwrap(), b"\0 mine");
            assert_eq!(fs::read_to_string(f.0.join(&name).join("fits.txt")).unwrap(), "fits\n");
            assert_eq!(f.0.join(&name).join("unknown.txt").exists(), aside);
            assert_eq!(listed(&status(&r)), if aside { "M both.txt, N unknown.txt" } else { "" });
            assert!(r.shelved().unwrap().is_empty());
            if what == "merge" {
                assert_eq!(f.git(&name, &["log", "-1", "--format=%s"]), "Merge branch 'zdjęcia'");
            }
            let (step, way) = r.last_way().unwrap().unwrap();
            assert_eq!(way, Way::Free);
            r.undo(&step).unwrap();
            assert_eq!(f.git(&name, &["log", "-1", "--format=%s"]), "On main");
        }
    }
}

#[test]
fn conflicts_are_solved_by_choice() {
    let f = Folder::new("solve");
    let r = two_branches(&f, "r");
    assert!(r.merge("zdjęcia", false).is_err());
    let file = r.conflicted().unwrap().into_iter().find(|c| c.path == Path::new("a.txt")).unwrap();
    let merged = r.merged(&file).unwrap().unwrap();
    // Somebody has saved it in the meantime, and has solved it there
    std::thread::sleep(Duration::from_millis(20));
    f.write("r/a.txt", "by hand\n");
    assert!(matches!(r.solve(&file, &merged, "x\n"), Err(Problem::ChangedMeanwhile(_))));
    let merged = r.merged(&file).unwrap().unwrap();
    assert_eq!(merged.pieces, [Piece::Same("by hand\n".into())]);
    r.solve(&file, &merged, "one\nBOTH ż\n").unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\nBOTH ż\n");
    assert_eq!(r.conflicted().unwrap().len(), 3);
    // The other side of the two that can only be taken whole
    for file in r.conflicted().unwrap() {
        r.take(&file, Side::Other).unwrap();
    }
    assert_eq!(fs::read(f.0.join("r/ż ó.bin")).unwrap(), b"\0 theirs");
    assert!(f.0.join("r/gone.txt").exists());
    r.finish().unwrap();
    assert_eq!(listed(&status(&r)), "");
}

#[test]
fn ends_of_lines_and_own_marks_stay() {
    let f = Folder::new("ends");
    let r = f.repository("r");
    let write = |middle: &str| f.write("r/a.txt", &format!("<<<<<<< not a mark\r\n{}\r\n{middle}\r\nend", "=".repeat(40)));
    write("first");
    f.git("r", &["commit", "-qam", "Text"]);
    f.git("r", &["switch", "-qc", "other"]);
    write("other");
    f.git("r", &["commit", "-qam", "Other"]);
    f.git("r", &["switch", "-q", "main"]);
    write("mine");
    f.git("r", &["commit", "-qam", "Mine"]);
    assert!(matches!(r.merge("other", false), Err(Problem::Conflict)));
    let file = r.conflicted().unwrap().remove(0);
    let merged = r.merged(&file).unwrap().unwrap();
    let start = format!("<<<<<<< not a mark\n{}\n", "=".repeat(40));
    assert_eq!(merged.pieces, [Piece::Same(start.clone()), Piece::Conflict { mine: "mine\n".into(), base: "first\n".into(), other: "other\n".into() }, Piece::Same("end".into())]);
    r.solve(&file, &merged, &(start + "mine\nother\nend")).unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), format!("<<<<<<< not a mark\r\n{}\r\nmine\r\nother\r\nend", "=".repeat(40)));
    r.finish().unwrap();
}

#[test]
fn a_commit_is_reverted() {
    let f = Folder::new("revert");
    let r = f.repository("r");
    f.write("r/a.txt", "one\nTWO\nthree\n");
    r.commit("Changed", &status(&r).changes).unwrap();
    let changed = commits(&r, "", false).remove(0);
    f.write("r/b.txt", "b\n");
    r.commit("Later", &status(&r).changes).unwrap();
    r.revert(&changed, false).unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\ntwo\nthree\n");
    assert_eq!(f.git("r", &["log", "-1", "--format=%s"]), "Revert \"Changed\"");
    // Nothing is left to revert, so nothing is recorded and nothing is open
    let count = commits(&r, "", false).len();
    r.revert(&changed, false).unwrap();
    assert_eq!((commits(&r, "", false).len(), r.standing().unwrap()), (count, None));
    // A conflict, and both ways out of it
    f.write("r/a.txt", "one\nother\nthree\n");
    r.commit("Other", &status(&r).changes).unwrap();
    let before = everything(&f, "r");
    assert!(matches!(r.revert(&changed, false), Err(Problem::Conflict)));
    let standing = r.standing().unwrap().unwrap();
    assert_eq!((standing.what, standing.other.as_str()), (Some(Unfinished::Revert), "Changed"));
    r.abort().unwrap();
    assert_eq!(everything(&f, "r"), before);

    // A joined branch as a whole
    let r = two_branches(&f, "m");
    assert!(r.merge("zdjęcia", false).is_err());
    solve_all(&r);
    r.finish().unwrap();
    let merge = commits(&r, "", false).into_iter().find(|c| c.parents.len() == 2).unwrap();
    assert!(f.0.join("m/fits.txt").exists());
    r.revert(&merge, false).unwrap();
    assert!(!f.0.join("m/fits.txt").exists() && r.standing().unwrap().is_none());
}

#[test]
fn what_was_put_aside_can_have_a_conflict() {
    let f = Folder::new("aside");
    let r = f.repository("r");
    f.write("r/fits.txt", "fits\n");
    f.git("r", &["add", "-A"]);
    f.git("r", &["commit", "-qm", "Second"]);
    f.write("r/a.txt", "one\nASIDE\nthree\n");
    f.write("r/fits.txt", "changed\n");
    f.write("r/new.txt", "new\n");
    r.shelve("mine", None).unwrap();
    f.write("r/a.txt", "one\nNOW\nthree\n");
    f.git("r", &["commit", "-qam", "Third"]);
    f.write("r/later.txt", "other work\n");
    let before = everything(&f, "r");
    let entry = r.shelved().unwrap().remove(0);
    assert!(matches!(r.unshelve(&entry, false).unwrap(), Unshelved::Conflict(files) if files == [Path::new("a.txt")]));
    let standing = r.standing().unwrap().unwrap();
    assert_eq!((standing.what, standing.mine.as_str(), standing.other.as_str()), (None, "", "main"));
    let Piece::Conflict { mine, other, .. } = text_of(&r, "a.txt").pieces.remove(1) else { panic!() };
    assert_eq!((mine.as_str(), other.as_str()), ("ASIDE\n", "NOW\n"));
    r.abort().unwrap();
    assert_eq!(everything(&f, "r"), before);
    assert_eq!((r.shelved().unwrap().len(), r.standing().unwrap()), (1, None));

    assert!(matches!(r.unshelve(&entry, false).unwrap(), Unshelved::Conflict(_)));
    solve_all(&r);
    r.finish().unwrap();
    assert_eq!(fs::read_to_string(f.0.join("r/a.txt")).unwrap(), "one\nASIDE\nthree\n");
    assert_eq!(listed(&status(&r)), "M a.txt, M fits.txt, N later.txt, N new.txt");
    assert_eq!(f.git("r", &["diff", "--cached", "--name-only"]), "");
}

#[test]
fn commits_are_put_in_order() {
    let f = Folder::new("tidy");
    let name = "it's a ż repo";
    let r = f.repository(name);
    let mut ids = Vec::new();
    for n in ["a", "b", "c", "d", "e"] {
        f.write(&format!("{name}/{n}.new"), n);
        r.commit(&format!("File {n}\n\nWords of {n}"), &status(&r).changes).unwrap();
        ids.push(f.git(name, &["rev-parse", "HEAD"]));
    }
    let first = r.unsent().unwrap().last().unwrap().id.clone();
    let entry = |id: &str, fate, words: Option<&str>| Entry { id: id.into(), fate, words: words.map(String::from) };
    let before = everything(&f, name);
    let words = "It's \"new\" & $HOME `x` żółć\n\n# not a comment";
    let list = [
        entry(&first, Fate::Keep, None),
        entry(&ids[2], Fate::Keep, Some(words)),
        entry(&ids[0], Fate::Join, None),
        entry(&ids[4], Fate::Join, None),
        entry(&ids[1], Fate::Keep, None),
        entry(&ids[3], Fate::Keep, Some("Last")),
    ];
    assert_eq!(r.tidy(&list, false).unwrap(), (Tidied::Same, Unshelved::Whole));
    let log = f.git(name, &["log", "--format=%B%x00"]);
    let log: Vec<_> = log.split('\0').map(str::trim).filter(|l| !l.is_empty()).collect();
    assert_eq!(log, ["Last", "File b\n\nWords of b", words, "First"]);
    let (step, way) = r.last_way().unwrap().unwrap();
    assert_eq!((step.operation, way), (Operation::Tidy, Way::Free));
    r.undo(&step).unwrap();
    assert_eq!(everything(&f, name), before);

    // One is left out, with changes that wait aside
    f.write(&format!("{name}/a.txt"), "not recorded\n");
    let list: Vec<_> = [&first, &ids[0], &ids[1], &ids[2], &ids[3], &ids[4]].into_iter().map(|id| entry(id, if *id == ids[1] { Fate::Leave } else { Fate::Keep }, None)).collect();
    r.tidy(&list, true).unwrap();
    assert!(!f.0.join(name).join("b.new").exists() && f.0.join(name).join("c.new").exists());
    assert_eq!(listed(&status(&r)), "M a.txt");
    // What is on a server cannot be changed
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git(name, &["remote", "add", "origin", "../server.git"]);
    r.push(&Cancel::default(), &mut |_| ()).unwrap();
    assert!(r.unsent().unwrap().is_empty() && r.tidy(&list, true).is_err());
    assert!(matches!(r.rebase("x", &ids[0], true), Err(Problem::Git(Reason::Sent | Reason::HasMerges, _))));
}

#[test]
fn branches_and_tags_are_removed() {
    let f = Folder::new("remove");
    let r = two_branches(&f, "r");
    let branch = |name: &str| r.refs().unwrap().here.into_iter().find(|b| b.name == name);
    f.git("r", &["branch", "done"]);
    let other = branch("zdjęcia").unwrap();
    assert_eq!(r.only_in(&other).unwrap().iter().map(|c| c.subject.as_str()).collect::<Vec<_>>(), ["On the other branch"]);
    assert!(r.only_in(&branch("done").unwrap()).unwrap().is_empty());
    assert_eq!(r.old_branches().unwrap().into_iter().map(|(b, merged)| (b.name, merged)).collect::<Vec<_>>(), [("done".to_string(), true)]);
    assert!(r.delete_branch(&branch("main").unwrap()).is_err());
    r.delete_branch(&other).unwrap();
    assert!(branch("zdjęcia").is_none());
    forget_the_rest(&f, "r");
    let step = r.last_step().unwrap().unwrap();
    r.undo(&step).unwrap();
    assert_eq!(branch("zdjęcia").unwrap().last.id, other.last.id);

    r.create_tag("v1", "HEAD", "Words of the tag").unwrap();
    let before = f.git("r", &["cat-file", "-p", "v1"]);
    let tag = r.refs().unwrap().tags.remove(0);
    r.delete_tag(&tag).unwrap();
    assert!(r.refs().unwrap().tags.is_empty());
    forget_the_rest(&f, "r");
    r.undo(&r.last_step().unwrap().unwrap()).unwrap();
    assert_eq!(f.git("r", &["cat-file", "-p", "v1"]), before);
    assert_eq!(f.git("r", &["for-each-ref", "refs/margib/tags"]), "");

    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("r", &["remote", "add", "origin", "../server.git"]);
    let cancel = Cancel::default();
    assert_eq!(r.send_tag(&tag, &cancel, &mut |_| ()).unwrap(), Sent::Done);
    f.git("r", &["push", "-q", "origin", "zdjęcia"]);
    r.delete_on_server("origin", "zdjęcia", &cancel, &mut |_| ()).unwrap();
    assert_eq!(f.git("server.git", &["for-each-ref", "--format=%(refname)"]), "refs/tags/v1");
}

#[test]
fn both_sides_have_something_new() {
    let f = Folder::new("both");
    let one = f.repository("one");
    let cancel = Cancel::default();
    f.git("", &["init", "-q", "--bare", "server.git"]);
    f.git("server.git", &["symbolic-ref", "HEAD", "refs/heads/main"]);
    f.git("one", &["remote", "add", "origin", "../server.git"]);
    one.push(&cancel, &mut |_| ()).unwrap();
    f.git("", &["clone", "-q", "server.git", "two"]);
    f.author("two");
    let two = f.open("two");
    f.write("one/b.txt", "b\n");
    one.commit("One", &status(&one).changes).unwrap();
    one.push(&cancel, &mut |_| ()).unwrap();
    f.write("two/c.txt", "c\n");
    two.commit("Two", &status(&two).changes).unwrap();
    assert!(matches!(two.pull(&cancel, &mut |_| ()), Err(Problem::Git(Reason::BothSides, _))));
    assert!(!two.likes_rebase().unwrap());
    f.git("two", &["config", "pull.rebase", "merges"]);
    assert!(two.likes_rebase().unwrap());
    two.merge("origin/main", false).unwrap();
    assert_eq!(f.git("two", &["log", "-1", "--format=%s"]), "Merge remote-tracking branch 'origin/main'");
    two.undo(&two.last_step().unwrap().unwrap()).unwrap();
    two.rebase("origin/main", "refs/remotes/origin/main", false).unwrap();
    assert_eq!(f.git("two", &["log", "--format=%s"]), "Two\nOne\nFirst");
    // A hook that says no leaves everything as it was
    two.undo(&two.last_step().unwrap().unwrap()).unwrap();
    f.program("two/.git/hooks/pre-rebase", "exit 1");
    let before = everything(&f, "two");
    let Err(Problem::NotTrusted(hooks)) = two.rebase("origin/main", "refs/remotes/origin/main", false) else { panic!() };
    two.trust(&hooks).unwrap();
    assert!(two.rebase("origin/main", "refs/remotes/origin/main", false).is_err());
    assert_eq!((everything(&f, "two"), two.standing().unwrap()), (before, None));
}

#[test]
fn what_another_program_has_begun_is_known() {
    let f = Folder::new("foreign");
    let r = two_branches(&f, "r");
    let before = everything(&f, "r");
    let run = |arguments: &[&str]| Command::new(GIT).args(arguments).current_dir(f.0.join("r")).env("GIT_EDITOR", ":").output().unwrap().status.success();
    assert!(!run(&["merge", "zdjęcia"]));
    let standing = r.standing().unwrap().unwrap();
    assert_eq!((standing.is_own, standing.mine.as_str(), standing.other.as_str()), (false, "main", "zdjęcia"));
    r.abort().unwrap();
    assert!(!run(&["rebase", "zdjęcia"]));
    let standing = r.standing().unwrap().unwrap();
    assert_eq!((standing.is_own, standing.mine.as_str(), standing.other.as_str(), standing.turn), (false, "main", "zdjęcia", Some((1, 1))));
    r.abort().unwrap();
    assert_eq!(everything(&f, "r"), before);
}

/// What the program would ask about a line.
fn asked(of: &Repository, folder: &str, line: &str) -> Option<Losses> {
    let words = typed::words(line).unwrap();
    let Verdict::Run(order) = of.judge(&words, &of.names().unwrap()).unwrap() else { panic!("{line} does not run") };
    of.losses(&order, &of.place.root.join(folder)).unwrap()
}

/// Runs a line after a yes to every question.
fn typed_in(of: &Repository, folder: &str, line: &str) -> (i32, String) {
    let words = typed::words(line).unwrap();
    let Verdict::Run(order) = of.judge(&words, &of.names().unwrap()).unwrap() else { panic!("{line} does not run") };
    let folder = of.place.root.join(folder);
    let losses = of.losses(&order, &folder).unwrap();
    let mut out = Vec::new();
    let code = of.run_typed(&order, &folder, losses.as_ref(), &Cancel::default(), &mut |part| out.extend_from_slice(part)).unwrap();
    (code, String::from_utf8_lossy(&out).into_owned())
}

fn files_of(losses: &Option<Losses>) -> Vec<&str> {
    losses.iter().flat_map(|l| &l.files).filter_map(|f| f.to_str()).collect()
}

fn subjects(losses: &Option<Losses>) -> Vec<&str> {
    losses.iter().flat_map(|l| &l.commits).map(|c| c.subject.as_str()).collect()
}

/// The user knows the aliases.
fn agree(of: &Repository) {
    of.trust(&trust::look(&of.place)).unwrap();
}

fn undo_last(of: &Repository) {
    let (step, way) = of.last_way().unwrap().unwrap();
    assert_eq!(way, Way::Free, "{step:?}");
    of.undo(&step).unwrap();
}

#[test]
fn only_git_runs_from_the_line() {
    let folder = Folder::new("line-only-git");
    let one = folder.repository("one");
    let names = one.names().unwrap();
    let judge = |line: &str| one.judge(&typed::words(line).unwrap(), &names).unwrap();
    let ran = folder.program("evil.sh", "");
    folder.git("one", &["config", "alias.st", "status --short"]);
    folder.git("one", &["config", "alias.twice", "st -b"]);
    folder.git("one", &["config", "alias.evil", &format!("!{}", ran.display())]);
    folder.git("one", &["config", "alias.cc", "commit"]);
    folder.git("one", &["config", "alias.ring", "gnir"]);
    folder.git("one", &["config", "alias.gnir", "ring"]);
    assert!(matches!(one.judge(&["st".into()], &names), Err(Problem::NotTrusted(_))));
    agree(&one);
    let Verdict::Run(order) = judge("twice") else { panic!() };
    assert_eq!(order.words().collect::<Vec<_>>(), ["status", "--short", "-b"]);
    assert_eq!(judge("evil"), Verdict::Terminal(Why::Programs));
    assert_eq!(judge("cc"), Verdict::Terminal(Why::Editor));
    assert_eq!(judge("ring"), Verdict::Nothing);
    for line in ["-c core.pager=x log", "-C /tmp status", "--git-dir=/x status", "--work-tree /x status", "--exec-path=/x status"] {
        assert!(matches!(judge(line), Verdict::Refused(_)), "{line}");
    }
    assert_eq!(judge("comit -m x"), Verdict::NoSuch("comit".into(), Some("commit".into())));
    assert_eq!(judge(""), Verdict::Nothing);
    assert!(!folder.has_run());

    // Something that asks for an editor in spite of it all fails and does not wait
    let (code, out) = typed_in(&one, "", "status");
    assert!(code == 0 && out.contains("nothing to commit"), "{out}");
    folder.write("one/sub/b.txt", "x");
    let (_, out) = typed_in(&one, "sub", "status --short .");
    assert!(out.contains("./") && out.contains('\u{1b}'), "{out:?}");
    let long = one.options_of("diff", &names).unwrap();
    assert!(long.len() > 50 && long.iter().all(|o| o.starts_with("--")));
    assert!(one.options_of("evil", &names).unwrap().is_empty());
}

#[test]
fn lost_changes_are_named_and_come_back() {
    let folder = Folder::new("line-discard");
    let one = folder.repository("one");
    folder.write("one/sub/b.txt", "b\n");
    folder.git("one", &["add", "."]);
    folder.git("one", &["commit", "-qm", "Second"]);
    let root = one.place.root.clone();
    let read = |name: &str| fs::read_to_string(root.join(name)).unwrap_or_default();
    let change = || {
        folder.write("one/a.txt", "changed\n");
        folder.write("one/sub/b.txt", "prepared\n");
        folder.git("one", &["add", "sub/b.txt"]);
        folder.write("one/sub/b.txt", "prepared and changed\n");
    };
    change();
    folder.git("one", &["config", "alias.back", "reset --hard"]);
    agree(&one);
    for line in ["reset --hard", "reset --har", "back", "checkout -f", "switch -f main", "switch --discard-changes main", "checkout --force main"] {
        let losses = asked(&one, "", line);
        assert_eq!(files_of(&losses), ["a.txt", "sub/b.txt"], "{line}");
        assert!(losses.unwrap().can_undo);
        assert_eq!(typed_in(&one, "", line).0, 0, "{line}");
        assert_eq!((read("a.txt").as_str(), read("sub/b.txt").as_str()), ("one\ntwo\nthree\n", "b\n"), "{line}");
        undo_last(&one);
        assert_eq!((read("a.txt").as_str(), read("sub/b.txt").as_str()), ("changed\n", "prepared and changed\n"), "{line}");
        assert_eq!(folder.git("one", &["show", ":sub/b.txt"]), "prepared", "{line}");
    }
    for (within, line, files) in [
        ("", "checkout -- a.txt", &["a.txt"][..]),
        ("", "checkout a.txt", &["a.txt"]),
        ("", "checkout .", &["a.txt", "sub/b.txt"]),
        ("sub", "checkout .", &["sub/b.txt"]),
        ("sub", "restore b.txt", &["sub/b.txt"]),
        ("", "restore '*.txt'", &["a.txt", "sub/b.txt"]),
        ("", "restore --source HEAD~1 a.txt", &["a.txt"]),
        ("", "restore -SW .", &["a.txt", "sub/b.txt"]),
        ("", "checkout HEAD -- sub", &["sub/b.txt"]),
    ] {
        let losses = asked(&one, within, line);
        assert_eq!(files_of(&losses), files, "{line}");
        let old = (read("a.txt"), read("sub/b.txt"));
        assert_eq!(typed_in(&one, within, line).0, 0, "{line}");
        assert_ne!(old, (read("a.txt"), read("sub/b.txt")), "{line}");
        undo_last(&one);
        assert_eq!(old, (read("a.txt"), read("sub/b.txt")), "{line}");
        assert_eq!(folder.git("one", &["show", ":sub/b.txt"]), "prepared", "{line}");
    }
    for line in ["restore --staged a.txt", "status", "checkout main", "switch main", "reset", "reset -- a.txt", "checkout -b other", "diff", "stash list"] {
        assert_eq!(asked(&one, "", line), None, "{line}");
    }
    // Commits that leave the branch
    let losses = asked(&one, "", "reset --hard HEAD~1");
    assert_eq!((subjects(&losses), files_of(&losses)), (vec!["Second"], vec!["a.txt", "sub/b.txt"]));
    typed_in(&one, "", "reset --hard HEAD~1");
    assert!(!root.join("sub/b.txt").exists());
    undo_last(&one);
    assert_eq!((read("a.txt").as_str(), read("sub/b.txt").as_str()), ("changed\n", "prepared and changed\n"));
    // Something else was written there since then
    typed_in(&one, "", "reset --hard");
    folder.write("one/a.txt", "newer\n");
    assert_eq!(one.last_way().unwrap().unwrap().1, Way::Changed);

    // A yes is only good for what was shown
    let order = |line: &str| if let Verdict::Run(o) = one.judge(&typed::words(line).unwrap(), &one.names().unwrap()).unwrap() { o } else { panic!() };
    let (order, seen) = (order("reset --hard"), asked(&one, "", "reset --hard"));
    folder.write("one/sub/b.txt", "more\n");
    assert!(matches!(one.run_typed(&order, &root, seen.as_ref(), &Cancel::default(), &mut |_| {}), Err(Problem::ChangedMeanwhile(_))));
    assert_eq!(read("a.txt"), "newer\n");
}

#[test]
fn deleted_files_are_listed_before() {
    let folder = Folder::new("line-clean");
    let one = folder.repository("one");
    folder.write("one/.gitignore", "*.tmp\n");
    folder.git("one", &["add", "."]);
    folder.git("one", &["commit", "-qm", "Ignore"]);
    folder.write("one/sub/new file.txt", "x");
    folder.write("one/zażółć \"x\".txt", "x");
    folder.write("one/x.tmp", "x");
    folder.git("one", &["config", "alias.wipe", "clean -fd"]);
    agree(&one);
    for line in ["clean -fd", "clean -df", "clean --force -d", "clean --forc -d", "wipe"] {
        let losses = asked(&one, "", line);
        assert_eq!(files_of(&losses), ["sub", "zażółć \"x\".txt"], "{line}");
        assert!(!losses.unwrap().can_undo);
    }
    assert_eq!(files_of(&asked(&one, "", "clean -fdx")), ["sub", "x.tmp", "zażółć \"x\".txt"]);
    assert_eq!(files_of(&asked(&one, "sub", "clean -fd")), ["sub/new file.txt"]);
    assert_eq!(files_of(&asked(&one, "", "clean -f -e 'zaż*'")), Vec::<&str>::new());
    assert_eq!(asked(&one, "", "clean -nfd"), None);
    assert_eq!(asked(&one, "", "clean -d"), None);
    assert_eq!(typed_in(&one, "", "clean -fdq").0, 0);
    assert!(!one.place.root.join("sub").exists() && one.place.root.join("x.tmp").exists());

    let losses = asked(&one, "", "rm a.txt");
    assert_eq!((files_of(&losses), losses.as_ref().unwrap().danger), (vec!["a.txt"], Danger::Remove));
    assert_eq!(asked(&one, "", "rm --cached a.txt"), None);
    assert_eq!(asked(&one, "", "rm none.txt"), None);
    for (line, danger) in [
        ("reflog expire --expire=now --all", Danger::Rescue),
        ("gc --prune=now", Danger::Rescue),
        ("prune", Danger::Rescue),
        ("update-ref -d refs/heads/x", Danger::Rescue),
        ("reset --hard --pathspec-from-file=x", Danger::Discard),
    ] {
        assert!(asked(&one, "", line).is_none_or(|l| l.danger == danger), "{line}");
    }
    assert!(asked(&one, "", "prune").is_some() && asked(&one, "", "gc").is_none());
}

#[test]
fn lost_commits_are_named_and_come_back() {
    let folder = Folder::new("line-commits");
    folder.git(".", &["init", "-q", "--bare", "server.git"]);
    let one = folder.repository("one");
    folder.git("one", &["remote", "add", "origin", "../server.git"]);
    folder.git("one", &["push", "-qu", "origin", "main"]);
    let commit = |text: &str| {
        folder.write("one/a.txt", text);
        folder.git("one", &["commit", "-qam", text]);
    };
    folder.git("one", &["switch", "-qc", "side"]);
    commit("Only here");
    folder.git("one", &["tag", "-am", "Words", "v1"]);
    commit("Newest");
    folder.git("one", &["push", "-qu", "origin", "side"]);
    commit("Not sent");
    let side = folder.git("one", &["rev-parse", "side"]);
    folder.git("one", &["switch", "-q", "main"]);

    for line in ["branch -D side", "branch -d -f side", "branch --delete --force side", "branch -df side"] {
        let losses = asked(&one, "", line);
        assert_eq!((subjects(&losses), losses.as_ref().unwrap().danger), (vec!["Not sent"], Danger::Branch), "{line}");
        assert_eq!(typed_in(&one, "", line).0, 0);
        assert_eq!(one.place.config().upstream("side"), None);
        undo_last(&one);
        assert_eq!(folder.git("one", &["rev-parse", "side"]), side);
        assert_eq!(one.place.config().upstream("side"), Some(("origin", "side")));
    }
    for line in ["branch -f side main", "branch -M main side", "checkout -B side", "switch -C side"] {
        assert_eq!(subjects(&asked(&one, "", line)), ["Not sent"], "{line}");
        assert_eq!(typed_in(&one, "", line).0, 0, "{line}");
        undo_last(&one);
        assert_eq!(folder.git("one", &["rev-parse", "side"]), side, "{line}");
        assert_eq!(folder.git("one", &["branch", "--show-current"]), "main", "{line}");
    }
    let tag = folder.git("one", &["rev-parse", "v1"]);
    assert_eq!(asked(&one, "", "tag -d v1").unwrap().names, ["v1"]);
    typed_in(&one, "", "tag -d v1");
    undo_last(&one);
    assert_eq!(folder.git("one", &["rev-parse", "v1"]), tag);

    // Put aside changes
    for text in ["first", "second"] {
        folder.write("one/a.txt", text);
        folder.git("one", &["stash", "push", "-qm", text]);
    }
    let list = folder.git("one", &["stash", "list"]);
    assert_eq!(asked(&one, "", "stash drop 1").unwrap().names, ["On main: first"]);
    for line in ["stash drop", "stash drop stash@{1}", "stash clear"] {
        assert!(asked(&one, "", line).is_some());
        typed_in(&one, "", line);
        assert_ne!(folder.git("one", &["stash", "list"]), list);
        undo_last(&one);
    }
    assert_eq!(folder.git("one", &["stash", "list"]).lines().count(), 2);

    // Commits that a server has
    folder.git("one", &["switch", "-q", "side"]);
    assert_eq!(asked(&one, "", "commit --amend -m x"), None);
    assert_eq!(asked(&one, "", "reset HEAD~1"), None);
    for line in ["reset HEAD~2", "reset --soft HEAD~2", "rebase --onto main main~0", "rebase -f main"] {
        let losses = asked(&one, "", line).expect(line);
        assert_eq!(losses.danger, Danger::Rewrite, "{line}");
    }
    assert_eq!(asked(&one, "", "reset HEAD~2").unwrap().sent, 1);
    for line in ["reset --soft HEAD~2", "reset HEAD~2"] {
        typed_in(&one, "", line);
        undo_last(&one);
        assert_eq!(folder.git("one", &["rev-parse", "HEAD"]), side);
        assert_eq!(folder.git("one", &["status", "--porcelain"]), "");
    }
    // A commit from the line has the same way back as one from the window
    folder.write("one/a.txt", "typed");
    typed_in(&one, "", "commit -am 'From the line'");
    let (step, way) = one.last_way().unwrap().unwrap();
    assert_eq!((step.operation, way), (Operation::Commit, Way::Free));
    assert_eq!(one.undo(&step).unwrap().as_deref(), Some("From the line"));

    // The server
    folder.git("one", &["checkout", "-q", "--", "."]);
    let end = folder.git("one", &["rev-parse", "origin/side"]);
    for line in ["push --force origin main:side", "push -f origin main:side", "push origin +main:side", "push --forc origin main:side", "push --force-with-lease origin main:side"]
    {
        let losses = asked(&one, "", line);
        assert_eq!((subjects(&losses), losses.as_ref().unwrap().danger), (vec!["Newest", "Only here"], Danger::Force), "{line}");
    }
    for line in ["push origin --delete side", "push origin :side", "push -d origin side"] {
        let losses = asked(&one, "", line).unwrap();
        assert_eq!((losses.danger, losses.names, losses.commits.len()), (Danger::ServerDelete, vec!["side".to_string()], 2), "{line}");
    }
    folder.git("one", &["branch", "-qm", "side", "renamed"]);
    for line in ["push --mirror", "push --prune origin 'refs/heads/*:refs/heads/*'"] {
        assert_eq!(asked(&one, "", line).unwrap().names, ["side"], "{line}");
    }
    assert_eq!(asked(&one, "", "push"), None);
    assert_eq!(typed_in(&one, "", "push -f origin main:side").0, 0);
    assert!(folder.git("one", &["for-each-ref", "--format=%(objectname)", "refs/margib/server"]).contains(&end));
}

#[test]
fn suggestions_come_at_once() {
    use margib_core::git::suggest::{About, Kind, Known};
    let folder = Folder::new("line-suggest");
    let one = folder.repository("one");
    folder.write("one/sub/my file.txt", "x");
    folder.write("one/-strange.txt", "x");
    folder.git("one", &["add", "."]);
    folder.git("one", &["commit", "-qm", "Files"]);
    folder.git("one", &["branch", "pictures"]);
    folder.git("one", &["branch", "old-pictures"]);
    folder.git("one", &["tag", "v1"]);
    folder.write("one/a.txt", "changed");
    folder.write("one/new.txt", "new");
    let known = Known {
        names: one.names().unwrap().into(),
        refs: one.refs().unwrap().into(),
        changed: status(&one).changes.iter().map(|c| c.path.clone()).collect::<Vec<_>>().into(),
        ..Known::default()
    };
    let root = one.place.root.clone();
    let list = |within: &str, text: &str| one.suggest(&root.join(within), text, &known).unwrap();
    let lines = |within: &str, text: &str| list(within, text).into_iter().map(|s| s.line).collect::<Vec<_>>();
    assert_eq!(lines("", "sw")[0], "switch ");
    assert_eq!(lines("", "git comm")[0], "git commit ");
    assert_eq!(lines("", "switch pict")[..2], ["switch pictures ", "switch old-pictures "]);
    assert_eq!(lines("", "switch pict")[2], "switch --create pict");
    assert_eq!(lines("", "log v")[0], "log v1 ");
    assert_eq!(lines("", "log --auth"), ["log --author="]);
    assert!(lines("", "commit --am").contains(&"commit --amend ".to_string()));
    assert!(!list("", "diff --").iter().any(|s| s.name.starts_with("--no-")) && lines("", "diff --no-ind") == ["diff --no-indent-heuristic "]);
    // Changed files come first, and names are written so that Git gets exactly them
    let files = list("", "add ");
    assert_eq!((files[0].name.as_str(), &files[0].about, files[0].kind), ("a.txt", &About::Words("changed|git"), Kind::File));
    assert_eq!(lines("", "add my"), ["add 'sub/my file.txt' "]);
    assert_eq!(lines("sub", "add 'my f"), ["add 'my file.txt' "]);
    assert_eq!(lines("", "add stran"), ["add -- -strange.txt "]);
    assert_eq!(lines("", "add -- -str"), ["add -- -strange.txt "]);
    assert_eq!(lines("sub", "add a."), ["add ../a.txt "]);
    assert!(lines("", "").len() == 8 && lines("", "git").is_empty() && lines("", "clone x").is_empty());
}

#[test]
fn differences_without_git() {
    use margib_core::git::changes::Diff;
    let whole = |changed: &str| (1..=30).map(|n| if n == 15 { format!("{changed}\n") } else { format!("{n}\n") }).collect::<String>();
    let diff = Diff::between(Some(whole("before").as_bytes()), Some(whole("after").as_bytes()));
    let kinds: Vec<Kind> = diff.lines.iter().map(|l| l.kind).collect();
    use Kind::*;
    assert_eq!(kinds, [Same, Same, Same, Removed, Added, Same, Same, Same]);
    assert_eq!((diff.lines[3].old, diff.lines[4].new, diff.lines[4].text.as_str(), diff.is_cut), (Some(15), Some(15), "after", false));

    let far = whole("before").replace("\n2\n", "\ntwo\n");
    assert_eq!(Diff::between(Some(whole("x").as_bytes()), Some(far.as_bytes())).lines.iter().filter(|l| l.kind == Gap).count(), 1);
    let new = Diff::between(None, Some(b"a\nb"));
    assert!(new.lines.len() == 2 && new.lines.iter().all(|l| l.kind == Added));
    assert!(Diff::between(Some(b"a\n"), Some(b"a\n")).lines.is_empty());
    let picture = Diff::between(Some(b"\0"), Some(b"\0\0"));
    assert!(picture.is_binary && picture.sizes == Some((1, 2)));
}
