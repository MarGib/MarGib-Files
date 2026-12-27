<div align="center">

<img src="docs/images/icon.png" width="112" alt="Ikona MarGib Files">

# MarGib Files

**Mały, szybki i darmowy dwupanelowy menedżer plików na macOS i Windows.**<br>
Napisany natywnie dla każdego systemu, bez dołączanych bibliotek.

[English](README.md) · **Polski**

[![Najnowsza wersja](https://img.shields.io/github/v/release/MarGib/MarGib-Files?label=wersja&color=2563EB)](https://github.com/MarGib/MarGib-Files/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111827?logo=apple)
![Windows 10 i 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)
[![Licencja: GPL-3.0](https://img.shields.io/badge/licencja-GPL--3.0-16A34A)](LICENSE)
[![Budowanie macOS](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml/badge.svg)](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml)

[**Pobierz**](#pobieranie) · [**Instrukcja**](docs/guide.pl.md) · [**Skróty**](docs/shortcuts.pl.md) · [**Pytania**](docs/faq.pl.md) · [**Zmiany**](CHANGELOG.md)

<img src="macos/screenshots/preview.gif" width="900" alt="MarGib Files na macOS: dwa panele, filtrowanie, podgląd i transfery">

</div>

## Pobieranie

| System | Plik | Rozmiar | Instalacja |
|---|---|---|---|
| **macOS 13 lub nowszy**<br>Apple Silicon i Intel | [**⬇ MarGibFiles-macOS.dmg**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg) | około 2 MB | Przeciągnij do Aplikacji, potem [zezwól na pierwsze uruchomienie](docs/installation.pl.md#macos) |
| **Windows 10 lub 11** | [**⬇ MarGibFiles.exe**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe) | około 0,4 MB | Bez instalacji, [jeden przenośny plik](docs/installation.pl.md#windows) |

> [!IMPORTANT]
> Aplikacja jest darmowa i nie ma płatnego podpisu Apple ani Microsoftu, dlatego oba systemy raz przed nią ostrzegają. Na Macu: otwórz aplikację, zamknij komunikat, a potem wybierz **Ustawienia systemowe → Prywatność i ochrona → Otwórz mimo to**. [Krok po kroku](docs/installation.pl.md)

## Dlaczego MarGib Files

- **Wszystko obok siebie.** Źródło po lewej, cel po prawej. Jeden klawisz kopiuje, drugi przenosi.
- **Szybki.** Na procesorze Apple M5 folder ze 100 000 plików otwiera się w około 0,13 s, a filtrowanie go trwa od 0,01 do 0,04 s. [Jak to zmierzono](macos/README.pl.md#szybkość-i-rozmiar)
- **Mały.** Oba pliki do pobrania zajmują razem mniej niż 2,5 MB, bo każda wersja korzysta z tego, co jej system już ma.
- **Ostrożny z plikami.** Cofanie, konflikty pokazane obok siebie, zastąpione pliki w Koszu.
- **Prywatny.** Bez konta, reklam i telemetrii. Aplikacja łączy się tylko z serwerami, które sam wpiszesz, i z GitHubem, żeby sprawdzić, czy jest nowa wersja.
- **Otwarty.** Cały kod źródłowy jest tutaj, na licencji GPL-3.0.

## Co potrafi

| | |
|---|---|
| **Panele** | Karty, historia, klikalna ścieżka, zakładki, pasek boczny z dyskami i miejscami, natychmiastowy filtr, wszystkie pliki z podfolderów na jednej liście |
| **Transfery** | Kolejka w tle z prędkością, czasem do końca, pauzą i anulowaniem. Komputer nie zasypia, dopóki kopiowanie trwa |
| **Zdjęcia** | Oryginały z iPhone'a, telefonu z Androidem lub aparatu na Macu, z kart pamięci i dysków USB na Windows. Przerwane kopiowanie rusza dalej |
| **Zaglądanie do środka** | Szybki przegląd, panel podglądu, edytor tekstu, odtwarzacz audio i wideo z napisami |
| **Szukanie** | Po nazwie i po tekście w plikach, duplikaty, rozmiary folderów |
| **Porządek** | Porównywanie i synchronizacja folderów, porównywanie plików tekstowych, zmiana wielu nazw z podglądem na żywo, kolorowe etykiety |
| **Archiwa i ochrona** | ZIP, szyfrowanie AES-256, dzielenie i łączenie, sumy SHA-256 i MD5, metadane i EXIF |
| **Sieć** | FTP i FTPS w panelu, SFTP, udziały Windows (SMB) |
| **Pomoc i aktualizacje** | Instrukcja w samej aplikacji, pod `F1`. Aplikacja sama znajduje nowe wersje i instaluje je po Twoim kliknięciu |
| **Po Twojemu** | Motywy, skróty do wszystkich częstych czynności, własne polecenia, 10 języków |

Obie wersje to osobne, natywne programy, więc różnią się szczegółami. [Instrukcja](docs/guide.pl.md) opisuje każdą funkcję i zaznacza, co działa tylko na jednym systemie.

## Z bliska

### Transfery, które mówią, co się dzieje

Prędkość, bieżący plik, liczba plików gotowych i pozostałych, czas do końca. Możesz wstrzymać kopiowanie i wznowić je, kiedy chcesz.

![Kolejka transferów](macos/screenshots/03-transfers.png)

### Bez zgadywania, gdy plik już istnieje

Oba pliki widać obok siebie, z datą i rozmiarem. Możesz zachować oba, zastąpić, zastąpić tylko starsze albo pominąć.

<img src="macos/screenshots/12-conflict.png" width="620" alt="Okno konfliktu">

### Zdjęcia z telefonu, do ostatniego pliku

Poluzowany kabel albo zablokowany telefon tylko wstrzymuje kopiowanie. Rusza ono od tego samego miejsca, sprawdza rozmiar każdego pliku i wymienia to, czego nie udało się skopiować, razem z powodem.

<img src="macos/screenshots/07-phone.png" width="620" alt="Zdjęcia z telefonu">

### Odtwarzacz, który sam znajduje napisy

Na Macu odtwarza MP4, MOV, MKV, WebM i część plików AVI, wznawia film tam, gdzie go przerwano, i znajduje napisy w folderze.

![Odtwarzacz](macos/screenshots/09-player.png)

### Instrukcja zawsze pod ręką

`F1` otwiera opis każdej funkcji, przycisku i skrótu, ze zdjęciami i wyszukiwarką.

<img src="macos/screenshots/24-help.png" width="720" alt="Pomoc MarGib Files">

<details>
<summary><b>Więcej obrazów: porównywanie, zmiana nazw, szukanie, motywy</b></summary>

| | |
|---|---|
| ![Porównywanie folderów](macos/screenshots/02-compare.png)<br>Porównywanie dwóch folderów | ![Zmiana wielu nazw](macos/screenshots/05-multi-rename.png)<br>Zmiana wielu nazw |
| ![Szukanie](macos/screenshots/10-search.png)<br>Szukanie po nazwie i tekście | ![Synchronizacja](macos/screenshots/11-sync.png)<br>Synchronizacja folderów |
| ![Jasny motyw](macos/screenshots/04-light-preview.png)<br>Jasny motyw z panelem podglądu | ![Motywy](macos/screenshots/23-themes.png)<br>Motywy |

</details>

### Na Windows

![MarGib Files na Windows](windows/screenshots/preview.gif)

## Pierwsze kroki

| | macOS | Windows |
|---|---|---|
| Zmiana panelu | `Tab` | `Tab` |
| Podgląd lub odtwarzanie | `Spacja` | `Spacja` |
| Kopiuj / przenieś do drugiego panelu | `F5` / `F6` | `F5` / `F6` |
| Filtr listy | po prostu pisz | po prostu pisz |
| Szukanie | `⇧⌘F` | `Ctrl+Shift+F` |
| Nowa karta | `⌘T` | `Ctrl+T` |
| Cofnij | `⌘Z` | `Ctrl+Z` |
| Pomoc | `F1` lub `⌘?` | `F1` |

Na większości Maców klawisze F wymagają `fn`. [Wszystkie skróty](docs/shortcuts.pl.md)

## Dokumentacja

| Dokument | Zawartość |
|---|---|
| [Instalacja](docs/installation.pl.md) | Pierwsze uruchomienie, dostęp do folderów, aktualizacja, usuwanie |
| [Instrukcja](docs/guide.pl.md) | Każda funkcja, krok po kroku |
| [Skróty klawiszowe](docs/shortcuts.pl.md) | Oba systemy obok siebie |
| [Pytania i problemy](docs/faq.pl.md) | Co zrobić, gdy coś nie działa |
| [Zmiany](CHANGELOG.md) | Co nowego w każdej wersji (po angielsku) |
| Informacje techniczne | [macOS](macos/README.pl.md), [Windows](windows/README.pl.md): budowanie, kod, ograniczenia |

## Języki

Polski, angielski, niemiecki, francuski, włoski, hiszpański, niderlandzki, portugalski (brazylijski), czeski i ukraiński.

Wersja na macOS jest kompletna we wszystkich dziesięciu, razem z instrukcją. Wersja na Windows jest kompletna po angielsku, a w większości także po polsku. Po niemiecku, francusku, włosku i hiszpańsku ma menu, pasek boczny, główne przyciski i kolumny, a w pozostałych czterech główne przyciski i kolumny. [Jak dodać lub poprawić tłumaczenie](CONTRIBUTING.md#translations)

## Zgłoś problem lub pomysł

[Otwórz zgłoszenie](https://github.com/MarGib/MarGib-Files/issues/new/choose) po polsku lub angielsku. Na początek wystarczy krótki opis i wersja systemu.

## Inne aplikacje

[MacOS_app](https://github.com/MarGib/MacOS_app) i [Windows_app](https://github.com/MarGib/Windows_app) zbierają moje pozostałe darmowe narzędzia.

## Autor i licencja

**Mariusz Gibki (MarGib)** · [GitHub](https://github.com/MarGib) · [Blog](https://margib.blogspot.com) · [LinkedIn](https://www.linkedin.com/in/mariuszgibki)

MarGib Files to wolne oprogramowanie na licencji [GNU GPL v3.0](LICENSE). Możesz go używać, poznawać jego kod, udostępniać go i zmieniać. Zmienione wersje, które opublikujesz, muszą pozostać otwarte na tej samej licencji.
