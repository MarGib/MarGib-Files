[English](guide.md) · **Polski** · [Strona główna](../README.pl.md)

# Instrukcja

Ta instrukcja opisuje każdą funkcję. Oznaczenia **macOS** i **Windows** wskazują, co się różni albo działa tylko na jednym systemie. Nazwy menu pochodzą z polskiego interfejsu, a zrzuty ekranu pokazują angielski. Wszystkie klawisze są w [Skrótach klawiszowych](shortcuts.pl.md). Aplikacja ma też własną instrukcję: naciśnij `F1`. [Więcej o niej](#24-pomoc-i-nowe-wersje)

**Codzienna praca**

1. [Okno](#1-okno)
2. [Poruszanie się](#2-poruszanie-się)
3. [Zaznaczanie i filtrowanie](#3-zaznaczanie-i-filtrowanie)
4. [Kopiowanie i przenoszenie](#4-kopiowanie-i-przenoszenie)
5. [Gdy plik już istnieje](#5-gdy-plik-już-istnieje)
6. [Tworzenie, zmiana nazw, usuwanie, cofanie](#6-tworzenie-zmiana-nazw-usuwanie-cofanie)

**Zaglądanie do środka**

7. [Szybki przegląd i panel podglądu](#7-szybki-przegląd-i-panel-podglądu)
8. [Odtwarzacz audio i wideo](#8-odtwarzacz-audio-i-wideo)
9. [Edytor tekstu](#9-edytor-tekstu)

**Zdjęcia, chmura, porządek**

10. [Zdjęcia z telefonu lub karty](#10-zdjęcia-z-telefonu-lub-karty)
11. [Pliki, które są tylko w chmurze](#11-pliki-które-są-tylko-w-chmurze)
12. [Szukanie](#12-szukanie)
13. [Porównywanie i synchronizacja](#13-porównywanie-i-synchronizacja)
14. [Duplikaty i rozmiary folderów](#14-duplikaty-i-rozmiary-folderów)
15. [Zmiana wielu nazw](#15-zmiana-wielu-nazw)
16. [Kolorowe etykiety](#16-kolorowe-etykiety)

**Narzędzia i sieć**

17. [Archiwa ZIP](#17-archiwa-zip)
18. [Szyfrowanie](#18-szyfrowanie)
19. [Dzielenie i łączenie](#19-dzielenie-i-łączenie)
20. [Sumy kontrolne, metadane, listy plików](#20-sumy-kontrolne-metadane-listy-plików)
21. [FTP, SFTP i udziały Windows](#21-ftp-sftp-i-udziały-windows)
22. [Wiersz poleceń i własne polecenia](#22-wiersz-poleceń-i-własne-polecenia)
23. [Ustawienia, motywy, języki](#23-ustawienia-motywy-języki)
24. [Pomoc i nowe wersje](#24-pomoc-i-nowe-wersje)

---

## 1. Okno

![Okno MarGib Files](../macos/screenshots/01-dual-pane.png)

- **Dwa panele.** Jeden jest aktywny i ma kolorową ramkę. Polecenia działają w aktywnym panelu, a kopiowanie odbywa się do drugiego. Aktywny panel zmienia `Tab` albo kliknięcie.
- **Pasek boczny** po lewej: miejsca, zakładki, foldery chmur i dyski. Kliknięcie otwiera miejsce w aktywnym panelu, a kliknięcie z `⌥` (**Windows:** z `Alt`) w drugim. Przy dysku zewnętrznym jest przycisk, który go wysuwa. Pod dyskiem widać wolne miejsce; **macOS** pokazuje też pasek z procentem i zajęte miejsce, na przykład 536 / 926 GB, i sam je odświeża.
- **Nad każdym panelem:** wstecz, dalej, klikalna ścieżka, filtr, gwiazdka zakładek i `+` dla nowej karty.
- **Pod każdym panelem:** liczba i rozmiar plików, rozmiar zaznaczenia i wolne miejsce.
- **Klawisze funkcyjne** na dole pokazują najczęstsze polecenia i można je klikać.

Następne uruchomienie otwiera foldery, które zostawiłeś. **macOS** przywraca też wszystkie karty, sortowanie i zaznaczony plik, nawet po nagłym wyłączeniu.

## 2. Poruszanie się

| Chcę | Jak |
|---|---|
| Otworzyć folder lub plik | `Enter` albo dwuklik |
| Przejść folder wyżej | `⌫` / `Backspace` albo kliknięcie wcześniejszej części ścieżki |
| Wrócić i pójść dalej | strzałki nad panelem |
| Mieć folder pod ręką | gwiazdka nad panelem dodaje go do zakładek |
| Pracować w kilku folderach | `⌘T` / `Ctrl+T` otwiera kartę |
| Mieć ten sam folder w obu panelach | `⌥⌘→`, **Windows:** przycisk `=` |
| Wpisać ścieżkę (**macOS**) | `⌘L` |
| Zamienić panele miejscami (**macOS**) | `⌘U` |

**Wszystkie pliki z podfolderów** (`⌘B` / `Ctrl+B`) zamieniają drzewo folderów w jedną listę. Razem z filtrem lub sortowaniem pozwala to na przykład znaleźć największy film w całym folderze. Na **macOS** ten sam skrót, a na **Windows** `Ctrl+R`, przywraca zwykły widok.

![Wszystkie pliki z podfolderów na jednej liście](../macos/screenshots/22-subfolders.png)

Kliknięcie nagłówka kolumny sortuje listę. Foldery są przed plikami; na **macOS** można to wyłączyć w Ustawieniach.

## 3. Zaznaczanie i filtrowanie

**Filtr: po prostu zacznij pisać.** Lista skraca się z każdą literą, a `Esc` ją przywraca. Na **macOS** filtr rozumie też wzorce: `*.jpg`, `>10MB`, `<50KB`. W Ustawieniach możesz wybrać, żeby pisanie przeskakiwało do nazwy.

![Filtrowanie przy pisaniu](../macos/screenshots/21-filter.png)

**Zaznaczanie kilku plików:**

- `Insert` (na **macOS** także `⇧Spacja`) zaznacza plik i przechodzi wiersz niżej.
- Kliknięcie z `⌘` lub `Ctrl` dodaje pojedyncze pliki, a z `Shift` cały zakres.
- `+` zaznacza według wzorca: `*.jpg`, `foto?.png`, `>10MB`, `<50KB`. Na **macOS** `−` odznacza według wzorca.
- `*` odwraca zaznaczenie.

Gdy nic nie jest zaznaczone, polecenia działają na wierszu z kursorem.

## 4. Kopiowanie i przenoszenie

1. Otwórz źródło w jednym panelu, a cel w drugim.
2. Zaznacz pliki lub foldery w panelu źródłowym.
3. Naciśnij `F5`, żeby skopiować, albo `F6`, żeby przenieść.

Możesz też przeciągać pliki między panelami oraz do i z Findera lub Eksploratora plików. Przeciąganie kopiuje, a z `Shift` (na **macOS** także `⌘`) przenosi.

![Kolejka transferów](../macos/screenshots/03-transfers.png)

Transfery działają w tle, więc możesz dalej pracować. Przy każdym widać postęp, prędkość, liczbę plików, czas do końca, bieżący plik oraz przyciski **pauzy** i **anulowania**. **macOS** dodaje wykres prędkości i mały pasek w Docku. Na **Windows** zakończony transfer znika z listy po 15 sekundach.

- Komputer nie zasypia, dopóki trwa kopiowanie.
- Zadania na tym samym dysku zewnętrznym lub sieciowym czekają na swoją kolej, bo tak jest szybciej niż naraz.
- Pliki skopiowane przed anulowaniem zostają w folderze docelowym.

## 5. Gdy plik już istnieje

<img src="../macos/screenshots/12-conflict.png" width="640" alt="Okno konfliktu">

Aplikacja pokazuje datę i rozmiar obu plików i oznacza nowszy. Do wyboru masz:

| Wybór | Wynik |
|---|---|
| **Zachowaj oba** | Kopiowany plik dostaje nową nazwę |
| **Zastąp** | Kopiowany plik zajmuje miejsce starego, a stary trafia do Kosza |
| **Zastąp tylko starsze** | Zastępowane są tylko pliki starsze od kopiowanych |
| **Pomiń** | Istniejący plik zostaje bez zmian |

Na **macOS** jedno okno obejmuje wszystkie konflikty naraz. Na **Windows** decydujesz plik po pliku albo zaznaczasz **Zastosuj wybór do wszystkich kolejnych konfliktów**.

## 6. Tworzenie, zmiana nazw, usuwanie, cofanie

- **Nowy folder:** `F7`. **Nowy plik:** `Shift+F4`.
- **Zmiana nazwy:** `F2`. **Duplikat w tym samym folderze:** `⌘D` / `Ctrl+D`.
- **Kosz:** `F8`. **Trwałe usunięcie:** `⇧F8`; aplikacja zawsze o nie pyta i nie można go cofnąć.
- **Cofnij i ponów:** `⌘Z` i `⇧⌘Z` albo `Ctrl+Z` i `Ctrl+Shift+Z`. Cofanie obejmuje kopiowanie, przenoszenie, zmianę nazwy, nowe pliki i foldery oraz Kosz. Na **Windows** nie obejmuje zmiany wielu nazw naraz.

---

## 7. Szybki przegląd i panel podglądu

**Szybki przegląd (Quick Look):** `Spacja` pokazuje plik w dużym oknie bez uruchamiania programu. Wyświetla obrazy, pliki PDF, tekst i zawartość folderów, a także odtwarza dźwięk i wideo. Na **macOS** pokazuje każdy typ, który zna systemowy Szybki przegląd. Zamyka go `Spacja` lub `Esc`.

**Panel podglądu:** `⌥⌘P` albo `Ctrl+Q` otwiera kolumnę, która podąża za kursorem i pokazuje obraz lub tekst, wymiary i daty.

![Panel podglądu w jasnym motywie](../macos/screenshots/04-light-preview.png)

## 8. Odtwarzacz audio i wideo

Naciśnij `Spację` lub `F3` na pliku dźwiękowym albo filmie.

![Odtwarzacz z napisami](../macos/screenshots/09-player.png)

| | macOS | Windows |
|---|---|---|
| Wideo | MP4, MOV, M4V, 3GP oraz MKV, WebM i część AVI przez własny czytnik aplikacji | MP4, MOV, M4V, 3GP, WMV, AVI, MKV, WebM, jeśli Windows ma kodek |
| Napisy z folderu | SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer | SRT, VTT |
| Napisy i ścieżki dźwięku z pliku | Tak | Nie |
| Klatka z miejsca pod wskaźnikiem na osi czasu | Tak | Nie |
| Wznawianie tam, gdzie przerwano | Tak | Nie |
| Widmo dźwięku | Tak | Tak |
| Prędkość, obrót, pełny ekran | Tak | Tak; MOV, M4V i 3GP bez obrotu |

- **Napisy** wczytują się same, gdy leżą obok filmu i mają podobną nazwę. Na **macOS** `C` pozwala wybrać inny plik, język lub dźwięk, a `G` / `H` przesuwa napisy o pół sekundy.
- **To, czego macOS nie dekoduje** (większość filmów DivX i Xvid, DTS i VP8, WMV), otwiera się jednym kliknięciem w innym programie.

## 9. Edytor tekstu

`F4` otwiera plik tekstowy. Zapis: `⌘S` / `Ctrl+S`, szukanie: `⌘F` / `Ctrl+F`, zawijanie wierszy można włączyć i wyłączyć. Dolny wiersz pokazuje numer wiersza i kolumny. Edytor pyta, zanim zamknie niezapisane zmiany, a na **macOS** ostrzega też, gdy plik zmienił inny program. Pliki większe niż 2 MB otwierają się w podglądzie.

<img src="../macos/screenshots/14-editor.png" width="760" alt="Edytor tekstu">

---

## 10. Zdjęcia z telefonu lub karty

Menu **Polecenia → Zdjęcia z telefonu…**, na **Windows** **Polecenia → Import zdjęć z telefonu / karty SD…**.

### macOS: iPhone, telefon z Androidem, aparat

<img src="../macos/screenshots/07-phone.png" width="560" alt="Zdjęcia z telefonu">

1. Podłącz telefon kablem.
   - **iPhone:** odblokuj go i stuknij **Zaufaj**.
   - **Android:** w powiadomieniu o USB wybierz **Przesyłanie zdjęć (PTP)**.
2. Wybierz folder docelowy i, jeśli chcesz, **Osobny folder na każdy miesiąc**.
3. Rozpocznij kopiowanie.

Aplikacja kopiuje oryginały. Zdjęcia, które już są w folderze, zostają pominięte, więc import można powtarzać w każdej chwili. Gdy kabel się poluzuje albo telefon się zablokuje, kopiowanie czeka i rusza od środka tego samego pliku.

![Odłączony telefon tylko wstrzymuje kopiowanie](../macos/screenshots/08-phone-away.png)

Na końcu dostajesz listę plików, których nie udało się skopiować, z powodem. Najczęstszy: przy włączonych Zdjęciach iCloud część oryginałów jest tylko w iCloud i nie da się ich odczytać przez kabel.

### Windows: karta pamięci, dysk USB, folder aparatu

Importer sam znajduje dyski wymienne i foldery `DCIM`, można też wpisać folder źródłowy. Kopiuje zdjęcia i filmy, na życzenie do folderów `RRRR-MM`, kontynuuje przerwane pliki, sprawdza ich rozmiar i wymienia te, które się nie udały. Telefonu, który nie ma litery dysku (MTP), nie da się odczytać bezpośrednio. Najpierw skopiuj z niego zdjęcia do folderu Eksploratorem plików.

## 11. Pliki, które są tylko w chmurze

**macOS.** Żeby oszczędzać miejsce, iCloud Drive trzyma część plików tylko na serwerze. MarGib Files oznacza je małą chmurką. Pobieranie zaczyna się dopiero, gdy plik otworzysz lub skopiujesz, i wtedy widać postęp. Dymek i panel podglądu wyjaśniają, dlaczego pliku nie ma na Macu.

![Pliki oznaczone chmurką](../macos/screenshots/18-cloud-files.png)

## 12. Szukanie

`⇧⌘F` albo `Ctrl+Shift+F` przeszukuje aktywny folder i wszystkie jego podfoldery.

<img src="../macos/screenshots/10-search.png" width="720" alt="Okno szukania">

- Wpisz część nazwy, tekst z wnętrza plików albo jedno i drugie.
- Na **macOS** nazwa może być też wzorcem, na przykład `*.pdf`.
- Tekst jest szukany w plikach do 2 MB.
- **Przejdź do pliku** (**Windows:** **Przejdź**) otwiera folder wyniku. **Pokaż w panelu** (**Windows:** **Wyślij do panelu**) umieszcza wszystkie wyniki w panelu, gdzie można je kopiować, zmieniać im nazwy i usuwać jak zwykłe pliki.

Lista kończy się na 5000 wyników na **macOS** i na 1500 na **Windows**.

## 13. Porównywanie i synchronizacja

**Porównaj panele** (`⌘K`, **Windows:** **Polecenia → Porównaj panele**) koloruje różnice. Zielone pliki są tylko po jednej stronie. Gdy pliki mają tę samą nazwę, ale inny rozmiar lub datę, nowszy jest niebieski.

![Dwa porównane foldery](../macos/screenshots/02-compare.png)

**Synchronizuj foldery** (`⇧⌘K`, **Windows:** **Polecenia → Synchronizuj katalogi…**) pokazuje, czego brakuje lub co jest nowsze po każdej stronie i w którą stronę zostanie skopiowane. Odznacz to, czego nie chcesz, i zatwierdź.

<img src="../macos/screenshots/11-sync.png" width="720" alt="Synchronizacja">

> [!WARNING]
> Synchronizacja zastępuje starsze pliki nowszymi. Zastąpione pliki trafiają do Kosza. Na **Windows** dyski sieciowe i niektóre dyski USB nie mają Kosza i tam stare pliki przepadają, dlatego najpierw sprawdź listę.

- Porównywane są otwarte foldery. Pliki wewnątrz podfolderu, który istnieje po obu stronach, nie są porównywane; otwórz ten podfolder w obu panelach. Na **Windows** synchronizacja obejmuje tylko pliki, bez podfolderów.
- Synchronizacja nigdy nie usuwa pliku, którego nie ma po drugiej stronie.
- **Sprawdzaj różnice co 60 s** (**Windows:** **Auto-Sync**) powtarza sprawdzanie i pokazuje listę, gdy coś się zmieni. Nigdy nie kopiuje bez Twojej zgody.

**Porównywanie plików tekstowych:** zaznacz po jednym pliku w każdym panelu i wybierz **Polecenia → Porównaj pliki tekstowe**, na **Windows** **Porównaj treść plików**.

<img src="../macos/screenshots/17-text-compare.png" width="600" alt="Porównanie dwóch plików tekstowych">

## 14. Duplikaty i rozmiary folderów

**Znajdź duplikaty** (menu **Polecenia**) porównuje zawartość plików widocznych w obu panelach, a nie tylko ich nazwy. Żeby sprawdzić całe drzewo, najpierw pokaż wszystkie pliki z podfolderów przez `⌘B` / `Ctrl+B`.

<img src="../macos/screenshots/16-duplicates.png" width="700" alt="Duplikaty">

Na **macOS** możesz przenieść zbędne kopie do Kosza, a aplikacja pilnuje, żeby została jedna kopia każdego pliku. Na **Windows** dostajesz listę.

**Oblicz rozmiary folderów** (menu **Polecenia**) uzupełnia rozmiary folderów, a paski pokazują, co zajmuje najwięcej miejsca.

## 15. Zmiana wielu nazw

Zaznacz pliki i wybierz **Polecenia → Zmień wiele nazw…** (`⇧⌘M`), na **Windows** **Edycja → Masowa zmiana nazw…**

<img src="../macos/screenshots/05-multi-rename.png" width="640" alt="Zmiana wielu nazw">

| Pole | Przykład | `IMG_12.jpg` zmienia się w |
|---|---|---|
| Znajdź i zamień | `IMG_` → `Rzym ` | `Rzym 12.jpg` |
| Przedrostek | `Wakacje_` | `Wakacje_IMG_12.jpg` |
| Przedrostek z licznikiem `[C]` | `Wakacje_[C]_` | `Wakacje_01_IMG_12.jpg` |

Lista pokazuje każdą nową nazwę, zanim zatwierdzisz. Możesz też usunąć polskie znaki (`ą` → `a`). **macOS** nie dopuszcza dwóch takich samych nazw, a na **Windows** takie pliki zachowują stare nazwy.

## 16. Kolorowe etykiety

Na **macOS** kliknij plik prawym przyciskiem i wybierz kolor. To tagi Findera, więc widać je także w Finderze. Na **Windows** wybierz **Plik → Ustaw kolorowy tag**; te kolory pamięta sama aplikacja.

---

## 17. Archiwa ZIP

Menu **Plik → Archiwa i szyfrowanie** na **macOS**, pasek narzędzi i menu **Plik** na **Windows**.

- **Spakuj** zaznaczone pliki. Archiwum powstaje na **macOS** w tym samym folderze, a na **Windows** w drugim panelu.
- **Rozpakuj** do nowego folderu o nazwie archiwum.
- **Przeglądaj** zawartość i wyjmij tylko potrzebne pliki.

## 18. Szyfrowanie

**Zaszyfruj AES-256** tworzy nowy plik z rozszerzeniem `.ncenc`. Oryginał zostaje, więc usuń go samodzielnie, jeśli nie powinien zostać. **Odszyfruj** pyta o hasło i odtwarza plik. Pliki zaszyfrowane na Macu otwierają się na Windows i odwrotnie.

> [!CAUTION]
> Zapomnianego hasła nikt nie odzyska. Zanim usuniesz oryginał, odszyfruj raz kopię, żeby sprawdzić hasło.

Klucz powstaje z hasła przez PBKDF2-SHA256 w 100 000 rund. Format chroni treść, ale nie wykrywa, czy ktoś zmienił zaszyfrowany plik.

## 19. Dzielenie i łączenie

**Podziel plik** tnie duży plik na części `.001`, `.002` i kolejne, o rozmiarze podanym w MB. Przydaje się tam, gdzie obowiązuje limit rozmiaru. **Połącz części:** zaznacz plik `.001`, gdy wszystkie części są w jednym folderze. Na **Windows** wynik pojawia się w drugim panelu.

## 20. Sumy kontrolne, metadane, listy plików

- **Sumy kontrolne** pokazują SHA-256 i MD5, na przykład do porównania pobranego pliku z wartością podaną przez autora.
- **Utwórz listę .sha256** zapisuje sumy plików na jednej liście. **Sprawdź** pokazuje później, czy któryś plik się zmienił lub zniknął. Dobre dla archiwów i dysków z kopiami.
- **Metadane i EXIF** pokazują wymiary, aparat, obiektyw, ekspozycję i datę wykonania zdjęcia.
- **Eksportuj listę plików** zapisuje zawartość panelu jako CSV, Markdown lub zwykły tekst.

## 21. FTP, SFTP i udziały Windows

<img src="../macos/screenshots/15-ftp-sites.png" width="580" alt="Serwery FTP">

- **FTP i FTPS** otwierają się w aktywnym panelu. Menu **Idź → Serwery FTP, FTPS i SFTP…**, na **Windows** **Sieć → Menedżer serwerów FTP / FTPS / SFTP…** `F5` pobiera lub wysyła pliki; całe foldery nie są przesyłane.
- **SFTP** otwiera się w oknie terminala, w systemowym programie `sftp`.
- **Udziały Windows (SMB):** wpisz `\\serwer\udział`, na **macOS** także `smb://serwer/udział`.

Aplikacja zapamiętuje serwer, ale **nigdy hasło**. Zwykły FTP wysyła hasła bez szyfrowania, więc wybieraj FTPS lub SFTP, gdy serwer je ma.

## 22. Wiersz poleceń i własne polecenia

- **Wiersz poleceń** pod panelami: `cd folder` zmienia folder w panelu, a wszystko inne działa w Terminalu lub w wierszu poleceń Windows, w bieżącym folderze.
- **Terminal tutaj** otwiera Terminal lub PowerShell w bieżącym folderze.
- **Moje polecenia** (**Windows:** **Własne makra**) przechowują polecenia, których często używasz. `{dir}` oznacza bieżący folder, na przykład `du -sh {dir}/*`.

Polecenia działają z Twoimi uprawnieniami, więc dodawaj tylko te, które rozumiesz.

## 23. Ustawienia, motywy, języki

**macOS:** `⌘,`. **Windows:** **Konfiguracja → Ustawienia / Konfiguracja…**

<img src="../macos/screenshots/06-settings.png" width="520" alt="Ustawienia">

| Ustawienie | macOS | Windows |
|---|---|---|
| Motyw | Systemowy, Jasny, Ciemny, Ciemny ocean, Dracula, Solarized Dark, Wysoki kontrast | Dark Ocean, Dracula, Solarized Dark, High Contrast, Light Clean |
| Ikony paska: czarne lub białe, w jednym kolorze albo każda w swoim | Tak | – |
| Wielkość tekstu | od 10 do 20 | od 11 do 14 |
| Domyślne sortowanie, ukryte pliki, pytanie przed Koszem, bufor kopiowania, opóźnienie podpowiedzi | Tak | Tak |
| Automatyczne rozmiary folderów, pisanie filtruje lub przeskakuje, foldery przed plikami | Tak | – |
| Wyłączenie szukania nowych wersji | Tak | – |

![Motywy](../macos/screenshots/23-themes.png)

**Języki:** polski, angielski, niemiecki, francuski, włoski, hiszpański, niderlandzki, portugalski (brazylijski), czeski i ukraiński. Pierwsze uruchomienie używa języka systemu. Gdy go brakuje, na **Macu** aplikacja bierze następny język z listy w Ustawieniach systemowych, a na końcu angielski. [Które są kompletne](../README.pl.md#języki), [jak dodać nowy](../CONTRIBUTING.md#translations).

## 24. Pomoc i nowe wersje

![Pomoc MarGib Files](../macos/screenshots/24-help.png)

**macOS:** `F1` lub `⌘?` otwiera okno **Pomoc MarGib Files**: każda funkcja, przycisk i skrót, ze zdjęciami, wyszukiwarką i listą tematów, we wszystkich dziesięciu językach. W menu **Pomoc** są też:

- **Skróty klawiszowe** (`⇧F1`): sama lista z wyszukiwarką
- **Autor i licencja** oraz odnośniki do bloga, tej strony i LinkedIn
- **Sprawdź aktualizacje…**
- pełny tekst licencji GPL-3.0

**Windows:** `F1` otwiera krótszą instrukcję po polsku i angielsku, z listą tematów i wyszukiwarką. **Pomoc → Skróty klawiaturowe…** pokazuje samą listę, a **Pomoc → O programie MarGib Files…** autora, licencję i odnośniki.

**Nowe wersje** aplikacja znajduje sama, ale niczego nie instaluje, dopóki nie klikniesz. Na **macOS** nad panelami pojawia się pasek z przyciskami **Co nowego** i **Zaktualizuj i uruchom**, a na **Windows** przycisk z numerem wersji na górze okna. Foldery i ustawienia zostają. [Szczegóły](installation.pl.md#aktualizacja)

> Po każdej aktualizacji macOS znów pyta o dostęp do folderów, bo aplikacja nie ma płatnego podpisu Apple.

---

Coś nie działa? Zajrzyj do [Pytań i problemów](faq.pl.md).
