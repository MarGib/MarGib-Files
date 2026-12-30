> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for Ubuntu

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation](../docs/installation.md#ubuntu), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

The Ubuntu version of MarGib Files, written in Rust with GTK 4. It needs Ubuntu 24.04 or newer on a 64-bit Intel or AMD computer.

![MarGib Files on Ubuntu](screenshots/01-dual-pane.png)

With a Git repository in the left panel, and the history in the Git window:

| | |
|---|---|
| ![A folder of a Git repository on Ubuntu](screenshots/29-git-folder.png)<br>Branch and changed files in the panel | ![History with a graph of the branches on Ubuntu](screenshots/31-git-history.png)<br>History with a graph of the branches |
| ![Two versions of a file side by side on Ubuntu](screenshots/33-git-compare.png)<br>Two versions side by side | ![A merge with a conflict on Ubuntu](screenshots/32-git-conflict.png)<br>A merge stopped by a conflict |

## Installing

Install the package in the terminal, which also brings everything the player and the servers need:

```sh
sudo apt install ./MarGibFiles-Ubuntu-amd64.deb
```

New versions are found by the program itself and installed with one click, without a password.

## Building

It needs Ubuntu 24.04 or newer. The Rust compiler in Ubuntu 24.04 is too old, so take the current one from [rustup.rs](https://rustup.rs).

```sh
sudo apt install build-essential pkg-config libgtk-4-dev libssl-dev libpoppler-glib-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libsoup-3.0-dev \
  zlib1g-dev libbz2-dev liblzma-dev libzstd-dev curl patch
cd linux
cargo test
cargo run --release
```

`packaging/build-deb.sh` and the tests of archives also build a small helper from `shared/archives`. The first time it fetches the source of libarchive from GitHub and checks its sum. The tests of Git need `git`; those of websites run only where `openssh-server` is installed.

## What is where

| Folder | Contents |
| --- | --- |
| `src/core` | Everything that works on files and knows nothing about windows |
| `src/ui` | Windows, panels, menus |
| `Languages` | Texts of the program in thirteen languages |
| `packaging` | The `.deb` package: `packaging/build-deb.sh` builds it |
| `tests` | Checks of the work on files, of the languages and of the contrast in every theme |

## License

GPL-3.0, like the whole project. See [LICENSE](../LICENSE).
