> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na Windows

Strona dla programistów i ciekawych szczegółów. Do używania aplikacji służą: [pobieranie](../README.pl.md#pobieranie), [instalacja i pierwsze uruchomienie](../docs/installation.pl.md#windows), [instrukcja](../docs/guide.pl.md) i [skróty](../docs/shortcuts.pl.md).

![MarGib Files na Windows](screenshots/preview.gif)

## W skrócie

| | |
|---|---|
| **System** | Windows 10 lub 11 |
| **Program** | jeden przenośny plik `.exe`, około 0,8 MB, z dziesięcioma językami i Pomocą |
| **Technologia** | C#, WPF i .NET Framework 4.8, który Windows zwykle już ma |
| **Podpis** | brak, dlatego [SmartScreen może raz zapytać](../docs/installation.pl.md#pierwsze-uruchomienie-1) |
| **Aktualizacje** | z wydań na GitHubie, sprawdzane przy każdym uruchomieniu i co sześć godzin; plik musi zgadzać się z sumą SHA-256, którą podaje GitHub |
| **Ustawienia** | `%LocalAppData%\MarGibFiles`: ustawienia, zakładki, etykiety, własne polecenia, serwery i zaakceptowane certyfikaty. Haseł tam nie ma: trafiają do Menedżera poświadczeń Windows i tylko na Twoje życzenie |

| Panel podglądu, jasny motyw | Porównane foldery | Odtwarzacz |
|---|---|---|
| ![Panel podglądu](screenshots/04-light-preview.png) | ![Porównane foldery](screenshots/02-compare.png) | ![Odtwarzacz](screenshots/09-player.png) |

## Z czego korzysta

Aplikacja nie dołącza żadnych bibliotek. Wszystko pochodzi z Windows lub .NET.

| Funkcja | Rozwiązanie |
|---|---|
| Interfejs | WPF; listę plików program rysuje sam, dlatego folder z 20 000 plików otwiera się w około 0,1 s |
| ZIP | `System.IO.Compression` |
| FTP i FTPS | `System.Net.FtpWebRequest` |
| SFTP | OpenSSH `sftp.exe` z Windows |
| Sumy kontrolne i AES-256 | `System.Security.Cryptography` i `bcrypt.dll`; format pliku opisuje [`Samples`](Samples) |
| Kopiowanie | `CopyFileEx` pod tymczasową nazwą, a potem zmiana nazwy, więc przerwana kopia nigdy nie zastąpi pliku |
| Zdjęcia z telefonów | Windows Portable Devices |
| Strony plików PDF | `Windows.Data.Pdf` |
| Kosz | `Microsoft.VisualBasic.FileIO` |
| Dźwięk i wideo | WPF `MediaElement` i Media Foundation; formaty zależą od kodeków w Windows |

## Układ kodu

| Ścieżka | Zawartość |
|---|---|
| `MainWindow.xaml`, `MainWindow.*.cs` | Okno. [`Commands`](MainWindow.Commands.cs) to jedna tabela wszystkich poleceń, z której powstają menu, skróty i Pomoc |
| [`Controls`](Controls) | Lista plików, ikony, odtwarzacz, strony PDF, elementy okien |
| [`Services`](Services) | Pliki, transfery, historia, szukanie, archiwa, szyfrowanie, serwery, import zdjęć, motywy, aktualizacje |
| [`Models`](Models) | Dane plików, kart i transferów |
| [`Languages`](Languages), [`Help`](Help) | Teksty i Pomoc w dziesięciu językach |

## Budowanie ze źródeł

Wymaga [.NET SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet build MarGibFiles.csproj -c Release -o publish\ultra-portable
```

## Ograniczenia

- SFTP otwiera się w oknie konsoli.
- Filmy odtwarzają dekodery, które ma Windows. Filmy z telefonów mogą wymagać rozszerzenia HEVC Video Extensions z Microsoft Store.
- Kolorowe etykiety widać tylko w MarGib Files.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
