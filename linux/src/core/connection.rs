//! Whether a server still answers, and what to do when it went silent.

use crate::Error;
use crate::disks::{is_attached, server_of};
use crate::sites::address_of;
use crate::text::t;
use gtk::gio;
use gtk::gio::prelude::*;
use gtk::glib;
use rustix::io::Errno;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Contact {
    Here,
    /// Attached, but nothing comes back: the computer slept or changed its network
    Silent,
    Gone,
}

/// How long a server may think about a simple question
const PATIENCE: Duration = Duration::from_secs(10);

/// The server that would have to be connected again to reach the path. Phones are none.
pub fn server_with(path: &Path) -> Option<PathBuf> {
    server_of(path).filter(|s| address_of(s).is_some())
}

/// Asks the server something simple. Waits at most ten seconds.
pub fn contact(server: &Path) -> Contact {
    let Some(address) = address_of(server).filter(|_| is_attached(server)) else { return Contact::Gone };
    let (cancel, (sender, receiver)) = (gio::Cancellable::new(), mpsc::channel());
    let own = cancel.clone();
    std::thread::spawn(move || {
        use gio::IOErrorEnum::*;
        const AWAY: [gio::IOErrorEnum; 8] = [NotMounted, TimedOut, ConnectionRefused, HostUnreachable, NetworkUnreachable, HostNotFound, NotConnected, Closed];
        let answer = gio::File::for_uri(&format!("{address}/")).query_info("time::modified", gio::FileQueryInfoFlags::NOFOLLOW_SYMLINKS, Some(&own));
        // A refusal is an answer as well
        let _ = sender.send(!answer.is_err_and(|e| AWAY.iter().any(|kind| e.matches(*kind))));
    });
    match receiver.recv_timeout(PATIENCE) {
        Ok(true) => Contact::Here,
        Ok(false) => Contact::Gone,
        Err(_) => {
            cancel.cancel();
            Contact::Silent
        }
    }
}

/// FTP servers say only that something failed. The one that still answers did not want to do it. May wait as long as [`contact`].
pub fn reason(path: &Path, why: Error) -> Error {
    let is_vague = matches!(&why, Error::Io(e) if Errno::from_io_error(e) == Some(Errno::IO));
    let server = is_vague.then(|| server_with(path)).flatten().filter(|s| address_of(s).is_some_and(|a| a.starts_with("ftp")));
    match server {
        Some(server) if contact(&server) == Contact::Here => {
            std::io::Error::new(std::io::ErrorKind::PermissionDenied, t("The server refused. You probably have no permission to change files there.")).into()
        }
        _ => why,
    }
}

/// Detaches a silent server, so that everything that waits for it gets an error and can go on.
/// Only SFTP needs it: it has one connection, and nobody else would notice that it is dead.
pub fn cut(server: &Path) {
    let Some(address) = address_of(server).filter(|a| a.starts_with("sftp:")) else { return };
    let context = glib::MainContext::new();
    let _ = context.with_thread_default(|| {
        context.block_on(async {
            let Ok(mount) = gio::File::for_uri(&address).find_enclosing_mount(gio::Cancellable::NONE) else { return };
            let done = mount.unmount_with_operation_future(gio::MountUnmountFlags::FORCE, None::<&gio::MountOperation>);
            let _ = glib::future_with_timeout(PATIENCE, done).await;
        })
    });
}
