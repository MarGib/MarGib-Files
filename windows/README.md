> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for Windows

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation and first launch](../docs/installation.md#windows), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

![MarGib Files on Windows](screenshots/preview.gif)

## At a glance

| | |
|---|---|
| **System** | Windows 10 or 11 |
| **Version** | 3.0.1, one portable `.exe` of about 0.4 MB |
| **Built with** | C#, WPF and .NET Framework 4.8, which Windows normally already contains |
| **Signature** | none, so [SmartScreen may ask once](../docs/installation.md#first-launch-1) |
| **Updates** | from GitHub releases, checked at each start; there is no signature check, only a check that the file is a program |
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
- **Sync** overwrites older files without the Recycle Bin.
- Only English is complete; most of the interface is in Polish. German, French, Italian and Spanish have the menus, sidebar, main buttons and columns; Dutch, Portuguese, Czech and Ukrainian the main buttons and columns.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
