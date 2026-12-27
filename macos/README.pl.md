> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na macOS

**Pobierz:** [MarGibFiles-macOS.dmg, ~770 KB](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg), jeden plik dla Apple Silicon i Intela

Wymaga macOS 13 lub nowszego. Bez instalatora i bez dołączonych bibliotek: korzysta tylko z tego, co macOS już ma.

![Dwa panele](screenshots/01-dual-pane.png)

## Pierwsze uruchomienie

Aplikacja jest darmowa i nie ma płatnego podpisu Apple Developer, dlatego macOS za pierwszym razem ją blokuje.

1. Otwórz plik DMG i przeciągnij **MarGib Files** na **Applications**. Możesz też kliknąć ją dwukrotnie: sama zaproponuje przeniesienie.
2. Otwórz ją. macOS napisze, że nie może sprawdzić aplikacji. Zamknij komunikat.
3. Wejdź w **Ustawienia systemowe → Prywatność i ochrona**, przewiń w dół i kliknij **Otwórz mimo to**.

Możesz też [zbudować ją samodzielnie](#budowanie-ze-źródeł), wtedy nic nie jest blokowane. Przy pierwszym wejściu do folderów takich jak Biurko, Dokumenty czy Pobrane macOS poprosi o zgodę.

## Funkcje

- **Dwa panele** i **pasek boczny** z miejscami, zakładkami, chmurami, dyskami i telefonami. Kliknięcie z `⌥` otwiera miejsce w drugim panelu, upuszczone pliki są tam kopiowane.
- **Karty**, historia, klikalna ścieżka, która nie przecina nazw w połowie, filtr i paski rozmiaru. Foldery są zawsze przed plikami, w Ustawieniach można je wymieszać.
- **Wszystko tam, gdzie było:** następne uruchomienie otwiera te same foldery, karty, sortowanie i plik, także po nagłym wyłączeniu.
- **Cofanie i ponawianie** (`⌘Z`, `⇧⌘Z`) kopiowania, przenoszenia, zmiany nazw, nowych plików i folderów, pakowania i Kosza, także dla plików z iCloud. Zastąpiony plik trafia do Kosza.
- **Filtrowanie przy pisaniu:** litery od razu skracają listę, `Esc` czyści filtr. `+`, `−` i `*` zaznaczają według wzorca, odznaczają i odwracają.
- **Wszystkie pliki z podfolderów** na jednej liście (`⌘B`), z folderem obok nazwy.
- **Transfery, na które miło patrzeć:** pasek z wykresem prędkości, bieżący plik, liczba plików gotowych i pozostałych, czas do końca, pauza i anulowanie oraz mały pasek w Docku. Mac nie zasypia, dopóki wszystko się nie skopiuje. Zadania na jednym dysku zewnętrznym lub sieciowym czekają na swoją kolej.
- **Zdjęcia z telefonu** (`⇧⌘I`): kopiuje oryginały z iPhone'a, telefonu z Androidem w trybie PTP albo aparatu. Odłączony kabel lub zablokowany telefon tylko wstrzymuje kopiowanie, które potem rusza od środka tego samego pliku. To, co już jest w folderze, zostaje pominięte, każdy plik ma sprawdzany pełny rozmiar, a to, czego nie udało się skopiować, jest na liście z powodem.
- **Konflikty bez zgadywania:** gdy pliki już istnieją, oba widać obok siebie z datą i rozmiarem. Można zachować oba, zastąpić, zastąpić tylko starsze albo pominąć.
- **Quick Look** (`Spacja`), **panel podglądu** i **edytor tekstu** (`F4`).
- **Odtwarzacz** audio i wideo (`Spacja` lub `F3`): skacze w dowolne miejsce pliku każdej wielkości i pokazuje klatkę z miejsca pod wskaźnikiem, wznawia film tam, gdzie go przerwano, sam znajduje napisy w folderze (SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer) i rysuje widmo dźwięku. Pliki, które są tylko w iCloud, najpierw pobiera i pokazuje postęp. Odtwarza MP4, MOV, M4V i 3GP, a własnym czytnikiem także MKV, WebM i AVI, razem z napisami i ścieżkami dźwięku z pliku, bez żadnej konwersji. To, czego macOS nie dekoduje (większość filmów DivX i Xvid, DTS, VP8, WMV), otwiera jednym kliknięciem w innej aplikacji.
- **Pliki, które są tylko w iCloud,** mają na liście małą chmurkę. Dymek i panel podglądu wyjaśniają dlaczego, a pobieranie zaczyna się dopiero po otwarciu.
- **Szukanie** po nazwie i po tekście w plikach. Wyniki można wysłać do panelu.
- **Porównywanie** i **synchronizacja** folderów, **porównywanie plików tekstowych**, **szukanie duplikatów**.
- **Zmiana wielu nazw** z licznikiem, podglądem i usuwaniem polskich znaków.
- **Sumy kontrolne** (SHA-256, MD5) i listy `.sha256`, **szyfrowanie AES-256**, **ZIP**, dzielenie i łączenie, metadane i EXIF, rozmiary folderów, eksport listy plików.
- **Wiersz poleceń** pod panelami (`⌥⌘L`): `cd` zmienia folder w panelu, reszta działa w Terminalu.
- **FTP i FTPS** w panelu. SFTP otwiera się w Terminalu, udziały Windows (SMB) przez Findera. Hasła nigdy nie są zapisywane.
- **Własne ikony:** foldery w kolorze motywu lub tagu, osobny arkusz dla każdego rodzaju pliku, rozróżnione dyski wewnętrzne, zewnętrzne i sieciowe, pendrive'y, telefony, karty pamięci i obrazy dysków.
- **Ikony paska w Twoich kolorach:** czarne lub białe, w jednym kolorze albo każda w swoim. To ustawienie (Widok › Ikony paska narzędzi) jest niezależne od motywu.
- **Wszystkie foldery za jednym razem:** pierwsze uruchomienie pokazuje jedno okno z folderami, które chroni macOS. Jeden przycisk, potem **Pozwól** w każdym pytaniu macOS, a przy każdym folderze pojawia się ptaszek. Jest też droga przez Pełny dostęp do dysku. Później w menu MarGib Files.
- **Tagi Findera**, Kosz, przeciąganie i upuszczanie, własne polecenia, 7 motywów ze zmierzonym kontrastem.
- **Języki:** cały interfejs po polsku, angielsku, niemiecku, francusku, włosku i hiszpańsku. Główne przyciski i kolumny także po niderlandzku, portugalsku, czesku i ukraińsku. Każde tłumaczenie to [osobny plik](Languages/), który łatwo poprawić lub rozbudować.

![Transfery](screenshots/03-transfers.png)
![Zdjęcia z telefonu](screenshots/07-phone.png)
![Odłączony kabel tylko wstrzymuje kopiowanie](screenshots/08-phone-away.png)
![Porównywanie folderów](screenshots/02-compare.png)
![Jasny motyw z panelem podglądu](screenshots/04-light-preview.png)
![Ustawienia](screenshots/06-settings.png)
![Zmiana wielu nazw](screenshots/05-multi-rename.png)

## Klawiatura

Na większości Maców klawisze F wymagają `fn`. Rząd na dole okna pokazuje, jak jest na Twoim.

| Klawisz | Działanie | Klawisz | Działanie |
|---|---|---|---|
| `Tab` | Drugi panel | `Spacja` | Quick Look, odtwarzacz |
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
| Odtwarza to, co Windows | Odtwarza to, co macOS, a także MKV, WebM i proste AVI. DivX, Xvid i WMV otwierają się w innej aplikacji |

Transfery FTP obejmują pliki, nie całe foldery.

## Szybkość i rozmiar

Zmierzone na Apple M5 z macOS 27: aplikacja zajmuje 1,9 MB na dysku (po połowie na każdy rodzaj procesora), okno otwiera się w 0,45–0,5 s, a folder ze 100 000 plików w ok. 0,13 s.

## Budowanie ze źródeł

Wystarczą darmowe Command Line Tools (`xcode-select --install`), Xcode nie jest potrzebny.

```bash
./build.sh
```

Aplikacja pojawi się w `build/`. `./build.sh test` uruchamia testy na tymczasowych folderach. Otwierają one też każde okno w każdym pełnym języku i zgłaszają teksty, które się nie mieszczą.

---
**Autor:** Mariusz Gibki (MarGib) • [GitHub](https://github.com/MarGib/MarGib-Files) • [Blog: margib.blogspot.com](https://margib.blogspot.com)
