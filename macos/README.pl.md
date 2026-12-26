> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGibFiles na macOS

**Pobierz:** [Apple Silicon (M1 i nowsze), ~280 KB](https://github.com/MarGib/MarGibFiles/raw/main/releases/MarGibFiles-macOS-AppleSilicon.zip) • [Intel, ~310 KB](https://github.com/MarGib/MarGibFiles/raw/main/releases/MarGibFiles-macOS-Intel.zip)

Wymaga macOS 13 lub nowszego. Bez instalatora i bez dołączonych bibliotek: korzysta tylko z tego, co macOS już ma.

![Dwa panele](screenshots/01-dual-pane.png)

## Pierwsze uruchomienie

Aplikacja jest darmowa i nie ma płatnego podpisu Apple Developer, dlatego macOS za pierwszym razem ją blokuje.

1. Rozpakuj ZIP i przenieś `MarGibFiles.app` do folderu `Aplikacje`.
2. Otwórz ją. macOS napisze, że nie może sprawdzić aplikacji. Zamknij komunikat.
3. Wejdź w **Ustawienia systemowe → Prywatność i ochrona**, przewiń w dół i kliknij **Otwórz mimo to**.

Możesz też [zbudować ją samodzielnie](#budowanie-ze-źródeł), wtedy nic nie jest blokowane. Przy pierwszym wejściu do folderów takich jak Biurko, Dokumenty czy Pobrane macOS poprosi o zgodę.

## Funkcje

- **Dwa panele** z kartami, historią, klikalną ścieżką, woluminami, zakładkami, filtrem i paskami rozmiaru.
- **Cofanie i ponawianie** (`⌘Z`, `⇧⌘Z`) kopiowania, przenoszenia, zmiany nazw, nowych plików i folderów, pakowania i Kosza. Zastąpiony plik trafia do Kosza.
- **Filtrowanie przy pisaniu:** litery od razu skracają listę, `Esc` czyści filtr. `+`, `−` i `*` zaznaczają według wzorca, odznaczają i odwracają.
- **Wszystkie pliki z podfolderów** na jednej liście (`⌘B`), z folderem obok nazwy.
- **Kolejka transferów** w tle z prędkością, postępem, pauzą i anulowaniem. Zadania na jednym dysku zewnętrznym lub sieciowym czekają na swoją kolej. Gdy plik już istnieje, pyta: zachować oba, zastąpić czy pominąć.
- **Quick Look** (`Spacja`), **panel podglądu**, **edytor tekstu** (`F4`) oraz **odtwarzacz** audio i wideo z widmem dźwięku (`F3`).
- **Szukanie** po nazwie i po tekście w plikach. Wyniki można wysłać do panelu.
- **Porównywanie** i **synchronizacja** folderów, **porównywanie plików tekstowych**, **szukanie duplikatów**.
- **Zmiana wielu nazw** z licznikiem, podglądem i usuwaniem polskich znaków.
- **Sumy kontrolne** (SHA-256, MD5) i listy `.sha256`, **szyfrowanie AES-256**, **ZIP**, dzielenie i łączenie, metadane i EXIF, rozmiary folderów, eksport listy plików.
- **FTP i FTPS** w panelu. SFTP otwiera się w Terminalu, udziały Windows (SMB) przez Findera. Hasła nigdy nie są zapisywane.
- **Tagi Findera**, Kosz, przeciąganie i upuszczanie, własne polecenia, 7 motywów.
- **Języki:** cały interfejs po polsku, angielsku, niemiecku, francusku, włosku i hiszpańsku. Główne przyciski i kolumny także po niderlandzku, portugalsku, czesku i ukraińsku. Każde tłumaczenie to [osobny plik](Languages/), który łatwo poprawić lub rozbudować.

![Porównywanie folderów](screenshots/02-compare.png)
![Jasny motyw z panelem podglądu](screenshots/03-light-preview.png)
![Zmiana wielu nazw](screenshots/04-multi-rename.png)

## Klawiatura

Na klawiaturze Maca klawisze F mogą wymagać `fn`.

| Klawisz | Działanie | Klawisz | Działanie |
|---|---|---|---|
| `Tab` | Drugi panel | `Spacja` | Quick Look |
| `F2` | Zmień nazwę | `F3` / `F4` | Podgląd / edycja |
| `F5` / `F6` | Kopiuj / przenieś do drugiego panelu | `F7`, `⇧⌘N` | Nowy folder |
| `F8`, `⌘⌫` | Przenieś do Kosza | `⌥⌘⌫` | Usuń trwale |
| `⌘T` / `⌘W` | Nowa / zamknij kartę | `⌘F` / `⇧⌘F` | Filtr / szukanie |
| `⌘Z` / `⇧⌘Z` | Cofnij / ponów | `⌘B` | Wszystkie pliki z podfolderów |
| `⌘K` / `⇧⌘K` | Porównaj / synchronizuj | `⇧⌘M` | Zmień wiele nazw |
| `⌥⌘P` | Panel podglądu | `⇧⌘.` | Ukryte pliki |

`F1` pokazuje pełną listę.

## Różnice względem wersji Windows

| Windows | macOS |
|---|---|
| Dyski | Woluminy |
| Atrybuty R, H, S, A | R (tylko do odczytu), H (ukryty), L (dowiązanie), X (wykonywalny) |
| Etykiety kolorów zapisane w aplikacji | Tagi Findera |
| PowerShell | Terminal |
| Odtwarza to, co Windows | Odtwarza to, co macOS. MKV, AVI i WMV otwierają się w innej aplikacji |

Transfery FTP obejmują pliki, nie całe foldery.

## Szybkość i rozmiar

Zmierzone na Apple M5 z macOS 27: aplikacja zajmuje 595 KB na dysku, okno otwiera się w ok. 0,45 s, a folder z 20 000 plików wczytuje w ok. 0,08 s.

## Budowanie ze źródeł

Wystarczą darmowe Command Line Tools (`xcode-select --install`), Xcode nie jest potrzebny.

```bash
./build.sh
```

Aplikacja pojawi się w `build/`. `./build.sh test` uruchamia testy na tymczasowych folderach. Otwierają one też każde okno w każdym pełnym języku i zgłaszają teksty, które się nie mieszczą.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGibFiles) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
