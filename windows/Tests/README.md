# Checks

Every build runs `check-texts.ps1`, `check-colors.ps1` and `check-themes.ps1`, and any problem stops it.

`Unit` holds the checks of the parts that need no window: the text model of the editor, searching, tidying, encodings, the table of languages in `shared/syntax.json` with the examples that all three systems have to pass, the moving bars of the player, and the work with Git.

The checks of Git make their own repositories in the temporary folder, with their own settings, and need an installed Git. The examples in `shared/git-cases.json` are the same for all three systems.

```
dotnet run --project windows/Tests/Unit
dotnet run --project windows/Tests/Unit -- GitChecks
```

`Ftp` copies files to a small server that runs inside of the check and can break the connection, refuse a new name or refuse rights. Whatever happens, the old file has to stay until the new one is whole.

```
dotnet run --project windows/Tests/Ftp
```
