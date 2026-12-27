# Contributing

Thank you for wanting to help. Reports, translations and code are all welcome, in English or Polish.

## Reports and ideas

Use the [forms](https://github.com/MarGib/MarGib-Files/issues/new/choose). Before you attach a picture, check that it shows no private files, names or server addresses.

## Translations

**macOS.** Each language is one text file in [`macos/Languages`](macos/Languages/). You can try a translation without building the app: put your file into `~/Library/Application Support/MarGib Files/Languages/` and restart. The rules are in [its README](macos/Languages/README.md).

**Windows.** Put a UTF-8 file such as `sv.lang` into a folder named `lang` next to `MarGibFiles.exe`. The keys are in [`LocalizationService.cs`](windows/Services/LocalizationService.cs):

```
# Name: Svenska
F5=F5 Kopiera
ColName=Namn
```

This covers the main buttons and columns. The menus and sidebar are in [`UiStrings.cs`](windows/Services/UiStrings.cs); the other texts are in Polish and English only.

## Code

| Part | Folder | Build | Test |
|---|---|---|---|
| macOS | [`macos/`](macos/) | `./build.sh` | `./build.sh test` |
| Windows | [`windows/`](windows/) | `dotnet build MarGibFiles.csproj -c Release` | by hand |

- Keep to what the system already contains. The app has no bundled libraries, and that is on purpose.
- One change per pull request, with a sentence on what the user will notice.
- For macOS run the tests first. They work on throwaway folders and also check that texts fit in every complete language.
- New texts need at least English and Polish; on macOS all ten languages, also in the manual (`macos/Help`).
- Pictures in this repository show sample files only.

By contributing you agree that your work is published under [GPL-3.0](LICENSE).
