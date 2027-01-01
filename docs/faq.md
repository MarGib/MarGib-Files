**English** · [Polski](faq.pl.md) · [Back to the main page](../README.md)

# Questions and problems

## Starting

**macOS says that it cannot check the app.**
That is expected at the first launch, because the app has no paid Apple signature. It stops the downloaded file and the app separately, so you allow twice: close the message with **Done**, then choose **System Settings → Privacy & Security → Open Anyway**. [Step by step](installation.md#first-launch)

**There is no "Open Anyway" button.**
It appears only after you have tried to open the file, and disappears after about an hour. Open the file or the app again, close the message and return to Settings.

**Windows shows "Windows protected your PC".**
Click **More info → Run anyway**. The program has no paid certificate.

**Is it safe?**
The complete source code is in this repository, and you can [build the app yourself](../macos/README.md#build-from-source). Download it only from here and [compare the checksum](installation.md#checking-the-download).

## Folders and files

**A folder looks empty or cannot be read on a Mac.**
macOS protects it. Open **MarGib Files → Access to All Folders…** If you once refused, switch the folder on in **System Settings → Privacy & Security → Files and Folders**.

**After an update macOS asks for folder access again.**
This happens once, after an update from a version older than 3.2.3. Later updates keep the access. Click **Allow**; if the question does not appear, open **MarGib Files → Access to All Folders…**

**My MEGA or pCloud is not in the sidebar.**
Check first that its program is running and signed in. MEGA synchronizes a folder that you choose; if it is still missing, right-click the heading **Clouds** and add that folder. pCloud appears as the disk **pCloud Drive** and only while its program is running. [More about clouds](guide.md#11-clouds)

**What does the small cloud next to a file mean?**
The file is only in the cloud, for example iCloud or OneDrive, to save space on the computer. It is downloaded when you open or copy it.

**I replaced a file by mistake.**
Press `⌘Z` or `Ctrl+Z`. The old file is also in the Trash or Recycle Bin. Network and some USB disks have none.

**The F keys change the volume or brightness.**
Hold `fn`. On many laptops with Windows or Ubuntu `Fn+Esc` switches the keys over for good. On a Mac you can switch on **System Settings → Keyboard → Keyboard Shortcuts → Function Keys → Use F1, F2, etc. keys as standard function keys**.

## Phone and player

**My iPhone is not on the list.**
Unlock it, connect the cable and tap **Trust**. Try another cable, because some only charge.

**My Android phone is not on the list.**
Pull down the notifications, tap the one about USB and choose **File transfer** on Windows and Ubuntu, or **Transfer photos (PTP)** on a Mac. Try another cable too, because some only charge.

**On a Mac I do not see all folders of my Android phone.**
Over PTP the phone shows a Mac only the photos and videos in DCIM and Pictures. Windows and Ubuntu show the other folders too.

**Can I free space on the phone with the app?**
Not yet. This version only copies and never deletes or changes anything on the phone.

**Copying from the phone was interrupted.**
Nothing is lost. Connect the phone again, and copying goes on in the middle of the same file. If the program was closed, start it again; on macOS and Ubuntu click **Finish** in the sidebar if copying does not start by itself. [More](guide.md#copying-photos-and-videos)

**Some photos were not copied.**
The report at the end gives the reason. With iCloud Photos and **Optimize iPhone Storage** on, the original can be only in iCloud. Download it on the phone first or take it from iCloud.

**A video does not play.**
The app uses the decoders of your system. On a Mac most DivX and Xvid videos, DTS sound, VP8 and WMV need another program, and on Windows a codec can be missing, for example HEVC, which the Microsoft Store has. On Ubuntu the codecs come with the app when you install it with `apt`; when one is missing, the player shows the command that adds it. The player offers to open such a video in another program.

**Subtitles do not appear.**
Put them in the same folder, with a name like the video: `Film.mkv` and `Film.srt`. Press `C` to choose a file yourself.

**A book does not open.**
Books bought with a lock of the shop (DRM) open only in the program of that shop. MarGib Files shows their cover and title and does not get around the lock. Books without it, and those with a watermark, open normally. FB2 files and CBZ and CBR comics are not supported yet.

**Where does the app keep my place in a book?**
Only on your computer. It does not go to another one. In the settings you can switch off **Remember the place in books** and clear the places and bookmarks. [More](guide.md#reading-books-and-pdf-files)

## Network

**Can I move files to or from a server?**
Yes, since version 3.6.0 on all systems. A server opens in a panel, and `F6` moves files there as on a disk. [Working on a server](guide.md#working-on-a-server)

**Can I get back a file that I deleted on a server?**
Not with the app. A server has no Trash, so the app asks before it deletes. Perhaps the owner of the server has a backup.

**The app says that the key of my SFTP server has changed.**
The server may have been installed anew, or another computer pretends to be it. Ask the owner of the server for the present fingerprint before you connect.

**The app says that the certificate of my server is unknown.**
The app shows the fingerprint of the certificate and sends your password only after you accept it. Compare the fingerprint with the one from the owner of the server.

**Ubuntu asks about the certificate of my server every time.**
The component of Ubuntu that connects to FTPS servers does not remember your consent. Compare the fingerprint and accept it again.

**Where are my passwords saved?**
Nowhere, unless you choose it. Then they are in the Keychain on a Mac and in the Credential Manager on Windows and in the keyring on Ubuntu, never in the files of the app.

## Git

**I do not see Git in my folder.**
It appears only in the folder of a repository and its subfolders. Check also the setting **Show Git in folders**.

**The path says that Git is not installed.**
The app uses the Git of your system. Click the label, and the app helps to install it. On a Mac the installation from Apple can take a quarter of an hour.

**GitHub does not let me in.**
GitHub does not accept the password of the account in Git. Sign in with the browser when the app or Git offers it, or use an SSH key. With a key the address of the repository has to begin with `git@github.com:`.

**Why does the app ask whether I trust a repository?**
The repository has programs or settings of its own that Git would run on your computer. If you do not know who made it, do not agree; you can still look at the files.

**I have undone too much, or a commit has disappeared.**
Press `⌘Z` or `Ctrl+Z` in the Git window. Changes that you put aside wait there on the left.

## The rest

**Does the app send any data?**
No. There is no telemetry and no account. The app connects only to servers that you enter, to the server of a Git repository when you click, and to the places where it looks for new versions. You choose those in the settings, and you can switch the search off: **Look for new versions by itself**. Sharing only prepares a copy; you send it yourself. Backups go into the folders of your clouds, and the programs of those clouds send them.

**Does it work on Linux?**
Yes, on Ubuntu 24.04 and newer, on 64-bit Intel and AMD computers. [Installation](installation.md#ubuntu). Other distributions and ARM computers have not been tested.

**How do I learn about new versions?**
The app tells you and updates itself when you click. [How it works](installation.md#update). To get an e-mail as well, choose **Watch → Custom → Releases** on GitHub.

**An update did not work.**
The present version stays, so you can go on working. The app must be in a folder where you may write, on a Mac normally Applications. On Ubuntu an error with the words "dpkg frontend lock" means that the system is installing its own updates: wait until it has finished, and click again. Since version 3.6.0 the app waits by itself. If it fails again, [download the new version](installation.md) and replace the app by hand.

**I found an error.**
[Report it](https://github.com/MarGib/MarGib-Files/issues/new/choose), in English or Polish. **Help → Problem Log → Save As…** makes a file that you can attach. With **Hide names** it holds no names of your files and folders.
