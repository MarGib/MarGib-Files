<div align="center">

<img src="docs/images/icon.png" width="112" alt="MarGib Files icon">

# MarGib Files

**A small, fast, free dual-pane file manager for macOS and Windows.**<br>
Written natively for each system, with no bundled libraries.

**English** · [Polski](README.pl.md)

[![Latest version](https://img.shields.io/github/v/release/MarGib/MarGib-Files?label=version&color=2563EB)](https://github.com/MarGib/MarGib-Files/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111827?logo=apple)
![Windows 10 and 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-16A34A)](LICENSE)
[![macOS build](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml/badge.svg)](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml)

[**Download**](#download) · [**User guide**](docs/guide.md) · [**Shortcuts**](docs/shortcuts.md) · [**Questions**](docs/faq.md) · [**Changes**](CHANGELOG.md)

<img src="macos/screenshots/preview.gif" width="900" alt="MarGib Files on macOS: two panels, filtering, preview and transfers">

</div>

## Download

| System | File | Size | Installation |
|---|---|---|---|
| **macOS 13 or newer**<br>Apple Silicon and Intel | [**⬇ MarGibFiles-macOS.dmg**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg) | about 2 MB | Drag to Applications, then [allow the first launch](docs/installation.md#macos) |
| **Windows 10 or 11** | [**⬇ MarGibFiles.exe**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe) | about 0.4 MB | None, [one portable file](docs/installation.md#windows) |

> [!IMPORTANT]
> The app is free and carries no paid Apple or Microsoft signature, so both systems warn you once. On a Mac: open the app, close the message, then choose **System Settings → Privacy & Security → Open Anyway**. [Step by step](docs/installation.md)

## Why MarGib Files

- **Everything next to each other.** Source on the left, target on the right. One key copies, one key moves.
- **Fast.** On an Apple M5 a folder with 100,000 files opens in about 0.13 s, and filtering it takes 0.01 to 0.04 s. [How it was measured](macos/README.md#speed-and-size)
- **Small.** Both downloads together take less than 2.5 MB, because each version uses what its system already contains.
- **Careful with your files.** Undo, a side-by-side view of conflicts, replaced files in the Trash or Recycle Bin.
- **Private.** No account, no ads, no telemetry. The app connects only to servers that you enter yourself, and to GitHub to look for a new version.
- **Open.** The complete source code is here, under GPL-3.0.

## What it can do

| | |
|---|---|
| **Panels** | Tabs, history, clickable path, bookmarks, sidebar with disks and places, instant filter, all files from subfolders in one list |
| **Transfers** | Background queue with speed, time left, pause and cancel. The computer stays awake until the copy is done |
| **Photos** | Originals from an iPhone, an Android phone or a camera on a Mac, from memory cards and USB disks on Windows. Interrupted copies continue |
| **Looking inside** | Quick Look, preview pane, text editor, audio and video player with subtitles |
| **Finding** | Search by name and by text inside files, duplicates, folder sizes |
| **Order** | Compare and synchronize folders, compare text files, rename many files with a live preview, color tags |
| **Archives and safety** | ZIP, AES-256 encryption, splitting and joining, SHA-256 and MD5 checksums, metadata and EXIF |
| **Network** | FTP and FTPS in a panel, SFTP, Windows shares (SMB) |
| **Help and updates** | A manual inside the app, opened with `F1`. New versions are found by themselves and installed when you click |
| **Your way** | Themes, keyboard shortcuts for everything common, your own commands, 10 languages |

The two versions are separate native programs, so some details differ. The [user guide](docs/guide.md) describes every function and marks what works only on one system.

## A closer look

### Transfers that tell you what happens

Speed, current file, files done and left, remaining time. Pause and continue whenever you like.

![Transfer queue](macos/screenshots/03-transfers.png)

### No guessing when a file already exists

Both files are shown side by side with date and size. Keep both, replace, replace only older ones, or skip.

<img src="macos/screenshots/12-conflict.png" width="620" alt="Conflict window">

### Photos from a phone, down to the last file

A loose cable or a locked phone only pauses the copy. It continues from the same place, checks the size of every file and lists what could not be copied, with the reason.

<img src="macos/screenshots/07-phone.png" width="620" alt="Photos from a phone">

### A player that finds the subtitles

On a Mac it plays MP4, MOV, MKV, WebM and some AVI files, resumes where you stopped and finds subtitles in the folder.

![Player](macos/screenshots/09-player.png)

### A manual that is always at hand

`F1` opens every function, button and shortcut, with pictures and a search field.

<img src="macos/screenshots/24-help.png" width="720" alt="MarGib Files Help">

<details>
<summary><b>More pictures: comparing, renaming, searching, themes</b></summary>

| | |
|---|---|
| ![Comparing folders](macos/screenshots/02-compare.png)<br>Comparing two folders | ![Renaming many files](macos/screenshots/05-multi-rename.png)<br>Renaming many files |
| ![Searching](macos/screenshots/10-search.png)<br>Searching by name and text | ![Synchronizing](macos/screenshots/11-sync.png)<br>Synchronizing folders |
| ![Light theme](macos/screenshots/04-light-preview.png)<br>Light theme with the preview pane | ![Themes](macos/screenshots/23-themes.png)<br>Themes |

</details>

### On Windows

![MarGib Files on Windows](windows/screenshots/preview.gif)

## First steps

| | macOS | Windows |
|---|---|---|
| Switch panels | `Tab` | `Tab` |
| Preview or play | `Space` | `Space` |
| Copy / move to the other panel | `F5` / `F6` | `F5` / `F6` |
| Filter the list | just type | just type |
| Search | `⇧⌘F` | `Ctrl+Shift+F` |
| New tab | `⌘T` | `Ctrl+T` |
| Undo | `⌘Z` | `Ctrl+Z` |
| Help | `F1` or `⌘?` | `F1` |

On most Macs the F keys need `fn`. [All shortcuts](docs/shortcuts.md)

## Documentation

| Document | Contents |
|---|---|
| [Installation](docs/installation.md) | First launch, folder access, updating, removing |
| [User guide](docs/guide.md) | Every function, step by step |
| [Keyboard shortcuts](docs/shortcuts.md) | Both systems side by side |
| [Questions and problems](docs/faq.md) | What to do when something does not work |
| [Changes](CHANGELOG.md) | What is new in each version |
| Technical notes | [macOS](macos/README.md), [Windows](windows/README.md): building, code, limits |

## Languages

English, Polish, German, French, Italian, Spanish, Dutch, Portuguese (Brazil), Czech and Ukrainian.

The macOS version is complete in all ten, including its manual. The Windows version is complete in English; most of it is also in Polish. In German, French, Italian and Spanish it has the menus, sidebar, main buttons and columns, and in the other four the main buttons and columns. [How to add or correct a translation](CONTRIBUTING.md#translations)

## Report a problem or an idea

[Open a report](https://github.com/MarGib/MarGib-Files/issues/new/choose) in English or Polish. A short description and the version of your system are enough to start.

## More apps

[MacOS_app](https://github.com/MarGib/MacOS_app) and [Windows_app](https://github.com/MarGib/Windows_app) collect my other free tools.

## Author and license

**Mariusz Gibki (MarGib)** · [GitHub](https://github.com/MarGib) · [Blog](https://margib.blogspot.com) · [LinkedIn](https://www.linkedin.com/in/mariuszgibki)

MarGib Files is free software under the [GNU GPL v3.0](LICENSE). You may use, study, share and change it; changed versions that you publish must stay open under the same license.
