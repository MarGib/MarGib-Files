> 🇬🇧 **English** | [🇵🇱 Polski](README.pl.md)

# MarGib Files for Windows

This page is for developers and for those who like details. To use the app, see [download](../README.md#download), [installation and first launch](../docs/installation.md#windows), [user guide](../docs/guide.md) and [shortcuts](../docs/shortcuts.md).

![MarGib Files on Windows](screenshots/preview.gif)

## At a glance

| | |
|---|---|
| **System** | Windows 10 or 11 |
| **Program** | one portable `.exe` of about 4.5 MB, with 13 languages and the manual |
| **Built with** | C#, WPF and .NET Framework 4.8, which Windows normally already contains |
| **Signature** | none, so [SmartScreen may ask once](../docs/installation.md#first-launch-1) |
| **Updates** | from the server of the author, from GitHub releases or from a place of your own, as chosen in the settings; checked at each start and every six hours; the file must have the signature of the author and match its SHA-256 sum |
| **Settings** | `%LocalAppData%\MarGibFiles`: settings, bookmarks, tags, own commands, servers and accepted certificates. Passwords are never there: they are kept in the Credential Manager of Windows, and only if you ask for it |

| Preview pane, light theme | Compared folders | Player |
|---|---|---|
| ![Preview pane](screenshots/04-light-preview.png) | ![Compared folders](screenshots/02-compare.png) | ![Player](screenshots/09-player.png) |

## What each part uses

Everything comes from Windows or .NET, with one exception: archives and books are read by the small program `read-archive.exe` that is inside, which also makes archives. Its source is in [`../shared/archives`](../shared/archives), and it contains the libraries libarchive, zlib, bzip2, xz (liblzma), Zstandard and libmobi. Their licences are in [`Archives/licences.txt`](Archives/licences.txt) and in the app under Help › About.

| Function | Implementation |
|---|---|
| Interface | WPF; the file list is drawn by the program itself |
| Archives | `read-archive.exe` reads and makes them; the program itself changes a ZIP in place |
| Books | `read-archive.exe` reads EPUB, MOBI and AZW3; the program lays out the pages itself |
| FTP and FTPS | `System.Net.FtpWebRequest` |
| SFTP | OpenSSH `ssh.exe` from Windows makes the connection; the protocol for files is written in the program |
| Checksums and AES-256 | `System.Security.Cryptography` and `bcrypt.dll`; the file format is described in [`Samples`](Samples) |
| Copying | `CopyFileEx` to a temporary name, then a rename, so a broken copy never replaces a file |
| Photos from phones | Windows Portable Devices |
| Pages of PDF files | `Windows.Data.Pdf` |
| Recycle Bin | `Microsoft.VisualBasic.FileIO` |
| Sound and video | WPF `MediaElement` and Media Foundation; the formats depend on the codecs in Windows |

## The code

| Path | Contents |
|---|---|
| `MainWindow.xaml`, `MainWindow.*.cs` | The window. [`Commands`](MainWindow.Commands.cs) is one table of all commands, from which menus, keys and the manual are made |
| [`Controls`](Controls) | File list, icons, player, text editor, settings, PDF pages, building blocks of dialogs |
| [`Services`](Services) | Files, transfers, history, search, archives, encryption, servers, photo import, themes, updates |
| [`Models`](Models) | Data of files, tabs and transfers |
| [`Editing`](Editing) | The text model of the editor, syntax, searching, tidying |
| [`../shared`](../shared) | The table of 29 languages for syntax colors, with examples, and the program that reads archives and books. Shared with the other systems |
| [`Tests`](Tests) | Checks of texts, colors and themes, run by every build, and tests without a window |
| [`Languages`](Languages), [`Help`](Help) | Texts and the manual in 13 languages |

## Build from source

Needs the [.NET SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet build MarGibFiles.csproj -c Release -o publish\ultra-portable
```

## Speed

Median time from the command to the finished window, on one computer, before and after the work on speed.

| | Before | After |
|---|---|---|
| Enter a folder of 120 files | 748 ms | 9 ms |
| Enter a folder of 2,000 files | 786 ms | 8 ms |
| Enter a folder of 20,000 files | 1006 ms | 65 ms |
| Enter a folder with 600 subfolders | 698 ms | 12 ms |
| Sort 120 files by name | 732 ms | 5 ms |
| Sort 20,000 files by name | not measured | 26 ms |
| Start of the program | 1.5 s | 1.1 s |

Encrypting 200 MB takes 0.9 s and decrypting 0.8 s. When a network disk does not answer, the window goes on working and `Esc` stops the waiting. An idle program uses no processor time.

## Limits

- SFTP was checked on Windows 11. A password may not work with the older OpenSSH of Windows 10; a key does not depend on that.
- Servers have no Recycle Bin. Color tags, Terminal and the command line work only on disks.
- Videos play with the decoders that Windows has. Videos of phones may need HEVC Video Extensions from the Microsoft Store.
- Color tags are visible only in MarGib Files.
- Photo import over the cable was tested with a real Android phone (Samsung Galaxy S25 Ultra), but not yet with a real iPhone.

---
**Author:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
