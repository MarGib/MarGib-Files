# Languages

One file per language. Edit the text on the right of `=`, save as UTF-8 and build the program.

```
"Move to Trash" = "In den Papierkorb legen";
```

- The left side is the key, which is also the English text. Never change it.
- A word after `|` only tells where the text is used: `"View|menu"` is the menu title, `"View"` the command.
- Keep `{0}`, `{1}` and so on: the program puts names and numbers there. They may stand in another order.
- `\n` starts a new line.
- A missing text appears in English.

**Check your work:** `cargo test --test languages` finds missing, unknown and broken texts.

**Manual:** the text of the help window is `../Help/<code>.txt`. Every file has the same lines in the same order. The names of commands and their keys come from the program, so only the descriptions are translated.

**Without building:** put a file into `~/.config/margib-files/Languages/`, for example `sv.strings`, and start the program again. A new code adds a language, which `"Name of this language" = "Svenska";` names in the menu. The texts of a language that is built in win over the built-in ones, and the file may contain only those that you want to change.
