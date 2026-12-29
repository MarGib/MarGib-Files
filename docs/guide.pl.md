[English](guide.md) · **Polski** · [Strona główna](../README.pl.md)

# Instrukcja

Ta instrukcja opisuje każdą funkcję. Wersje na wszystkie trzy systemy mają takie same menu i funkcje, a oznaczenia **macOS**, **Windows** i **Ubuntu** wskazują różnice. Gdy podane są dwa skróty, drugi jest dla Windows i Ubuntu. Obrazy pokazują Maca, Windows albo Ubuntu. Nazwy menu pochodzą z polskiego interfejsu, a zrzuty ekranu pokazują angielski. Wszystkie klawisze są w [Skrótach klawiszowych](shortcuts.pl.md). Aplikacja ma też własną instrukcję: naciśnij `F1`. [Więcej o niej](#24-pomoc-i-nowe-wersje)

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
9. [Czytanie i edycja tekstu](#9-czytanie-i-edycja-tekstu)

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
25. [Co jest inne na Ubuntu](#25-co-jest-inne-na-ubuntu)

**Git**

26. [Git i GitHub](#26-git-i-github)

---

## 1. Okno

| macOS | Windows |
|---|---|
| ![Okno na macOS](../macos/screenshots/01-dual-pane.png) | ![Okno na Windows](../windows/screenshots/01-dual-pane.png) |

<details>
<summary><b>Okno na Ubuntu</b></summary>

![Okno na Ubuntu](../linux/screenshots/01-dual-pane.png)

</details>

- **Dwa panele.** Jeden jest aktywny i ma kolorową ramkę. Polecenia działają w aktywnym panelu, a kopiowanie odbywa się do drugiego. Aktywny panel zmienia `Tab` albo kliknięcie.
- **Pasek boczny** po lewej: miejsca, zakładki, foldery chmur, telefony i dyski. Kliknięcie otwiera miejsce w aktywnym panelu, a kliknięcie z `⌥` (**Windows** i **Ubuntu:** z `Alt`) w drugim. Przy dysku zewnętrznym jest przycisk, który go wysuwa. Szerokość paska zmienisz, przeciągając jego krawędź. Pod dyskiem widać pasek z procentem oraz zajęte i wolne miejsce. `F9` ukrywa i pokazuje pasek boczny.
- **Nad każdym panelem:** wstecz, dalej, przycisk dysku, klikalna ścieżka, filtr, gwiazdka zakładek i `+` dla nowej karty.
- **Pod każdym panelem:** liczba i rozmiar plików, rozmiar zaznaczenia i wolne miejsce.
- **Klawisze funkcyjne** na dole pokazują najczęstsze polecenia i można je klikać.

Następne uruchomienie otwiera te same karty, foldery i pliki, z tym samym sortowaniem, nawet po nagłym wyłączeniu.

## 2. Poruszanie się

| Chcę | Jak |
|---|---|
| Otworzyć folder lub plik | `Enter` albo dwuklik |
| Przejść folder wyżej | `⌫` / `Backspace` albo kliknięcie wcześniejszej części ścieżki |
| Wrócić i pójść dalej | strzałki nad panelem |
| Mieć folder pod ręką | gwiazdka nad panelem dodaje go do zakładek |
| Pracować w kilku folderach | `⌘T` / `Ctrl+T` otwiera kartę, a krzyżyk na niej lub środkowy przycisk myszy ją zamyka |
| Przywrócić zamkniętą kartę | `⇧⌘T` / `Ctrl+Shift+T` albo prawy przycisk myszy na karcie |
| Mieć ten sam folder w obu panelach | `⌥⌘→` / `Ctrl+=` |
| Wpisać ścieżkę | `⌘L` / `Ctrl+L` |
| Zamienić panele miejscami | `⌘U` / `Ctrl+U` |
| Wybrać dysk dla panelu | przycisk dysku przy ścieżce. Lewy panel: `⌥F1` / `Alt+F1`, prawy: `⌥F2` / `Alt+F2`; na **Ubuntu** `Ctrl+F1` i `Ctrl+F2` |
| Sortować z klawiatury | od `⌃1` do `⌃6` / od `Ctrl+1` do `Ctrl+6` |
| Przestać czekać na dysk lub serwer, który nie odpowiada | `Esc` |

**Wszystkie pliki z podfolderów** (`⌘B` / `Ctrl+B`) zamieniają drzewo folderów w jedną listę. Razem z filtrem lub sortowaniem pozwala to na przykład znaleźć największy film w całym folderze. Ten sam skrót albo `Esc` przywraca zwykły widok.

![Wszystkie pliki z podfolderów na jednej liście](../windows/screenshots/22-subfolders.png)

Kliknięcie nagłówka kolumny sortuje listę. Foldery są przed plikami; można to wyłączyć w Ustawieniach.

## 3. Zaznaczanie i filtrowanie

**Filtr: po prostu zacznij pisać.** Lista skraca się z każdą literą, a `Esc` ją przywraca. Filtr rozumie też wzorce: `*.jpg`, `>10MB`, `<50KB`. W Ustawieniach możesz wybrać, żeby pisanie przeskakiwało do nazwy.

![Filtrowanie przy pisaniu](../macos/screenshots/21-filter.png)

**Zaznaczanie kilku plików:**

- `Insert` albo `⇧Spacja` zaznacza plik i przechodzi wiersz niżej.
- Kliknięcie z `⌘` lub `Ctrl` dodaje pojedyncze pliki, a z `Shift` cały zakres.
- `+` zaznacza według wzorca: `*.jpg`, `foto?.png`, `>10MB`, `<50KB`. `−` odznacza według wzorca.
- `*` odwraca zaznaczenie. Te same polecenia są w menu **Edycja**.

Gdy nic nie jest zaznaczone, polecenia działają na wierszu z kursorem.

## 4. Kopiowanie i przenoszenie

1. Otwórz źródło w jednym panelu, a cel w drugim.
2. Zaznacz pliki lub foldery w panelu źródłowym.
3. Naciśnij `F5`, żeby skopiować, albo `F6`, żeby przenieść.

Możesz też przeciągać pliki między panelami oraz do i z Findera, Eksploratora plików i Plików na Ubuntu. Przeciąganie kopiuje, a z `Shift` (na **macOS** także `⌘`) przenosi. Przytrzymaj pliki przez chwilę nad kartą, a się otworzy. Kopiowanie i wklejanie przez `⌘C` i `⌘V` albo `Ctrl+C` i `Ctrl+V` działa też między aplikacją a tymi programami.

![Kolejka transferów](../windows/screenshots/03-transfers.png)

Transfery działają w tle, więc możesz dalej pracować. Przy każdym widać postęp, prędkość, liczbę plików, czas do końca, bieżący plik oraz przyciski **pauzy** i **anulowania**. Mały pasek pojawia się w Docku lub na pasku zadań, a **macOS** dodaje wykres prędkości. Prędkość kopiowania można ograniczyć w ustawieniach.

- Komputer nie zasypia, dopóki trwa kopiowanie.
- Zadania na tym samym dysku zewnętrznym lub sieciowym czekają na swoją kolej, bo tak jest szybciej niż naraz.
- Plik dostaje właściwą nazwę dopiero wtedy, gdy jego kopia jest cała, więc przerwane kopiowanie nie zostawia połowy pliku.
- Przy przenoszeniu na inny dysk oryginały znikają dopiero po sprawdzeniu kopii. O zbyt małej ilości miejsca aplikacja mówi przed kopiowaniem.
- Pliki skopiowane przed anulowaniem zostają w folderze docelowym.

## 5. Gdy plik już istnieje

<img src="../macos/screenshots/12-conflict.png" width="640" alt="Okno konfliktu">

Aplikacja pokazuje datę i rozmiar obu plików i oznacza nowszy. Do wyboru masz:

| Wybór | Wynik |
|---|---|
| **Zachowaj oba** | Kopiowany plik dostaje numer, na przykład „raport (1).pdf” |
| **Zastąp** | Kopiowany plik zajmuje miejsce starego, a stary trafia do Kosza i cofnięcie go przywraca |
| **Zastąp tylko pliki, które są starsze** | Zastępowane są tylko pliki starsze od kopiowanych |
| **Pomiń te** | Istniejące pliki zostają bez zmian |

Jedno okno obejmuje wszystkie konflikty naraz, także te w folderach, zanim cokolwiek się skopiuje.

## 6. Tworzenie, zmiana nazw, usuwanie, cofanie

- **Nowy folder:** `F7`. **Nowy plik:** `Shift+F4`.
- **Zmiana nazwy:** `F2`. Przy wielu zaznaczonych plikach otwiera okno [Zmień wiele nazw](#15-zmiana-wielu-nazw). **Duplikat w tym samym folderze:** `⌘D` / `Ctrl+D`.
- **Kosz:** `F8`. **Trwałe usunięcie:** `⇧F8`; aplikacja zawsze o nie pyta i nie można go cofnąć.
- **Cofnij i ponów:** `⌘Z` i `⇧⌘Z` albo `Ctrl+Z` i `Ctrl+Shift+Z`. Cofanie obejmuje kopiowanie, przenoszenie, zmianę nazwy, także wielu plików naraz, nowe pliki i foldery, pakowanie i rozpakowanie oraz Kosz.

---

## 7. Szybki przegląd i panel podglądu

**Szybki przegląd (Quick Look):** `Spacja` pokazuje plik w dużym oknie bez uruchamiania programu. Wyświetla obrazy, pliki PDF i zawartość folderów, a także odtwarza dźwięk i wideo. Tekst i kod otwierają się we [własnym oknie](#9-czytanie-i-edycja-tekstu). Na **macOS** pokazuje każdy typ, który zna systemowy Szybki przegląd. `N` i `B` przechodzą do następnego i poprzedniego pliku, a `Spacja` lub `Esc` zamyka okno. `⌘C` albo `Ctrl+C` kopiuje plik, a **Kopiuj obraz** sam obraz, aby wkleić go do wiadomości lub dokumentu. To polecenie jest też w menu obrazu w panelu.

**Panel podglądu:** `⌥⌘P` albo `Ctrl+Q` otwiera kolumnę, która podąża za kursorem i pokazuje obraz, tekst lub klatkę filmu oraz tabelę z rozmiarem, wymiarami i datami.

![Panel podglądu w jasnym motywie](../windows/screenshots/04-light-preview.png)

## 8. Odtwarzacz audio i wideo

Naciśnij `Spację` lub `F3` na pliku dźwiękowym albo filmie.

![Odtwarzacz z napisami](../macos/screenshots/09-player.png)

| | macOS | Windows | Ubuntu |
|---|---|---|---|
| Wideo | MP4, MOV, M4V, 3GP oraz MKV, WebM i część AVI przez własny czytnik aplikacji | MP4, MOV, M4V, 3GP, WMV, AVI, MKV, WebM, jeśli Windows ma kodek | MP4, MOV, M4V, 3GP, MKV, WebM, AVI, WMV, FLV, MPG, MTS i inne |
| Napisy z folderu | SRT, VTT, ASS, MicroDVD, MPL2, TMPlayer | Takie same | Takie same |
| Napisy i ścieżki dźwięku z pliku | Tak | Tak | Tak |
| Klatka z miejsca pod wskaźnikiem na osi czasu | Tak | Tak | Tak |
| Wznawianie tam, gdzie przerwano | Tak | Tak | Tak |
| Widmo dźwięku | Tak | Tak | Tak |
| Prędkość, obrót, pełny ekran | Tak | Tak; niektórych filmów nie da się obrócić | Tak |

<img src="../macos/screenshots/26-sound.png" width="620" alt="Odtwarzacz z ruchomymi słupkami dźwięku">

- **Muzykę** widać jako ruchome słupki, falę albo jedno i drugie. Wybierasz to w rzędzie przycisków.
- **Napisy** wczytują się same, gdy leżą obok filmu i mają podobną nazwę. `C` pozwala wybrać inny plik, język lub ścieżkę dźwięku, a `G` / `H` przesuwa napisy o pół sekundy.
- **To, czego system nie dekoduje**, otwiera się jednym kliknięciem w innym programie. Na **macOS** to większość filmów DivX i Xvid, DTS i VP8 oraz WMV, a na **Windows** zależy to od zainstalowanych kodeków. Na **Ubuntu** kodeki są pakietami systemu, które `apt` instaluje razem z aplikacją, a gdy jakiegoś brakuje, odtwarzacz pokazuje polecenie, które go doda.

## 9. Czytanie i edycja tekstu

`Spacja` lub `F3` na pliku tekstowym albo z kodem pokazuje go od razu, z numerami wierszy i kolorami składni 29 języków. Niczego nie zmienisz przypadkiem: edycję włącza `F4` albo przycisk **Edytuj**, w tym samym oknie i w tym samym miejscu. Dopóki tylko czytasz, okno zamyka `Spacja`, `F3` lub `Esc`. `F4` w panelu od razu otwiera plik do edycji.

| macOS | Windows |
|---|---|
| ![Edytor tekstu na macOS](../macos/screenshots/14-editor.png) | ![Edytor tekstu na Windows](../windows/screenshots/14-editor.png) |

| Chcę | macOS | Windows | Ubuntu |
|---|---|---|---|
| Znaleźć tekst i zobaczyć liczbę trafień | `⌘F` | `Ctrl+F` | `Ctrl+F` |
| Znaleźć i zamienić | `⌥⌘F` | `Ctrl+H` | `Ctrl+H` |
| Przejść do następnego / poprzedniego trafienia | `⌘G` / `⇧⌘G` | `F3` / `Shift+F3` | `F3` / `Shift+F3` |
| Przejść do wiersza | `⌘L` | `Ctrl+G` | `Ctrl+G` |
| Zapisać | `⌘S` | `Ctrl+S` | `Ctrl+S` |

[Wszystkie klawisze edytora](shortcuts.pl.md#edytor-tekstu)

- **Szukanie** może uwzględniać wielkość liter, całe słowa i wyrażenia regularne oraz pokazać listę wszystkich trafień. Na **macOS** i **Ubuntu** może też ograniczyć się do zaznaczonych wierszy. Trafienia są zaznaczone w tekście i przy pasku przewijania. Zaznacz słowo, aby zobaczyć, ile razy występuje.
- **Porządkowanie** jest pod przyciskiem **Porządkuj** (na Ubuntu z różdżką). Sortuje wiersze, usuwa powtórzone i puste oraz spacje na końcach wierszy, zmienia wielkość liter, zamienia tabulatory na spacje i odwrotnie, formatuje JSON i XML. Każdy krok można cofnąć.
- **Wygląd:** numery wierszy, kolory, zawijanie, znaki spacji i końców wierszy, wielkość tekstu i statystyka. Na macOS i Windows są pod przyciskiem **Aa**, a na Ubuntu mają własne przyciski po prawej, a statystyka jest pod **Porządkuj**.
- **Dolny pasek** pokazuje miejsce kursora, język, kodowanie i końce wierszy. Kliknij trzy ostatnie, aby je zmienić; na **Windows** kodowanie i końce wierszy można zmienić tylko podczas edycji. Zapis zachowuje kodowanie i końce wierszy pliku, chyba że je zmienisz. Gdy jakiejś litery nie ma w kodowaniu, aplikacja o tym powie i zaproponuje UTF-8.
- **Duże pliki:** edytować można pliki do 50 MB. Większe otwierają się tylko do czytania i widać z nich najwyżej pierwsze 100 MB.

Edytor pyta, zanim zamknie niezapisane zmiany, i ostrzega, gdy plik zmienił inny program.

<details>
<summary><b>29 języków</b></summary>

JSON, YAML, TOML, INI, XML, HTML, CSS, JavaScript, TypeScript, Python, C, C++, C#, Objective-C, Java, Kotlin, Swift, Go, Rust, PHP, Ruby, SQL, Bash, PowerShell, Batch, Markdown, Dockerfile, Makefile i Diff.

</details>

---

## 10. Zdjęcia z telefonu lub karty

Menu **Polecenia → Zdjęcia z telefonu…** (`⇧⌘I` / `Ctrl+Shift+I`) albo **Import zdjęć** na pasku bocznym.

### Podłączenie telefonu

Użyj kabla. Niektóre kable tylko ładują; wtedy spróbuj innego.

- **iPhone:** odblokuj go i stuknij **Zaufaj**.
- **Android na Windows i Ubuntu:** w powiadomieniu o USB wybierz **Przesyłanie plików**.
- **Android na macOS:** w tym samym powiadomieniu wybierz **Przesyłanie zdjęć (PTP)**. Mac pokazuje wtedy tylko zdjęcia i filmy z folderów DCIM i Pictures. Do pozostałych folderów użyj Windows lub Ubuntu.

### Kopiowanie zdjęć i filmów

| macOS | Windows |
|---|---|
| ![Zdjęcia z telefonu na macOS](../macos/screenshots/07-phone.png) | ![Zdjęcia z telefonu na Windows](../windows/screenshots/07-phone.png) |

<details>
<summary><b>Zdjęcia z telefonu na Ubuntu</b></summary>

<img src="../linux/screenshots/07-phone.png" width="560" alt="Zdjęcia z telefonu na Ubuntu">

</details>

1. Wybierz foldery, zdjęcia, filmy lub jedno i drugie oraz daty. Pojedyncze pliki wybierzesz po przełączeniu z **Foldery** na **Wszystkie pliki**: to tabela z szukaniem i filtrami według rozmiaru, daty, folderu lub **Bez kopii**.
2. Wybierz folder docelowy i **Układ folderów**, na przykład według roku i miesiąca. Okno od razu pokazuje, czy wszystko się zmieści.
3. Kliknij **Kopiuj i sprawdź**. Okno można ukryć i pracować dalej.

**Każda kopia jest sprawdzana:** aplikacja jeszcze raz czyta ją z dysku i porównuje z tym, co wysłał telefon. **Pokaż raport** wymienia każdy plik, także te, których nie udało się skopiować, razem z powodem. Pliki, które już są w folderze, nie kopiują się drugi raz, więc import można powtarzać w każdej chwili.

**Po przerwie** kopiowanie rusza od środka tego samego pliku:

| Co się stało | Co zrobić |
|---|---|
| Kabel się poluzował albo telefon się zablokował | Podłącz lub odblokuj telefon, a kopiowanie ruszy samo |
| Dysk z kopiami został odłączony | Podłącz go ponownie |
| Program został zamknięty albo zabrakło prądu | Uruchom program, gdy podłączone są ten sam telefon i dysk. Na **Windows** kopiowanie ruszy samo; na **macOS** i **Ubuntu** kliknij **Dokończ** na pasku bocznym, jeśli nie ruszy |

![Odłączony telefon tylko wstrzymuje kopiowanie](../macos/screenshots/08-phone-away.png)

**W telefonie nic się nie usuwa ani nie zmienia.** Ta wersja tylko kopiuje.

> Sprawdzone na prawdziwym telefonie z Androidem (Samsung Galaxy S25 Ultra) na Windows. Na macOS i Ubuntu dotąd tylko w testach na udawanym telefonie, a na żadnym systemie jeszcze nie na prawdziwym iPhonie. Zanim samodzielnie usuniesz zdjęcia z telefonu, zajrzyj do raportu i otwórz kilka kopii.

Przy włączonych Zdjęciach iCloud część oryginałów jest tylko w iCloud i nie da się ich odczytać przez kabel. Najpierw pobierz je w telefonie. Na iPhonie opcja **Zachowaj oryginały** w **Ustawienia → Aplikacje → Zdjęcia** wyłącza przerabianie zdjęć dla komputerów. Kopiowanie jest wtedy także szybsze.

### Telefon w panelu

Kliknij telefon na pasku bocznym, a otworzy się w panelu jak dysk, ze swoimi folderami. **Wszystkie zdjęcia i filmy** to jedna lista z filtrami. Na **macOS** i **Ubuntu** zielony znaczek oznacza w niej, że plik ma już kopię na komputerze.

`Spacja` pokazuje plik, a `F5` kopiuje go do drugiego panelu, z takim samym sprawdzeniem. Polecenia, które zmieniłyby coś w telefonie, są wyłączone.

| macOS | Windows |
|---|---|
| ![Telefon w panelu na macOS](../macos/screenshots/27-phone-panel.png) | ![Wszystkie zdjęcia i filmy telefonu na Windows](../windows/screenshots/27-phone-panel.png) |

<details>
<summary><b>Telefon w panelu na Ubuntu</b></summary>

![Telefon w panelu na Ubuntu](../linux/screenshots/27-phone-panel.png)

</details>

### Karta pamięci, dysk USB, folder aparatu

Okno zdjęć kopiuje też z karty, dysku lub dowolnego folderu, z takim samym sprawdzeniem: kliknij **Wybierz…** obok **Skąd**.

## 11. Pliki, które są tylko w chmurze

Żeby oszczędzać miejsce, iCloud Drive, OneDrive i podobne usługi trzymają część plików tylko na serwerze. MarGib Files oznacza je małą chmurką. Pobieranie zaczyna się dopiero, gdy plik otworzysz lub skopiujesz, i wtedy widać postęp. Panel podglądu mówi, że plik jest tylko w chmurze.

Na **Ubuntu** nie ma takich plików. Foldery Google Drive, Dropbox, OneDrive, Nextcloud i MEGA pojawiają się na pasku bocznym, gdy leżą w folderze domowym, i działają jak każdy inny folder.

![Pliki oznaczone chmurką](../macos/screenshots/18-cloud-files.png)

## 12. Szukanie

`⇧⌘F` albo `Ctrl+Shift+F` przeszukuje aktywny folder i wszystkie jego podfoldery.

<img src="../windows/screenshots/10-search.png" width="720" alt="Okno szukania">

- Szukanie zaczyna się w aktywnym folderze; możesz wpisać lub wybrać inny.
- Wpisz część nazwy lub wzorzec, na przykład `*.pdf`, tekst z wnętrza plików albo jedno i drugie.
- Tekst jest szukany w plikach do 2 MB.
- `Spacja` pokazuje plik z wyniku. **Przejdź do pliku** otwiera folder wyniku. **Pokaż w panelu** umieszcza wszystkie wyniki w panelu, gdzie można je kopiować, zmieniać im nazwy i usuwać jak zwykłe pliki.

Lista kończy się na 5000 wyników.

## 13. Porównywanie i synchronizacja

**Porównaj panele** (`⌘K` / `Ctrl+K`) koloruje różnice. Zielone pliki są tylko po jednej stronie. Gdy pliki mają tę samą nazwę, ale inny rozmiar lub datę, nowszy jest niebieski. Zawartości folderów, które są po obu stronach, tu się nie porównuje; robi to synchronizacja.

![Dwa porównane foldery](../macos/screenshots/02-compare.png)

**Synchronizuj foldery** (`⇧⌘K` / `Ctrl+Shift+K`) pokazuje, czego brakuje lub co jest nowsze po każdej stronie i w którą stronę zostanie skopiowane. Odznacz to, czego nie chcesz, i zatwierdź.

<img src="../windows/screenshots/11-sync.png" width="720" alt="Synchronizacja">

> [!WARNING]
> Synchronizacja zastępuje starsze pliki nowszymi. Zastąpione pliki trafiają do Kosza, a cofnięcie je przywraca. Serwery, dyski sieciowe i niektóre dyski USB nie mają Kosza, dlatego najpierw sprawdź listę.

- Foldery, które są po obu stronach, są sprawdzane w środku, na każdą głębokość. Taki, który się różni, ma własny wiersz z liczbą różnic. Podwójne kliknięcie otwiera go w obu panelach i tam możesz go zsynchronizować.
- Pliki są porównywane według nazwy, rozmiaru i daty, a nie zawartości.
- Dwa pliki z tą samą datą i innym rozmiarem nie są zaznaczone, bo nie wiadomo, który jest dobry.
- Aplikacja nie wchodzi w dowiązania do folderów. Okno podaje, ile pominęło dowiązań i różniących się plików ukrytych, i wymienia foldery, których nie udało się odczytać.
- Synchronizacja nigdy nie usuwa pliku, którego nie ma po drugiej stronie.
- **Sprawdzaj różnice co 60 s** powtarza sprawdzanie i pokazuje listę, gdy coś się zmieni. Nigdy nie kopiuje bez Twojej zgody.

**Porównywanie plików tekstowych:** zaznacz po jednym pliku w każdym panelu i wybierz **Polecenia → Porównaj pliki tekstowe**. Oba teksty stoją obok siebie, a przyciski prowadzą od jednej różnicy do następnej.

<img src="../macos/screenshots/17-text-compare.png" width="600" alt="Porównanie dwóch plików tekstowych">

## 14. Duplikaty i rozmiary folderów

**Znajdź duplikaty** (menu **Polecenia**) porównuje zawartość plików widocznych w obu panelach, a nie tylko ich nazwy. Żeby sprawdzić całe drzewo, najpierw pokaż wszystkie pliki z podfolderów przez `⌘B` / `Ctrl+B`.

<img src="../windows/screenshots/16-duplicates.png" width="700" alt="Duplikaty">

Zbędne kopie możesz przenieść do Kosza, a aplikacja pilnuje, żeby została jedna kopia każdego pliku. Okno mówi, ile miejsca się zwolni.

**Oblicz rozmiary folderów** (menu **Polecenia**) uzupełnia rozmiary folderów, a paski pokazują, co zajmuje najwięcej miejsca.

## 15. Zmiana wielu nazw

Zaznacz pliki i wybierz **Polecenia → Zmień wiele nazw…** (`⇧⌘M` / `Ctrl+Shift+M`).

<img src="../macos/screenshots/05-multi-rename.png" width="640" alt="Zmiana wielu nazw">

| Pole | Przykład | `IMG_12.jpg` zmienia się w |
|---|---|---|
| Znajdź i zamień | `IMG_` → `Rzym ` | `Rzym 12.jpg` |
| Przedrostek | `Wakacje_` | `Wakacje_IMG_12.jpg` |
| Przedrostek z licznikiem `[C]` | `Wakacje_[C]_` | `Wakacje_01_IMG_12.jpg` |

Lista pokazuje każdą nową nazwę, zanim zatwierdzisz. Wielkość liter przy szukaniu nie ma znaczenia. Możesz też usunąć polskie znaki (`ą` → `a`). Aplikacja nie dopuszcza dwóch takich samych nazw, a cofnięcie przywraca stare.

## 16. Kolorowe etykiety

Kliknij plik prawym przyciskiem i wybierz kolor albo użyj **Plik → Etykieta koloru**. Na **macOS** to tagi Findera, więc widać je także w Finderze. Na **Windows** i **Ubuntu** pokazuje je tylko MarGib Files, a sam plik się nie zmienia.

---

## 17. Archiwa ZIP

Menu **Plik → Archiwa i szyfrowanie**.

- **Spakuj** zaznaczone pliki. Archiwum powstaje w tym samym folderze. Pliki z różnych folderów, na przykład z wyników szukania, trafiają do jednego archiwum; gdy dwa mają tę samą nazwę, zachowują swoje foldery.
- **Rozpakuj** do nowego folderu o nazwie archiwum. Pojawia się on w drugim panelu.
- **Przeglądaj** zawartość i wyjmij tylko potrzebne pliki.

Nazwy z polskimi i innymi narodowymi literami w starszych archiwach, na przykład z Windows, czytają się poprawnie, gdy zapisano je w języku aplikacji.

## 18. Szyfrowanie

**Zaszyfruj AES-256** tworzy nowy plik z rozszerzeniem `.mgenc`. Oryginał zostaje, więc usuń go samodzielnie, jeśli nie powinien zostać. **Odszyfruj** pyta o hasło i odtwarza plik. Złe hasło i uszkodzony plik są zawsze wykrywane, a wtedy żaden plik nie powstaje. Pliki zaszyfrowane na jednym systemie otwierają się na dwóch pozostałych.

> [!CAUTION]
> Zapomnianego hasła nikt nie odzyska. Zanim usuniesz oryginał, odszyfruj raz kopię, żeby sprawdzić hasło.

Klucz powstaje z hasła przez PBKDF2-SHA256 w 600 000 rund. Podpis całego pliku (HMAC-SHA256) jest sprawdzany przed odszyfrowaniem. [Szczegóły formatu (po angielsku)](../windows/Samples/README.md)

## 19. Dzielenie i łączenie

**Podziel plik** tnie duży plik na części `.001`, `.002` i kolejne, o rozmiarze podanym w MB. Przydaje się tam, gdzie obowiązuje limit rozmiaru. **Połącz części:** zaznacz plik `.001`, gdy wszystkie części są w jednym folderze. Gdy brakuje części w środku, aplikacja poda jej nazwę i niczego nie połączy. Części i połączony plik pojawiają się w drugim panelu.

## 20. Sumy kontrolne, metadane, listy plików

- **Sumy kontrolne** pokazują SHA-256 i MD5, na przykład do porównania pobranego pliku z wartością podaną przez autora. Przy wielu zaznaczonych plikach widać listę; wklej sumę, a aplikacja powie, do którego pliku pasuje.
- **Utwórz listę .sha256** zapisuje sumy plików na jednej liście. **Sprawdź** pokazuje później, czy któryś plik się zmienił lub zniknął, i wymienia każdy z nich. Dobre dla archiwów i dysków z kopiami.
- **Metadane i EXIF** pokazują wymiary, aparat, obiektyw, ekspozycję i datę wykonania zdjęcia.
- **Eksportuj listę plików** zapisuje zawartość panelu jako CSV, Markdown lub zwykły tekst.

## 21. FTP, SFTP i udziały Windows

<img src="../windows/screenshots/15-ftp-sites.png" width="580" alt="Okno z zapisanymi serwerami">

### Otwieranie serwera

1. Wybierz **Sieć → Serwery FTP, FTPS i SFTP…**
2. Wybierz protokół i wpisz serwer, użytkownika i hasło. Jeśli logujesz się kluczem SSH, zostaw hasło puste.
3. Kliknij **Połącz**. Serwer otworzy się w aktywnym panelu i pojawi się na pasku bocznym w grupie **Serwery**, gdzie można go też rozłączyć.

Możesz też wpisać lub wkleić w polu ścieżki adres, na przykład `sftp://użytkownik@serwer/folder`.

- **SFTP** korzysta z Twoich kluczy, agenta SSH i nazw z pliku `~/.ssh/config`. Przy pierwszym połączeniu aplikacja pokazuje odcisk klucza serwera; porównaj go z tym, który podaje właściciel serwera. Jeśli klucz później się zmieni, aplikacja nie łączy się i mówi dlaczego.
- **FTPS:** gdy certyfikat serwera nie jest znany, aplikacja pokazuje jego odcisk i wysyła hasło dopiero po Twojej zgodzie. **macOS** i **Windows** pamiętają odpowiedź i ostrzegają, gdy certyfikat się zmieni. **Ubuntu** pyta przy każdym połączeniu, bo system nie zapamiętuje odpowiedzi.
- **FTP** wysyła hasła bez szyfrowania, więc wybieraj SFTP lub FTPS, gdy serwer je ma.

Hasło jest **zapisywane tylko wtedy, gdy tak wybierzesz**: na **macOS** w Pęku kluczy, na **Windows** w Menedżerze poświadczeń, a na **Ubuntu** w bazie kluczy.

### Praca na serwerze

| macOS | Windows |
|---|---|
| ![Serwer otwarty w prawym panelu, na macOS](../macos/screenshots/28-server-panel.png) | ![Serwer otwarty w lewym panelu, na Windows](../windows/screenshots/28-server-panel.png) |

Klawisze są takie same jak na dysku: `F2` zmienia nazwę, `F4` edytuje, `F5` kopiuje, `F6` przenosi, `F7` tworzy folder, `F8` usuwa, a `Spacja` pokazuje plik. Działa też szukanie, porównywanie i synchronizacja, a pliki można przesłać z jednego serwera na drugi.

> [!WARNING]
> Serwer nie ma Kosza. Tego, co tam usuniesz lub zastąpisz, nie da się przywrócić.

- **Edycja:** zapis odsyła plik na serwer. Jeśli ktoś go tam w tym czasie zmienił, aplikacja pyta, czy anulować, zapisać pod inną nazwą, czy nadpisać. `Enter` otwiera plik w jego programie, a to, co tam zapiszesz, też wraca na serwer.
- **Nie udało się wysłać?** Taka zmiana zostaje na komputerze, a aplikacja znów proponuje jej wysłanie, także po ponownym uruchomieniu. Jeśli jej nie potrzebujesz, wybierz **Odrzuć zmiany**; plik na serwerze zostaje taki, jaki jest.
- **Zerwane połączenie:** kopiowanie samo łączy się ponownie, a duży plik rusza od środka, jeśli serwer na to pozwala. Na **Ubuntu** przez FTP plik zaczyna się od początku. Gdy serwer nadal nie odpowiada, kopiowanie czeka na Ciebie. Panel zachowuje listę, a przycisk **Połącz ponownie** przywraca połączenie.
- **Etykiety i Terminal:** na **macOS** i **Windows** kolorowe etykiety, Terminal i wiersz poleceń nie działają w folderze serwera. Na **Ubuntu** działają, bo system pokazuje serwer jako folder. Polecenia i tak wykonuje Twój komputer, a nie serwer.
- Na **Windows** SFTP sprawdzono w Windows 11. Jeśli w Windows 10 hasło nie działa, zaloguj się kluczem.

### Udziały Windows (SMB)

Wybierz **Sieć → Połącz z udziałem Windows (SMB)…**, a potem wpisz `\\serwer\udział` lub `smb://serwer/udział`.

Na dysku sieciowym dowiązanie do innego folderu może wyglądać jak zwykły folder. Gdy je usuniesz lub przeniesiesz, mogą zniknąć też pliki z tamtego folderu. Aplikacja przed tym ostrzega; na **macOS** przed przeniesieniem folderu na inny dysk i przed usunięciem na stałe. Zgódź się tylko wtedy, gdy wiesz, że w środku nie ma dowiązań.

## 22. Wiersz poleceń i własne polecenia

- **Wiersz poleceń** pod panelami: `cd folder` zmienia folder w panelu, a wszystko inne działa w Terminalu (**macOS**, **Ubuntu**) lub w wierszu poleceń Windows, w bieżącym folderze.
- **Terminal tutaj** otwiera terminal w bieżącym folderze. Na **Windows** to Windows Terminal, jeśli jest zainstalowany, a w przeciwnym razie PowerShell.
- **Moje polecenia** przechowują polecenia, których często używasz. `{dir}` oznacza bieżący folder, na przykład `du -sh {dir}/*` na **macOS** i **Ubuntu** albo `tree {dir}` na **Windows**.

Polecenia działają z Twoimi uprawnieniami, więc dodawaj tylko te, które rozumiesz.

## 23. Ustawienia, motywy, języki

`⌘,` albo `Ctrl+,`, a w menu: **MarGib Files → Ustawienia…** na macOS i **Plik → Ustawienia…** na Windows i Ubuntu. Okno może zostać otwarte podczas pracy, a każda zmiana działa od razu.

| macOS | Windows |
|---|---|
| ![Ustawienia na macOS](../macos/screenshots/06-settings.png) | ![Ustawienia na Windows](../windows/screenshots/06-settings.png) |

| Ustawienie | macOS | Windows | Ubuntu |
|---|---|---|---|
| [Motyw](#motywy) | Tak | Tak | Tak |
| Ikony paska: czarne lub białe, w jednym kolorze albo każda w swoim | Tak | Tak | Tak |
| Wielkość tekstu | od 10 do 20 | od 10 do 20 | od 10 do 20 |
| Domyślne sortowanie, ukryte pliki, foldery przed plikami, pytanie przed Koszem, opóźnienie podpowiedzi | Tak | Tak | Tak |
| Kolumna z atrybutami, automatyczne rozmiary folderów, pisanie filtruje lub przeskakuje | Tak | Tak | Tak |
| Wyłączenie szukania nowych wersji | Tak | Tak | Tak |
| Limit prędkości kopiowania | Tak | Tak | Tak |
| [Git](#26-git-i-github): znaki w folderach, przygaszanie pomijanych plików, zaufane repozytoria | Tak | Tak | Tak |
| Przyciski paska narzędzi i ich kolejność (**Widok → Dostosuj pasek narzędzi…**) | Tak | Tak | Tak |

### Motywy

| Rodzaj | Motywy |
|---|---|
| Jasne | Jasny, Samuraj, Bambus, Sakura, Sepia, Fiord, Lawenda |
| Ciemne | Ciemny, Ciemny ocean, Dracula, Solarized Dark, Wysoki kontrast, Matrix, Orange |
| Pośredni | Sahara |
| Taki jak komputer | **Jak w systemie** |

Motyw wybierzesz w ustawieniach albo w menu **Widok → Motyw**. Jego kolory mają wszystkie okna, także edytor tekstu, odtwarzacz i ustawienia.

![Motywy](../windows/screenshots/23-themes.png)

### Języki

Polski, angielski, niemiecki, francuski, włoski, hiszpański, niderlandzki, portugalski (brazylijski), czeski, ukraiński, japoński, chiński (uproszczony) i koreański. Pierwsze uruchomienie używa języka systemu. Gdy go brakuje, na **Macu** aplikacja bierze następny język z listy w Ustawieniach systemowych, a na końcu angielski. Wszystkie wersje i ich instrukcje są kompletne w każdym z trzynastu. Tekstów japońskich, chińskich i koreańskich nie czytała jeszcze osoba, dla której to język ojczysty, więc poprawki są bardzo mile widziane. [Jak dodać nowy](../CONTRIBUTING.md#translations).

## 24. Pomoc i nowe wersje

![Pomoc MarGib Files](../windows/screenshots/24-help.png)

`F1` (na **macOS** także `⌘?`) otwiera okno **Pomoc MarGib Files**: każda funkcja, przycisk i skrót, z wyszukiwarką i listą tematów, we wszystkich trzynastu językach. Na **macOS** są tam też zdjęcia. W menu **Pomoc** są też:

- **Skróty klawiszowe** (`⇧F1`): sama lista z wyszukiwarką
- **Autor i licencja** oraz odnośniki do bloga, tej strony i LinkedIn
- **Sprawdź aktualizacje…**
- **Licencja GPL-3.0**: pełny tekst

**Nowe wersje** aplikacja znajduje sama, ale niczego nie instaluje, dopóki nie klikniesz. Na **macOS** nad panelami pojawia się pasek z przyciskami **Co nowego** i **Zaktualizuj i uruchom**, a na **Windows** przycisk na górze okna. Na **Ubuntu** pojawia się pasek taki jak na Macu, a nowa wersja instaluje się bez hasła. Foldery i ustawienia zostają. Szczegóły: [macOS](installation.pl.md#aktualizacja), [Windows](installation.pl.md#aktualizacja-1), [Ubuntu](installation.pl.md#aktualizacja-2)

> Od wersji 3.2.3 aktualizacja na macOS zachowuje dostęp do folderów. Po aktualizacji ze starszej wersji macOS zapyta o nie jeszcze raz.

## 25. Co jest inne na Ubuntu

| | |
|---|---|
| Dyski paneli | `Ctrl+F1` i `Ctrl+F2`, bo `Alt+F1` i `Alt+F2` należą do Ubuntu |
| Kolumna z atrybutami | Pokazuje uprawnienia (`rwx`), bo Linux nie ma atrybutów takich jak Windows |
| FTP, SFTP i SMB | Działają przez składnik systemu (GVfs). Certyfikat serwera FTPS trzeba zaakceptować przy każdym połączeniu. Przez FTP przerwany plik zaczyna się od początku |
| Filmy i muzyka | Kodeki są pakietami systemu i instalują się razem z aplikacją |
| Zdjęcia z iPhone'a (HEIC) | Też potrzebują dwóch pakietów systemu, które od wersji 3.2.2 instalują się razem z aplikacją |
| Aktualizacje | Instaluje je menedżer pakietów systemu. Gdy jest zajęty, aplikacja czeka, a potem instaluje sama |
| Pliki tylko w chmurze | Nie istnieją, bo na Ubuntu nie ma takich programów iCloud i OneDrive |

| Ubuntu | |
|---|---|
| ![Ustawienia na Ubuntu](../linux/screenshots/06-settings.png)<br>Ustawienia | ![Serwery, także SFTP na Ubuntu](../linux/screenshots/15-ftp-sites.png)<br>Serwery, także SFTP |
| ![Wszystkie konflikty w jednym oknie na Ubuntu](../linux/screenshots/12-conflict.png)<br>Wszystkie konflikty w jednym oknie | ![Edytor tekstu na Ubuntu](../linux/screenshots/14-editor.png)<br>Edytor tekstu |

## 26. Git i GitHub

Ten rozdział jest dla osób, które pracują z [Gitem](https://git-scm.com). W zwykłych folderach nic z tego nie widać.

W folderze repozytorium Git obok ścieżki widać **gałąź**, liczbę zmienionych plików oraz to, co czeka na wysłanie (`↑`) lub pobranie (`↓`). Kliknięcie gałęzi otwiera polecenia. Menu **Git** i jego przycisk na pasku narzędzi pojawiają się tylko w takim folderze. Wszystko działa z Gitem zainstalowanym w systemie, w wersji 2.26 lub nowszej. Gdy go brakuje, kliknięcie znacznika obok ścieżki pomaga go zainstalować.

![Folder repozytorium Git na macOS, z gałęzią obok ścieżki i znakami przy zmienionych plikach](../macos/screenshots/29-git-folder.png)

| Znak | Znaczenie |
|---|---|
| `M` `N` `R` | Zmieniony, nowy, ze zmienioną nazwą |
| `!` | W konflikcie |
| Kropka | Folder, w którym są zmiany |
| Przygaszona nazwa | Git pomija ten plik |

### Zatwierdzanie

`⌘G` albo `Ctrl+G` otwiera okno Git. Zaznacz pliki, napisz, co zmieniasz, i kliknij **Zatwierdź**. Zatwierdzenie zostaje na komputerze, dopóki go nie wyślesz.

![Zmienione pliki, opis i różnice w oknie Git na macOS](../macos/screenshots/30-git-changes.png)

- **Tylko część pliku:** każdy zmieniony fragment ma w różnicach własne pole wyboru.
- **Popraw poprzednie zatwierdzenie** zmienia jego opis lub dodaje pliki, dopóki nie ma go na serwerze.
- Pliki, które mogą zawierać hasło lub klucz, i bardzo duże nie są zaznaczone, a aplikacja mówi dlaczego. **Ignoruj** dopisuje plik do `.gitignore`.
- **Odłóż na później…** (w Gicie: `stash`) zabiera zmiany, a folder jest czysty. Czekają po lewej, a **Przywróć** oddaje je z powrotem.
- **Przywróć ostatnią wersję…** przywraca plik z ostatniego zatwierdzenia. Obecny trafia do Kosza.

### Serwer

Aplikacja łączy się z serwerem tylko na Twoje polecenie: **Sprawdź serwer** sprawdza, co nowego, i nie zmienia plików, **Pobierz** bierze nowe zatwierdzenia, a **Wyślij** wysyła Twoje.

Gdy nowe zatwierdzenia są po obu stronach, nic nie łączy się samo. Aplikacja pokazuje, ile ich jest po każdej stronie, i daje wybór: **Połącz** albo **Moje na wierzchu**, czyli zapisanie od nowa Twoich niewysłanych zatwierdzeń.

Aplikacja nigdy nie pyta o hasło, bo Git loguje się tak samo jak w terminalu. Jeśli GitHub odmówi, aplikacja proponuje logowanie przez przeglądarkę; na **Windows** otwiera ją sam Git. **Otwórz na GitHubie** pokazuje stronę repozytorium, a **Kopiuj link do pliku** daje adres pliku.

### Gałęzie i historia

![Historia z wykresem gałęzi w oknie Git na macOS](../macos/screenshots/31-git-history.png)

- Po lewej są gałęzie i etykiety, z polem szukania i filtrem osób. Podwójne kliknięcie przechodzi na gałąź, a prawy przycisk pokazuje, co jeszcze można z nią zrobić.
- Historia to wykres wszystkich gałęzi. Szukaj w niej po opisie, autorze, zmienionym tekście lub numerze.
- `⌘E` albo `Ctrl+E` porównuje dwie wersje **obok siebie**, z zaznaczonym każdym zmienionym słowem. W panelu pokazuje, co się zmieniło w wybranym pliku.
- **Kto zmienił wiersze** pokazuje przy każdym wierszu, kto i kiedy zmienił go ostatnio.
- **Ten folder z przeszłości…** otwiera w panelu folder taki, jaki był w starszej wersji. Można go przeglądać, przeszukiwać i kopiować z niego, a na dysku nic się nie zmienia.
- **Pokaż tylko zmienione pliki** zbiera je w panelu na jednej liście. W oknie szukania **Tylko pliki zapisane w Git** pomija to, co Git ignoruje.

![Dwie wersje pliku obok siebie na Ubuntu](../linux/screenshots/33-git-compare.png)

### Łączenie i konflikty

Kliknij gałąź prawym przyciskiem, aby połączyć ją ze swoją. Z Gitem 2.38 lub nowszym okno z góry mówi, w których plikach będzie konflikt.

![Rozwiązywanie konfliktu na macOS: u góry obie wersje, pod nimi wynik](../macos/screenshots/32-git-conflict.png)

Obie wersje stoją obok siebie, a wynik jest pod nimi. Przy każdym konflikcie wybierz **Weź moje**, **Weź drugie** lub **Weź oba** albo wpisz wynik samodzielnie. **Przerwij i wróć** przywraca stan sprzed łączenia.

### Cofanie i porządki

- `⌘Z` albo `Ctrl+Z` w oknie Git cofa ostatnią operację, także po ponownym uruchomieniu. Tego, co jest już na serwerze, tak nie cofniesz.
- **Uporządkuj** zmienia kolejność, opisy i liczbę zatwierdzeń, których nie ma jeszcze na serwerze.
- **Cofnij bezpiecznie…** jest dla zatwierdzeń z serwera: nowe zatwierdzenie wycofuje zmiany, a historia zostaje.
- **Posprzątaj scalone gałęzie…** pokazuje gałęzie, których praca jest już w głównej, i usuwa te, które zaznaczysz.

> Do cofania aplikacja prowadzi w repozytorium zapis `refs/margib/undo`. Zwykłe wysłanie go nie obejmuje. Programy, które pokazują wszystko, co jest w repozytorium, pokażą go jako dodatkowy wpis.

### Polecenia

`⌘L` albo `Ctrl+L` przechodzi do wiersza na dole okna Git. Działa w nim każde polecenie Gita, z podpowiedziami poleceń, opcji, gałęzi i plików: `Tab` przyjmuje podpowiedź, a `↑` wraca do wcześniejszych poleceń. Przed poleceniem, przez które coś by przepadło, aplikacja pokazuje, co dokładnie. Potoki, inne programy i polecenia otwierające edytor są dla terminala.

### Klonowanie, nowe repozytoria, projekty

- **Sieć → Klonuj repozytorium…** pobiera repozytorium spod podanego adresu albo zakłada nowe w bieżącym folderze.
- **Dodaj do Moich projektów** umieszcza repozytorium na pasku bocznym, z liczbą zmienionych plików i zatwierdzeń do wysłania.

### Zaufanie

Repozytorium może mieć własne programy, które Git by uruchomił. Aplikacja je zauważa i najpierw pyta. Zgódź się tylko wtedy, gdy wiesz, kto je przygotował. Zaufanie cofniesz w ustawieniach. Tam też można wyłączyć Git: **Pokazuj Git w folderach**.

---

Coś nie działa? Zajrzyj do [Pytań i problemów](faq.pl.md).
