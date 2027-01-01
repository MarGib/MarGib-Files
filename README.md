<div align="center">

<img src="docs/images/icon.png" width="112" alt="MarGib Files icon">

# MarGib Files

**A small, fast, free dual-pane file manager for macOS, Windows and Ubuntu.**<br>
Written natively for each system.

**English** · [Polski](README.pl.md)

[![Latest version](https://img.shields.io/github/v/release/MarGib/MarGib-Files?label=version&color=2563EB)](https://github.com/MarGib/MarGib-Files/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111827?logo=apple)
![Windows 10 and 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)
![Ubuntu 24.04+](https://img.shields.io/badge/Ubuntu-24.04%2B-C2410C?logo=ubuntu&logoColor=white)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-16A34A)](LICENSE)
[![macOS build](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml)

[**Download**](#download) · [**User guide**](docs/guide.md) · [**Shortcuts**](docs/shortcuts.md) · [**Questions**](docs/faq.md) · [**Changes**](CHANGELOG.md)

<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg"><img src="docs/images/download-macos.svg" height="56" alt="Download for macOS"></a>
&nbsp;
<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe"><img src="docs/images/download-windows.svg" height="56" alt="Download for Windows"></a>
&nbsp;
<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb"><img src="docs/images/download-ubuntu.svg" height="56" alt="Download for Ubuntu"></a>

<img src="macos/screenshots/preview.gif" width="900" alt="MarGib Files on macOS: two panels, filtering, preview and transfers">

</div>

## Download

| System | File | Installation |
|---|---|---|
| **macOS 13 or newer**<br>Apple Silicon and Intel | [**MarGibFiles-macOS.dmg**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg)<br>6.1 MB | Drag to Applications, then [allow the first launch](docs/installation.md#macos) |
| **Windows 10 or 11** | [**MarGibFiles.exe**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe)<br>4.5 MB | None, [one portable file](docs/installation.md#windows) |
| **Ubuntu 24.04 or newer**<br>64-bit Intel and AMD | [**MarGibFiles-Ubuntu-amd64.deb**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb)<br>4.0 MB | `sudo apt install ./MarGibFiles-Ubuntu-amd64.deb`, [step by step](docs/installation.md#ubuntu) |

> [!IMPORTANT]
> The app is free and carries no paid Apple or Microsoft signature, so macOS and Windows warn you at first. On a Mac you allow the downloaded file and then the app: click **Done** in the message, then **System Settings → Privacy & Security → Open Anyway**. [Step by step](docs/installation.md)

## Why I built it

I use macOS, Windows and Linux, and on each of them I had to work with files in a different way: another program, another look, other shortcuts to remember. A function I liked in one file manager was missing in the next, so I kept installing extra programs, and the better functions often cost extra.

On the Mac I liked how the space bar shows a file at once. Windows and Ubuntu do not have that out of the box. There are many file managers, but I did not find one that had everything I needed.

Then comes the day to tidy up. Files are spread over many computers with different systems, and among them are hundreds of videos from a phone, with names that say nothing. I wanted to look into each one with the space bar, close it, give it a proper name and go on, usually without another player, and in the same way on every computer.

That is why I built MarGib Files. It looks and works alike on all three systems, with the same main shortcuts: `F5` copies, `Space` shows a file, and where the Mac has `⌘`, the others usually have `Ctrl`. If you know it on one computer, you can sit down at any other and know what to do. On Windows you do not even install it, you just run one file. And it is free, for everyone.

*Mariusz Gibki*

## How it was made

**I made MarGib Files together with AI, and I say so openly.** I could have written it myself, but as a father of two I would hardly have found the time, let alone to write it three times: in Objective-C for the Mac, in C# for Windows and in Rust for Ubuntu. With [Claude Code](https://claude.com/product/claude-code) the idea became an app that you can touch, test and change. The first Windows version was made with Gemini.

| My part | Claude's part |
|---|---|
| The idea, the requirements and the decisions | Suggestions, and a warning when something could be done better |
| Which systems, which functions, how they look | Code for three systems |
| Trying the versions on my own computers and sending back what is weak | Writing and running tests, finding the causes of faults and fixing them |
| Responsibility for what reaches you | Descriptions and translations |

The tool makes mistakes, and so do I. That is why every version goes through automatic tests and trials on real computers. They found faults, serious ones too, before and after a release, and the [list of changes](CHANGELOG.md) names them. AI can do the work, but it cannot know for me whether the work is good.

> “AI multiplies what you bring to it. An expert's knowledge, a hundredfold. A novice's mistakes, a hundredfold too, except that the novice will be delighted with them.”
>
> *Mariusz Gibki*

[The whole story](https://files.margib.smallhost.pl/en/story/)

<sub>MarGib Files is an independent project. Anthropic and Google did not make it, do not sponsor it and are not affiliated with it. Claude and Claude Code are names of Anthropic, Gemini is a name of Google.</sub>

## Why MarGib Files

- **Everything next to each other.** Source on the left, target on the right. One key copies, one key moves.
- **Fast.** A folder with 20,000 files opens in 10 ms on a Mac and in 65 ms on Windows. [How it was measured](#speed)
- **Small.** All three downloads together take less than 15 MB, because each version uses what its system already contains.
- **Careful with your files.** A copy gets its final name only when it is complete. Replaced files go to the Trash or Recycle Bin, and undo brings them back.
- **Private.** No account, no ads, no telemetry. The app connects only to servers that you enter yourself, to the server of a Git repository when you click, and to the places that you choose for new versions.
- **Open.** The complete source code is here, under GPL-3.0.

**The same on Windows:**

![MarGib Files on Windows: two panels, filtering, comparing, renaming, videos, music, text editor and themes](windows/screenshots/preview.gif)

**And on Ubuntu:**

![MarGib Files on Ubuntu: two panels, filtering, comparing, copying, videos, music, text editor and themes](linux/screenshots/preview.gif)

## What it can do

| Area | What you get |
|---|---|
| **Panels** | Tabs, history, clickable path, bookmarks, any place by a few letters, sidebar with places, clouds, phones, servers and disks, instant filter, all files from subfolders in one list |
| **Transfers** | Background queue with speed, time left, pause and cancel. The computer stays awake until the copy is done |
| **Photos** | Originals from an iPhone, an Android phone or a camera over the cable, or from a memory card. Every copy is verified, and interrupted ones continue. A phone also opens in a panel like a disk. Look, rename and sort a whole folder in one window |
| **Books** | A reader for EPUB, MOBI and AZW3: pages or an open book with turning leaves, six colors of the page, contents, bookmarks, search, your place remembered |
| **Looking inside** | Quick Look for pictures, PDF and text, preview pane, audio and video player with subtitles |
| **Text and code** | Line numbers and syntax colors for 29 languages, find and replace, tidying, JSON and XML, encodings, files up to 50 MB |
| **Finding** | Search by name and by text inside files, duplicates, folder sizes |
| **Order** | Compare and synchronize folders, with a check of all subfolders, compare text files side by side, rename many files with a live preview, color tags |
| **Archives** | ZIP, 7Z, RAR, TAR, ISO and more open like folders. A ZIP can be changed inside. Packing to ZIP, 7Z and TAR, with a password for ZIP and 7Z |
| **Safety** | AES-256 encryption shared by all three systems, splitting and joining, SHA-256 and MD5 checksums, metadata and EXIF |
| **Network** | SFTP, FTP and FTPS servers open in a panel like a folder: copy, move, rename, edit, search and synchronize. Windows shares (SMB) |
| **Websites** | Compare a folder with its server, see every difference, send what you tick, and put an earlier version back |
| **Clouds and backups** | Google Drive, OneDrive, Dropbox, MEGA, pCloud, Nextcloud and other clouds of your computer in the sidebar. Backups of chosen folders into them, with a preview, earlier versions and a password if you want one |
| **Sharing** | A copy of a photo without its place and camera data, small enough to send. You send it yourself |
| **Git** | Branch and changes in the panel, a window for commits, history with a graph, comparing, merging and conflicts, undo, cloning. Nothing of it shows outside of repositories |
| **Help and updates** | A manual inside the app, opened with `F1`. New versions are found by themselves and installed when you click |
| **Your way** | Fifteen themes, keyboard shortcuts for everything common, your own commands, 13 languages |

The three versions are separate native programs with the same menus and functions. The few differences are marked in the [user guide](docs/guide.md).

## A closer look

### Read books where they are

Press `Space` on an EPUB, MOBI or AZW3 book and read. The pages lie one under another as in a PDF, and the key `K` makes an open book of them, with leaves that you turn with the mouse. `C` changes the color of the page: white, paper, sepia, green, evening and night, whatever theme the app has. Bookmarks, contents and search are there, and every book opens where you stopped. **New in 3.7.0, on all systems; the film shows macOS, the pictures Ubuntu.** [More in the guide](docs/guide.md#reading-books-and-pdf-files)

![A book on macOS: pages, an open book, a leaf turned with the mouse and the colors of the page](macos/screenshots/reader.gif)

| | |
|---|---|
| ![Pages of a book one under another, with the covers of the other books](linux/screenshots/34-book-pages.png)<br>Pages one under another, other books beside them | ![A book in the color Evening and the six colors of the page](linux/screenshots/38-book-colors.png)<br>Six colors of the page, here Evening |

### Transfers that tell you what happens

Speed, current file, files done and left, remaining time. Pause and continue whenever you like. **On all systems; the picture shows Windows.**

![Transfer queue on Windows](windows/screenshots/03-transfers.png)

### A server like any other folder

Open an SFTP, FTP or FTPS server in a panel and use the same keys as on a disk. `F4` edits a file on the server in place, and the app asks before it overwrites a change made by somebody else. **On all systems; the picture shows macOS.**

![A server open in a panel on macOS](macos/screenshots/28-server-panel.png)

### All your clouds in one place

Google Drive, OneDrive, Dropbox, **MEGA**, **pCloud**, Nextcloud, ownCloud and, on the Mac, iCloud Drive stand in the sidebar next to your disks. Copy between two clouds as between two folders, or let the app keep a backup of chosen folders in one or several of them: with a preview, earlier versions and a password if you want one. The app needs no sign-in, because it works on the folders of the programs that you already have. **On all systems.** [More in the guide](docs/guide.md#11-clouds)

### Git where your files are

In a repository the branch stands next to the path, and changed files carry a sign. The Git window commits, shows the history as a graph and solves conflicts, with an undo for the last operation. It uses the Git of your system and never asks for a password. **On all systems; the picture shows macOS.** [More in the guide](docs/guide.md#26-git-and-github)

![History with a graph of the branches in the Git window on macOS](macos/screenshots/31-git-history.png)

### No guessing when a file already exists

Both files are shown side by side with date and size. Keep both, replace, replace only older ones, or skip. One window covers all of them. **On all systems.**

<img src="macos/screenshots/12-conflict.png" width="620" alt="Conflict window on macOS">

### Photos from a phone, down to the last file

A loose cable, a closed program or a power cut only pauses the copy: it goes on in the middle of the same file. Every copy is read again from the disk and compared with what the phone sent, and a report lists what could not be copied, with the reason. Nothing on the phone is deleted. **On all systems;** tested with a real Android phone on Windows, and with simulated phones on macOS and Ubuntu so far.

<img src="windows/screenshots/07-phone.png" width="520" alt="Photos from a phone on Windows">

### A player that finds the subtitles

It resumes where you stopped and loads subtitles that lie next to the video. It also reads subtitles and sound tracks from inside MKV and MP4 files. **On all systems.**

![Player on macOS](macos/screenshots/09-player.png)

### Text and code, read or edited in one window

`Space` shows a file with line numbers and syntax colors, `F4` starts editing in the same place. Search counts and marks every match, and one click sorts lines or formats JSON and XML. **On all systems.**

![Text editor on Windows](windows/screenshots/14-editor.png)

### A manual that is always at hand

`F1` opens every function, button and shortcut, with a search field, in thirteen languages. **On all systems.**

<img src="windows/screenshots/24-help.png" width="720" alt="MarGib Files Help on Windows">

### Fifteen themes, from Sakura to Matrix

Seven light, seven dark and one in between, or simply the look of your system. Every window takes the colors of the theme, and the contrast of text is at least 4.5 : 1 in every one of them. **On all systems.**

![Themes on macOS](macos/screenshots/23-themes.png)

<details>
<summary><b>More pictures: the systems side by side</b></summary>

| macOS | Windows |
|---|---|
| ![Two panels on macOS](macos/screenshots/01-dual-pane.png)<br>Two panels | ![Two panels on Windows](windows/screenshots/01-dual-pane.png)<br>Two panels |
| ![Comparing folders on macOS](macos/screenshots/02-compare.png)<br>Comparing two folders | ![Comparing folders on Windows](windows/screenshots/02-compare.png)<br>Comparing two folders |
| ![Light theme on macOS](macos/screenshots/04-light-preview.png)<br>Light theme with the preview pane | ![Light theme on Windows](windows/screenshots/04-light-preview.png)<br>Light theme with the preview pane |
| ![Renaming on macOS](macos/screenshots/05-multi-rename.png)<br>Renaming many files | ![Renaming on Windows](windows/screenshots/05-multi-rename.png)<br>Renaming many files |
| ![Searching on macOS](macos/screenshots/10-search.png)<br>Searching by name and text | ![Searching on Windows](windows/screenshots/10-search.png)<br>Searching by name and text |
| ![Synchronizing on macOS](macos/screenshots/11-sync.png)<br>Synchronizing folders | ![Synchronizing on Windows](windows/screenshots/11-sync.png)<br>Synchronizing folders |

| Ubuntu | |
|---|---|
| ![Comparing folders on Ubuntu](linux/screenshots/02-compare.png)<br>Comparing two folders | ![Light theme on Ubuntu](linux/screenshots/04-light-preview.png)<br>Light theme with the preview pane |
| ![Renaming on Ubuntu](linux/screenshots/05-multi-rename.png)<br>Renaming many files | ![Searching on Ubuntu](linux/screenshots/10-search.png)<br>Searching by name and text |
| ![Synchronizing on Ubuntu](linux/screenshots/11-sync.png)<br>Synchronizing folders | ![Text editor on Ubuntu](linux/screenshots/14-editor.png)<br>Text and code |
| ![Player on Ubuntu](linux/screenshots/09-player.png)<br>Player with subtitles | ![Music on Ubuntu](linux/screenshots/26-sound.png)<br>Music with moving bars |
| ![A folder of a Git repository on Ubuntu](linux/screenshots/29-git-folder.png)<br>A Git repository in the panel | ![Changes in the Git window on Ubuntu](linux/screenshots/30-git-changes.png)<br>Changes and commit |

</details>

## Speed

Median time from the command to the finished list.

| | macOS | Windows |
|---|---|---|
| Start of the app | 0.26 s | 1.1 s |
| Folder with 300 files (Windows: 120) | 9 ms | 9 ms |
| Folder with 20,000 files | 10 ms | 65 ms |

The Mac has an Apple M5. The two computers differ, so the columns do not compare the systems. [More about the Mac](macos/README.md#speed-and-size), [more about Windows](windows/README.md#speed)

## First steps

| | macOS | Windows and Ubuntu |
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
| [Keyboard shortcuts](docs/shortcuts.md) | All systems side by side |
| [Questions and problems](docs/faq.md) | What to do when something does not work |
| [Changes](CHANGELOG.md) | What is new in each version |
| [Manuals as PDF](https://files.margib.smallhost.pl/en/) | With pictures, for each system, in 13 languages, on the page of the app |
| Technical notes | [macOS](macos/README.md), [Windows](windows/README.md), [Ubuntu](linux/README.md): building, code, limits |

## Languages

English, Polish, German, French, Italian, Spanish, Dutch, Portuguese (Brazil), Czech, Ukrainian, Japanese, Chinese (Simplified) and Korean.

All versions are complete in all thirteen, including the manual. The Japanese, Chinese and Korean texts have not been read by a native speaker yet, so corrections are very welcome. [How to add or correct a translation](CONTRIBUTING.md#translations)

## Report a problem or an idea

[Open a report](https://github.com/MarGib/MarGib-Files/issues/new/choose) in English or Polish. A short description and the version of your system are enough to start.

## More apps

[MacOS_app](https://github.com/MarGib/MacOS_app) and [Windows_app](https://github.com/MarGib/Windows_app) collect my other free tools.

## Author and license

**Mariusz Gibki (MarGib)** · [GitHub](https://github.com/MarGib) · [Blog](https://margib.blogspot.com) · [LinkedIn](https://www.linkedin.com/in/mariuszgibki)

MarGib Files is free software under the [GNU GPL v3.0](LICENSE). You may use, study, share and change it; changed versions that you publish must stay open under the same license.
