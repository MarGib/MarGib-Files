# Finds colors that would stay the same in every theme. Every build runs it, and any problem stops the build.
#   powershell -ExecutionPolicy Bypass -File Tests\check-colors.ps1
#
# A color belongs in ThemeService and is used by its name. The few that may be written elsewhere are listed below with the reason.

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$problems = New-Object System.Collections.Generic.List[string]
$allowed = @(
    @('Services\ThemeService.cs', '.', 'the themes'),
    @('App.xaml', '<SolidColorBrush x:Key=|<GradientStop ', 'used only until the first theme is applied'),
    @('App.xaml|MainWindow.xaml', '<DropShadowEffect ', 'shadows'),
    @('MainWindow.xaml', '<Path [^>]*Stroke="#', 'icons of the toolbar, adjusted to the theme by IconBrush'),
    @('MainWindow.xaml', 'Value="#(DC2626|FFFFFF)"', 'the red Close button of Windows'),
    @('MainWindow.Commands.cs', '"Red", "#|\|icons"|"mono" =>|"color" =>', 'color tags and the choice of icon colors'),
    @('Controls\FileIcons.cs', '\["\w+"\] = \(|DrawFolder\(dc, "#|#80FFFFFF|Brushes\.White', 'icons of files in the themes without own icon colors'),
    @('Controls\FileListView.cs', '"\w+" => Brushes|_ => Brushes|\?\? Brushes\.Gray', 'color tags'),
    @('Controls\PathBar.cs', '\?\? Brushes\.Gray', 'only without a theme'),
    @('Books\BlockText.cs', 'Brushes\.Black', 'only measures the text'),
    @('Books\PageForm.cs', '.', 'the papers that the reader chooses, and the binding of the books'),
    @('Controls\PagesView.cs', 'Color\.FromArgb\(\(byte\)n, 0, 0, 0\)', 'shadows'),
    @('Controls\SpreadView.cs', 'Colors\.Gray', 'the edges of pages, darker or brighter than their paper'),
    @('Controls\QuickLookWindow.Load.cs', 'Brushes\.(Black|White)', 'the paper of a document'),
    @('Controls\PlayerView.cs', 'Brushes\.(Black|White)', 'the film and the subtitles on it'),
    @('Controls\TextPainter.cs', 'Brushes\.Black', 'only measures the text'),
    @('Services\DialogsService.cs', 'accentHex', 'chooses one of the signal colors of the theme'),
    @('.', 'ShowInfo\(', 'chooses one of the signal colors of the theme')
)
$color = '#[0-9A-Fa-f]{8}\b|#[0-9A-Fa-f]{6}\b|\bBrushes\.(?!Transparent)\w+|\bColors\.(?!Transparent)[A-Z]\w+|Color\.From(Argb\(\s*\w+,\s*|Rgb\(\s*)\d|="(White|Black|Gr[ae]y|LightGray|DarkGray|Red|Blue|Green)"'

$files = Get-ChildItem $root -Recurse -Include *.cs, *.xaml | Where-Object { $_.FullName -notmatch '\\(obj|bin|Tests)\\' }
$names = @{}
foreach ($m in [regex]::Matches([IO.File]::ReadAllText("$root\Services\ThemeService.cs"), '\["(\w+)"\]')) { $names[$m.Groups[1].Value] = $true }
$names['TextFont'] = $names['CodeFont'] = $true # set in ProgramFonts.cs
foreach ($file in $files) {
    $path = $file.FullName.Substring($root.Length + 1)
    $number = 0
    foreach ($line in [IO.File]::ReadAllLines($file.FullName, [Text.Encoding]::UTF8)) {
        $number++
        if ($line -match '^\s*(//|<!--)') { continue }
        if ($line -cmatch $color -and -not ($allowed | Where-Object { $path -match $_[0].Replace('\', '\\') -and $line -cmatch $_[1] })) { $problems.Add("$path, line ${number}: a color outside the theme: $($line.Trim())") }
        # A misspelled name would silently leave the color of Windows
        foreach ($m in [regex]::Matches($line, '\{DynamicResource (\w+)\}|(?:SetResourceReference\([^"]+, |UseColor\()"(\w+)"')) {
            $name = $m.Groups[1].Value + $m.Groups[2].Value
            if (-not $names.ContainsKey($name)) { $problems.Add("$path, line ${number}: no theme has the color `"$name`"") }
        }
    }
}

# Controls without a style of the program are drawn by Windows in its own colors
$styles = [IO.File]::ReadAllText("$root\App.xaml")
$plain = 'Slider', 'TextBox', 'PasswordBox', 'ComboBox', 'CheckBox', 'ListBox', 'DataGrid', 'ProgressBar', 'ContextMenu', 'MenuItem', 'ToolTip', 'ScrollBar', 'Separator', 'TreeView', 'ListView', 'TabControl', 'Expander', 'GroupBox', 'DatePicker', 'RichTextBox', 'GridSplitter'
foreach ($control in $plain) {
    if ($styles -match "<Style TargetType=`"$control`"") { continue }
    foreach ($file in $files) { if ([IO.File]::ReadAllText($file.FullName) -cmatch "new (System\.Windows\.Controls\.)?$control\b|\b$control _?\w+ = new|<$control (?![^>]*Background=)") { $problems.Add("$($file.Name): $control has no style in App.xaml, so it keeps the colors of Windows"); break } }
}

foreach ($problem in $problems) { Write-Output "error: $problem" }
if ($problems.Count -gt 0) { exit 1 }
Write-Output "Colors are correct: $($files.Count) files, $($names.Count) names."
