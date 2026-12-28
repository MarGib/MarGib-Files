//! Branches, tags and the people behind them: the lists, changing to another branch and making a new one.

use super::history::{self, Commit};
use super::run::{Problem, Progress, Reason, Result};
use super::server::Sent;
use super::undo::{KEPT_TAGS, Operation};
use super::{Head, Repository};
use crate::Cancel;
use crate::names::{folded, strip_diacritics};

/// The last commit of a branch, or the one that a tag stands at.
#[derive(Clone, Debug, PartialEq)]
pub struct Last {
    pub id: String,
    pub author: String,
    pub email: String,
    /// Seconds since 1970
    pub time: i64,
    pub subject: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Branch {
    pub name: String,
    /// Only on the server, or none for a branch of this computer
    pub remote: Option<String>,
    pub is_current: bool,
    /// The branch of the server that belongs to it
    pub upstream: Option<String>,
    /// That branch does not exist any more
    pub is_gone: bool,
    /// Commits to send and to get
    pub distance: (u32, u32),
    pub last: Last,
}

impl Branch {
    /// The name by which Git finds exactly this one.
    pub fn whole_name(&self) -> String {
        match &self.remote {
            Some(remote) => format!("refs/remotes/{remote}/{}", self.name),
            None => format!("refs/heads/{}", self.name),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Tag {
    pub name: String,
    pub last: Last,
}

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Refs {
    /// The present branch first, then the latest ones
    pub here: Vec<Branch>,
    pub server: Vec<Branch>,
    pub tags: Vec<Tag>,
}

/// The one who made the last commit of some branches. Git does not know whose a branch is.
#[derive(Clone, Debug, PartialEq)]
pub struct Person {
    pub name: String,
    pub email: String,
    pub branches: usize,
}

/// A tag with a message has no author, so the time of its making is taken for all.
const FIELDS: [&str; 10] =
    ["refname", "objectname", "*objectname", "HEAD", "upstream", "upstream:track,nobracket", "authorname", "authoremail", "creatordate:unix", "contents:subject"];

/// The output of `git for-each-ref` with the fields above. Names of remotes are needed, because they can have a slash.
pub fn parse(out: &str, remotes: &[String]) -> Refs {
    let mut refs = Refs::default();
    for line in out.lines() {
        let parts: Vec<_> = line.splitn(FIELDS.len(), '\0').collect();
        let &[full, id, commit, head, upstream, track, author, email, time, subject] = parts.as_slice() else { continue };
        let last = Last {
            id: if commit.is_empty() { id } else { commit }.into(),
            author: author.into(),
            email: email.trim_matches(['<', '>']).into(),
            time: time.parse().unwrap_or(0),
            subject: subject.into(),
        };
        if let Some(name) = full.strip_prefix("refs/tags/") {
            refs.tags.push(Tag { name: name.into(), last });
        } else if let Some(name) = full.strip_prefix("refs/heads/") {
            let count = |word| track.split(", ").find_map(|t| t.strip_prefix(word)?.trim().parse().ok()).unwrap_or(0);
            refs.here.push(Branch {
                name: name.into(),
                remote: None,
                is_current: head == "*",
                upstream: Some(upstream).filter(|u| !u.is_empty()).map(|u| u.strip_prefix("refs/remotes/").or(u.strip_prefix("refs/heads/")).unwrap_or(u).into()),
                is_gone: track == "gone",
                distance: (count("ahead"), count("behind")),
                last,
            });
        } else if let Some(name) = full.strip_prefix("refs/remotes/") {
            let remote = remotes.iter().filter(|r| name.strip_prefix(r.as_str()).is_some_and(|n| n.starts_with('/'))).max_by_key(|r| r.len());
            // "origin/HEAD" is only another name of a branch
            if let Some((remote, name)) = remote.map(|r| (r, &name[r.len() + 1..])).filter(|(_, name)| *name != "HEAD") {
                refs.server.push(Branch { name: name.into(), remote: Some(remote.clone()), is_current: false, upstream: None, is_gone: false, distance: (0, 0), last });
            }
        }
    }
    let here = &refs.here;
    refs.server.retain(|b| !here.iter().any(|h| h.name == b.name || h.upstream.as_deref() == Some(&b.whole_name()["refs/remotes/".len()..])));
    refs.here.sort_by_key(|b| !b.is_current);
    refs
}

impl Refs {
    /// Everybody by the address, with the most branches first.
    pub fn people(&self) -> Vec<Person> {
        let mut all: Vec<Person> = Vec::new();
        for last in self.here.iter().chain(&self.server).map(|b| &b.last) {
            match all.iter_mut().find(|p| p.email.eq_ignore_ascii_case(&last.email)) {
                Some(person) => person.branches += 1,
                None => all.push(Person { name: last.author.clone(), email: last.email.clone(), branches: 1 }),
            }
        }
        all.sort_by_key(|p| (std::cmp::Reverse(p.branches), folded(&p.name)));
        all
    }
}

/// The first letters of the first two words.
pub fn initials(name: &str) -> String {
    let letters: Vec<char> = name.split_whitespace().filter_map(|w| w.chars().find(|c| c.is_alphanumeric())).take(2).collect();
    // Those of Chinese, Japanese and Korean are twice as wide, so one is enough
    let is_wide = |c: &char| matches!(*c, '\u{1100}'..='\u{115F}' | '\u{2E80}'..='\u{A4CF}' | '\u{AC00}'..='\u{D7A3}' | '\u{F900}'..='\u{FAFF}' | '\u{FF00}'..='\u{FF60}' | '\u{20000}'..='\u{3FFFD}');
    let count = if letters.iter().any(is_wide) { 1 } else { 2 };
    letters.into_iter().take(count).flat_map(char::to_uppercase).collect()
}

/// Which of the six colors of the graph a person has.
pub fn color_of(email: &str) -> usize {
    email.to_lowercase().bytes().map(usize::from).sum::<usize>() % 6
}

/// A name or words as they are searched for: without the size of letters and without marks on them.
pub fn searched(text: &str) -> String {
    folded(&strip_diacritics(text))
}

/// Whether every word is somewhere in the name. Both are expected from [`searched`].
pub fn matches(name: &str, words: &str) -> bool {
    words.split_whitespace().all(|w| name.contains(w))
}

impl Repository {
    /// The name of the present branch, or nothing without one.
    pub(super) fn branch(&self) -> Result<String> {
        if let Head::Branch(name) = self.place.head() {
            return Ok(name);
        }
        let answer = self.ask(["symbolic-ref", "--quiet", "--short", "HEAD"]).answer()?;
        Ok(if answer.code == 0 { String::from_utf8_lossy(&answer.out).trim().into() } else { String::new() })
    }

    pub fn refs(&self) -> Result<Refs> {
        let format = format!("--format=%({})", FIELDS.join(")%00%("));
        let out = self.ask(["for-each-ref", "--sort=-creatordate", &format, "refs/heads", "refs/remotes", "refs/tags"]).run()?;
        let remotes: Vec<_> = self.place.config().remotes.into_iter().map(|r| r.name).collect();
        Ok(parse(&String::from_utf8_lossy(&out), &remotes))
    }

    /// The branch that the others start from, by its whole name.
    pub fn main_branch(&self) -> Result<Option<String>> {
        let config = self.place.config();
        if let Some(remote) = config.remote_for(&self.branch()?) {
            let answer = self.ask(["symbolic-ref", "--quiet", &format!("refs/remotes/{}/HEAD", remote.name)]).answer()?;
            if answer.code == 0 {
                return Ok(Some(String::from_utf8_lossy(&answer.out).trim().into()));
            }
        }
        for name in ["refs/heads/main", "refs/heads/master"] {
            if self.ask(["show-ref", "--verify", "--quiet", name]).answer()?.code == 0 {
                return Ok(Some(name.into()));
            }
        }
        Ok(None)
    }

    /// How many commits only the second one has, and how many only the first.
    pub fn distance(&self, from: &str, to: &str) -> Result<(u32, u32)> {
        let out = self.ask(["rev-list", "--left-right", "--count", &format!("{from}...{to}"), "--"]).run()?;
        let mut numbers = String::from_utf8_lossy(&out).split_whitespace().map(|n| n.parse().unwrap_or(0)).collect::<Vec<_>>().into_iter();
        let (missing, new) = (numbers.next().unwrap_or(0), numbers.next().unwrap_or(0));
        Ok((new, missing))
    }

    /// Changes the files to those of another branch. Git refuses when changes would be lost.
    pub fn switch(&self, branch: &Branch) -> Result<()> {
        self.check_finished()?;
        match &branch.remote {
            None => self.act(["switch", "--quiet", "--no-guess", &branch.name]).run(),
            Some(remote) => {
                let start = format!("refs/remotes/{remote}/{}", branch.name);
                self.act(["switch", "--quiet", "--no-guess", "--track", "--create", &branch.name, &start]).run()
            }
        }
        .map(drop)
    }

    /// Commits that would be found nowhere any more without this branch.
    pub fn only_in(&self, branch: &Branch) -> Result<Vec<Commit>> {
        let name = branch.whole_name();
        let exclude = format!("--exclude={name}");
        let out = self
            .ask(["log", "-z", "--no-show-signature", "--encoding=UTF-8", history::FIELDS, &name, "--not", &exclude, "--glob=refs/heads/*", "--remotes", "--tags", "HEAD", "--"])
            .run()?;
        Ok(history::parse(&out))
    }

    /// Removes a branch of this computer, with a way back. Whether something is lost has to be asked before.
    pub fn delete_branch(&self, branch: &Branch) -> Result<()> {
        self.check_finished()?;
        let name = branch.whole_name();
        let Some(before) = self.commit_of(&name)?.filter(|id| *id == branch.last.id && !branch.is_current && branch.remote.is_none()) else {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        };
        let more = self.place.config().upstream(&branch.name).map_or(String::new(), |(remote, to)| format!("{remote}\nrefs/heads/{to}"));
        self.recorded_at(Operation::DeleteBranch, &name, before, None, &more, || self.act(["branch", "--quiet", "-D", &branch.name]).run().map(drop))
    }

    /// Branches whose work is in the main one, and those that were removed from the server. The second word says whether
    /// nothing gets lost.
    pub fn old_branches(&self) -> Result<Vec<(Branch, bool)>> {
        let Some(main) = self.main_branch()? else { return Ok(Vec::new()) };
        let lines = |arguments: &[&str]| -> Result<Vec<String>> { Ok(String::from_utf8_lossy(&self.ask(arguments).run()?).lines().map(String::from).collect()) };
        let merged = lines(&["for-each-ref", &format!("--merged={main}"), "--format=%(refname)", "refs/heads"])?;
        // Those that are open in another folder
        let open = lines(&["for-each-ref", "--format=%(if)%(worktreepath)%(then)%(refname)%(end)", "refs/heads"])?;
        let main = main.rsplit_once('/').map_or("", |m| m.1).to_string();
        let mut old = Vec::new();
        for branch in self.refs()?.here {
            let name = branch.whole_name();
            let is_merged = merged.contains(&name);
            if !branch.is_current && branch.name != main && !open.contains(&name) && (is_merged || branch.is_gone) {
                old.push((branch, is_merged));
            }
        }
        Ok(old)
    }

    /// Removes a branch from the server. The name is the one there, without the name of the server.
    pub fn delete_on_server(&self, remote: &str, name: &str, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<()> {
        let to = format!("refs/heads/{name}");
        self.send_to(&["push", "--porcelain", "--progress", "--no-recurse-submodules", "--delete", "--", remote, &to], cancel, progress).map(drop)
    }

    pub fn send_tag(&self, tag: &Tag, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<Sent> {
        let Some(remote) = self.place.config().remote_for(&self.branch()?).map(|r| r.name.clone()) else {
            return Err(Problem::Git(Reason::NoServer, String::new()));
        };
        let name = format!("refs/tags/{0}:refs/tags/{0}", tag.name);
        self.send_to(&["push", "--porcelain", "--progress", "--no-recurse-submodules", "--", &remote, &name], cancel, progress)
    }

    /// Only on this computer, with a way back.
    pub fn delete_tag(&self, tag: &Tag) -> Result<()> {
        let name = format!("refs/tags/{}", tag.name);
        let gone = || Problem::Git(Reason::Unknown, String::new());
        let id = self.target_of(&name)?.ok_or_else(gone)?;
        let before = self.commit_of(&name)?.ok_or_else(gone)?;
        // A tag with words is a thing of its own, which Git would throw away
        let more = if id == before { String::new() } else { id };
        if !more.is_empty() {
            self.act(["update-ref", &format!("{KEPT_TAGS}{more}"), &more]).run()?;
        }
        self.recorded_at(Operation::DeleteTag, &name, before, None, &more, || self.act(["tag", "--delete", &tag.name]).run().map(drop))
    }

    /// Whether a new branch can have this name.
    pub fn is_branch_name(&self, name: &str) -> Result<bool> {
        // The other form stands for a branch that was used before
        Ok(!name.is_empty() && !name.contains("@{") && self.ask(["check-ref-format", "--branch", name]).answer()?.code == 0)
    }

    /// Starts a branch and changes to it: at the present commit, where files stay as they are, or at another one.
    pub fn create_branch(&self, name: &str, at: Option<&str>) -> Result<()> {
        self.check_finished()?;
        if !self.is_branch_name(name)? {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        self.act(["switch", "--quiet", "--no-guess", "--create", name].into_iter().chain(at)).run().map(drop)
    }

    pub fn is_tag_name(&self, name: &str) -> Result<bool> {
        Ok(!name.is_empty() && !name.starts_with('-') && self.ask(["check-ref-format", &format!("refs/tags/{name}")]).answer()?.code == 0)
    }

    /// Stays on this computer. An empty message makes a plain tag.
    pub fn create_tag(&self, name: &str, at: &str, message: &str) -> Result<()> {
        if !self.is_tag_name(name)? {
            return Err(Problem::Git(Reason::Unknown, String::new()));
        }
        let text = format!("--message={}", message.trim());
        let how = if message.trim().is_empty() { vec!["tag", "--no-sign"] } else { vec!["-c", "user.useConfigOnly=true", "tag", "--no-sign", "--annotate", &text] };
        self.act(how.into_iter().chain([name, at])).run().map(drop)
    }
}
