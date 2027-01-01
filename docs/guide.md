**English** · [Polski](guide.pl.md) · [Back to the main page](../README.md)

# User guide

This guide describes every function. The versions for all three systems have the same menus and functions; **macOS**, **Windows** and **Ubuntu** labels mark what differs. When two shortcuts are given, the second one is for Windows and Ubuntu. Some pictures show the Mac, some Windows and some Ubuntu. Menu names are those of the English interface. All keys are in [Keyboard shortcuts](shortcuts.md). The app has its own manual as well: press `F1`. [More about it](#24-help-and-new-versions)

**Everyday work**

1. [The window](#1-the-window)
2. [Moving around](#2-moving-around)
3. [Selecting and filtering](#3-selecting-and-filtering)
4. [Copying and moving](#4-copying-and-moving)
5. [When a file already exists](#5-when-a-file-already-exists)
6. [Creating, renaming, deleting, undoing](#6-creating-renaming-deleting-undoing)

**Looking inside**

7. [Quick Look and the preview pane](#7-quick-look-and-the-preview-pane)
   - [Reading books and PDF files](#reading-books-and-pdf-files)
8. [Audio and video player](#8-audio-and-video-player)
9. [Reading and editing text](#9-reading-and-editing-text)

**Photos, cloud, order**

10. [Photos from a phone or card](#10-photos-from-a-phone-or-card)
11. [Clouds: Google Drive, OneDrive, Dropbox, MEGA, pCloud and others](#11-clouds)
12. [Searching](#12-searching)
13. [Comparing and synchronizing](#13-comparing-and-synchronizing)
14. [Duplicates and folder sizes](#14-duplicates-and-folder-sizes)
15. [Renaming many files](#15-renaming-many-files)
16. [Color tags](#16-color-tags)

**Tools and network**

17. [Archives](#17-archives)
18. [Encryption](#18-encryption)
19. [Splitting and joining](#19-splitting-and-joining)
20. [Checksums, metadata, file lists](#20-checksums-metadata-file-lists)
21. [FTP, SFTP and Windows shares](#21-ftp-sftp-and-windows-shares)
22. [Command line and your own commands](#22-command-line-and-your-own-commands)
23. [Settings, themes, languages](#23-settings-themes-languages)
24. [Help and new versions](#24-help-and-new-versions)
25. [What is different on Ubuntu](#25-what-is-different-on-ubuntu)

**Git**

26. [Git and GitHub](#26-git-and-github)

**Sharing, backups, websites**

27. [Sharing photos and files](#27-sharing-photos-and-files)
28. [Backups to clouds](#28-backups-to-clouds)
29. [Websites](#29-websites)
30. [Moving from Total Commander](#30-moving-from-total-commander)

---

## 1. The window

| macOS | Windows |
|---|---|
| ![The window on macOS](../macos/screenshots/01-dual-pane.png) | ![The window on Windows](../windows/screenshots/01-dual-pane.png) |

<details>
<summary><b>The window on Ubuntu</b></summary>

![The window on Ubuntu](../linux/screenshots/01-dual-pane.png)

</details>

- **Two panels.** One is active and has a colored border. Commands work on the active panel, and copying goes to the other one. `Tab` or a click changes the active panel.
- **Sidebar** on the left: places, bookmarks, clouds, phones, servers and disks, and also your projects and backups. A click opens a place in the active panel, `⌥` click (**Windows** and **Ubuntu:** `Alt` click) in the other one. Next to an external disk is a button that ejects it. Drag its edge to change the width. Under a disk you see a bar with the percentage, how much is used and how much is free. `F9` hides and shows the sidebar. At its bottom is the number of the version; a click looks for a newer one.
- **Above each panel:** back, forward, the disk button, the clickable path, the filter, a star for bookmarks and `+` for a new tab.
- **Below each panel:** the number and size of files, the size of the selection and the free space.
- **Function keys** at the bottom show the most common commands and can be clicked.
- **One panel across the whole width:** `⇧F9` / `Shift+F9` folds the other panel to a narrow strip. The same keys, or a click on the strip, open it again.

The next start opens the same tabs, folders and files, with the same sorting, even after a power cut.

## 2. Moving around

| I want to | How |
|---|---|
| Open a folder or file | `Enter` or double-click |
| Go one folder up | `⌫` / `Backspace`, or click an earlier part of the path |
| Go back and forward | the arrows above the panel |
| Go anywhere by a few letters | `⌘P` / `Ctrl+P` opens **Go To…** |
| Return to a recent folder | `⌥↓` / `Alt+↓` |
| Keep a folder at hand | the star above the panel adds it to bookmarks |
| Work in several folders | `⌘T` / `Ctrl+T` opens a tab; the cross on it or the middle mouse button closes it |
| Open a closed tab again | `⇧⌘T` / `Ctrl+Shift+T`, or right-click a tab |
| See the same folder in both panels | `⌥⌘→` / `Ctrl+=` |
| Type a path | `⌘L` / `Ctrl+L` |
| Swap the panels | `⌘U` / `Ctrl+U` |
| Choose a disk for a panel | the disk button next to the path. Left panel: `⌥F1` / `Alt+F1`, right panel: `⌥F2` / `Alt+F2`; on **Ubuntu** `Ctrl+F1` and `Ctrl+F2` |
| Sort from the keyboard | `⌃1` to `⌃6` / `Ctrl+1` to `Ctrl+6` |
| Stop waiting for a disk or server that does not answer | `Esc` |

**Go To…** finds bookmarks, recent folders, tabs, disks, servers, projects and commands. `Enter` opens the place in this panel, `⌘Enter` or `Ctrl+Enter` in the other one. You can also type a path, and `Tab` completes it. Pressed twice, `⌘P` or `Ctrl+P` shows only the bookmarks. With a right-click you can give a bookmark a letter, and then that one letter opens it.

**The list of recent folders** stays on this computer. You can clear it or turn it off in the settings.

**All files in subfolders** (`⌘B` / `Ctrl+B`) turns a tree of folders into one list. It is handy with a filter, for example to find the largest video in a whole disk folder. The same key or `Esc` returns to the normal view.

![All files from subfolders in one list](../windows/screenshots/22-subfolders.png)

Click a column header to sort. Folders come before files; you can switch that off in Settings.

## 3. Selecting and filtering

**Filter: just start typing.** The list shrinks with every letter and `Esc` brings it back. The filter also understands patterns: `*.jpg`, `>10MB`, `<50KB`. In Settings you can choose that typing jumps to a name instead.

![Filtering by typing](../macos/screenshots/21-filter.png)

**Select several files:**

- `Insert` or `⇧Space` marks the file and goes one row down.
- `⌘` or `Ctrl` click adds single files, `Shift` click adds a range.
- `+` selects by pattern: `*.jpg`, `photo?.png`, `>10MB`, `<50KB`. `−` deselects by pattern.
- `*` inverts the selection.
- `⌥+` / `Alt++` selects all files of the same type as the one under the cursor, and `⌥−` / `Alt+-` takes them out again.
- `/` brings back the selection from before the last copying, renaming or other work, so you can do one more thing with the same files. Pressed again, it goes back further.

These commands are also in the **Edit** menu.

**Patterns can be joined** with a semicolon, in the filter and when selecting:

| Pattern | Result |
|---|---|
| `*.jpg; *.png` | one or the other |
| `*.jpg; >10MB` | only large photos |
| `!copy*` | everything except names that begin with "copy" |
| `<7d` | files younger than seven days; also `h`, `w` and `y` for hours, weeks and years |

If nothing is marked, commands work on the row with the cursor.

## 4. Copying and moving

1. Open the source in one panel and the target in the other.
2. Select files or folders in the source panel.
3. Press `F5` to copy or `F6` to move.

You can also drag files between the panels, or to and from Finder, File Explorer and Files on Ubuntu. Dragging copies; hold `Shift` (**macOS** also `⌘`) to move. Hold the files over a tab for a moment and it opens. Copying and pasting with `⌘C` and `⌘V`, or `Ctrl+C` and `Ctrl+V`, works between the app and these programs too.

**Copy To…** (`⇧F5` / `Shift+F5`) copies or moves to a folder that you type, without opening it first. It can take only the files that fit a pattern, and give them new names: `Summer [C]` makes `Summer 01.jpg`, `Summer 02.jpg` and so on.

![Transfer queue](../windows/screenshots/03-transfers.png)

Transfers run in the background, so you can go on working. For each one you see the progress, speed, number of files, remaining time, current file and buttons for **pause** and **cancel**. A small bar appears in the Dock or on the taskbar, and **macOS** adds a speed graph. You can limit the copying speed in the settings.

- The computer does not fall asleep while files are being copied.
- Jobs to the same external or network disk wait for each other, because that is faster than doing them at once.
- A file gets its final name only when its copy is complete, so an interrupted copy leaves no half file.
- When you move files to another disk, the originals go only after the copies have been checked. Too little space is reported before copying starts.
- Files copied before you cancel stay in the target folder.

## 5. When a file already exists

<img src="../macos/screenshots/12-conflict.png" width="640" alt="Conflict window">

The app shows the date and size of both files and marks the newer one. You choose:

| Choice | Result |
|---|---|
| **Keep both** | The arriving file gets a number, such as "report (1).pdf" |
| **Replace** | The arriving file takes its place; the old one goes to the Trash or Recycle Bin, and undo brings it back |
| **Replace only files that are older** | Only files older than the arriving ones are replaced |
| **Skip these** | The existing files stay as they are |
| **Decide one by one** | Opens a list where every file gets a choice of its own. `Space` changes it, `F3` shows both files, `Enter` goes on |

One window covers all conflicts at once, also those inside folders, before anything is copied.

## 6. Creating, renaming, deleting, undoing

- **New folder:** `F7`. **New file:** `Shift+F4`.
- **Rename:** `F2`. With many marked files it opens [Rename Many Files](#15-renaming-many-files). **Duplicate in the same folder:** `⌘D` / `Ctrl+D`.
- **Trash or Recycle Bin:** `F8`. **Delete permanently:** `⇧F8`; this always asks and cannot be undone.
- **Undo and redo:** `⌘Z` and `⇧⌘Z`, or `Ctrl+Z` and `Ctrl+Shift+Z`. Undo covers copying, moving, renaming, also of many files, new files and folders, packing and unpacking, and the Trash or Recycle Bin.
- **Properties:** `⌥Enter` / `Alt+Enter` opens the window of the system with permissions, dates and size.
- **Open With** in the right-click menu lists the apps that know the file. The default app does not change.

---

## 7. Quick Look and the preview pane

**Quick Look:** `Space` shows the file in a large window without opening a program. It shows pictures, [books and PDF files](#reading-books-and-pdf-files) and the contents of folders, and plays sound and video. Text and code open in [a window of their own](#9-reading-and-editing-text). On **macOS** it shows every type that the system's own Quick Look knows. `N` and `B` go to the next and the previous file, and `Space` or `Esc` closes the window. `⌘C` or `Ctrl+C` copies the file, and **Copy Image** copies the picture itself, to paste it into a message or a document. The command is also in the menu of a picture in the panel.

**Sorting a folder of photos, videos or music** goes in the same window. Open the folder with the photos in one panel and the folder for the good ones in the other, press `Space` on the first file and decide about one after another. When several files are selected, you see only those.

| Key | Action |
|---|---|
| `N` / `B` | Next / previous file |
| `F2` | Rename |
| `Delete` | To the Trash or Recycle Bin; the next file appears |
| `F5` / `F6` | Copy / move to the folder of the other panel |
| `⌘Z` / `Ctrl+Z` | Undo the last step |
| `L` | List of files beside the picture |
| `⌘I` / `Ctrl+I` | Details: date, camera, lens, length, place |
| `+` `-` `0` | Larger, smaller, the whole picture |

After you type a name, **Save and Next** or `Tab` offers the next file the same name with the next number. The subtitles of a video are renamed together with it.

**Preview pane:** `⌥⌘P` or `Ctrl+Q` opens a column that follows the cursor, with the picture or text, or a frame of a video, and a table with the size, dimensions and dates.

![Preview pane in the light theme](../windows/screenshots/04-light-preview.png)

### Reading books and PDF files

Press `Space` on an EPUB, MOBI or AZW3 book, also with the ending AZW or PRC, and read it right away. Books also open straight from an archive or a server. Beside the book there is a list of the other books in the folder with their covers; `L` hides and shows it, `N` and `B` open the next and the previous one.

**Two views.** The book first opens as **Pages**, one under another, with the page number and the zoom below. The switch at the top or `K` changes to **Book**: two pages side by side with leaves that you turn with the mouse or the arrow keys. Your place in the text stays the same, and the app remembers your choice.

![Pages of a book one under another](../linux/screenshots/34-book-pages.png)

![An open book with a leaf that the mouse turns](../linux/screenshots/35-book-turn.png)

| Key | Action |
|---|---|
| `K` | Pages or Book |
| `A` | Look of the page: size and shape of the letters, way of turning, one or two pages, edge of the text |
| `C` / `⇧C` or `Shift+C` | Next / previous color of the page |
| `T` | Contents and bookmarks |
| `D` | Add or remove a bookmark |
| `⌘F` / `Ctrl+F` | Find in the text |
| `⌘G` / `Ctrl+G` | Go to a page |
| `W` / `P` | Width of the window / whole page, in Pages |
| `+` / `-` | Larger / smaller letters |
| `F` | Full screen |

[All keys of the reader](shortcuts.md#reader-of-books-and-pdf-files)

**Six colors of the page:** White, Paper with a faint grain, Sepia, Green, Evening with cream letters on dark brown, and Night with white letters on a nearly black page. The button beside **Aa** shows all of them. The whole window of the book takes the color, and the rest of the app keeps its theme. Until you choose, a light app gives a white page and a dark one gives Night.

| | |
|---|---|
| ![Six colors of the page](../linux/screenshots/38-book-colors.png)<br>Colors of the page | ![Look of the page](../linux/screenshots/36-book-look.png)<br>Look of the page |
| ![Contents and bookmarks](../linux/screenshots/37-book-contents.png)<br>Contents, with the bookmarks below | ![A book locked by a shop](../linux/screenshots/39-book-locked.png)<br>A book locked by a shop |

**Your place is remembered** in the 500 books read last, together with the bookmarks. The app knows a book by what is in it, so a new name or another folder loses nothing. All of this stays on your computer. In the settings you can switch it off and clear it.

**PDF files** have the same bar: page number, zoom, contents, search, bookmarks and copying of text, and `R` turns the pages round. They have no Book view and no colors of the page, because their layout is fixed. On **Windows** they have the page number, the zoom and bookmarks, but no contents, search or copying of text.

**What the reader does not do:** it does not open books locked by a shop (DRM), but shows their cover and title and says why. It does not open FB2 files or CBZ and CBR comics yet. Albums and textbooks with a fixed layout appear as plain text with pictures.

## 8. Audio and video player

Press `Space` or `F3` on a sound or video file.

![Player with subtitles](../macos/screenshots/09-player.png)

| | macOS | Windows | Ubuntu |
|---|---|---|---|
| Video | MP4, MOV, M4V, 3GP; MKV, WebM and some AVI through the app's own reader | MP4, MOV, M4V, 3GP, WMV, AVI, MKV, WebM, if Windows has the codec | MP4, MOV, M4V, 3GP, MKV, WebM, AVI, WMV, FLV, MPG, MTS and more |
| Subtitles from the folder | SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer | The same | The same |
| Subtitles and sound tracks inside the file | Yes | Yes | Yes |
| Picture under the pointer on the timeline | Yes | Yes | Yes |
| Continues where you stopped | Yes | Yes | Yes |
| Sound spectrum | Yes | Yes | Yes |
| Speed, rotation, full screen | Yes | Yes; some videos cannot be rotated | Yes |

<img src="../macos/screenshots/26-sound.png" width="620" alt="Player with moving sound bars">

- **Music** is shown as moving bars, a wave or both. Choose in the row of buttons.
- **Subtitles** load by themselves when they lie next to the video and have a similar name. Press `C` to choose another file, a language or a sound track, and `G` / `H` to shift subtitles by half a second.
- **What the system cannot decode** opens in another program with one click. On **macOS** these are most DivX and Xvid videos, DTS and VP8, and WMV; on **Windows** it depends on the installed codecs. On **Ubuntu** the codecs are packages of the system that `apt` installs together with the app; when one is missing, the player shows the command that adds it.

## 9. Reading and editing text

`Space` or `F3` on a text or code file shows it at once, with line numbers and syntax colors for 29 languages. Nothing can change by accident: editing starts with `F4` or the **Edit** button, in the same window and at the same place. While you only read, `Space`, `F3` or `Esc` closes the window. `F4` in the panel opens a file for editing right away.

| macOS | Windows |
|---|---|
| ![Text editor on macOS](../macos/screenshots/14-editor.png) | ![Text editor on Windows](../windows/screenshots/14-editor.png) |

| I want to | macOS | Windows | Ubuntu |
|---|---|---|---|
| Find, with the number of matches | `⌘F` | `Ctrl+F` | `Ctrl+F` |
| Find and replace | `⌥⌘F` | `Ctrl+H` | `Ctrl+H` |
| Next / previous match | `⌘G` / `⇧⌘G` | `F3` / `Shift+F3` | `F3` / `Shift+F3` |
| Go to a line | `⌘L` | `Ctrl+G` | `Ctrl+G` |
| Save | `⌘S` | `Ctrl+S` | `Ctrl+S` |

[All keys of the editor](shortcuts.md#text-editor)

- **Search** can match case, whole words and regular expressions, and can list all matches. On **macOS** and **Ubuntu** it can also stay inside the selected lines. Matches are marked in the text and beside the scroll bar. Select a word to see how often it occurs.
- **Tidying** is under **Tidy Up** (on Ubuntu a magic wand). It sorts lines, removes repeated and empty ones and spaces at line ends, changes the case, swaps tabs and spaces, and formats JSON and XML. Undo takes back every step.
- **The view:** line numbers, colors, wrapping, marks of spaces and line ends, text size and statistics. On macOS and Windows these are behind the button **Aa**, and on Ubuntu they have their own buttons on the right, with the statistics under **Tidy Up**.
- **The bottom row** shows the place of the cursor, the language, the encoding and the line ends. Click the last three to change them; on **Windows** the encoding and line ends can be changed only while editing. Saving keeps the encoding and line ends of the file unless you change them. When a letter does not exist in the encoding, the app says so and offers UTF-8.
- **Large files:** up to 50 MB can be edited. Larger ones open for reading only, and at most the first 100 MB are shown.

The editor asks before it closes unsaved changes, and warns when another program has changed the file.

<details>
<summary><b>The 29 languages</b></summary>

JSON, YAML, TOML, INI, XML, HTML, CSS, JavaScript, TypeScript, Python, C, C++, C#, Objective-C, Java, Kotlin, Swift, Go, Rust, PHP, Ruby, SQL, Bash, PowerShell, Batch, Markdown, Dockerfile, Makefile and Diff.

</details>

---

## 10. Photos from a phone or card

Menu **Commands → Photos from a Phone…** (`⇧⌘I` / `Ctrl+Shift+I`), or **Photo Import** in the sidebar.

### Connecting the phone

Use a cable. Some cables only charge; then try another one.

- **iPhone:** unlock it and tap **Trust**.
- **Android on Windows and Ubuntu:** in the notification about USB choose **File transfer**.
- **Android on macOS:** in the same notification choose **Transfer photos (PTP)**. The Mac then shows only the photos and videos in the folders DCIM and Pictures. For the other folders use Windows or Ubuntu.

### Copying photos and videos

| macOS | Windows |
|---|---|
| ![Photos from a phone on macOS](../macos/screenshots/07-phone.png) | ![Photos from a phone on Windows](../windows/screenshots/07-phone.png) |

<details>
<summary><b>Photos from a phone on Ubuntu</b></summary>

<img src="../linux/screenshots/07-phone.png" width="560" alt="Photos from a phone on Ubuntu">

</details>

1. Choose the folders, photos or videos or both, and the dates. To pick single files, switch from **Folders** to **All files**: a table with search and filters by size, date, folder or **Without a copy**.
2. Choose the target folder and its **Folder layout**, for example by year and month. The window shows at once whether everything fits.
3. Click **Copy and verify**. You can hide the window and go on working.

**Every copy is verified:** the app reads it again from the disk and compares it with what the phone sent. **Show the report** lists each file, also those that could not be copied, and why. Files that are already in the folder are not copied again, so you can repeat the import at any time.

**After an interruption** copying goes on in the middle of the same file:

| What happened | What to do |
|---|---|
| The cable came loose, or the phone locked itself | Connect or unlock the phone; copying goes on by itself |
| The disk with the copies was unplugged | Plug it in again |
| The program was closed, or the power went off | Start the program with the same phone and disk connected. On **Windows** copying goes on by itself; on **macOS** and **Ubuntu** click **Finish** in the sidebar if it does not |

![A disconnected phone only pauses the copy](../macos/screenshots/08-phone-away.png)

**Nothing on the phone is deleted or changed.** This version only copies.

> Tested with a real Android phone (Samsung Galaxy S25 Ultra) on Windows. On macOS and Ubuntu it was tested only with simulated phones so far, and on no system yet with a real iPhone. Before you delete photos from the phone yourself, look at the report and open a few copies.

With iCloud Photos on, some originals are only in iCloud and cannot be read over the cable. Download them on the phone first. On an iPhone, **Keep Originals** in **Settings → Apps → Photos** stops it from converting photos for computers. Copying is then faster too.

### The phone in a panel

Click the phone in the sidebar, and it opens in the panel like a disk, with its folders. **All photos and videos** puts everything in one list with filters. On **macOS** and **Ubuntu** a green check mark there means that the file already has a copy on the computer.

`Space` shows a file and `F5` copies it to the other panel, with the same verification. Commands that would change something on the phone are switched off.

| macOS | Windows |
|---|---|
| ![A phone in a panel on macOS](../macos/screenshots/27-phone-panel.png) | ![All photos and videos of a phone on Windows](../windows/screenshots/27-phone-panel.png) |

<details>
<summary><b>A phone in a panel on Ubuntu</b></summary>

![A phone in a panel on Ubuntu](../linux/screenshots/27-phone-panel.png)

</details>

### Memory card, USB disk, camera folder

The photo window also copies from a card, a disk or any folder, with the same verification: click **Choose…** next to **From where**.

## 11. Clouds

The sidebar shows the clouds whose programs run on this computer. A click opens a cloud in the panel, and there you copy, move, rename, preview and search as on a disk. With one cloud in each panel, `F5` copies from one to the other. The app does not sign in to your accounts and does not know their passwords: the program of the cloud sends and fetches the files.

| Cloud | What you see in the sidebar | Good to know |
|---|---|---|
| iCloud Drive | Its folder (**macOS**, and **Windows** with iCloud for Windows) | |
| Google Drive | Its folder or its own disk | On **Ubuntu** through the settings of the system or rclone |
| OneDrive | A folder for every account, private or from work | |
| Dropbox | A folder for every account | |
| MEGA | The folder that you synchronize in the MEGA app | It can be anywhere, and it is found while MEGA is running |
| pCloud | The disk **pCloud Drive** | The files are in the cloud and take almost no room on the computer |
| Nextcloud, ownCloud | A folder for every connection | |
| Box, Proton Drive | Their folder (**macOS** and **Windows**) | On **Ubuntu** add it by hand |

**A cloud is missing?** Right-click the heading **Clouds**, choose the folder and the service. From then on it works like one that was found, also as a place for backups. A right-click on a cloud hides it. Both are in the settings too. When a program such as MEGA is installed but its folder cannot be seen, its row says so, and a click leads to adding the folder.

**MEGA, step by step:** install the MEGA app, sign in there and choose a folder to synchronize. It appears under **Clouds** while MEGA is running. If it does not, right-click the heading **Clouds** and add that folder.

**pCloud, step by step:** install pCloud Drive and sign in there. Its disk then appears under **Clouds**. When pCloud is closed, the disk disappears, and backups wait until it is back.

> [!WARNING]
> What you delete in the folder of a cloud disappears from the server and your other devices too.

### Files that are only in the cloud

To save space, iCloud Drive, OneDrive and similar services keep some files only on the server. MarGib Files marks them with a small cloud on **macOS** and **Windows**. On **macOS** you see it in iCloud Drive, Google Drive, OneDrive, Dropbox, Box and Proton Drive; MEGA, pCloud, Nextcloud and ownCloud do not say it. Nothing is downloaded until you open or copy the file, and then you see the progress. The preview pane says that the file is only in the cloud.

![Files with a cloud mark](../macos/screenshots/18-cloud-files.png)

**Ubuntu** marks no single files. It also shows the accounts from the settings of Ubuntu, and a click connects them.

[How to back up to a cloud](#28-backups-to-clouds)

## 12. Searching

`⇧⌘F` or `Ctrl+Shift+F` searches the active folder and all its subfolders.

<img src="../windows/screenshots/10-search.png" width="720" alt="Search window">

- The search starts in the active folder; you can type or choose another one.
- Enter a part of the name or a pattern such as `*.pdf`, a text from inside the files, or both.
- Text is searched in files up to 2 MB.
- `Space` shows the file of a result. **Go to file** opens the folder of the result. **Feed to panel** puts all results into the panel, where you can copy, rename or delete them like ordinary files.

The list ends at 5,000 results.

## 13. Comparing and synchronizing

**Compare panels** (`⌘K` / `Ctrl+K`) colors the differences. Green files exist only on one side. For files with the same name but another size or date, the newer one is blue. The contents of folders that are on both sides are not compared here; synchronizing does that.

![Two compared folders](../macos/screenshots/02-compare.png)

**Synchronize folders** (`⇧⌘K` / `Ctrl+Shift+K`) lists what is missing or newer on each side and in which direction it will be copied. Untick what you do not want, then confirm.

<img src="../windows/screenshots/11-sync.png" width="720" alt="Synchronization">

> [!WARNING]
> Synchronizing replaces older files with newer ones. The replaced files go to the Trash or Recycle Bin, and undo brings them back. Servers, network disks and some USB disks have none, so check the list first.

- Folders that are on both sides are checked inside, on every level. One that differs has its own row with the number of differences. A double click opens it in both panels, where you can synchronize it.
- Files are compared by name, size and date, not by their contents.
- Two files with the same date and different sizes are not ticked, because nobody knows which one is right.
- The app does not follow links to folders. The window says how many links and hidden files that differ it left out, and names folders that it could not read.
- Synchronizing never deletes a file that is missing on the other side.
- **Check for Differences Every 60 s** repeats the check and shows the list when something has changed. It never copies without your confirmation.

**Compare text files:** select one file in each panel and choose **Commands → Compare Text Files**. Both texts stand side by side, and buttons lead from one difference to the next.

<img src="../macos/screenshots/17-text-compare.png" width="600" alt="Comparing two text files">

## 14. Duplicates and folder sizes

**Find duplicates** (menu **Commands**) compares the contents of the files shown in both panels, not only their names. To check a whole tree, first show all files in subfolders with `⌘B` / `Ctrl+B`.

<img src="../windows/screenshots/16-duplicates.png" width="700" alt="Duplicates">

You can move the extra copies to the Trash or Recycle Bin; the app makes sure that one copy of each file stays. The window says how much space that frees.

**Calculate folder sizes** (menu **Commands**) fills in the sizes of folders, and the bars show what takes the most space.

## 15. Renaming many files

Select files and choose **Commands → Rename Many Files…** (`⇧⌘M` / `Ctrl+Shift+M`).

<img src="../macos/screenshots/05-multi-rename.png" width="640" alt="Renaming many files">

| Field | Example | `IMG_12.jpg` becomes |
|---|---|---|
| Find and replace | `IMG_` → `Rome ` | `Rome 12.jpg` |
| Prefix | `Trip_` | `Trip_IMG_12.jpg` |
| Prefix with counter `[C]` | `Trip_[C]_` | `Trip_01_IMG_12.jpg` |

The list shows every new name before you confirm. It can also remove diacritics (`ą` → `a`). Upper and lower case count as the same when searching. Names that would collide are refused, and undo brings the old names back.

## 16. Color tags

Right-click a file and choose a color, or use **File → Color tag**. On **macOS** these are Finder tags, visible in Finder too. On **Windows** and **Ubuntu** only MarGib Files shows them; the file itself does not change.

---

## 17. Archives

**An archive opens like a folder.** Press `Enter` on a ZIP, 7Z, RAR, TAR, ISO, CAB, DEB or other archive. Nothing is unpacked for that.

- `F3` shows a file from the archive, and `F5` copies the selected files out to the other panel. Going up from the top leaves the archive.
- Searching works inside too, by name and by text in the files.
- An archive in several parts opens from any of them.
- **Open Archive** in the menu **File → Archive and Encryption** also shows what is inside DOCX, JAR and similar files, which `Enter` opens in their own apps.

**A ZIP can be changed like a folder:** copy files into it, edit them with `F4`, rename, delete and make folders. Undo works as long as the archive is open. The other kinds, and also signed archives and those in several parts, can only be read.

**Unpack** (`⌥F9` / `Alt+F9`) puts the whole archive into a folder of its own in the other panel. A click on the name of the format next to the path offers more: unpacking somewhere else, checking whether the archive is whole, comparing it with the other panel, and other letters in names.

**Pack…** (`⌥F5` / `Alt+F5`, on **Ubuntu** in the menu) makes an archive of the selected files, also from several folders. When two have the same name, they keep their folders.

| Format | When to choose it |
|---|---|
| ZIP | Opens on every computer |
| 7Z | Usually the smallest file |
| TAR.GZ | For Linux and servers |
| TAR.XZ | Smaller than TAR.GZ, but slower |
| TAR.ZST | Very fast, but needs newer programs |

A ZIP and a 7Z can have a password. The app remembers it only as long as the archive is open, and nobody can recover a forgotten one. When an archive would take more than 10 GB after unpacking and grow more than 200 times, the app asks first.

Names with national letters in older ZIP archives, for example those made on Windows, are read correctly when they were written in the language of the app.

## 18. Encryption

**Encrypt AES-256** creates a new file with the extension `.mgenc`. The original stays, so delete it yourself if it should not remain. **Decrypt** asks for the password and restores the file. A wrong password or a damaged file is always detected, and then no file is created. Files encrypted on one system open on the other two.

> [!CAUTION]
> Nobody can recover a forgotten password. Before you delete the original, decrypt the copy once to check the password.

The key comes from the password through PBKDF2-SHA256 with 600,000 rounds. A signature (HMAC-SHA256) over the whole file is checked before anything is decrypted. [The format in detail](../windows/Samples/README.md)

## 19. Splitting and joining

**Split file** cuts a large file into parts `.001`, `.002` and so on, of the size you enter in MB. Useful for services with a size limit. **Join parts:** select the `.001` file, with all parts in one folder. When a part in the middle is missing, the app names it and joins nothing. The parts and the joined file appear in the other panel.

## 20. Checksums, metadata, file lists

- **Checksums** shows SHA-256 and MD5, for example to compare a download with the value given by its author. With many marked files it shows a list; paste a sum, and the app says which file it fits.
- **Create .sha256 manifest** writes the checksums of files into one list. **Verify** checks later whether any file has changed or disappeared, and names each one. Good for archives and backup disks.
- **Metadata and EXIF** shows dimensions, camera, lens, exposure and the date a photo was taken.
- **Export file list** saves the contents of the panel as CSV, Markdown or plain text.

## 21. FTP, SFTP and Windows shares

<img src="../windows/screenshots/15-ftp-sites.png" width="580" alt="Window with saved servers">

### Opening a server

1. Choose **Network → FTP, FTPS and SFTP Sites…**
2. Choose the protocol and enter the server, the user and the password. With an SSH key leave the password empty.
3. Click **Connect**. The server opens in the active panel, and it appears under **Servers** in the sidebar, where you can also disconnect it.

You can also type or paste an address such as `sftp://user@server/folder` into the path field.

- **SFTP** uses your keys, the SSH agent and the names from `~/.ssh/config`. On the first connection the app shows the fingerprint of the server's key; compare it with the one from the owner of the server. If the key changes later, the app does not connect and says why.
- **FTPS:** when the certificate of the server is not known, the app shows its fingerprint and sends the password only after you accept it. **macOS** and **Windows** remember your answer and warn you when the certificate changes. **Ubuntu** asks at every connection, because the system does not remember it.
- **FTP** sends passwords unencrypted, so choose SFTP or FTPS when the server offers them.

The password is **saved only if you choose it**: on **macOS** in the Keychain, on **Windows** in the Credential Manager, on **Ubuntu** in the keyring.

### Working on a server

| macOS | Windows |
|---|---|
| ![A server open in the right panel, on macOS](../macos/screenshots/28-server-panel.png) | ![A server open in the left panel, on Windows](../windows/screenshots/28-server-panel.png) |

The keys are the same as on a disk: `F2` renames, `F4` edits, `F5` copies, `F6` moves, `F7` makes a folder, `F8` deletes and `Space` shows a file. Searching, comparing and synchronizing work too, and files can go from one server to another. If you run a website, see [Websites](#29-websites).

> [!WARNING]
> A server has no Trash. What you delete or replace there does not come back.

- **Editing:** saving sends the file back to the server. If somebody has changed it there in the meantime, the app asks whether to cancel, save under another name or overwrite. `Enter` opens a file in its program, and what you save there goes back too.
- **Not sent?** A change that could not be sent stays on the computer, and the app offers to send it again, also after a restart. If you do not need it, choose **Discard Changes**; the file on the server stays as it is.
- **A broken connection:** copying connects again by itself, and a large file continues in the middle if the server allows it. On **Ubuntu** a file over FTP starts from the beginning. When the server stays away, the transfer waits for you. The panel keeps its list, and the button **Connect again** brings the server back.
- **Tags and Terminal:** on **macOS** and **Windows** color tags, Terminal and the command line do not work in a folder of a server. On **Ubuntu** they do, because the system shows the server as a folder. The commands still run on your computer, not on the server.
- On **Windows** SFTP was checked on Windows 11. If a password does not work on Windows 10, log in with a key.

### Windows shares (SMB)

Choose **Network → Connect to a Windows Share (SMB)…**, then enter `\\server\share` or `smb://server/share`.

On a network drive a link to another folder can look like an ordinary folder. When you delete or move it, the files of that other folder can go too. The app warns before that; on **macOS** before a folder is moved to another disk or deleted for good. Agree only when you know that there are no links inside.

## 22. Command line and your own commands

- **Command line** under the panels, visible from the first start: type as in a terminal, in the folder in front of you. `cd folder` changes the folder in the panel. Every other command opens a window of Terminal (**macOS**, **Ubuntu**) or of the Command Prompt (**Windows**) in that folder and shows the result there. The menu **View** or `⌥⌘L` / `Ctrl+F9` hides and shows the line.

| Task | macOS | Windows | Ubuntu |
|---|---|---|---|
| Go to a folder, one folder up | `cd Projects`, `cd ..` | `cd Projects`, `cd ..` | `cd Projects`, `cd ..` |
| The largest files at the top | `ls -lhS` | `dir /o-s` | `ls -lhS` |
| A word in log files | `grep -in "error" *.log` | `findstr /n /i "error" *.log` | `grep -in "error" *.log` |
| Checksum of a file | `shasum -a 256 file.zip` | `certutil -hashfile file.zip SHA256` | `sha256sum file.zip` |
| State of a repository | `git status` | `git status` | `git status` |
| Log in to a server | `ssh alex@server.example.com` | `ssh alex@server.example.com` | `ssh alex@server.example.com` |

The line does not keep a history, does not complete names with `Tab` and does not pass on the selected files. After `cd` write a name with a space without quotation marks. In a folder on a server, **macOS** accepts only `cd`, and **Windows** does not use the line there.

- **Terminal Here** opens the terminal in the current folder. On **Windows** it is Windows Terminal when it is installed, and PowerShell otherwise.
- **My Commands** keeps the commands you use often. `{dir}` stands for the current folder, for example `du -sh {dir}/*` on **macOS** and **Ubuntu** or `tree {dir}` on **Windows**.

Commands run with your own rights, so add only those that you understand.

## 23. Settings, themes, languages

`⌘,` or `Ctrl+,`, or in the menu: **MarGib Files → Settings…** on macOS, **File → Settings…** on Windows and Ubuntu. The window can stay open while you work, and every change applies at once.

| macOS | Windows |
|---|---|
| ![Settings on macOS](../macos/screenshots/06-settings.png) | ![Settings on Windows](../windows/screenshots/06-settings.png) |

| Setting | macOS | Windows | Ubuntu |
|---|---|---|---|
| [Theme](#themes) | Yes | Yes | Yes |
| Toolbar icons: black or white, one color, or each its own | Yes | Yes | Yes |
| Text size | 10 to 20 | 10 to 20 | 10 to 20 |
| Default sorting, hidden files, folders before files, asking before the Trash or Recycle Bin, tooltip delay | Yes | Yes | Yes |
| Column with attributes, automatic folder sizes, typing filters or jumps | Yes | Yes | Yes |
| Searching for new versions, and [where to look for them](#24-help-and-new-versions) | Yes | Yes | Yes |
| Recent folders: on, off, clear | Yes | Yes | Yes |
| Which clouds the sidebar shows | Yes | Yes | Yes |
| Set of keys: the usual one or **As in Total Commander** | Yes | Yes | Yes |
| Copying speed limit | Yes | Yes | Yes |
| [Git](#26-git-and-github): signs in folders, dimmed ignored files, trusted repositories | Yes | Yes | Yes |
| Buttons of the toolbar and their order (**View → Customize Toolbar…**) | Yes | Yes | Yes |

### Themes

| Kind | Themes |
|---|---|
| Light | Light, Samurai, Bamboo, Sakura, Sepia, Fjord, Lavender |
| Dark | Dark, Dark Ocean, Dracula, Solarized Dark, High Contrast, Matrix, Orange |
| In between | Sahara |
| Like your computer | **Like the system** |

Choose one in the settings or in **View → Theme**. All windows take its colors, including the text editor, the player and the settings.

![Themes](../windows/screenshots/23-themes.png)

### Languages

English, Polish, German, French, Italian, Spanish, Dutch, Portuguese (Brazil), Czech, Ukrainian, Japanese, Chinese (Simplified) and Korean. The first start uses the language of your system. On a **Mac**, when that one is missing, the app takes the next language from the list in System Settings, and English at the end. All versions and their manuals are complete in all thirteen. The Japanese, Chinese and Korean texts have not been read by a native speaker yet, so corrections are very welcome. [How to add one](../CONTRIBUTING.md#translations).

## 24. Help and new versions

![MarGib Files Help](../windows/screenshots/24-help.png)

`F1` (**macOS** also `⌘?`) opens **MarGib Files Help**: every function, button and shortcut, with a search field and a list of topics, in all thirteen languages. On **macOS** it has pictures too. The **Help** menu also has:

- **Keyboard Shortcuts** (`⇧F1`): the list alone, with a search field
- **Author and License**, and links to the page of the app, the blog and LinkedIn. The window also lists the libraries used, with their licenses
- **Check for Updates…**
- **Moving from Total Commander…**: [favourite folders, servers and keys](#30-moving-from-total-commander)
- **Problem Log**: errors and sudden closings of the app. **Save As…** makes one file, and **Hide names** removes the names of files and folders. It holds no passwords and no contents of files, and never leaves the computer by itself. When the app does not open, the file is `~/Library/Logs/MarGib Files/log.txt` on **macOS**, `%LocalAppData%\MarGibFiles\Log\log.txt` on **Windows** and `~/.local/state/margib-files/log.txt` on **Ubuntu**
- **GPL-3.0 License**: the full text

**New versions** are found by themselves, and nothing is installed until you click. On **macOS** a bar appears above the panels with **What’s New** and **Update and Restart**; on **Windows** a button at the top of the window. On **Ubuntu** a bar appears as on the Mac, and the new version is installed without a password. Folders and settings stay. Details: [macOS](installation.md#update), [Windows](installation.md#update-1), [Ubuntu](installation.md#update-2)

**You choose where the app looks:** on the author's server, on GitHub, on a server or in a folder of your own, or in several of these places. When one does not work, the app finds the new version in another. With more than one place, **Check for Updates…** shows the version from each, and you choose. Only a version newer than yours can be installed, and only when it carries the author's signature.

> A place of your own is an address or a folder with `releases.json` and folders of the versions. It helps in a company where one person decides about updates.

> From version 3.2.3 on, an update keeps the access to your folders on macOS. After an update from an older version macOS asks about them once more.

## 25. What is different on Ubuntu

| | |
|---|---|
| Disks of the panels | `Ctrl+F1` and `Ctrl+F2`, because `Alt+F1` and `Alt+F2` belong to Ubuntu |
| Column with attributes | Shows the permissions (`rwx`), because Linux has no attributes like those of Windows |
| FTP, SFTP and SMB | Work through a component of the system (GVfs). The certificate of an FTPS server has to be accepted at every connection. Over FTP an interrupted file starts from the beginning |
| Videos and music | The codecs are packages of the system, installed together with the app |
| Photos of an iPhone (HEIC) | Also need two packages of the system, installed together with the app since version 3.2.2 |
| Updates | Installed by the package manager of the system. When it is busy, the app waits and then goes on by itself |
| Clouds | Single files that are only on the server are not marked. Accounts from the settings of Ubuntu are shown too. Ubuntu 26.04 no longer connects Google Drive by itself, but the free rclone can do it |
| Packing | No key, because `Alt+F5` belongs to Ubuntu |
| Sharing | Copies are kept in Pictures, in the folder **To Send (MarGib Files)**, and are deleted after a day |

| Ubuntu | |
|---|---|
| ![Settings on Ubuntu](../linux/screenshots/06-settings.png)<br>Settings | ![Servers, with SFTP on Ubuntu](../linux/screenshots/15-ftp-sites.png)<br>Servers, with SFTP |
| ![All conflicts in one window on Ubuntu](../linux/screenshots/12-conflict.png)<br>All conflicts in one window | ![Text editor on Ubuntu](../linux/screenshots/14-editor.png)<br>Text editor |

## 26. Git and GitHub

This chapter is for you if you work with [Git](https://git-scm.com). In ordinary folders nothing of it is visible.

In a folder of a Git repository the path shows its **branch**, the number of changed files and what waits to be pushed (`↑`) or pulled (`↓`). A click on the branch opens the commands. The **Git** menu and its button in the toolbar appear only in such a folder. Everything works with the Git that is installed in your system, version 2.26 or newer. When it is missing, a click on the label next to the path helps to install it.

![A folder of a Git repository on macOS, with the branch next to the path and signs beside changed files](../macos/screenshots/29-git-folder.png)

| Sign | Meaning |
|---|---|
| `M` `N` `R` | Changed, new, renamed |
| `!` | In conflict |
| Dot | A folder with changes inside |
| Dimmed name | Git ignores this file |

### Committing

`⌘G` or `Ctrl+G` opens the Git window. Tick the files, write what you have changed, and click **Commit**. The commit stays on your computer until you push it.

![Changed files, the message and the differences in the Git window on macOS](../macos/screenshots/30-git-changes.png)

- **Only a part of a file:** each changed part has its own box in the differences.
- **Correct the last commit** changes its message or adds files, as long as it is not on the server.
- Files that may hold a password or a key, and very large ones, are not ticked by themselves, and the app says why. **Ignore** adds a file to `.gitignore`.
- **Put Aside for Later…** (in Git: `stash`) takes the changes away, so that the folder is clean. They wait on the left, and **Bring Back** returns them.
- **Restore Last Version…** brings a file back as it was in the last commit. The present one goes to the Trash or Recycle Bin.

### The server

The app contacts the server only when you ask it to: **Check Server** looks what is new and changes no files, **Pull** takes new commits, **Push** sends yours.

When there are new commits on both sides, nothing is joined by itself. The app shows how many there are on each side and lets you choose: **Merge**, or **Mine on Top**, which writes your own unpushed commits anew.

The app never asks for your password, because Git signs in as it does in a terminal. If GitHub refuses, the app offers **Sign In with the Browser**; on **Windows** Git opens it by itself. **Open Repository Page** (**Open on GitHub** when it is there) shows the page of the repository, and **Copy Link to File** the address of a file.

### Branches and history

![History with a graph of the branches in the Git window on macOS](../macos/screenshots/31-git-history.png)

- Branches and tags are on the left, with a search field and a filter by person. A double click switches to a branch, a right-click shows what else can be done with it.
- The history is a graph of all branches. Search it by message, author, changed text or number.
- `⌘E` or `Ctrl+E` compares two versions **side by side**, with every changed word marked. In a panel it shows what has changed in the selected file.
- **Who Changed the Lines** shows beside each line who changed it last and when.
- **This Folder from the Past…** opens the folder in a panel as it was in an older version. You can look, search and copy from it; nothing on the disk changes.
- **Show Only Changed Files** puts them into one list in the panel. In the search window, **Only files kept in Git** leaves out what Git ignores.

![Two versions of a file side by side on Ubuntu](../linux/screenshots/33-git-compare.png)

### Merging and conflicts

Right-click a branch to merge it with yours. With Git 2.38 or newer the window tells beforehand which files will have a conflict.

![Solving a conflict on macOS: both versions at the top, the result below](../macos/screenshots/32-git-conflict.png)

Both versions stand side by side, the result is below. Choose **Take Mine**, **Take the Other** or **Take Both** for each conflict, or write the result yourself. **Abort** (on **Ubuntu** **Abort and Return**) brings back the state before.

### Undoing and tidying up

- `⌘Z` or `Ctrl+Z` in the Git window takes back the last operation, also after a restart. What is already on the server cannot be undone this way.
- **Put in Order** changes the order, the messages and the number of commits that are not on the server yet.
- **Revert Safely…** is for commits that are on the server: a new commit takes the changes back, and the history stays.
- **Clean Up Merged Branches…** lists the branches whose work is already in the main one, and deletes those that you tick.

> For undoing, the app keeps a note in the repository, `refs/margib/undo`. It is not sent with an ordinary push. Programs that show everything in a repository show it as one more entry.

### Commands

`⌘L` or `Ctrl+L` goes to the line at the bottom of the Git window. It runs any command of Git, with suggestions for commands, options, branches and files: `Tab` takes one, `↑` goes back through earlier commands. Before a command that would lose something, the app shows what exactly. Pipes, other programs and commands that open an editor belong in the terminal.

### Cloning, new repositories, projects

- **Network → Clone Repository…** downloads a repository from its address, or makes a new one in the current folder.
- **Add to My Projects** puts a repository into the sidebar, with the number of changed files and of commits to push.

### Trust

A repository can bring programs of its own that Git would run. The app notices them and asks first. Agree only when you know who made the repository. You can take your trust back in the settings, where Git can also be switched off: **Show Git in folders**.

---

## 27. Sharing photos and files

**File → Share…** (`⇧⌘S` / `Ctrl+Shift+S`) prepares a copy and opens the place where you want to send it: a messenger, a page or your mail. You send it yourself. The app never sends or publishes anything, and your own file stays as it is.

1. Select the files and choose the command.
2. Choose a place. The window shows what happens to the copy, and you can change it.
3. The copy is on the clipboard. Paste it with `⌘V` or `Ctrl+V` on the page that opens. If that does not work, drag the file from the small window.

| What changes in the copy | Why |
|---|---|
| The place and the data of the camera are gone | So that nobody learns by accident where you live |
| The photo is smaller | So that it fits into a message |
| HEIC, RAW and TIFF become JPEG | So that everyone can open it |

> [!WARNING]
> The place stays in videos. Photos inside a shared folder keep all their data too.

**More Places…** changes the order, adds your own pages and programs, and sets what you use for e-mail. On **macOS** Mail gets the file as an attachment, and AirDrop is under macOS Sharing. **Copy Image** puts only the picture on the clipboard, without the name of the file and the data of the camera.

An iPhone takes no files over Bluetooth from a computer. Use the cable, e-mail or a messenger.

## 28. Backups to clouds

**Commands → Backup to Clouds…** copies chosen folders into the folders of one or several clouds. The programs of those clouds then send the files. The app does not sign in to your accounts.

1. Select the folders and choose the command.
2. Choose the clouds, and when the backup runs: by hand, every day or after changes.
3. Go through the preview. Nothing is copied until you agree.

Backups have their own group in the sidebar. `↑` with a number means that files are on their way, `!` that something waits for you.

- The backup deletes nothing by itself. A file deleted on the computer stays in the cloud.
- A file that somebody has changed in the cloud is not replaced without asking.
- Replaced files go to a folder with earlier versions. They leave it only when you free up space in the preview.
- **Restore…** brings the latest copy or an earlier version into a new folder. The copies are ordinary files, so you can also take them from the cloud without the app.
- **With a password** the files are encrypted before they reach the cloud. Each of them also opens with [Decrypt](#18-encryption). A new password begins a new folder with a full copy; the older one stays and opens with the older password.

The backup waits when the folder of the cloud is missing or empty, when the battery is low or the connection is metered, and when too little room would stay on the disk: less than 5 GB, or on a large disk less than 5% of its size. When very many files change at once, it stops and asks, because programs that lock files for a ransom behave like that.

> [!CAUTION]
> Nobody can recover a forgotten password, and without it the backup is useless. Restore one folder once, before you need it.

A backup is safe only when the program of the cloud has sent it. **Waits** means that at least one file is missing there or the backup cannot run. **Copied** means that every file is in the folder of the cloud on your computer. **Sent** means that the program of that cloud has also confirmed every one of them. Not every cloud tells the app about this; then **copied** is the most it can say. If a file is deleted in the cloud later, the app notices it at the next check.

Do not switch the computer off before MEGA, pCloud or another one says that it has finished.

Backups were tested with folders that stand in for clouds, not with real accounts of every service. At the beginning look into the cloud and make sure that the files have arrived.

## 29. Websites

For people who run a website: the app compares the folder on the computer with its place on the server and sends what you tick.

1. Open the folder of the website in the left panel and its folder on [the server](#21-ftp-sftp-and-windows-shares) in the right one.
2. Choose **Network → Save as Website…**, and enter a name and the address for visitors.

The website then waits in the sidebar under **My Projects**. A badge above the panel shows how many files wait to be sent.

**Compare and Send** (`⇧⌘K` / `Ctrl+Shift+K`) lists what is to be sent, what is newer on the server and what was changed in both places. For text files you see every difference. Nothing leaves the computer before you press the button.

- A file deleted on the computer is in the list, but not ticked. It disappears from the server only when you tick it.
- A new file takes the place of the old one only after all of it has arrived. When a server cannot do that, the app says so and asks first.
- Files that are not for visitors, such as `.git`, `node_modules` and `.env`, are left out. The list is in **Settings of the Website…**

**Send Changes at Once** (menu **Commands**) sends every file as soon as you save it. It stops and asks when somebody has changed the same file on the server, when more than 20 files change at one time, and when something would have to be deleted there.

**History of Sending** shows what was sent and when. The earlier versions from the server stay on the computer for 30 days, up to 500 MB, and **Put Back** returns the chosen one.

Also useful: **Open Website** shows it in the browser, **Terminal on the Server** needs a server with SSH, **Permissions** are in the right-click menu, and with **Panels Walk Together** a folder opened in one panel opens in the other one too.

Some old servers offer only SCP. The app recognizes them and can send a website there. A panel shows them on **macOS** and **Windows**, but not on **Ubuntu**. Sending was tested with trial servers, not yet with a paid web host.

## 30. Moving from Total Commander

**Help → Moving from Total Commander…** brings over your favourite folders and FTP servers. Folders with letters of disks exist only in Windows, so macOS and Ubuntu show them and leave them out. The app only reads the file `wincmd.ini`. It does not read passwords, so you enter them at the first connection. Most keys, from `F3` to `F8`, are the same.

| In Total Commander | In MarGib Files |
|---|---|
| `Ctrl+D`, favourite folders | `⌘P` / `Ctrl+P` twice, then the letter of the bookmark |
| `Space` marks a file | `⇧Space` / `Shift+Space` |
| `Ctrl+L`, sizes of folders | **Commands → Calculate Folder Sizes** |
| `Alt+F1` `Alt+F2`, choice of a disk | The same; on **Ubuntu** `Ctrl+F1` and `Ctrl+F2` |
| `Alt+F7`, searching | `⌥F7` / `Alt+F7`, or `⇧⌘F` / `Ctrl+Shift+F` |
| `F2` reads the folder again | `⌘R` / `Ctrl+R`; `F2` renames |
| `Ctrl+S`, quick filter | Just start typing |
| `Ctrl+F3` to `Ctrl+F6`, sorting | `⌃1` to `⌃6` / `Ctrl+1` to `Ctrl+6` |
| `Shift+F2`, comparing folders | `⌘K` / `Ctrl+K` |

In the settings you can choose the keys **As in Total Commander**. Then `⌃D` / `Ctrl+D` opens the bookmarks, `⌃L` / `Ctrl+L` counts the sizes of folders, and `Space` marks a file.

There are no plugins, no button bars of your own and no comments to files.

---

Something does not work? See [Questions and problems](faq.md).
