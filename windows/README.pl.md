> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na Windows

Strona dla programistów i ciekawych szczegółów. Do używania aplikacji służą: [pobieranie](../README.pl.md#pobieranie), [instalacja i pierwsze uruchomienie](../docs/installation.pl.md#windows), [instrukcja](../docs/guide.pl.md) i [skróty](../docs/shortcuts.pl.md).

![MarGib Files na Windows](screenshots/preview.gif)

## W skrócie

| | |
|---|---|
| **System** | Windows 10 lub 11 |
| **Wersja** | 3.0.1, jeden przenośny plik `.exe`, około 0,4 MB |
| **Technologia** | C#, WPF i .NET Framework 4.8, który Windows zwykle już ma |
| **Podpis** | brak, dlatego [SmartScreen może raz zapytać](../docs/installation.pl.md#pierwsze-uruchomienie-1) |
| **Aktualizacje** | z wydań na GitHubie, sprawdzane przy każdym uruchomieniu; bez kontroli podpisu, program sprawdza tylko, czy plik jest programem |
| **Ustawienia** | `%LocalAppData%\MarGibFiles`: ustawienia, zakładki, etykiety, makra i serwery FTP, bez haseł |

| Panel podglądu | Porównane foldery | Jasny motyw |
|---|---|---|
| ![Panel podglądu](screenshots/03-preview-pane.png) | ![Porównane foldery](screenshots/02-compare.png) | ![Jasny motyw](screenshots/04-light-mode.png) |

## Z czego korzysta

Aplikacja nie dołącza żadnych bibliotek. Wszystko pochodzi z Windows lub .NET.

| Funkcja | Rozwiązanie |
|---|---|
| Interfejs | WPF |
| ZIP | `System.IO.Compression` |
| FTP i FTPS | `System.Net.FtpWebRequest` |
| SFTP | OpenSSH `sftp.exe` z Windows |
| Sumy kontrolne i AES-256 | `System.Security.Cryptography` |
| Kosz | `Microsoft.VisualBasic.FileIO` |
| Dźwięk i wideo | WPF `MediaElement` i Media Foundation; formaty zależą od kodeków w Windows |

## Układ kodu

| Ścieżka | Zawartość |
|---|---|
| [`MainWindow.xaml`](MainWindow.xaml), [`MainWindow.xaml.cs`](MainWindow.xaml.cs) | Okno, panele, menu, skróty |
| [`Services`](Services) | Pliki, transfery, historia, szukanie, odtwarzacz, edytor, archiwa, FTP, import zdjęć |
| [`Models`](Models) | Dane plików, kart i transferów |

## Budowanie ze źródeł

Wymaga [.NET SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet build MarGibFiles.csproj -c Release -o publish\ultra-portable
```

## Ograniczenia

- FTP przesyła pliki, a nie całe foldery. SFTP otwiera się w oknie konsoli.
- Import zdjęć czyta dyski, które mają literę, a nie telefony podłączone przez MTP.
- **Synchronizacja** nadpisuje starsze pliki z pominięciem Kosza.
- Kompletny jest tylko angielski, a większość interfejsu jest po polsku. Niemiecki, francuski, włoski i hiszpański mają menu, pasek boczny, główne przyciski i kolumny, a niderlandzki, portugalski, czeski i ukraiński główne przyciski i kolumny.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
