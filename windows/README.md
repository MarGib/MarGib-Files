> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for Windows

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation and first launch](../docs/installation.md#windows), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

![MarGib Files on Windows](screenshots/preview.gif)

## At a glance

| | |
|---|---|
| **System** | Windows 10 or 11 |
| **Program** | one portable `.exe` of about 0.4 MB |
| **Built with** | C#, WPF and .NET Framework 4.8, which Windows normally already contains |
| **Signature** | none, so [SmartScreen may ask once](../docs/installation.md#first-launch-1) |
| **Updates** | from GitHub releases, checked at each start; the file must match the SHA-256 digest that GitHub gives for it |
| **Settings** | `%LocalAppData%\MarGibFiles`: settings, bookmarks, tags, macros and FTP sites, without passwords |

| Preview pane | Compared folders | Light theme |
|---|---|---|
| ![Preview pane](screenshots/03-preview-pane.png) | ![Compared folders](screenshots/02-compare.png) | ![Light theme](screenshots/04-light-mode.png) |

## What each part uses

No libraries are bundled. Everything comes from Windows or .NET.

| Function | Implementation |
|---|---|
| Interface | WPF |
| ZIP | `System.IO.Compression` |
| FTP and FTPS | `System.Net.FtpWebRequest` |
| SFTP | OpenSSH `sftp.exe` from Windows |
| Checksums and AES-256 | `System.Security.Cryptography` |
| Recycle Bin | `Microsoft.VisualBasic.FileIO` |
| Sound and video | WPF `MediaElement` and Media Foundation; the formats depend on the codecs in Windows |

## The code

| Path | Contents |
|---|---|
| [`MainWindow.xaml`](MainWindow.xaml), [`MainWindow.xaml.cs`](MainWindow.xaml.cs) | Window, panels, menus, shortcuts |
| [`Services`](Services) | Files, transfers, history, search, player, editor, archives, FTP, photo import |
| [`Models`](Models) | Data of files, tabs and transfers |

## Build from source

Needs the [.NET SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet build MarGibFiles.csproj -c Release -o publish\ultra-portable
```

## Limits

- FTP transfers files, not whole folders. SFTP opens in a console window.
- Photo import reads drives with a letter, not phones connected over MTP.
- **Sync** cannot be undone. Replaced files go to the Recycle Bin where the disk has one.
- The main menus, sidebar, main buttons and columns are in all ten languages; the other windows, messages and the manual in English and Polish.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
