# Checks the manuals and the languages. Every build runs it, and any problem stops the build.
#   powershell -ExecutionPolicy Bypass -File Tests\check-texts.ps1
# With a folder it also writes there what travels inside the program: the keys once, and the texts of every language in their order.
param([string]$Pack)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$problems = New-Object System.Collections.Generic.List[string]
function Read-Text([string]$path) { [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8).Replace("`r", '') }

# Commands of the program
$commands = @{}
foreach ($m in [regex]::Matches((Read-Text "$root\MainWindow.Commands.cs"), '\bAdd\("(\w+)"')) { $commands[$m.Groups[1].Value] = $true }
if ($commands.Count -lt 50) { $problems.Add("MainWindow.Commands.cs: only $($commands.Count) commands were found, so this check no longer understands the file") }

# Languages: the same keys and the same {0} everywhere
$languages = @{}
foreach ($file in Get-ChildItem "$root\Languages\*.strings") {
    $texts = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    foreach ($m in [regex]::Matches((Read-Text $file.FullName), '(?m)^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$')) { $texts[$m.Groups[1].Value] = $m.Groups[2].Value }
    $languages[$file.BaseName] = $texts
}
$english = $languages['en']
function Get-Places([string]$text) { ([regex]::Matches($text, '\{\d\}') | ForEach-Object { $_.Value } | Sort-Object -Unique) -join ' ' }
foreach ($code in $languages.get_Keys()) {
    $texts = $languages[$code]
    foreach ($key in $english.get_Keys()) {
        if (-not $texts.ContainsKey($key)) { $problems.Add("Languages\$code.strings: no text for `"$key`"") }
        elseif ((Get-Places $key) -ne (Get-Places $texts[$key])) { $problems.Add("Languages\$code.strings: other places for values in `"$key`"") }
        elseif ($key -match '\|\w[\w ]*$' -and $texts[$key].EndsWith($Matches[0])) { $problems.Add("Languages\$code.strings: the note after | would be seen in `"$key`"") }
    }
    foreach ($key in $texts.get_Keys()) { if (-not $english.ContainsKey($key)) { $problems.Add("Languages\$code.strings: unknown key `"$key`"") } }
}

# Program: every text it asks for has to exist, otherwise people with another language see it in English
$text = '"((?:[^"\\]|\\.)*)"'
$asked = [regex]"\bT\((?:$text|[^`"();]*\? $text : $text)|`"([^`"\\|]+\|(?:git|undo|side|branch|branches|menu|file|icons|Git))`""
$titles = [regex]"\bAdd\(`"\w+`", $text"
$found = 0
foreach ($file in [IO.Directory]::GetFiles($root, '*.cs', 'AllDirectories')) {
    $name = $file.Substring($root.Length + 1)
    if ($name -match '^(bin|obj|publish|Tests)\\') { continue }
    $source = Read-Text $file
    $places = @($asked.Matches($source))
    if ($name -eq 'MainWindow.Commands.cs') { $places += @($titles.Matches($source)) }
    foreach ($m in $places) {
        $found++
        for ($i = 1; $i -lt $m.Groups.Count; $i++) {
            if ($m.Groups[$i].Success -and -not $english.ContainsKey($m.Groups[$i].Value)) { $problems.Add("${name}: `"$($m.Groups[$i].Value)`" is not in the languages") }
        }
    }
}
if ($found -lt 1000) { $problems.Add("Only $found texts were found in the program, so this check no longer understands it") }

# Manuals: every command and every text of the program they name has to exist
$shapes = @{}
foreach ($file in Get-ChildItem "$root\Help\*.txt") {
    $number = 0
    $shape = New-Object System.Collections.Generic.List[string]
    foreach ($line in (Read-Text $file.FullName).Split("`n")) {
        $number++
        $place = "Help\$($file.Name), line ${number}:"
        # A line only for some programs is checked like any other
        $rule = $line -creplace '^@(changes|copies|store|page) ', ''
        if ($rule.StartsWith('^')) {
            if ($rule -cnotmatch '^\^(\w+): \| \S') { $problems.Add("$place not a command: $line") }
            elseif (-not $commands.ContainsKey($Matches[1])) { $problems.Add("$place unknown command `"$($Matches[1])`"") }
        }
        $plain = $line -replace '`[^`]*`', ''
        foreach ($m in [regex]::Matches($plain, '\{([^}]*)\}')) {
            $name = $m.Groups[1].Value
            if ($name -cin 'mark', 'space') { continue }
            if (-not $commands.ContainsKey($name.TrimEnd(':'))) { $problems.Add("$place unknown command `"$name`"") }
        }
        foreach ($m in [regex]::Matches($plain, '\[([^\]]+)\]')) {
            if (-not $english.ContainsKey($m.Groups[1].Value)) { $problems.Add("$place unknown text `"$($m.Groups[1].Value)`"") }
        }
        # Topics and commands have to come in the same order in every language
        if ($line -cmatch '^(\^\w+|# \w+|@\w+|==|\||-|>|\d\.)') { $shape.Add($Matches[1]) } else { $shape.Add('') }
    }
    $shapes[$file.BaseName] = $shape
}
foreach ($code in $languages.get_Keys()) {
    if (-not $shapes.ContainsKey($code)) { $problems.Add("Help\$code.txt: missing"); continue }
    for ($i = 0; $i -lt [Math]::Max($shapes['en'].Count, $shapes[$code].Count); $i++) {
        if ($shapes['en'][$i] -cne $shapes[$code][$i]) { $problems.Add("Help\$code.txt, line $($i + 1): differs in structure from en.txt"); break }
    }
}

foreach ($problem in $problems) { Write-Output "error: $problem" }
if ($problems.Count -gt 0) { exit 1 }
if ($Pack) {
    [IO.Directory]::CreateDirectory($Pack) | Out-Null
    $keys = @($english.get_Keys())
    [IO.File]::WriteAllText("$Pack\keys", $keys -join "`n")
    foreach ($code in $languages.get_Keys()) { [IO.File]::WriteAllText("$Pack\$code", @($keys | ForEach-Object { $languages[$code][$_] }) -join "`n") }
}
Write-Output "Texts are correct: $($languages.Count) languages, $($english.Count) texts, $($commands.Count) commands."
