# Measures the contrast of texts in every theme of the program. Every build runs it, and any problem stops the build.
#   powershell -ExecutionPolicy Bypass -File Tests\check-themes.ps1 path\to\MarGibFiles.exe

param([Parameter(Mandatory)][string]$Program)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
# Read into memory, so that the file stays free for the next build
$service = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($Program)).GetType('MarGibFiles.Services.ThemeService')
$private = [Reflection.BindingFlags]'NonPublic,Public,Static'
$build = $service.GetMethod('Build', $private, $null, [type[]]@([string]), $null)
$contrast = $service.GetMethod('Contrast', $private)
$ids = $service.GetField('Ids').GetValue($null) + $service.GetField('PageIds', $private).GetValue($null)

$pairs = New-Object System.Collections.Generic.List[object]
$surfaces = 'BgPrimary', 'BgCard', 'BgSurface', 'BgSurfaceHover', 'ChromeHover', 'BgInput', 'BgAltRow', 'BgTabHover', 'BgPopup'
foreach ($text in 'TextPrimary', 'TextSecondary', 'TextMuted', 'AccentBlue', 'AccentIndigo', 'AccentGreen', 'AccentAmber', 'AccentRed') { foreach ($surface in $surfaces) { $pairs.Add(@($text, $surface, 4.5)) } }
foreach ($row in 'CmpUniqueBg', 'CmpNewerBg', 'CmpDiffBg', 'SelectionIdleBg') { foreach ($text in 'TextPrimary', 'TextSecondary') { $pairs.Add(@($text, $row, 4.5)) } }
foreach ($role in 'Keyword', 'String', 'Number', 'Type', 'Function', 'Error') { foreach ($row in 'BgPrimary', 'BgAltRow') { $pairs.Add(@("Syntax$role", $row, 4.5)) } }
foreach ($row in 'BgPrimary', 'BgAltRow', 'BgTabHover') { $pairs.Add(@('TextPrimary', $row, 7)) }
$syntax = 'SyntaxKeyword', 'SyntaxString', 'SyntaxNumber', 'SyntaxType', 'SyntaxFunction', 'SyntaxError'
foreach ($row in 'DiffAddedBg', 'DiffRemovedBg') { foreach ($text in @('TextPrimary', 'TextSecondary') + $syntax) { $pairs.Add(@($text, $row, 4.5)) } }
$pairs.Add(@('AccentGreen', 'DiffAddedBg', 4.5)); $pairs.Add(@('AccentRed', 'DiffRemovedBg', 4.5))
foreach ($row in 'DiffAddedWordBg', 'DiffRemovedWordBg', 'FoundBg') { $pairs.Add(@('TextPrimary', $row, 4.5)) }
foreach ($text in @('TextPrimary', 'TextSecondary', 'AccentGreen', 'AccentAmber', 'AccentRed', 'AccentIndigo') + $syntax) { $pairs.Add(@($text, 'ChosenBg', 4.5)) }
$pairs.Add(@('SelectionText', 'SelectionBg', 4.5)); $pairs.Add(@('DangerText', 'DangerBg', 4.5)); $pairs.Add(@('ButtonText', 'ButtonBg', 4.5)); $pairs.Add(@('ButtonText', 'ButtonHoverBg', 4.5))

$problems = 0
foreach ($id in $ids) {
    $colors = $build.Invoke($null, @($id))
    $all = $pairs + @($colors.Keys | Where-Object { $_ -match '^Type(\w+)Fg$' } | ForEach-Object { , @($_, ($_ -replace 'Fg$', 'Bg'), 4.5) })
    $least = 99
    foreach ($pair in $all) {
        $value = $contrast.Invoke($null, @($colors[$pair[0]], $colors[$pair[1]]))
        if ($value -lt $least) { $least = $value }
        if ($value -lt $pair[2]) { Write-Output ("error: theme {0}: {1} on {2} has contrast {3:0.00}, less than {4}" -f $id, $pair[0], $pair[1], $value, $pair[2]); $problems++ }
    }
    Write-Output ("{0}: {1} pairs, least contrast {2:0.00}" -f $id, $all.Count, $least)
}
if ($ids.Count -lt 22) { Write-Output "error: only $($ids.Count) themes were found"; $problems++ }
if ($problems -gt 0) { exit 1 }
