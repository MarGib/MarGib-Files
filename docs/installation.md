**English** · [Polski](installation.pl.md) · [Back to the main page](../README.md)

# Installation

- [macOS](#macos): [install](#install), [first launch](#first-launch), [folder access](#access-to-folders), [update](#update), [remove](#remove)
- [Windows](#windows): [first launch](#first-launch-1), [update](#update-1), [remove](#remove-1)
- [Ubuntu](#ubuntu): [install](#install-on-ubuntu), [update](#update-2), [remove](#remove-2)
- [Checking the download](#checking-the-download)

## macOS

Needs macOS 13 or newer. One file works on Apple Silicon and Intel.

### Install

1. Download [MarGibFiles-macOS.dmg](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg) and open it. The first time macOS stops it: see [First launch](#first-launch).
2. Drag **MarGib Files** onto **Applications**.

If you open the app straight from the disk image, it offers to move itself to Applications.

<img src="../macos/screenshots/19-install.png" width="560" alt="Disk image with an arrow to the Applications folder">

### First launch

macOS stops the download and the app separately, so you allow both, once. In short: open it, click **Done**, then **System Settings → Privacy & Security → Open Anyway**, and once more **Open Anyway**.

**Why does this warning appear?** Apple checks only the apps of authors who have a paid account with it. I do not have one yet, so macOS already stops the file `MarGibFiles-macOS.dmg` itself, and says that Apple could not verify that it is safe. This does not mean that something bad was found in it. If you are not sure, or the message says that the file will damage your computer, do not open it.

Do not turn off the protection of your system, there is no need to. You allow only this one app. In an older macOS the windows may look a little different. The signature from Apple is planned.

**Why twice?** macOS checks the downloaded `.dmg` file and the app inside it separately. That is why you go the same way twice: first for the file, then for the app.

#### The first time: the downloaded file

1. Open `MarGibFiles-macOS.dmg`. In the warning click **Done**. Do not click “Move to Trash” (or “Move to Bin”), or you throw the downloaded file away.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**, to the name `MarGibFiles-macOS.dmg`. Click **Open Anyway** next to it. The button stays there for about an hour. If it is gone, open the file once more.
3. A second window appears. Click **Open Anyway** here too. Leave the blue button “Move to Trash” alone. Confirm with Touch ID or your password.
4. In the window that opens, drag **MarGib Files** onto **Applications**.

#### The second time: the app

1. Open **MarGib Files** from Applications. In the warning click **Done** again. Do not click “Move to Trash”, or you throw the app away.
2. Go back to **System Settings → Privacy & Security** and scroll down. Now the name **MarGib Files** is there. Click **Open Anyway** next to it.
3. In the second window click **Open Anyway** once more, not the blue “Move to Trash”. Confirm with Touch ID or your password.
4. The app opens and asks which folders it may open. Next time it opens straight away.

**Did something land in the Trash?** No harm done. Open the Trash and move the downloaded file back to Downloads, or the app back to Applications. You can also download the file from the main page again.

From now on the app opens normally. If you install a newer version by hand, macOS may ask again.

If you prefer, [build the app yourself](../macos/README.md#build-from-source): an app built on your own Mac is not blocked.

### Access to folders

macOS protects Desktop, Documents, Downloads, external disks and some other places. The first start shows one window with two ways:

- **Full Disk Access** is one switch for everything, also for disks that you connect later. Click **Open Settings**; a small window shows what to click there, and the app then opens again by itself. This also covers the data of Mail and Safari.
- **Folder by folder:** click **Allow Folders**, then **Allow** in each question of macOS. The app sees only what you have allowed.

<img src="../macos/screenshots/13-folder-access.png" width="460" alt="Folder access">

- You can return to this window: menu **MarGib Files → Access to All Folders…**
- macOS asks about each folder only once. If you refused, open **System Settings → Privacy & Security → Files and Folders** and switch the folder on there.

### Update

The app looks for a new version when it starts and then every few hours. When there is one, a bar appears above the panels and waits for you. Click **Update and Restart**: the app downloads the new version, checks that it is signed by the author, and opens again with the same folders, tabs, theme and settings.

- Copying that is under way is finished first.
- The app is updated where it lies, in Applications or in another folder where you may write. If you opened it straight from the disk image, drag it to a folder first.
- If the new version does not start, the previous one comes back.
- To look right away, choose **Check for Updates…** in the **MarGib Files** or **Help** menu. To switch the checking off, clear **Look for new versions by itself** in the settings.

**From version 3.2.3 on, an update keeps the access to your folders.** After an update from an older version macOS asks about them once more: click **Allow**.

You can also update by hand: quit the app, download the new disk image, drag the app to Applications and choose **Replace**.

### Remove

Move the app from Applications to the Trash. To remove the settings as well, run this in Terminal:

```bash
defaults delete com.margib.MarGibFiles
```

Your own translation files, if you added any, are in `~/Library/Application Support/MarGib Files`.

## Windows

Needs Windows 10 or 11 with .NET Framework 4.8, which both systems normally already contain. There is no installer: the program is one file.

1. Download [MarGibFiles.exe](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe).
2. Put it in any folder, for example `C:\Tools`, or on a USB stick.
3. Double-click it. Right-click its taskbar icon to pin it.

### First launch

The program has no paid certificate, so SmartScreen may show **Windows protected your PC**. Click **More info**, then **Run anyway**.

### Update

The program looks for a new version when it starts and then every six hours. When there is one, a button at the top of the window says so and waits for you. Click it and choose **Update and Restart**: the program downloads the new file, checks the signature of the author and opens again with the same folders, tabs, theme and settings.

- Copying that is under way is finished first.
- When the signature is wrong, nothing changes.
- If the new version does not start, the previous one comes back.
- To look right away, choose **Help → Check for Updates…** To switch the checking off, clear **Look for new versions by itself** in the settings.

If the program is in a folder where you may not write, close it and replace the file by hand.

### Remove

Delete `MarGibFiles.exe`. The settings are in `%LocalAppData%\MarGibFiles`; delete that folder to remove them too. Server passwords, if you saved any, are in the Credential Manager of Windows. Your own translation files are in the folder `lang` next to the program.

## Ubuntu

Needs Ubuntu 24.04 or newer on a 64-bit Intel or AMD computer.

### Install on Ubuntu

1. Download [MarGibFiles-Ubuntu-amd64.deb](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb).
2. Open Terminal in the folder with the file, usually Downloads, and install it:

   ```bash
   cd ~/Downloads
   sudo apt install ./MarGibFiles-Ubuntu-amd64.deb
   ```

3. Open **MarGib Files** from the list of apps.

`apt` also brings what the player and the servers need: codecs for videos and music, and the Ubuntu components for FTP, SFTP and SMB. That is why it is better than `dpkg`, which installs the app alone. The `./` before the name is needed. A note at the end that the download was performed "unsandboxed" is harmless.

### Update

The app looks for a new version when it starts and then every four hours. When there is one, a bar appears above the panels and waits for you. Click **Update and Restart**: the app downloads the new version, checks the signature of the author, installs it **without asking for a password** and opens again with the same folders, tabs, theme and settings.

- Copying that is under way is finished first.
- Only a newer package signed by the author can be installed this way. When the signature is wrong, nothing changes.
- When the system is just installing its own updates, the app waits until they end, even if that takes an hour. You can go on working, only do not turn the computer off. Then the app installs the new version by itself, also after it was closed and opened again. After a long wait it does not restart on its own: click **Restart Now**, or the new version opens the next time.
- Versions before 3.6.0 cannot wait like this. If you see an error with the words "dpkg frontend lock", wait until Ubuntu has finished, and click **Update and Restart** again.
- If the power goes off during the installation, the app says at the next start which command finishes it.
- To look right away, choose **Help → Check for Updates…** To switch the checking off, clear **Look for new versions by itself** in the settings.

You can also update by hand: download the new package and install it with the same command.

### Remove

```bash
sudo apt remove margib-files
```

The settings are in `~/.config/margib-files` and `~/.local/share/margib-files`; delete these folders to remove them too. Server passwords, if you saved any, are in the keyring of Ubuntu.

## Checking the download

Each [release](https://github.com/MarGib/MarGib-Files/releases) lists SHA-256 checksums. Compare them with your file:

```bash
shasum -a 256 ~/Downloads/MarGibFiles-macOS.dmg
```

```powershell
Get-FileHash .\MarGibFiles.exe -Algorithm SHA256
```

```bash
sha256sum ~/Downloads/MarGibFiles-Ubuntu-amd64.deb
```

The commands are for macOS, Windows and Ubuntu, in this order.

Next: [User guide](guide.md)
