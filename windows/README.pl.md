> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na Windows

Strona dla programistów i ciekawych szczegółów. Do używania aplikacji służą: [pobieranie](../README.pl.md#pobieranie), [instalacja i pierwsze uruchomienie](../docs/installation.pl.md#windows), [instrukcja](../docs/guide.pl.md) i [skróty](../docs/shortcuts.pl.md).

![MarGib Files na Windows](screenshots/preview.gif)

## W skrócie

| | |
|---|---|
| **System** | Windows 10 lub 11 |
| **Program** | jeden przenośny plik `.exe`, około 4,5 MB, z 13 językami i Pomocą |
| **Technologia** | C#, WPF i .NET Framework 4.8, który Windows zwykle już ma |
| **Podpis** | brak, dlatego [SmartScreen może raz zapytać](../docs/installation.pl.md#pierwsze-uruchomienie-1) |
| **Aktualizacje** | z serwera autora, z wydań na GitHubie albo z własnego miejsca, według wyboru w ustawieniach; sprawdzane przy każdym uruchomieniu i co sześć godzin; plik musi mieć podpis autora i zgadzać się z sumą SHA-256 |
| **Ustawienia** | `%LocalAppData%\MarGibFiles`: ustawienia, zakładki, etykiety, własne polecenia, serwery i zaakceptowane certyfikaty. Haseł tam nie ma: trafiają do Menedżera poświadczeń Windows i tylko na Twoje życzenie |

| Panel podglądu, jasny motyw | Porównane foldery | Odtwarzacz |
|---|---|---|
| ![Panel podglądu](screenshots/04-light-preview.png) | ![Porównane foldery](screenshots/02-compare.png) | ![Odtwarzacz](screenshots/09-player.png) |

## Z czego korzysta

Wszystko pochodzi z Windows lub .NET, z jednym wyjątkiem: archiwa i książki czyta mały program `read-archive.exe`, który jest w środku. Tworzy on też archiwa. Jego źródła są w [`../shared/archives`](../shared/archives), a zawiera biblioteki libarchive, zlib, bzip2, xz (liblzma), Zstandard i libmobi. Ich licencje są w pliku [`Archives/licences.txt`](Archives/licences.txt) i w aplikacji w Pomoc › O programie.

| Funkcja | Rozwiązanie |
|---|---|
| Interfejs | WPF; listę plików program rysuje sam |
| Archiwa | czyta je i tworzy `read-archive.exe`; pliki w istniejącym ZIP zmienia sam program |
| Książki | `read-archive.exe` czyta EPUB, MOBI i AZW3; strony układa sam program |
| FTP i FTPS | `System.Net.FtpWebRequest` |
| SFTP | połączenie robi OpenSSH `ssh.exe` z Windows, a protokół plików jest napisany w programie |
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
| [`Controls`](Controls) | Lista plików, ikony, odtwarzacz, edytor tekstu, ustawienia, strony PDF, elementy okien |
| [`Services`](Services) | Pliki, transfery, historia, szukanie, archiwa, szyfrowanie, serwery, import zdjęć, motywy, aktualizacje |
| [`Models`](Models) | Dane plików, kart i transferów |
| [`Editing`](Editing) | Model tekstu w edytorze, składnia, szukanie, porządkowanie |
| [`../shared`](../shared) | Tabela 29 języków dla kolorów składni, z przykładami, i program, który czyta archiwa i książki. Wspólne z pozostałymi systemami |
| [`Tests`](Tests) | Kontrole tekstów, kolorów i motywów przy każdym budowaniu oraz testy bez okna |
| [`Languages`](Languages), [`Help`](Help) | Teksty i Pomoc w 13 językach |

## Budowanie ze źródeł

Wymaga [.NET SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet build MarGibFiles.csproj -c Release -o publish\ultra-portable
```

## Szybkość

Mediana czasu od polecenia do gotowego okna, na jednym komputerze, przed pracami nad szybkością i po nich.

| | Przed | Po |
|---|---|---|
| Wejście do folderu, 120 plików | 748 ms | 9 ms |
| Wejście do folderu, 2 000 plików | 786 ms | 8 ms |
| Wejście do folderu, 20 000 plików | 1006 ms | 65 ms |
| Wejście do folderu z 600 podfolderami | 698 ms | 12 ms |
| Sortowanie 120 plików według nazwy | 732 ms | 5 ms |
| Sortowanie 20 000 plików według nazwy | nie zmierzono | 26 ms |
| Uruchomienie programu | 1,5 s | 1,1 s |

Szyfrowanie 200 MB trwa 0,9 s, a odszyfrowanie 0,8 s. Gdy dysk sieciowy nie odpowiada, okno działa dalej, a `Esc` przerywa czekanie. Bezczynny program nie zajmuje procesora.

## Ograniczenia

- SFTP sprawdzono na Windows 11. Ze starszym OpenSSH z Windows 10 hasło może nie działać; klucz od tego nie zależy.
- Na serwerach nie ma kosza. Kolorowe etykiety, Terminal i wiersz poleceń działają tylko na dyskach.
- Filmy odtwarzają dekodery, które ma Windows. Filmy z telefonów mogą wymagać rozszerzenia HEVC Video Extensions z Microsoft Store.
- Kolorowe etykiety widać tylko w MarGib Files.
- Import zdjęć przez kabel sprawdzono na prawdziwym telefonie z Androidem (Samsung Galaxy S25 Ultra), ale jeszcze nie na prawdziwym iPhonie.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
