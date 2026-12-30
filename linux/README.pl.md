> [🇬🇧 English](README.md) | 🇵🇱 **Polski**

# MarGib Files na Ubuntu

Strona dla programistów i ciekawych szczegółów. Do używania aplikacji służą: [pobieranie](../README.pl.md#pobieranie), [instalacja](../docs/installation.pl.md#ubuntu), [instrukcja](../docs/guide.pl.md) i [skróty](../docs/shortcuts.pl.md).

Wersja MarGib Files na Ubuntu, napisana w języku Rust z GTK 4. Wymaga Ubuntu 24.04 lub nowszego i 64-bitowego komputera z procesorem Intel lub AMD.

![MarGib Files na Ubuntu](screenshots/01-dual-pane.png)

Z repozytorium Git w lewym panelu i z historią w oknie Git:

| | |
|---|---|
| ![Folder repozytorium Git na Ubuntu](screenshots/29-git-folder.png)<br>Gałąź i zmienione pliki w panelu | ![Historia z wykresem gałęzi na Ubuntu](screenshots/31-git-history.png)<br>Historia z wykresem gałęzi |
| ![Dwie wersje pliku obok siebie na Ubuntu](screenshots/33-git-compare.png)<br>Dwie wersje obok siebie | ![Scalanie z konfliktem na Ubuntu](screenshots/32-git-conflict.png)<br>Scalanie zatrzymane przez konflikt |

## Instalacja

Zainstaluj pakiet w terminalu. Polecenie dołączy też wszystko, czego potrzebują odtwarzacz i serwery:

```sh
sudo apt install ./MarGibFiles-Ubuntu-amd64.deb
```

Nowe wersje program znajduje sam i instaluje po jednym kliknięciu, bez hasła.

## Budowanie

Potrzebne jest Ubuntu 24.04 lub nowsze. Kompilator Rusta z Ubuntu 24.04 jest za stary, więc weź aktualny z [rustup.rs](https://rustup.rs).

```sh
sudo apt install build-essential pkg-config libgtk-4-dev libssl-dev libpoppler-glib-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libsoup-3.0-dev \
  zlib1g-dev libbz2-dev liblzma-dev libzstd-dev curl patch
cd linux
cargo test
cargo run --release
```

`packaging/build-deb.sh` i testy archiwów budują też mały program pomocniczy z `shared/archives`. Za pierwszym razem pobiera on z GitHuba źródła libarchive i sprawdza ich sumę. Testy Gita potrzebują programu `git`, a testy stron internetowych wykonują się tylko tam, gdzie jest `openssh-server`.

## Co gdzie jest

| Folder | Zawartość |
| --- | --- |
| `src/core` | Wszystko, co działa na plikach i nic nie wie o oknach |
| `src/ui` | Okna, panele, menu |
| `Languages` | Teksty programu w trzynastu językach |
| `packaging` | Pakiet `.deb`: buduje go `packaging/build-deb.sh` |
| `tests` | Sprawdziany pracy na plikach, języków i kontrastu w każdym motywie |

## Licencja

GPL-3.0, tak jak cały projekt. Zobacz [LICENSE](../LICENSE).
