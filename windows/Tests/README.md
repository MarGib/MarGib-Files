# Checks

Every build runs `check-texts.ps1`, `check-colors.ps1` and `check-themes.ps1`, and any problem stops it.

`Unit` holds the checks of the parts that need no window: the text model of the editor, searching, tidying, encodings, the table of languages in `shared/syntax.json` with the examples that all three systems have to pass, and the moving bars of the player.

```
dotnet run --project windows/Tests/Unit
```

`Ftp` copies files to a small server that runs inside of the check and can break the connection, refuse a new name or refuse rights. Whatever happens, the old file has to stay until the new one is whole.

```
dotnet run --project windows/Tests/Ftp
```
