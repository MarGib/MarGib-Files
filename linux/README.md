# MarGib Files for Linux

The Ubuntu version of MarGib Files, written in Rust with GTK 4. It is being built on this branch and is not released yet.

## Building

It needs Ubuntu 24.04 or newer. The Rust compiler in Ubuntu 24.04 is too old, so take the current one from [rustup.rs](https://rustup.rs).

```sh
sudo apt install build-essential pkg-config libgtk-4-dev libssl-dev libpoppler-glib-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
cd linux
cargo test
cargo run --release
```

## What is where

| Folder | Contents |
| --- | --- |
| `src/core` | Everything that works on files and knows nothing about windows |
| `src/ui` | Windows, panels, menus |
| `Languages` | Texts of the program in ten languages |
| `tests` | Checks of the work on files, of the languages and of the contrast in every theme |

## License

GPL-3.0, like the whole project. See [LICENSE](../LICENSE).
