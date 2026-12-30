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

`Ftp` copies files to a small server that runs inside of the check and can break the connection, refuse a new name or refuse rights. Whatever happens, the old file has to stay until the new one is whole.

```
dotnet run --project windows/Tests/Ftp
```

`Servers` does the same over SFTP with a small server of its own: logging in with a password, a key and a one-time code, unknown and changed keys, names that are hard to write, links, a connection that ends at every step of sending, and the speed with a slow network. It never reads the settings of ssh of the user.

```
dotnet run --project windows/Tests/Servers
```

`Servers.exe serve <port>` keeps the server running, so the program can be tried with it. The user is `tester` and the password `test`.
