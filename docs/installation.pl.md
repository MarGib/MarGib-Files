[English](installation.md) · **Polski** · [Strona główna](../README.pl.md)

# Instalacja

- [macOS](#macos): [instalacja](#instalacja-na-macu), [pierwsze uruchomienie](#pierwsze-uruchomienie), [dostęp do folderów](#dostęp-do-folderów), [aktualizacja](#aktualizacja), [usuwanie](#usuwanie)
- [Windows](#windows): [pierwsze uruchomienie](#pierwsze-uruchomienie-1), [aktualizacja](#aktualizacja-1), [usuwanie](#usuwanie-1)
- [Ubuntu](#ubuntu): [instalacja](#instalacja-na-ubuntu), [aktualizacja](#aktualizacja-2), [usuwanie](#usuwanie-2)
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

macOS chroni Biurko, Dokumenty, Pobrane, dyski zewnętrzne i kilka innych miejsc. Pierwsze uruchomienie pokazuje jedno okno, a w nim dwie drogi:

- **Pełny dostęp do dysku** to jeden przełącznik na wszystko, także na dyski podłączone później. Kliknij **Otwórz Ustawienia**; małe okno pokaże, co tam kliknąć, a potem aplikacja sama otworzy się ponownie. Obejmuje to też dane programów Mail i Safari.
- **Folder po folderze:** kliknij **Pozwól na foldery**, a potem **Pozwól** w każdym pytaniu macOS. Aplikacja widzi tylko to, na co pozwolisz.

<img src="../macos/screenshots/13-folder-access.png" width="460" alt="Dostęp do folderów">

- Do tego okna można wrócić: menu **MarGib Files → Dostęp do wszystkich folderów…**
- macOS pyta o każdy folder tylko raz. Jeśli odmówisz, włącz go w **Ustawienia systemowe → Prywatność i ochrona → Pliki i foldery**.

### Aktualizacja

Aplikacja szuka nowej wersji przy uruchomieniu i potem co kilka godzin. Gdy ją znajdzie, nad panelami pojawia się pasek, który czeka na Ciebie. Kliknij **Zaktualizuj i uruchom**: aplikacja pobierze nową wersję, sprawdzi podpis autora i otworzy się ponownie z tymi samymi folderami, kartami, motywem i ustawieniami.

- Trwające kopiowanie najpierw się kończy.
- Aplikacja aktualizuje się tam, gdzie leży: w Aplikacjach albo w innym folderze, w którym możesz zapisywać. Jeśli otworzyłeś ją prosto z obrazu dysku, najpierw przeciągnij ją do folderu.
- Gdy nowa wersja się nie uruchomi, wraca poprzednia.
- Żeby sprawdzić od razu, wybierz **Sprawdź aktualizacje…** w menu **MarGib Files** albo **Pomoc**. Sprawdzanie wyłączysz w ustawieniach, opcją **Sam szuka nowych wersji**.

**Od wersji 3.2.3 aktualizacja zachowuje dostęp do folderów.** Po aktualizacji ze starszej wersji macOS zapyta o nie jeszcze raz: kliknij **Pozwól**.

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

## Ubuntu

Wymaga Ubuntu 24.04 lub nowszego i 64-bitowego komputera z procesorem Intel lub AMD.

### Instalacja na Ubuntu

1. Pobierz [MarGibFiles-Ubuntu-amd64.deb](https://github.com/MarGib/MarGib-Files/raw/main/releases/MarGibFiles-Ubuntu-amd64.deb).
2. Otwórz Terminal w folderze z plikiem, zwykle Pobrane, i zainstaluj go:

   ```bash
   cd ~/Pobrane
   sudo apt install ./MarGibFiles-Ubuntu-amd64.deb
   ```

3. Otwórz **MarGib Files** z listy aplikacji.

`apt` instaluje też to, czego potrzebują odtwarzacz i serwery: kodeki filmów i muzyki oraz składniki Ubuntu do FTP, SFTP i SMB. Dlatego jest lepszy niż `dpkg`, który instaluje samą aplikację. Znaki `./` przed nazwą są potrzebne. Uwaga na końcu, że pobieranie odbyło się bez „piaskownicy” (unsandboxed), jest niegroźna.

### Aktualizacja

Aplikacja szuka nowej wersji przy uruchomieniu i potem co cztery godziny. Gdy ją znajdzie, nad panelami pojawia się pasek, który czeka na Ciebie. Kliknij **Zaktualizuj i uruchom**: aplikacja pobierze nową wersję, sprawdzi podpis autora, zainstaluje ją **bez pytania o hasło** i otworzy się ponownie z tymi samymi folderami, kartami, motywem i ustawieniami.

- Trwające kopiowanie najpierw się kończy.
- W ten sposób można zainstalować tylko nowszy pakiet podpisany przez autora. Gdy podpis się nie zgadza, nic się nie zmienia.
- Gdy system instaluje właśnie własne aktualizacje, aplikacja czeka na ich koniec, nawet jeśli potrwa to godzinę. Możesz dalej pracować, tylko nie wyłączaj komputera. Potem aplikacja sama instaluje nową wersję, także po jej zamknięciu i ponownym otwarciu. Po długim czekaniu nie uruchamia się ponownie sama: kliknij **Uruchom teraz** albo nowa wersja otworzy się następnym razem.
- Wersje starsze niż 3.2.5 nie umieją tak czekać. Jeśli zobaczysz błąd ze słowami „dpkg frontend lock”, poczekaj, aż Ubuntu skończy, i kliknij ponownie **Zaktualizuj i uruchom**.
- Gdy podczas instalacji zabraknie prądu, aplikacja przy następnym uruchomieniu poda polecenie, które ją dokończy.
- Żeby sprawdzić od razu, wybierz **Pomoc → Sprawdź aktualizacje…** Sprawdzanie wyłączysz w ustawieniach, opcją **Sam szuka nowych wersji**.

Możesz też zaktualizować ręcznie: pobierz nowy pakiet i zainstaluj go tym samym poleceniem.

### Usuwanie

```bash
sudo apt remove margib-files
```

Ustawienia są w `~/.config/margib-files` i `~/.local/share/margib-files`. Usuń te foldery, jeśli też mają zniknąć. Hasła do serwerów, jeśli jakieś zapisałeś, są w bazie kluczy Ubuntu.

## Sprawdzanie pobranego pliku

Każde [wydanie](https://github.com/MarGib/MarGib-Files/releases) podaje sumy SHA-256. Porównaj je ze swoim plikiem:

```bash
shasum -a 256 ~/Downloads/MarGibFiles-macOS.dmg
```

```powershell
Get-FileHash .\MarGibFiles.exe -Algorithm SHA256
```

```bash
sha256sum ~/Pobrane/MarGibFiles-Ubuntu-amd64.deb
```

Polecenia są kolejno dla macOS, Windows i Ubuntu.

Dalej: [Instrukcja](guide.pl.md)
