//! What Git needs from the system: its package, and `gh`, with which people log in to GitHub in the browser. Nothing here
//! starts by itself, and no password or token passes through this program.

use std::process::{Command, Stdio};

/// Where the code is typed. It is never taken from what a program says.
pub const DEVICE_PAGE: &str = "https://github.com/login/device";
/// For the terminal, when the window cannot do it
pub const LOGIN_COMMAND: &str = "gh auth login --hostname github.com --git-protocol https --web && gh auth setup-git --hostname github.com";
pub const LOGIN: [&str; 7] = ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web"];
pub const LET_GIT_USE_IT: [&str; 4] = ["auth", "setup-git", "--hostname", "github.com"];

/// Asks for the password of the administrator in a window of the system. Another installation may be under way.
pub fn install_command<'a>(packages: &[&'a str]) -> Vec<&'a str> {
    ["/usr/bin/pkexec", "/usr/bin/apt-get", "--option", "DPkg::Lock::Timeout=60", "install", "--yes"].iter().chain(packages).copied().collect()
}

/// How many bytes would be downloaded for a package, or nothing when the system does not know it.
pub fn download_size(package: &str) -> Option<u64> {
    let mut command = Command::new("/usr/bin/apt-get");
    command.args(["install", "--print-uris", "--yes", "--quiet=2", package]).env("LC_ALL", "C.UTF-8").current_dir("/").stdin(Stdio::null()).stderr(Stdio::null());
    let answer = command.output().ok().filter(|a| a.status.success())?;
    size_of(&String::from_utf8_lossy(&answer.stdout))
}

/// Each line has an address in quotes, the name of the file, its size and its sum.
pub fn size_of(list: &str) -> Option<u64> {
    let sizes: Vec<u64> = list.lines().filter(|l| l.starts_with('\'')).filter_map(|l| l.rsplit_once('\'')?.1.split_whitespace().nth(1)?.parse().ok()).collect();
    (!sizes.is_empty()).then(|| sizes.iter().sum())
}

/// The code of eight letters and digits that has to be typed on the page.
pub fn login_code(line: &str) -> Option<&str> {
    let is_part = |p: &str| p.len() == 4 && p.bytes().all(|b| b.is_ascii_digit() || b.is_ascii_uppercase());
    line.split(|c: char| !c.is_ascii_alphanumeric() && c != '-').find(|word| word.split_once('-').is_some_and(|(a, b)| is_part(a) && is_part(b)))
}
