//! What the program reads from Git and from its files. The cases are shared with the versions for macOS and Windows.

use margib_core::git::address::{self, Address};
use margib_core::git::changes::{self, Diff, Kind};
use margib_core::git::config::Config;
use margib_core::git::lanes::{Lanes, Row};
use margib_core::git::run::{self, Problem, Reason, Step};
use margib_core::git::server::{self, Sent};
use margib_core::git::status::{Change, Next, Sign, Status};
use margib_core::git::{Head, Unfinished, branches, head, history};
use std::collections::{BTreeSet, HashMap};
use std::ffi::OsStr;
use std::path::Path;
use tinyjson::JsonValue;

/// A value of the file with the cases. What is not there is null.
struct Case<'a>(&'a JsonValue);

impl<'a> Case<'a> {
    fn get(&self, key: &str) -> Case<'a> {
        Case(self.0.get::<HashMap<String, JsonValue>>().unwrap().get(key).unwrap_or(&JsonValue::Null))
    }
    fn at(&self, n: usize) -> Case<'a> {
        Case(&self.0.get::<Vec<JsonValue>>().unwrap()[n])
    }
    fn list(&self) -> Vec<Case<'a>> {
        self.0.get::<Vec<JsonValue>>().unwrap().iter().map(Case).collect()
    }
    fn text(&self) -> &'a str {
        self.0.get::<String>().unwrap_or_else(|| panic!("{:?}", self.0))
    }
    fn maybe(&self) -> Option<&'a str> {
        self.0.get::<String>().map(String::as_str)
    }
    fn owned(&self) -> Option<String> {
        self.maybe().map(str::to_string)
    }
    fn is(&self) -> bool {
        self.0.get::<bool>().copied().unwrap_or(false)
    }
    fn number(&self) -> Option<usize> {
        self.0.get::<f64>().map(|n| *n as usize)
    }
    fn texts(&self) -> Vec<&'a str> {
        self.list().iter().map(Case::text).collect()
    }
}

fn each(section: &str, check: impl Fn(Case)) {
    let all: JsonValue = include_str!("data/git-cases.json").parse().unwrap();
    let cases = Case(&all).get(section).list();
    assert!(!cases.is_empty());
    cases.into_iter().for_each(check);
}

fn shown(address: &Address) -> String {
    match address {
        Address::OnlyHere => "none".into(),
        Address::GitHub(owner, name) => format!("github:{owner}/{name}"),
        Address::Server(host, _) => format!("server:{host}"),
        Address::Folder(path) => format!("folder:{path}"),
    }
}

fn check_changes(changes: &[Change], cases: &Case) {
    let cases = cases.list();
    assert_eq!(changes.len(), cases.len());
    for (change, case) in changes.iter().zip(&cases) {
        assert_eq!(change.path, Path::new(case.get("path").text()));
        assert_eq!(change.sign.letter(), case.get("sign").text(), "{change:?}");
        assert_eq!(change.from.as_deref(), case.get("from").maybe().map(Path::new));
        let marks = (change.is_untracked, change.is_folder, change.is_partly_prepared);
        assert_eq!(marks, (case.get("untracked").is(), case.get("folder").is(), case.get("partly").is()), "{change:?}");
    }
}

fn name(reason: Reason) -> &'static str {
    match reason {
        Reason::NotOwner => "not owner",
        Reason::Busy => "busy",
        Reason::Login => "login",
        Reason::ServerKey => "server key",
        Reason::Unreachable => "unreachable",
        Reason::Behind => "behind",
        Reason::BothSides => "both sides",
        Reason::Refused => "refused",
        Reason::NoAuthor => "no author",
        Reason::NoServer => "no server",
        Reason::Gone => "gone",
        Reason::Sent => "sent",
        Reason::HasMerges => "has merges",
        Reason::Unknown => "unknown",
    }
}

#[test]
fn versions_and_heads() {
    each("version", |c| {
        let expected = c.at(1).0.get::<Vec<JsonValue>>().map(|_| (c.at(1).at(0).number().unwrap() as u32, c.at(1).at(1).number().unwrap() as u32));
        assert_eq!(run::version(c.at(0).text()), expected);
    });
    each("head", |c| {
        let found = match head(c.at(0).text().as_bytes()) {
            Head::Branch(name) => format!("branch:{name}"),
            Head::Commit(id) => format!("commit:{id}"),
            Head::Unknown => "unknown".into(),
        };
        assert_eq!(found, c.at(1).text());
    });
}

#[test]
fn settings() {
    each("config", |c| {
        let what = c.get("what").text();
        let config = Config::parse(c.get("text").text().as_bytes());
        assert_eq!(config.unusual, c.get("unusual").texts(), "{what}");
        assert_eq!(config.is_bare, c.get("bare").is(), "{what}");
        assert_eq!(config.worktree, c.get("worktree").owned(), "{what}");
        if let Some(branch) = c.get("branch").maybe() {
            assert_eq!(shown(&config.address_for(branch)), c.get("server").text(), "{what}");
            assert_eq!(config.upstream(branch).map(|(remote, name)| format!("{remote}/{name}")), c.get("upstream").owned(), "{what}");
        }
    });
    assert!(!Config::parse(b"[core]\n\tbare = \xff\n").unusual.is_empty());
}

#[test]
fn addresses() {
    each("address", |c| {
        let address = Address::new(c.get("url").text());
        assert_eq!(shown(&address), c.get("shown").text());
        assert_eq!(address.page(), c.get("page").owned());
    });
    each("plain_address", |c| assert_eq!(address::is_plain(c.at(0).text()), c.at(1).is(), "{}", c.at(0).text()));
    each("cleaned", |c| assert_eq!(address::cleaned(c.at(0).text()), c.at(1).text()));
    each("link", |c| {
        let link = Address::new(c.get("url").text()).page_of(c.get("version").text(), Path::new(c.get("path").text()), c.get("folder").is());
        assert_eq!(link, c.get("link").owned());
    });
}

#[test]
fn states_of_files() {
    each("status", |c| {
        let status = Status::parse(c.get("output").text().as_bytes());
        assert_eq!((&status.branch, &status.commit, &status.upstream), (&c.get("branch").owned(), &c.get("commit").owned(), &c.get("upstream").owned()));
        assert_eq!(status.distance.map(|(a, _)| a as usize), c.get("ahead").number());
        assert_eq!(status.distance.map(|(_, b)| b as usize), c.get("behind").number());
        check_changes(&status.changes, &c.get("changes"));
        let folders = c.get("signs");
        for (folder, names) in folders.0.get::<HashMap<String, JsonValue>>().into_iter().flatten() {
            let signs = status.signs_in(Path::new(folder));
            for (name, sign) in names.get::<HashMap<String, JsonValue>>().unwrap() {
                assert_eq!(signs.get(OsStr::new(name)).map(|s| s.letter()), Case(sign).maybe(), "{folder}/{name}");
            }
        }
    });
}

#[test]
fn answers_of_the_server() {
    each("push", |c| {
        let found = server::parse(c.at(0).text()).map(|answer| match answer {
            Ok(Sent::Done) => "sent",
            Ok(Sent::Nothing) => "nothing",
            Err(Problem::Git(reason, _)) => name(reason),
            Err(other) => panic!("{other:?}"),
        });
        assert_eq!(found, c.at(1).maybe());
    });
    each("progress", |c| {
        let found = run::progress(c.at(0).text());
        let step = found.map(|p| match p.step {
            Step::Preparing => "preparing",
            Step::Receiving => "receiving",
            Step::Sending => "sending",
            Step::Finishing => "finishing",
        });
        assert_eq!((step, found.map(|p| p.percent.into())), (c.at(1).maybe(), c.at(2).number()));
    });
}

#[test]
fn errors() {
    each("error", |c| assert_eq!(name(run::reason(c.at(0).text())), c.at(1).text(), "{}", c.at(0).text()));
    each("endangered", |c| assert_eq!(run::endangered(c.at(0).text()), c.at(1).texts().iter().map(Path::new).collect::<Vec<_>>()));
}

#[test]
fn differences_and_history() {
    each("diff", |c| {
        let diff = Diff::parse(c.get("output").text().as_bytes());
        let kind = |kind| match kind {
            Kind::Same => "same",
            Kind::Added => "added",
            Kind::Removed => "removed",
            Kind::Gap => "gap",
            Kind::Missing => "missing",
        };
        let found: Vec<_> = diff.lines.iter().map(|l| (kind(l.kind), l.old, l.new, l.text.as_str())).collect();
        let expected: Vec<_> = c.get("lines").list().iter().map(|l| (l.at(0).text(), l.at(1).number(), l.at(2).number(), l.at(3).text())).collect();
        assert_eq!((found, diff.is_binary), (expected, c.get("binary").is()));
    });
    each("log", |c| {
        let (found, expected) = (history::parse(c.get("output").text().as_bytes()), c.get("commits").list());
        assert_eq!(found.len(), expected.len());
        for (a, b) in found.iter().zip(expected) {
            assert_eq!([&a.id, &a.author, &a.email, &a.subject], ["id", "author", "email", "subject"].map(|k| b.get(k).text()));
            assert_eq!((&a.parents.iter().map(String::as_str).collect(), a.time as usize), (&b.get("parents").texts(), b.get("time").number().unwrap()));
        }
    });
    each("files", |c| check_changes(&history::parse_files(c.get("output").text().as_bytes()), &c.get("changes")));
}

#[test]
fn branches_and_names() {
    each("branches", |c| {
        let remotes: Vec<_> = c.get("remotes").texts().iter().map(|r| r.to_string()).collect();
        let refs = branches::parse(c.get("output").text(), &remotes);
        for (found, expected) in [(&refs.here, c.get("here").list()), (&refs.server, c.get("server").list())] {
            assert_eq!(found.len(), expected.len());
            for (a, b) in found.iter().zip(expected) {
                assert_eq!((&a.name, &a.remote, &a.upstream), (&b.get("name").owned().unwrap(), &b.get("remote").owned(), &b.get("upstream").owned()));
                assert_eq!([&a.last.id, &a.last.author, &a.last.email, &a.last.subject], ["id", "author", "email", "subject"].map(|k| b.get(k).text()));
                assert_eq!((a.is_current, a.is_gone), (b.get("current").is(), b.get("gone").is()));
                assert_eq!([a.last.time as usize, a.distance.0 as usize, a.distance.1 as usize], ["time", "ahead", "behind"].map(|k| b.get(k).number().unwrap()));
            }
        }
        let tags: Vec<_> = refs.tags.iter().map(|t| (t.name.as_str(), t.last.id.as_str(), t.last.time as usize)).collect();
        assert_eq!(tags, c.get("tags").list().iter().map(|t| (t.get("name").text(), t.get("id").text(), t.get("time").number().unwrap())).collect::<Vec<_>>());
        let people: Vec<_> = refs.people().into_iter().map(|p| (p.name, p.email, p.branches)).collect();
        assert_eq!(people, c.get("people").list().iter().map(|p| (p.at(0).owned().unwrap(), p.at(1).owned().unwrap(), p.at(2).number().unwrap())).collect::<Vec<_>>());
    });
    each("initials", |c| assert_eq!(branches::initials(c.at(0).text()), c.at(1).text()));
    each("person_color", |c| assert_eq!(branches::color_of(c.at(0).text()), c.at(1).number().unwrap()));
    each("branch_search", |c| {
        let [name, words] = [0, 1].map(|n| branches::searched(c.at(n).text()));
        assert_eq!(branches::matches(&name, &words), c.at(2).is(), "{name}: {words}");
    });
    each("secret", |c| assert_eq!(changes::is_secret(c.at(0).text()), c.at(1).is(), "{}", c.at(0).text()));
}

#[test]
fn counts_of_lines() {
    each("counts", |c| {
        let found = history::parse_counts(c.get("output").text().as_bytes());
        let expected = c.get("counts").0.get::<HashMap<String, JsonValue>>().unwrap();
        assert_eq!(found.len(), expected.len());
        for (path, count) in expected {
            let count = count.get::<Vec<JsonValue>>().map(|_| [0, 1].map(|n| Case(count).at(n).number().unwrap() as u32));
            assert_eq!(found[Path::new(path)].map(|(a, b)| [a, b]), count, "{path}");
        }
    });
}

#[test]
fn one_step_makes_sense() {
    each("next_step", |c| {
        let change = |sign| Change { path: "x".into(), sign, from: None, is_untracked: false, is_partly_prepared: false, is_folder: false };
        let mut changes = vec![change(Sign::Conflict); c.get("conflicts").number().unwrap()];
        changes.resize(changes.len() + c.get("changes").number().unwrap(), change(Sign::Changed));
        let distance = c.get("ahead").number().zip(c.get("behind").number()).map(|(a, b)| (a as u32, b as u32));
        let status = Status { branch: Some("x".into()), commit: Some("1".into()), distance, changes, ..Status::default() };
        let next = status.next(c.get("unfinished").is().then_some(Unfinished::Merge), c.get("server").is()).map(|n| match n {
            Next::Solve => "solve".to_string(),
            Next::Finish(_) => "finish".into(),
            Next::Pull(n) => format!("pull {n}"),
            Next::Commit(n) => format!("commit {n}"),
            Next::Push(n) => format!("push {n}"),
            Next::PushBranch => "push branch".into(),
        });
        assert_eq!(next, c.get("next").owned(), "{}", c.get("what").text());
    });
}

#[test]
fn lines_of_the_history() {
    let pairs = |c: Case| c.list().iter().map(|l| (l.at(0).number().unwrap(), l.at(1).number().unwrap())).collect::<Vec<_>>();
    each("lanes", |c| {
        let mut lanes = Lanes::new(c.get("head").text());
        let mut open = Vec::new();
        for (commit, row) in c.get("commits").list().iter().zip(c.get("rows").list()) {
            let parents: Vec<_> = commit.at(1).texts().iter().map(|p| p.to_string()).collect();
            let found = lanes.next(commit.at(0).text(), &parents);
            let expected = Row {
                lane: row.get("lane").number().unwrap(),
                color: row.get("color").number().unwrap(),
                above: pairs(row.get("above")),
                below: pairs(row.get("below")),
                past: pairs(row.get("past")),
            };
            assert_eq!(found, expected, "{}: {}", c.get("what").text(), commit.at(0).text());
            // What leaves one row comes into the next one
            let ends = |a: &[(usize, usize)], b: &[(usize, usize)]| a.iter().chain(b).map(|l| l.0).collect::<BTreeSet<_>>().into_iter().collect::<Vec<_>>();
            assert_eq!(ends(&found.above, &found.past), open);
            open = ends(&found.below, &found.past);
        }
        assert!(open.is_empty());
    });
}
