//! Installs a new version of MarGib Files without a password. The system runs it as root, and any program of the user may
//! ask for that, so it trusts nothing it is given: it installs only a package that the author signed, of this program, for
//! this kind of computer, and newer than the installed one. There is no way to turn any of these checks off.
//!
//! It gets two paths: the package and its signature.

#[path = "core/signature.rs"]
#[allow(dead_code)]
mod signature;

use rustix::fs::{FlockOperation, Mode, OFlags};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

const PACKAGE: &str = "margib-files";
const LARGEST_PACKAGE: u64 = 100 << 20;
const LARGEST_SIGNATURE: u64 = 1 << 10;

/// Each has its own exit status, see `main`; the program knows them.
enum Refusal {
    WrongCall,
    /// One answer for everything before the signature is right, or it would tell what files of others hold
    NotFromTheAuthor,
    NotNewer,
    /// Something else is being installed; the program waits for its end and asks again
    Busy,
    Failed(String),
}

/// A folder that only root can read, removed at the end.
struct Folder(PathBuf);

impl Folder {
    fn new() -> std::io::Result<Folder> {
        use std::os::unix::fs::DirBuilderExt;
        // Root alone writes in /var/cache, so nobody can put a link there first. What is there is left from a power cut.
        let path = PathBuf::from("/var/cache/margib-files");
        if path.symlink_metadata().is_ok() {
            std::fs::remove_dir_all(&path)?;
        }
        std::fs::DirBuilder::new().mode(0o700).create(&path)?;
        Ok(Folder(path))
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// The whole of an ordinary file. Links and devices are not opened, and a large file is not read.
fn read(path: &Path, largest: u64) -> Option<Vec<u8>> {
    let flags = OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY | OFlags::CLOEXEC;
    let file = File::from(rustix::fs::open(path, flags, Mode::empty()).ok()?);
    if !path.is_absolute() || !file.metadata().ok()?.is_file() {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(largest + 1).read_to_end(&mut bytes).ok()?;
    (!bytes.is_empty() && bytes.len() as u64 <= largest).then_some(bytes)
}

/// A program of the system with nothing from the surroundings of the caller.
fn system(program: &str) -> Command {
    let mut command = Command::new(program);
    command.env_clear().env("PATH", "/usr/sbin:/usr/bin:/sbin:/bin").env("LC_ALL", "C.UTF-8").env("HOME", "/root").current_dir("/").stdin(Stdio::null());
    command
}

fn answer(command: &mut Command) -> Option<String> {
    let output = command.stderr(Stdio::null()).output().ok().filter(|o| o.status.success())?;
    Some(String::from_utf8(output.stdout).ok()?.trim().to_string())
}

fn install(package: &Path, signature: &Path) -> Result<(), Refusal> {
    // What is checked is what gets written and installed, so a change of the first file in the meantime does nothing
    let (package, signature) = read(package, LARGEST_PACKAGE).zip(read(signature, LARGEST_SIGNATURE)).ok_or(Refusal::NotFromTheAuthor)?;
    if !signature::is_signed(&package, &signature) {
        return Err(Refusal::NotFromTheAuthor);
    }

    let failed = |e: std::io::Error| Refusal::Failed(e.to_string());
    let lock = rustix::fs::open("/run/margib-files.lock", OFlags::RDWR | OFlags::CREATE | OFlags::NOFOLLOW | OFlags::CLOEXEC, Mode::RUSR | Mode::WUSR);
    let lock = lock.map_err(|e| failed(e.into()))?;
    rustix::fs::flock(&lock, FlockOperation::NonBlockingLockExclusive).map_err(|_| Refusal::Busy)?;

    let folder = Folder::new().map_err(failed)?;
    let file = folder.0.join("margib-files.deb");
    File::create_new(&file).and_then(|mut f| f.write_all(&package).and_then(|()| f.sync_all())).map_err(failed)?;

    let field = |name: &str| answer(system("dpkg-deb").arg("--field").arg(&file).arg(name));
    let version = field("Version").filter(|v| !v.is_empty() && !v.starts_with('-')).ok_or(Refusal::NotFromTheAuthor)?;
    let own = answer(system("dpkg").arg("--print-architecture"));
    if field("Package").as_deref() != Some(PACKAGE) || own.is_none() || field("Architecture") != own {
        return Err(Refusal::NotFromTheAuthor);
    }
    let installed = answer(system("dpkg-query").args(["--show", "--showformat=${Version}", PACKAGE])).ok_or(Refusal::NotNewer)?;
    if !system("dpkg").args(["--compare-versions", &version, "gt", &installed]).status().is_ok_and(|s| s.success()) {
        return Err(Refusal::NotNewer);
    }

    // New libraries may come along, but nothing is taken away
    let options = ["-y", "-q", "--no-remove", "-o", "DPkg::Lock::Timeout=5", "-o", "Dpkg::Options::=--force-confdef", "-o", "Dpkg::Options::=--force-confold"];
    let output = system("apt-get").env("DEBIAN_FRONTEND", "noninteractive").arg("install").args(options).arg(&file).output().map_err(failed)?;
    if output.status.success() {
        return Ok(());
    }
    let errors = String::from_utf8_lossy(&output.stderr);
    // The words of apt and dpkg, which `system` keeps in English
    if ["is another process using it?", "Could not get lock ", "lock was locked by another process"].iter().any(|words| errors.contains(words)) {
        return Err(Refusal::Busy);
    }
    Err(Refusal::Failed(errors.lines().filter_map(|l| l.strip_prefix("E: ")).take(3).collect::<Vec<_>>().join("\n")))
}

fn main() -> ExitCode {
    // The work goes on when the window that asked for it closes
    let _ = rustix::process::setsid();
    rustix::process::umask(Mode::from_raw_mode(0o022));
    let paths: Vec<PathBuf> = std::env::args_os().skip(1).map(PathBuf::from).collect();
    let result = match &paths[..] {
        [package, signature] if rustix::process::geteuid().is_root() => install(package, signature),
        _ => Err(Refusal::WrongCall),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(refusal) => ExitCode::from(match refusal {
            Refusal::Failed(why) => {
                let _ = writeln!(std::io::stderr(), "{why}");
                5
            }
            Refusal::WrongCall => 1,
            Refusal::NotFromTheAuthor => 2,
            Refusal::NotNewer => 3,
            Refusal::Busy => 4,
        }),
    }
}
