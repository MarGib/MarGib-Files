[English](faq.md) · **Polski** · [Strona główna](../README.pl.md)

# Pytania i problemy

## Uruchamianie

**macOS pisze, że nie może sprawdzić aplikacji.**
Przy pierwszym uruchomieniu to normalne, bo aplikacja nie ma płatnego podpisu Apple. Zatrzymuje osobno pobrany plik i osobno aplikację, więc zgodę dajesz dwa razy: zamknij komunikat przyciskiem **Gotowe** i wybierz **Ustawienia systemowe → Prywatność i ochrona → Otwórz mimo to**. [Krok po kroku](installation.pl.md#pierwsze-uruchomienie)

**Nie ma przycisku „Otwórz mimo to”.**
Pojawia się dopiero po próbie otwarcia i znika po około godzinie. Otwórz plik albo aplikację jeszcze raz, zamknij komunikat i wróć do Ustawień.

**Windows pokazuje „System Windows ochronił ten komputer”.**
Kliknij **Więcej informacji → Uruchom mimo to**. Program nie ma płatnego certyfikatu.

**Czy to bezpieczne?**
Cały kod źródłowy jest w tym repozytorium, a aplikację możesz [zbudować samodzielnie](../macos/README.pl.md#budowanie-ze-źródeł). Pobieraj ją tylko stąd i [porównaj sumę kontrolną](installation.pl.md#sprawdzanie-pobranego-pliku).

## Foldery i pliki

**Na Macu folder wygląda na pusty albo nie da się go odczytać.**
Chroni go macOS. Otwórz **MarGib Files → Dostęp do wszystkich folderów…** Jeśli kiedyś odmówiłeś, włącz folder w **Ustawienia systemowe → Prywatność i ochrona → Pliki i foldery**.

**Po aktualizacji macOS znów pyta o dostęp do folderów.**
Zdarza się to raz, po aktualizacji z wersji starszej niż 3.2.3. Następne aktualizacje zachowują dostęp. Kliknij **Pozwól**, a gdy pytanie się nie pojawi, otwórz **MarGib Files → Dostęp do wszystkich folderów…**

**Na pasku nie ma mojej chmury MEGA lub pCloud.**
Najpierw sprawdź, czy jej program działa i jest zalogowany. MEGA synchronizuje folder, który sam wybierasz; jeśli nadal go nie ma, kliknij prawym przyciskiem nagłówek **Chmury** i dodaj ten folder. pCloud to dysk **pCloud Drive** i widać go tylko wtedy, gdy jego program działa. [Więcej o chmurach](guide.pl.md#11-chmury)

**Co oznacza mała chmurka przy pliku?**
Plik jest tylko w chmurze, na przykład w iCloud lub OneDrive, żeby oszczędzać miejsce na komputerze. Pobierze się, gdy go otworzysz lub skopiujesz.

**Zastąpiłem plik przez pomyłkę.**
Naciśnij `⌘Z` albo `Ctrl+Z`. Stary plik jest też w Koszu. Dyski sieciowe i niektóre dyski USB nie mają Kosza.

**Klawisze F zmieniają głośność lub jasność.**
Przytrzymaj `fn`. Na wielu laptopach z Windows lub Ubuntu `Fn+Esc` przełącza klawisze na stałe. Na Macu możesz włączyć **Ustawienia systemowe → Klawiatura → Skróty klawiszowe → Klawisze funkcyjne → Używaj klawiszy F1, F2 itd. jako standardowych klawiszy funkcyjnych**.

## Telefon i odtwarzacz

**Mojego iPhone'a nie ma na liście.**
Odblokuj go, podłącz kabel i stuknij **Zaufaj**. Spróbuj innego kabla, bo niektóre tylko ładują.

**Mojego telefonu z Androidem nie ma na liście.**
Rozwiń powiadomienia, stuknij to o USB i wybierz **Przesyłanie plików** na Windows i Ubuntu albo **Przesyłanie zdjęć (PTP)** na Macu. Spróbuj też innego kabla, bo niektóre tylko ładują.

**Na Macu nie widzę wszystkich folderów telefonu z Androidem.**
Przez PTP telefon pokazuje Macowi tylko zdjęcia i filmy z DCIM i Pictures. Windows i Ubuntu pokazują też pozostałe foldery.

**Czy aplikacja może zwolnić miejsce w telefonie?**
Jeszcze nie. Ta wersja tylko kopiuje i niczego w telefonie nie usuwa ani nie zmienia.

**Kopiowanie z telefonu zostało przerwane.**
Nic nie przepadło. Podłącz telefon ponownie, a kopiowanie ruszy od środka tego samego pliku. Jeśli program był zamknięty, uruchom go ponownie; na macOS i Ubuntu kliknij **Dokończ** na pasku bocznym, jeśli kopiowanie nie ruszy samo. [Więcej](guide.pl.md#kopiowanie-zdjęć-i-filmów)

**Część zdjęć się nie skopiowała.**
Raport na końcu podaje powód. Przy włączonych Zdjęciach iCloud i opcji **Optymalizuj pamięć iPhone'a** oryginał może być tylko w iCloud. Najpierw pobierz go w telefonie albo weź z iCloud.

**Film się nie odtwarza.**
Aplikacja korzysta z dekoderów systemu. Na Macu większość filmów DivX i Xvid, dźwięk DTS, VP8 i WMV wymagają innego programu, a na Windows może brakować kodeka, na przykład HEVC, który jest w Microsoft Store. Na Ubuntu kodeki instalują się razem z aplikacją przez `apt`, a gdy jakiegoś brakuje, odtwarzacz pokazuje polecenie, które go doda. Odtwarzacz proponuje wtedy otwarcie filmu w innym programie.

**Nie widać napisów.**
Umieść je w tym samym folderze, z nazwą jak film: `Film.mkv` i `Film.srt`. `C` pozwala wybrać plik samodzielnie.

**Książka się nie otwiera.**
Książki kupione z blokadą księgarni (DRM) otwiera tylko program tej księgarni. MarGib Files pokazuje ich okładkę i tytuł i nie omija blokady. Książki bez niej oraz ze znakiem wodnym otwierają się normalnie. Pliki FB2 oraz komiksy CBZ i CBR nie są jeszcze obsługiwane.

**Gdzie aplikacja trzyma miejsce w książce?**
Tylko na Twoim komputerze, nie przenosi go na inny. W ustawieniach można wyłączyć **Pamiętaj miejsce w książkach** oraz wyczyścić miejsca i zakładki. [Więcej](guide.pl.md#czytanie-książek-i-plików-pdf)

## Sieć

**Czy mogę przenosić pliki na serwer i z serwera?**
Tak, od wersji 3.6.0 na wszystkich systemach. Serwer otwiera się w panelu, a `F6` przenosi tam pliki tak jak na dysku. [Praca na serwerze](guide.pl.md#praca-na-serwerze)

**Czy da się odzyskać plik usunięty na serwerze?**
Nie w aplikacji. Serwer nie ma Kosza, dlatego aplikacja pyta przed usunięciem. Może kopię zapasową ma właściciel serwera.

**Aplikacja pisze, że klucz mojego serwera SFTP się zmienił.**
Serwer mógł zostać zainstalowany od nowa albo podszywa się pod niego inny komputer. Zanim się połączysz, zapytaj właściciela serwera o aktualny odcisk.

**Aplikacja pisze, że nie zna certyfikatu mojego serwera.**
Aplikacja pokazuje odcisk certyfikatu i wysyła hasło dopiero wtedy, gdy go zaakceptujesz. Porównaj odcisk z tym, który podaje właściciel serwera.

**Ubuntu za każdym razem pyta o certyfikat mojego serwera.**
Składnik Ubuntu, który łączy się z serwerami FTPS, nie zapamiętuje zgody. Porównaj odcisk i zaakceptuj go ponownie.

**Gdzie są zapisane moje hasła?**
Nigdzie, chyba że sam tak wybierzesz. Wtedy są w Pęku kluczy na Macu i w Menedżerze poświadczeń na Windows i w bazie kluczy na Ubuntu, nigdy w plikach aplikacji.

## Git

**Nie widzę Gita w moim folderze.**
Pojawia się tylko w folderze repozytorium i jego podfolderach. Sprawdź też ustawienie **Pokazuj Git w folderach**.

**Przy ścieżce jest napis, że Git nie jest zainstalowany.**
Aplikacja używa Gita z systemu. Kliknij ten napis, a aplikacja pomoże go zainstalować. Na Macu instalacja od Apple może potrwać kilkanaście minut.

**GitHub mnie nie wpuszcza.**
GitHub nie przyjmuje w Gicie hasła do konta. Zaloguj się przez przeglądarkę, gdy zaproponuje to aplikacja lub Git, albo użyj klucza SSH. Z kluczem adres repozytorium musi zaczynać się od `git@github.com:`.

**Dlaczego aplikacja pyta, czy ufam repozytorium?**
Repozytorium ma własne programy lub ustawienia, które Git uruchomiłby na Twoim komputerze. Jeśli nie wiesz, kto je przygotował, nie zgadzaj się; pliki i tak możesz przeglądać.

**Cofnięto za dużo albo zniknęło zatwierdzenie.**
Naciśnij `⌘Z` albo `Ctrl+Z` w oknie Git. Odłożone zmiany czekają tam po lewej.

## Pozostałe

**Czy aplikacja wysyła jakieś dane?**
Nie. Nie ma telemetrii ani konta. Aplikacja łączy się tylko z serwerami, które wpiszesz, z serwerem repozytorium Git po Twoim kliknięciu i z miejscami, w których szuka nowych wersji. Wybierasz je w ustawieniach, a szukanie możesz wyłączyć: **Sam szuka nowych wersji**. Udostępnianie tylko przygotowuje kopię, a wysyłasz ją samodzielnie. Kopie zapasowe trafiają do folderów Twoich chmur i wysyłają je programy tych chmur.

**Czy działa na Linuksie?**
Tak, na Ubuntu 24.04 i nowszych, na 64-bitowych komputerach z procesorem Intel lub AMD. [Instalacja](installation.pl.md#ubuntu). Inne dystrybucje i komputery ARM nie były sprawdzane.

**Jak dowiedzieć się o nowej wersji?**
Aplikacja sama o niej powie i zaktualizuje się po Twoim kliknięciu. [Jak to działa](installation.pl.md#aktualizacja). Żeby dostać też e-mail, wybierz na GitHubie **Watch → Custom → Releases**.

**Aktualizacja się nie udała.**
Obecna wersja zostaje, więc możesz pracować dalej. Aplikacja musi być w folderze, w którym możesz zapisywać, na Macu zwykle w Aplikacjach. Na Ubuntu błąd ze słowami „dpkg frontend lock” oznacza, że system instaluje własne aktualizacje: poczekaj, aż skończy, i kliknij ponownie. Od wersji 3.6.0 aplikacja czeka sama. Jeśli znów się nie uda, [pobierz nową wersję](installation.pl.md) i podmień aplikację ręcznie.

**Znalazłem błąd.**
[Zgłoś go](https://github.com/MarGib/MarGib-Files/issues/new/choose), po polsku lub angielsku. **Pomoc → Dziennik problemów → Zapisz jako…** tworzy plik, który możesz dołączyć. Z opcją **Ukryj nazwy** nie ma w nim nazw Twoich plików i folderów.
