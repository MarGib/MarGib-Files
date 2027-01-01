# Changelog

What a user notices in each version. Downloads: [Releases](https://github.com/MarGib/MarGib-Files/releases).

## 3.7.0

A reader for books on macOS, Windows and Ubuntu, and corrections of 3.6.1.

### Reading books

- **Space opens EPUB, MOBI and AZW3** right from the folder, from an archive or from a server.
- **Two views.** Pages one under another as in a PDF, or an open book with leaves that you turn with the mouse. `K` changes the view, and your place in the text stays the same.
- **Six colors of the page:** white, paper, sepia, green, evening and night, changed with `C`, whatever theme the app has.
- **Look of the page:** size and shape of the letters, way of turning, one or two pages, edge of the text.
- **Contents, bookmarks and search**, a list of the books in the folder with their covers, and full screen.
- **Your place is remembered** in the 500 books read last, also under a new name or in another folder. It stays on your computer and can be switched off and cleared.
- **PDF files** have the same bar: page number, zoom, contents, search, bookmarks and copying of text. On Windows they have the page number, zoom and bookmarks, but no contents, search or copying of text.
- **Limits:** books locked by a shop (DRM) do not open, the app shows their cover and says why. FB2 files and CBZ and CBR comics are not supported yet. Books with a fixed layout appear as plain text with pictures.

### Corrections

- **All systems:** a file from an archive that lies in another archive always opens. Before, its copy could sometimes disappear while it was being read.
- **Windows, Ubuntu:** a PDF that does not open is called damaged or protected with a password. Before, the app said that there is no preview for this kind of file.
- **Windows:** `Space` on a folder shows its contents at once. Before, "Opening…" could stay for good.
- **Windows:** the preview no longer keeps a PDF file in use, so it can be deleted, moved and renamed at once.
- **Windows:** the app says that a video is damaged or incomplete when its end was not downloaded.
- **Ubuntu:** the app no longer closes suddenly on computers without a service for screen readers.
- **macOS:** a long message after comparing folders can be seen in full.

## 3.6.1

Corrections of 3.6.0, no new functions. Please update if you use backups to clouds.

### Backups to clouds

- **Important fix: "sent" could be wrong on macOS and Ubuntu.** A backup could go on showing **sent** when a file was missing in the folder of the cloud, after copying was interrupted or after somebody deleted the file there. Now it says **sent** only when every file of the present backup is in that folder and the program of the same cloud has confirmed each one. If you deleted originals because of that word, make sure on the website of the cloud that the files are there.
- **One missing file is enough for "waits".** The app says **copied**, and that everything is copied, only when every file is in the folder of the cloud. Files that wait for your decision count as missing too.
- **macOS:** MEGA with its folder inside the folder of OneDrive no longer shows **sent** when only OneDrive has confirmed the files.
- **macOS:** a file that disappears from the folder of the cloud is copied again. Before, the backup could show **sending** for good.
- **macOS:** the window names the cloud that lacks files and says why, and before the first check after a start it says that the clouds were not checked.
- **macOS:** after a restart the app asks about all copied files again. Freeing the space in iCloud is tried again when it did not work the first time.
- **Ubuntu:** after a start, before the first check, a backup says **not checked yet**, and not **copied**.
- **Windows:** **sent** works with clouds whose program confirms files to Windows, such as OneDrive. In 3.6.0 it never appeared. Google Drive, MEGA and pCloud do not confirm files, so there the app says **copied** at most.
- **Windows:** **After sending keep the copy only in the cloud** frees the space once each file is confirmed. Before, it did nothing.

### macOS

- **Preview:** a photo with a letter such as "ó" in its name is found again after it was renamed, deleted or brought back.
- **Preview:** no empty moment between one photo and the next.
- **Preview:** a photo shows also when its name changed while it was loading.
- **Servers:** when a website sends changes at once, an open panel of the server shows the new size and date by itself.
- **Send Changes at Once:** a file that another program writes again just before its turn waits until it is written. Before, an incomplete version of it could reach the server for a moment.
- **Share…** as a ZIP names a file that cannot be read and asks whether to go on. Before, it left the file out without a word.
- **Packing:** when nothing in a folder can be read, no archive with an empty folder is made.
- **Path:** the app no longer quits when the list of suggested folders changes while you type.
- **First start:** the open disk image of the app is no longer on the list of folders that it asks about.
- **Updates:** where macOS took up to two minutes to open the downloaded file, it takes some seconds from the next update on.

### Ubuntu

- **Send Changes at Once** sends a file of a website only when it has not changed for 0.6 s. In 3.6.0 a file that an editor was still writing could sometimes reach the server, when several files changed at once or the system could not watch so many folders.
- **Packing names all files that cannot be read** and packs the rest. When nothing can be read, no empty archive is made.
- **Sharing a folder**, which goes as one ZIP, asks before it leaves out a file that cannot be read. Before, it left the file out without a word.
- **Sharing files:** the window no longer warns that a copy tells where it was made when the file holds no place.
- **Command line:** `cd "My photos"` works with quotation marks too.
- **Preview:** a photo shows also when its name changed while it was loading.

### Windows

- **Websites, Send Changes at Once:** a folder with more than 20 files that is moved into the website waits for your consent. Before, it went to the server whole, without asking.
- **Websites, Send Changes at Once:** a file that is still being saved always waits until it is quiet, and size and date are compared once more just before sending.
- **Path:** typing a path that no folder can have (`<`, `>`, `|`, or a name that is too long) no longer closes the app. A message appears and the panel stays.
- **Command line:** `cd ~`, `cd ~\folder`, `cd /d D:\`, `cd..` and `cd\` work, and `cd` alone leaves the panel where it is.
- **Preview:** the photo before stays until the next one is ready, and a file that was renamed while it was being read is opened under its new name.
- **Packing** no longer fails at times when one of the files cannot be read. When none can be read, no empty archive is made.
- **Share…** as a ZIP says which files could not be read.
- **Servers:** an open panel of the server reads its list again after a website has sent changes by itself.
- Sizes use the point or comma of the chosen language everywhere.
- The code can also be packed for the Microsoft Store (`windows/Store`).

## 3.6.0

The large version: servers and archives open in a panel like folders, Git has a window of its own, and there are backups to clouds, websites, sharing and faster ways to move around. On macOS, Windows and Ubuntu alike.

### Everyday work

- **Go To…** (`⌘P`, `Ctrl+P`): type a few letters of a name. It finds bookmarks, recent folders, tabs, disks, servers, projects and commands. Pressed twice it shows only the bookmarks, and each of them can have a letter of its own.
- **Recent Folders** (`⌥↓`, `Alt+↓`). The list stays on the computer and can be cleared or turned off.
- **Copy To…** (`⇧F5`, `Shift+F5`) copies or moves to any folder that you type, under new names or only the files that fit a pattern.
- **Conflicts can be decided one by one,** in the same window as before.
- **Selecting by type, and the selection from before** comes back with `/`. Patterns can be joined, leave files out and look at the age: `*.jpg; !copy*; <7d; >10MB`.
- **Open With** and **Properties** are in the menu of the right mouse button.
- **Coming from Total Commander:** the Help menu brings over favourite folders and FTP servers, never the passwords, and lists the keys that differ. Its keys can be chosen in the settings.

### Photos, videos and music

- **Sort a whole folder in one window.** While you look at a file you can rename it and go on to the next one, move it to the Trash, or copy or move it to the other panel, with an undo. A list of files and the details can stand beside it.
- **Fold Other Panel** (`⇧F9`, `Shift+F9`) gives the active one the whole width.
- **Share…** (`⇧⌘S`, `Ctrl+Shift+S`) prepares a copy without the place and the data of the camera, smaller and as JPEG, and opens the messenger, page or mail that you choose. The app sends nothing by itself.
- **Copy Image** puts the picture itself on the clipboard, to paste it into a message or a document.
- **The window for photos from a phone has a clearer layout** and on all systems the table **All files**: search in the names, filter by size, date, folder or **Without a copy**, and tick single files.

### Archives

- **An archive opens like a folder:** ZIP, 7Z, RAR, TAR, ISO, CAB, DEB and others. Look at files, search and copy out only what you need, without unpacking everything.
- **A ZIP can be changed like a folder,** with an undo as long as it is open.
- **Pack as ZIP, 7Z, TAR.GZ, TAR.XZ or TAR.ZST.** A ZIP and a 7Z can have a password.
- Archives in several parts, checking whether an archive is whole, and comparing it with a folder.
- **Names with national letters in old ZIP archives** are read correctly.

### Servers and websites

- **A server opens in a panel like a folder:** SFTP, FTP and FTPS. Copy, move, rename, edit, delete, search, compare and synchronize with the same keys, also from one server to another.
- **A file on a server can be edited in place.** If somebody has changed it in the meantime, the app asks before it overwrites.
- **SFTP logs in with a password, a key or an SSH agent** and knows the names from `~/.ssh/config`. The first connection shows the fingerprint of the server's key. If the key changes later, the app does not connect and says why.
- **Type or paste an address** such as `sftp://user@server/folder` into the path field to open it.
- **A broken connection loses nothing.** Copying connects again by itself, and a large file continues in the middle when the server allows it. Changes that could not be sent stay on the computer and are offered again.
- **Websites:** join a folder with its place on a server. **Compare and Send** shows what differs, and nothing is sent before you agree. The app can also send each file when you save it. The versions from before wait on the computer for 30 days and can be put back.

### Clouds and backups

- **The clouds of this computer are in the sidebar:** Google Drive, OneDrive, Dropbox, Nextcloud, ownCloud, MEGA, pCloud, and other folders that you add.
- **Backup to Clouds…** copies chosen folders into one or several clouds, by hand, every day or after changes. You see everything before the first copy, earlier versions are kept, and the files can be encrypted with a password. The app does not sign in to your accounts.

### Git

- **The branch stands next to the path** in a folder of a repository, and changed files carry a sign. Outside of repositories nothing of it shows.
- **A window for commits, history and branches:** tick files or parts of them, see every changed word, search the history, compare any two versions, and open a folder as it was in an older one.
- **Merging that tells what will happen.** The window names the files that will have a conflict and shows both versions side by side.
- **Undo works there too,** also after a restart, as long as the commits are not on the server.
- **Careful with secrets and with strangers.** Files that may hold a password are not ticked by themselves, and programs that a repository brings run only after you say that you trust it.

### The app

- **You choose where new versions come from:** the author's server, GitHub, or a server or folder of your own. Every file has to carry the author's signature, now on Windows too.
- **The number of the version** is at the bottom of the left panel and in the Help menu. A click looks for a new one.
- **Problem Log** in the Help menu shows what went wrong. It holds no passwords and no contents of files, and it leaves the computer only when you save it and send it yourself.
- **Three more languages: Japanese, Chinese (Simplified) and Korean,** 13 in all. They have not been read by a native speaker yet, so corrections are very welcome.
- Buttons, fields and lists have names for screen readers.

### macOS

- **One window for the access to your folders,** with two ways: Full Disk Access with one switch, or folder by folder.
- **SFTP, FTP and FTPS files can be moved, renamed, edited and deleted.** Before, SFTP opened in Terminal, and on FTP you could only copy.
- **An unknown certificate of an FTPS server** is shown with its fingerprint, and the password is sent only after you accept it.
- **Photos can also come from a folder or a memory card,** with the same verification.
- **A warning on network drives.** Links there can look like ordinary folders, so the app asks before a folder is moved to another disk or deleted for good.
- New files that get a number keep their extension: "New file (1).txt".
- Renaming many files no longer closes the app when a name would end up empty.

### Windows

- **Important fix: undo after copying with Replace** brings the replaced files back. Before, it only removed the new ones, and the old ones stayed in the Recycle Bin.
- **Important fix: a text opened from a phone** can no longer be edited there by mistake. Before, the changes were lost.
- **SFTP opens in a panel** instead of a console window. Files of a server open in their programs, and every save goes back.
- The speed limit of copying is kept also with many small files and after a pause.

### Ubuntu

- **An update of the app waits for the updates of the system,** as long as it takes, and then goes on by itself. Before, it could end with an error.
- **Important fix: a text opened from a phone** can no longer be edited there by mistake. Before, the changes were lost.
- **The window no longer stops while files are being copied** to a busy disk.
- **Saving a text on an FTP or FTPS server** works also when the server cannot set permissions. In 3.2.4 the server kept the old contents.
- Saving a link on a server changes the file it leads to, and the link stays a link.
- A bookmark to a server connects by itself.

### Known issues

- **Ubuntu:** the update from an older version is still done by the older app. If it shows an error with the words "dpkg frontend lock", wait until Ubuntu has finished its own installation, and click **Update and Restart** again.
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

- **macOS:** on a network drive, a link made on the server can look like an ordinary folder. Moving such a folder to another disk, or deleting it for good, can then also take the files of the folder it leads to. Corrected in 3.6.0: the app warns before that.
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
