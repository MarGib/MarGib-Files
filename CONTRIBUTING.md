# Contributing

Thank you for wanting to help. Reports, translations and code are all welcome, in English or Polish.

## Reports and ideas

Use the [forms](https://github.com/MarGib/MarGib-Files/issues/new/choose). Before you attach a picture, check that it shows no private files, names or server addresses.

## Translations

**macOS.** Each language is one text file in [`macos/Languages`](macos/Languages/). You can try a translation without building the app: put your file into `~/Library/Application Support/MarGib Files/Languages/` and restart. The rules are in [its README](macos/Languages/README.md).

**Windows.** Each language is one text file in [`windows/Languages`](windows/Languages/), in the same format. To try a translation without building the program, put a file such as `sv.strings` into a folder named `lang` next to `MarGibFiles.exe` and restart. The rules are in [its README](windows/Languages/README.md).

**Ubuntu.** Each language is one text file in [`linux/Languages`](linux/Languages/), in the same format. The rules are in [its README](linux/Languages/README.md).

The manual is in [`macos/Help`](macos/Help/), [`windows/Help`](windows/Help/) and [`linux/Help`](linux/Help/), one file per language.

## Code

| Part | Folder | Build | Test |
|---|---|---|---|
| macOS | [`macos/`](macos/) | `./build.sh` | `./build.sh test` |
| Windows | [`windows/`](windows/) | `dotnet build MarGibFiles.csproj -c Release` | by hand |
| Ubuntu | [`linux/`](linux/) | `cargo build --release` | `cargo test` |

- Keep to what the system already contains. The versions for macOS and Windows bundle libraries only in the small helper for archives and books, and that is on purpose; the Rust libraries of the Ubuntu version are listed in [`Cargo.toml`](linux/Cargo.toml), and a new one needs a good reason.
- One change per pull request, with a sentence on what the user will notice.
- For macOS run the tests first. They work on throwaway folders and also check that texts fit in every complete language.
- New texts need all thirteen languages, also in the manual. If you cannot write them all, English and Polish are a good start.
- Pictures in this repository show sample files only.

By contributing you agree that your work is published under [GPL-3.0](LICENSE).
