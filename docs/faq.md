**English** · [Polski](faq.pl.md) · [Back to the main page](../README.md)

# Questions and problems

## Starting

**macOS says that it cannot check the app.**
That is expected at the first launch, because the app has no paid Apple signature. Close the message and choose **System Settings → Privacy & Security → Open Anyway**. [Step by step](installation.md#first-launch)

**There is no "Open Anyway" button.**
It appears only after you have tried to open the app, and disappears after about an hour. Open the app again, close the message and return to Settings.

**Windows shows "Windows protected your PC".**
Click **More info → Run anyway**. The program has no paid certificate.

**Is it safe?**
The complete source code is in this repository, and you can [build the app yourself](../macos/README.md#build-from-source). Download it only from here and [compare the checksum](installation.md#checking-the-download).

## Folders and files

**A folder looks empty or cannot be read on a Mac.**
macOS protects it. Open **MarGib Files → Access to All Folders…** If you once refused, switch the folder on in **System Settings → Privacy & Security → Files and Folders**.

**After an update macOS asks for folder access again.**
macOS connects the permission with the signature of the app, and without a paid certificate the signature changes with each version. Click **Allow** once more; if the question does not appear, open **MarGib Files → Access to All Folders…**

**What does the small cloud next to a file mean?**
The file is only in iCloud, to save space on the Mac. It is downloaded when you open it.

**I replaced a file by mistake.**
Press `⌘Z` or `Ctrl+Z`. The old file is also in the Trash or Recycle Bin. **Sync** on Windows cannot be undone, so look for the old file in the Recycle Bin. Network and some USB disks have none.

**The F keys change the volume or brightness on my Mac.**
Hold `fn`, or switch on **System Settings → Keyboard → Keyboard Shortcuts → Function Keys → Use F1, F2, etc. keys as standard function keys**.

## Phone and player

**My iPhone is not on the list.**
Unlock it, connect the cable and tap **Trust**. Try another cable, because some only charge.

**My Android phone is not on the list (macOS).**
Pull down the notifications, tap the one about USB and choose **Transfer photos (PTP)**.

**Some photos were not copied.**
The list at the end gives the reason. With iCloud Photos and **Optimize iPhone Storage** on, the original can be only in iCloud. Download it on the phone first or take it from iCloud.

**A film does not play.**
The app uses the decoders of your system. On a Mac most DivX and Xvid films, DTS sound, VP8 and WMV need another program; the player offers to open it. On Windows a missing codec, for example HEVC, can be added from the Microsoft Store.

**Subtitles do not appear.**
Put them in the same folder, with a name like the film: `Film.mkv` and `Film.srt`. On a Mac press `C` to choose a file yourself.

## Network

**Can I move files to or from a server?**
Copying works, moving does not. Copy the files, check them and then delete the originals.

**Why are whole folders skipped on FTP?**
FTP transfers handle files only. Pack the folder into a ZIP first.

**Where are my passwords saved?**
Nowhere. You enter the password each time you connect.

## The rest

**Does the app send any data?**
No. There is no telemetry and no account. It asks GitHub whether there is a new version, and otherwise connects only to servers that you enter. On a Mac you can switch the question off in the settings: **Look for new versions by itself**.

**Does it work on Linux?**
No. There are versions for macOS and Windows.

**How do I learn about new versions?**
The app tells you and updates itself when you click. [How it works](installation.md#update). To get an e-mail as well, choose **Watch → Custom → Releases** on GitHub.

**An update did not work.**
The present version stays, so you can go on working. On a Mac the app must be in a folder where you may write, normally Applications. If it fails again, [download the new version](installation.md) and replace the app by hand.

**I found an error.**
[Report it](https://github.com/MarGib/MarGib-Files/issues/new/choose), in English or Polish.
