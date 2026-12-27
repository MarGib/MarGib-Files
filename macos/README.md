> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for macOS

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation and first launch](../docs/installation.md#macos), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

![Two panels](screenshots/01-dual-pane.png)

## At a glance

| | |
|---|---|
| **System** | macOS 13 or newer, Apple Silicon and Intel in one file |
| **Built with** | Objective-C and AppKit, no bundled libraries |
| **Signature** | ad hoc, without an Apple Developer account and not notarized, so [the first launch must be allowed](../docs/installation.md#first-launch) |
| **Accessibility** | follows the Human Interface Guidelines: text contrast of at least 4.5 : 1 in every theme, Return never confirms a permanent deletion, nothing is said by color alone, Increase Contrast and Reduce Motion are respected |
| **Updates** | from GitHub releases; the disk image must carry the author's signature (ECDSA P-256), and the two versions change places in one step |
| **Passwords** | never saved; they reach `curl` outside the command line, where another user of the Mac could read them |

## The code

| Folder | Contents |
|---|---|
| [`Sources/Core`](Sources/Core) | Reading folders, copying, history, archives, phones, films, FTP. No windows |
| [`Sources/UI`](Sources/UI) | Windows, panels, menus, themes, player, editor |
| [`Help`](Help) | The manual: a text per language and its pictures |
| [`Languages`](Languages) | One file per language and [the rules for translators](Languages/README.md) |
| [`Tests`](Tests) | Tests of the engine, windows and translations, sample files for pictures |
| [`Assets`](Assets) | Icon and the window of the disk image |

## Differences from the Windows version

| Windows | macOS |
|---|---|
| Drives | Volumes |
| Attributes R, H, S, A | R (read-only), H (hidden), L (link), X (executable) |
| Color labels kept by the app | Finder tags |
| PowerShell | Terminal |
| Plays what Windows can play | Plays what macOS can play, and MKV, WebM and simple AVI. DivX, Xvid and WMV open in another app |

FTP transfers handle files, not whole folders.

## Speed and size

Measured on an Apple M5 with macOS 27: the app opens its window in 0.45–0.5 s. A folder with 100 000 files opens in about 0.13 s (`ls -l` needs 0.7–1.0 s), sorting it takes 0.05 s, filtering 0.01–0.04 s and scrolling by a page 3 ms. 5000 small files are copied in about 0.5 s (`cp -Rp`: 1.1 s). `./build.sh speed` repeats these measurements. Showing transfers takes about 2% of one processor core. The disk image takes 1.9 MB, about half of it for the pictures of the manual.

## Build from source

Only the free Command Line Tools are needed (`xcode-select --install`), not Xcode.

```bash
./build.sh
```

The app appears in `build/`. `./build.sh test` runs the tests on throwaway folders. They also open every window in each complete language and report texts that do not fit.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
