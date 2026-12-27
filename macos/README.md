> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for macOS

**Download:** [MarGibFiles-macOS.dmg, ~770 KB](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg), one file for Apple Silicon and Intel

Requires macOS 13 or newer. No bundled libraries: only what macOS already contains.

![Two panels](screenshots/01-dual-pane.png)

## First launch

The app is free and has no paid Apple Developer signature, so macOS blocks it the first time.

1. Open the DMG and drag **MarGib Files** onto **Applications**. Or double-click it: it offers to move itself there.
2. Open it. macOS says that it cannot check the app. Close the message.
3. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

You can also [build it yourself](#build-from-source), and then nothing is blocked. macOS asks for permission when you first enter folders such as Desktop, Documents or Downloads.

## Features

- **Two panels** and a **sidebar** with places, bookmarks, cloud drives and disks. `⌥` click opens a place in the other panel, dropped files are copied there.
- **Tabs**, history, a clickable path that never cuts names in half, a filter and size bars. Folders come before files in every order; Settings can mix them.
- **Everything where you left it:** the next start opens the same folders, tabs, order and file, also after a power cut.
- **Undo and redo** (`⌘Z`, `⇧⌘Z`) of copying, moving, renaming, new files and folders, packing and the Trash, also for files that iCloud keeps. A replaced file goes to the Trash.
- **Type to filter:** letters shorten the list at once, `Esc` clears the filter. `+`, `−` and `*` select by pattern, deselect and invert.
- **All files in subfolders** as one list (`⌘B`), with the folder next to each name.
- **Transfers you can watch:** a bar for each job with a speed graph, the current file, time left, pause and cancel, and a small bar in the Dock. Each job says how many files are done and left. The Mac stays awake until everything is copied. Jobs on one external or network disk take turns. When a file already exists, it asks: keep both, replace or skip.
- **Photos from a phone** (`⇧⌘I`): copies the originals from an iPhone, an Android phone in PTP mode or a camera. A pulled cable or a locked phone only makes it wait, and it goes on in the middle of the file. What is in the folder already is skipped, every file is checked for its full size, and what could not be copied is listed with the reason.
- **Quick Look** (`Space`), a **preview pane** and a **text editor** (`F4`).
- An audio and video **player** (`Space` or `F3`): jumps anywhere in files of any size with a picture of the place under the pointer, continues films where you left them, finds subtitles in the folder (SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer) and shows a spectrum for sound. Files that are only in iCloud are downloaded first, with a progress bar. It plays MP4, MOV, M4V and 3GP, and with a reader of its own MKV, WebM and AVI, with the subtitles and sounds inside, without converting anything. What macOS cannot decode (most DivX and Xvid films, DTS, VP8, WMV) opens in another app with one click.
- **Files that are only in iCloud** carry a small cloud in the list. The tooltip and the preview pane say why, and nothing is downloaded until you open them.
- **Search** by name and by text inside files. The results can go to a panel.
- **Compare** and **synchronize** folders, **compare text files**, **find duplicates**.
- **Rename many files** with a counter, a preview and removal of diacritics.
- **Checksums** (SHA-256, MD5) and `.sha256` lists, **AES-256 encryption**, **ZIP**, splitting and joining, metadata and EXIF, folder sizes, a file list export.
- **Command line** under the panels (`⌥⌘L`): `cd` moves the panel, everything else runs in Terminal.
- **Conflicts without guessing:** when files exist already, both are shown side by side with date and size. Keep both, replace, replace only older ones, or skip.
- **Preview pane** with the picture or text, kind, dimensions and dates.
- **FTP and FTPS** in a panel. SFTP opens in Terminal, Windows shares (SMB) open through Finder. Passwords are never saved.
- **Icons drawn for it:** folders in the colour of the theme or of their tag, a sheet for each type of file, internal, external and network disks, USB sticks, phones, memory cards and disk images told apart, and a symbol for every command in the menus.
- **Toolbar icons in your colours:** black or white, one colour, or each its own. A setting separate from the theme (View › Toolbar Icons), with at least 3 : 1 contrast on every theme.
- **At home on the Mac**: built along Apple's Human Interface Guidelines. Settings apply at once in a window of their own, Return never confirms a permanent deletion, nothing is said by colour alone, and Increase Contrast and Reduce Motion are respected.
- **All folders in one go:** the first start shows one window with the folders that macOS protects. One button, then **Allow** in each question of macOS, and every folder gets its check mark. Full Disk Access is there as another way. Later in the menu MarGib Files › Access to All Folders.
- **Finder tags**, Trash, drag and drop, your own commands, 7 themes with measured contrast (at least 4.5 : 1 for every text).
- **Languages:** the whole interface in English, Polish, German, French, Italian and Spanish. The main buttons and columns also in Dutch, Portuguese, Czech and Ukrainian. Each translation is a [file of its own](Languages/), easy to correct or extend.

![Transfers](screenshots/03-transfers.png)
![Photos from a phone](screenshots/07-phone.png)
![A pulled cable only makes it wait](screenshots/08-phone-away.png)
![Comparing folders](screenshots/02-compare.png)
![Light theme with the preview pane](screenshots/04-light-preview.png)
![Settings](screenshots/06-settings.png)
![Renaming many files](screenshots/05-multi-rename.png)

## Keyboard

On most Macs the F keys need `fn`; the row at the bottom of the window shows what yours needs.

| Key | Action | Key | Action |
|---|---|---|---|
| `Tab` | Other panel | `Space` | Quick Look, player |
| `F2` | Rename | `F3` / `F4` | View / edit |
| `F5` / `F6` | Copy / move to the other panel | `F7`, `⇧⌘N` | New folder |
| `F8`, `⌘⌫` | Move to Trash | `⌥⌘⌫` | Delete permanently |
| `⌘T` / `⌘W` | New / close tab | `⌘F` / `⇧⌘F` | Filter / search |
| `⌘Z` / `⇧⌘Z` | Undo / redo | `⌘B` | All files in subfolders |
| `⌘K` / `⇧⌘K` | Compare / synchronize | `⇧⌘M` | Rename many files |
| `⌥⌘P` | Preview pane | `⇧⌘.` | Hidden files |

`F1` shows the complete list.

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

Measured on an Apple M5 with macOS 27: the app takes 1.9 MB on disk, half of it for each kind of processor, and opens its window in 0.45–0.5 s. A folder with 100 000 files opens in about 0.13 s (`ls -l` needs 0.7–1.0 s), sorting it takes 0.05 s, filtering 0.01–0.04 s and scrolling by a page 3 ms. 5000 small files are copied in about 0.5 s (`cp -Rp`: 1.1 s). `./build.sh speed` repeats these measurements. Showing transfers takes about 2% of one processor core.

## Build from source

Only the free Command Line Tools are needed (`xcode-select --install`), not Xcode.

```bash
./build.sh
```

The app appears in `build/`. `./build.sh test` runs the tests on throwaway folders. They also open every window in each complete language and report texts that do not fit.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
