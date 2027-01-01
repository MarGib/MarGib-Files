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
   - [Czytanie książek i plików PDF](#czytanie-książek-i-plików-pdf)
8. [Odtwarzacz audio i wideo](#8-odtwarzacz-audio-i-wideo)
9. [Czytanie i edycja tekstu](#9-czytanie-i-edycja-tekstu)

**Zdjęcia, chmura, porządek**

10. [Zdjęcia z telefonu lub karty](#10-zdjęcia-z-telefonu-lub-karty)
11. [Chmury: Google Drive, OneDrive, Dropbox, MEGA, pCloud i inne](#11-chmury)
12. [Szukanie](#12-szukanie)
13. [Porównywanie i synchronizacja](#13-porównywanie-i-synchronizacja)
14. [Duplikaty i rozmiary folderów](#14-duplikaty-i-rozmiary-folderów)
15. [Zmiana wielu nazw](#15-zmiana-wielu-nazw)
16. [Kolorowe etykiety](#16-kolorowe-etykiety)

**Narzędzia i sieć**

17. [Archiwa](#17-archiwa)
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

**Udostępnianie, kopie, strony**

27. [Udostępnianie zdjęć i plików](#27-udostępnianie-zdjęć-i-plików)
28. [Kopie do chmur](#28-kopie-do-chmur)
29. [Strony internetowe](#29-strony-internetowe)
30. [Przesiadka z Total Commandera](#30-przesiadka-z-total-commandera)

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
- **Pasek boczny** po lewej: miejsca, zakładki, chmury, telefony, serwery i dyski, a także Twoje projekty i kopie. Kliknięcie otwiera miejsce w aktywnym panelu, a kliknięcie z `⌥` (**Windows** i **Ubuntu:** z `Alt`) w drugim. Przy dysku zewnętrznym jest przycisk, który go wysuwa. Szerokość paska zmienisz, przeciągając jego krawędź. Pod dyskiem widać pasek z procentem oraz zajęte i wolne miejsce. `F9` ukrywa i pokazuje pasek boczny. Na jego dole jest numer wersji, a kliknięcie go szuka nowszej.
- **Nad każdym panelem:** wstecz, dalej, przycisk dysku, klikalna ścieżka, filtr, gwiazdka zakładek i `+` dla nowej karty.
- **Pod każdym panelem:** liczba i rozmiar plików, rozmiar zaznaczenia i wolne miejsce.
- **Klawisze funkcyjne** na dole pokazują najczęstsze polecenia i można je klikać.
- **Jeden panel na całą szerokość:** `⇧F9` / `Shift+F9` zwija drugi panel do wąskiego paska. Ten sam skrót albo kliknięcie paska go rozwija.

Następne uruchomienie otwiera te same karty, foldery i pliki, z tym samym sortowaniem, nawet po nagłym wyłączeniu.

## 2. Poruszanie się

| Chcę | Jak |
|---|---|
| Otworzyć folder lub plik | `Enter` albo dwuklik |
| Przejść folder wyżej | `⌫` / `Backspace` albo kliknięcie wcześniejszej części ścieżki |
| Wrócić i pójść dalej | strzałki nad panelem |
| Trafić w dowolne miejsce po kilku literach | `⌘P` / `Ctrl+P` otwiera **Przejdź do…** |
| Wrócić do ostatniego folderu | `⌥↓` / `Alt+↓` |
| Mieć folder pod ręką | gwiazdka nad panelem dodaje go do zakładek |
| Pracować w kilku folderach | `⌘T` / `Ctrl+T` otwiera kartę, a krzyżyk na niej lub środkowy przycisk myszy ją zamyka |
| Przywrócić zamkniętą kartę | `⇧⌘T` / `Ctrl+Shift+T` albo prawy przycisk myszy na karcie |
| Mieć ten sam folder w obu panelach | `⌥⌘→` / `Ctrl+=` |
| Wpisać ścieżkę | `⌘L` / `Ctrl+L` |
| Zamienić panele miejscami | `⌘U` / `Ctrl+U` |
| Wybrać dysk dla panelu | przycisk dysku przy ścieżce. Lewy panel: `⌥F1` / `Alt+F1`, prawy: `⌥F2` / `Alt+F2`; na **Ubuntu** `Ctrl+F1` i `Ctrl+F2` |
| Sortować z klawiatury | od `⌃1` do `⌃6` / od `Ctrl+1` do `Ctrl+6` |
| Przestać czekać na dysk lub serwer, który nie odpowiada | `Esc` |

**Przejdź do…** znajduje zakładki, ostatnie foldery, karty, dyski, serwery, projekty i polecenia. `Enter` otwiera miejsce w tym panelu, a `⌘Enter` lub `Ctrl+Enter` w drugim. Można też wpisać ścieżkę, a `Tab` ją dokończy. Naciśnięte dwa razy `⌘P` lub `Ctrl+P` pokazuje same zakładki. Prawym przyciskiem możesz nadać zakładce literę i wtedy ta jedna litera ją otwiera.

**Lista ostatnich folderów** zostaje na tym komputerze. W ustawieniach można ją wyczyścić albo wyłączyć.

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
- `*` odwraca zaznaczenie.
- `⌥+` / `Alt++` zaznacza wszystkie pliki tego samego typu co plik pod kursorem, a `⌥−` / `Alt+-` je odznacza.
- `/` przywraca zaznaczenie sprzed ostatniego kopiowania, zmiany nazwy lub innej pracy, więc z tymi samymi plikami można zrobić coś jeszcze. Kolejne naciśnięcie cofa się dalej.

Te polecenia są też w menu **Edycja**.

**Wzorce można łączyć** średnikiem, w filtrze i przy zaznaczaniu:

| Wzorzec | Wynik |
|---|---|
| `*.jpg; *.png` | jedno albo drugie |
| `*.jpg; >10MB` | tylko duże zdjęcia |
| `!kopia*` | wszystko poza nazwami, które zaczynają się od „kopia” |
| `<7d` | pliki młodsze niż siedem dni; są też `h`, `w` i `y`: godziny, tygodnie i lata |

Gdy nic nie jest zaznaczone, polecenia działają na wierszu z kursorem.

## 4. Kopiowanie i przenoszenie

1. Otwórz źródło w jednym panelu, a cel w drugim.
2. Zaznacz pliki lub foldery w panelu źródłowym.
3. Naciśnij `F5`, żeby skopiować, albo `F6`, żeby przenieść.

Możesz też przeciągać pliki między panelami oraz do i z Findera, Eksploratora plików i Plików na Ubuntu. Przeciąganie kopiuje, a z `Shift` (na **macOS** także `⌘`) przenosi. Przytrzymaj pliki przez chwilę nad kartą, a się otworzy. Kopiowanie i wklejanie przez `⌘C` i `⌘V` albo `Ctrl+C` i `Ctrl+V` działa też między aplikacją a tymi programami.

**Kopiuj do…** (`⇧F5` / `Shift+F5`) kopiuje lub przenosi do wpisanego folderu, bez otwierania go. Może wziąć tylko pliki pasujące do wzorca i nadać im nowe nazwy: `Lato [C]` daje `Lato 01.jpg`, `Lato 02.jpg` i tak dalej.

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
| **Zdecyduj osobno** | Otwiera listę, na której każdy plik dostaje własny wybór. `Spacja` go zmienia, `F3` pokazuje oba pliki, a `Enter` kontynuuje |

Jedno okno obejmuje wszystkie konflikty naraz, także te w folderach, zanim cokolwiek się skopiuje.

## 6. Tworzenie, zmiana nazw, usuwanie, cofanie

- **Nowy folder:** `F7`. **Nowy plik:** `Shift+F4`.
- **Zmiana nazwy:** `F2`. Przy wielu zaznaczonych plikach otwiera okno [Zmień wiele nazw](#15-zmiana-wielu-nazw). **Duplikat w tym samym folderze:** `⌘D` / `Ctrl+D`.
- **Kosz:** `F8`. **Trwałe usunięcie:** `⇧F8`; aplikacja zawsze o nie pyta i nie można go cofnąć.
- **Cofnij i ponów:** `⌘Z` i `⇧⌘Z` albo `Ctrl+Z` i `Ctrl+Shift+Z`. Cofanie obejmuje kopiowanie, przenoszenie, zmianę nazwy, także wielu plików naraz, nowe pliki i foldery, pakowanie i rozpakowanie oraz Kosz.
- **Właściwości:** `⌥Enter` / `Alt+Enter` otwiera okno systemu z prawami, datami i rozmiarem.
- **Otwórz w** pod prawym przyciskiem myszy podaje programy, które znają ten plik. Program domyślny się nie zmienia.

---

## 7. Szybki przegląd i panel podglądu

**Szybki przegląd (Quick Look):** `Spacja` pokazuje plik w dużym oknie bez uruchamiania programu. Wyświetla obrazy, [książki i pliki PDF](#czytanie-książek-i-plików-pdf) i zawartość folderów, a także odtwarza dźwięk i wideo. Tekst i kod otwierają się we [własnym oknie](#9-czytanie-i-edycja-tekstu). Na **macOS** pokazuje każdy typ, który zna systemowy Szybki przegląd. `N` i `B` przechodzą do następnego i poprzedniego pliku, a `Spacja` lub `Esc` zamyka okno. `⌘C` albo `Ctrl+C` kopiuje plik, a **Kopiuj obraz** sam obraz, aby wkleić go do wiadomości lub dokumentu. To polecenie jest też w menu obrazu w panelu.

**Porządkowanie zdjęć, filmów i muzyki** odbywa się w tym samym oknie. W jednym panelu otwórz folder ze zdjęciami, a w drugim folder na te wybrane, na pierwszym pliku naciśnij `Spację` i decyduj o kolejnych. Gdy zaznaczysz kilka plików, zobaczysz tylko je.

| Klawisz | Działanie |
|---|---|
| `N` / `B` | Następny / poprzedni plik |
| `F2` | Zmiana nazwy |
| `Delete` | Do Kosza, a w oknie pojawia się następny plik |
| `F5` / `F6` | Kopiowanie / przeniesienie do folderu z drugiego panelu |
| `⌘Z` / `Ctrl+Z` | Cofnięcie ostatniego kroku |
| `L` | Lista plików obok obrazu |
| `⌘I` / `Ctrl+I` | Szczegóły: data, aparat, obiektyw, długość, miejsce |
| `+` `-` `0` | Większe, mniejsze, całe zdjęcie |

Po wpisaniu nazwy **Zapisz i następny** albo `Tab` podpowiada następnemu plikowi tę samą nazwę z kolejnym numerem. Napisy filmu zmieniają nazwę razem z nim.

**Panel podglądu:** `⌥⌘P` albo `Ctrl+Q` otwiera kolumnę, która podąża za kursorem i pokazuje obraz, tekst lub klatkę filmu oraz tabelę z rozmiarem, wymiarami i datami.

![Panel podglądu w jasnym motywie](../windows/screenshots/04-light-preview.png)

### Czytanie książek i plików PDF

Naciśnij `Spację` na książce EPUB, MOBI lub AZW3, także z końcówką AZW albo PRC, i czytaj od razu. Książki otwierają się też wprost z archiwum i z serwera. Obok książki jest lista pozostałych książek z folderu z okładkami; `L` ją chowa i pokazuje, a `N` i `B` otwierają następną i poprzednią.

**Dwa widoki.** Książka najpierw otwiera się jako **Strony**, jedna pod drugą, z numerem strony i powiększeniem na dole. Przełącznik u góry albo `K` zmienia widok na **Książkę**: dwie strony obok siebie i kartki, które przewracasz myszą albo strzałkami. Miejsce w tekście zostaje to samo, a aplikacja pamięta wybór.

![Strony książki jedna pod drugą](../linux/screenshots/34-book-pages.png)

![Otwarta książka z kartką przewracaną myszą](../linux/screenshots/35-book-turn.png)

| Klawisz | Działanie |
|---|---|
| `K` | Strony albo Książka |
| `A` | Wygląd strony: wielkość i krój liter, sposób przewracania, jedna lub dwie strony, brzeg tekstu |
| `C` / `⇧C` lub `Shift+C` | Następny / poprzedni kolor strony |
| `T` | Spis treści i zakładki |
| `D` | Dodanie lub usunięcie zakładki |
| `⌘F` / `Ctrl+F` | Szukanie w tekście |
| `⌘G` / `Ctrl+G` | Przejście do strony |
| `W` / `P` | Szerokość okna / cała strona, w Stronach |
| `+` / `-` | Większe / mniejsze litery |
| `F` | Pełny ekran |

[Wszystkie klawisze czytnika](shortcuts.pl.md#czytnik-książek-i-plików-pdf)

**Sześć kolorów strony:** Biała, Papier z delikatną fakturą, Sepia, Zielona, Wieczorna z kremowymi literami na ciemnym brązie i Noc z białymi literami na prawie czarnej stronie. Przycisk obok **Aa** pokazuje wszystkie. Kolor przyjmuje całe okno książki, a reszta aplikacji zachowuje swój motyw. Dopóki nic nie wybierzesz, jasna aplikacja daje białą stronę, a ciemna Noc.

| | |
|---|---|
| ![Sześć kolorów strony](../linux/screenshots/38-book-colors.png)<br>Kolory strony | ![Wygląd strony](../linux/screenshots/36-book-look.png)<br>Wygląd strony |
| ![Spis treści i zakładki](../linux/screenshots/37-book-contents.png)<br>Spis treści, a pod nim zakładki | ![Książka zablokowana przez księgarnię](../linux/screenshots/39-book-locked.png)<br>Książka zablokowana przez księgarnię |

**Miejsce jest zapamiętane** w 500 ostatnio czytanych książkach, razem z zakładkami. Aplikacja poznaje książkę po zawartości, więc nowa nazwa albo inny folder niczego nie gubią. Wszystko zostaje na Twoim komputerze. W ustawieniach można to wyłączyć i wyczyścić.

**Pliki PDF** mają ten sam pasek: numer strony, powiększenie, spis treści, szukanie, zakładki i kopiowanie tekstu, a `R` obraca strony. Nie mają widoku Książka ani kolorów strony, bo ich układ jest stały. Na **Windows** mają numer strony, powiększenie i zakładki, ale bez spisu treści, szukania i kopiowania tekstu.

**Czego czytnik nie robi:** nie otwiera książek zablokowanych przez księgarnię (DRM), ale pokazuje ich okładkę i tytuł i mówi dlaczego. Nie otwiera jeszcze plików FB2 ani komiksów CBZ i CBR. Albumy i podręczniki ze stałym układem pokazuje jako zwykły tekst z obrazami.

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

## 11. Chmury

Pasek boczny pokazuje chmury, których programy działają na tym komputerze. Kliknięcie otwiera chmurę w panelu, a tam kopiujesz, przenosisz, zmieniasz nazwy, podglądasz i szukasz jak na dysku. Gdy w każdym panelu jest inna chmura, `F5` kopiuje z jednej do drugiej. Aplikacja nie loguje się na Twoje konta i nie zna haseł: pliki wysyła i pobiera program danej chmury.

| Chmura | Co widać na pasku | Warto wiedzieć |
|---|---|---|
| iCloud Drive | Jej folder (**macOS**, a na **Windows** z programem iCloud dla Windows) | |
| Google Drive | Jej folder albo osobny dysk | Na **Ubuntu** przez ustawienia systemu albo rclone |
| OneDrive | Folder każdego konta, prywatnego i firmowego | |
| Dropbox | Folder każdego konta | |
| MEGA | Folder, który synchronizujesz w programie MEGA | Może leżeć gdziekolwiek, a widać go, gdy MEGA działa |
| pCloud | Dysk **pCloud Drive** | Pliki są w chmurze i prawie nie zajmują miejsca na komputerze |
| Nextcloud, ownCloud | Folder każdego połączenia | |
| Box, Proton Drive | Ich folder (**macOS** i **Windows**) | Na **Ubuntu** dodaj go ręcznie |

**Brakuje chmury?** Kliknij prawym przyciskiem nagłówek **Chmury**, wskaż folder i wybierz usługę. Od tej pory działa jak znaleziona sama, także jako miejsce na kopie zapasowe. Prawy przycisk na chmurze ją ukrywa. Jedno i drugie jest też w ustawieniach. Gdy program, na przykład MEGA, jest zainstalowany, a jego folderu nie widać, mówi o tym jego wiersz, a kliknięcie prowadzi do dodania folderu.

**MEGA krok po kroku:** zainstaluj program MEGA, zaloguj się w nim i wybierz folder do synchronizacji. Pojawi się w grupie **Chmury**, gdy MEGA działa. Jeśli go tam nie ma, kliknij prawym przyciskiem nagłówek **Chmury** i dodaj ten folder.

**pCloud krok po kroku:** zainstaluj pCloud Drive i zaloguj się w nim. Jego dysk pojawi się w grupie **Chmury**. Gdy pCloud jest zamknięty, dysk znika, a kopie zapasowe czekają na jego powrót.

> [!WARNING]
> To, co usuniesz w folderze chmury, znika też z serwera i z innych Twoich urządzeń.

### Pliki, które są tylko w chmurze

Żeby oszczędzać miejsce, iCloud Drive, OneDrive i podobne usługi trzymają część plików tylko na serwerze. Na **macOS** i **Windows** MarGib Files oznacza je małą chmurką. Na **macOS** widać ją w iCloud Drive, Google Drive, OneDrive, Dropbox, Box i Proton Drive, a MEGA, pCloud, Nextcloud i ownCloud tego nie podają. Pobieranie zaczyna się dopiero, gdy plik otworzysz lub skopiujesz, i widać wtedy postęp. Panel podglądu informuje, że plik jest tylko w chmurze.

![Pliki oznaczone chmurką](../macos/screenshots/18-cloud-files.png)

**Ubuntu** nie oznacza pojedynczych plików. Pokazuje za to konta z ustawień Ubuntu, a kliknięcie je łączy.

[Jak zrobić kopię do chmury](#28-kopie-do-chmur)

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

## 17. Archiwa

**Archiwum otwiera się jak folder.** Naciśnij `Enter` na pliku ZIP, 7Z, RAR, TAR, ISO, CAB, DEB lub innym archiwum. Nic się przy tym nie rozpakowuje.

- `F3` pokazuje plik z archiwum, a `F5` wypakowuje zaznaczone pliki do drugiego panelu. Przejście wyżej z początku archiwum z niego wychodzi.
- Szukanie działa także w środku, po nazwie i po tekście w plikach.
- Archiwum w kilku częściach otwiera się z dowolnej z nich.
- **Otwórz archiwum** w menu **Plik → Archiwa i szyfrowanie** pokazuje też, co jest w środku plików DOCX, JAR i podobnych, które `Enter` otwiera w ich programach.

**ZIP można zmieniać jak folder:** kopiować do niego pliki, edytować je klawiszem `F4`, zmieniać nazwy, usuwać i tworzyć foldery. Cofanie działa, dopóki archiwum jest otwarte. Pozostałe rodzaje, a także archiwa podpisane i podzielone na części, można tylko czytać.

**Rozpakuj** (`⌥F9` / `Alt+F9`) umieszcza całe archiwum w osobnym folderze w drugim panelu. Kliknięcie nazwy formatu obok ścieżki daje więcej: rozpakowanie w inne miejsce, sprawdzenie, czy archiwum jest całe, porównanie z drugim panelem i inne litery w nazwach.

**Spakuj…** (`⌥F5` / `Alt+F5`, na **Ubuntu** w menu) tworzy archiwum z zaznaczonych plików, także z kilku folderów. Gdy dwa mają tę samą nazwę, zachowują swoje foldery.

| Format | Kiedy wybrać |
|---|---|
| ZIP | Otwiera się na każdym komputerze |
| 7Z | Zwykle najmniejszy plik |
| TAR.GZ | Dla Linuksa i serwerów |
| TAR.XZ | Mniejszy niż TAR.GZ, ale wolniejszy |
| TAR.ZST | Bardzo szybki, ale potrzebuje nowszych programów |

ZIP i 7Z mogą mieć hasło. Aplikacja pamięta je tylko tak długo, jak długo archiwum jest otwarte, a zapomnianego nikt nie odzyska. Gdy archiwum po rozpakowaniu zajęłoby ponad 10 GB i było ponad 200 razy większe, aplikacja najpierw pyta.

Nazwy z polskimi i innymi narodowymi literami w starszych plikach ZIP, na przykład z Windows, czytają się poprawnie, gdy zapisano je w języku aplikacji.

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

Klawisze są takie same jak na dysku: `F2` zmienia nazwę, `F4` edytuje, `F5` kopiuje, `F6` przenosi, `F7` tworzy folder, `F8` usuwa, a `Spacja` pokazuje plik. Działa też szukanie, porównywanie i synchronizacja, a pliki można przesłać z jednego serwera na drugi. Jeśli prowadzisz stronę, zajrzyj do rozdziału [Strony internetowe](#29-strony-internetowe).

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

- **Wiersz poleceń** pod panelami, widoczny od pierwszego uruchomienia: piszesz jak w terminalu, w folderze, który masz przed oczami. `cd folder` zmienia folder w panelu. Każde inne polecenie otwiera w tym folderze okno Terminala (**macOS**, **Ubuntu**) lub Wiersza polecenia (**Windows**) i tam pokazuje wynik. Menu **Widok** albo `⌥⌘L` / `Ctrl+F9` ukrywa go i pokazuje.

| Zadanie | macOS | Windows | Ubuntu |
|---|---|---|---|
| Przejście do folderu, folder wyżej | `cd Projekty`, `cd ..` | `cd Projekty`, `cd ..` | `cd Projekty`, `cd ..` |
| Największe pliki na górze | `ls -lhS` | `dir /o-s` | `ls -lhS` |
| Słowo w plikach dziennika | `grep -in "error" *.log` | `findstr /n /i "error" *.log` | `grep -in "error" *.log` |
| Suma kontrolna pliku | `shasum -a 256 plik.zip` | `certutil -hashfile plik.zip SHA256` | `sha256sum plik.zip` |
| Stan repozytorium | `git status` | `git status` | `git status` |
| Logowanie na serwer | `ssh jan@serwer.example.com` | `ssh jan@serwer.example.com` | `ssh jan@serwer.example.com` |

Wiersz nie pamięta poprzednich poleceń, nie uzupełnia nazw klawiszem `Tab` i nie przekazuje zaznaczonych plików. Nazwę ze spacją po `cd` wpisz bez cudzysłowu. W folderze na serwerze **macOS** przyjmuje tylko `cd`, a **Windows** nie używa tam wiersza.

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
| Szukanie nowych wersji i [miejsca, w których ich szukać](#24-pomoc-i-nowe-wersje) | Tak | Tak | Tak |
| Ostatnie foldery: włączone, wyłączone, wyczyść | Tak | Tak | Tak |
| Które chmury są na pasku bocznym | Tak | Tak | Tak |
| Zestaw klawiszy: zwykły albo **Jak w Total Commanderze** | Tak | Tak | Tak |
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
- **Autor i licencja** oraz odnośniki do strony programu, bloga i LinkedIn. Okno podaje też użyte biblioteki z ich licencjami
- **Sprawdź aktualizacje…**
- **Przesiadka z Total Commandera…**: [ulubione foldery, serwery i klawisze](#30-przesiadka-z-total-commandera)
- **Dziennik problemów**: błędy i nagłe zamknięcia aplikacji. **Zapisz jako…** tworzy jeden plik, a **Ukryj nazwy** usuwa nazwy plików i folderów. Nie ma w nim haseł ani zawartości plików i sam nigdy nie opuszcza komputera. Gdy aplikacja się nie otwiera, plik to `~/Library/Logs/MarGib Files/log.txt` na **macOS**, `%LocalAppData%\MarGibFiles\Log\log.txt` na **Windows** i `~/.local/state/margib-files/log.txt` na **Ubuntu**
- **Licencja GPL-3.0**: pełny tekst

**Nowe wersje** aplikacja znajduje sama, ale niczego nie instaluje, dopóki nie klikniesz. Na **macOS** nad panelami pojawia się pasek z przyciskami **Co nowego** i **Zaktualizuj i uruchom**, a na **Windows** przycisk na górze okna. Na **Ubuntu** pojawia się pasek taki jak na Macu, a nowa wersja instaluje się bez hasła. Foldery i ustawienia zostają. Szczegóły: [macOS](installation.pl.md#aktualizacja), [Windows](installation.pl.md#aktualizacja-1), [Ubuntu](installation.pl.md#aktualizacja-2)

**Sam wybierasz, gdzie aplikacja szuka:** na serwerze autora, na GitHubie, na własnym serwerze lub w folderze albo w kilku miejscach naraz. Gdy jedno nie działa, aplikacja znajdzie nową wersję w innym. Przy kilku miejscach **Sprawdź aktualizacje…** pokazuje wersję z każdego, a Ty wybierasz. Zainstalować można tylko wersję nowszą od Twojej i tylko wtedy, gdy ma podpis autora.

> Własne miejsce to adres albo folder, w którym leży `releases.json` i foldery wersji. Przydaje się w firmie, gdzie o aktualizacjach decyduje jedna osoba.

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
| Chmury | Pojedyncze pliki, które są tylko na serwerze, nie są oznaczane. Widać też konta z ustawień Ubuntu. Ubuntu 26.04 nie łączy już samo Google Drive, ale potrafi to darmowy rclone |
| Pakowanie | Bez skrótu, bo `Alt+F5` należy do Ubuntu |
| Udostępnianie | Kopie leżą w Obrazach, w folderze **Do wysłania (MarGib Files)**, i są usuwane po dobie |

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

Aplikacja nigdy nie pyta o hasło, bo Git loguje się tak samo jak w terminalu. Jeśli GitHub odmówi, aplikacja proponuje **Zaloguj przez przeglądarkę**; na **Windows** otwiera ją sam Git. **Otwórz stronę repozytorium** (**Otwórz na GitHubie**, gdy tam leży) pokazuje stronę repozytorium, a **Kopiuj link do pliku** daje adres pliku.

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

## 27. Udostępnianie zdjęć i plików

**Plik → Udostępnij…** (`⇧⌘S` / `Ctrl+Shift+S`) przygotowuje kopię i otwiera miejsce, w które chcesz ją wysłać: komunikator, stronę albo pocztę. Wysyłasz samodzielnie. Aplikacja nigdy niczego nie wysyła ani nie publikuje, a Twój plik pozostaje bez zmian.

1. Zaznacz pliki i wybierz polecenie.
2. Wybierz miejsce. W oknie widać, co stanie się z kopią, i możesz to zmienić.
3. Kopia jest w schowku. Wklej ją przez `⌘V` lub `Ctrl+V` na otwartej stronie. Gdy to nie działa, przeciągnij plik z małego okna.

| Co zmienia się w kopii | Dlaczego |
|---|---|
| Znika miejsce wykonania i dane aparatu | Żeby nikt nie dowiedział się przypadkiem, gdzie mieszkasz |
| Zdjęcie jest mniejsze | Żeby zmieściło się w wiadomości |
| HEIC, RAW i TIFF stają się plikami JPEG | Żeby każdy mógł je otworzyć |

> [!WARNING]
> W filmach miejsce wykonania zostaje. Zdjęcia w udostępnionym folderze też zachowują wszystkie dane.

**Więcej miejsc…** zmienia kolejność, dodaje własne strony i programy oraz ustala, czym wysyłasz pocztę. Na **macOS** Mail dostaje plik jako załącznik, a AirDrop jest w Udostępnianiu macOS. **Kopiuj obraz** umieszcza w schowku sam obraz, bez nazwy pliku i danych aparatu.

iPhone nie przyjmuje z komputera plików przez Bluetooth. Użyj kabla, poczty albo komunikatora.

## 28. Kopie do chmur

**Polecenia → Kopia do chmur…** kopiuje wybrane foldery do folderów jednej lub kilku chmur. Dalej wysyłają je programy tych chmur. Aplikacja nie loguje się na Twoje konta.

1. Zaznacz foldery i wybierz polecenie.
2. Wybierz chmury i to, kiedy kopia ma się robić: ręcznie, codziennie albo po zmianach.
3. Przejrzyj podgląd. Dopóki się nie zgodzisz, nic nie jest kopiowane.

Kopie mają swoją grupę na pasku bocznym. `↑` z liczbą oznacza pliki w drodze, a `!` coś, co czeka na Ciebie.

- Kopia sama niczego nie usuwa. Plik usunięty na komputerze zostaje w chmurze.
- Pliku, który ktoś zmienił w chmurze, aplikacja nie zastępuje bez pytania.
- Zastąpione pliki trafiają do folderu z wcześniejszymi wersjami. Znikają dopiero wtedy, gdy zwolnisz miejsce w podglądzie.
- **Przywróć…** odzyskuje ostatnią kopię albo wcześniejszą wersję do nowego folderu. Kopie to zwykłe pliki, więc weźmiesz je z chmury także bez aplikacji.
- **Z hasłem** pliki są szyfrowane, zanim trafią do chmury. Każdy z nich otworzysz też poleceniem [Odszyfruj](#18-szyfrowanie). Nowe hasło zaczyna nowy folder z pełną kopią, a starsza kopia zostaje i otwiera się starszym hasłem.

Kopia czeka, gdy folderu chmury nie ma albo jest pusty, gdy bateria jest słaba lub połączenie jest płatne za ilość danych i gdy na dysku zostałoby za mało miejsca: mniej niż 5 GB, a na dużym dysku mniej niż 5% jego pojemności. Gdy naraz zmieni się bardzo wiele plików, zatrzymuje się i pyta, bo tak działają programy, które blokują pliki dla okupu.

> [!CAUTION]
> Zapomnianego hasła nikt nie odzyska, a bez niego kopia jest bezużyteczna. Przywróć raz jeden folder, zanim będzie to potrzebne.

Kopia jest bezpieczna dopiero wtedy, gdy wyśle ją program chmury. **Czeka** znaczy, że brakuje tam choć jednego pliku albo kopia nie może się zrobić. **Skopiowane** znaczy, że każdy plik jest w folderze chmury na Twoim komputerze. **Wysłane** znaczy, że program tej chmury potwierdził też każdy z nich. Nie każda chmura to aplikacji mówi, a wtedy zobaczysz najwyżej **skopiowane**. Gdy plik zostanie potem usunięty w chmurze, aplikacja zauważy to przy następnym sprawdzeniu.

Nie wyłączaj komputera, zanim MEGA, pCloud albo inny program nie zgłosi, że skończył.

Kopie sprawdzono na folderach udających chmury, a nie na prawdziwych kontach każdej usługi. Na początku zajrzyj do chmury i upewnij się, że pliki dotarły.

## 29. Strony internetowe

Dla osób, które prowadzą stronę: aplikacja porównuje folder na komputerze z jego miejscem na serwerze i wysyła to, co zaznaczysz.

1. W lewym panelu otwórz folder strony, a w prawym jej folder na [serwerze](#21-ftp-sftp-i-udziały-windows).
2. Wybierz **Sieć → Zapisz jako stronę…** i podaj nazwę oraz adres dla odwiedzających.

Strona czeka odtąd na pasku bocznym w grupie **Moje projekty**. Znaczek nad panelem pokazuje, ile plików czeka na wysłanie.

**Porównaj i wyślij** (`⇧⌘K` / `Ctrl+Shift+K`) pokazuje, co jest do wysłania, co jest nowsze na serwerze i co zmieniono w obu miejscach. Przy plikach tekstowych widać każdą różnicę. Zanim naciśniesz przycisk, nic nie wychodzi z komputera.

- Plik usunięty na komputerze jest na liście niezaznaczony. Z serwera zniknie dopiero wtedy, gdy go zaznaczysz.
- Nowy plik zajmuje miejsce starego dopiero wtedy, gdy dotrze w całości. Jeśli serwer tego nie potrafi, aplikacja mówi o tym i najpierw pyta.
- Pliki nie dla odwiedzających, na przykład `.git`, `node_modules` i `.env`, są pomijane. Lista jest w **Ustawieniach strony…**

**Wysyłaj zmiany od razu** (menu **Polecenia**) wysyła każdy plik, gdy tylko go zapiszesz. Zatrzymuje się i pyta, gdy ktoś zmienił ten sam plik na serwerze, gdy naraz zmieni się ponad 20 plików i gdy trzeba by tam coś usunąć.

**Historia wysyłania** pokazuje, co i kiedy zostało wysłane. Poprzednie wersje z serwera zostają na komputerze przez 30 dni, do 500 MB, a **Przywróć** odsyła wybraną.

Przydają się też: **Otwórz stronę**, która pokazuje ją w przeglądarce, **Terminal na serwerze**, który wymaga serwera z SSH, **Uprawnienia** pod prawym przyciskiem myszy oraz **Panele chodzą razem**: folder otwarty w jednym panelu otwiera się też w drugim.

Niektóre stare serwery obsługują tylko SCP. Aplikacja je rozpoznaje i potrafi wysłać na nie stronę. W panelu widać je na **macOS** i **Windows**, a na **Ubuntu** nie. Wysyłanie sprawdzono na próbnych serwerach, jeszcze nie na płatnym hostingu.

## 30. Przesiadka z Total Commandera

**Pomoc → Przesiadka z Total Commandera…** przenosi ulubione foldery i serwery FTP. Foldery z literami dysków istnieją tylko w Windows, więc na macOS i Ubuntu są pokazane, ale pominięte. Aplikacja tylko czyta plik `wincmd.ini`. Haseł nie czyta, więc wpiszesz je przy pierwszym połączeniu. Większość klawiszy, od `F3` do `F8`, jest taka sama.

| W Total Commanderze | W MarGib Files |
|---|---|
| `Ctrl+D`, ulubione foldery | `⌘P` / `Ctrl+P` dwa razy, potem litera zakładki |
| `Spacja` zaznacza plik | `⇧Spacja` / `Shift+Spacja` |
| `Ctrl+L`, rozmiary folderów | **Polecenia → Oblicz rozmiary folderów** |
| `Alt+F1` `Alt+F2`, wybór dysku | Tak samo; na **Ubuntu** `Ctrl+F1` i `Ctrl+F2` |
| `Alt+F7`, szukanie | `⌥F7` / `Alt+F7` albo `⇧⌘F` / `Ctrl+Shift+F` |
| `F2` czyta folder od nowa | `⌘R` / `Ctrl+R`; `F2` zmienia nazwę |
| `Ctrl+S`, szybki filtr | Po prostu zacznij pisać |
| od `Ctrl+F3` do `Ctrl+F6`, sortowanie | od `⌃1` do `⌃6` / od `Ctrl+1` do `Ctrl+6` |
| `Shift+F2`, porównanie folderów | `⌘K` / `Ctrl+K` |

W ustawieniach możesz wybrać klawisze **Jak w Total Commanderze**. Wtedy `⌃D` / `Ctrl+D` otwiera zakładki, `⌃L` / `Ctrl+L` liczy rozmiary folderów, a `Spacja` zaznacza plik.

Nie ma tu wtyczek, własnych pasków przycisków ani komentarzy do plików.

---

Coś nie działa? Zajrzyj do [Pytań i problemów](faq.pl.md).
