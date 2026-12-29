# Changelog

What a user notices in each version. Downloads: [Releases](https://github.com/MarGib/MarGib-Files/releases).

## 3.3.0

Git in the panels and in a window of its own, on macOS, Windows and Ubuntu. Outside of repositories nothing of it shows.

### On all systems

- **The branch stands next to the path** in a folder of a Git repository, with the number of changed files and of commits to push and pull. Changed files carry a sign, and ignored ones are dimmed. A click on the branch opens the commands.
- **A window for commits.** Tick files or only parts of them, see every changed word, commit and push. The last commit can be corrected as long as it is not on the server.
- **History as a graph of the branches.** Search by message, author, changed text or number, compare any two versions side by side, and see who changed a line.
- **A folder as it was.** Any older version opens in a panel, to look at, search and copy from.
- **Merging that tells what will happen.** With Git 2.38 or newer the window names the files that will have a conflict. Both versions stand side by side with the result below, and one button brings back the state before.
- **Undo works in the Git window too,** also after a restart, as long as the commits are not on the server. Commits that are not there yet can be put in order, joined and reworded. For the others a new commit takes the changes back.
- **Put aside for later,** cleaning up of merged branches, cloning, new repositories, and your projects in the sidebar.
- **A line for Git commands** (`⌘L`, `Ctrl+L`) with suggestions. Before a command that would lose something, the app shows what exactly.
- **Careful with secrets and with strangers.** Files that may hold a password or a key are not ticked by themselves. Programs that a repository brings run only after you say that you trust it. The app never asks for your password.
- **Three more languages: Japanese, Chinese (Simplified) and Korean,** in the windows and in the manual. They have not been read by a native speaker yet, so corrections are very welcome.
- **Names with national letters in old ZIP archives** are read and unpacked correctly when they were written in the language of the app.
- **Copy Image** puts the picture itself on the clipboard, to paste it into a message or a document.
- Buttons, fields and lists have names for screen readers.

### macOS

- **One window for the access to your folders,** with two ways: Full Disk Access with one switch, where a small window shows what to click, or folder by folder.

## 3.2.5

A server now opens in a panel like any other folder: SFTP, FTP and FTPS, on macOS, Windows and Ubuntu.

### On all systems

- **You work on a server as on a disk.** Copy, move, rename, edit, delete, search, compare and synchronize, with the same keys. Files can also be copied from one server to another.
- **A file on a server can be edited in place.** `F4` opens it and saving sends it back. If somebody has changed it in the meantime, the app asks what to do: cancel, save under another name or overwrite.
- **SFTP logs in with a password, a key or an SSH agent** and knows the names from your `~/.ssh/config`. The first connection shows the fingerprint of the server's key. If that key changes later, the app does not connect and says why.
- **Type or paste an address** such as `sftp://user@server/folder` into the path field to open it.
- **Connected servers have their own place in the sidebar,** with a button that disconnects.
- **A broken connection loses nothing.** Copying connects again by itself and waits for you when the server stays away. A large file continues in the middle when the server allows it. The panel keeps its list, with a button to connect again.
- **A change that could not be sent to a server is not lost.** It stays on the computer, and the app offers to send it again, also after a restart. **Discard Changes** deletes it when you do not need it.
- **The window for photos from a phone has a clearer layout,** and all three systems now have its table **All files**: search in the names, filter by size, date, folder or **Without a copy**, and tick single files.

### macOS

- **SFTP, FTP and FTPS files can now be moved, renamed, edited and deleted.** Before, SFTP opened in Terminal, and on FTP you could only copy.
- **An unknown certificate of an FTPS server** is shown with its fingerprint, and the password is sent only after you accept it. The app remembers the answer and warns when the certificate changes.
- **Photos can also come from a folder or a memory card,** with the same verification: **Choose…** next to **From where**.
- **A warning on network drives.** Links there can look like ordinary folders, so the app asks before a folder is moved to another disk or deleted for good.
- New window for servers: the saved ones on the left, the details on the right.
- New files that get a number keep their extension: "New file (1).txt".
- Renaming many files no longer closes the app when a name would end up empty.

### Windows

- **SFTP opens in a panel** instead of a console window, and FTP files can now be moved, renamed, edited and deleted too.
- **Files of a server open in their programs,** and every save goes back.
- Checksums, ZIP and encryption work on files of a server too.
- The window for photos from a phone is as high as its contents, and the folders stand in columns.
- The speed limit of copying is kept also with many small files and after a pause.

### Ubuntu

- **An update of the app waits for the updates of the system.** When Ubuntu is just installing something, the app waits as long as it takes, and you can go on working. Then it installs the new version by itself, also after the app was closed and opened again, and without a second download. Before, it could end with an error.
- Servers opened in a panel before, too. New are the rest of the points above. Over FTP an interrupted file starts from the beginning; over SFTP and from Windows shares it continues.
- **Saving a text on an FTP or FTPS server works also when the server cannot set permissions.** In 3.2.4 the editor showed an error there, and the server kept the old contents.
- When a server does not offer the encryption of FTPS, the app says so. No password is sent then.
- **SFTP asks in plain words.** The password of a key and a one-time code are asked for by their names, and a changed key of the server is refused with an explanation.
- A bookmark to a server connects by itself, and a copied path of a file on a server is its address, without the password.
- Saving a link on a server changes the file it leads to, and the link stays a link.
- The speed limit of copying counts from the moment you set it.

### Known issues

- **Ubuntu:** the update from an older version to 3.2.5 is still done by the older app. If it shows an error with the words "dpkg frontend lock", wait until Ubuntu has finished its own installation, and click **Update and Restart** again.
- **Windows 10:** SFTP was checked on Windows 11 only. With the older OpenSSH of Windows 10 a password may not work; log in with a key then.
- **Ubuntu:** when the connection to a server breaks at the moment the app checks a file that is being moved, the file can stay under a name like "report (1).pdf". The app tries to give the name back for 30 seconds and then shows the full path. The file itself is safe.

## 3.2.4

The three versions now have the same functions and the same look: each function in the best form that one of them had.

### On all systems

- **Important fix: a file is never replaced by itself.** When both panels led to the same place in different ways, for example through a link or a network drive, moving a file with `F6` and **Replace** put it in the Trash, or deleted it for good where there is no Trash. Now the file stays. Please update before you move files between such folders.
- **Synchronizing looks into the folders that are on both sides,** on every level and in the background. A folder that differs inside has its own row with the number of differences, and a double click opens it in both panels. Before, the app could wrongly say that both sides have the same files when only files in subfolders differed.
- **"The same files" is said only when everything was checked.** Hidden files that differ, links that were not followed and folders that could not be read are named. **Compare Panels** says when the contents of common folders were not compared.
- **Two files with the same date and different sizes are not ticked** when synchronizing, because nobody knows which one is right.
- **One window asks about all files that already exist,** also those inside folders, and marks the newer one.
- **Checksums of many files at once.** Paste a sum, and the app says which file it fits. A check of a list names every file that changed or is missing.
- `N` and `B` go to the next and the previous file in Quick Look and in the player.
- `F2` with many marked files opens the window for renaming many files, which finds text in any letter case.
- Files held over a tab open it, and files can be dropped on a tab.
- Search can start in another folder.
- Sizes are written the way your language writes them: "540.7 KB" in English, "540,7 KB" in Polish.
- Windows with lists have one size, icons of files and numbers aligned to the right.
- Photos and videos copied from a phone to separate folders use the folder for videos that is already there, also one made on another system.
- New installations start with the same settings on all systems. What you have set yourself stays as it is.

### macOS

- **Two texts side by side.** Comparing marks the differences down to the word, and buttons lead from one to the next.
- **The shortcuts of Windows and Ubuntu work with `⌃` too.** `⌃1` to `⌃6` sort, `Esc` leaves the list of all subfolders, and a click beside the path lets you type one.
- A limit of the copying speed, on disks, servers and from a phone.
- Unpacked, split and joined files appear in the other panel. Several files of a ZIP can be taken out together.
- On a disk without a Trash the app asks before it deletes for good.
- Moving with `F6` works on WebDAV disks. Before, the original stayed and the app showed an error.
- Saved servers are a list with their addresses, and a double click connects.
- Folders in the sidebar are named in the language of the app.

### Windows

- **Important fix: moving a link to a folder with `F6` no longer moves the files of the folder it leads to.** It happened when the target was on another disk or already had a folder with this name. Now the link is skipped, and the app says so.
- **A warning on network drives.** Links there can look like ordinary folders, so the app asks before a folder is deleted or moved, and **Cancel** is the default.
- Moving a folder onto itself in two ways no longer deletes its empty subfolders, and the search for duplicates no longer shows one file as two.
- **Subtitles and sound tracks from inside a video,** a picture over the time bar and a button that starts from the beginning.
- **All conflicts in one window** instead of one question after another.
- `Ctrl+1` to `Ctrl+6` sort, `Ctrl+F9` hides the command line and `Ctrl+Shift+F9` the toolbar.
- The preview pane shows a table with data about the file and a frame of a video.
- A window with all shortcuts and a search (`Shift+F1`), and toolbar buttons in the order you choose.
- Packing and unpacking can be undone.
- The next start brings back the sorting, the file under the cursor and the active panel. The width of the sidebar can be changed.
- The text editor has the same two buttons as on macOS, **Tidy Up** and **Aa**.
- **Terminal Here** opens Windows Terminal when it is installed.

### Ubuntu

- **Important fix: deleting or moving a folder on an SFTP or FTP server no longer reaches outside of it.** When the folder held a link to another folder, the files of that other folder were deleted too. Now only the link is removed. Update before you delete or move folders from a server. Folders on the disks of the computer were not affected.
- **Windows shares (SMB) do not tell links from folders.** The app now warns before a folder there is deleted or moved, and **Cancel** is the default. If you agree, it may still follow a link to another folder.
- Moving files from one server to another works.
- A picture over the time bar of the player, and a frame of a video in the preview pane, with a table of data about the file.
- `Ctrl+1` to `Ctrl+6` sort, `Ctrl+F9` hides the command line and `Ctrl+Shift+F9` the toolbar. When typing does not filter, a letter jumps to a name.
- A window with all shortcuts and a search (`Shift+F1`), and toolbar buttons in the order you choose.
- Packing and unpacking can be undone.
- The next start brings back the sorting, the file under the cursor and the active panel. The width of the sidebar can be changed.

### Known issues

- **macOS:** on a network drive, a link made on the server can look like an ordinary folder. Moving such a folder to another disk, or deleting it for good, can then also take the files of the folder it leads to. Corrected in 3.2.5: the app warns before that.
- **Ubuntu:** when the connection to a server breaks at the moment the app checks a file that is being moved, the file can stay under a name like "report (1).pdf". The app tries to give the name back for 30 seconds and then shows the full path. The file itself is safe.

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

- **Synchronize Folders** and **Compare Panels** do not look into subfolders that exist on both sides. When only files inside them differ, the app wrongly says that both sides have the same files. Open such a subfolder in both panels and compare it there. Earlier versions do the same, on all systems. Corrected in 3.2.4.
- **Ubuntu:** deleting or moving a folder on an SFTP, FTP or SMB server also deletes the files of folders that it links to. Versions 3.2.1 and 3.2.2 do the same. Corrected in 3.2.4 for SFTP and FTP; for SMB the app warns first.
- **Windows:** moving a link to a folder to another disk, or onto a folder with the same name, moves the files of the folder it leads to. Versions 3.2.1 and 3.2.2 do the same. Corrected in 3.2.4.
- **All systems:** when both panels lead to the same place in different ways, moving a file onto itself with **Replace** puts it in the Trash, or deletes it for good where there is no Trash. Corrected in 3.2.4.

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
