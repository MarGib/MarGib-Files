<div align="center">

<img src="docs/images/icon.png" width="112" alt="Ikona MarGib Files">

# MarGib Files

**Mały, szybki i darmowy dwupanelowy menedżer plików na macOS, Windows i Ubuntu.**<br>
Napisany natywnie dla każdego systemu.

[English](README.md) · **Polski**

[![Najnowsza wersja](https://img.shields.io/github/v/release/MarGib/MarGib-Files?label=wersja&color=2563EB)](https://github.com/MarGib/MarGib-Files/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111827?logo=apple)
![Windows 10 i 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)
![Ubuntu 24.04+](https://img.shields.io/badge/Ubuntu-24.04%2B-C2410C?logo=ubuntu&logoColor=white)
[![Licencja: GPL-3.0](https://img.shields.io/badge/licencja-GPL--3.0-16A34A)](LICENSE)
[![Budowanie macOS](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/MarGib/MarGib-Files/actions/workflows/macos.yml)

[**Pobierz**](#pobieranie) · [**Instrukcja**](docs/guide.pl.md) · [**Skróty**](docs/shortcuts.pl.md) · [**Pytania**](docs/faq.pl.md) · [**Zmiany**](CHANGELOG.md)

<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg"><img src="docs/images/download-macos.pl.svg" height="56" alt="Pobierz na macOS"></a>
&nbsp;
<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe"><img src="docs/images/download-windows.pl.svg" height="56" alt="Pobierz na Windows"></a>
&nbsp;
<a href="https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb"><img src="docs/images/download-ubuntu.pl.svg" height="56" alt="Pobierz na Ubuntu"></a>

<img src="macos/screenshots/preview.gif" width="900" alt="MarGib Files na macOS: dwa panele, filtrowanie, podgląd i transfery">

</div>

## Pobieranie

| System | Plik | Instalacja |
|---|---|---|
| **macOS 13 lub nowszy**<br>Apple Silicon i Intel | [**MarGibFiles-macOS.dmg**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg)<br>6,1 MB | Przeciągnij do Aplikacji, potem [zezwól na pierwsze uruchomienie](docs/installation.pl.md#macos) |
| **Windows 10 lub 11** | [**MarGibFiles.exe**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe)<br>4,5 MB | Bez instalacji, [jeden przenośny plik](docs/installation.pl.md#windows) |
| **Ubuntu 24.04 lub nowsze**<br>64-bitowy Intel i AMD | [**MarGibFiles-Ubuntu-amd64.deb**](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb)<br>4,0 MB | `sudo apt install ./MarGibFiles-Ubuntu-amd64.deb`, [krok po kroku](docs/installation.pl.md#ubuntu) |

> [!IMPORTANT]
> Aplikacja jest darmowa i nie ma płatnego podpisu Apple ani Microsoftu, dlatego macOS i Windows na początku przed nią ostrzegają. Na Macu dopuszczasz pobrany plik, a potem aplikację: kliknij w komunikacie **Gotowe** i wybierz **Ustawienia systemowe → Prywatność i ochrona → Otwórz mimo to**. [Krok po kroku](docs/installation.pl.md)

## Dlaczego powstał

Używam macOS, Windows i Linuksa, i na każdym z nich praca z plikami wyglądała inaczej: inny program, inny wygląd, inne skróty do zapamiętania. Funkcji, którą lubiłem w jednym menedżerze, brakowało w następnym, więc ciągle doinstalowywałem osobne programy, a za te lepsze funkcje często trzeba było dopłacać.

Na Macu lubiłem to, że spacja od razu pokazuje zawartość pliku. W Windows i Ubuntu nie ma tego od razu w systemie. Menedżerów plików jest dużo, ale nie znalazłem takiego, który miałby wszystko, czego potrzebowałem.

A potem przychodzi dzień porządków. Pliki leżą na wielu komputerach z różnymi systemami, a wśród nich setki filmów z telefonu o nazwach, z których nic nie wynika. Chciałem zajrzeć do każdego spacją, zamknąć okno, nadać porządną nazwę i iść dalej, zwykle bez dodatkowego odtwarzacza i na każdym komputerze tak samo.

Dlatego powstał MarGib Files. Na wszystkich trzech systemach wygląda i działa podobnie i ma te same główne skróty: `F5` kopiuje, `Spacja` pokazuje plik, a tam, gdzie Mac ma `⌘`, pozostałe mają zwykle `Ctrl`. Kto zna go na jednym komputerze, siada do każdego innego i wie, co robić. Na Windows nie trzeba go nawet instalować, wystarczy uruchomić jeden plik. I jest darmowy, dla każdego.

*Mariusz Gibki*

## Jak powstał

**MarGib Files zrobiłem razem z AI i mówię o tym otwarcie.** Umiałbym napisać go sam, ale jako tata dwójki dzieci raczej nie znalazłbym na to czasu, a już na pewno nie na pisanie trzy razy: w Objective-C na Maca, w C# na Windows i w języku Rust na Ubuntu. Z [Claude Code](https://claude.com/product/claude-code) pomysł stał się programem, którego można dotknąć, sprawdzić go i zmienić. Pierwsza wersja na Windows powstała z Gemini.

| Moja rola | Rola Claude |
|---|---|
| Pomysł, wymagania i decyzje | Propozycje i ostrzeżenie, gdy coś da się zrobić lepiej |
| Jakie systemy, jakie funkcje, jaki wygląd | Kod na trzy systemy |
| Próby na własnych komputerach i odsyłanie tego, co słabe | Pisanie i uruchamianie testów, szukanie przyczyn błędów i ich poprawianie |
| Odpowiedzialność za to, co trafia do Ciebie | Opisy i tłumaczenia |

Narzędzie się myli i ja też. Dlatego każda wersja przechodzi testy automatyczne i próby na prawdziwych komputerach. Znajdowały błędy, także poważne, przed wydaniem i po nim, a [lista zmian](CHANGELOG.md) je wymienia. AI może wykonać pracę, ale nie może za mnie wiedzieć, czy jest dobra.

> „AI mnoży to, co wnosisz. Wiedzę eksperta razy sto. Błędy laika też razy sto, tylko że on się z nich jeszcze ucieszy.”
>
> *Mariusz Gibki*

[Cała opowieść](https://files.margib.smallhost.pl/pl/story/)

<sub>MarGib Files to niezależny projekt. Firmy Anthropic i Google go nie stworzyły, nie sponsorują i nie są z nim związane. Claude i Claude Code to nazwy firmy Anthropic, a Gemini firmy Google.</sub>

## Dlaczego MarGib Files

- **Wszystko obok siebie.** Źródło po lewej, cel po prawej. Jeden klawisz kopiuje, drugi przenosi.
- **Szybki.** Folder z 20 000 plików otwiera się w 10 ms na Macu i w 65 ms na Windows. [Jak to zmierzono](#szybkość)
- **Mały.** Wszystkie trzy pliki do pobrania zajmują razem mniej niż 15 MB, bo każda wersja korzysta z tego, co jej system już ma.
- **Ostrożny z plikami.** Kopia dostaje właściwą nazwę dopiero wtedy, gdy jest cała. Zastąpione pliki trafiają do Kosza, a cofnięcie je przywraca.
- **Prywatny.** Bez konta, reklam i telemetrii. Aplikacja łączy się tylko z serwerami, które sam wpiszesz, z serwerem repozytorium Git po Twoim kliknięciu i z miejscami, w których ma szukać nowych wersji. Wybierasz je sam.
- **Otwarty.** Cały kod źródłowy jest tutaj, na licencji GPL-3.0.

**To samo na Windows:**

![MarGib Files na Windows: dwa panele, filtrowanie, porównywanie, zmiana nazw, filmy, muzyka, edytor tekstu i motywy](windows/screenshots/preview.gif)

**I na Ubuntu:**

![MarGib Files na Ubuntu: dwa panele, filtrowanie, porównywanie, kopiowanie, filmy, muzyka, edytor tekstu i motywy](linux/screenshots/preview.gif)

## Co potrafi

| Obszar | Co dostajesz |
|---|---|
| **Panele** | Karty, historia, klikalna ścieżka, zakładki, każde miejsce po kilku literach, pasek boczny z miejscami, chmurami, telefonami, serwerami i dyskami, natychmiastowy filtr, wszystkie pliki z podfolderów na jednej liście |
| **Transfery** | Kolejka w tle z prędkością, czasem do końca, pauzą i anulowaniem. Komputer nie zasypia, dopóki kopiowanie trwa |
| **Zdjęcia** | Oryginały z iPhone'a, telefonu z Androidem lub aparatu przez kabel albo z karty pamięci. Każda kopia jest sprawdzana, a przerwane kopiowanie rusza dalej. Telefon otwiera się też w panelu jak dysk. Cały folder obejrzysz, nazwiesz i uporządkujesz w jednym oknie |
| **Książki** | Czytnik EPUB, MOBI i AZW3: strony albo otwarta książka z przewracanymi kartkami, sześć kolorów strony, spis treści, zakładki, szukanie, zapamiętane miejsce |
| **Zaglądanie do środka** | Szybki przegląd obrazów, PDF i tekstu, panel podglądu, odtwarzacz audio i wideo z napisami |
| **Tekst i kod** | Numery wierszy i kolory składni 29 języków, szukanie i zamiana, porządkowanie, JSON i XML, kodowania, pliki do 50 MB |
| **Szukanie** | Po nazwie i po tekście w plikach, duplikaty, rozmiary folderów |
| **Porządek** | Porównywanie i synchronizacja folderów ze sprawdzaniem wszystkich podfolderów, porównywanie plików tekstowych obok siebie, zmiana wielu nazw z podglądem na żywo, kolorowe etykiety |
| **Archiwa** | ZIP, 7Z, RAR, TAR, ISO i inne otwierają się jak foldery. ZIP można zmieniać w środku. Pakowanie do ZIP, 7Z i TAR, z hasłem dla ZIP i 7Z |
| **Ochrona** | Szyfrowanie AES-256 wspólne dla wszystkich trzech systemów, dzielenie i łączenie, sumy SHA-256 i MD5, metadane i EXIF |
| **Sieć** | Serwery SFTP, FTP i FTPS otwierają się w panelu jak folder: kopiowanie, przenoszenie, zmiana nazw, edycja, szukanie i synchronizacja. Udziały Windows (SMB) |
| **Strony internetowe** | Porównanie folderu z serwerem, każda różnica na ekranie, wysyłanie tego, co zaznaczysz, i powrót do poprzedniej wersji |
| **Chmury i kopie** | Google Drive, OneDrive, Dropbox, MEGA, pCloud, Nextcloud i inne chmury z Twojego komputera na pasku bocznym. Kopie wybranych folderów w tych chmurach, z podglądem, wcześniejszymi wersjami i hasłem, jeśli chcesz |
| **Udostępnianie** | Kopia zdjęcia bez miejsca i danych aparatu, wystarczająco mała do wysłania. Wysyłasz samodzielnie |
| **Git** | Gałąź i zmiany w panelu, okno do zatwierdzania, historia z wykresem, porównywanie, łączenie i konflikty, cofanie, klonowanie. Poza repozytoriami nic z tego nie widać |
| **Pomoc i aktualizacje** | Instrukcja w samej aplikacji, pod `F1`. Aplikacja sama znajduje nowe wersje i instaluje je po Twoim kliknięciu |
| **Po Twojemu** | Piętnaście motywów, skróty do wszystkich częstych czynności, własne polecenia, 13 języków |

Trzy wersje to osobne, natywne programy z takimi samymi menu i funkcjami. Nieliczne różnice zaznacza [instrukcja](docs/guide.pl.md).

## Z bliska

### Książki czytasz tam, gdzie leżą

Naciśnij `Spację` na książce EPUB, MOBI lub AZW3 i czytaj. Strony leżą jedna pod drugą jak w PDF, a klawisz `K` robi z nich otwartą książkę, której kartki przewracasz myszą. `C` zmienia kolor strony: biała, papier, sepia, zielona, wieczorna i noc, niezależnie od motywu aplikacji. Są zakładki, spis treści i szukanie, a każda książka otwiera się tam, gdzie skończyło się czytać. **Nowość w 3.7.0, na wszystkich systemach; film pokazuje macOS, obrazy Ubuntu.** [Więcej w instrukcji](docs/guide.pl.md#czytanie-książek-i-plików-pdf)

![Książka na macOS: strony, otwarta książka, kartka przewracana myszą i kolory strony](macos/screenshots/reader.gif)

| | |
|---|---|
| ![Strony książki jedna pod drugą, obok okładki pozostałych książek](linux/screenshots/34-book-pages.png)<br>Strony jedna pod drugą, obok pozostałe książki | ![Książka w kolorze Wieczorna i sześć kolorów strony](linux/screenshots/38-book-colors.png)<br>Sześć kolorów strony, tu Wieczorna |

### Transfery, które mówią, co się dzieje

Prędkość, bieżący plik, liczba plików gotowych i pozostałych, czas do końca. Możesz wstrzymać kopiowanie i wznowić je, kiedy chcesz. **Na wszystkich systemach; obraz pokazuje Windows.**

![Kolejka transferów na Windows](windows/screenshots/03-transfers.png)

### Serwer jak każdy inny folder

Otwórz serwer SFTP, FTP lub FTPS w panelu i używaj tych samych klawiszy co na dysku. `F4` edytuje plik na serwerze na miejscu, a aplikacja pyta, zanim nadpisze zmianę zrobioną przez kogoś innego. **Na wszystkich systemach; obraz pokazuje macOS.**

![Serwer otwarty w panelu na macOS](macos/screenshots/28-server-panel.png)

### Wszystkie chmury w jednym miejscu

Google Drive, OneDrive, Dropbox, **MEGA**, **pCloud**, Nextcloud, ownCloud, a na Macu także iCloud Drive widać na pasku bocznym obok dysków. Między dwiema chmurami kopiujesz tak jak między dwoma folderami. Aplikacja może też sama robić kopie wybranych folderów w jednej lub kilku chmurach: z podglądem, wcześniejszymi wersjami i hasłem, jeśli chcesz. Nie wymaga logowania, bo pracuje na folderach programów, które już masz. **Na wszystkich systemach.** [Więcej w instrukcji](docs/guide.pl.md#11-chmury)

### Git tam, gdzie Twoje pliki

W repozytorium obok ścieżki widać gałąź, a zmienione pliki mają swój znak. Okno Git zatwierdza zmiany, pokazuje historię jako wykres i pomaga rozwiązać konflikty, a ostatnią operację można cofnąć. Używa Gita z Twojego systemu i nigdy nie pyta o hasło. **Na wszystkich systemach; obraz pokazuje macOS.** [Więcej w instrukcji](docs/guide.pl.md#26-git-i-github)

![Historia z wykresem gałęzi w oknie Git na macOS](macos/screenshots/31-git-history.png)

### Bez zgadywania, gdy plik już istnieje

Oba pliki widać obok siebie, z datą i rozmiarem. Możesz zachować oba, zastąpić, zastąpić tylko starsze albo pominąć. Jedno okno obejmuje wszystkie naraz. **Na wszystkich systemach.**

<img src="macos/screenshots/12-conflict.png" width="620" alt="Okno konfliktu na macOS">

### Zdjęcia z telefonu, do ostatniego pliku

Poluzowany kabel, zamknięty program albo zanik prądu tylko wstrzymuje kopiowanie: rusza ono od środka tego samego pliku. Każda kopia jest jeszcze raz czytana z dysku i porównywana z tym, co wysłał telefon, a raport wymienia to, czego nie udało się skopiować, razem z powodem. W telefonie nic się nie usuwa. **Na wszystkich systemach;** sprawdzone na prawdziwym telefonie z Androidem na Windows, a na macOS i Ubuntu dotąd na udawanych telefonach.

<img src="windows/screenshots/07-phone.png" width="520" alt="Zdjęcia z telefonu na Windows">

### Odtwarzacz, który sam znajduje napisy

Wznawia film tam, gdzie go przerwano, i wczytuje napisy, które leżą obok filmu. Czyta też napisy i ścieżki dźwiękowe z wnętrza plików MKV i MP4. **Na wszystkich systemach.**

![Odtwarzacz na macOS](macos/screenshots/09-player.png)

### Tekst i kod: czytanie i edycja w jednym oknie

`Spacja` pokazuje plik z numerami wierszy i kolorami składni, a `F4` włącza edycję w tym samym miejscu. Szukanie liczy i zaznacza wszystkie trafienia, a jedno kliknięcie sortuje wiersze albo formatuje JSON i XML. **Na wszystkich systemach.**

![Edytor tekstu na Windows](windows/screenshots/14-editor.png)

### Instrukcja zawsze pod ręką

`F1` otwiera opis każdej funkcji, przycisku i skrótu, z wyszukiwarką, w trzynastu językach. **Na wszystkich systemach.**

<img src="windows/screenshots/24-help.png" width="720" alt="Pomoc MarGib Files na Windows">

### Piętnaście motywów, od Sakury po Matrix

Siedem jasnych, siedem ciemnych i jeden pośredni albo po prostu wygląd systemu. Każde okno ma kolory motywu, a kontrast tekstu w każdym z nich wynosi co najmniej 4,5 : 1. **Na wszystkich systemach.**

![Motywy na macOS](macos/screenshots/23-themes.png)

<details>
<summary><b>Więcej obrazów: systemy obok siebie</b></summary>

| macOS | Windows |
|---|---|
| ![Dwa panele na macOS](macos/screenshots/01-dual-pane.png)<br>Dwa panele | ![Dwa panele na Windows](windows/screenshots/01-dual-pane.png)<br>Dwa panele |
| ![Porównywanie na macOS](macos/screenshots/02-compare.png)<br>Porównywanie dwóch folderów | ![Porównywanie na Windows](windows/screenshots/02-compare.png)<br>Porównywanie dwóch folderów |
| ![Jasny motyw na macOS](macos/screenshots/04-light-preview.png)<br>Jasny motyw z panelem podglądu | ![Jasny motyw na Windows](windows/screenshots/04-light-preview.png)<br>Jasny motyw z panelem podglądu |
| ![Zmiana nazw na macOS](macos/screenshots/05-multi-rename.png)<br>Zmiana wielu nazw | ![Zmiana nazw na Windows](windows/screenshots/05-multi-rename.png)<br>Zmiana wielu nazw |
| ![Szukanie na macOS](macos/screenshots/10-search.png)<br>Szukanie po nazwie i tekście | ![Szukanie na Windows](windows/screenshots/10-search.png)<br>Szukanie po nazwie i tekście |
| ![Synchronizacja na macOS](macos/screenshots/11-sync.png)<br>Synchronizacja folderów | ![Synchronizacja na Windows](windows/screenshots/11-sync.png)<br>Synchronizacja folderów |

| Ubuntu | |
|---|---|
| ![Porównywanie na Ubuntu](linux/screenshots/02-compare.png)<br>Porównywanie dwóch folderów | ![Jasny motyw na Ubuntu](linux/screenshots/04-light-preview.png)<br>Jasny motyw z panelem podglądu |
| ![Zmiana nazw na Ubuntu](linux/screenshots/05-multi-rename.png)<br>Zmiana wielu nazw | ![Szukanie na Ubuntu](linux/screenshots/10-search.png)<br>Szukanie po nazwie i tekście |
| ![Synchronizacja na Ubuntu](linux/screenshots/11-sync.png)<br>Synchronizacja folderów | ![Edytor tekstu na Ubuntu](linux/screenshots/14-editor.png)<br>Tekst i kod |
| ![Odtwarzacz na Ubuntu](linux/screenshots/09-player.png)<br>Odtwarzacz z napisami | ![Muzyka na Ubuntu](linux/screenshots/26-sound.png)<br>Muzyka z ruchomymi słupkami |
| ![Folder repozytorium Git na Ubuntu](linux/screenshots/29-git-folder.png)<br>Repozytorium Git w panelu | ![Zmiany w oknie Git na Ubuntu](linux/screenshots/30-git-changes.png)<br>Zmiany i zatwierdzanie |

</details>

## Szybkość

Mediana czasu od polecenia do gotowej listy.

| | macOS | Windows |
|---|---|---|
| Uruchomienie aplikacji | 0,26 s | 1,1 s |
| Folder z 300 plikami (Windows: 120) | 9 ms | 9 ms |
| Folder z 20 000 plików | 10 ms | 65 ms |

Mac ma procesor Apple M5. To dwa różne komputery, więc kolumny nie porównują systemów. [Więcej o Macu](macos/README.pl.md#szybkość-i-rozmiar), [więcej o Windows](windows/README.pl.md#szybkość)

## Pierwsze kroki

| | macOS | Windows i Ubuntu |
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
| [Skróty klawiszowe](docs/shortcuts.pl.md) | Wszystkie systemy obok siebie |
| [Pytania i problemy](docs/faq.pl.md) | Co zrobić, gdy coś nie działa |
| [Zmiany](CHANGELOG.md) | Co nowego w każdej wersji (po angielsku) |
| [Instrukcje PDF](https://files.margib.smallhost.pl) | Z obrazami, dla każdego systemu, w 13 językach, na stronie aplikacji |
| Informacje techniczne | [macOS](macos/README.pl.md), [Windows](windows/README.pl.md), [Ubuntu](linux/README.pl.md): budowanie, kod, ograniczenia |

## Języki

Polski, angielski, niemiecki, francuski, włoski, hiszpański, niderlandzki, portugalski (brazylijski), czeski, ukraiński, japoński, chiński (uproszczony) i koreański.

Wszystkie wersje są kompletne w każdym z trzynastu, razem z instrukcją. Tekstów japońskich, chińskich i koreańskich nie czytała jeszcze osoba, dla której to język ojczysty, więc poprawki są bardzo mile widziane. [Jak dodać lub poprawić tłumaczenie](CONTRIBUTING.md#translations)

## Zgłoś problem lub pomysł

[Otwórz zgłoszenie](https://github.com/MarGib/MarGib-Files/issues/new/choose) po polsku lub angielsku. Na początek wystarczy krótki opis i wersja systemu.

## Inne aplikacje

[MacOS_app](https://github.com/MarGib/MacOS_app) i [Windows_app](https://github.com/MarGib/Windows_app) zbierają moje pozostałe darmowe narzędzia.

## Autor i licencja

**Mariusz Gibki (MarGib)** · [GitHub](https://github.com/MarGib) · [Blog](https://margib.blogspot.com) · [LinkedIn](https://www.linkedin.com/in/mariuszgibki)

MarGib Files to wolne oprogramowanie na licencji [GNU GPL v3.0](LICENSE). Możesz go używać, poznawać jego kod, udostępniać go i zmieniać. Zmienione wersje, które opublikujesz, muszą pozostać otwarte na tej samej licencji.
