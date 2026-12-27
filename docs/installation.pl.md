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

Od tej pory aplikacja otwiera się normalnie. Po aktualizacji macOS może zapytać ponownie.

Możesz też [zbudować aplikację samodzielnie](../macos/README.pl.md#budowanie-ze-źródeł): zbudowana na Twoim Macu nie jest blokowana.

### Dostęp do folderów

macOS chroni Biurko, Dokumenty, Pobrane, dyski zewnętrzne i kilka innych miejsc. Pierwsze uruchomienie pokazuje dla nich jedno wspólne okno: kliknij **Pozwól na foldery**, a potem **Pozwól** w każdym pytaniu macOS. Przy każdym folderze pojawi się ptaszek.

<img src="../macos/screenshots/13-folder-access.png" width="460" alt="Dostęp do folderów">

- Do tego okna można wrócić: menu **MarGib Files → Dostęp do wszystkich folderów…**
- macOS pyta o każdy folder tylko raz. Jeśli odmówisz, włącz go w **Ustawienia systemowe → Prywatność i ochrona → Pliki i foldery**.
- **Pełny dostęp do dysku** otwiera wszystko naraz, także dane programów Mail i Safari. Większość osób go nie potrzebuje.

### Aktualizacja

Zamknij aplikację, pobierz nowy obraz dysku i jeszcze raz przeciągnij ją do Aplikacji. Wybierz **Zastąp**. Ustawienia, karty i zakładki zostają.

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

Zamknij program i zastąp stary plik nowym. Ustawienia zostają.

### Usuwanie

Usuń `MarGibFiles.exe`. Ustawienia są w `%LocalAppData%\MarGibFiles`. Usuń ten folder, jeśli też mają zniknąć.

## Sprawdzanie pobranego pliku

Każde [wydanie](https://github.com/MarGib/MarGib-Files/releases) podaje sumy SHA-256. Porównaj je ze swoim plikiem:

```bash
shasum -a 256 ~/Downloads/MarGibFiles-macOS.dmg
```

```powershell
Get-FileHash .\MarGibFiles.exe -Algorithm SHA256
```

Dalej: [Instrukcja](guide.pl.md)
