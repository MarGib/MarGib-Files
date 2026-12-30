# Changelog

What a user notices in each version. Downloads: [Releases](https://github.com/MarGib/MarGib-Files/releases).

## 3.3.3

### macOS

- **Go To (`⌘P`).** Type a few letters and open a bookmark, a recent folder, a tab, a disk, a cloud, a server, a project or a command. `⌘↩` opens it in the other panel. Bookmarks can have names and letters of their own: `⌘P` twice and the letter opens one.
- **Copy To (`⇧F5`) and Move To:** any folder, with new names, counters and dates in them, or only the files that fit a pattern. The window shows the result before anything happens.
- **One window for files that exist already**, for disks and servers alike. Decide for all of them, or one by one with both files side by side.
- **Better patterns for selecting:** several at once, with exceptions, sizes and ages, such as `*.jpg; !copy*; <7d`. You can also select all files of one type and bring back the last selection.
- **Open With** in the right-click menu, and `⌥↩` opens the information window of Finder.
- **All clouds in the sidebar:** iCloud Drive, Google Drive, OneDrive, Dropbox, Box, Proton Drive, Nextcloud, ownCloud, MEGA and pCloud are found by themselves, also in unusual places. A folder that was not found can be added by hand.
- Before the app deletes from a cloud, it says that the files also disappear from the account and from other devices.
- **Moving from Total Commander** (Help menu): FTP servers come over, without passwords, and three keys can work as they do there. The help has a short guide to what is elsewhere.

## 3.3.2

### macOS

- **Archives open like folders.** Press `Enter` on a ZIP, 7Z, RAR, TAR, ISO, CAB, DEB and many others and go through it in the panel. Look at files, copy only what you need with `F5`, drag files out and search names in the whole archive. An archive inside another one opens as well.
- **The format stands next to the path** with the number of files, and a lock when there is a password. A click unpacks everything, checks whether the archive is whole, compares it with the other panel, or reads old names in another alphabet.
- **Pack to ZIP, 7Z, TAR.GZ, TAR.XZ and TAR.ZST**, with a password for ZIP. The new archive is read back before it is kept, and nothing is ever overwritten.
- Archives are read by a small separate program, so a damaged one cannot take the app down with it. Files that would land outside of the folder are left out, and the app warns before an archive that would fill the disk.
- Passwords stay in memory only while the archive is open.
- In a folder that can only be read, keys that do nothing there are grey and say why.

## 3.3.1

### macOS

- **One window for pictures, films and music.** Go through a whole folder with `N` and `B`: look, give names, copy, move or throw away without returning to the list. "Save and Next" offers the last name with the next number, and `⌘Z` takes back every step.
- A column shows the other files as small pictures, or the details of the current one: date, camera, lens, length, album, tracks and place.
- **Share (`⇧⌘S`).** The copy of a photo carries neither the place nor the data of the camera, and it is made smaller for sending. HEIC and TIFF become JPEG. The app puts it on the clipboard and opens the messenger, page or e-mail that you choose. It never sends anything by itself.
- Your own places for sharing: choose six, put them in order, add pages and programs.
- **Fold a panel to a narrow strip (`⇧F9`)** to give the other one the whole width. Its tabs, selection and position stay.
- `⌘C` in the preview copies the file, and "Copy Image" the picture itself. Both work with several files.
- Large files from a phone, a server or a cloud folder are never fetched for the preview without a question.
- The names of Git functions in English follow those of other Git programs.
- The manual has chapters about sorting and sharing photos.

## 3.3.0

### macOS

- **Git without a terminal.** In a folder of a repository the branch stands next to the path, and changed files carry a sign. A click on the branch shows everything that can be done with it.
- **A window for the daily work:** choose files or only parts of them, see the changes with every changed word marked, commit, push and pull. Differences on both sides are never joined without a question.
- **History with a graph of the branches.** Search by description, author, changed text or number, compare any two versions, see who changed a line, and look through a folder as it was in an older version.
- **Merging with a preview.** The window says beforehand which files will have a conflict. Both versions stand side by side with the result below, and one button brings back the state before.
- **Commits that are not pushed yet can be put in order**, joined and reworded. For the others there is a safe way back that makes a new commit. Old branches are cleaned up in one list.
- **Undo works in Git too**, and changes can be put aside for later.
- **A line for Git commands** (`⌘L`) with suggestions. Before a command that would lose something it shows what exactly, and says how to get it back.
- Clone a repository or make a new one, keep your projects in the sidebar with the number of changes, and sign in to GitHub in the browser. The app never asks for a password.
- A repository with programs of its own runs them only after you say that you trust it.
- **Names with national letters in old ZIP archives** are read and unpacked correctly.
- **Copy Image** puts the picture itself on the clipboard. In Quick Look `⌘C` copies the file.
- Buttons, fields and lists have names for VoiceOver.
- The app also speaks Japanese, Chinese and Korean. The manual has a chapter about Git, with new pictures.

## 3.2.5

### macOS

- **A server opens in a panel like any other folder.** SFTP, FTP and FTPS have the same keys, tabs, list, menus and filters as a disk. `F5`, `F6`, `F7` and `F8` work in both directions and between two servers, renaming, search and synchronizing work there too.
- **SFTP uses the ssh of macOS**, with your keys, `~/.ssh/config` and `known_hosts`. The first connection shows the fingerprint of the server, and a key that has changed is never accepted silently.
- **Files on a server can be edited in place.** `F4` fetches the file and saving sends it back. If somebody has changed it meanwhile, the app asks first. A version that could not be sent stays safe on this Mac and is offered at the next start, to be sent or discarded.
- **An interrupted transfer goes on where it stopped**, and the new file takes the place of the old one only when it has arrived whole.
- New window for servers: the saved ones on the left, the data on the right.
- **Photos from a phone: a new layout and the view "All files".** One table with search, type, size, date and folder, and with a column that says whether a copy exists and whether it was verified.
- **Photos can also come from a folder or a memory card**, with the same verification.
- New files that get a number keep their extension: "New file (1).txt".
- Renaming many files no longer closes the app when the text to replace would leave a name empty.

## 3.2.4

### macOS

- **The same habits as on Windows and Ubuntu.** The shortcuts with Ctrl work on a Mac as well, `⌃1` to `⌃6` sort, `Esc` leaves the list of all subfolders, a click beside the path lets you type one, and files can be dropped on a tab.
- **Two texts side by side.** Comparing shows both files with their differences marked down to the word, and buttons lead from one to the next.
- **Checksums of many files at once.** Paste a sum and the app says whether it fits, and to which file. A check of a list names every file that changed or is missing.
- **Synchronizing looks into the folders that are on both sides**, to any depth, in the background. A folder that differs inside has its own line with the number of differences, and a double click opens it in both panels. "The same files" is said only when everything was checked.
- **It also says what it leaves out:** files with the same date but another size are listed without a tick, hidden files that differ and links are counted, and a folder that could not be read is named.
- A speed limit for copying, on disks, servers and from a phone.
- Unpacked, split and joined files appear in the other panel. Several entries of a ZIP can be taken out together.
- On a disk without a Trash the app asks before it deletes for good.
- Search can start in another folder, and `Space` previews a result. `N` and `B` go to the next and the previous file in Quick Look and in the player.
- **The question about files that already exist shows every one of them**, also those inside folders ("Trip/photo.jpg"), and marks the newer one in green.
- Search takes a typed folder, its first result is selected at once, and the windows with lists have the same size on all systems.
- Saved servers are a list with the protocol and the address under each name. A click shows the data of a server, a double click connects. "Skip these" also works when files are sent to a server.
- Sizes are written the way your language writes them: "540,7 KB" in Polish, "540.7 KB" in English. Synchronizing and search results are listed by name, and extensions stand in small letters.
- Folders in the sidebar are named in the language of the app. Videos from a phone go into the folder for them that is there already, whatever its name.
- New installations start with a larger window and with sound at 85 %. Whatever you have set stays as it is.

## 3.2.3

### On all systems

- **Photos from a phone have a window of their own.** Choose folders, dates and the target, and see at once whether everything fits. Copying runs in the background.
- **Every copy from a phone is verified.** It is read again from the disk and compared with what the phone sent. A report lists each file, also those that could not be copied, and why.
- **Copying from a phone survives any interruption:** a pulled cable, a missing disk, a closed program or a power cut. It goes on in the middle of the same file. A list of files that the phone gave only in part, or empty, is asked for again and never taken for the truth.
- **A phone opens in a panel like a disk,** with its folders and with all photos and films in one list with filters. `Space` shows a file and `F5` copies it to the other panel, with the same verification.
- **Nothing on the phone is deleted or changed.** This version only copies.
- **The list of disks** next to the path marks the disk of the panel and shows current free space.
- **Tabs** close with a cross, the middle mouse button or a menu, which can also close the others and open again the one closed last.
- Files with the same name that come from different folders and are copied together all stay, also on servers. The next one gets a number, as in "report (1).pdf".

### macOS

- The disk button is new in the panels, also with `⌥F1` and `⌥F2`.
- **Updates keep the access to your folders.** After the update to this version macOS asks once more, and then no longer.
- Cut, Copy and Paste are in the menu of a file, and Music and Movies in the sidebar. Colored icons and the command line are on from the first start, unless you chose otherwise.

### Windows

- `Shift+Space` marks a file and moves on. `+`, `−` and `*` work on every keyboard, also without a number pad.
- When Windows cannot show a HEVC film or a HEIC photo, the app says what is missing, and opens the file by itself once it is installed.
- A new list of checksums no longer replaces the one that is already in the folder.
- The list of disks opens in the panel whose button was clicked.

### Ubuntu

- A new file opens in the editor at once.
- Scroll bars are thin.

### Known limits

- Copying from a phone was tested with a real Android phone (Samsung Galaxy S25 Ultra) on Windows. On macOS and Ubuntu it was tested only with simulated phones so far, and on no system yet with a real iPhone.
- On macOS an Android phone shows only the photos and films in its folders DCIM and Pictures.

### Known issues

- **Synchronize Folders** and **Compare Panels** do not look into subfolders that exist on both sides. When only files inside them differ, the app wrongly says that both sides have the same files. Open such a subfolder in both panels and compare it there. Earlier versions do the same, on all systems. The correction is planned for 3.2.4.

## 3.2.2

### macOS and Windows

- **Sending a file to an FTP or FTPS server no longer puts the old one at risk.** When a file with the same name was already on the server, **Cancel** during the transfer deleted it. Now the new file is sent under a temporary name and takes the place of the old one only when it has arrived whole. After **Cancel** or a lost connection the old file stays as it was. The new file keeps the permissions of the old one; if the server does not allow that, the app says so.

### Ubuntu

- **Corrected an error that could close the program after a click in a menu.** It could happen when the mouse moved right after a click in a submenu, such as the color tags.
- **Two files with the same name no longer replace each other.** When both came from different subfolders and were copied or moved together, the second one quietly took the place of the first. Now the next one gets a number, such as "(1)".
- **Photos of an iPhone (HEIC) open** in Quick Look and in the preview pane. The two packages of Ubuntu that this needs are installed together with the app.

## 3.2.1

The first release under the name MarGib Files, for macOS, Windows and Ubuntu. The Ubuntu version was added to it a little later.

### On all systems

- Two panels with tabs, bookmarks, a clickable path and a sidebar with places, cloud folders, phones and disks. The next start opens the same folders, tabs and files.
- Folders open in milliseconds, also those with 20,000 files. A folder seen before appears at once. `Esc` stops waiting for a disk that does not answer.
- Filtering while you type, patterns such as `*.jpg` and `>10MB`, all files from subfolders in one list.
- Transfer queue with speed, file counts, time left and pause. The computer stays awake until the copy is done.
- A copy gets its final name only when it is complete. When files move to another disk, the originals go only after the copies have been checked. Too little space is reported before copying starts.
- Undo and redo for copying, moving, renaming, new files and the Trash or Recycle Bin, replaced files included.
- Photos and films from an iPhone, an Android phone (PTP) or a camera over the cable. After a pulled cable copying continues in the middle of the file.
- Quick Look and a preview pane.
- One window for reading and editing text and code: line numbers, syntax colors for 29 languages, find and replace with the number of matches and a list of them, regular expressions, sorting and cleaning of lines, JSON and XML formatting, a choice of encoding and line ends. Files up to 50 MB can be edited. The editor warns when another program has changed the file.
- Player that resumes where you stopped, with moving sound bars on a decibel scale and subtitles from the folder: SRT, VTT, ASS, MicroDVD, MPL2 and TMPlayer.
- Files that are only in the cloud carry a mark and are downloaded only when needed (macOS and Windows).
- Search, comparing and synchronizing folders, text comparison, duplicates, renaming many files, folder sizes.
- ZIP, also from files in several folders, checksums, splitting and joining (a missing part is named, and nothing is joined), metadata and EXIF.
- AES-256 encryption in a format shared by all systems (`.mgenc`). A wrong password or a damaged file is always detected.
- FTP and FTPS in a panel, with whole folders in both directions, SFTP, Windows shares. A server password is saved only if you choose it, in the Keychain, the Credential Manager or the keyring of Ubuntu.
- Fifteen themes with text contrast of at least 4.5 : 1. Light: Light, Samurai, Bamboo, Sakura, Sepia, Fjord, Lavender. Dark: Dark, Dark Ocean, Dracula, Solarized Dark, High Contrast, Matrix, Orange. In between: Sahara. One more choice follows the system. All windows take the colors of the theme.
- Menus and settings in the same order on all systems. Changes in the settings apply at once.
- Ten complete languages: English, Polish, German, French, Italian, Spanish, Dutch, Portuguese (Brazil), Czech, Ukrainian. The first start uses the language of the system.
- A manual inside the app (`F1`) with every function, button and shortcut, a search field and a page about the author and license.
- New versions are found by themselves and installed when you click. The file is checked first, and on macOS and Windows the old version comes back if the new one does not start.

### Only on macOS

- One disk image for Apple Silicon and Intel. The app offers to move itself to Applications.
- One window for access to all protected folders.
- All conflicts in one window, a speed graph in the transfer queue.
- Player: MKV, WebM and some AVI files through the app's own reader, subtitles and sound tracks from inside the file, a picture over the time bar.
- Color tags are Finder tags.

### Only on Windows

- One portable file of 1 MB.
- A list of disks for each panel (`Alt+F1`, `Alt+F2`) and a limit of the copying speed.
- An unknown certificate of an FTPS server is shown and needs your consent.

### Only on Ubuntu

- A package of 1.5 MB for Ubuntu 24.04 and newer on 64-bit Intel and AMD computers.
- Updates are installed without a password, and only when the author signed them.
- SFTP opens in a panel, like FTP. Files can also be moved to and from a server.
- All conflicts in one window. A list of disks for each panel (`Ctrl+F1`, `Ctrl+F2`) and a limit of the copying speed.
- Player: MKV, WebM, AVI, WMV, FLV, MPG and MTS as well, subtitles and sound tracks from inside the file.
- The column with attributes shows the permissions of Linux.

### Known limits

- The app carries no paid Apple or Microsoft signature, so macOS and Windows warn at the first launch. [What to do](docs/installation.md)
- For the same reason macOS asks for access to folders again after every update.
- On macOS and Windows moving to and from a server is not supported; copying is.
- Ubuntu asks about an unknown certificate of an FTPS server at every connection.
- Photo import over the cable was tested with simulated phones.
