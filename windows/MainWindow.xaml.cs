using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Navigation;
using System.Windows.Threading;
using UndoAction = MarGibFiles.Services.UndoAction;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using Brush = System.Windows.Media.Brush;
using Button = System.Windows.Controls.Button;
using Color = System.Windows.Media.Color;
using ContextMenu = System.Windows.Controls.ContextMenu;
using DataFormats = System.Windows.DataFormats;
using DataObject = System.Windows.DataObject;
using DragDropEffects = System.Windows.DragDropEffects;
using DragEventArgs = System.Windows.DragEventArgs;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using MenuItem = System.Windows.Controls.MenuItem;
using MessageBox = System.Windows.MessageBox;
using MouseButtonEventArgs = System.Windows.Input.MouseButtonEventArgs;
using Point = System.Windows.Point;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles;

public partial class MainWindow : Window
{
    private bool _leftActive = true;
    private bool _showHidden;
    private bool _showPreviewPane;
    private bool _confirmDelete = true;
    private int _tooltipDelayMs = 1800;
    private double _listFontSize = 12;
    private string _defaultSort = "date_desc";
    private string _leftSortMember = "Modified";
    private System.ComponentModel.ListSortDirection _leftSortDir = System.ComponentModel.ListSortDirection.Descending;
    private string _leftSortedPath = "";
    private string _rightSortMember = "Modified";
    private System.ComponentModel.ListSortDirection _rightSortDir = System.ComponentModel.ListSortDirection.Descending;
    private string _rightSortedPath = "";

    private readonly List<PanelTabState> _leftTabs = new();
    private int _leftTabIdx;
    private readonly List<PanelTabState> _rightTabs = new();
    private int _rightTabIdx;

    private List<FileEntryItem> _leftItems = new();
    private List<FileEntryItem> _rightItems = new();
    private System.Threading.CancellationTokenSource? _leftSizeCts;
    private System.Threading.CancellationTokenSource? _rightSizeCts;

    private readonly DispatcherTimer _toastTimer = new() { Interval = TimeSpan.FromSeconds(3.0) };
    private readonly DispatcherTimer _autoSyncTimer = new() { Interval = TimeSpan.FromSeconds(60) };
    private bool _autoSyncEnabled;

    private static string SettingsPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "settings.ini");

    public MainWindow()
    {
        InitializeComponent();

        _toastTimer.Tick += (_, _) => { _toastTimer.Stop(); ToastBorder.Visibility = Visibility.Collapsed; };
        _autoSyncTimer.Tick += async (_, _) =>
        {
            if (!_leftTabs[_leftTabIdx].IsRemote && !_rightTabs[_rightTabIdx].IsRemote)
            {
                using var work = FileWorkGate.TryEnter();
                if (work == null) return;
                int n = PowerFeaturesService.ShowSyncDialog(this, _leftTabs[_leftTabIdx].Path, _rightTabs[_rightTabIdx].Path);
                if (n > 0) { await RefreshPanelAsync(true); await RefreshPanelAsync(false); }
            }
        };
        ListTransfers.ItemsSource = TransferService.Jobs;

        CmbLanguage.ItemsSource = LocalizationService.SupportedLanguages;
        CmbLanguage.SelectedValuePath = "Code";
        CmbLanguage.SelectedValue = LocalizationService.CurrentCode;
        LocalizationService.LanguageChanged += () => Dispatcher.Invoke(ApplyLanguage);

        string user = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string defLeft = Path.Combine(user, "Downloads");
        string defRight = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        _leftTabs.Add(new PanelTabState { Path = Directory.Exists(defLeft) ? defLeft : user });
        _rightTabs.Add(new PanelTabState { Path = Directory.Exists(defRight) ? defRight : user });

        foreach (var g in new[] { GridLeft, GridRight })
        {
            g.TipProvider = it => FileSystemService.BuildHoverTooltip(it, LocalizationService.CurrentCode == "pl");
            g.TextInput += Grid_TextInput;
        }

        ThemeService.Changed += OnThemeChanged;
        LoadPreferences();
        ApplyLanguage();
        ApplyToolbarIconStyle(_toolbarIconStyle);

        WindowChromeHelper.AttachWorkAreaFix(this);
        WindowChromeHelper.AttachDeviceChangeHook(this, () => _ = RefreshDrivesAsync(notify: true));
        Closing += (_, e) =>
        {
            // The old version must stay alive until the new one works, so that it can bring itself back
            if (_updateStage == UpdateStage.Starting) e.Cancel = true;
            else if (_updateStage != UpdateStage.Done) SavePreferences(wait: true);
        };
        StateChanged += (_, _) =>
        {
            RootFrame.Margin = new Thickness(0);
            BtnWinMax.Content = WindowState == WindowState.Maximized ? "❐" : "☐";
        };

        ContentRendered += (_, _) =>
        {
            Cursor = System.Windows.Input.Cursors.Arrow;
            Activate();
            // Idle means that the window is drawn and the first pass of start-up code went through
            Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(UpdateService.ConfirmStarted));
        };

        Loaded += async (_, _) =>
        {
            Cursor = System.Windows.Input.Cursors.Arrow;
            await Task.WhenAll(
                RefreshPanelAsync(isLeft: true, focusGrid: false),
                RefreshPanelAsync(isLeft: false, focusGrid: false));
            _leftActive = true;
            UpdateActiveBorder();
            GridLeft.SelectedIndex = 0;
            FocusGridRow(GridLeft);

            _ = RefreshDrivesAsync();

            // Silent non-blocking update check on startup
            _ = CheckUpdatesSilentlyAsync();

            var args = Environment.GetCommandLineArgs();
            int capIdx = Array.IndexOf(args, "--capture-screenshots");
            if (capIdx >= 0 && capIdx + 1 < args.Length)
                await CaptureScreenshotsAsync(args[capIdx + 1]);
        };
    }

    private PanelTabState ActiveTab => _leftActive ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
    private PanelTabState OppositeTab => _leftActive ? _rightTabs[_rightTabIdx] : _leftTabs[_leftTabIdx];
    private FileListView ActiveGrid => _leftActive ? GridLeft : GridRight;
    private List<FileEntryItem> ActiveItems => _leftActive ? _leftItems : _rightItems;

    private static List<FileEntryItem> GetSelectedItems(FileListView grid) =>
        grid.SelectedItems.Where(x => !x.IsParentEntry).ToList();

    private void ShowToast(string msg)
    {
        TxtToast.Text = msg;
        ToastBorder.Visibility = Visibility.Visible;
        _toastTimer.Stop();
        _toastTimer.Start();
    }

    /// <summary>Registers a file operation, or says why it cannot start while an update is being installed.</summary>
    private IDisposable? BeginFileWork()
    {
        var work = FileWorkGate.TryEnter();
        if (work == null) ShowToast(FileWorkGate.BlockedMessage);
        return work;
    }

    private void UpdateActiveBorder()
    {
        LeftPanelBorder.SetResourceReference(Border.BorderBrushProperty, _leftActive ? "AccentBlue" : "BorderSubtle");
        RightPanelBorder.SetResourceReference(Border.BorderBrushProperty, _leftActive ? "BorderSubtle" : "AccentBlue");
        GridLeft.IsActivePanel = _leftActive;
        GridRight.IsActivePanel = !_leftActive;
        MarkSidebar();
    }

    private void RenderBreadcrumbs(bool isLeft)
    {
        var panel = isLeft ? LeftBreadcrumbs : RightBreadcrumbs;
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        string shown = tab.IsRemote ? $"{tab.RemoteSite!.Protocol.ToLowerInvariant()}://{tab.RemoteSite.Host}{tab.Path}" : tab.Path;
        if (panel.Tag as string == shown) return;
        panel.Tag = shown;
        panel.Children.Clear();

        var parts = PathParts(tab);
        var style = (Style)FindResource("CrumbButton");
        var more = new Button { Content = "…", Style = style, ToolTip = tab.Path };
        more.Click += (_, _) =>
        {
            // Every part takes two places, itself and the arrow after it
            var menu = new ContextMenu { PlacementTarget = more, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
            foreach (var (label, target) in parts.Take((panel.HiddenCount + 1) / 2)) AddMenuItem(menu, label, () => NavigateAsync(isLeft, target, tab.RemoteSite, tab.SessionPassword));
            menu.IsOpen = true;
        };
        panel.Children.Add(more);
        for (int i = 0; i < parts.Count; i++)
        {
            var (label, target) = parts[i];
            var b = new Button { Content = label, Style = style };
            if (i == parts.Count - 1)
            {
                b.FontWeight = FontWeights.SemiBold;
                b.SetResourceReference(ForegroundProperty, "TextPrimary");
            }
            b.Click += async (_, _) => await NavigateAsync(isLeft, target, tab.RemoteSite, tab.SessionPassword);
            panel.Children.Add(b);
            if (i == parts.Count - 1) break;
            var arrow = new TextBlock { Text = "›", FontSize = 13, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(1, 0, 1, 2) };
            arrow.SetResourceReference(TextBlock.ForegroundProperty, "TextMuted");
            panel.Children.Add(arrow);
        }
    }

    private static List<(string Label, string Target)> PathParts(PanelTabState tab)
    {
        var result = new List<(string, string)>();
        if (tab.IsRemote)
        {
            result.Add((tab.RemoteSite!.Host, "/"));
            string at = "";
            foreach (string part in tab.Path.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries)) result.Add((part, at += "/" + part));
            return result;
        }
        string root = Path.GetPathRoot(tab.Path) ?? "";
        if (root.Length == 0) return result;
        result.Add((root.TrimEnd('\\'), root));
        string running = root;
        foreach (string part in tab.Path.Substring(root.Length).Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries))
            result.Add((part, running = Path.Combine(running, part)));
        return result;
    }

    private static void AddMenuItem(ItemsControl menu, string text, Func<Task> action, string gesture = "")
    {
        // A single underscore in a name would become an access key
        var mi = new MenuItem { Header = text.Replace("_", "__"), InputGestureText = gesture };
        mi.Click += async (_, _) => await action();
        menu.Items.Add(mi);
    }

    private void RenderTabs(bool isLeft)
    {
        var bar = isLeft ? LeftTabsBar : RightTabsBar;
        var tabs = isLeft ? _leftTabs : _rightTabs;
        int idx = isLeft ? _leftTabIdx : _rightTabIdx;
        bar.Visibility = tabs.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        string shown = string.Join("|", tabs.Select(x => x.Title)) + "|" + idx;
        if (bar.Tag as string == shown) return;
        bar.Tag = shown;
        bar.Children.Clear();
        if (tabs.Count < 2) return;

        for (int i = 0; i < tabs.Count; i++)
        {
            int cap = i;
            var btn = new Button
            {
                Content = new TextBlock { Text = tabs[i].Title, MaxWidth = 170, TextTrimming = TextTrimming.CharacterEllipsis },
                Style = (Style)FindResource(i == idx ? "PrimaryButton" : "DriveChipButton"),
                Padding = new Thickness(10, 3, 10, 3),
                FontSize = 11.5,
                Margin = new Thickness(0, 0, 4, 2),
                Focusable = false,
                ToolTip = tabs[i].Path
            };
            btn.Click += async (_, _) =>
            {
                if (isLeft) _leftTabIdx = cap; else _rightTabIdx = cap;
                await RefreshPanelAsync(isLeft, focusGrid: true);
            };
            btn.MouseUp += async (_, e) =>
            {
                if (e.ChangedButton is MouseButton.Middle or MouseButton.Right) await CloseTabAsync(isLeft, cap);
            };
            bar.Children.Add(btn);
        }
    }

    private async Task CloseTabAsync(bool isLeft, int index)
    {
        var tabs = isLeft ? _leftTabs : _rightTabs;
        if (tabs.Count < 2 || index >= tabs.Count) return;
        tabs.RemoveAt(index);
        int current = isLeft ? _leftTabIdx : _rightTabIdx;
        if (index < current || current >= tabs.Count) current--;
        if (isLeft) _leftTabIdx = current; else _rightTabIdx = current;
        await RefreshPanelAsync(isLeft);
    }

    private async Task NavigateAsync(bool isLeft, string path, RemoteSite? remote = null, string? password = null, bool recordHistory = true)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (recordHistory && !tab.IsRemote && remote == null && !string.Equals(tab.Path, path, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(tab.Path))
        {
            tab.BackStack.Push(tab.Path);
            tab.ForwardStack.Clear();
        }
        tab.Path = path;
        tab.RemoteSite = remote;
        tab.SessionPassword = password;
        if (remote == null) _ = Task.Run(() => { try { if (Directory.Exists(path)) SavePreferences(); } catch { } });
        await RefreshPanelAsync(isLeft);
    }

    private int _leftLoad, _rightLoad;

    private async Task RefreshPanelAsync(bool isLeft, bool focusGrid = false, string? selectName = null, int? selectIndex = null)
    {
        (isLeft ? _leftSizeCts : _rightSizeCts)?.Cancel();
        int load = isLeft ? ++_leftLoad : ++_rightLoad;

        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        var grid = isLeft ? GridLeft : GridRight;
        string place = tab.IsRemote ? $"{tab.RemoteSite!.Host}:{tab.Path}" : tab.Path;
        bool isNewFolder = !place.Equals(isLeft ? _leftSortedPath : _rightSortedPath, StringComparison.OrdinalIgnoreCase);
        var (member, dir) = isNewFolder ? ParseSortPreset(_defaultSort) : isLeft ? (_leftSortMember, _leftSortDir) : (_rightSortMember, _rightSortDir);
        var kept = isNewFolder ? null : new HashSet<string>(grid.SelectedItems.Select(x => x.Name), StringComparer.OrdinalIgnoreCase);

        List<FileEntryItem> items;
        string message = "";
        if (tab.IsRemote)
        {
            try { items = await RemoteClientService.ListFtpAsync(tab.RemoteSite!, tab.Path, tab.SessionPassword); }
            catch (Exception ex) { message = ex.Message; items = new(); }
            items.Sort(Order(member, dir));
        }
        else
        {
            var (list, error) = await FileSystemService.ListDirectoryAsync(tab.Path, _showHidden, Order(member, dir));
            items = list;
            message = error ?? "";
        }

        // Something newer was opened in this panel while the folder was being read
        if (load != (isLeft ? _leftLoad : _rightLoad)) return;

        if (isLeft) { _leftItems = items; _leftSortMember = member; _leftSortDir = dir; _leftSortedPath = place; }
        else { _rightItems = items; _rightSortMember = member; _rightSortDir = dir; _rightSortedPath = place; }
        RenderTabs(isLeft);
        RenderBreadcrumbs(isLeft);
        UpdateNavButtons(isLeft, tab);
        MarkSidebar();
        grid.SetSort(member, dir == System.ComponentModel.ListSortDirection.Descending);

        if (message.Length == 0 && !items.Any(x => !x.IsParentEntry))
            message = UiStrings.Pick("This folder is empty.", "Ten folder jest pusty.", "Dieser Ordner ist leer.", "Ce dossier est vide.", "Questa cartella è vuota.", "Esta carpeta está vacía.", "Deze map is leeg.", "Esta pasta está vazia.", "Tato složka je prázdná.", "Ця папка порожня.");
        if (isNewFolder) ClearFilter(isLeft);
        ShowItems(isLeft, isNewFolder, message);

        if (grid.Items.Count > 0)
        {
            int target = -1;
            if (!string.IsNullOrEmpty(selectName))
                for (int i = 0; i < grid.Items.Count && target < 0; i++)
                    if (grid.Items[i].Name.Equals(selectName, StringComparison.OrdinalIgnoreCase)) target = i;
            if (target < 0 && kept is { Count: > 1 } && selectName == null && selectIndex == null)
                grid.SetSelection(grid.Items.Where(x => kept.Contains(x.Name)));
            else if (target < 0 && kept is { Count: 1 } && selectIndex == null)
                for (int i = 0; i < grid.Items.Count && target < 0; i++)
                    if (kept.Contains(grid.Items[i].Name)) target = i;
            if (target >= 0) grid.SelectedIndex = target;
            else if (grid.SelectedItems.Count == 0) grid.SelectedIndex = selectIndex ?? 0;
        }
        UpdatePanelFooter(isLeft);
        if (focusGrid) FocusGridRow(grid);
        if (!tab.IsRemote) CountFolderSizes(isLeft, tab.Path, items);
    }

    /// <summary>Counts folder sizes in the background, only on fast disks in this computer.</summary>
    private void CountFolderSizes(bool isLeft, string path, List<FileEntryItem> items)
    {
        if (!items.Any(x => x.IsDirectory && !x.IsParentEntry && x.SizeBytes == 0)) return;
        var cts = new System.Threading.CancellationTokenSource();
        if (isLeft) _leftSizeCts = cts; else _rightSizeCts = cts;
        var ct = cts.Token;
        _ = Task.Run(async () =>
        {
            await Task.Delay(250); // passing quickly through folders starts no counting
            if (ct.IsCancellationRequested || !FileSystemService.IsFastLocalDrive(path)) return;
            await FileSystemService.CalculateFolderSizesAsync(items, ct, () => Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() =>
            {
                if (ct.IsCancellationRequested) return;
                if ((isLeft ? _leftSortMember : _rightSortMember) == "SizeBytes") SortPanel(isLeft);
                else (isLeft ? GridLeft : GridRight).Refresh();
                UpdatePanelFooter(isLeft);
            })));
        });
    }

    private void UpdateNavButtons(bool isLeft, PanelTabState tab)
    {
        (isLeft ? BtnLeftBack : BtnRightBack).IsEnabled = tab.BackStack.Count > 0;
        (isLeft ? BtnLeftForward : BtnRightForward).IsEnabled = tab.ForwardStack.Count > 0;
        (isLeft ? BtnLeftUp : BtnRightUp).IsEnabled = tab.IsRemote ? tab.Path.Trim('/').Length > 0 : Path.GetPathRoot(tab.Path) != tab.Path;
        var star = isLeft ? LeftStarIcon : RightStarIcon;
        bool marked = !tab.IsRemote && PowerFeaturesService.LoadBookmarks().Contains(tab.Path, StringComparer.OrdinalIgnoreCase);
        if (marked) star.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, "AccentBlue"); else star.ClearValue(System.Windows.Shapes.Shape.FillProperty);
    }

    private void FocusGridRow(FileListView grid)
    {
        if (grid.SelectedItems.Count == 0) grid.SelectedIndex = Math.Max(0, grid.SelectedIndex);
        grid.ScrollToRow(grid.SelectedIndex);
        grid.Focus();
    }

    private static (string Member, System.ComponentModel.ListSortDirection Dir) ParseSortPreset(string preset) => preset switch
    {
        "date_asc" => ("Modified", System.ComponentModel.ListSortDirection.Ascending),
        "name_asc" => ("Name", System.ComponentModel.ListSortDirection.Ascending),
        "size_desc" => ("SizeBytes", System.ComponentModel.ListSortDirection.Descending),
        "ext_asc" => ("Extension", System.ComponentModel.ListSortDirection.Ascending),
        _ => ("Modified", System.ComponentModel.ListSortDirection.Descending)
    };

    /// <summary>The order of rows. It is prepared once per sorting, so comparing two rows does no extra work.</summary>
    private static Comparison<FileEntryItem> Order(string member, System.ComponentModel.ListSortDirection dir)
    {
        int sign = dir == System.ComponentModel.ListSortDirection.Descending ? -1 : 1;
        var names = ProToolsService.NaturalSortComparer.Instance;
        Comparison<FileEntryItem> by = member switch
        {
            "SizeBytes" => (a, b) => a.SizeBytes.CompareTo(b.SizeBytes),
            "Modified" => (a, b) => a.Modified.CompareTo(b.Modified),
            "Extension" => (a, b) => string.CompareOrdinal(a.Extension, b.Extension),
            "FileKind" => (a, b) => string.CompareOrdinal(a.FileKind, b.FileKind),
            "AttributesText" => (a, b) => string.CompareOrdinal(a.AttributesText, b.AttributesText),
            _ => (_, _) => 0
        };
        bool foldersFirst = member is "Name" or "Extension";
        int nameSign = member == "Name" ? sign : 1;
        return (a, b) =>
        {
            if (a.IsParentEntry != b.IsParentEntry) return a.IsParentEntry ? -1 : 1;
            if (foldersFirst && a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
            int c = by(a, b);
            return c != 0 ? c * sign : names.Compare(a.Name, b.Name) * nameSign;
        };
    }

    private void SortPanel(bool isLeft)
    {
        var sorted = new List<FileEntryItem>(isLeft ? _leftItems : _rightItems);
        sorted.Sort(isLeft ? Order(_leftSortMember, _leftSortDir) : Order(_rightSortMember, _rightSortDir));
        if (isLeft) _leftItems = sorted; else _rightItems = sorted;
        (isLeft ? GridLeft : GridRight).SetSort(isLeft ? _leftSortMember : _rightSortMember, (isLeft ? _leftSortDir : _rightSortDir) == System.ComponentModel.ListSortDirection.Descending);
        ApplyFilter(isLeft);
    }

    private void GridLeft_SortRequested(object? sender, string member) => SortBy(true, member);
    private void GridRight_SortRequested(object? sender, string member) => SortBy(false, member);

    private void SortBy(bool isLeft, string member)
    {
        const System.ComponentModel.ListSortDirection up = System.ComponentModel.ListSortDirection.Ascending, down = System.ComponentModel.ListSortDirection.Descending;
        // The first click shows what people usually look for: the newest and the biggest
        var first = member is "Modified" or "SizeBytes" ? down : up;
        var (old, oldDir) = isLeft ? (_leftSortMember, _leftSortDir) : (_rightSortMember, _rightSortDir);
        var dir = old == member ? (oldDir == up ? down : up) : first;
        if (isLeft) { _leftSortMember = member; _leftSortDir = dir; } else { _rightSortMember = member; _rightSortDir = dir; }
        SortPanel(isLeft);
        var grid = isLeft ? GridLeft : GridRight;
        grid.ScrollToRow(grid.SelectedIndex);
    }

    private void ApplyFilter(bool isLeft) => ShowItems(isLeft, isNewFolder: false, "");

    private void ShowItems(bool isLeft, bool isNewFolder, string message)
    {
        var src = isLeft ? _leftItems : _rightItems;
        string q = (isLeft ? TxtLeftFilter : TxtRightFilter).Text.Trim();
        var shown = src;
        if (q.Length > 0)
        {
            bool pattern = q.IndexOfAny(new[] { '*', '?', '>', '<' }) >= 0;
            shown = src.FindAll(x => x.IsParentEntry || (pattern ? ProToolsService.MatchesPattern(x, q) : x.Name.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0));
            if (shown.Count == 0 || (shown.Count == 1 && shown[0].IsParentEntry))
                message = UiStrings.Pick("Nothing matches the filter.", "Nic nie pasuje do filtra.", "Nichts entspricht dem Filter.", "Rien ne correspond au filtre.", "Nessun elemento corrisponde al filtro.", "Nada coincide con el filtro.", "Niets komt overeen met het filter.", "Nada corresponde ao filtro.", "Filtru nic neodpovídá.", "Ніщо не відповідає фільтру.");
        }
        (isLeft ? GridLeft : GridRight).SetItems(shown, isNewFolder, message);
    }

    private void UpdatePanelFooter(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        var items = isLeft ? _leftItems : _rightItems;
        var grid = isLeft ? GridLeft : GridRight;
        var txtStatus = isLeft ? TxtLeftStatus : TxtRightStatus;
        var txtFree = isLeft ? TxtLeftFree : TxtRightFree;
        bool pl = LocalizationService.CurrentCode == "pl";

        int realCount = 0;
        long totalBytes = 0;
        for (int i = 0; i < items.Count; i++)
        {
            var it = items[i];
            if (!it.IsParentEntry) { realCount++; totalBytes += it.SizeBytes; }
        }
        int selCount = 0;
        long selBytes = 0;
        foreach (var obj in grid.SelectedItems)
        {
            if (!obj.IsParentEntry) { selCount++; selBytes += obj.SizeBytes; }
        }

        txtStatus.Text = selCount > 0
            ? (pl ? $"Zazn.: {selCount}/{realCount} ({FileEntryItem.FormatBytes(selBytes)})  •  Razem: {FileEntryItem.FormatBytes(totalBytes)}"
                  : $"Sel: {selCount}/{realCount} ({FileEntryItem.FormatBytes(selBytes)})  •  Total: {FileEntryItem.FormatBytes(totalBytes)}")
            : (totalBytes > 0
                ? (pl ? $"{realCount} elem.  •  Razem: {FileEntryItem.FormatBytes(totalBytes)}" : $"{realCount} items  •  Total: {FileEntryItem.FormatBytes(totalBytes)}")
                : (pl ? $"{realCount} elem." : $"{realCount} items"));
        if (tab.IsRemote) txtFree.Text = tab.RemoteSite!.Protocol;
        else
        {
            string p = tab.Path;
            _ = Task.Run(() => FileSystemService.GetDriveFreeText(p)).ContinueWith(t =>
            {
                if (t.Status == TaskStatus.RanToCompletion)
                    Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() => txtFree.Text = t.Result));
            });
        }
    }

    private void UpdateInlinePreview(FileEntryItem? item)
    {
        if (!_showPreviewPane || item == null || item.IsParentEntry || item.IsRemote)
        {
            ImgLivePreview.Visibility = Visibility.Collapsed;
            TxtLivePreview.Visibility = Visibility.Collapsed;
            return;
        }
        TxtPreviewTitle.Text = item.Name;
        TxtPreviewMeta.Text = $"{item.SizeDisplay} • {item.ModifiedDisplay}\n{item.FullPath}";

        string ext = item.Extension.ToLowerInvariant();
        if (!item.IsDirectory && (ext is "jpg" or "jpeg" or "png" or "bmp" or "gif" or "ico" or "tif" or "tiff"))
        {
            try
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.UriSource = new Uri(item.FullPath);
                bmp.DecodePixelWidth = 360;
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.EndInit();
                ImgLivePreview.Source = bmp;
                ImgLivePreview.Visibility = Visibility.Visible;
                TxtLivePreview.Visibility = Visibility.Collapsed;
                return;
            }
            catch { }
        }
        if (!item.IsDirectory && (ext is "txt" or "md" or "csv" or "json" or "xml" or "log" or "ini" or "cs" or "py" or "js" or "ts" or "html" or "css" or "bat" or "ps1" or "yml"))
        {
            try
            {
                string s = File.ReadAllText(item.FullPath, Encoding.UTF8);
                TxtLivePreview.Text = s.Length > 4000 ? s.Substring(0, 4000) + "\n..." : s;
                TxtLivePreview.Visibility = Visibility.Visible;
                ImgLivePreview.Visibility = Visibility.Collapsed;
                return;
            }
            catch { }
        }
        ImgLivePreview.Visibility = Visibility.Collapsed;
        TxtLivePreview.Text = item.IsDirectory ? (LocalizationService.CurrentCode == "pl" ? "Folder — naciśnij Spację, aby podejrzeć zawartość." : "Folder — press Space to inspect contents.") : (LocalizationService.CurrentCode == "pl" ? "Naciśnij Spację, aby otworzyć Quick Look." : "Press Space for Quick Look.");
        TxtLivePreview.Visibility = Visibility.Visible;
    }

    // DRAG & DROP (Left <-> Right AND from Windows Explorer)
    private void Grid_DragStarted(object? sender, EventArgs e)
    {
        if (sender is not FileListView grid) return;
        var paths = GetSelectedItems(grid).Where(i => !i.IsRemote).Select(i => i.FullPath).ToArray();
        if (paths.Length > 0) DragDrop.DoDragDrop(grid, new DataObject(DataFormats.FileDrop, paths), DragDropEffects.Copy | DragDropEffects.Move);
    }

    private async void Grid_ItemMiddleClicked(object? sender, FileEntryItem item)
    {
        if (!item.IsDirectory || item.IsRemote) return;
        bool isLeft = ReferenceEquals(sender, GridLeft);
        (isLeft ? _leftTabs : _rightTabs).Add(new PanelTabState { Path = item.FullPath });
        if (isLeft) _leftTabIdx = _leftTabs.Count - 1; else _rightTabIdx = _rightTabs.Count - 1;
        await RefreshPanelAsync(isLeft, focusGrid: true);
    }

    private void Grid_ColumnsResized(object? sender, EventArgs e)
    {
        if (sender is not FileListView from) return;
        var to = ReferenceEquals(from, GridLeft) ? GridRight : GridLeft;
        for (int i = 1; i < from.Columns.Count; i++) to.Columns[i].Width = from.Columns[i].Width;
        to.Refresh();
        SavePreferences();
    }

    private void Grid_DragOver(object sender, DragEventArgs e)
    {
        if (e.Data.GetDataPresent(DataFormats.FileDrop))
            e.Effects = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? DragDropEffects.Move : DragDropEffects.Copy;
        else e.Effects = DragDropEffects.None;
        e.Handled = true;
    }

    private async void GridLeft_Drop(object sender, DragEventArgs e) => await HandleDropAsync(true, e);
    private async void GridRight_Drop(object sender, DragEventArgs e) => await HandleDropAsync(false, e);

    private async Task HandleDropAsync(bool toLeft, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
        if (e.Data.GetData(DataFormats.FileDrop) is not string[] paths || paths.Length == 0) return;
        var destTab = toLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (destTab.IsRemote) { ShowToast("Drop onto local panel."); return; }

        bool isMove = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift);
        var entries = paths.Where(p => File.Exists(p) || Directory.Exists(p)).Select(p =>
        {
            bool isDir = Directory.Exists(p);
            return new FileEntryItem { Name = Path.GetFileName(p), FullPath = p, IsDirectory = isDir, SizeBytes = isDir ? 0 : new FileInfo(p).Length };
        }).ToList();

        using var work = BeginFileWork();
        if (work == null) return;
        QueueBorder.Visibility = Visibility.Visible;
        await TransferService.RunLocalCopyOrMoveAsync(
            entries, destTab.Path, isMove,
            job => Dispatcher.Invoke(() => TransferService.Jobs.Insert(0, job)),
            () => Dispatcher.Invoke(async () => { await RefreshPanelAsync(true); await RefreshPanelAsync(false); }));
    }

    // EVENTS
    private void LeftPanel_MouseDown(object sender, MouseButtonEventArgs e) { _leftActive = true; UpdateActiveBorder(); }
    private void RightPanel_MouseDown(object sender, MouseButtonEventArgs e) { _leftActive = false; UpdateActiveBorder(); }
    private void GridLeft_GotFocus(object sender, RoutedEventArgs e) { _leftActive = true; UpdateActiveBorder(); }
    private void GridRight_GotFocus(object sender, RoutedEventArgs e) { _leftActive = false; UpdateActiveBorder(); }
    private void GridLeft_SelectionChanged(object? sender, EventArgs e) { UpdatePanelFooter(true); if (_leftActive) UpdateInlinePreview(GridLeft.SelectedItem); }
    private void GridRight_SelectionChanged(object? sender, EventArgs e) { UpdatePanelFooter(false); if (!_leftActive) UpdateInlinePreview(GridRight.SelectedItem); }
    private void TxtLeftFilter_TextChanged(object sender, TextChangedEventArgs e) => ApplyFilter(true);
    private void TxtRightFilter_TextChanged(object sender, TextChangedEventArgs e) => ApplyFilter(false);

    private async void BtnLeftAddTab_Click(object sender, RoutedEventArgs e) { _leftTabs.Add(new PanelTabState { Path = _leftTabs[_leftTabIdx].Path }); _leftTabIdx = _leftTabs.Count - 1; await RefreshPanelAsync(true); }
    private async void BtnRightAddTab_Click(object sender, RoutedEventArgs e) { _rightTabs.Add(new PanelTabState { Path = _rightTabs[_rightTabIdx].Path }); _rightTabIdx = _rightTabs.Count - 1; await RefreshPanelAsync(false); }
    private async void BtnLeftRefresh_Click(object sender, RoutedEventArgs e) => await RefreshPanelAsync(true);
    private async void BtnRightRefresh_Click(object sender, RoutedEventArgs e) => await RefreshPanelAsync(false);
    private async void BtnSyncLeftToRight_Click(object sender, RoutedEventArgs e) { if (!_leftTabs[_leftTabIdx].IsRemote) await NavigateAsync(false, _leftTabs[_leftTabIdx].Path); }
    private async void BtnSyncRightToLeft_Click(object sender, RoutedEventArgs e) { if (!_rightTabs[_rightTabIdx].IsRemote) await NavigateAsync(true, _rightTabs[_rightTabIdx].Path); }
    private async void BtnLeftUp_Click(object sender, RoutedEventArgs e) => await GoUpAsync(true);
    private async void BtnRightUp_Click(object sender, RoutedEventArgs e) => await GoUpAsync(false);
    private async void BtnLeftBack_Click(object sender, RoutedEventArgs e) => await GoBackAsync(true);
    private async void BtnRightBack_Click(object sender, RoutedEventArgs e) => await GoBackAsync(false);
    private async void BtnLeftForward_Click(object sender, RoutedEventArgs e) => await GoForwardAsync(true);
    private async void BtnRightForward_Click(object sender, RoutedEventArgs e) => await GoForwardAsync(false);

    private void BtnLeftBookmark_Click(object sender, RoutedEventArgs e) => ShowBookmarksMenu(sender as Button, true);
    private void BtnRightBookmark_Click(object sender, RoutedEventArgs e) => ShowBookmarksMenu(sender as Button, false);

    private void ShowBookmarksMenu(Button? anchor, bool isLeft)
    {
        if (anchor == null) return;
        bool pl = LocalizationService.CurrentCode == "pl";
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        var menu = new ContextMenu();
        var miToggle = new MenuItem { Header = pl ? "★ Dodaj / usuń bieżący folder" : "★ Toggle current folder" };
        miToggle.Click += (_, _) => { if (!tab.IsRemote) { PowerFeaturesService.ToggleBookmark(tab.Path); ShowToast(pl ? "Zaktualizowano zakładki." : "Bookmarks updated."); } };
        menu.Items.Add(miToggle);
        var bms = PowerFeaturesService.LoadBookmarks();
        if (bms.Count > 0) menu.Items.Add(new Separator());
        foreach (var bm in bms)
        {
            var mi = new MenuItem { Header = $"📁 {bm}" };
            mi.Click += async (_, _) => await NavigateAsync(isLeft, bm);
            menu.Items.Add(mi);
        }
        menu.PlacementTarget = anchor;
        menu.IsOpen = true;
    }

    private async Task GoBackAsync(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (tab.BackStack.Count == 0) return;
        tab.ForwardStack.Push(tab.Path);
        await NavigateAsync(isLeft, tab.BackStack.Pop(), recordHistory: false);
    }

    private async Task GoForwardAsync(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (tab.ForwardStack.Count == 0) return;
        tab.BackStack.Push(tab.Path);
        await NavigateAsync(isLeft, tab.ForwardStack.Pop(), recordHistory: false);
    }

    private async Task GoUpAsync(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        string leavingName = Path.GetFileName(tab.Path.TrimEnd('\\', '/'));
        if (tab.IsRemote)
        {
            string trimmed = tab.Path.TrimEnd('/');
            int idx = trimmed.LastIndexOf('/');
            await NavigateAsync(isLeft, idx <= 0 ? "/" : trimmed.Substring(0, idx), tab.RemoteSite, tab.SessionPassword);
            return;
        }
        var p = Directory.GetParent(tab.Path);
        if (p != null)
        {
            tab.BackStack.Push(tab.Path);
            tab.ForwardStack.Clear();
            tab.Path = p.FullName;
            SavePreferences();
            await RefreshPanelAsync(isLeft, focusGrid: true, selectName: leavingName);
        }
    }

    // ── Path, filter and disk of a panel ──

    private void LeftPath_MouseDown(object sender, MouseButtonEventArgs e) => EditPath(true);
    private void RightPath_MouseDown(object sender, MouseButtonEventArgs e) => EditPath(false);
    private void TxtLeftPath_LostFocus(object sender, KeyboardFocusChangedEventArgs e) => ClosePathBox(true);
    private void TxtRightPath_LostFocus(object sender, KeyboardFocusChangedEventArgs e) => ClosePathBox(false);
    private async void TxtLeftPath_KeyDown(object sender, KeyEventArgs e) => await PathKeyAsync(true, e);
    private async void TxtRightPath_KeyDown(object sender, KeyEventArgs e) => await PathKeyAsync(false, e);

    private void EditPath(bool isLeft)
    {
        _leftActive = isLeft;
        UpdateActiveBorder();
        var tab = ActiveTab;
        var box = isLeft ? TxtLeftPath : TxtRightPath;
        box.Text = tab.Path;
        box.Visibility = Visibility.Visible;
        (isLeft ? LeftBreadcrumbs : RightBreadcrumbs).Visibility = Visibility.Hidden;
        box.Focus();
        box.SelectAll();
    }

    private void ClosePathBox(bool isLeft)
    {
        (isLeft ? TxtLeftPath : TxtRightPath).Visibility = Visibility.Collapsed;
        (isLeft ? LeftBreadcrumbs : RightBreadcrumbs).Visibility = Visibility.Visible;
    }

    private async Task PathKeyAsync(bool isLeft, KeyEventArgs e)
    {
        var grid = isLeft ? GridLeft : GridRight;
        if (e.Key == Key.Escape) { e.Handled = true; grid.Focus(); return; }
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        string path = Environment.ExpandEnvironmentVariables((isLeft ? TxtLeftPath : TxtRightPath).Text.Trim().Trim('"'));
        grid.Focus();
        if (path.Length == 0) return;
        if (tab.IsRemote) { await NavigateAsync(isLeft, path, tab.RemoteSite, tab.SessionPassword); return; }
        if (path.Length == 2 && path[1] == ':') path += "\\";
        string? select = null;
        if (File.Exists(path)) { select = Path.GetFileName(path); path = Path.GetDirectoryName(path)!; }
        await NavigateAsync(isLeft, path);
        if (select != null) await RefreshPanelAsync(isLeft, focusGrid: true, selectName: select);
    }

    private void BtnLeftFilter_Click(object sender, RoutedEventArgs e) => ToggleFilter(true);
    private void BtnRightFilter_Click(object sender, RoutedEventArgs e) => ToggleFilter(false);
    private void TxtLeftFilter_LostFocus(object sender, KeyboardFocusChangedEventArgs e) { if (TxtLeftFilter.Text.Length == 0) ClearFilter(true); }
    private void TxtRightFilter_LostFocus(object sender, KeyboardFocusChangedEventArgs e) { if (TxtRightFilter.Text.Length == 0) ClearFilter(false); }

    private void ToggleFilter(bool isLeft)
    {
        if ((isLeft ? TxtLeftFilter : TxtRightFilter).Visibility == Visibility.Visible) ClearFilter(isLeft); else OpenFilter(isLeft);
    }

    private TextBox OpenFilter(bool isLeft)
    {
        var box = isLeft ? TxtLeftFilter : TxtRightFilter;
        box.Visibility = Visibility.Visible;
        box.Focus();
        return box;
    }

    private void ClearFilter(bool isLeft)
    {
        var box = isLeft ? TxtLeftFilter : TxtRightFilter;
        bool focused = box.IsKeyboardFocusWithin;
        box.Text = "";
        box.Visibility = Visibility.Collapsed;
        if (focused) (isLeft ? GridLeft : GridRight).Focus();
    }

    private void BtnLeftDrive_Click(object sender, RoutedEventArgs e) => ShowDriveMenu(true);
    private void BtnRightDrive_Click(object sender, RoutedEventArgs e) => ShowDriveMenu(false);

    /// <summary>Disks of the computer in one small menu, also when the sidebar is hidden (Alt+F1, Alt+F2).</summary>
    private void ShowDriveMenu(bool isLeft)
    {
        _leftActive = isLeft;
        UpdateActiveBorder();
        var menu = new ContextMenu { PlacementTarget = isLeft ? BtnLeftDrive : BtnRightDrive, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var d in _drives)
            AddMenuItem(menu, d.Label.Length > 0 ? $"{d.Letter}  {d.Label}" : d.Letter, () => NavigateAsync(isLeft, d.Root), d.Total > 0 ? $"{FileEntryItem.FormatBytes(d.Free)} {UiStrings.Free}" : "");
        menu.IsOpen = true;
    }

    private void PanelSplitter_DoubleClick(object sender, MouseButtonEventArgs e) => LeftCol.Width = RightCol.Width = new GridLength(1, GridUnitType.Star);

    private async void GridLeft_ItemActivated(object? sender, EventArgs e) => await OpenSelectedAsync(true);

    private async void GridRight_ItemActivated(object? sender, EventArgs e) => await OpenSelectedAsync(false);

    private async Task OpenSelectedAsync(bool isLeft)
    {
        var grid = isLeft ? GridLeft : GridRight;
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (grid.SelectedItem is not FileEntryItem item) return;
        if (item.IsParentEntry) { await GoUpAsync(isLeft); return; }
        if (item.IsDirectory)
        {
            tab.BackStack.Push(tab.Path);
            tab.ForwardStack.Clear();
            tab.Path = item.FullPath;
            SavePreferences();
            await RefreshPanelAsync(isLeft, focusGrid: true);
            return;
        }
        if (!tab.IsRemote && item.Extension.Equals("ZIP", StringComparison.OrdinalIgnoreCase))
        {
            ProDialogsService.ShowZipBrowser(this, item.FullPath, OppositeTab.Path);
            await RefreshPanelAsync(!isLeft);
            return;
        }
        if (tab.IsRemote) { ShowToast("Use F5 Copy to download remote file."); return; }
        try { Process.Start(new ProcessStartInfo(item.FullPath) { UseShellExecute = true }); } catch { }
    }

    // KEYBOARD SHORTCUTS
    private async void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        bool typing = Keyboard.FocusedElement is TextBox;

        if (e.Key == Key.F1) { BtnUserGuide_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F2) { BtnF2Rename_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F3) { BtnQuickLook_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F4) { BtnF4Edit_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F5) { if (Keyboard.Modifiers == ModifierKeys.Control) await RefreshPanelAsync(_leftActive); else BtnF5Copy_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F6) { BtnF6Move_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F7) { BtnF7MkDir_Click(sender, e); e.Handled = true; return; }
        if (e.Key == Key.F8) { BtnF8Delete_Click(sender, e); e.Handled = true; return; }

        if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.F) { BtnSearch_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.I) { BtnPhotoImport_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.L) { BtnToggleSidebar_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.Z) { BtnRedo_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Z && !typing) { BtnUndo_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.B) { BtnFlatView_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.F) { OpenFilter(_leftActive).SelectAll(); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.H) { BtnToggleHidden_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Q) { BtnTogglePreviewPane_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.R) { await RefreshPanelAsync(_leftActive); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.D) { BtnDuplicateHere_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.T) { if (_leftActive) BtnLeftAddTab_Click(sender, e); else BtnRightAddTab_Click(sender, e); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.W) { await CloseActiveTabAsync(); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Tab) { await NextTabAsync(); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Alt && e.SystemKey == Key.Left) { await GoBackAsync(_leftActive); e.Handled = true; return; }
        if (Keyboard.Modifiers == ModifierKeys.Alt && e.SystemKey == Key.Right) { await GoForwardAsync(_leftActive); e.Handled = true; return; }
        if (typing) return;

        if (e.Key == Key.Tab) { _leftActive = !_leftActive; UpdateActiveBorder(); FocusGridRow(ActiveGrid); e.Handled = true; }
        else if (e.Key == Key.Space) { BtnQuickLook_Click(sender, e); e.Handled = true; }
        else if (e.Key == Key.Back) { await GoUpAsync(_leftActive); e.Handled = true; }
        else if (e.Key == Key.Enter) { await OpenSelectedAsync(_leftActive); e.Handled = true; }
        else if (e.Key == Key.Insert)
        {
            ActiveGrid.ToggleAndMoveDown();
            e.Handled = true;
        }
        else if (e.Key == Key.Delete) { BtnF8Delete_Click(sender, e); e.Handled = true; }
        else if (e.Key == Key.Add || (e.Key == Key.OemPlus && Keyboard.Modifiers == ModifierKeys.Shift)) { BtnSelectPattern_Click(sender, e); e.Handled = true; }
        else if (e.Key == Key.Multiply) { BtnInvertSelection_Click(sender, e); e.Handled = true; }
        else if (e.Key == Key.Escape)
        {
            if ((_leftActive ? TxtLeftFilter : TxtRightFilter).Visibility == Visibility.Visible) { ClearFilter(_leftActive); e.Handled = true; }
        }
    }

    /// <summary>Typing letters or digits in the list starts filtering, in every alphabet and keyboard layout.</summary>
    private void Grid_TextInput(object sender, TextCompositionEventArgs e)
    {
        if (e.Text.Length == 0 || !char.IsLetterOrDigit(e.Text[0])) return;
        var box = OpenFilter(_leftActive);
        box.Text += e.Text;
        box.CaretIndex = box.Text.Length;
        e.Handled = true;
    }

    // CORE ACTIONS
    private void BtnQuickLook_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) { ShowToast("Quick Look works on local files (F5 to download)."); return; }
        if (ActiveGrid.SelectedItem is FileEntryItem item && !item.IsParentEntry) QuickLookService.Show(this, item.FullPath);
    }

    private async void BtnF4Edit_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) || ActiveGrid.SelectedItem is not FileEntryItem item || item.IsDirectory)
        {
            string? name = DialogsService.PromptText(this, "New File", "File name:", "notes.txt");
            if (string.IsNullOrWhiteSpace(name)) return;
            string p = Path.Combine(ActiveTab.Path, name!.Trim());
            if (!File.Exists(p))
        {
            File.WriteAllText(p, "");
            var ua = new UndoAction { Title = $"New file {name!.Trim()}" };
            ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = p, IsDirectory = false });
            HistoryService.Record(ua);
        }
            EditorService.OpenEditor(this, p);
            await RefreshPanelAsync(_leftActive);
            return;
        }
        if (EditorService.OpenEditor(this, item.FullPath))
            await RefreshPanelAsync(_leftActive);
    }

    private async void BtnDuplicateHere_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not FileEntryItem item || item.IsParentEntry || item.IsDirectory) return;
        using var work = BeginFileWork();
        if (work == null) return;
        try
        {
            string dir = Path.GetDirectoryName(item.FullPath)!;
            string dst = Path.Combine(dir, Path.GetFileNameWithoutExtension(item.Name) + "_copy" + Path.GetExtension(item.Name));
            File.Copy(item.FullPath, dst, overwrite: false);
            var ua = new UndoAction { Title = $"Duplicate {item.Name}" };
            ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = dst, IsDirectory = false });
            HistoryService.Record(ua);
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: Path.GetFileName(dst));
            ShowToast($"Duplicated → {Path.GetFileName(dst)}");
        }
        catch (Exception ex) { ShowToast(ex.Message); }
    }

    private async void MiOpen_Click(object sender, RoutedEventArgs e) => await OpenSelectedAsync(_leftActive);
    private void MiReveal_Click(object sender, RoutedEventArgs e) { if (!ActiveTab.IsRemote && ActiveGrid.SelectedItem is FileEntryItem item && !item.IsParentEntry) try { Process.Start("explorer.exe", $"/select,\"{item.FullPath}\""); } catch { } }
    private void MiCopyPath_Click(object sender, RoutedEventArgs e) { if (ActiveGrid.SelectedItem is FileEntryItem item) try { System.Windows.Clipboard.SetText(item.FullPath); ShowToast("Copied path."); } catch { } }

    private async void BtnF2Rename_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not FileEntryItem item || item.IsParentEntry) return;
        string? newName = DialogsService.PromptText(this, "Rename", item.Name, item.Name);
        if (string.IsNullOrWhiteSpace(newName) || newName == item.Name) { FocusGridRow(ActiveGrid); return; }
        try
        {
            string cleanName = newName!.Trim();
            string dest = Path.Combine(Path.GetDirectoryName(item.FullPath)!, cleanName);
            if (item.IsDirectory) Directory.Move(item.FullPath, dest); else File.Move(item.FullPath, dest);
            var ua = new UndoAction { Title = $"Rename {item.Name} → {cleanName}" };
            ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = item.FullPath, To = dest, IsDirectory = item.IsDirectory });
            HistoryService.Record(ua);
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: cleanName);
            ShowToast($"Renamed → {cleanName}");
        }
        catch (Exception ex) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnF7MkDir_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string? name = DialogsService.PromptText(this, "New Folder", "Folder name:", "New Folder");
        if (string.IsNullOrWhiteSpace(name)) { FocusGridRow(ActiveGrid); return; }
        try
        {
            string cleanName = name!.Trim();
            string newDir = Path.Combine(ActiveTab.Path, cleanName);
            Directory.CreateDirectory(newDir);
            var ua = new UndoAction { Title = $"New folder {cleanName}" };
            ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = newDir, IsDirectory = true });
            HistoryService.Record(ua);
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: cleanName);
            ShowToast($"Created: {cleanName}");
        }
        catch (Exception ex) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnF5Copy_Click(object sender, RoutedEventArgs e) => await StartTransferAsync(false);
    private async void BtnF6Move_Click(object sender, RoutedEventArgs e) => await StartTransferAsync(true);

    private async Task StartTransferAsync(bool isMove)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) { ShowToast("Select files or folders first."); return; }
        using var work = BeginFileWork();
        if (work == null) return;

        if (ActiveTab.IsRemote && !OppositeTab.IsRemote && !isMove)
        {
            foreach (var it in items.Where(i => !i.IsDirectory))
                try { await RemoteClientService.DownloadFtpFileAsync(ActiveTab.RemoteSite!, it.FullPath, Path.Combine(OppositeTab.Path, it.Name), ActiveTab.SessionPassword); } catch (Exception ex) { ShowToast(ex.Message); }
            await RefreshPanelAsync(!_leftActive);
            ShowToast($"Downloaded {items.Count} file(s).");
            return;
        }
        if (!ActiveTab.IsRemote && OppositeTab.IsRemote && !isMove)
        {
            foreach (var it in items.Where(i => !i.IsDirectory))
                try { await RemoteClientService.UploadFtpFileAsync(OppositeTab.RemoteSite!, it.FullPath, OppositeTab.Path, OppositeTab.SessionPassword); } catch (Exception ex) { ShowToast(ex.Message); }
            await RefreshPanelAsync(!_leftActive);
            ShowToast($"Uploaded {items.Count} file(s).");
            return;
        }
        if (ActiveTab.IsRemote || OppositeTab.IsRemote) { ShowToast("Use local ↔ FTP or local ↔ local."); return; }

        QueueBorder.Visibility = Visibility.Visible;
        bool wasLeftActive = _leftActive;
        int prevActiveIdx = Math.Max(0, ActiveGrid.SelectedIndex);
        string? prevActiveName = (ActiveGrid.SelectedItem as FileEntryItem)?.Name;
        string srcDir = ActiveTab.Path;
        string dstDir = OppositeTab.Path;
        TransferJob? addedJob = null;
        await TransferService.RunLocalCopyOrMoveAsync(
            items, dstDir, isMove,
            job => Dispatcher.Invoke(() =>
            {
                addedJob = job;
                TransferService.Jobs.Insert(0, job);
                TxtActiveBadge.Text = $"Queue: {TransferService.Jobs.Count(j => !j.IsDone && !j.IsFailed)}";
            }),
            () => Dispatcher.Invoke(async () =>
            {
                FileSystemService.InvalidateFolderSize(srcDir);
                FileSystemService.InvalidateFolderSize(dstDir);
                int oppIdx = Math.Max(0, (wasLeftActive ? GridRight : GridLeft).SelectedIndex);
                if (isMove)
                {
                    await Task.WhenAll(
                        RefreshPanelAsync(wasLeftActive, focusGrid: true, selectIndex: prevActiveIdx),
                        RefreshPanelAsync(!wasLeftActive, focusGrid: false, selectIndex: oppIdx));
                }
                else
                {
                    await Task.WhenAll(
                        RefreshPanelAsync(wasLeftActive, focusGrid: true, selectName: prevActiveName, selectIndex: prevActiveIdx),
                        RefreshPanelAsync(!wasLeftActive, focusGrid: false, selectIndex: oppIdx));
                }
                int active = TransferService.Jobs.Count(j => !j.IsDone && !j.IsFailed);
                bool pl = LocalizationService.CurrentCode == "pl";
                TxtActiveBadge.Text = active > 0 ? $"Queue: {active}" : "v3.2.0";

                // Auto-dismiss completed job after 15 s & auto-collapse drawer when empty
                if (addedJob != null)
                {
                    var jRef = addedJob;
                    _ = Task.Delay(15000).ContinueWith(_ => Dispatcher.Invoke(() =>
                    {
                        TransferService.Jobs.Remove(jRef);
                        if (TransferService.Jobs.Count == 0)
                            QueueBorder.Visibility = Visibility.Collapsed;
                    }));
                }
            }),
            (src, dst) => Dispatcher.Invoke(() => DialogsService.ShowConflictDialog(this, src, dst)));
    }

    private async void BtnF8Delete_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) return;
        bool pl = LocalizationService.CurrentCode == "pl";
        bool permanent = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift);
        string title = permanent
            ? (pl ? "Trwałe usunięcie" : "Permanent Delete")
            : (pl ? "Przenoszenie do Kosza" : "Move to Recycle Bin");
        string msg = permanent
            ? (pl ? $"TRWALE usunąć {items.Count} element(ów)?\nTej operacji nie można cofnąć!" : $"PERMANENTLY delete {items.Count} item(s)?\nThis cannot be undone!")
            : (pl ? $"Przenieść {items.Count} element(ów) do Kosza?" : $"Move {items.Count} item(s) to Recycle Bin?");
        if ((permanent || _confirmDelete) && !DialogsService.ShowConfirm(this, title, msg, isDanger: permanent)) return;
        int prevIdx = Math.Max(0, ActiveGrid.SelectedIndex);
        var res = FileSystemService.DeleteItems(items, permanent);
        if (!permanent && res.Deleted > 0)
        {
            var ua = new UndoAction { Title = $"Trash {res.Deleted} item(s)" };
            foreach (var it in items) ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Trashed, From = it.FullPath, IsDirectory = it.IsDirectory });
            HistoryService.Record(ua);
        }
        FileSystemService.InvalidateFolderSize(ActiveTab.Path);
        await RefreshPanelAsync(_leftActive, focusGrid: true, selectIndex: prevIdx);
        ShowToast($"Deleted {res.Deleted} item(s).");
    }

    private async void BtnUndo_Click(object sender, RoutedEventArgs e)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        using var work = BeginFileWork();
        if (work == null) return;
        var (_, done, _, msg) = await HistoryService.UndoAsync(pl);
        if (done > 0) await Task.WhenAll(RefreshPanelAsync(true, focusGrid: _leftActive), RefreshPanelAsync(false, focusGrid: !_leftActive));
        ShowToast(msg);
    }

    private async void BtnRedo_Click(object sender, RoutedEventArgs e)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        using var work = BeginFileWork();
        if (work == null) return;
        var (_, done, _, msg) = await HistoryService.RedoAsync(pl);
        if (done > 0) await Task.WhenAll(RefreshPanelAsync(true, focusGrid: _leftActive), RefreshPanelAsync(false, focusGrid: !_leftActive));
        ShowToast(msg);
    }

    private async void BtnFlatView_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        bool pl = LocalizationService.CurrentCode == "pl";
        ShowToast(pl ? "Wczytywanie wszystkich plików z podfolderów…" : "Loading all files from subfolders…");
        var flat = await FileSystemService.ListFlatDirectoryAsync(ActiveTab.Path, _showHidden);
        if (_leftActive) _leftItems = flat; else _rightItems = flat;
        ApplyFilter(_leftActive);
        FocusGridRow(ActiveGrid);
        ShowToast(pl ? $"Widok płaski: {flat.Count} plików" : $"Flat view: {flat.Count} files");
    }

    private async void BtnPhotoImport_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        using var work = BeginFileWork();
        if (work == null) return;
        PhotoImportService.ShowImportDialog(this, ActiveTab.Path);
        await RefreshPanelAsync(_leftActive, focusGrid: true);
    }

    // POWER TOOLS
    private async void BtnSites_Click(object sender, RoutedEventArgs e)
    {
        var (site, pw) = DialogsService.ShowSiteManager(this);
        if (site == null) return;
        if (site.Protocol.Equals("SFTP", StringComparison.OrdinalIgnoreCase)) { RemoteClientService.LaunchBuiltInSftp(site); ShowToast($"SFTP: {site.Host}"); return; }
        await NavigateAsync(_leftActive, site.RemotePath, site, pw);
    }

    private async void BtnSearch_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        var (jump, feed) = PowerFeaturesService.ShowSearchDialog(this, ActiveTab.Path);
        if (!string.IsNullOrEmpty(jump)) await NavigateAsync(_leftActive, jump!);
        else if (feed != null)
        {
            if (_leftActive) _leftItems = feed; else _rightItems = feed;
            ApplyFilter(_leftActive);
            ShowToast($"Fed {feed.Count} result(s) to panel.");
        }
    }

    private async void BtnSync_Click(object sender, RoutedEventArgs e)
    {
        if (_leftTabs[_leftTabIdx].IsRemote || _rightTabs[_rightTabIdx].IsRemote) return;
        using var work = BeginFileWork();
        if (work == null) return;
        int n = PowerFeaturesService.ShowSyncDialog(this, _leftTabs[_leftTabIdx].Path, _rightTabs[_rightTabIdx].Path);
        if (n > 0) { await RefreshPanelAsync(true); await RefreshPanelAsync(false); ShowToast($"Synced {n} file(s)."); }
    }

    private void BtnCompare_Click(object sender, RoutedEventArgs e)
    {
        var (uL, uR, diff) = FileSystemService.ComparePanels(_leftItems, _rightItems);
        GridLeft.Refresh(); GridRight.Refresh();
        ShowToast($"Compare: Left unique {uL} • Right unique {uR} • Different {diff}");
    }

    private async void BtnMultiRename_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) items = ActiveItems.Where(x => !x.IsParentEntry).ToList();
        int n = DialogsService.ShowMultiRenameDialog(this, items);
        if (n > 0) { await RefreshPanelAsync(_leftActive); ShowToast($"Renamed {n} item(s)."); }
    }

    private async void BtnFolderSizes_Click(object sender, RoutedEventArgs e)
    {
        ShowToast("Calculating folder sizes...");
        await FileSystemService.CalculateFolderSizesAsync(ActiveItems);
        ActiveGrid.Refresh();
        ShowToast("Folder sizes updated.");
    }

    private async void BtnHash_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not FileEntryItem item || item.IsDirectory) { ShowToast("Select a local file first."); return; }
        var (sha, md5) = await FileSystemService.ComputeHashesAsync(item.FullPath);
        DialogsService.ShowHashesDialog(this, item.Name, sha, md5);
    }

    private async void BtnPackZip_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || OppositeTab.IsRemote) return;
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) return;
        string? name = DialogsService.PromptText(this, "Pack ZIP", "Archive name:", items[0].Name + ".zip");
        if (string.IsNullOrWhiteSpace(name)) return;
        if (!name!.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) name += ".zip";
        using var work = BeginFileWork();
        if (work == null) return;
        await FileSystemService.PackToZipAsync(items, Path.Combine(OppositeTab.Path, name));
        await RefreshPanelAsync(!_leftActive);
        ShowToast($"Created {name}");
    }

    private async void BtnUnpackZip_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || OppositeTab.IsRemote) return;
        if (ActiveGrid.SelectedItem is not FileEntryItem item || !item.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) { ShowToast("Select a .zip file first."); return; }
        using var work = BeginFileWork();
        if (work == null) return;
        string dest = Path.Combine(OppositeTab.Path, Path.GetFileNameWithoutExtension(item.Name));
        await FileSystemService.UnpackZipAsync(item.FullPath, dest);
        await RefreshPanelAsync(!_leftActive);
        ShowToast($"Unpacked → {Path.GetFileName(dest)}");
    }

    private async void BtnToggleHidden_Click(object sender, RoutedEventArgs e)
    {
        _showHidden = !_showHidden;
        BtnHidden.Style = (Style)FindResource(_showHidden ? "PrimaryButton" : "ActionButton");
        await RefreshPanelAsync(true); await RefreshPanelAsync(false);
        ShowToast(_showHidden ? "Hidden files: ON" : "Hidden files: OFF");
    }

    private void BtnTogglePreviewPane_Click(object sender, RoutedEventArgs e)
    {
        _showPreviewPane = !_showPreviewPane;
        PreviewCol.Width = _showPreviewPane ? new GridLength(290) : new GridLength(0);
        PreviewPaneBorder.Visibility = _showPreviewPane ? Visibility.Visible : Visibility.Collapsed;
        BtnPreviewPane.Style = (Style)FindResource(_showPreviewPane ? "PrimaryButton" : "ActionButton");
        if (_showPreviewPane) UpdateInlinePreview(ActiveGrid.SelectedItem as FileEntryItem);
    }

    private void BtnTerminal_Click(object sender, RoutedEventArgs e)
    {
        if (!ActiveTab.IsRemote) try { Process.Start(new ProcessStartInfo("powershell.exe", $"-NoExit -Command \"Set-Location -LiteralPath '{ActiveTab.Path}'\"") { UseShellExecute = true }); } catch { }
    }

    private void BtnCancelJob_Click(object sender, RoutedEventArgs e) { if (sender is Button b && b.Tag is TransferJob job) job.Cts.Cancel(); }
    private void BtnPauseJob_Click(object sender, RoutedEventArgs e) { if (sender is Button b && b.Tag is TransferJob job) job.IsPaused = !job.IsPaused; }

    private async void TxtCmdBar_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        string cmd = TxtCmdBar.Text.Trim();
        if (string.IsNullOrEmpty(cmd)) return;
        TxtCmdBar.Clear();
        if (cmd.StartsWith("cd ", StringComparison.OrdinalIgnoreCase))
        {
            string target = cmd.Substring(3).Trim().Trim('"');
            if (!Path.IsPathRooted(target)) target = Path.Combine(ActiveTab.Path, target);
            if (Directory.Exists(target)) await NavigateAsync(_leftActive, Path.GetFullPath(target));
            return;
        }
        try { Process.Start(new ProcessStartInfo("cmd.exe", $"/k {cmd}") { WorkingDirectory = ActiveTab.Path, UseShellExecute = true }); } catch (Exception ex) { ShowToast(ex.Message); }
    }

    // PRO MENU HANDLERS (v3.0 — all 25 features)
    private async void BtnBrowseZip_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is FileEntryItem it && it.Extension.Equals("ZIP", StringComparison.OrdinalIgnoreCase))
        {
            ProDialogsService.ShowZipBrowser(this, it.FullPath, OppositeTab.Path);
            await RefreshPanelAsync(!_leftActive);
        }
        else ShowToast("Select a .zip archive first.");
    }

    private async void BtnShaCreate_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string outFile = Path.Combine(ActiveTab.Path, "checksums.sha256");
        int n = await ProToolsService.CreateSha256ManifestAsync(ActiveTab.Path, outFile);
        await RefreshPanelAsync(_leftActive);
        ShowToast($"Created checksums.sha256 ({n} files).");
    }

    private async void BtnShaVerify_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is not FileEntryItem it || !File.Exists(it.FullPath)) return;
        var (ok, fail, miss) = await ProToolsService.VerifySha256ManifestAsync(it.FullPath);
        DialogsService.ShowInfo(this, "SHA-256 Verify", $"OK: {ok}\nMISMATCH: {fail}\nMISSING: {miss}", fail == 0 && miss == 0 ? "✓" : "⚠", fail == 0 && miss == 0 ? "#22C55E" : "#F59E0B");
    }

    private void BtnMetadata_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is FileEntryItem it && !it.IsDirectory && !it.IsRemote)
            ProDialogsService.ShowMetadataDialog(this, it.FullPath);
    }

    private async void BtnEncrypt_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is not FileEntryItem it || it.IsDirectory || it.IsRemote) return;
        string? pw = DialogsService.PromptText(this, "AES-256 Encrypt", "Password:");
        if (string.IsNullOrWhiteSpace(pw)) return;
        using var work = BeginFileWork();
        if (work == null) return;
        await ProToolsService.EncryptFileAsync(it.FullPath, it.FullPath + ".ncenc", pw!);
        await RefreshPanelAsync(_leftActive);
        ShowToast($"Encrypted → {it.Name}.ncenc");
    }

    private async void BtnDecrypt_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is not FileEntryItem it || !it.Name.EndsWith(".ncenc", StringComparison.OrdinalIgnoreCase)) return;
        string? pw = DialogsService.PromptText(this, "AES-256 Decrypt", "Password:");
        if (string.IsNullOrWhiteSpace(pw)) return;
        using var work = BeginFileWork();
        if (work == null) return;
        string outPath = it.FullPath.Substring(0, it.FullPath.Length - 6);
        try { await ProToolsService.DecryptFileAsync(it.FullPath, outPath, pw!); await RefreshPanelAsync(_leftActive); ShowToast($"Decrypted → {Path.GetFileName(outPath)}"); }
        catch (Exception ex) { DialogsService.ShowInfo(this, "Decrypt Error", ex.Message, "✕", "#EF4444"); }
    }

    private async void BtnSplit_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is not FileEntryItem it || it.IsDirectory || it.IsRemote) return;
        string? mbStr = DialogsService.PromptText(this, "Split File", "Part size (MB):", "10");
        if (!int.TryParse(mbStr, out int mb) || mb < 1) return;
        using var work = BeginFileWork();
        if (work == null) return;
        int parts = await ProToolsService.SplitFileAsync(it.FullPath, OppositeTab.Path, mb);
        await RefreshPanelAsync(!_leftActive);
        ShowToast($"Split into {parts} part(s).");
    }

    private async void BtnJoin_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveGrid.SelectedItem is not FileEntryItem it || it.IsDirectory || it.IsRemote) return;
        using var work = BeginFileWork();
        if (work == null) return;
        string outFile = Path.Combine(OppositeTab.Path, System.Text.RegularExpressions.Regex.Replace(it.Name, @"\.\d{3}$", ""));
        int parts = await ProToolsService.JoinFilesAsync(it.FullPath, outFile);
        await RefreshPanelAsync(!_leftActive);
        ShowToast($"Joined {parts} part(s) → {Path.GetFileName(outFile)}");
    }

    private void BtnExportList_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new Microsoft.Win32.SaveFileDialog { Filter = "CSV (*.csv)|*.csv|Markdown (*.md)|*.md|Text (*.txt)|*.txt", FileName = "file_list.csv" };
        if (dlg.ShowDialog() != true) return;
        string fmt = dlg.FileName.EndsWith(".md", StringComparison.OrdinalIgnoreCase) ? "md" : dlg.FileName.EndsWith(".txt", StringComparison.OrdinalIgnoreCase) ? "txt" : "csv";
        ProToolsService.ExportFileList(dlg.FileName, ActiveItems, fmt);
        ShowToast($"Exported {Path.GetFileName(dlg.FileName)}");
    }

    private async void BtnSetTag_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not MenuItem mi || mi.Tag is not string color) return;
        foreach (var it in GetSelectedItems(ActiveGrid)) ProToolsService.SetTag(it.FullPath, color);
        await RefreshPanelAsync(_leftActive);
    }

    private void BtnSelectPattern_Click(object sender, RoutedEventArgs e)
    {
        string? pat = DialogsService.PromptText(this, "Select by Pattern", "Pattern (*.jpg, *.pdf, >10MB, <50KB):", "*.jpg");
        if (string.IsNullOrWhiteSpace(pat)) return;
        var g = ActiveGrid;
        g.SetSelection(g.Items.Where(x => !x.IsParentEntry && ProToolsService.MatchesPattern(x, pat!)));
        ShowToast($"Selected {g.SelectedItems.Count} matching item(s).");
    }

    private void BtnInvertSelection_Click(object sender, RoutedEventArgs e)
    {
        var g = ActiveGrid;
        g.SetSelection(g.Items.Where(x => !x.IsParentEntry && !g.IsSelected(x)));
    }

    private void BtnDiffFiles_Click(object sender, RoutedEventArgs e)
    {
        if (GridLeft.SelectedItem is FileEntryItem l && GridRight.SelectedItem is FileEntryItem r && !l.IsDirectory && !r.IsDirectory)
            ProDialogsService.ShowDiffDialog(this, l.FullPath, r.FullPath);
        else ShowToast("Select one file in Left and one in Right panel.");
    }

    private async void BtnFindDupes_Click(object sender, RoutedEventArgs e)
    {
        var dupes = await ProToolsService.FindDuplicatesInPanelsAsync(_leftItems, _rightItems);
        DialogsService.ShowInfo(this, "Duplicates (L+R)", dupes.Count == 0 ? "No duplicate files found across visible panels." : $"Found {dupes.Count} duplicate file(s):\n\n" + string.Join("\n", dupes.Take(25).Select(d => $"{d.SizeDisplay} — {d.FullPath}")), "⧉", "#38BDF8");
    }

    private void BtnAutoSync_Click(object sender, RoutedEventArgs e)
    {
        _autoSyncEnabled = !_autoSyncEnabled;
        if (_autoSyncEnabled) _autoSyncTimer.Start(); else _autoSyncTimer.Stop();
        ShowToast(_autoSyncEnabled ? "Auto-Sync: ON (every 60s)" : "Auto-Sync: OFF");
    }

    private void BtnMacros_Click(object sender, RoutedEventArgs e) => ProDialogsService.ShowMacrosDialog(this, ActiveTab.Path);

    private async void BtnConnectSmb_Click(object sender, RoutedEventArgs e)
    {
        string? share = DialogsService.PromptText(this, "Connect SMB / LAN Share", @"Network path (\\server\share):", @"\\");
        if (string.IsNullOrWhiteSpace(share)) return;
        await NavigateAsync(_leftActive, share!.Trim());
    }

    private void BtnThemePresets_Click(object sender, RoutedEventArgs e)
    {
        string? id = ProDialogsService.ShowThemePicker(this);
        if (id == null) return;
        ThemeService.Apply(id);
        SavePreferences();
    }

    private void BtnClearDoneJobs_Click(object sender, RoutedEventArgs e)
    {
        foreach (var done in TransferService.Jobs.Where(j => j.IsDone || j.IsFailed).ToList())
            TransferService.Jobs.Remove(done);
        if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
    }
    private void BtnHideQueue_Click(object sender, RoutedEventArgs e) => QueueBorder.Visibility = Visibility.Collapsed;

    private async Task CloseActiveTabAsync()
    {
        var tabs = _leftActive ? _leftTabs : _rightTabs;
        if (tabs.Count <= 1) return;
        int idx = _leftActive ? _leftTabIdx : _rightTabIdx;
        tabs.RemoveAt(idx);
        if (_leftActive) _leftTabIdx = Math.Max(0, Math.Min(_leftTabIdx, tabs.Count - 1));
        else _rightTabIdx = Math.Max(0, Math.Min(_rightTabIdx, tabs.Count - 1));
        await RefreshPanelAsync(_leftActive, focusGrid: true);
    }

    private async Task NextTabAsync()
    {
        var tabs = _leftActive ? _leftTabs : _rightTabs;
        if (tabs.Count <= 1) return;
        if (_leftActive) _leftTabIdx = (_leftTabIdx + 1) % tabs.Count;
        else _rightTabIdx = (_rightTabIdx + 1) % tabs.Count;
        await RefreshPanelAsync(_leftActive, focusGrid: true);
    }

    private void BtnWinMin_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void BtnWinMax_Click(object sender, RoutedEventArgs e) => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;

    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2)
        {
            WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
            e.Handled = true;
        }
    }
    private void BtnWinClose_Click(object sender, RoutedEventArgs e) => Close();

    // TOP MENU BAR HANDLERS
    private void TmExit_Click(object sender, RoutedEventArgs e) => Close();
    private void TmSelectAll_Click(object sender, RoutedEventArgs e) => ActiveGrid.SelectAll();
    private async void TmRefresh_Click(object sender, RoutedEventArgs e) => await RefreshPanelAsync(_leftActive, focusGrid: true);
    private void TmSwitch_Click(object sender, RoutedEventArgs e) { _leftActive = !_leftActive; UpdateActiveBorder(); FocusGridRow(ActiveGrid); }

    private async void BtnNewFile_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string? name = DialogsService.PromptText(this, "New File", "File name:", "notes.txt");
        if (string.IsNullOrWhiteSpace(name)) { FocusGridRow(ActiveGrid); return; }
        string cleanName = name!.Trim();
        string p = Path.Combine(ActiveTab.Path, cleanName);
        if (!File.Exists(p))
        {
            File.WriteAllText(p, "");
            var ua = new UndoAction { Title = $"New file {name!.Trim()}" };
            ua.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = p, IsDirectory = false });
            HistoryService.Record(ua);
        }
        EditorService.OpenEditor(this, p);
        await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: cleanName);
    }

    private async void BtnSetup_Click(object sender, RoutedEventArgs e)
    {
        var cfg = new DialogsService.AppSetup
        {
            Theme = ThemeService.Current,
            ShowHidden = _showHidden,
            ConfirmDelete = _confirmDelete,
            TooltipDelayMs = _tooltipDelayMs,
            BufferSizeKb = TransferService.BufferSizeKb,
            FontSize = _listFontSize,
            DefaultSort = _defaultSort
        };
        if (!DialogsService.ShowSetupDialog(this, cfg)) return;
        _showHidden = cfg.ShowHidden;
        _confirmDelete = cfg.ConfirmDelete;
        _tooltipDelayMs = cfg.TooltipDelayMs;
        TransferService.BufferSizeKb = cfg.BufferSizeKb;
        _listFontSize = cfg.FontSize;
        _defaultSort = cfg.DefaultSort;
        _leftSortedPath = ""; _rightSortedPath = "";
        GridLeft.FontSize = _listFontSize;
        GridRight.FontSize = _listFontSize;
        ThemeService.Apply(cfg.Theme);
        SavePreferences();
        await RefreshPanelAsync(true);
        await RefreshPanelAsync(false);
        ShowToast(LocalizationService.CurrentCode == "pl" ? "Zapisano konfigurację." : "Configuration saved.");
    }

    private void BtnUserGuide_Click(object sender, RoutedEventArgs e) => HelpService.ShowUserGuide(this, () => BtnCheckUpdates_Click(sender, e));

    private void BtnShortcutsHelp_Click(object sender, RoutedEventArgs e)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        string text = pl
            ? "F1 — pełna instrukcja obsługi\nEnter — otwórz folder / uruchom plik\nBackspace — katalog wyżej (zaznacza poprzedni folder)\nTab — przełącz lewy/prawy panel\nInsert — zaznacz i przejdź niżej\nSpacja — Quick Look (obrazy, PDF, tekst, audio, wideo)\nF2 — zmień nazwę\nF3 — podgląd Quick Look\nF4 — edytuj plik (Shift+F4: nowy plik)\nF5 — kopiuj w tle\nF6 — przenieś w tle\nF7 — nowy folder\nF8 / Del — do Kosza (Shift+Del: trwale)\nCtrl+Z / Ctrl+Shift+Z — Cofnij / Ponów\nCtrl+B — Widok płaski (wszystkie pliki z podfolderów)\nCtrl+F — filtr na żywo (lub pisz litery od razu)\nCtrl+Shift+F — wyszukiwarka plików\nCtrl+Shift+I — import zdjęć z telefonu / SD\nCtrl+Shift+L — pokaż / ukryj pasek boczny\nCtrl+Q — boczny podgląd na żywo\nCtrl+H — pliki ukryte\nCtrl+D — duplikuj plik\nCtrl+T / Ctrl+W — nowa / zamknij kartę\nAlt+← / Alt+→ — Wstecz / Dalej"
            : "F1 — full user guide\nEnter — open folder / launch file\nBackspace — parent folder (re-selects previous)\nTab — switch left/right panel\nInsert — toggle selection & move down\nSpace — Quick Look (images, PDF, text, audio, video)\nF2 — rename\nF3 — Quick Look preview\nF4 — edit file (Shift+F4: new file)\nF5 — copy in background\nF6 — move in background\nF7 — new folder\nF8 / Del — Recycle Bin (Shift+Del: permanent)\nCtrl+Z / Ctrl+Shift+Z — Undo / Redo\nCtrl+B — Flat view (all files in subfolders)\nCtrl+F — live filter (or just start typing)\nCtrl+Shift+F — search files\nCtrl+Shift+I — photo & video import\nCtrl+Shift+L — toggle sidebar\nCtrl+Q — live inline preview pane\nCtrl+H — toggle hidden files\nCtrl+D — duplicate file\nCtrl+T / Ctrl+W — new / close tab\nAlt+← / Alt+→ — Back / Forward";
        DialogsService.ShowInfo(this, pl ? "Skróty klawiaturowe — MarGib Files" : "Keyboard Shortcuts — MarGib Files", text, "⌨", "#38BDF8");
    }

    private void BtnAbout_Click(object sender, RoutedEventArgs e) => HelpService.ShowAbout(this);

    // LANGUAGE, THEME & SESSION
    private void CmbLanguage_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (CmbLanguage.SelectedValue is string code)
        {
            LocalizationService.SetLanguage(code);
            if (IsLoaded) SavePreferences();
        }
    }

    private void ApplyLanguage()
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        TxtSubtitle.Text = pl ? "Dwupanelowy menedżer • Karty • Kolejka • Edytor • FTP/SFTP" : "Dual-pane manager • Tabs • Queue • Editor • FTP/SFTP";
        TxtActiveBadge.Text = "v3.2.0";
        BtnSites.ToolTip = "FTP / FTPS / SFTP";
        BtnSearch.ToolTip = pl ? "Szukaj (Ctrl+Shift+F)" : "Search (Ctrl+Shift+F)";
        BtnSync.ToolTip = pl ? "Synchronizuj foldery" : "Sync Folders";
        BtnCompare.ToolTip = pl ? "Porównaj panele" : "Compare Panels";
        BtnMultiRename.ToolTip = pl ? "Masowa zmiana nazw" : "Multi-Rename";
        BtnFolderSizes.ToolTip = pl ? "Oblicz rozmiary folderów" : "Calculate Folder Sizes";
        BtnHash.ToolTip = pl ? "Sumy kontrolne (SHA-256 / MD5)" : "Checksums (SHA-256 / MD5)";
        BtnZip.ToolTip = pl ? "Spakuj do ZIP" : "Pack to ZIP";
        BtnUnzip.ToolTip = pl ? "Rozpakuj ZIP" : "Unpack ZIP";
        BtnPreviewPane.ToolTip = UiStrings.PreviewPane + " (Ctrl+Q)";
        BtnNewFolderTop.ToolTip = pl ? "Nowy folder (F7)" : "New Folder (F7)";
        BtnPhotosTop.ToolTip = UiStrings.PhotoImport + " (Ctrl+Shift+I)";
        BtnHidden.ToolTip = UiStrings.HiddenFiles + " (Ctrl+H)";
        BtnTerminal.ToolTip = pl ? "Otwórz PowerShell tutaj" : "Open PowerShell Here";
        BtnToggleTheme.ToolTip = UiStrings.ToggleTheme;
        BtnF2.Content = LocalizationService.T("F2");
        BtnF3.Content = LocalizationService.T("F3");
        BtnF4.Content = pl ? "F4 Edytuj" : "F4 Edit";
        BtnF5.Content = LocalizationService.T("F5");
        BtnF6.Content = LocalizationService.T("F6");
        BtnF7.Content = LocalizationService.T("F7");
        BtnF8.Content = LocalizationService.T("F8");
        BtnSpaceQL.Content = LocalizationService.T("Space");
        RunAuthorPrefix.Text = LocalizationService.T("AuthorPrefix");
        TxtQueueTitle.Text = pl ? "Kolejka transferów w tle (auto-znikanie po 15 s)" : "Background Transfer Queue (auto-clears after 15 s)";
        BtnClearQueue.Content = pl ? "Wyczyść" : "Clear";
        TxtFooterLeft.Text = LocalizationService.T("FooterTag");
        TxtFooterRight.Text = pl
            ? "Tab: Zmień  •  Spacja: Quick Look  •  Ctrl+Q: Podgląd  •  Ctrl+Shift+F: Szukaj"
            : "Tab: Switch  •  Space: Quick Look  •  Ctrl+Q: Preview  •  Ctrl+Shift+F: Search";

        // Localize ContextMenus in both panels
        void LocMenu(MenuItem ql, MenuItem ed, MenuItem op, MenuItem rev, MenuItem cp, MenuItem mv, MenuItem rn, MenuItem dup, MenuItem pk, MenuItem hs, MenuItem cpath, MenuItem del, string arrowCopy, string arrowMove)
        {
            ql.Header = pl ? "👁 Quick Look" : "👁 Quick Look";
            ed.Header = pl ? "✎ Edytuj plik" : "✎ Edit file";
            op.Header = pl ? "↗ Otwórz / Wejdź" : "↗ Open / Enter";
            rev.Header = pl ? "📂 Pokaż w Eksploratorze" : "📂 Reveal in Explorer";
            cp.Header = pl ? $"{arrowCopy} Kopiuj do drugiego panelu" : $"{arrowCopy} Copy to opposite";
            mv.Header = pl ? $"{arrowMove} Przenieś do drugiego panelu" : $"{arrowMove} Move to opposite";
            rn.Header = pl ? "✎ Zmień nazwę" : "✎ Rename";
            dup.Header = pl ? "⧉ Duplikuj tutaj" : "⧉ Duplicate here";
            pk.Header = pl ? "📦 Spakuj do ZIP" : "📦 Pack to ZIP";
            hs.Header = pl ? "# Sumy kontrolne (SHA-256 / MD5)" : "# Checksums (SHA-256 / MD5)";
            cpath.Header = pl ? "📋 Kopiuj pełną ścieżkę" : "📋 Copy full path";
            del.Header = pl ? "🗑 Przenieś do Kosza" : "🗑 Move to Recycle Bin";
        }
        LocMenu(MiLQuickLook, MiLEdit, MiLOpen, MiLReveal, MiLCopy, MiLMove, MiLRename, MiLDup, MiLPack, MiLHash, MiLCopyPath, MiLDelete, "➡", "➜");
        LocMenu(MiRQuickLook, MiREdit, MiROpen, MiRReveal, MiRCopy, MiRMove, MiRRename, MiRDup, MiRPack, MiRHash, MiRCopyPath, MiRDelete, "⬅", "←");

        // Localize Top Menu Bar
        TopMenuFile.Header = pl ? "_Plik" : "_File";
        TmNewFile.Header = pl ? "Nowy plik" : "New file";
        TmNewDir.Header = pl ? "Nowy folder" : "New folder";
        TmEdit.Header = pl ? "Edytuj plik" : "Edit file";
        TmQuickLook.Header = "Quick Look";
        TmRename.Header = pl ? "Zmień nazwę" : "Rename";
        TmDup.Header = pl ? "Duplikuj tutaj" : "Duplicate here";
        TmPack.Header = pl ? "Spakuj do ZIP" : "Pack to ZIP";
        TmUnpack.Header = pl ? "Rozpakuj ZIP" : "Unpack ZIP";
        TmZipBrowse.Header = pl ? "Przeglądaj wnętrze ZIP..." : "Browse inside ZIP...";
        TmHash.Header = pl ? "Sumy kontrolne (SHA-256 / MD5)" : "Checksums (SHA-256 / MD5)";
        TmShaCreate.Header = pl ? "Utwórz plik .sha256" : "Create .sha256 manifest";
        TmShaVerify.Header = pl ? "Weryfikuj plik .sha256..." : "Verify .sha256 manifest...";
        TmMeta.Header = pl ? "Metadane / EXIF..." : "Metadata / EXIF...";
        TmEncrypt.Header = pl ? "Szyfruj AES-256 (.ncenc)" : "Encrypt AES-256 (.ncenc)";
        TmDecrypt.Header = pl ? "Odszyfruj (.ncenc)" : "Decrypt (.ncenc)";
        TmSplit.Header = pl ? "Podziel duży plik..." : "Split large file...";
        TmJoin.Header = pl ? "Połącz części (.001)..." : "Join split files (.001)...";
        TmExportList.Header = pl ? "Eksport listy (CSV/MD/TXT)..." : "Export file list (CSV/MD/TXT)...";
        TmTag.Header = pl ? "Ustaw kolorowy tag" : "Set Color Tag";
        TmDelete.Header = pl ? "Przenieś do Kosza" : "Delete to Recycle Bin";
        TmExit.Header = pl ? "Zakończ" : "Exit";

        TopMenuEdit.Header = pl ? "_Edycja" : "_Edit";
        TmCopy.Header = pl ? "Kopiuj do drugiego panelu" : "Copy to opposite";
        TmMove.Header = pl ? "Przenieś do drugiego panelu" : "Move to opposite";
        TmCopyPath.Header = pl ? "Kopiuj pełną ścieżkę" : "Copy full path";
        TmSelAll.Header = pl ? "Zaznacz wszystko" : "Select all";
        TmSelPattern.Header = pl ? "Zaznacz wzorcem (*.jpg, >10MB)..." : "Select by pattern (*.jpg, >10MB)...";
        TmInvertSel.Header = pl ? "Odwróć zaznaczenie" : "Invert selection";
        TmMultiRename.Header = pl ? "Masowa zmiana nazw..." : "Multi-Rename tool...";

        TopMenuCmd.Header = pl ? "_Polecenia" : "_Commands";
        TmSearch.Header = pl ? "Szukaj plików..." : "Search files...";
        TmSync.Header = pl ? "Synchronizuj katalogi..." : "Sync directories...";
        TmCompare.Header = pl ? "Porównaj panele" : "Compare panels";
        TmDiff.Header = pl ? "Porównaj treść plików (L ↔ R)" : "Diff selected text files (L ↔ R)";
        TmDupes.Header = pl ? "Znajdź duplikaty (L + R)" : "Find duplicates (L + R)";
        TmImportPhotos.Header = pl ? "Import zdjęć z telefonu / karty SD..." : "Import photos from phone / SD...";
        TmAutoSync.Header = pl ? "Auto-Sync (co 60 s)" : "Toggle Auto-Sync (60s)";
        TmMacros.Header = pl ? "Własne makra / skrypty..." : "Custom Macros / Scripts...";
        TmSizes.Header = pl ? "Oblicz rozmiary folderów" : "Calculate folder sizes";
        TmTerm.Header = pl ? "Otwórz PowerShell tutaj" : "Open PowerShell here";

        TopMenuFile.Header = UiStrings.MenuFile;
        TopMenuEdit.Header = UiStrings.MenuEdit;
        TopMenuCmd.Header = UiStrings.MenuCmd;
        TmImportPhotos.Header = UiStrings.PhotoImport;
        TmUndo.Header = UiStrings.Undo;
        TmRedo.Header = UiStrings.Redo;

        TopMenuView.Header = UiStrings.MenuView;
        TmPreview.Header = UiStrings.PreviewPane;
        TmSidebar.Header = UiStrings.Sidebar;
        BtnSidebarToggle.ToolTip = $"{UiStrings.Sidebar} (Ctrl+Shift+L)";
        TmFlatView.Header = UiStrings.FlatView;
        TmHidden.Header = UiStrings.HiddenFiles;
        TmTheme.Header = UiStrings.ToggleTheme;
        TmIconStyle.Header = UiStrings.ToolbarIconsMenu;
        TmIconsColor.Header = UiStrings.IconsColor;
        TmIconsAccent.Header = UiStrings.IconsAccent;
        TmIconsMono.Header = UiStrings.IconsMono;
        TmRefresh.Header = UiStrings.Refresh;
        TmSwitch.Header = UiStrings.SwitchPanel;

        TopMenuNet.Header = UiStrings.MenuNet;
        TmSites.Header = UiStrings.SiteManager;
        TmSmb.Header = UiStrings.ConnectSmb;
        TopMenuOpt.Header = UiStrings.MenuOpt;
        TmSetup.Header = UiStrings.Setup;
        TmThemes.Header = UiStrings.Themes;

        TopMenuHelp.Header = UiStrings.MenuHelp;
        TmGuide.Header = UiStrings.FullGuide;
        TmKeys.Header = UiStrings.Shortcuts;
        TmCheckUpdates.Header = UiStrings.CheckUpdates;
        TmAbout.Header = UiStrings.About;

        BuildSidebar();

        foreach (var g in new[] { GridLeft, GridRight })
        {
            string[] keys = { "ColName", "ColExt", "ColSize", "ColMod", "ColAttr" };
            for (int i = 0; i < keys.Length; i++) g.Columns[i].Header = LocalizationService.T(keys[i]);
            g.Refresh();
        }
    }

    private void BtnToggleTheme_Click(object sender, RoutedEventArgs e) { ThemeService.Toggle(); SavePreferences(); }

    private void LoadPreferences()
    {
        try
        {
            if (!File.Exists(SettingsPath)) return;
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var raw in File.ReadAllLines(SettingsPath))
            {
                int eq = raw.IndexOf('=');
                if (eq > 0) map[raw.Substring(0, eq).Trim()] = raw.Substring(eq + 1).Trim();
            }
            if (map.TryGetValue("lang", out var lg) && !string.IsNullOrWhiteSpace(lg))
            {
                LocalizationService.SetLanguage(lg);
                CmbLanguage.SelectedValue = LocalizationService.CurrentCode;
            }
            // Up to now "dark" meant today's Dark Ocean
            if (map.TryGetValue("theme2", out var theme)) ThemeService.Apply(theme);
            else if (map.TryGetValue("theme", out var th)) ThemeService.Apply(th == "light" ? "light" : "ocean");
            if (map.TryGetValue("columns", out var cols))
            {
                var widths = cols.Split(',');
                for (int i = 1; i < GridLeft.Columns.Count && i < widths.Length; i++)
                    if (double.TryParse(widths[i], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double w) && w >= 36 && w <= 400)
                        GridLeft.Columns[i].Width = GridRight.Columns[i].Width = w;
            }
            if (map.TryGetValue("hidden", out var hd) && hd == "1") _showHidden = true;
            if (map.TryGetValue("confirmDelete", out var cd)) _confirmDelete = cd != "0";
            if (map.TryGetValue("tooltipDelay", out var td) && int.TryParse(td, out int ms) && ms >= 200) _tooltipDelayMs = ms;
            if (map.TryGetValue("bufferKb", out var bk) && int.TryParse(bk, out int kb) && kb >= 64) TransferService.BufferSizeKb = kb;
            if (map.TryGetValue("fontSize", out var fs) && double.TryParse(fs, out double fsv) && fsv >= 10 && fsv <= 18) { _listFontSize = fsv; GridLeft.FontSize = fsv; GridRight.FontSize = fsv; }
            if (map.TryGetValue("defaultSort", out var ds) && !string.IsNullOrWhiteSpace(ds)) _defaultSort = ds;
            if (map.TryGetValue("toolbarIcons", out var ti) && (ti == "color" || ti == "accent" || ti == "mono")) _toolbarIconStyle = ti;
            if (map.TryGetValue("left", out var lp) && Directory.Exists(lp)) _leftTabs[0].Path = lp;
            if (map.TryGetValue("right", out var rp) && Directory.Exists(rp)) _rightTabs[0].Path = rp;
        }
        catch { }
    }

    private static readonly object PreferencesLock = new();
    private static long _preferencesQueued;
    private static long _preferencesWritten;

    /// <param name="wait">Write before returning, for when the program is about to exit.</param>
    private void SavePreferences(bool wait = false)
    {
        var lines = new List<string>
        {
            $"lang={LocalizationService.CurrentCode}",
            $"theme={(ThemeService.IsDark ? "dark" : "light")}",
            $"theme2={ThemeService.Current}",
            "columns=" + string.Join(",", GridLeft.Columns.Select(c => c.Width.ToString("0", System.Globalization.CultureInfo.InvariantCulture))),
            $"hidden={(_showHidden ? "1" : "0")}",
            $"confirmDelete={(_confirmDelete ? "1" : "0")}",
            $"tooltipDelay={_tooltipDelayMs}",
            $"bufferKb={TransferService.BufferSizeKb}",
            $"fontSize={_listFontSize}",
            $"defaultSort={_defaultSort}",
            $"toolbarIcons={_toolbarIconStyle}"
        };
        if (_leftTabIdx >= 0 && _leftTabIdx < _leftTabs.Count && !_leftTabs[_leftTabIdx].IsRemote) lines.Add($"left={_leftTabs[_leftTabIdx].Path}");
        if (_rightTabIdx >= 0 && _rightTabIdx < _rightTabs.Count && !_rightTabs[_rightTabIdx].IsRemote) lines.Add($"right={_rightTabs[_rightTabIdx].Path}");

        long number = System.Threading.Interlocked.Increment(ref _preferencesQueued);
        void Write()
        {
            lock (PreferencesLock)
            {
                if (number < _preferencesWritten) return; // a newer state is already on disk
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
                    File.WriteAllLines(SettingsPath, lines);
                    _preferencesWritten = number;
                }
                catch { }
            }
        }
        if (wait) Write(); else _ = Task.Run(Write);
    }

    private void OnThemeChanged()
    {
        GridLeft.RefreshTheme();
        GridRight.RefreshTheme();
        ApplyToolbarIconStyle(_toolbarIconStyle);
    }

    private string _toolbarIconStyle = "color";
    private readonly Dictionary<System.Windows.Shapes.Path, Brush> _toolbarOrigBrushes = new();

    private void BtnIconStyle_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuItem mi && mi.Tag is string style)
        {
            _toolbarIconStyle = style;
            ApplyToolbarIconStyle(style);
            SavePreferences();
        }
    }

    private void ApplyToolbarIconStyle(string style)
    {
        TmIconsColor.IsChecked = style == "color";
        TmIconsAccent.IsChecked = style == "accent";
        TmIconsMono.IsChecked = style == "mono";

        if (!IsInitialized) return;
        var accentBrush = (Brush)FindResource("AccentBlue");
        var monoBrush = (Brush)FindResource("TextPrimary");

        Button[] btns = {
            BtnNewFolderTop, BtnSearch, BtnSites, BtnPhotosTop, BtnCompare, BtnSync,
            BtnMultiRename, BtnZip, BtnUnzip, BtnHash, BtnFolderSizes, BtnTerminal,
            BtnHidden, BtnToggleTheme, BtnPreviewPane
        };

        foreach (var b in btns)
        {
            if (b?.Content is System.Windows.Shapes.Path p)
            {
                if (!_toolbarOrigBrushes.ContainsKey(p) && p.Stroke != null)
                    _toolbarOrigBrushes[p] = p.Stroke;
                Brush target = style switch
                {
                    "accent" => accentBrush,
                    "mono" => monoBrush,
                    _ => _toolbarOrigBrushes.TryGetValue(p, out var orig) ? orig : monoBrush
                };
                p.Stroke = target;
                if (ReferenceEquals(b, BtnToggleTheme)) p.Fill = target;
            }
        }
    }

    private void Hyperlink_RequestNavigate(object sender, RequestNavigateEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); } catch { }
        e.Handled = true;
    }

    private async Task CaptureScreenshotsAsync(string outDir)
    {
        Directory.CreateDirectory(outDir);
        await Task.Delay(350);
        SavePng(Path.Combine(outDir, "01-dual-pane.png"));

        BtnCompare_Click(this, new RoutedEventArgs());
        GridLeft.Refresh(); GridRight.Refresh();
        await Task.Delay(250);
        SavePng(Path.Combine(outDir, "02-compare.png"));

        foreach (var it in _leftItems) it.CompareTag = "";
        foreach (var it in _rightItems) it.CompareTag = "";
        GridLeft.Refresh(); GridRight.Refresh();

        BtnTogglePreviewPane_Click(this, new RoutedEventArgs());
        var firstImg = _rightItems.FirstOrDefault(x => x.Extension.Equals("JPG", StringComparison.OrdinalIgnoreCase));
        if (firstImg != null) { GridRight.SelectedItem = firstImg; UpdateInlinePreview(firstImg); }
        await Task.Delay(300);
        SavePng(Path.Combine(outDir, "03-preview-pane.png"));

        BtnTogglePreviewPane_Click(this, new RoutedEventArgs());
        string theme = ThemeService.Current;
        ThemeService.Apply(ThemeService.IsDark ? "light" : "ocean");
        await Task.Delay(250);
        SavePng(Path.Combine(outDir, "04-light-mode.png"));
        ThemeService.Apply(theme);

        System.Windows.Application.Current.Shutdown();
    }

    private void SavePng(string path)
    {
        UpdateLayout();
        Dispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
        Dispatcher.Invoke(() => { }, DispatcherPriority.Render);
        var rtb = new RenderTargetBitmap(Math.Max(1, (int)ActualWidth), Math.Max(1, (int)ActualHeight), 96, 96, PixelFormats.Pbgra32);
        rtb.Render(this);
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(rtb));
        using var fs = File.Create(path);
        enc.Save(fs);
    }

    private enum UpdateStage { None, Preparing, Starting, Done }

    private UpdateStage _updateStage;
    private UpdateService.UpdateInfo? _pendingUpdate;

    private async Task CheckUpdatesSilentlyAsync()
    {
        var info = await UpdateService.CheckForUpdateAsync();
        if (!info.Available) return;
        _pendingUpdate = info;
        Dispatcher.Invoke(() =>
        {
            BtnUpdateAvailable.Content = $"⬆ v{info.LatestVersion}";
            BtnUpdateAvailable.Visibility = Visibility.Visible;
            ShowToast(UiStrings.Pick(
                $"New version v{info.LatestVersion} available — click the badge to update",
                $"Dostępna nowa wersja v{info.LatestVersion} — kliknij przycisk na górze, aby zaktualizować",
                $"Neue Version v{info.LatestVersion} verfügbar — oben klicken zum Aktualisieren",
                $"Nouvelle version v{info.LatestVersion} disponible — cliquez en haut pour mettre à jour",
                $"Nuova versione v{info.LatestVersion} disponibile — clicca in alto per aggiornare",
                $"Nueva versión v{info.LatestVersion} disponible — haz clic arriba para actualizar"));
        });
    }

    private async void BtnCheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        ShowToast(UiStrings.Pick("Checking for updates…", "Sprawdzanie aktualizacji…", "Suche nach Updates…", "Vérification des mises à jour…", "Ricerca aggiornamenti…", "Buscando actualizaciones…"));
        var info = await UpdateService.CheckForUpdateAsync();
        if (info.Available)
        {
            _pendingUpdate = info;
            BtnUpdateAvailable.Content = $"⬆ v{info.LatestVersion}";
            BtnUpdateAvailable.Visibility = Visibility.Visible;
            await PromptAndApplyUpdateAsync(info);
        }
        else if (!string.IsNullOrEmpty(info.Error))
        {
            DialogsService.ShowInfo(this,
                UiStrings.Pick("Update check failed", "Nie udało się sprawdzić aktualizacji", "Update-Prüfung fehlgeschlagen", "Échec de la vérification", "Controllo non riuscito", "Error al comprobar"),
                info.Error!, "⚠", "#F59E0B");
        }
        else
        {
            DialogsService.ShowInfo(this,
                "MarGib Files",
                UiStrings.Pick(
                    $"You are running the latest version (v{UpdateService.CurrentVersion}).",
                    $"Używasz najnowszej wersji (v{UpdateService.CurrentVersion}).",
                    $"Du verwendest die neueste Version (v{UpdateService.CurrentVersion}).",
                    $"Vous utilisez la dernière version (v{UpdateService.CurrentVersion}).",
                    $"Stai utilizzando l’ultima versione (v{UpdateService.CurrentVersion}).",
                    $"Estás usando la última versión (v{UpdateService.CurrentVersion})."),
                "✓", "#22C55E");
        }
    }

    private async void BtnUpdateAvailable_Click(object sender, RoutedEventArgs e)
    {
        if (_pendingUpdate != null)
            await PromptAndApplyUpdateAsync(_pendingUpdate);
    }

    private async Task PromptAndApplyUpdateAsync(UpdateService.UpdateInfo info)
    {
        if (_updateStage != UpdateStage.None) { ShowToast(FileWorkGate.BlockedMessage); return; }
        string title = UiStrings.Pick("Update available", "Dostępna aktualizacja", "Update verfügbar", "Mise à jour disponible", "Aggiornamento disponibile", "Actualización disponible");
        string msg = UiStrings.Pick(
            $"New version v{info.LatestVersion} is available (current: v{UpdateService.CurrentVersion}).\n\nDownload, replace this .exe, and restart automatically?\nAll your settings and open folders will be preserved.",
            $"Dostępna jest nowa wersja v{info.LatestVersion} (obecna: v{UpdateService.CurrentVersion}).\n\nPobrać, podmienić plik .exe i uruchomić ponownie automatycznie?\nWszystkie ustawienia i otwarte katalogi zostaną zachowane.",
            $"Neue Version v{info.LatestVersion} verfügbar (aktuell: v{UpdateService.CurrentVersion}).\n\nHerunterladen, .exe ersetzen und automatisch neu starten?\nAlle Einstellungen bleiben erhalten.",
            $"Nouvelle version v{info.LatestVersion} disponible (actuelle : v{UpdateService.CurrentVersion}).\n\nTélécharger, remplacer le fichier .exe et redémarrer automatiquement ?\nTous vos paramètres seront conservés.",
            $"Nuova versione v{info.LatestVersion} disponibile (attuale: v{UpdateService.CurrentVersion}).\n\nScaricare, sostituire il file .exe e riavviare automaticamente?\nTutte le impostazioni verranno mantenute.",
            $"Nueva versión v{info.LatestVersion} disponible (actual: v{UpdateService.CurrentVersion}).\n\n¿Descargar, reemplazar el archivo .exe y reiniciar automáticamente?\nSe conservarán todos tus ajustes.");

        if (!DialogsService.ShowConfirm(this, title, msg)) return;

        _updateStage = UpdateStage.Preparing;
        var (ok, err) = await UpdateService.DownloadAndApplyAsync(
            info,
            WaitUntilIdleAsync,
            () =>
            {
                SavePreferences(wait: true);
                _updateStage = UpdateStage.Starting;
                IsEnabled = false;
            },
            m => Dispatcher.Invoke(() => ShowToast(m)));
        if (ok)
        {
            _updateStage = UpdateStage.Done;
            System.Windows.Application.Current.Shutdown();
            return;
        }

        _updateStage = UpdateStage.None;
        IsEnabled = true;
        if (!ok)
        {
            DialogsService.ShowInfo(this,
                UiStrings.Pick("Update failed", "Aktualizacja nie powiodła się", "Update fehlgeschlagen", "Échec de la mise à jour", "Aggiornamento non riuscito", "Error al actualizar"),
                err, "⚠", "#EF4444");
        }
    }

    /// <summary>Waits until no file operation runs and no dialog, such as the text editor, is open.</summary>
    private async Task WaitUntilIdleAsync()
    {
        bool Busy() => !FileWorkGate.IsIdle || OwnedWindows.Count > 0;
        if (Busy())
        {
            ShowToast(UiStrings.Pick(
                "Update downloaded. It will be installed when copying ends and open windows are closed.",
                "Pobrano aktualizację. Zainstaluje się po zakończeniu kopiowania i zamknięciu otwartych okien.",
                "Update geladen. Es wird installiert, sobald das Kopieren endet und offene Fenster geschlossen sind.",
                "Mise à jour téléchargée. Elle sera installée après la fin des copies et la fermeture des fenêtres.",
                "Aggiornamento scaricato. Verrà installato al termine delle copie e alla chiusura delle finestre.",
                "Actualización descargada. Se instalará al terminar las copias y cerrar las ventanas abiertas.",
                "Update gedownload. Het wordt geïnstalleerd zodra het kopiëren klaar is en vensters gesloten zijn.",
                "Atualização transferida. Será instalada quando as cópias terminarem e as janelas forem fechadas.",
                "Aktualizace stažena. Nainstaluje se po dokončení kopírování a zavření otevřených oken.",
                "Оновлення завантажено. Воно встановиться після завершення копіювання та закриття вікон."));
        }
        while (Busy()) await Task.Delay(300);
    }

    private async Task EjectDriveAsync(string root)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        try
        {
            await Task.Run(() =>
            {
                var shellType = Type.GetTypeFromProgID("Shell.Application");
                if (shellType == null) return;
                object shell = Activator.CreateInstance(shellType)!;
                object? ns = shellType.InvokeMember("NameSpace", System.Reflection.BindingFlags.InvokeMethod, null, shell, new object[] { 17 });
                if (ns == null) return;
                object? driveItem = ns.GetType().InvokeMember("ParseName", System.Reflection.BindingFlags.InvokeMethod, null, ns, new object[] { root });
                driveItem?.GetType().InvokeMember("InvokeVerb", System.Reflection.BindingFlags.InvokeMethod, null, driveItem, new object[] { "Eject" });
            });
            await Task.Delay(700);
            await RefreshDrivesAsync(notify: false);
            ShowToast(pl ? $"⏏ Wysłano polecenie wysunięcia: {root.TrimEnd('\\')}" : $"⏏ Ejected: {root.TrimEnd('\\')}");
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
    }
}
