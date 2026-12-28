# Languages

Each file holds the texts of one language: `en`, `pl`, `de`, `fr`, `it`, `es`, `nl`, `pt`, `cs`, `uk`. The version for macOS uses the same format and mostly the same keys.

```
"Copy {0} files?" = "Skopiować pliki: {0}?";
```

- **Left:** the key, which is also the English text. Never change it. A word after `|`, as in `"Edit|menu"`, only says where the text is used.
- **Right:** the translation. Keep `{0}`, `{1}` and so on; the program puts names and numbers there. Their order may change.

## Trying a translation without building

Put a file such as `sv.strings` into a folder named `lang` next to `MarGibFiles.exe` and start the program. A new language appears in the settings. In a file for a language that is already there, a few lines are enough: they replace only those texts.

The manual is in the folder `Help`, one file for each language.

Every build checks the languages and the manuals: missing texts, lost `{0}`, and commands that do not exist. To check without building, run `powershell -ExecutionPolicy Bypass -File Tests\check-texts.ps1` in the folder `windows`.
