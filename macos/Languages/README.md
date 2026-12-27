# Languages

One file per language. Edit the text on the right of `=`, save as UTF-8 and run `../build.sh`.

```
"Move to Trash" = "In den Papierkorb legen";
```

- The left side is the key, which is also the English text. Never change it.
- A word after `|` only tells where the text is used: `"View|menu"` is the menu title, `"View"` the command.
- Keep `%@`, `%lu` and `%ld`: the app puts names and numbers there. If the order must change, number them: `%2$@ … %1$lu`.
- `\n` starts a new line.
- A missing text appears in English.

**Check your work:** `../build.sh languages` lists missing, unknown and broken texts. `../build.sh test-languages` opens every window and reports texts that do not fit; `test-languages de` does it for one language.

**New language:** copy `en.strings` to `<code>.strings`, for example `sv.strings`. The app finds it by itself. When it is complete, add its code to `languages=(…)` in `../build.sh`, so that the tests keep it complete.

**Manual:** the text of the help window is `../Help/<code>.txt`; a language without one shows the English manual. Every file has the same lines in the same order. The names of commands and their keys come from the app, so only the descriptions are translated. `../build.sh help-pictures` takes the pictures again.

**Without building:** put a file into `~/Library/Application Support/MarGib Files/Languages/`. Its texts win over the built-in ones, and it may contain only the ones you want to change. Restart the app afterwards.
