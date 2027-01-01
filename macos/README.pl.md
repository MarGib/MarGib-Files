> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na macOS

Strona dla programistów i ciekawych szczegółów. Do używania aplikacji służą: [pobieranie](../README.pl.md#pobieranie), [instalacja i pierwsze uruchomienie](../docs/installation.pl.md#macos), [instrukcja](../docs/guide.pl.md) i [skróty](../docs/shortcuts.pl.md).

![Dwa panele](screenshots/01-dual-pane.png)

## W skrócie

| | |
|---|---|
| **System** | macOS 13 lub nowszy, Apple Silicon i Intel w jednym pliku |
| **Technologia** | Objective-C i AppKit. Bibliotek używa tylko mały program pomocniczy do archiwów i książek: libarchive, liblzma, Zstandard i libmobi |
| **Podpis** | własny certyfikat autora, dzięki czemu macOS po aktualizacji zachowuje dostęp do folderów; bez konta Apple Developer i bez notaryzacji, dlatego [pierwsze uruchomienie trzeba zatwierdzić](../docs/installation.pl.md#pierwsze-uruchomienie) |
| **Dostępność** | według Human Interface Guidelines: kontrast tekstu co najmniej 4,5 : 1 w każdym motywie, Return nigdy nie zatwierdza trwałego usunięcia, żadna informacja nie jest przekazywana samym kolorem, działają ustawienia Zwiększ kontrast i Redukuj ruch |
| **Aktualizacje** | z serwera autora, GitHuba albo własnego serwera; obraz dysku musi mieć podpis autora (ECDSA P-256), a obie wersje zamieniają się miejscami w jednym kroku |
| **Książki** | EPUB, MOBI i AZW3 czyta osobny proces bez dostępu do sieci; strony układa sam program, a przewraca je Metal |
| **Hasła** | zapisywane w Pęku kluczy i tylko na Twoje życzenie; do programu `curl` trafiają poza wierszem poleceń, gdzie mógłby je odczytać inny użytkownik Maca |

## Układ kodu

| Folder | Zawartość |
|---|---|
| [`Sources/Core`](Sources/Core) | Czytanie folderów, kopiowanie, historia, archiwa, telefony, filmy, Git, serwery, kopie zapasowe, strony książek. Bez okien |
| [`Sources/UI`](Sources/UI) | Okna, panele, menu, motywy, odtwarzacz, edytor, czytnik książek |
| [`Help`](Help) | Instrukcja: tekst w każdym języku i zdjęcia |
| [`Languages`](Languages) | Jeden plik na język i [zasady tłumaczenia](Languages/README.md) |
| [`Tests`](Tests) | Testy silnika, okien i tłumaczeń, pliki przykładowe do zrzutów |
| [`../shared`](../shared) | Tabela 29 języków dla kolorów składni, z przykładami, oraz program, który czyta i tworzy archiwa oraz czyta książki. Wspólne z pozostałymi systemami |
| [`Assets`](Assets) | Ikona i okno obrazu dysku |

## Różnice względem wersji Windows

| Windows | macOS |
|---|---|
| Dyski | Woluminy |
| Atrybuty R, H, S, A | R (tylko do odczytu), H (ukryty), L (dowiązanie), X (wykonywalny) |
| Etykiety kolorów zapisane w aplikacji | Tagi Findera |
| Windows Terminal lub PowerShell | Terminal |
| Odtwarza to, co Windows | Odtwarza to, co macOS, a także MKV, WebM i proste AVI. DivX, Xvid i WMV otwierają się w innej aplikacji |

Zaszyfrowane pliki są takie same na obu systemach. [Format (po angielsku)](../windows/Samples/README.md)

## Szybkość i rozmiar

Zmierzone na Apple M5 z macOS 27:

| | Mediana |
|---|---|
| Uruchomienie, aż widać pliki | 0,25 s |
| Wejście do folderu, 300 plików | 9 ms |
| Wejście do folderu, 20 000 plików | 10 ms |
| Powrót do znanego folderu | 6 ms |
| Zmiana karty | 16 ms |
| Wyjście z dysku, który nie odpowiada | 24 ms |

Folder ze 100 000 plików, otwierany pierwszy raz, pojawia się w około 0,13 s (`ls -l` potrzebuje 0,7–1,0 s), sortowanie go trwa 0,05 s, filtrowanie 0,01–0,04 s, a przewinięcie o stronę 3 ms. 5000 małych plików kopiuje się w około 0,5 s (`cp -Rp`: 1,1 s). `./build.sh speed` powtarza te pomiary. Pokazywanie transferów zajmuje około 2% jednego rdzenia procesora. Obraz dysku ma 6 MB, z czego około jednej piątej zajmują zdjęcia instrukcji.

## Budowanie ze źródeł

Wystarczą darmowe Command Line Tools (`xcode-select --install`), Xcode nie jest potrzebny. Pierwsze budowanie wymaga internetu: pobiera źródła libarchive, xz, Zstandard i libmobi i sprawdza ich sumy SHA-256.

```bash
./build.sh
```

Aplikacja pojawi się w `build/`. `./build.sh test` uruchamia testy na tymczasowych folderach. Otwierają one też każde okno w każdym pełnym języku i zgłaszają teksty, które się nie mieszczą.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
