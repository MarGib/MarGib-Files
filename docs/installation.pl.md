[English](installation.md) · **Polski** · [Strona główna](../README.pl.md)

# Instalacja

- [macOS](#macos): [instalacja](#instalacja-na-macu), [pierwsze uruchomienie](#pierwsze-uruchomienie), [dostęp do folderów](#dostęp-do-folderów), [aktualizacja](#aktualizacja), [usuwanie](#usuwanie)
- [Windows](#windows): [pierwsze uruchomienie](#pierwsze-uruchomienie-1), [aktualizacja](#aktualizacja-1), [usuwanie](#usuwanie-1)
- [Sprawdzanie pobranego pliku](#sprawdzanie-pobranego-pliku)

## macOS

Wymaga macOS 13 lub nowszego. Jeden plik działa na Apple Silicon i na Intelu.

### Instalacja na Macu

1. Pobierz [MarGibFiles-macOS.dmg](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-macOS.dmg) i otwórz go.
2. Przeciągnij **MarGib Files** na **Applications** (Aplikacje).

Jeśli otworzysz aplikację prosto z obrazu dysku, sama zaproponuje przeniesienie do Aplikacji.

<img src="../macos/screenshots/19-install.png" width="560" alt="Obraz dysku ze strzałką do folderu Applications">

### Pierwsze uruchomienie

Aplikacja jest darmowa i nie ma płatnego podpisu Apple Developer. Apple jej nie sprawdziło, dlatego macOS blokuje pierwsze uruchomienie. Zezwalasz na nie raz:

1. Otwórz **MarGib Files** w Aplikacjach. macOS napisze, że nie może sprawdzić aplikacji. Zamknij komunikat i **nie** przenoś aplikacji do Kosza.
2. Otwórz **Ustawienia systemowe → Prywatność i ochrona** i przewiń w dół do informacji o MarGib Files.
3. Kliknij **Otwórz mimo to** i potwierdź hasłem lub Touch ID.

Od tej pory aplikacja otwiera się normalnie. Jeśli zainstalujesz nowszą wersję ręcznie, macOS może zapytać ponownie.

Możesz też [zbudować aplikację samodzielnie](../macos/README.pl.md#budowanie-ze-źródeł): zbudowana na Twoim Macu nie jest blokowana.

### Dostęp do folderów

macOS chroni Biurko, Dokumenty, Pobrane, dyski zewnętrzne i kilka innych miejsc. Pierwsze uruchomienie pokazuje dla nich jedno wspólne okno: kliknij **Pozwól na foldery**, a potem **Pozwól** w każdym pytaniu macOS. Przy każdym folderze pojawi się ptaszek.

<img src="../macos/screenshots/13-folder-access.png" width="460" alt="Dostęp do folderów">

- Do tego okna można wrócić: menu **MarGib Files → Dostęp do wszystkich folderów…**
- macOS pyta o każdy folder tylko raz. Jeśli odmówisz, włącz go w **Ustawienia systemowe → Prywatność i ochrona → Pliki i foldery**.
- **Pełny dostęp do dysku** otwiera wszystko naraz, także dane programów Mail i Safari. Większość osób go nie potrzebuje.

### Aktualizacja

Aplikacja szuka nowej wersji przy uruchomieniu i potem co kilka godzin. Gdy ją znajdzie, nad panelami pojawia się pasek, który czeka na Ciebie. Kliknij **Zaktualizuj i uruchom**: aplikacja pobierze nową wersję, sprawdzi podpis autora i otworzy się ponownie z tymi samymi folderami, kartami, motywem i ustawieniami.

- Trwające kopiowanie najpierw się kończy.
- Aplikacja aktualizuje się tam, gdzie leży: w Aplikacjach albo w innym folderze, w którym możesz zapisywać. Jeśli otworzyłeś ją prosto z obrazu dysku, najpierw przeciągnij ją do folderu.
- Gdy nowa wersja się nie uruchomi, wraca poprzednia.
- Żeby sprawdzić od razu, wybierz **Sprawdź aktualizacje…** w menu **MarGib Files** albo **Pomoc**. Sprawdzanie wyłączysz w ustawieniach, opcją **Sam szuka nowych wersji**.

**Po każdej aktualizacji macOS znów pyta o dostęp do folderów.** Łączy zgodę z podpisem aplikacji, a bez płatnego podpisu Apple zmienia się on z każdą wersją. Kliknij jeszcze raz **Pozwól**.

Możesz też zaktualizować ręcznie: zamknij aplikację, pobierz nowy obraz dysku, przeciągnij ją do Aplikacji i wybierz **Zastąp**.

### Usuwanie

Przenieś aplikację z Aplikacji do Kosza. Żeby usunąć także ustawienia, wpisz w Terminalu:

```bash
defaults delete com.margib.MarGibFiles
```

Własne pliki tłumaczeń, jeśli jakieś masz, są w `~/Library/Application Support/MarGib Files`.

## Windows

Wymaga Windows 10 lub 11 z .NET Framework 4.8, który oba systemy zwykle już mają. Nie ma instalatora: program to jeden plik.

1. Pobierz [MarGibFiles.exe](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles.exe).
2. Umieść go w dowolnym folderze, na przykład `C:\Tools`, albo na pendrivie.
3. Kliknij go dwukrotnie. Prawym przyciskiem na ikonie paska zadań możesz go przypiąć.

### Pierwsze uruchomienie

Program nie ma płatnego certyfikatu, dlatego SmartScreen może pokazać okno **System Windows ochronił ten komputer**. Kliknij **Więcej informacji**, a potem **Uruchom mimo to**.

### Aktualizacja

Program szuka nowej wersji przy uruchomieniu i potem co sześć godzin. Gdy ją znajdzie, informuje o tym przycisk na górze okna, który czeka na Ciebie. Kliknij go i wybierz **Zaktualizuj i uruchom**: program pobierze nowy plik, porówna jego sumę SHA-256 z podaną na GitHubie i otworzy się ponownie z tymi samymi folderami, kartami, motywem i ustawieniami.

- Trwające kopiowanie najpierw się kończy.
- Gdy suma się nie zgadza, nic się nie zmienia.
- Gdy nowa wersja się nie uruchomi, wraca poprzednia.
- Żeby sprawdzić od razu, wybierz **Pomoc → Sprawdź aktualizacje…** Sprawdzanie wyłączysz w ustawieniach, opcją **Sam szuka nowych wersji**.

Jeśli program leży w folderze, w którym nie możesz zapisywać, zamknij go i podmień plik ręcznie.

### Usuwanie

Usuń `MarGibFiles.exe`. Ustawienia są w `%LocalAppData%\MarGibFiles`. Usuń ten folder, jeśli też mają zniknąć. Hasła do serwerów, jeśli jakieś zapisałeś, są w Menedżerze poświadczeń Windows. Własne pliki tłumaczeń leżą w folderze `lang` obok programu.

## Sprawdzanie pobranego pliku

Każde [wydanie](https://github.com/MarGib/MarGib-Files/releases) podaje sumy SHA-256. Porównaj je ze swoim plikiem:

```bash
shasum -a 256 ~/Downloads/MarGibFiles-macOS.dmg
```

```powershell
Get-FileHash .\MarGibFiles.exe -Algorithm SHA256
```

Dalej: [Instrukcja](guide.pl.md)
