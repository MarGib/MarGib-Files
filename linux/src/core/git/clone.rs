//! Brings a whole repository from a server, or begins a new one.

use super::address::is_plain;
use super::guard::has_key;
use super::run::{Access, Call, Git, Problem, Progress, Reason, Result};
use super::trust::Trusted;
use super::{Place, Repository, find};
use crate::{Cancel, files};
use std::ffi::OsStr;
use std::path::Path;

/// Everything else can run programs or read files of this computer.
const ALLOWED: &str = "https:ssh";
/// Older ones could write outside of the folder while they bring submodules
const SAFE_SUBMODULES: (u32, u32) = (2, 57);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Refusal {
    /// Not an address that Git takes from a server
    Form,
    /// It would stay readable in the settings of the repository
    Password,
}

/// The address in the form that Git gets it, also out of a copied command.
pub fn address(text: &str) -> std::result::Result<String, Refusal> {
    let text = text.trim();
    let url = text.strip_prefix("git clone ").unwrap_or(text).trim().trim_matches(['"', '\'']);
    let scheme = url.split_once("://");
    let (user, host, path) = match scheme {
        Some(("https" | "ssh", rest)) => {
            let (host, path) = rest.split_once('/').ok_or(Refusal::Form)?;
            let (user, host) = host.rsplit_once('@').unwrap_or(("", host));
            (user, host, path)
        }
        Some(_) => return Err(Refusal::Form),
        None => {
            let (host, path) = url.split_once(':').ok_or(Refusal::Form)?;
            let (user, host) = host.split_once('@').filter(|(user, _)| !user.is_empty()).ok_or(Refusal::Form)?;
            (user, host, path)
        }
    };
    if user.contains(':') || has_key(url.as_bytes()) {
        return Err(Refusal::Password);
    }
    let is_odd = url.chars().any(char::is_whitespace) || user.starts_with('-') || host.starts_with('-') || host.contains('/');
    if is_odd || host.is_empty() || path.trim_matches('/').is_empty() || !is_plain(url) { Err(Refusal::Form) } else { Ok(url.into()) }
}

/// The name that the folder gets.
pub fn name_of(address: &str) -> String {
    let path = address.split(['?', '#']).next().unwrap_or(address).trim_end_matches('/');
    let name = path.rsplit(['/', ':']).next().unwrap_or("");
    let name = name.strip_suffix(".git").unwrap_or(name);
    if matches!(name, "" | "." | "..") { String::new() } else { name.into() }
}

/// Whether what was copied is surely meant for this, and not only the address of some page.
pub fn is_likely(text: &str) -> bool {
    let Ok(url) = address(text) else { return false };
    let Some(rest) = url.strip_prefix("https://") else { return true };
    let mut parts = rest.trim_end_matches('/').split('/');
    let is_known = parts.next().is_some_and(|host| ["github.com", "gitlab.com", "bitbucket.org", "codeberg.org"].contains(&host));
    rest.ends_with(".git") || is_known && parts.count() == 2
}

/// Runs outside of every repository, so nobody's settings but those of the user count.
fn call<'a>(nowhere: &'a Repository, arguments: &[&OsStr]) -> Call<'a> {
    Call::new(nowhere, Path::new("/"), Access::Change, arguments).env("GIT_ALLOW_PROTOCOL", ALLOWED)
}

fn nowhere(git: Git) -> Repository {
    let root = || Path::new("/").to_path_buf();
    Repository::new(Place { root: root(), own: root(), common: root() }, git, Trusted::default())
}

/// Into a new folder. When it does not work out, that folder goes away again and nothing else.
pub fn clone(git: Git, address: &str, folder: &Path, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<()> {
    std::fs::create_dir(folder)?;
    let nowhere = nowhere(git);
    let arguments = ["clone", "--progress", "--no-recurse-submodules", "--", address].map(OsStr::new);
    let answer = call(&nowhere, &[arguments.as_slice(), &[folder.as_os_str()]].concat()).cancel(cancel).on_progress(progress).run_unchecked();
    let result = answer.and_then(|answer| {
        if answer.code == 0 {
            return Ok(());
        }
        answer.log("clone");
        Err(answer.problem())
    });
    if result.is_err() {
        let _ = files::delete(folder, &Cancel::default());
    }
    result
}

/// Begins a repository in a folder with or without files. They stay as they are.
pub fn create(git: Git, folder: &Path) -> Result<()> {
    if let Some(place) = find(folder) {
        return Err(Problem::Git(Reason::Refused, place.root.display().to_string()));
    }
    let nowhere = nowhere(git);
    let arguments = ["-c", "init.defaultBranch=main", "init", "--quiet", "--"].map(OsStr::new);
    let answer = call(&nowhere, &[arguments.as_slice(), &[folder.as_os_str()]].concat()).run_unchecked()?;
    if answer.code == 0 {
        return Ok(());
    }
    answer.log("init");
    Err(answer.problem())
}

impl Repository {
    /// Whether other repositories belong into this one that are not here yet.
    pub fn wants_submodules(&self) -> bool {
        self.place.root.join(".gitmodules").is_file()
    }

    /// Whether this Git had a known hole in bringing them. The system may have mended it without a new number.
    pub fn is_safe_for_submodules(&self) -> bool {
        self.git.version >= SAFE_SUBMODULES
    }

    pub fn get_submodules(&self, cancel: &Cancel, progress: &mut dyn FnMut(Progress)) -> Result<()> {
        let call = self.act(["submodule", "update", "--init", "--recursive", "--progress"]).env("GIT_ALLOW_PROTOCOL", ALLOWED);
        call.not_literal().cancel(cancel).on_progress(progress).run().map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_addresses_of_servers() {
        for good in ["https://github.com/a/b.git", "https://me@example.com/b", "ssh://git@host:22/a/b", "git@github.com:a/b.git"] {
            assert_eq!(address(good).as_deref(), Ok(good));
        }
        assert_eq!(address(" git clone https://github.com/a/b \n").as_deref(), Ok("https://github.com/a/b"));
        for bad in [
            "",
            "ext::sh -c touch",
            "--upload-pack=x",
            "-u",
            "file:///etc",
            "/tmp/x",
            "http://a/b",
            "git://a/b",
            "https://a",
            "https://-x/b",
            "me@-oProxy:b",
            "a:b",
            "https://a/b c",
            "fd::17/foo",
            "https://a/x::y",
            "@h:x",
        ] {
            assert_eq!(address(bad), Err(Refusal::Form), "{bad}");
        }
        assert_eq!(address("https://me:secret@example.com/b"), Err(Refusal::Password));
        assert_eq!(address(&format!("https://ghp_{}@github.com/a/b", "a1B2".repeat(9))), Err(Refusal::Password));
        assert_eq!(["https://github.com/a/b.git/", "git@h:b.git", "https://h/a/.."].map(name_of), ["b", "b", ""]);
        assert!(is_likely("https://github.com/a/b") && is_likely("git@h:b") && !is_likely("https://github.com/a/b/issues") && !is_likely("https://example.com/a/b"));
    }
}
