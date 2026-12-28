//! A command for Git that the user has typed: its words, and whether it can run here at all. No shell takes part, so
//! everything that would need one is told apart before anything runs.

use super::{Repository, Result};
use std::path::Path;

#[derive(Clone, Debug, PartialEq)]
pub enum Unclear {
    /// A sign that only a shell understands
    Shell(char),
    /// A quotation mark without its other half
    Open,
}

/// The words of a line, as a shell would pass them on.
pub fn words(text: &str) -> std::result::Result<Vec<String>, Unclear> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut letters = text.trim().chars();
    while let Some(letter) = letters.next() {
        match letter {
            '\'' | '"' => {
                let word = word.get_or_insert_default();
                loop {
                    match letters.next() {
                        None => return Err(Unclear::Open),
                        Some(end) if end == letter => break,
                        // Between double quotation marks only these lose their meaning
                        Some('\\') if letter == '"' => match letters.next() {
                            None => return Err(Unclear::Open),
                            Some(l @ ('"' | '\\' | '$' | '`')) => word.push(l),
                            Some(l) => word.extend(['\\', l]),
                        },
                        Some(l) => word.push(l),
                    }
                }
            }
            '\\' => word.get_or_insert_default().push(letters.next().ok_or(Unclear::Open)?),
            '|' | '>' | '<' | ';' | '&' | '$' | '`' | '\n' => return Err(Unclear::Shell(letter)),
            l if l.is_whitespace() => words.extend(word.take()),
            l => word.get_or_insert_default().push(l),
        }
    }
    words.extend(word);
    // Typed out of habit
    if words.first().is_some_and(|w| w == "git") {
        words.remove(0);
    }
    Ok(words)
}

/// A word as it has to be typed.
pub fn quoted(word: &str) -> String {
    let is_plain = |c: char| c.is_alphanumeric() || "-_./:@%+=,^~{}#[]*?!".contains(c);
    if !word.is_empty() && word.chars().all(is_plain) { word.into() } else { format!("'{}'", word.replace('\'', "'\\''")) }
}

/// Why a command has to go to the terminal.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Why {
    /// It opens an editor
    Editor,
    /// It asks questions
    Asks,
    /// It starts other programs, or has windows of its own
    Programs,
}

/// A command that is ready to run, after every alias was put into its own words.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Order {
    /// Options of Git itself
    pub before: Vec<String>,
    pub name: String,
    pub rest: Vec<String>,
}

impl Order {
    fn new(mut words: Vec<String>, at: usize) -> Order {
        let mut rest = words.split_off(at);
        let name = if rest.is_empty() { String::new() } else { rest.remove(0) };
        Order { before: words, name, rest }
    }

    pub fn parts(&self) -> Parts {
        Parts::new(&self.name, &self.rest)
    }

    /// Only prints how the command is used, whatever else is there.
    pub fn is_help(&self) -> bool {
        self.rest.first().is_some_and(|w| w == "--help") || self.rest == ["-h"]
    }

    pub fn words(&self) -> impl Iterator<Item = &str> {
        self.before.iter().chain(Some(&self.name).filter(|n| !n.is_empty())).chain(&self.rest).map(String::as_str)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Verdict {
    Run(Order),
    /// A program that does not belong to Git
    Foreign(Order),
    Terminal(Why),
    /// These options lead to another repository or to other settings
    Refused(String),
    /// There is no such command, and what may have been meant
    NoSuch(String, Option<String>),
    /// Nothing but options, or nothing at all
    Nothing,
}

/// Options before the command that change nothing but the look.
const HARMLESS: [&str; 14] = [
    "--no-pager",
    "-P",
    "-p",
    "--paginate",
    "--literal-pathspecs",
    "--glob-pathspecs",
    "--noglob-pathspecs",
    "--icase-pathspecs",
    "--no-replace-objects",
    "--no-optional-locks",
    "--version",
    "-v",
    "--help",
    "-h",
];

/// Options of commands that are followed by a word of their own: the short ones, and the long ones.
fn with_word(command: &str) -> (&'static str, &'static [&'static str]) {
    match command {
        "commit" => ("mFCct", &["--message", "--file", "--author", "--date", "--template", "--reuse-message", "--reedit-message", "--fixup", "--squash", "--trailer", "--cleanup"]),
        "clean" => ("e", &["--exclude"]),
        "push" => ("o", &["--push-option", "--repo", "--receive-pack", "--exec"]),
        "checkout" => ("bB", &["--orphan", "--conflict", "--pathspec-from-file"]),
        "switch" => ("cC", &["--create", "--force-create", "--orphan", "--conflict"]),
        "restore" => ("s", &["--source", "--conflict", "--pathspec-from-file"]),
        "reset" | "rm" | "add" => ("", &["--pathspec-from-file", "--chmod"]),
        "branch" => ("u", &["--set-upstream-to", "--sort", "--format", "--points-at"]),
        "tag" => ("mFu", &["--message", "--file", "--local-user", "--sort", "--format", "--cleanup"]),
        "rebase" => ("sXxC", &["--onto", "--strategy", "--strategy-option", "--exec", "--whitespace"]),
        "merge" | "pull" => ("mFsX", &["--message", "--file", "--strategy", "--strategy-option", "--cleanup", "--into-name"]),
        "revert" | "cherry-pick" => ("msX", &["--mainline", "--strategy", "--strategy-option", "--cleanup"]),
        "stash" => ("m", &["--message", "--pathspec-from-file"]),
        "notes" => ("mFCc", &["--ref", "--message", "--file"]),
        _ => ("", &[]),
    }
}

/// The words after the name of a command, taken apart.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Parts {
    /// Each short option for itself
    pub short: Vec<char>,
    /// As they were typed, with what follows after "="
    pub long: Vec<String>,
    /// Neither options nor what belongs to them
    pub plain: Vec<String>,
    /// Everything after "--"
    pub paths: Option<Vec<String>>,
    /// Words of options that need one
    pub values: Vec<(String, String)>,
}

impl Parts {
    pub fn new(command: &str, words: &[String]) -> Parts {
        let (short, long) = with_word(command);
        let mut parts = Parts::default();
        let mut rest = words.iter();
        while let Some(word) = rest.next() {
            if word == "--" {
                parts.paths = Some(rest.cloned().collect());
                break;
            } else if word.starts_with("--") {
                parts.long.push(word.clone());
                match word.split_once('=') {
                    Some((name, value)) => parts.values.push((name.into(), value.into())),
                    None if long.contains(&word.as_str()) => {
                        if let Some(value) = rest.next() {
                            parts.values.push((word.clone(), value.clone()));
                        }
                    }
                    None => {}
                }
            } else if word.len() > 1 && word.starts_with('-') {
                let mut letters = word[1..].chars();
                while let Some(letter) = letters.next() {
                    parts.short.push(letter);
                    if short.contains(letter) {
                        let value = Some(letters.as_str().to_string()).filter(|v| !v.is_empty()).or_else(|| rest.next().cloned());
                        parts.values.push((format!("-{letter}"), value.unwrap_or_default()));
                        break;
                    }
                }
            } else {
                parts.plain.push(word.clone());
            }
        }
        parts
    }

    /// Whether an option is there. Git also takes the beginning of a long name; what could be another one as well counts
    /// here too, because a question too many does no harm.
    pub fn has(&self, short: &str, long: &[&str]) -> bool {
        let is_long = |typed: &String| {
            let name = typed.split('=').next().unwrap_or_default();
            long.iter().any(|l| *l == name || name.len() > 2 && l.starts_with(name))
        };
        self.short.iter().any(|s| short.contains(*s)) || self.long.iter().any(is_long)
    }

    pub fn value(&self, names: &[&str]) -> Option<&str> {
        self.values.iter().rev().find(|(name, _)| names.iter().any(|n| n == name || name.len() > 2 && n.starts_with(name.as_str()))).map(|(_, value)| value.as_str())
    }
}

/// Whether a command would open an editor, ask something or start another program.
fn needs_terminal(order: &Order) -> Option<Why> {
    if order.is_help() {
        return None;
    }
    let (command, p) = (order.name.as_str(), order.parts());
    let first = p.plain.first().map_or("", String::as_str);
    let is_edited = p.has("", &["--edit"]) || p.short.contains(&'e');
    let has_words = p.has("mFC", &["--message", "--file", "--reuse-message", "--no-edit", "--fixup"]);
    let why = match command {
        "gui" | "gitk" | "citool" | "send-email" | "imap-send" | "instaweb" | "daemon" | "filter-branch" | "shell" | "web--browse" | "credential" | "cvsserver"
        | "request-pull" | "hook" | "for-each-repo" => Why::Programs,
        _ if command.starts_with("credential-") || command.starts_with("remote-") || command.starts_with("sh-") => Why::Programs,
        "bisect" if matches!(first, "run" | "visualize" | "view") => Why::Programs,
        "submodule" if first == "foreach" => Why::Programs,
        "help" if p.has("w", &["--web"]) => Why::Programs,
        "rebase" if p.has("x", &["--exec"]) => Why::Programs,
        "grep" if p.has("O", &["--open-files-in-pager"]) => Why::Programs,
        _ if p.has("", &["--upload-pack", "--receive-pack", "--exec"]) || command == "clone" && p.has("u", &[]) => Why::Programs,
        "mergetool" | "difftool" | "add--interactive" => Why::Asks,
        "add" | "stage" if p.has("pi", &["--patch", "--interactive"]) => Why::Asks,
        "add" | "stage" if is_edited => Why::Editor,
        "commit" if p.has("p", &["--patch", "--interactive"]) => Why::Asks,
        "checkout" | "restore" | "reset" | "stash" if p.has("p", &["--patch"]) => Why::Asks,
        "clean" if p.has("i", &["--interactive"]) => Why::Asks,
        "am" if p.has("i", &["--interactive"]) => Why::Asks,
        "commit" if is_edited || p.has("c", &["--reedit-message"]) || !has_words && !p.has("", &["--dry-run"]) => Why::Editor,
        "rebase" if p.has("i", &["--interactive", "--edit-todo"]) => Why::Editor,
        "tag" if !has_words && p.has("asu", &["--annotate", "--sign", "--local-user"]) || is_edited => Why::Editor,
        "config" if is_edited || first == "edit" => Why::Editor,
        "notes" if first == "edit" || matches!(first, "add" | "append") && !p.has("mFC", &["--message", "--file"]) => Why::Editor,
        "branch" if p.has("", &["--edit-description"]) => Why::Editor,
        "merge" | "pull" | "revert" | "cherry-pick" if is_edited => Why::Editor,
        "replace" if is_edited => Why::Editor,
        _ => return None,
    };
    Some(why)
}

/// So many letters have to be changed to make one word of the other.
fn distance(a: &str, b: &str) -> usize {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    let mut rows = [vec![0; b.len() + 1], (0..=b.len()).collect::<Vec<usize>>(), vec![0; b.len() + 1]];
    for i in 1..=a.len() {
        rows[2][0] = i;
        for j in 1..=b.len() {
            let mut least = (rows[1][j] + 1).min(rows[2][j - 1] + 1).min(rows[1][j - 1] + usize::from(a[i - 1] != b[j - 1]));
            // Two letters in the wrong order are one mistake
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                least = least.min(rows[0][j - 2] + 1);
            }
            rows[2][j] = least;
        }
        rows.rotate_left(1);
    }
    rows[1][b.len()]
}

/// Commands that are used most, for guessing and at the top of the suggestions.
pub const COMMON: [&str; 30] = [
    "status",
    "log",
    "diff",
    "add",
    "commit",
    "push",
    "pull",
    "fetch",
    "switch",
    "branch",
    "checkout",
    "merge",
    "restore",
    "stash",
    "show",
    "rebase",
    "reset",
    "revert",
    "tag",
    "blame",
    "cherry-pick",
    "remote",
    "clean",
    "rm",
    "mv",
    "grep",
    "reflog",
    "bisect",
    "config",
    "worktree",
];

/// All names that this Git knows.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Names {
    pub builtin: Vec<String>,
    /// Scripts that come with Git, and those of other people
    pub others: Vec<String>,
    /// Shown to the user
    pub shown: Vec<String>,
    pub aliases: Vec<String>,
}

impl Names {
    fn like(&self, name: &str) -> Option<String> {
        let all = COMMON.iter().copied().chain(self.aliases.iter().map(String::as_str)).chain(self.shown.iter().map(String::as_str));
        let most = if name.len() < 5 { 1 } else { 2 };
        all.map(|n| (distance(name, n), n)).filter(|(d, _)| *d <= most).min_by_key(|(d, _)| *d).map(|(_, n)| n.into())
    }
}

/// An alias inside of an alias inside of an alias; Git itself ends at a circle.
const DEEPEST: usize = 10;

impl Repository {
    pub fn names(&self) -> Result<Names> {
        let list = |what: &str| -> Result<Vec<String>> {
            Ok(String::from_utf8_lossy(&self.ask([format!("--list-cmds={what}")]).run()?).lines().filter(|l| !l.is_empty()).map(String::from).collect())
        };
        Ok(Names { builtin: list("builtins")?, others: list("others")?, shown: list("list-mainporcelain")?, aliases: list("alias")? })
    }

    /// What becomes of a typed command.
    pub fn judge(&self, words: &[String], names: &Names) -> Result<Verdict> {
        let mut words = words.to_vec();
        for _ in 0..DEEPEST {
            let at = words.iter().position(|w| !w.starts_with('-')).unwrap_or(words.len());
            if let Some(option) = words[..at].iter().find(|w| !HARMLESS.contains(&w.as_str())) {
                return Ok(Verdict::Refused(option.split('=').next().unwrap_or_default().into()));
            }
            let Some(name) = words.get(at).cloned() else {
                let says_something = words.iter().any(|w| matches!(w.as_str(), "--version" | "-v" | "--help" | "-h"));
                return Ok(if says_something { Verdict::Run(Order::new(words, at)) } else { Verdict::Nothing });
            };
            if !names.builtin.contains(&name) {
                let answer = self.ask(["config", "--get", &format!("alias.{name}")]).answer()?;
                if answer.code == 0 {
                    let alias = String::from_utf8_lossy(&answer.out);
                    let alias = alias.trim();
                    if alias.starts_with('!') {
                        return Ok(Verdict::Terminal(Why::Programs));
                    }
                    // Git divides it without a shell too, so such a sign is only a letter there; here it is not let through
                    let Ok(inner) = self::words(alias) else { return Ok(Verdict::Terminal(Why::Programs)) };
                    words.splice(at..=at, inner);
                    continue;
                }
            }
            let order = Order::new(words, at);
            if let Some(why) = needs_terminal(&order) {
                return Ok(Verdict::Terminal(why));
            }
            return Ok(if names.builtin.contains(&name) || names.shown.contains(&name) {
                Verdict::Run(order)
            } else if names.others.contains(&name) {
                Verdict::Foreign(order)
            } else {
                let like = names.like(&name);
                Verdict::NoSuch(name, like)
            });
        }
        Ok(Verdict::Nothing)
    }

    /// The long options of a command. Only what belongs to Git itself is asked, because anything else could simply run.
    pub fn options_of(&self, command: &str, names: &Names) -> Result<Vec<String>> {
        let own: &[&str] = match command {
            "log" | "show" => &[
                "--oneline",
                "--graph",
                "--all",
                "--stat",
                "--patch",
                "--author=",
                "--since=",
                "--until=",
                "--grep=",
                "--follow",
                "--reverse",
                "--max-count=",
                "--name-only",
                "--name-status",
                "--merges",
                "--no-merges",
                "--first-parent",
                "--decorate",
                "--abbrev-commit",
                "--format=",
                "--date=",
                "--word-diff",
            ],
            "submodule" => &["--init", "--recursive", "--remote", "--quiet"],
            _ => &[],
        };
        if !own.is_empty() || !names.builtin.iter().any(|b| b == command) {
            return Ok(own.iter().map(|o| (*o).into()).collect());
        }
        let answer = self.ask([command, "--git-completion-helper"]).answer()?;
        let text = if answer.code == 0 { String::from_utf8_lossy(&answer.out).into_owned() } else { String::new() };
        let mut list: Vec<String> = text.split_whitespace().filter(|w| w.starts_with("--") && *w != "--").map(String::from).collect();
        list.dedup();
        Ok(list)
    }

    /// Files under the folder whose names hold a text, only as many as are shown.
    pub fn files_like(&self, folder: &Path, text: &str, most: usize) -> Result<Vec<String>> {
        let mut stream = self.within(folder, super::Access::Look, ["ls-files", "-z"]).stream()?;
        let text = text.to_lowercase();
        let mut found = Vec::new();
        while let Some(name) = stream.next()?.filter(|_| found.len() < most) {
            let name = String::from_utf8_lossy(&name).into_owned();
            if name.to_lowercase().contains(&text) {
                found.push(name);
            }
        }
        Ok(found)
    }
}

/// What can stand where the cursor is.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Wanted {
    Command,
    Option,
    Branch,
    /// Branches, tags, then files
    Version,
    Server,
    /// After the server
    ServerBranch,
    Shelved,
    File,
    Nothing,
}

/// The last word of a line that is being typed.
#[derive(Clone, Debug, PartialEq)]
pub struct Typing {
    pub command: String,
    pub wanted: Wanted,
    /// Where the word begins in the text, in bytes
    pub start: usize,
    pub word: String,
    /// After "--" a name may begin with "-"
    pub is_after_dashes: bool,
}

/// What is being typed at the end of a text.
pub fn typing(text: &str) -> Typing {
    // The start of the last word, outside of quotation marks
    let (mut start, mut quote, mut is_word) = (text.len(), None, false);
    let mut letters = text.char_indices();
    while let Some((at, letter)) = letters.next() {
        if quote.is_none() && letter.is_whitespace() {
            is_word = false;
            start = text.len();
            continue;
        }
        if !is_word {
            is_word = true;
            start = at;
        }
        match quote {
            Some(q) if letter == q => quote = None,
            None if matches!(letter, '\'' | '"') => quote = Some(letter),
            None if letter == '\\' => drop(letters.next()),
            _ => {}
        }
    }
    let word: String = text[start..].chars().filter(|c| !matches!(c, '\'' | '"' | '\\')).collect();
    let mut before = words(&text[..start]).unwrap_or_default();
    // At the beginning the habit is no command yet
    let is_habit = before.is_empty() && text[..start].trim().is_empty() && word == "git";
    let command = before.iter().position(|w| !w.starts_with('-')).map(|at| before.drain(..=at).next_back().unwrap_or_default());
    let Some(command) = command else {
        let wanted = if is_habit || word.starts_with('-') { Wanted::Nothing } else { Wanted::Command };
        return Typing { command: String::new(), wanted, start, word, is_after_dashes: false };
    };
    let parts = Parts::new(&command, &before);
    let is_after_dashes = parts.paths.is_some();
    let count = parts.plain.len();
    let wanted = match command.as_str() {
        _ if is_after_dashes => Wanted::File,
        _ if word.starts_with('-') => Wanted::Option,
        "switch" | "merge" | "rebase" | "branch" | "cherry-pick" => Wanted::Branch,
        "checkout" | "log" | "diff" | "show" | "reset" | "revert" | "tag" => Wanted::Version,
        "push" | "fetch" | "pull" => {
            if count == 0 {
                Wanted::Server
            } else {
                Wanted::ServerBranch
            }
        }
        "stash" if parts.plain.first().is_some_and(|p| matches!(p.as_str(), "apply" | "pop" | "drop" | "show")) => Wanted::Shelved,
        "add" | "restore" | "rm" | "mv" | "blame" | "commit" => Wanted::File,
        _ => Wanted::Nothing,
    };
    Typing { command, wanted, start, word, is_after_dashes }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn split(text: &str) -> Vec<String> {
        words(text).unwrap()
    }

    #[test]
    fn lines_into_words() {
        assert_eq!(split("git  commit -m 'a b' \"c \\\" $x\" d\\ e ''"), ["commit", "-m", "a b", "c \" $x", "d e", ""]);
        assert_eq!(split("log -- '*.txt' *.md"), ["log", "--", "*.txt", "*.md"]);
        for (text, sign) in [("status; touch x", ';'), ("log | sh", '|'), ("log $(id)", '$'), ("log `id`", '`'), ("a & b", '&'), ("log > x", '>'), ("a\nb", '\n')] {
            assert_eq!(words(text), Err(Unclear::Shell(sign)), "{text}");
        }
        assert_eq!(words("commit -m 'a"), Err(Unclear::Open));
        for word in ["a b", "it's", "", "$x", "zażółć.txt", "-x"] {
            assert_eq!(split(&format!("x {}", quoted(word))), ["x", word]);
        }
    }

    #[test]
    fn options_in_every_form() {
        let parts = |command: &str, text: &str| Parts::new(command, &split(text));
        assert!(parts("clean", "-fdx").has("f", &["--force"]));
        assert!(parts("clean", "--forc").has("f", &["--force"]));
        assert!(!parts("commit", "-mfix").has("f", &[]));
        assert_eq!(parts("commit", "-am fix x").values, [("-m".to_string(), "fix".to_string())]);
        assert_eq!(parts("commit", "-am fix x").plain, ["x"]);
        assert_eq!(parts("restore", "--source HEAD~1 a").plain, ["a"]);
        assert_eq!(parts("restore", "--source=HEAD~1 a").value(&["-s", "--source"]), Some("HEAD~1"));
        assert_eq!(parts("checkout", "main -- a b").paths, Some(vec!["a".into(), "b".into()]));
    }

    #[test]
    fn what_goes_to_the_terminal() {
        let why = |text: &str| needs_terminal(&Order::new(split(text), 0));
        for text in [
            "commit",
            "commit -a",
            "commit --amend",
            "commit -m x -e",
            "rebase -i HEAD~3",
            "rebase --inter",
            "tag -a v1",
            "config --edit",
            "config -e",
            "notes edit",
            "branch --edit-description",
            "merge --edit x",
        ] {
            assert_eq!(why(text), Some(Why::Editor), "{text}");
        }
        for text in ["add -p", "add -i", "checkout -p", "restore -p", "reset -p", "stash -p", "stash push --patch", "commit -p", "clean -i", "mergetool", "difftool"] {
            assert_eq!(why(text), Some(Why::Asks), "{text}");
        }
        for text in [
            "gui",
            "bisect run make",
            "submodule foreach ls",
            "rebase --exec ls x",
            "rebase -x ls",
            "filter-branch",
            "grep -O x",
            "grep -h -Osh x",
            "grep --op=sh x",
            "fetch --upload-pack=x",
            "credential fill",
        ] {
            assert_eq!(why(text), Some(Why::Programs), "{text}");
        }
        for text in [
            "commit -m x",
            "commit -am x",
            "commit --amend --no-edit",
            "commit -F x",
            "tag v1",
            "tag -a v1 -m x",
            "rebase main",
            "log -p",
            "diff",
            "clean -fd",
            "commit --help",
            "merge main",
            "push",
            "log --pretty=x",
        ] {
            assert_eq!(why(text), None, "{text}");
        }
    }

    #[test]
    fn slips_of_the_finger() {
        assert_eq!((distance("comit", "commit"), distance("stauts", "status"), distance("log", "log")), (1, 1, 0));
        let names = Names::default();
        assert_eq!(names.like("comit").as_deref(), Some("commit"));
        assert_eq!(names.like("swtich").as_deref(), Some("switch"));
        assert_eq!(names.like("xyz"), None);
    }

    #[test]
    fn what_is_being_typed() {
        for (text, wanted, command, word) in [
            ("", Wanted::Command, "", ""),
            ("sw", Wanted::Command, "", "sw"),
            ("git sw", Wanted::Command, "", "sw"),
            ("git", Wanted::Nothing, "", "git"),
            ("switch zd", Wanted::Branch, "switch", "zd"),
            ("switch --cr", Wanted::Option, "switch", "--cr"),
            ("checkout ", Wanted::Version, "checkout", ""),
            ("checkout -- -a", Wanted::File, "checkout", "-a"),
            ("push ", Wanted::Server, "push", ""),
            ("push origin ma", Wanted::ServerBranch, "push", "ma"),
            ("stash pop ", Wanted::Shelved, "stash", ""),
            ("add 'my fi", Wanted::File, "add", "my fi"),
            ("commit -m 'a b", Wanted::File, "commit", "a b"),
        ] {
            let t = typing(text);
            assert_eq!((t.wanted, t.command.as_str(), t.word.as_str()), (wanted, command, word), "{text}");
            assert!(text.is_char_boundary(t.start));
        }
    }
}
