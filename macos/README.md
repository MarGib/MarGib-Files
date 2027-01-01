> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for macOS

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation and first launch](../docs/installation.md#macos), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

![Two panels](screenshots/01-dual-pane.png)

## At a glance

| | |
|---|---|
| **System** | macOS 13 or newer, Apple Silicon and Intel in one file |
| **Built with** | Objective-C and AppKit. Only a small helper that opens archives and books uses libraries: libarchive, liblzma, Zstandard and libmobi |
| **Signature** | the author's own certificate, so macOS keeps the access to folders after an update; without an Apple Developer account and not notarized, so [the first launch must be allowed](../docs/installation.md#first-launch) |
| **Accessibility** | follows the Human Interface Guidelines: text contrast of at least 4.5 : 1 in every theme, Return never confirms a permanent deletion, nothing is said by color alone, Increase Contrast and Reduce Motion are respected |
| **Updates** | from the author’s server, GitHub or a server of your own; the disk image must carry the author's signature (ECDSA P-256), and the two versions change places in one step |
| **Books** | EPUB, MOBI and AZW3 are read in a separate process without access to the network; the app lays out the pages itself and Metal turns them |
| **Passwords** | saved in the Keychain, and only if you ask for it; they reach `curl` outside the command line, where another user of the Mac could read them |

## The code

| Folder | Contents |
|---|---|
| [`Sources/Core`](Sources/Core) | Reading folders, copying, history, archives, phones, videos, Git, servers, backups, the pages of books. No windows |
| [`Sources/UI`](Sources/UI) | Windows, panels, menus, themes, player, editor, book reader |
| [`Help`](Help) | The manual: a text per language and its pictures |
| [`Languages`](Languages) | One file per language and [the rules for translators](Languages/README.md) |
| [`Tests`](Tests) | Tests of the engine, windows and translations, sample files for pictures |
| [`../shared`](../shared) | The table of 29 languages for syntax colors, with examples, and the program that reads and makes archives and reads books. Shared with the other systems |
| [`Assets`](Assets) | Icon and the window of the disk image |

## Differences from the Windows version

| Windows | macOS |
|---|---|
| Drives | Volumes |
| Attributes R, H, S, A | R (read-only), H (hidden), L (link), X (executable) |
| Color tags kept by the app | Finder tags |
| Windows Terminal or PowerShell | Terminal |
| Plays what Windows can play | Plays what macOS can play, and MKV, WebM and simple AVI. DivX, Xvid and WMV open in another app |

Encrypted files are the same on both systems. [The format](../windows/Samples/README.md)

## Speed and size

Measured on an Apple M5 with macOS 27:

| | Median |
|---|---|
| Start, until the files show | 0.25 s |
| Enter a folder of 300 files | 9 ms |
| Enter a folder of 20,000 files | 10 ms |
| Back to a folder seen before | 6 ms |
| Change the tab | 16 ms |
| Leave a disk that does not answer | 24 ms |

A folder with 100,000 files that was not seen before opens in about 0.13 s (`ls -l` needs 0.7–1.0 s), sorting it takes 0.05 s, filtering 0.01–0.04 s and scrolling by a page 3 ms. 5000 small files are copied in about 0.5 s (`cp -Rp`: 1.1 s). `./build.sh speed` repeats these measurements. Showing transfers takes about 2% of one processor core. The disk image takes 6 MB, about a fifth of it for the pictures of the manual.

## Build from source

Only the free Command Line Tools are needed (`xcode-select --install`), not Xcode. The first build needs the internet: it fetches the sources of libarchive, xz, Zstandard and libmobi and checks their SHA-256 sums.

```bash
./build.sh
```

The app appears in `build/`. `./build.sh test` runs the tests on throwaway folders. They also open every window in each complete language and report texts that do not fit.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
