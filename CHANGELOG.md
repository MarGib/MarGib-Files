# Changelog

What a user notices in each version. Downloads: [Releases](https://github.com/MarGib/MarGib-Files/releases).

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

### macOS

- **Photos from a phone have a window of their own.** Choose folders, dates and the target, and see at once whether everything fits. Every copy is read again from the disk and compared with what the phone sent, and a report lists each file, also those that could not be copied.
- **Copying from a phone goes on after any interruption:** a pulled cable, a missing disk, a closed program or a power cut. A phone that comes back and shows only a part of its files is asked again. An empty list, which some phones give while another program reads from them, is never taken for "no photos": the app says so and asks again. This version deletes nothing from a phone.
- **A phone opens in a panel like a disk**, with all photos and films in one list, filters, Quick Look and `F5`.
- **A disk button in every panel** lists the disks with their free space, also with `⌥F1` and `⌥F2`.
- Tabs close with a cross, the middle button or a menu, and a closed tab opens again.
- Cut, Copy and Paste are in the menu of a file. Colored icons and the command line are on from the first start, unless you chose otherwise. Music and Movies are in the sidebar.
- Copies are numbered as on the other systems: "report (1).pdf".
- **Two files with the same name no longer replace each other** when they come from different subfolders and are copied together, on disks and on servers.
- **Updates keep the access to your folders.** After the update to this version macOS asks once more, and then no longer.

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
