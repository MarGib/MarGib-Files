using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Brush = System.Windows.Media.Brush;
using Button = System.Windows.Controls.Button;

namespace MarGibFiles;

/// <summary>What the window shows: bars, panels and tabs, toolbar, language, and the settings on disk.</summary>
public partial class MainWindow
{
    private bool _showCommandLine = true, _showKeyBar = true, _showToolbar = true, _fullScreen;
    private bool _foldersFirst = true, _typingFilters = true, _autoSizes = true, _checkUpdates = true;
    private SettingsWindow? _settings;
    private WindowState _stateBeforeFullScreen;

    // ── Bars and panes ──

    private void ApplyBars()
    {
        SidebarCol.Width = new GridLength(_sidebarVisible ? 204 : 0);
        SidebarGap.Width = new GridLength(_sidebarVisible ? 7 : 0);
        SidebarBorder.Visibility = Shown(_sidebarVisible);
        PreviewCol.Width = new GridLength(_showPreviewPane ? 300 : 0);
        PreviewPaneBorder.Visibility = Shown(_showPreviewPane);
        CommandLine.Visibility = Shown(_showCommandLine);
        KeyBar.Visibility = Shown(_showKeyBar);
        ToolbarPanel.Visibility = Shown(_showToolbar);
        if (IsLoaded) SavePreferences();

        static Visibility Shown(bool on) => on ? Visibility.Visible : Visibility.Collapsed;
    }

    private void BtnToggleSidebar_Click(object sender, RoutedEventArgs e) => ToggleSidebar();
    private void ToggleSidebar() { _sidebarVisible = !_sidebarVisible; ApplyBars(); }

    private void TogglePreview()
    {
        _showPreviewPane = !_showPreviewPane;
        ApplyBars();
        UpdateInlinePreview(ActiveGrid.SelectedItem);
    }

    private async Task ToggleHiddenAsync()
    {
        _showHidden = !_showHidden;
        SavePreferences();
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
        ShowToast(T(_showHidden ? "Hidden files are shown." : "Hidden files are not shown."));
    }

    private void ToggleFullScreen()
    {
        _fullScreen = !_fullScreen;
        WindowChromeHelper.FullScreen = _fullScreen;
        if (_fullScreen)
        {
            _stateBeforeFullScreen = WindowState;
            // The size of a maximized window is asked for only when it changes its state
            WindowState = WindowState.Normal;
            WindowState = WindowState.Maximized;
        }
        else
        {
            WindowState = WindowState.Normal;
            WindowState = _stateBeforeFullScreen;
        }
    }

    // ── Panels and tabs ──

    private void SwitchPanel()
    {
        _leftActive = !_leftActive;
        UpdateActiveBorder();
        FocusGridRow(ActiveGrid);
        UpdateInlinePreview(ActiveGrid.SelectedItem);
    }

    private async Task SwapPanelsAsync()
    {
        var left = _leftTabs.ToList();
        int index = _leftTabIdx;
        _leftTabs.Clear();
        _leftTabs.AddRange(_rightTabs);
        _leftTabIdx = _rightTabIdx;
        _rightTabs.Clear();
        _rightTabs.AddRange(left);
        _rightTabIdx = index;
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
        SwitchPanel(); // the cursor stays with the folder it was in
    }

    private async void BtnLeftAddTab_Click(object sender, RoutedEventArgs e) => await AddTabAsync(true);
    private async void BtnRightAddTab_Click(object sender, RoutedEventArgs e) => await AddTabAsync(false);

    private async void BtnLeftSame_Click(object sender, RoutedEventArgs e) => await ShowInOtherAsync(true);
    private async void BtnRightSame_Click(object sender, RoutedEventArgs e) => await ShowInOtherAsync(false);

    /// <summary>The other panel goes to the folder of this one.</summary>
    private Task ShowInOtherAsync(bool isLeft) => Tab(isLeft).IsRemote ? Task.CompletedTask : NavigateAsync(!isLeft, Tab(isLeft).Path);

    private async Task AddTabAsync(bool isLeft, string? path = null)
    {
        var tabs = isLeft ? _leftTabs : _rightTabs;
        var now = Tab(isLeft);
        tabs.Add(path != null ? new PanelTabState { Path = path } : new PanelTabState { Path = now.Path, RemoteSite = now.RemoteSite, SessionPassword = now.SessionPassword });
        if (isLeft) _leftTabIdx = tabs.Count - 1; else _rightTabIdx = tabs.Count - 1;
        await RefreshPanelAsync(isLeft, focusGrid: true);
    }

    private async Task StepTabAsync(int step)
    {
        var tabs = _leftActive ? _leftTabs : _rightTabs;
        if (tabs.Count < 2) return;
        int next = ((_leftActive ? _leftTabIdx : _rightTabIdx) + step + tabs.Count) % tabs.Count;
        if (_leftActive) _leftTabIdx = next; else _rightTabIdx = next;
        await RefreshPanelAsync(_leftActive, focusGrid: true);
    }

    /// <summary>Everything in subfolders as one list; the second time the ordinary folder returns.</summary>
    private async Task ToggleFlatAsync()
    {
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        var view = View(_leftActive);
        view.IsFlat = !view.IsFlat;
        await RefreshPanelAsync(_leftActive, focusGrid: true);
    }

    /// <summary>Found files as a list on which every command works. Going anywhere leaves it.</summary>
    private void ShowResults(bool isLeft, List<FileEntryItem> results)
    {
        var view = View(isLeft);
        RememberPlace(isLeft);
        view.Load++;
        view.Sizes?.Cancel();
        StopWatching(view);
        var items = new List<FileEntryItem>(results);
        items.Insert(0, new FileEntryItem { Name = "..", FullPath = Tab(isLeft).Path, IsDirectory = true, IsParentEntry = true });
        ShowFolder(isLeft, Tab(isLeft), "?" + Tab(isLeft).Path, items, "Name", System.ComponentModel.ListSortDirection.Ascending, "", isNew: true);
        view.IsResults = true;
        List(isLeft).SelectedIndex = 0;
        UpdatePanelFooter(isLeft);
        FocusGridRow(List(isLeft));
        ShowToast($"{T("Search results")}: {results.Count}");
    }

    // ── Title, toolbar, language ──

    private void UpdateTitle()
    {
        string name = ActiveTab.IsRemote ? ActiveTab.RemoteSite!.Name : ActiveTab.Label;
        TxtTitle.Text = name;
        Title = $"{name} — MarGib Files";
    }

    private string _toolbarIconStyle = "color";
    private readonly Dictionary<System.Windows.Shapes.Path, Brush> _iconColors = new();

    private void ApplyToolbarIconStyle(string style)
    {
        _toolbarIconStyle = style;
        foreach (var (button, _) in ToolbarButtons)
        {
            var icon = (System.Windows.Shapes.Path)button.Content;
            if (!_iconColors.TryGetValue(icon, out var own)) _iconColors[icon] = own = icon.Stroke;
            icon.Stroke = style switch { "accent" => (Brush)FindResource("AccentBlue"), "mono" => (Brush)FindResource("TextPrimary"), "color" => ThemeService.IconBrush(own), _ => ThemeService.IconBrush(new SolidColorBrush((System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(IconStyles.First(s => s.Id == style).Color!))) };
            if (ReferenceEquals(button, BtnToggleTheme)) icon.Fill = icon.Stroke;
        }
    }

    private void ApplyLanguage()
    {
        BuildMenus();
        BuildKeyBar();
        BuildSidebar();
        string Tip(string id)
        {
            var c = _commands[id];
            return c.Title().TrimEnd('…') + (c.KeyText.Length > 0 ? $" ({ShowKeys(c.KeyText)})" : "");
        }
        foreach (var (button, id) in ToolbarButtons)
        {
            button.ToolTip = Tip(id);
            System.Windows.Automation.AutomationProperties.SetName(button, _commands[id].Title().TrimEnd('…'));
        }
        BtnSidebarToggle.ToolTip = T("Sidebar") + $" ({_commands["toggleSidebar"].KeyText})";
        foreach (var (button, id) in new[]
        {
            (BtnLeftBack, "goBack"), (BtnRightBack, "goBack"), (BtnLeftForward, "goForward"), (BtnRightForward, "goForward"), (BtnLeftUp, "goUp"), (BtnRightUp, "goUp"),
            (BtnLeftNewTab, "newTab"), (BtnRightNewTab, "newTab"), (BtnLeftFilter, "focusFilter"), (BtnRightFilter, "focusFilter"), (BtnLeftDrive, "leftDisk"), (BtnRightDrive, "rightDisk"),
            (BtnLeftSame, "sameFolder"), (BtnRightSame, "sameFolder")
        })
        {
            button.ToolTip = Tip(id);
            System.Windows.Automation.AutomationProperties.SetName(button, _commands[id].Title().TrimEnd('…'));
        }
        BtnLeftStar.ToolTip = BtnRightStar.ToolTip = T("Bookmarks");
        TxtLeftFilter.ToolTip = TxtRightFilter.ToolTip = T("Filter: part of a name, *.jpg, >10MB, <50KB");
        TxtCmdBar.ToolTip = T("Command, or cd folder");
        TxtQueueTitle.Text = T("Transfers");
        BtnClearQueue.Content = T("Clear finished");
        BtnHideQueue.ToolTip = T("Hide the queue");
        BtnWinMin.ToolTip = T("Minimize");
        BtnWinMax.ToolTip = T("Zoom");
        BtnWinClose.ToolTip = T("Close");
        System.Windows.Automation.AutomationProperties.SetName(GridLeft, T("Left panel"));
        System.Windows.Automation.AutomationProperties.SetName(GridRight, T("Right panel"));
        foreach (var grid in new[] { GridLeft, GridRight })
        {
            string[] headers = { "Name", "Ext", "Size", "Modified", "Attr" };
            for (int i = 0; i < headers.Length; i++) grid.Columns[i].Header = T(headers[i]);
            grid.Refresh();
        }
        if (IsLoaded) { UpdatePanelFooter(true); UpdatePanelFooter(false); UpdateInlinePreview(ActiveGrid.SelectedItem); }
    }

    // ── Settings ──

    private void ShowSettings()
    {
        if (_settings != null) { _settings.Activate(); return; }
        _settings = new SettingsWindow(this, ReadSetup, ApplySetup, () => IconStyles.Select(s => (s.Id, T(s.Title), IconSwatch(s.Id))));
        _settings.Closed += (_, _) => { _settings = null; Activate(); };
        _settings.Show();
    }

    private AppSetup ReadSetup() => new()
    {
        Theme = ThemeService.Current, Language = CurrentCode, Icons = _toolbarIconStyle, DefaultSort = _defaultSort, ShowHidden = _showHidden, ConfirmDelete = _confirmDelete,
        FoldersFirst = _foldersFirst, TypingFilters = _typingFilters, AutoSizes = _autoSizes, CheckUpdates = _checkUpdates, Attributes = GridLeft.ShowsAttributes, ShowGit = _showGit, DimIgnored = _dimIgnored,
        SpeedLimit = TransferService.SpeedLimitMbps, FontSize = GridLeft.FontSize, TooltipDelayMs = (int)GridLeft.TipDelay.TotalMilliseconds
    };

    /// <summary>Applies only what has changed, so a click in the settings never reads folders without need.</summary>
    private async void ApplySetup(AppSetup s)
    {
        var before = ReadSetup();
        if (s == before) return;
        _defaultSort = s.DefaultSort;
        _showHidden = s.ShowHidden;
        _confirmDelete = s.ConfirmDelete;
        _foldersFirst = s.FoldersFirst;
        _typingFilters = s.TypingFilters;
        _autoSizes = s.AutoSizes;
        _checkUpdates = s.CheckUpdates;
        TransferService.SpeedLimitMbps = s.SpeedLimit;
        GridLeft.ShowsAttributes = GridRight.ShowsAttributes = s.Attributes;
        if (s.FontSize != before.FontSize)
        {
            // Dates and sizes have to fit in letters of the new size
            foreach (var c in GridLeft.Columns.Concat(GridRight.Columns).Where(c => c.Width > 0)) c.Width = Math.Max(36, Math.Min(400, c.Width * s.FontSize / before.FontSize));
            GridLeft.FontSize = GridRight.FontSize = s.FontSize;
        }
        GridLeft.TipDelay = GridRight.TipDelay = TimeSpan.FromMilliseconds(s.TooltipDelayMs);
        if (s.Icons != before.Icons) ApplyToolbarIconStyle(s.Icons);
        if (s.Theme != before.Theme) ThemeService.Apply(s.Theme);
        if (s.Language != before.Language) SetLanguage(s.Language);
        if (s.DefaultSort != before.DefaultSort) RestoreDefaultSort();
        else if (s.FoldersFirst != before.FoldersFirst) { SortPanel(true); SortPanel(false); }
        if (s.ShowGit != before.ShowGit || s.DimIgnored != before.DimIgnored)
        {
            (_showGit, _dimIgnored) = (s.ShowGit, s.DimIgnored);
            ApplyGitSettings();
        }
        SavePreferences();
        if (s.ShowHidden != before.ShowHidden || s.AutoSizes != before.AutoSizes) await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }

    private static string SettingsPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "settings.ini");

    private void LoadPreferences()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (File.Exists(SettingsPath))
                foreach (string raw in File.ReadAllLines(SettingsPath, Encoding.UTF8))
                {
                    int eq = raw.IndexOf('=');
                    if (eq > 0) map[raw.Substring(0, eq).Trim()] = raw.Substring(eq + 1).Trim();
                }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }

        string Text(string key, string otherwise) => map.TryGetValue(key, out var v) && v.Length > 0 ? v : otherwise;
        bool Flag(string key, bool otherwise) => map.TryGetValue(key, out var v) ? v == "1" : otherwise;
        double Number(string key, double otherwise, double min, double max) =>
            map.TryGetValue(key, out var v) && double.TryParse(v.Replace(',', '.'), NumberStyles.Float, CultureInfo.InvariantCulture, out double d) && d >= min && d <= max ? d : otherwise;

        if (map.ContainsKey("lang")) SetLanguage(map["lang"]);
        // Before the themes got names, "dark" was today's Dark Ocean
        ThemeService.Apply(Text("theme2", map.TryGetValue("theme", out var old) ? (old == "light" ? "light" : "ocean") : "system"));
        _toolbarIconStyle = Text("toolbarIcons", "color") is var icons && IconStyles.Any(s => s.Id == icons) ? icons : "color";
        _defaultSort = Text("defaultSort", _defaultSort);
        _showHidden = Flag("hidden", false);
        _confirmDelete = Flag("confirmDelete", false);
        _foldersFirst = Flag("foldersFirst", true);
        _typingFilters = Flag("typingFilters", true);
        _autoSizes = Flag("autoSizes", true);
        _checkUpdates = Flag("checkUpdates", true);
        (_showGit, _dimIgnored) = (Flag("git", true), Flag("gitDim", true));
        GridLeft.ShowsAttributes = GridRight.ShowsAttributes = Flag("attributes", true);
        (EditorOptions.ShowsNumbers, EditorOptions.ShowsColors) = (Flag("editorNumbers", true), Flag("editorColors", true));
        (EditorOptions.Wraps, EditorOptions.ShowsMarks) = (Flag("editorWrap", false), Flag("editorMarks", false));
        EditorOptions.TextSize = Number("editorSize", 13, 8, 36);
        (GitOptions.Widths, GitOptions.FoldedGroups) = (Text("gitWidths", ""), Text("gitFolded", ""));
        GitOptions.SideBySide = Text("gitSideBySide", "") switch { "1" => true, "0" => false, _ => null };
        _sidebarVisible = Flag("sidebar", true);
        _showPreviewPane = Flag("preview", false);
        _showCommandLine = Flag("commandLine", true);
        _showKeyBar = Flag("keyBar", true);
        _showToolbar = Flag("toolbar", true);
        TransferService.SpeedLimitMbps = Number("speedLimit", 0, 0, 10_000);
        GridLeft.FontSize = GridRight.FontSize = Number("fontSize", 12, 9, 24);
        GridLeft.TipDelay = GridRight.TipDelay = TimeSpan.FromMilliseconds(Number("tooltipDelay", 1800, 100, 10_000));

        var widths = Text("columns", "").Split(',');
        for (int i = 1; i < GridLeft.Columns.Count && i < widths.Length; i++)
            if (double.TryParse(widths[i], NumberStyles.Float, CultureInfo.InvariantCulture, out double w) && w >= 36 && w <= 400)
                GridLeft.Columns[i].Width = GridRight.Columns[i].Width = w;

        _hiddenButtons.UnionWith(Text("hiddenButtons", "").Split(','));
        ShowToolbarButtons();

        // Folders are not checked here: a disk that is away must not delay the start
        foreach (var (key, tabs) in new[] { ("left", _leftTabs), ("right", _rightTabs) })
        {
            var paths = Text(key + "Tabs", Text(key, "")).Split(new[] { '|' }, StringSplitOptions.RemoveEmptyEntries);
            if (paths.Length == 0) continue;
            tabs.Clear();
            tabs.AddRange(paths.Select(p => new PanelTabState { Path = p }));
            int index = (int)Number(key + "Tab", 0, 0, paths.Length - 1);
            if (key == "left") _leftTabIdx = index; else _rightTabIdx = index;
        }

        double width = Number("width", 0, 700, 20_000), height = Number("height", 0, 400, 20_000);
        double x = Number("x", double.NaN, -20_000, 20_000), y = Number("y", double.NaN, -20_000, 20_000);
        // Only when the title bar would be on a screen that is still connected
        if (width > 0 && height > 0 && x + width > SystemParameters.VirtualScreenLeft + 100 && x < SystemParameters.VirtualScreenLeft + SystemParameters.VirtualScreenWidth - 100
            && y >= SystemParameters.VirtualScreenTop - 5 && y < SystemParameters.VirtualScreenTop + SystemParameters.VirtualScreenHeight - 60)
        {
            WindowStartupLocation = WindowStartupLocation.Manual;
            (Left, Top, Width, Height) = (x, y, width, height);
        }
        if (Flag("maximized", false)) WindowState = WindowState.Maximized;
    }

    private static readonly object PreferencesLock = new();
    private static long _preferencesQueued, _preferencesWritten;

    /// <param name="wait">Write before returning, for when the program is about to exit.</param>
    private void SavePreferences(bool wait = false)
    {
        static string Flag(bool on) => on ? "1" : "0";
        static string Number(double d) => d.ToString("0.###", CultureInfo.InvariantCulture);
        var lines = new List<string>
        {
            $"lang={CurrentCode}", $"theme={(ThemeService.IsDark ? "dark" : "light")}", $"theme2={ThemeService.Current}", $"toolbarIcons={_toolbarIconStyle}", $"defaultSort={_defaultSort}",
            $"hidden={Flag(_showHidden)}", $"confirmDelete={Flag(_confirmDelete)}", $"foldersFirst={Flag(_foldersFirst)}", $"typingFilters={Flag(_typingFilters)}",
            $"autoSizes={Flag(_autoSizes)}", $"checkUpdates={Flag(_checkUpdates)}", $"git={Flag(_showGit)}", $"gitDim={Flag(_dimIgnored)}", $"attributes={Flag(GridLeft.ShowsAttributes)}", $"sidebar={Flag(_sidebarVisible)}", $"preview={Flag(_showPreviewPane)}",
            $"commandLine={Flag(_showCommandLine)}", $"keyBar={Flag(_showKeyBar)}", $"toolbar={Flag(_showToolbar)}",
            $"speedLimit={Number(TransferService.SpeedLimitMbps)}", $"fontSize={Number(GridLeft.FontSize)}", $"tooltipDelay={Number(GridLeft.TipDelay.TotalMilliseconds)}",
            $"editorNumbers={Flag(EditorOptions.ShowsNumbers)}", $"editorColors={Flag(EditorOptions.ShowsColors)}", $"editorWrap={Flag(EditorOptions.Wraps)}", $"editorMarks={Flag(EditorOptions.ShowsMarks)}", $"editorSize={Number(EditorOptions.TextSize)}",
            $"gitWidths={GitOptions.Widths}", $"gitFolded={GitOptions.FoldedGroups}", $"gitSideBySide={(GitOptions.SideBySide is { } sides ? Flag(sides) : "")}",
            "columns=" + string.Join(",", GridLeft.Columns.Select(c => Number(c.Width))),
            "hiddenButtons=" + string.Join(",", ToolbarButtons.Select(b => b.Id).Where(_hiddenButtons.Contains))
        };
        foreach (var (key, tabs, index) in new[] { ("left", _leftTabs, _leftTabIdx), ("right", _rightTabs, _rightTabIdx) })
        {
            // Servers need a password, so their tabs are not opened again
            var local = tabs.Where(t => !t.IsRemote).ToList();
            if (local.Count == 0) continue;
            int now = Math.Max(0, local.IndexOf(tabs[index]));
            lines.Add($"{key}={local[now].Path}");
            lines.Add($"{key}Tabs={string.Join("|", local.Select(t => t.Path))}");
            lines.Add($"{key}Tab={now}");
        }
        if (IsLoaded && !RestoreBounds.IsEmpty && !_fullScreen)
        {
            var r = RestoreBounds;
            lines.AddRange(new[] { $"x={Number(r.X)}", $"y={Number(r.Y)}", $"width={Number(r.Width)}", $"height={Number(r.Height)}", $"maximized={Flag(WindowState == WindowState.Maximized)}" });
        }

        long number = System.Threading.Interlocked.Increment(ref _preferencesQueued);
        void Write()
        {
            lock (PreferencesLock)
            {
                if (number < _preferencesWritten) return; // a newer state is already on disk
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
                    File.WriteAllLines(SettingsPath, lines, new UTF8Encoding(false));
                    _preferencesWritten = number;
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            }
        }
        if (wait) Write(); else _ = Task.Run(Write);
    }
}
