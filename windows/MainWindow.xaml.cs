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
using static MarGibFiles.Services.LocalizationService;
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
    private string _defaultSort = StartValues.Sort;
    private string _leftSortMember = "Modified";
    private System.ComponentModel.ListSortDirection _leftSortDir = System.ComponentModel.ListSortDirection.Descending;
    private string _rightSortMember = "Modified";
    private System.ComponentModel.ListSortDirection _rightSortDir = System.ComponentModel.ListSortDirection.Descending;

    private readonly List<PanelTabState> _leftTabs = new();
    private int _leftTabIdx;
    private readonly List<PanelTabState> _rightTabs = new();
    private int _rightTabIdx;

    private List<FileEntryItem> _leftItems = new();
    private List<FileEntryItem> _rightItems = new();

    private readonly DispatcherTimer _toastTimer = new() { Interval = TimeSpan.FromSeconds(3.0) };
    private readonly DispatcherTimer _autoSyncTimer = new() { Interval = TimeSpan.FromSeconds(60) };
    private bool _autoSyncEnabled;

    public MainWindow()
    {
        InitializeComponent();
        ServerQuestions.Listen();
        ServerDraft.Sent = OnDraftSent;

        _toastTimer.Tick += (_, _) => { _toastTimer.Stop(); ToastBorder.Visibility = Visibility.Collapsed; };
        _autoSyncTimer.Tick += async (_, _) =>
        {
            _autoSyncTimer.Stop();
            await SynchronizeByItselfAsync();
            if (_autoSyncEnabled) _autoSyncTimer.Start();
        };
        ListTransfers.ItemsSource = TransferService.Jobs;
        TransferService.Jobs.CollectionChanged += (_, _) => ShowTaskbarProgress();
        PhoneTasks.Started += async task =>
        {
            QueueBorder.Visibility = Visibility.Visible;
            await task.Ended;
            await RefreshDrivesAsync();
        };
        PhoneTasks.PanelTaskEnded += OnPhoneTaskEnded;

        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        _leftTabs.Add(new PanelTabState { Path = home });
        _rightTabs.Add(new PanelTabState { Path = Path.Combine(home, "Downloads") is var downloads && Directory.Exists(downloads) ? downloads : home });

        DefineCommands();
        foreach (var (button, id) in ToolbarButtons) Controls.Symbols.Learn(id, ((System.Windows.Shapes.Path)button.Content).Data);
        foreach (var g in new[] { GridLeft, GridRight })
        {
            g.TipProvider = FileSystemService.BuildHoverTooltip;
            g.TextInput += Grid_TextInput;
        }
        BuildContextMenu(isLeft: true);
        BuildContextMenu(isLeft: false);

        ThemeService.Changed += OnThemeChanged;
        LoadPreferences();
        (_leftSortMember, _leftSortDir) = (_rightSortMember, _rightSortDir) = ParseSortPreset(_defaultSort);
        ApplyLanguage();
        ApplyToolbarIconStyle(_toolbarIconStyle);
        PrepareStrip();
        ApplyBars();
        LanguageChanged += ApplyLanguage;
        EditorOptions.Changed += () => SavePreferences();
        GitOptions.Changed += () => SavePreferences();
        (LeftPathRow.Companion, RightPathRow.Companion) = (BtnLeftSame, BtnRightSame);

        WindowChromeHelper.AttachWorkAreaFix(this);
        WindowChromeHelper.AttachDeviceChangeHook(this, () => _ = RefreshDrivesAsync(notify: true), () => _ = RefreshPhonesAsync(), () => { foreach (var place in Places.Servers) place.Server.Renew(); });
        Closing += (_, e) =>
        {
            var phone = PhoneTasks.All.Find(t => t.IsRunning);
            bool hasOther = TransferService.Jobs.Any(j => !j.IsDone && !j.IsFailed && j.Operation != "Phone");
            // The old version must stay alive until the new one works, so that it can bring itself back
            if (_updateStage == UpdateStage.Starting) e.Cancel = true;
            else if (_updateStage != UpdateStage.Done && phone != null && !hasOther
                && !DialogsService.ShowConfirm(this, T("Photos from {0} are being copied.", phone.Job.PhoneName), T("Copying goes on by itself after the next start of the program."), yes: T("Quit"))) e.Cancel = true;
            else if (_updateStage != UpdateStage.Done && (hasOther || phone == null && !FileWorkGate.IsIdle)
                && !DialogsService.ShowConfirm(this, T("Files are still being copied."), T("Quitting cancels the transfer. Files copied so far stay."), yes: T("Cancel transfer and quit"))) e.Cancel = true;
            else if (_updateStage != UpdateStage.Done) SavePreferences(wait: true);
            System.Windows.Input.Mouse.Capture(null); // an open menu would keep the program running without a window
            if (!e.Cancel) { PhoneTasks.Close(); PhoneInPanel.ClearCache(); PhoneInPanel.ClearBackups(); ServerDraft.CloseAll(); ArchiveFiles.ClearAll(withMine: true); FilesOnDemand.Clear(); ShareCopy.Tidy(); }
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
            UpdateActiveBorder();
            if (ActiveGrid.SelectedIndex < 0) ActiveGrid.SelectedIndex = 0;
            FocusGridRow(ActiveGrid);

            _ = RefreshDrivesAsync();
            _ = RefreshPhonesAsync();
            _ = ServerDraft.OfferLeftAsync(this);
            _ = Task.Delay(10_000).ContinueWith(_ => ShareCopy.Tidy());

            Activated += (_, _) => { _leftGitView.State?.Ask(); _rightGitView.State?.Ask(); _ = ReadProjectsAsync(); };
            LookForUpdate();
            var again = new DispatcherTimer { Interval = TimeSpan.FromMinutes(10) };
            again.Tick += (_, _) => LookForUpdate();
            again.Start();
        };
    }

    private void OnThemeChanged()
    {
        GridLeft.RefreshTheme();
        GridRight.RefreshTheme();
        LeftBreadcrumbs.InvalidateVisual();
        RightBreadcrumbs.InvalidateVisual();
        LeftGit.InvalidateVisual();
        RightGit.InvalidateVisual();
        ApplyToolbarIconStyle(_toolbarIconStyle);
    }

    private PanelTabState ActiveTab => _leftActive ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
    private PanelTabState OppositeTab => _leftActive ? _rightTabs[_rightTabIdx] : _leftTabs[_leftTabIdx];
    private FileListView ActiveGrid => _leftActive ? GridLeft : GridRight;
    private List<FileEntryItem> ActiveItems => _leftActive ? _leftItems : _rightItems;

    private static List<FileEntryItem> GetSelectedItems(FileListView grid) =>
        grid.SelectedItems.Where(x => !x.IsParentEntry).ToList();

    internal void ShowToast(string msg)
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
        if (_folded == _leftActive) Unfold(); // the panel with the cursor is always open
        LeftPanelBorder.SetResourceReference(Border.BorderBrushProperty, _leftActive ? "AccentBlue" : "BorderSubtle");
        RightPanelBorder.SetResourceReference(Border.BorderBrushProperty, _leftActive ? "BorderSubtle" : "AccentBlue");
        GridLeft.IsActivePanel = _leftActive;
        GridRight.IsActivePanel = !_leftActive;
        UpdateGitButton();
        MarkSidebar();
        UpdateTitle();
    }

    private void RenderBreadcrumbs(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        (isLeft ? LeftBreadcrumbs : RightBreadcrumbs).Show(PathParts(tab), ArchivePlace.Shown(tab.Path));
        if (_folded == isLeft) ShowStrip();
    }

    private async void PathBar_PartClicked(object? sender, PathPart part) => await OpenPartAsync(ReferenceEquals(sender, LeftBreadcrumbs), part);

    private void PathBar_MoreClicked(object? sender, IReadOnlyList<PathPart> parts)
    {
        var menu = MenuBelow((UIElement)sender!);
        foreach (var part in parts) AddMenuItem(menu, part.Label, () => OpenPartAsync(ReferenceEquals(sender, LeftBreadcrumbs), part));
        menu.IsOpen = true;
    }

    private void PathBar_EmptyClicked(object? sender, EventArgs e) => EditPath(ReferenceEquals(sender, LeftBreadcrumbs));

    private async Task OpenPartAsync(bool isLeft, PathPart part)
    {
        _leftActive = isLeft;
        UpdateActiveBorder();
        await NavigateAsync(isLeft, part.Target);
        FocusGridRow(ActiveGrid);
    }

    private static List<PathPart> PathParts(PanelTabState tab)
    {
        var result = new List<PathPart>();
        if (tab.Place != null) return tab.Place.Parts(tab.Path).Select((p, i) => new PathPart(p.Name, p.Path) { IsArchive = tab.Place is ArchivePlace archive && i == archive.PartOfArchive }).ToList();
        string root = Path.GetPathRoot(tab.Path) ?? "";
        if (root.Length == 0) return result;
        result.Add(new PathPart(root.TrimEnd('\\'), root));
        string running = root;
        foreach (string part in tab.Path.Substring(root.Length).Split(new[] { '\\' }, StringSplitOptions.RemoveEmptyEntries))
            result.Add(new PathPart(part, running = Path.Combine(running, part)));
        return result;
    }

    /// <summary>
    /// A menu that begins under the left edge of a button. Windows itself puts menus to the left on computers with a touch
    /// screen that are set for the right hand, and then the menu of one panel would cover the other panel.
    /// </summary>
    private static ContextMenu MenuBelow(UIElement button) => new()
    {
        PlacementTarget = button, Placement = System.Windows.Controls.Primitives.PlacementMode.Custom,
        CustomPopupPlacementCallback = (_, target, _) => new[] { new System.Windows.Controls.Primitives.CustomPopupPlacement(new Point(0, target.Height), System.Windows.Controls.Primitives.PopupPrimaryAxis.Horizontal) }
    };

    private static MenuItem AddMenuItem(ItemsControl menu, string text, Func<Task> action, string gesture = "")
    {
        // A single underscore in a name would become an access key
        var mi = new MenuItem { Header = text.Replace("_", "__"), InputGestureText = gesture };
        mi.Click += async (_, _) => await action();
        menu.Items.Add(mi);
        return mi;
    }

    private void RenderTabs(bool isLeft)
    {
        var bar = isLeft ? LeftTabsBar : RightTabsBar;
        var tabs = isLeft ? _leftTabs : _rightTabs;
        int idx = isLeft ? _leftTabIdx : _rightTabIdx;
        bar.Visibility = tabs.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        string shown = string.Join("|", tabs.Select(x => x.Label)) + "|" + idx;
        if (bar.Tag as string == shown) return;
        bar.Tag = shown;
        bar.Children.Clear();
        if (tabs.Count < 2) return;

        for (int i = 0; i < tabs.Count; i++)
        {
            int cap = i;
            var close = new Button { Style = (Style)FindResource("TabClose"), ToolTip = $"{T("Close Tab")} (Ctrl+W)" };
            System.Windows.Automation.AutomationProperties.SetName(close, $"{T("Close Tab")}: {tabs[i].Label}");
            close.Click += async (_, e) =>
            {
                e.Handled = true; // the tab itself would be shown otherwise
                await CloseTabAsync(isLeft, cap);
            };
            var content = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            content.Children.Add(new TextBlock { Text = tabs[i].Label, MaxWidth = 170, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
            content.Children.Add(close);
            var btn = new Button
            {
                Content = content,
                Style = (Style)FindResource(i == idx ? "PrimaryButton" : "DriveChipButton"),
                Padding = new Thickness(10, 3, 5, 3),
                FontSize = 11.5,
                Margin = new Thickness(0, 0, 4, 2),
                Focusable = false,
                ToolTip = ArchivePlace.Shown(tabs[i].Path)
            };
            btn.Click += async (_, _) =>
            {
                if (isLeft) _leftTabIdx = cap; else _rightTabIdx = cap;
                await RefreshPanelAsync(isLeft, focusGrid: true);
            };
            btn.MouseUp += async (_, e) =>
            {
                if (e.ChangedButton == MouseButton.Middle) await CloseTabAsync(isLeft, cap);
            };
            System.Windows.Automation.AutomationProperties.SetName(btn, tabs[i].Label);
            AcceptFiles(btn, tabs[i].Path);
            if (i != idx) OpenWhenHeld(btn, isLeft, cap);
            btn.MouseRightButtonUp += (_, e) =>
            {
                e.Handled = true;
                var menu = new ContextMenu { PlacementTarget = btn }; // made only when it is wanted
                AddMenuItem(menu, T("Close Tab"), () => CloseTabAsync(isLeft, cap), "Ctrl+W");
                AddMenuItem(menu, T("Close Other Tabs"), () => CloseOtherTabsAsync(isLeft, cap));
                AddMenuItem(menu, T("Reopen Closed Tab"), ReopenTabAsync, "Ctrl+Shift+T").IsEnabled = _closedTabs.Count > 0;
                menu.IsOpen = true;
            };
            bar.Children.Add(btn);
        }
    }

    /// <summary>Files held over a tab for a while open it, to be let go in one of its folders.</summary>
    private void OpenWhenHeld(Button tab, bool isLeft, int index)
    {
        var held = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
        held.Tick += async (_, _) =>
        {
            held.Stop();
            if (isLeft) _leftTabIdx = index; else _rightTabIdx = index;
            await RefreshPanelAsync(isLeft);
        };
        // The preview events, because the others end where the files are accepted
        tab.PreviewDragEnter += (_, _) => held.Start();
        // Also told when the pointer goes over to the text inside
        tab.PreviewDragLeave += (_, e) => { if (tab.InputHitTest(e.GetPosition(tab)) == null) held.Stop(); };
        tab.PreviewDrop += (_, _) => held.Stop();
        tab.Unloaded += (_, _) => held.Stop();
    }

    private async Task CloseTabAsync(bool isLeft, int index)
    {
        var tabs = isLeft ? _leftTabs : _rightTabs;
        if (tabs.Count < 2 || index >= tabs.Count) return;
        _closedTabs.Push((isLeft, index, tabs[index]));
        tabs.RemoveAt(index);
        int current = isLeft ? _leftTabIdx : _rightTabIdx;
        if (index < current || current >= tabs.Count) current--;
        if (isLeft) _leftTabIdx = current; else _rightTabIdx = current;
        await RefreshPanelAsync(isLeft);
    }

    /// <summary>Tabs closed since the start, with their places and with where they had been before.</summary>
    private readonly Stack<(bool IsLeft, int Index, PanelTabState Tab)> _closedTabs = new();

    private async Task CloseOtherTabsAsync(bool isLeft, int index)
    {
        var tabs = isLeft ? _leftTabs : _rightTabs;
        for (int i = tabs.Count - 1; i >= 0; i--)
        {
            if (i == index) continue;
            _closedTabs.Push((isLeft, i, tabs[i]));
            tabs.RemoveAt(i);
        }
        if (isLeft) _leftTabIdx = 0; else _rightTabIdx = 0;
        await RefreshPanelAsync(isLeft, focusGrid: true);
    }

    private async Task ReopenTabAsync()
    {
        if (_closedTabs.Count == 0) return;
        var (isLeft, index, tab) = _closedTabs.Pop();
        var tabs = isLeft ? _leftTabs : _rightTabs;
        index = Math.Min(index, tabs.Count);
        tabs.Insert(index, tab);
        if (isLeft) _leftTabIdx = index; else _rightTabIdx = index;
        await RefreshPanelAsync(isLeft, focusGrid: true);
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
    private Comparison<FileEntryItem> Order(string member, System.ComponentModel.ListSortDirection dir)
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
        bool foldersFirst = _foldersFirst || member is "Name" or "Extension";
        int nameSign = member == "Name" ? sign : 1;
        return (a, b) =>
        {
            if (a.IsParentEntry != b.IsParentEntry) return a.IsParentEntry ? -1 : 1;
            if (a.IsFirst != b.IsFirst) return a.IsFirst ? -1 : 1;
            if (foldersFirst && a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
            int c = by(a, b);
            return c != 0 ? c * sign : names.Compare(a.Name, b.Name) * nameSign;
        };
    }

    /// <summary>After the default order was changed in the settings, all folders take it.</summary>
    private void RestoreDefaultSort()
    {
        _known.Clear();
        (_leftSortMember, _leftSortDir) = (_rightSortMember, _rightSortDir) = ParseSortPreset(_defaultSort);
        SortPanel(true);
        SortPanel(false);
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

    /// <summary>The cursor goes to the first match, so Enter opens it.</summary>
    private void FilterTyped(bool isLeft)
    {
        ApplyFilter(isLeft);
        var grid = List(isLeft);
        if ((isLeft ? TxtLeftFilter : TxtRightFilter).Text.Trim().Length == 0 || grid.IsMarking || grid.SelectedItem is { IsParentEntry: false }) return;
        for (int i = 0; i < grid.Items.Count; i++)
            if (!grid.Items[i].IsParentEntry) { grid.SelectedIndex = i; return; }
    }

    private void ApplyFilter(bool isLeft) => ShowItems(isLeft, isNewFolder: false, "");

    private void ShowItems(bool isLeft, bool isNewFolder, string message)
    {
        var src = isLeft ? _leftItems : _rightItems;
        string q = (isLeft ? TxtLeftFilter : TxtRightFilter).Text.Trim();
        var shown = OnlyMedia(isLeft, src);
        if (q.Length > 0)
        {
            bool pattern = q.IndexOfAny(new[] { '*', '?', '>', '<' }) >= 0;
            shown = shown.FindAll(x => x.IsParentEntry || (pattern ? ProToolsService.MatchesPattern(x, q) : x.Name.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0));
            if (shown.Count == 0 || (shown.Count == 1 && shown[0].IsParentEntry))
                message = T("Nothing matches the filter.");
        }
        (isLeft ? GridLeft : GridRight).SetItems(shown, isNewFolder, message);
    }

    private async void UpdatePanelFooter(bool isLeft)
    {
        var tab = Tab(isLeft);
        var grid = List(isLeft);
        int folders = 0, files = 0, selected = 0, all = isLeft ? _leftItems.Count : _rightItems.Count;
        long total = 0, chosen = 0;
        foreach (var it in grid.Items)
        {
            if (it.IsParentEntry) { all--; continue; }
            if (it.IsDirectory) folders++; else files++;
            total += Math.Max(0, it.SizeBytes);
            if (!grid.IsSelected(it)) continue;
            selected++;
            chosen += Math.Max(0, it.SizeBytes);
        }
        string size = FileEntryItem.FormatBytes(total), text = T("Folders: {0}, files: {1} · {2}", folders, files, size);
        if (folders + files < all) text = T("Shown: {0}, Esc clears the filter · {1}", folders + files, size);
        if (selected > 1) text = T("Selected {0} ({1}) · {2}", selected, FileEntryItem.FormatBytes(chosen), text);
        (isLeft ? TxtLeftStatus : TxtRightStatus).Text = text + GitFooter(isLeft);

        var free = isLeft ? TxtLeftFree : TxtRightFree;
        if (tab.Place != null) { free.Text = tab.Place.Footer(tab.Path); return; }
        string path = tab.Path, amount = await Task.Run(() => FileSystemService.GetDriveFreeText(path));
        if (Tab(isLeft).Path == path) free.Text = amount.Length > 0 ? T("Free {0}", amount) : "";
    }

    private async void Grid_ItemMiddleClicked(object? sender, FileEntryItem item)
    {
        if (item.IsDirectory) await AddTabAsync(ReferenceEquals(sender, GridLeft), item.FullPath);
    }

    private void Grid_ColumnsResized(object? sender, EventArgs e)
    {
        if (sender is not FileListView from) return;
        var to = ReferenceEquals(from, GridLeft) ? GridRight : GridLeft;
        for (int i = 1; i < from.Columns.Count; i++) to.Columns[i].Width = from.Columns[i].Width;
        to.Refresh();
        SavePreferences();
    }


    private void LeftPanel_MouseDown(object sender, MouseButtonEventArgs e) { _leftActive = true; UpdateActiveBorder(); }
    private void RightPanel_MouseDown(object sender, MouseButtonEventArgs e) { _leftActive = false; UpdateActiveBorder(); }
    private void GridLeft_GotFocus(object sender, RoutedEventArgs e) { _leftActive = true; UpdateActiveBorder(); }
    private void GridRight_GotFocus(object sender, RoutedEventArgs e) { _leftActive = false; UpdateActiveBorder(); }
    private void GridLeft_SelectionChanged(object? sender, EventArgs e) { UpdatePanelFooter(true); if (_leftActive) UpdateInlinePreview(GridLeft.SelectedItem); }
    private void GridRight_SelectionChanged(object? sender, EventArgs e) { UpdatePanelFooter(false); if (!_leftActive) UpdateInlinePreview(GridRight.SelectedItem); }
    private void TxtLeftFilter_TextChanged(object sender, TextChangedEventArgs e) => FilterTyped(true);
    private void TxtRightFilter_TextChanged(object sender, TextChangedEventArgs e) => FilterTyped(false);

    private async void BtnLeftUp_Click(object sender, RoutedEventArgs e) => await GoUpAsync(true);
    private async void BtnRightUp_Click(object sender, RoutedEventArgs e) => await GoUpAsync(false);
    private async void BtnLeftBack_Click(object sender, RoutedEventArgs e) => await GoBackAsync(true);
    private async void BtnRightBack_Click(object sender, RoutedEventArgs e) => await GoBackAsync(false);
    private async void BtnLeftForward_Click(object sender, RoutedEventArgs e) => await GoForwardAsync(true);
    private async void BtnRightForward_Click(object sender, RoutedEventArgs e) => await GoForwardAsync(false);

    private void BtnLeftBookmark_Click(object sender, RoutedEventArgs e) => ShowBookmarksMenu(true);
    private void BtnRightBookmark_Click(object sender, RoutedEventArgs e) => ShowBookmarksMenu(false);

    private void ShowBookmarksMenu(bool isLeft)
    {
        var tab = Tab(isLeft);
        var menu = new ContextMenu { PlacementTarget = isLeft ? BtnLeftStar : BtnRightStar, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        var bookmarks = PowerFeaturesService.LoadBookmarks();
        foreach (string path in bookmarks) AddMenuItem(menu, ArchivePlace.Shown(path), () => NavigateAsync(isLeft, path));
        if (bookmarks.Count > 0) menu.Items.Add(new Separator());
        AddMenuItem(menu, T(bookmarks.Contains(tab.Path, StringComparer.OrdinalIgnoreCase) ? "Remove This Folder from Bookmarks" : "Bookmark This Folder"), () =>
        {
            ToggleBookmark(tab.Path);
            return Task.CompletedTask;
        });
        menu.IsOpen = true;
    }

    private void ToggleBookmark(string path)
    {
        PowerFeaturesService.ToggleBookmark(path);
        BuildSidebar();
        UpdateNavButtons(true, Tab(true));
        UpdateNavButtons(false, Tab(false));
    }

    /// <summary>Refresh asked for by the user: also counts folder sizes again.</summary>
    private async Task ReloadAsync(bool isLeft)
    {
        var tab = isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
        if (!tab.IsRemote) FileSystemService.ForgetSizesIn(tab.Path);
        (tab.Place as ServerPlace)?.MayConnect();
        await RefreshPanelAsync(isLeft);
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
        // From search results and from the list of all files "up" means back to the folder itself
        if (View(isLeft).IsFlat || View(isLeft).IsResults)
        {
            View(isLeft).IsFlat = false;
            await RefreshPanelAsync(isLeft, focusGrid: true);
            return;
        }
        if (tab.Place != null)
        {
            if (tab.Place.Above(tab.Path) is not { } above) return;
            tab.BackStack.Push(tab.Path);
            tab.Path = above.Path;
            await RefreshPanelAsync(isLeft, focusGrid: true, selectName: above.Select);
            return;
        }
        string leavingName = Path.GetFileName(tab.Path.TrimEnd('\\'));
        var p = Directory.GetParent(tab.Path);
        if (p != null)
        {
            tab.BackStack.Push(tab.Path);
            tab.ForwardStack.Clear();
            tab.Path = p.FullName;
            await RefreshPanelAsync(isLeft, focusGrid: true, selectName: leavingName);
        }
    }

    // ── Path, filter and disk of a panel ──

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
        box.Text = ArchivePlace.Shown(tab.Path);
        box.Visibility = Visibility.Visible;
        (isLeft ? LeftPathRow : RightPathRow).Visibility = Visibility.Hidden;
        box.Focus();
        box.SelectAll();
    }

    private void ClosePathBox(bool isLeft)
    {
        (isLeft ? TxtLeftPath : TxtRightPath).Visibility = Visibility.Collapsed;
        (isLeft ? LeftPathRow : RightPathRow).Visibility = Visibility.Visible;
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
        if (tab.Place is ServerPlace { Refusal: null } server && path[0] == '/') path = server.PathOf(path);
        if (Places.Of(path) != null) { await NavigateAsync(isLeft, path); return; }
        if (path.Length == 2 && path[1] == ':') path += "\\";
        if (await InArchiveAsync(path) is { } inside) { await NavigateAsync(isLeft, inside); FocusGridRow(grid); return; }
        string? select = null;
        if (await Task.Run(() => File.Exists(path))) { select = Path.GetFileName(path); path = Path.GetDirectoryName(path)!; }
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
    private async void ShowDriveMenu(bool isLeft)
    {
        _leftActive = isLeft;
        UpdateActiveBorder();
        var grid = isLeft ? GridLeft : GridRight;
        grid.Focus(); // a closed menu gives the keyboard back to where it was
        var tab = Tab(isLeft);
        var menu = MenuBelow(isLeft ? BtnLeftDrive : BtnRightDrive);
        foreach (var d in _drives)
        {
            var item = AddMenuItem(menu, d.Label.Length > 0 ? $"{d.Letter}  {d.Label}" : d.Letter, () => Go(d.Root), FreeText(d));
            item.Tag = d.Root;
            item.IsChecked = !tab.IsRemote && tab.Path.StartsWith(d.Root, StringComparison.OrdinalIgnoreCase);
        }
        if (Places.Phones.Any()) menu.Items.Add(new Separator());
        foreach (var phone in Places.Phones)
            AddMenuItem(menu, phone.Title, () => Go(PhoneInPanel.PathOf(phone.Serial))).IsChecked = tab.Place == phone;
        if (Places.Servers.Any()) menu.Items.Add(new Separator());
        foreach (var server in Places.Servers)
            AddMenuItem(menu, server.Title, () => Go(server.Home)).IsChecked = tab.Place == server;
        menu.IsOpen = true;

        // The menu is there at once with what is known, and the numbers come when the disks answer
        await RefreshDrivesAsync();
        foreach (var item in menu.Items.OfType<MenuItem>())
            if (_drives.FirstOrDefault(d => d.Root == item.Tag as string) is { } now) item.InputGestureText = FreeText(now);

        async Task Go(string path)
        {
            await NavigateAsync(isLeft, path);
            FocusGridRow(grid);
        }
        static string FreeText(DriveEntry d) => d.Total > 0 ? T("Free {0}", FileEntryItem.FormatBytes(d.Free)) : "";
    }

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
            await NavigateAsync(isLeft, item.FullPath);
            FocusGridRow(grid);
            return;
        }
        if (await OpensAsFolderAsync(item)) { await EnterArchiveAsync(isLeft, item); return; }
        if (tab.Place is ArchivePlace archive) { await OpenFromArchiveAsync(archive, item); return; }
        if (tab.Place is ServerPlace { Refusal: null } server) { await OpenFromServerAsync(this, server, item); return; }
        if (tab.Place != null) { await LookAsync(); return; }
        OpenWithWindows(item.FullPath);
    }

    private string _typed = "";
    private DateTime _typedAt;

    /// <summary>Typing letters or digits in the list starts filtering, in every alphabet and keyboard layout.</summary>
    private void Grid_TextInput(object sender, TextCompositionEventArgs e)
    {
        if (e.Text.Length == 0 || !char.IsLetterOrDigit(e.Text[0])) return;
        if (!_typingFilters)
        {
            // Quick typing looks for a longer beginning of a name
            _typed = DateTime.UtcNow - _typedAt < TimeSpan.FromSeconds(1) ? _typed + e.Text : e.Text;
            _typedAt = DateTime.UtcNow;
            var hit = ActiveGrid.Items.FirstOrDefault(x => x.Name.StartsWith(_typed, StringComparison.CurrentCultureIgnoreCase));
            if (hit != null) ActiveGrid.SelectedItem = hit;
            e.Handled = true;
            return;
        }
        var box = OpenFilter(_leftActive);
        box.Text += e.Text;
        box.CaretIndex = box.Text.Length;
        e.Handled = true;
    }



    private void BtnCancelJob_Click(object sender, RoutedEventArgs e) { if (sender is Button b && b.Tag is TransferJob job) job.Cts.Cancel(); }
    private void BtnPauseJob_Click(object sender, RoutedEventArgs e) { if (sender is Button b && b.Tag is TransferJob job) job.IsPaused = !job.IsPaused; }


    private void BtnClearDoneJobs_Click(object sender, RoutedEventArgs e)
    {
        foreach (var done in TransferService.Jobs.Where(j => j.IsDone || j.IsFailed).ToList())
            TransferService.Jobs.Remove(done);
        if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
    }
    private void BtnHideQueue_Click(object sender, RoutedEventArgs e) => QueueBorder.Visibility = Visibility.Collapsed;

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



    private enum UpdateStage { None, Preparing, Starting, Done }

    private DispatcherTimer? _taskbarTimer;

    /// <summary>The button of the program on the taskbar shows how far all transfers are together.</summary>
    private void ShowTaskbarProgress()
    {
        TaskbarItemInfo ??= new System.Windows.Shell.TaskbarItemInfo();
        if (_taskbarTimer == null)
        {
            _taskbarTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
            _taskbarTimer.Tick += (_, _) => ShowTaskbarProgress();
        }
        var working = TransferService.Jobs.Where(j => !j.IsDone && !j.IsFailed).ToList();
        _taskbarTimer.IsEnabled = working.Count > 0;
        TaskbarItemInfo.ProgressState = working.Count == 0 ? System.Windows.Shell.TaskbarItemProgressState.None
            : working.All(j => j.IsPaused) ? System.Windows.Shell.TaskbarItemProgressState.Paused : System.Windows.Shell.TaskbarItemProgressState.Normal;
        if (working.Count > 0) TaskbarItemInfo.ProgressValue = working.Average(j => j.Percent) / 100;
    }

    private UpdateStage _updateStage;
    private List<Release>? _pendingUpdate;

    /// <summary>When a place has answered last; null when that has to be tried again soon.</summary>
    private Stopwatch? _sinceCheck;

    /// <summary>Asks all chosen places at once.</summary>
    /// <returns>Whether any has answered, and what each has when there are several, as a copy can be older than the rest.</returns>
    private async Task<(List<Release> Found, bool HasAnswer, string Each)> FindUpdateAsync()
    {
        var answers = await Task.WhenAll(UpdateOptions.Places.Select(p => Releases.AskAsync(p, UpdateOptions.OwnServer)));
        // The choice can have changed meanwhile
        var found = Releases.After(UpdateService.CurrentVersion, answers.Select(a => a.Newest)).Where(r => UpdateOptions.Uses(r.Place)).ToList();
        bool hasAnswer = answers.Any(a => a.HasAnswer);
        if (hasAnswer) _sinceCheck = Stopwatch.StartNew();
        if (found.Count > 0) ShowUpdateButton(found);
        return (found, hasAnswer, answers.Length > 1 ? "\n" + string.Join("\n", answers.Select(a => $"{UpdateService.NameOf(a.Place)}: {a.Newest?.Version ?? "–"}")) : "");
    }

    /// <summary>Every six hours. When no place answers, it says nothing and tries again after ten minutes.</summary>
    private void LookForUpdate()
    {
        if (_checkUpdates && _pendingUpdate == null && UpdateOptions.Places.Count > 0 && !(_sinceCheck?.Elapsed < TimeSpan.FromHours(6))) _ = FindUpdateAsync();
    }

    /// <summary>After another choice of places.</summary>
    private void OnUpdatePlacesChanged()
    {
        _sinceCheck = null;
        _pendingUpdate?.RemoveAll(r => !UpdateOptions.Uses(r.Place) || r.Place == ReleasePlace.Own);
        if (_pendingUpdate is not { Count: 0 }) return;
        _pendingUpdate = null;
        BtnUpdateAvailable.Visibility = Visibility.Collapsed;
    }

    private void ShowUpdateButton(List<Release> found)
    {
        _pendingUpdate = found;
        BtnUpdateAvailable.Content = "⬆ " + T("Update and Restart");
        BtnUpdateAvailable.ToolTip = T("MarGib Files {0} is available.", found[0].Version);
        BtnUpdateAvailable.Visibility = Visibility.Visible;
    }

    private async void BtnCheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (UpdateOptions.Places.Count == 0) { ShowProblem(T("Check for Updates…"), T("No place is selected, so MarGib Files does not look for new versions.")); return; }
        ShowToast(T("Looking for a new version…"));
        var (found, hasAnswer, each) = await FindUpdateAsync();
        ToastBorder.Visibility = Visibility.Collapsed;
        if (found.Count > 0) await PromptAndApplyUpdateAsync(found, each);
        else if (!hasAnswer) ShowProblem(T("Check for Updates…"), T("New versions cannot be checked now. Try again later."));
        else DialogsService.ShowInfo(this, T("Check for Updates…"), T("You have the newest version, {0}.", UpdateService.CurrentVersion) + each, "✓", "#22C55E");
    }

    private async void BtnUpdateAvailable_Click(object sender, RoutedEventArgs e)
    {
        if (_pendingUpdate != null) await PromptAndApplyUpdateAsync(_pendingUpdate);
    }

    private async Task PromptAndApplyUpdateAsync(List<Release> found, string each = "")
    {
        if (_updateStage != UpdateStage.None) { ShowToast(FileWorkGate.BlockedMessage); return; }
        if (!DialogsService.ShowConfirm(this, T("MarGib Files {0} is available.", found[0].Version), T("You have version {0}. Folders, tabs, theme and settings stay.", UpdateService.CurrentVersion) + each, yes: T("Update and Restart"))) return;

        _updateStage = UpdateStage.Preparing;
        var (ok, err) = await UpdateService.InstallAsync(
            found,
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
        DialogsService.ShowInfo(this, T("MarGib Files was not updated."), err, "✕", "#EF4444");
    }

    /// <summary>Waits until no file operation runs and no dialog, such as the text editor, is open.</summary>
    private async Task WaitUntilIdleAsync()
    {
        bool Busy() => !FileWorkGate.IsIdle || OwnedWindows.Count > 0;
        if (Busy())
        {
            ShowToast(T("Update downloaded. It will be installed when copying ends and open windows are closed."));
        }
        while (Busy()) await Task.Delay(300);
    }

    private async Task EjectDriveAsync(string root)
    {
        // An open list of the disk would keep it in use
        foreach (bool isLeft in new[] { true, false })
            if (!Tab(isLeft).IsRemote && Tab(isLeft).Path.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                await NavigateAsync(isLeft, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        try
        {
            await Task.Run(() =>
            {
                var type = Type.GetTypeFromProgID("Shell.Application")!;
                object shell = Activator.CreateInstance(type)!;
                const System.Reflection.BindingFlags call = System.Reflection.BindingFlags.InvokeMethod;
                object? computer = type.InvokeMember("NameSpace", call, null, shell, new object[] { 17 });
                object? disk = computer?.GetType().InvokeMember("ParseName", call, null, computer, new object[] { root });
                disk?.GetType().InvokeMember("InvokeVerb", call, null, disk, new object[] { "Eject" });
            });
            await Task.Delay(700);
            await RefreshDrivesAsync();
        }
        catch (System.Reflection.TargetInvocationException ex) { ShowToast(ex.InnerException?.Message ?? ex.Message); }
    }
}
