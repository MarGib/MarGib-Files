# Changelog

What a user notices in each version. Downloads: [Releases](https://github.com/MarGib/MarGib-Files/releases).

## 3.2.5

### Windows

- **SFTP opens in a panel**, like FTP and FTPS, instead of a console window. It logs in with a password, a key or an SSH agent, and knows the names from `.ssh\config`.
- **On a server you work as on a disk:** rename, edit, copy, move, new folder, delete, Quick Look, and also searching in texts, comparing, synchronizing, checksums, ZIP and encryption.
- **Files of a server open in their programs,** and every save goes back. When somebody has changed the file on the server in the meantime, the app asks. Changes that could not be sent are offered again later.
- **A broken connection loses nothing.** A file on the server is replaced only by a whole one, copying connects again by itself, and the panel keeps its list with a button to connect again.
- Servers have a place in the sidebar, with a button that ends the connection.
- The window of photos from a phone is as high as its contents, and the folders stand in columns.
- The speed limit of copying is kept also with many small files and after a pause.

## 3.2.4

### Windows

- **All conflicts in one window.** Before anything is copied, one window lists every file that already exists, with the size and date of both, and asks once: keep both, skip, replace, or replace only older ones.
- **The player shows subtitles and sound tracks from inside a video**, a picture over the time bar and a button that starts from the beginning.
- **The preview pane** shows a frame of a video and a table of data about the file.
- **All shortcuts in one window with a search** (`Shift+F1`), more keys for sorting, and toolbar buttons in the order you choose.
- **Checksums of many files at once.** Paste a sum and the app says which file it fits.
- **Synchronizing looks into subfolders.** Folders that differ inside are listed with the number of differences, and "the same files" is said only when everything was checked. Two files with the same date and different sizes are no longer called newer and older, and neither is chosen.
- Packing and unpacking can be undone. Synchronizing leaves out hidden files and says how many there are.
- Files held over a tab open it, and files can be dropped on a tab or on a place in the sidebar. The width of the sidebar can be changed.
- The next start brings back the sorting, the file under the cursor and the active panel.
- Search can start in another folder. Windows with lists have icons of files, and sizes are aligned.
- Sizes are written the way your language writes them: "540,7 KB" in Polish, "540.7 KB" in English. An empty folder has 0 B, and extensions stand in small letters.
- "Terminal Here" opens Windows Terminal when it is installed.
- When photos and videos go to separate folders, a folder for videos that is already there is used again, also one made by a Mac or Ubuntu, so there are never two.
- New installations start with the same settings as on macOS and Ubuntu. Whatever you have set stays as it is.

## 3.2.3

### On all systems

- **Photos from a phone have a window of their own.** Choose folders, dates and the target, and see at once whether everything fits. Copying runs in the background.
- **Every copy from a phone is verified.** It is read again from the disk and compared with what the phone sent. A report lists each file, also those that could not be copied, and why.
- **Copying from a phone survives any interruption:** a pulled cable, a missing disk, a closed program or a power cut. It goes on in the middle of the same file. A list of files that the phone gave only in part, or empty, is asked for again and never taken for the truth.
- **A phone opens in a panel like a disk,** with its folders and with all photos and videos in one list with filters. `Space` shows a file and `F5` copies it to the other panel, with the same verification.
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
- When Windows cannot show an HEVC video or a HEIC photo, the app says what is missing, and opens the file by itself once it is installed.
- A new list of checksums no longer replaces the one that is already in the folder.
- The list of disks opens in the panel whose button was clicked.

### Ubuntu

- A new file opens in the editor at once.
- Scroll bars are thin.

### Known limits

- Copying from a phone was tested with a real Android phone (Samsung Galaxy S25 Ultra) on Windows. On macOS and Ubuntu it was tested only with simulated phones so far, and on no system yet with a real iPhone.
- On macOS an Android phone shows only the photos and videos in its folders DCIM and Pictures.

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
- Photos and videos from an iPhone, an Android phone (PTP) or a camera over the cable. After a pulled cable copying continues in the middle of the file.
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
