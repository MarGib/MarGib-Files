**English** · [Polski](guide.pl.md) · [Back to the main page](../README.md)

# User guide

This guide describes every function. **macOS** and **Windows** labels mark what differs or works on one system only. Menu names are those of the English interface. All keys are in [Keyboard shortcuts](shortcuts.md). The app has its own manual as well: press `F1`. [More about it](#24-help-and-new-versions)

**Everyday work**

1. [The window](#1-the-window)
2. [Moving around](#2-moving-around)
3. [Selecting and filtering](#3-selecting-and-filtering)
4. [Copying and moving](#4-copying-and-moving)
5. [When a file already exists](#5-when-a-file-already-exists)
6. [Creating, renaming, deleting, undoing](#6-creating-renaming-deleting-undoing)

**Looking inside**

7. [Quick Look and the preview pane](#7-quick-look-and-the-preview-pane)
8. [Audio and video player](#8-audio-and-video-player)
9. [Text editor](#9-text-editor)

**Photos, cloud, order**

10. [Photos from a phone or card](#10-photos-from-a-phone-or-card)
11. [Files that are only in the cloud](#11-files-that-are-only-in-the-cloud)
12. [Searching](#12-searching)
13. [Comparing and synchronizing](#13-comparing-and-synchronizing)
14. [Duplicates and folder sizes](#14-duplicates-and-folder-sizes)
15. [Renaming many files](#15-renaming-many-files)
16. [Color tags](#16-color-tags)

**Tools and network**

17. [ZIP archives](#17-zip-archives)
18. [Encryption](#18-encryption)
19. [Splitting and joining](#19-splitting-and-joining)
20. [Checksums, metadata, file lists](#20-checksums-metadata-file-lists)
21. [FTP, SFTP and Windows shares](#21-ftp-sftp-and-windows-shares)
22. [Command line and your own commands](#22-command-line-and-your-own-commands)
23. [Settings, themes, languages](#23-settings-themes-languages)
24. [Help and new versions](#24-help-and-new-versions)

---

## 1. The window

![The window of MarGib Files](../macos/screenshots/01-dual-pane.png)

- **Two panels.** One is active and has a colored border. Commands work on the active panel, and copying goes to the other one. `Tab` or a click changes the active panel.
- **Sidebar** on the left: places, bookmarks, cloud folders and disks. A click opens a place in the active panel, `⌥` click (**Windows:** `Alt` click) in the other one. Next to an external disk is a button that ejects it. Under a disk you see its free space; **macOS** also shows a bar with the percentage and how much is used, for example 536 / 926 GB, and keeps it up to date.
- **Above each panel:** back, forward, the clickable path, the filter, a star for bookmarks and `+` for a new tab.
- **Below each panel:** the number and size of files, the size of the selection and the free space.
- **Function keys** at the bottom show the most common commands and can be clicked.

The next start opens the folders you left. **macOS** also restores all tabs, the sort order and the selected file, even after a power cut.

## 2. Moving around

| I want to | How |
|---|---|
| Open a folder or file | `Enter` or double-click |
| Go one folder up | `⌫` / `Backspace`, or click an earlier part of the path |
| Go back and forward | the arrows above the panel |
| Keep a folder at hand | the star above the panel adds it to bookmarks |
| Work in several folders | `⌘T` / `Ctrl+T` opens a tab |
| See the same folder in both panels | `⌥⌘→`, **Windows:** the `=` button |
| Type a path (**macOS**) | `⌘L` |
| Swap the panels (**macOS**) | `⌘U` |

**All files in subfolders** (`⌘B` / `Ctrl+B`) turns a tree of folders into one list. It is handy with a filter, for example to find the largest film in a whole disk folder. On **macOS** the same key, on **Windows** `Ctrl+R`, returns to the normal view.

![All files from subfolders in one list](../macos/screenshots/22-subfolders.png)

Click a column header to sort. Folders come before files; on **macOS** you can switch that off in Settings.

## 3. Selecting and filtering

**Filter: just start typing.** The list shrinks with every letter and `Esc` brings it back. On **macOS** the filter also understands patterns: `*.jpg`, `>10MB`, `<50KB`. In Settings you can choose that typing jumps to a name instead.

![Filtering by typing](../macos/screenshots/21-filter.png)

**Select several files:**

- `Insert` (**macOS** also `⇧Space`) marks the file and goes one row down.
- `⌘` or `Ctrl` click adds single files, `Shift` click adds a range.
- `+` selects by pattern: `*.jpg`, `photo?.png`, `>10MB`, `<50KB`. On **macOS** `−` deselects by pattern.
- `*` inverts the selection.

If nothing is marked, commands work on the row with the cursor.

## 4. Copying and moving

1. Open the source in one panel and the target in the other.
2. Select files or folders in the source panel.
3. Press `F5` to copy or `F6` to move.

You can also drag files between the panels, or to and from Finder and File Explorer. Dragging copies; hold `Shift` (**macOS** also `⌘`) to move.

![Transfer queue](../macos/screenshots/03-transfers.png)

Transfers run in the background, so you can go on working. For each one you see the progress, speed, number of files, remaining time, current file and buttons for **pause** and **cancel**. **macOS** adds a speed graph and a small bar in the Dock. On **Windows** a finished transfer leaves the list after 15 seconds.

- The computer does not fall asleep while files are being copied.
- Jobs to the same external or network disk wait for each other, because that is faster than doing them at once.
- Files copied before you cancel stay in the target folder.

## 5. When a file already exists

<img src="../macos/screenshots/12-conflict.png" width="640" alt="Conflict window">

The app shows the date and size of both files and marks the newer one. You choose:

| Choice | Result |
|---|---|
| **Keep both** | The arriving file gets a new name |
| **Replace** | The arriving file takes its place; the old one goes to the Trash or Recycle Bin |
| **Replace only older** | Only files older than the arriving ones are replaced |
| **Skip** | The existing file stays as it is |

The window on **macOS** covers all conflicts at once. On **Windows** you decide file by file, or tick **Apply to all remaining conflicts**.

## 6. Creating, renaming, deleting, undoing

- **New folder:** `F7`. **New file:** `Shift+F4`.
- **Rename:** `F2`. **Duplicate in the same folder:** `⌘D` / `Ctrl+D`.
- **Trash or Recycle Bin:** `F8`. **Delete permanently:** `⇧F8`; this always asks and cannot be undone.
- **Undo and redo:** `⌘Z` and `⇧⌘Z`, or `Ctrl+Z` and `Ctrl+Shift+Z`. Undo covers copying, moving, renaming, new files and folders and the Trash. On **Windows** it does not cover renaming many files at once.

---

## 7. Quick Look and the preview pane

**Quick Look:** `Space` shows the file in a large window without opening a program. It shows pictures, PDF files, text and the contents of folders, and plays sound and video. On **macOS** it shows every type that the system's own Quick Look knows. `Space` or `Esc` closes it.

**Preview pane:** `⌥⌘P` or `Ctrl+Q` opens a column that follows the cursor, with the picture or text, dimensions and dates.

![Preview pane in the light theme](../macos/screenshots/04-light-preview.png)

## 8. Audio and video player

Press `Space` or `F3` on a sound or video file.

![Player with subtitles](../macos/screenshots/09-player.png)

| | macOS | Windows |
|---|---|---|
| Video | MP4, MOV, M4V, 3GP; MKV, WebM and some AVI through the app's own reader | MP4, MOV, M4V, 3GP, WMV, AVI, MKV, WebM, if Windows has the codec |
| Subtitles from the folder | SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer | SRT, VTT |
| Subtitles and sound tracks inside the file | Yes | No |
| Picture under the pointer on the timeline | Yes | No |
| Continues where you stopped | Yes | No |
| Sound spectrum | Yes | Yes |
| Speed, rotation, full screen | Yes | Yes; MOV, M4V and 3GP without rotation |

- **Subtitles** load by themselves when they lie next to the film and have a similar name. On **macOS** press `C` to choose another file, language or sound, and `G` / `H` to shift subtitles by half a second.
- **What macOS cannot decode** (most DivX and Xvid films, DTS and VP8, WMV) opens in another program with one click.

## 9. Text editor

`F4` opens a text file. Save with `⌘S` / `Ctrl+S`, find with `⌘F` / `Ctrl+F`, switch line wrapping on or off. The bottom row shows the line and column. The editor asks before it closes unsaved changes; on **macOS** it also warns when another program has changed the file. Files over 2 MB open in the viewer.

<img src="../macos/screenshots/14-editor.png" width="760" alt="Text editor">

---

## 10. Photos from a phone or card

Menu **Commands → Photos from a Phone…**, on **Windows** **Commands → Import photos from phone / SD…**.

### macOS: iPhone, Android phone, camera

<img src="../macos/screenshots/07-phone.png" width="560" alt="Photos from a phone">

1. Connect the phone with a cable.
   - **iPhone:** unlock it and tap **Trust**.
   - **Android:** in the notification about USB choose **Transfer photos (PTP)**.
2. Choose the target folder and, if you like, **A folder for every month**.
3. Start copying.

The app copies the originals. Photos that are already in the folder are skipped, so you can repeat the import at any time. If the cable comes loose or the phone locks itself, copying waits and continues in the middle of the same file.

![A disconnected phone only pauses the copy](../macos/screenshots/08-phone-away.png)

At the end you get a list of files that could not be copied, with the reason. The most common one: with iCloud Photos on, some originals are only in iCloud and cannot be read over the cable.

### Windows: memory card, USB disk, camera folder

The importer finds removable disks and `DCIM` folders by itself, or you enter the source folder. It copies photos and films, optionally into `YYYY-MM` folders, continues interrupted files, checks their size and lists the ones that failed. A phone that shows up without a drive letter (MTP) cannot be read directly; copy its photos to a folder with File Explorer first.

## 11. Files that are only in the cloud

**macOS.** To save space, iCloud Drive keeps some files only on the server. MarGib Files marks them with a small cloud. Nothing is downloaded until you open or copy the file, and then you see the progress. The tooltip and the preview pane explain why the file is not on the Mac.

![Files with a cloud mark](../macos/screenshots/18-cloud-files.png)

## 12. Searching

`⇧⌘F` or `Ctrl+Shift+F` searches the active folder and all its subfolders.

<img src="../macos/screenshots/10-search.png" width="720" alt="Search window">

- Enter a part of the name, a text from inside the files, or both.
- On **macOS** the name can also be a pattern such as `*.pdf`.
- Text is searched in files up to 2 MB.
- **Go to file** opens the folder of the result. **Feed to panel** puts all results into the panel, where you can copy, rename or delete them like ordinary files.

The list ends at 5,000 results on **macOS** and 1,500 on **Windows**.

## 13. Comparing and synchronizing

**Compare panels** (`⌘K`, **Windows:** **Commands → Compare panels**) colors the differences. Green files exist only on one side. For files with the same name but another size or date, the newer one is blue.

![Two compared folders](../macos/screenshots/02-compare.png)

**Synchronize folders** (`⇧⌘K`, **Windows:** **Commands → Sync directories…**) lists what is missing or newer on each side and in which direction it will be copied. Untick what you do not want, then confirm.

<img src="../macos/screenshots/11-sync.png" width="720" alt="Synchronization">

> [!WARNING]
> Synchronizing replaces older files with newer ones. The replaced files go to the Trash or Recycle Bin. On **Windows** network and some USB disks have no Recycle Bin, and there the old files are gone, so check the list first.

- The comparison covers the opened folders. Files inside a subfolder that exists on both sides are not compared; open that subfolder in both panels. On **Windows** synchronization handles files only, not subfolders.
- Synchronizing never deletes a file that is missing on the other side.
- **Check every 60 s** (**Windows:** **Auto-Sync**) repeats the check and shows the list when something has changed. It never copies without your confirmation.

**Compare text files:** select one file in each panel and choose **Commands → Compare Text Files**, on **Windows** **Diff selected text files**.

<img src="../macos/screenshots/17-text-compare.png" width="600" alt="Comparing two text files">

## 14. Duplicates and folder sizes

**Find duplicates** (menu **Commands**) compares the contents of the files shown in both panels, not only their names. To check a whole tree, first show all files in subfolders with `⌘B` / `Ctrl+B`.

<img src="../macos/screenshots/16-duplicates.png" width="700" alt="Duplicates">

On **macOS** you can move the extra copies to the Trash; the app makes sure that one copy of each file stays. On **Windows** you get a list.

**Calculate folder sizes** (menu **Commands**) fills in the sizes of folders, and the bars show what takes the most space.

## 15. Renaming many files

Select files and choose **Commands → Rename Many Files…** (`⇧⌘M`), on **Windows** **Edit → Multi-Rename tool…**

<img src="../macos/screenshots/05-multi-rename.png" width="640" alt="Renaming many files">

| Field | Example | `IMG_12.jpg` becomes |
|---|---|---|
| Find and replace | `IMG_` → `Rome ` | `Rome 12.jpg` |
| Prefix | `Trip_` | `Trip_IMG_12.jpg` |
| Prefix with counter `[C]` | `Trip_[C]_` | `Trip_01_IMG_12.jpg` |

The list shows every new name before you confirm. It can also remove diacritics (`ą` → `a`). **macOS** refuses names that would collide; on **Windows** such files keep their old names.

## 16. Color tags

On **macOS** right-click a file and choose a color. These are Finder tags, visible in Finder too. On **Windows** choose **File → Set Color Tag**; the app remembers these colors itself.

---

## 17. ZIP archives

Menu **File → Archive and Encryption** on **macOS**, the toolbar and the menu **File** on **Windows**.

- **Pack** the selected files. The archive is created in the same folder on **macOS** and in the other panel on **Windows**.
- **Unpack** into a new folder named after the archive.
- **Browse inside** and take out only the files that you need.

## 18. Encryption

**Encrypt AES-256** creates a new file with the extension `.ncenc`. The original stays, so delete it yourself if it should not remain. **Decrypt** asks for the password and restores the file. Files encrypted on a Mac open on Windows and the other way round.

> [!CAUTION]
> Nobody can recover a forgotten password. Before you delete the original, decrypt the copy once to check the password.

The key comes from the password through PBKDF2-SHA256 with 100,000 rounds. The format protects the contents but does not detect whether someone has altered the encrypted file.

## 19. Splitting and joining

**Split file** cuts a large file into parts `.001`, `.002` and so on, of the size you enter in MB. Useful for services with a size limit. **Join parts:** select the `.001` file, with all parts in one folder. On **Windows** the result appears in the other panel.

## 20. Checksums, metadata, file lists

- **Checksums** shows SHA-256 and MD5, for example to compare a download with the value given by its author.
- **Create .sha256 manifest** writes the checksums of files into one list. **Verify** checks later whether any file has changed or disappeared. Good for archives and backup disks.
- **Metadata and EXIF** shows dimensions, camera, lens, exposure and the date a photo was taken.
- **Export file list** saves the contents of the panel as CSV, Markdown or plain text.

## 21. FTP, SFTP and Windows shares

<img src="../macos/screenshots/15-ftp-sites.png" width="580" alt="FTP sites">

- **FTP and FTPS** open in the active panel. Menu **Go → FTP, FTPS and SFTP Sites…**, on **Windows** **Network → FTP / FTPS / SFTP Site Manager…** `F5` downloads or uploads files; whole folders are not transferred.
- **SFTP** opens in a terminal window with the `sftp` program of the system.
- **Windows shares (SMB):** enter `\\server\share`; on **macOS** also `smb://server/share`.

The app saves the site but **never the password**. Plain FTP sends passwords unencrypted, so choose FTPS or SFTP when the server offers them.

## 22. Command line and your own commands

- **Command line** under the panels: `cd folder` changes the folder in the panel, everything else runs in Terminal or in the Windows command prompt, in the current folder.
- **Terminal here** opens Terminal or PowerShell in the current folder.
- **My Commands** (**Windows:** **Custom Macros**) keeps the commands you use often. `{dir}` stands for the current folder, for example `du -sh {dir}/*`.

Commands run with your own rights, so add only those that you understand.

## 23. Settings, themes, languages

**macOS:** `⌘,`. **Windows:** **Options → Setup / Configuration…**

<img src="../macos/screenshots/06-settings.png" width="520" alt="Settings">

| Setting | macOS | Windows |
|---|---|---|
| Theme | System, Light, Dark, Dark Ocean, Dracula, Solarized Dark, High Contrast | Dark Ocean, Dracula, Solarized Dark, High Contrast, Light Clean |
| Toolbar icons: black or white, one color, or each its own | Yes | – |
| Text size | 10 to 20 | 11 to 14 |
| Default sorting, hidden files, asking before the Trash, copy buffer, tooltip delay | Yes | Yes |
| Automatic folder sizes, typing filters or jumps, folders before files | Yes | – |
| Switching off the search for new versions | Yes | – |

![Themes](../macos/screenshots/23-themes.png)

**Languages:** English, Polish, German, French, Italian, Spanish, Dutch, Portuguese (Brazil), Czech and Ukrainian. The first start uses the language of your system. On a **Mac**, when that one is missing, the app takes the next language from the list in System Settings, and English at the end. [Which ones are complete](../README.md#languages), [how to add one](../CONTRIBUTING.md#translations).

## 24. Help and new versions

![MarGib Files Help](../macos/screenshots/24-help.png)

**macOS:** `F1` or `⌘?` opens **MarGib Files Help**: every function, button and shortcut, with pictures, a search field and a list of topics, in all ten languages. The **Help** menu also has:

- **Keyboard Shortcuts** (`⇧F1`): the list alone, with a search field
- **Author and License**, and links to the blog, this page and LinkedIn
- **Check for Updates…**
- **GPL-3.0 License**: the full text

**Windows:** `F1` opens a shorter guide in English and Polish, with topics and a search field. **Help → Keyboard shortcuts…** shows the list alone, and **Help → About MarGib Files…** the author, license and links.

**New versions** are found by themselves, and nothing is installed until you click. On **macOS** a bar appears above the panels with **What’s New** and **Update and Restart**; on **Windows** a button with the number of the version appears at the top. Folders and settings stay. [Details](installation.md#update)

> After every update macOS asks for access to your folders again, because the app has no paid Apple signature.

---

Something does not work? See [Questions and problems](faq.md).
