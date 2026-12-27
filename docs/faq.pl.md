[English](faq.md) · **Polski** · [Strona główna](../README.pl.md)

# Pytania i problemy

## Uruchamianie

**macOS pisze, że nie może sprawdzić aplikacji.**
Przy pierwszym uruchomieniu to normalne, bo aplikacja nie ma płatnego podpisu Apple. Zamknij komunikat i wybierz **Ustawienia systemowe → Prywatność i ochrona → Otwórz mimo to**. [Krok po kroku](installation.pl.md#pierwsze-uruchomienie)

**Nie ma przycisku „Otwórz mimo to”.**
Pojawia się dopiero po próbie otwarcia aplikacji i znika po około godzinie. Otwórz aplikację jeszcze raz, zamknij komunikat i wróć do Ustawień.

**Windows pokazuje „System Windows ochronił ten komputer”.**
Kliknij **Więcej informacji → Uruchom mimo to**. Program nie ma płatnego certyfikatu.

**Czy to bezpieczne?**
Cały kod źródłowy jest w tym repozytorium, a aplikację możesz [zbudować samodzielnie](../macos/README.pl.md#budowanie-ze-źródeł). Pobieraj ją tylko stąd i [porównaj sumę kontrolną](installation.pl.md#sprawdzanie-pobranego-pliku).

## Foldery i pliki

**Na Macu folder wygląda na pusty albo nie da się go odczytać.**
Chroni go macOS. Otwórz **MarGib Files → Dostęp do wszystkich folderów…** Jeśli kiedyś odmówiłeś, włącz folder w **Ustawienia systemowe → Prywatność i ochrona → Pliki i foldery**.

**Po aktualizacji macOS znów pyta o dostęp do folderów.**
macOS łączy zgodę z podpisem aplikacji, a bez płatnego certyfikatu podpis zmienia się z każdą wersją.

**Co oznacza mała chmurka przy pliku?**
Plik jest tylko w iCloud, żeby oszczędzać miejsce na Macu. Pobierze się, gdy go otworzysz.

**Zastąpiłem plik przez pomyłkę.**
Naciśnij `⌘Z` albo `Ctrl+Z`. Stary plik jest też w Koszu. Wyjątkiem jest **Synchronizacja** na Windows, która nadpisuje pliki.

**Klawisze F zmieniają na Macu głośność lub jasność.**
Przytrzymaj `fn` albo włącz **Ustawienia systemowe → Klawiatura → Skróty klawiszowe → Klawisze funkcyjne → Używaj klawiszy F1, F2 itd. jako standardowych klawiszy funkcyjnych**.

## Telefon i odtwarzacz

**Mojego iPhone'a nie ma na liście.**
Odblokuj go, podłącz kabel i stuknij **Zaufaj**. Spróbuj innego kabla, bo niektóre tylko ładują.

**Mojego telefonu z Androidem nie ma na liście (macOS).**
Rozwiń powiadomienia, stuknij to o USB i wybierz **Przesyłanie zdjęć (PTP)**.

**Część zdjęć się nie skopiowała.**
Lista na końcu podaje powód. Przy włączonych Zdjęciach iCloud i opcji **Optymalizuj pamięć iPhone'a** oryginał może być tylko w iCloud. Najpierw pobierz go w telefonie albo weź z iCloud.

**Film się nie odtwarza.**
Aplikacja korzysta z dekoderów systemu. Na Macu większość filmów DivX i Xvid, dźwięk DTS, VP8 i WMV wymagają innego programu, a odtwarzacz proponuje jego otwarcie. Na Windows brakujący kodek, na przykład HEVC, można dodać z Microsoft Store.

**Nie widać napisów.**
Umieść je w tym samym folderze, z nazwą jak film: `Film.mkv` i `Film.srt`. Na Macu `C` pozwala wybrać plik samodzielnie.

## Sieć

**Czy mogę przenosić pliki na serwer i z serwera?**
Kopiowanie działa, przenoszenie nie. Skopiuj pliki, sprawdź je, a potem usuń oryginały.

**Dlaczego FTP pomija całe foldery?**
Transfery FTP obejmują tylko pliki. Spakuj najpierw folder do ZIP.

**Gdzie są zapisane moje hasła?**
Nigdzie. Wpisujesz hasło przy każdym połączeniu.

## Pozostałe

**Czy aplikacja wysyła jakieś dane?**
Nie. Nie ma telemetrii, konta ani automatycznego sprawdzania aktualizacji. Łączy się tylko z serwerami, które wpiszesz.

**Czy działa na Linuksie?**
Nie. Są wersje na macOS i Windows.

**Jak dowiedzieć się o nowej wersji?**
Na GitHubie wybierz **Watch → Custom → Releases**.

**Znalazłem błąd.**
[Zgłoś go](https://github.com/MarGib/MarGib-Files/issues/new/choose), po polsku lub angielsku.
