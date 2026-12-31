using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using SortDirection = System.ComponentModel.ListSortDirection;

namespace MarGibFiles;

/// <summary>Opening and refreshing folders in the panels.</summary>
public partial class MainWindow
{
    /// <summary>What a panel shows and what it is waiting for.</summary>
    private sealed class PanelView
    {
        public int Load;                     // grows with every opening, so late answers are recognized
        public bool Waiting;
        public string Key = "";              // the place that is on screen
        public PanelTabState? Tab;           // the tab it belongs to
        public string Path = "";
        public bool IsFlat;                  // all files from subfolders in one list
        public bool IsResults;               // files found by searching
        public CancellationTokenSource? Sizes;
        public FileSystemWatcher? Watcher;
        public DispatcherTimer? WatchDelay;
    }

    /// <summary>A folder seen before: its rows and where the cursor was.</summary>
    private sealed class KnownFolder
    {
        public List<FileEntryItem> Items = new();
        public string Member = "";
        public SortDirection Direction;
        public bool Hidden;
        public string? Cursor;
        public double Scroll;
        public long Used;
    }

    private const int MaxKnownFolders = 80, MaxKnownRows = 150_000;
    private readonly PanelView _leftView = new(), _rightView = new();
    private readonly Dictionary<string, KnownFolder> _known = new(StringComparer.OrdinalIgnoreCase);
    private long _knownClock;

    private PanelView View(bool isLeft) => isLeft ? _leftView : _rightView;
    private PanelTabState Tab(bool isLeft) => isLeft ? _leftTabs[_leftTabIdx] : _rightTabs[_rightTabIdx];
    private FileListView List(bool isLeft) => isLeft ? GridLeft : GridRight;
    private (string Member, SortDirection Direction) Sorting(bool isLeft) => isLeft ? (_leftSortMember, _leftSortDir) : (_rightSortMember, _rightSortDir);
    /// <summary>For the lists that are known. On servers "a" and "A" are two folders, although the keys are compared without capital letters.</summary>
    private static string KeyOf(PanelTabState tab) => tab.Place is ServerPlace ? $"{tab.Path}|{tab.Path.GetHashCode()}" : tab.Path;

    /// <summary>A typed path can hold a character that no name has, or a name that is too long: every question about it ends with an error.</summary>
    private static bool IsPossible(string path)
    {
        try { Path.GetPathRoot(path); return true; }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return false; }
    }

    private async Task NavigateAsync(bool isLeft, string path, bool recordHistory = true)
    {
        if (Places.Of(path) == null && !IsPossible(path)) { ShowToast(T("The folder is no longer there: {0}", path.Length > 80 ? path.Substring(0, 80) + "…" : path)); return; }
        var tab = Tab(isLeft);
        if (recordHistory && tab.Path.Length > 0 && !string.Equals(tab.Path, path, tab.IsRemote ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase))
        {
            tab.BackStack.Push(tab.Path);
            tab.ForwardStack.Clear();
        }
        tab.Path = path;
        (tab.Place as ServerPlace)?.MayConnect();
        await RefreshPanelAsync(isLeft);
    }

    /// <summary>
    /// Shows the folder of the current tab. A folder seen before appears at once, with the cursor where
    /// it was, and is compared with the disk in the background; the list changes only if the folder did.
    /// </summary>
    private async Task RefreshPanelAsync(bool isLeft, bool focusGrid = false, string? selectName = null, int? selectIndex = null)
    {
        var view = View(isLeft);
        var tab = Tab(isLeft);
        var grid = List(isLeft);
        view.Sizes?.Cancel();
        int load = ++view.Load;
        // A closed tab goes at once, also when the shown folder stays the same. For a new folder ShowFolder does it
        if (view.Tab != null && (view.Tab != tab || view.Path == tab.Path)) RenderTabs(isLeft);

        // Another folder or tab leaves the list of all files
        if (view.Tab != null && (view.Tab != tab || view.Path != tab.Path)) view.IsFlat = false;
        bool flat = view.IsFlat;
        string key = KeyOf(tab) + (flat ? "|*" : "");
        bool isNew = !key.Equals(view.Key, StringComparison.OrdinalIgnoreCase);
        if (isNew) RememberPlace(isLeft);
        _known.TryGetValue(key, out var known);
        if (known != null && (known.Hidden != _showHidden || flat)) known = null;
        (string Member, SortDirection Direction, string Cursor)? before = known == null && isNew && !flat && _lastTime.TryGetValue(key, out var last) ? last : null;
        if (before is { } start) { _lastTime.Remove(key); selectName ??= start.Cursor; }
        var (member, dir) = !isNew ? Sorting(isLeft) : known != null ? (known.Member, known.Direction) : before is { } b ? (b.Member, b.Direction) : PhoneInPanel.IsMedia(tab.Path) ? ("SizeBytes", SortDirection.Descending) : ParseSortPreset(_defaultSort);

        bool shown = !isNew;
        if (isNew && known != null)
        {
            foreach (var it in known.Items) it.CompareTag = "";
            ShowFolder(isLeft, tab, key, known.Items, member, dir, "", isNew: true);
            PlaceCursor(grid, selectName ?? known.Cursor, selectIndex, selectName == null ? known.Scroll : null);
            UpdatePanelFooter(isLeft);
            if (focusGrid) FocusGridRow(grid);
            shown = true;
        }

        view.Waiting = true;
        _ = ShowBusyLaterAsync(isLeft, load, tab.Path);
        List<FileEntryItem> items;
        string message = "";
        if (tab.Place is { } place && !flat)
        {
            using var cancel = new CancellationTokenSource();
            (items, message) = await place.ListAsync(tab.Path, n => { if (load != view.Load) cancel.Cancel(); }, cancel.Token);
            if (load == view.Load && place is ServerPlace { IsServer: false } fixedPlace && await Task.Run(() => fixedPlace.Instead(tab.Path)) is { } now && load == view.Load)
            {
                ShowToast(message);
                await NavigateAsync(isLeft, now, recordHistory: false);
                return;
            }
            // A server can also be connected by going back to it, or by a bookmark
            if (place is ServerPlace { Server.IsOpen: true, IsServer: true } server && _sidebarRows.All(r => r.Path != server.Home)) BuildSidebar();
            if (!_showHidden) items.RemoveAll(x => x.IsHidden);
            items.Sort(Order(member, dir));
        }
        else if (flat)
        {
            var order = Order(member, dir);
            string folder = tab.Path;
            try { items = await Task.Run(() => { var all = FileSystemService.ListFlat(folder, _showHidden, () => load != view.Load); all.Sort(order); return all; }); }
            catch (System.ComponentModel.Win32Exception ex) { (items, message) = (new(), ex.Message); }
        }
        else
        {
            var (list, error) = await FileSystemService.ListDirectoryAsync(tab.Path, _showHidden, Order(member, dir));
            items = list;
            message = error ?? "";
        }
        if (load != view.Load) return; // something newer was opened, or Esc was pressed
        view.Waiting = false;
        grid.SetBusy("");

        var old = isLeft ? _leftItems : _rightItems;
        if (tab.Place is ServerPlace { IsAway: true } && shown && old.Any(x => !x.IsParentEntry))
        {
            ShowAway(isLeft, true, message);
            if (focusGrid) FocusGridRow(grid);
            return;
        }
        // The user may have sorted the list while the disk was being read
        if (shown && Sorting(isLeft) != (member, dir))
        {
            (member, dir) = Sorting(isLeft);
            items.Sort(Order(member, dir));
        }
        if (!shown || message.Length > 0 || !await Task.Run(() => SameContent(old, items)))
        {
            if (load != view.Load) return;
            var kept = shown ? new HashSet<string>(grid.SelectedItems.Select(x => x.Name), StringComparer.OrdinalIgnoreCase) : null;
            string? cursor = shown && grid.SelectedIndex >= 0 && grid.SelectedIndex < grid.Items.Count ? grid.Items[grid.SelectedIndex].Name : null;
            int index = grid.SelectedIndex;
            double scroll = grid.ScrollOffset;
            ShowFolder(isLeft, tab, key, items, member, dir, message, isNew: !shown);
            if (kept is { Count: > 1 } && selectName == null) grid.SetSelection(grid.Items.Where(x => kept.Contains(x.Name)));
            else PlaceCursor(grid, selectName ?? cursor, selectIndex ?? (shown ? index : null), shown && selectName == null ? scroll : null);
        }
        else if (selectName != null) PlaceCursor(grid, selectName, selectIndex, null);
        ShowAway(isLeft, tab.Place is ServerPlace { IsAway: true });
        UpdatePanelFooter(isLeft);
        if (focusGrid) FocusGridRow(grid);

        _ = LookForGitAsync(isLeft);
        KeepArchives();
        if (message.Length > 0) { _known.Remove(key); return; }
        CompareWithLook(isLeft);
        if (flat) { StopWatching(view); return; }
        Remember(key, isLeft);
        if (tab.IsRemote) { StopWatching(view); return; }
        CountFolderSizes(isLeft, tab.Path, isLeft ? _leftItems : _rightItems);
        Watch(isLeft, tab.Path);
        if (isNew) { SavePreferences(); UpdateTitle(); }
    }

    private void ShowFolder(bool isLeft, PanelTabState tab, string key, List<FileEntryItem> items, string member, SortDirection dir, string message, bool isNew)
    {
        if (isLeft) { _leftItems = items; _leftSortMember = member; _leftSortDir = dir; }
        else { _rightItems = items; _rightSortMember = member; _rightSortDir = dir; }
        var view = View(isLeft);
        view.Key = key;
        view.Tab = tab;
        view.Path = tab.Path;
        view.IsResults = false;
        if (_comparing) _ = MarkDifferencesAsync();

        RenderTabs(isLeft);
        RenderBreadcrumbs(isLeft);
        MoveGit(isLeft, tab);
        ShowSite(isLeft);
        RenderMediaBar(isLeft);
        UpdateNavButtons(isLeft, tab);
        MarkSidebar();
        UpdateTitle();
        List(isLeft).SetSort(member, dir == SortDirection.Descending);
        if (message.Length == 0 && !items.Any(x => !x.IsParentEntry))
            message = T("This folder is empty.");
        if (isNew) ClearFilter(isLeft);
        ShowItems(isLeft, isNew, message);
        Linger(isLeft);
        FolderShown?.Invoke();
    }

    private static void PlaceCursor(FileListView grid, string? name, int? index, double? scroll)
    {
        if (grid.Items.Count == 0) return;
        int target = -1;
        if (!string.IsNullOrEmpty(name))
            for (int i = 0; i < grid.Items.Count; i++)
                if (grid.Items[i].Name == name) { target = i; break; }
                else if (target < 0 && grid.Items[i].Name.Equals(name, StringComparison.OrdinalIgnoreCase)) target = i;
        if (scroll is { } offset) grid.ScrollOffset = offset;
        grid.SelectedIndex = target >= 0 ? target : index ?? 0;
    }

    private static bool SameContent(List<FileEntryItem> a, List<FileEntryItem> b)
    {
        if (a.Count != b.Count) return false;
        for (int i = 0; i < a.Count; i++)
        {
            var x = a[i];
            var y = b[i];
            if (x.Name != y.Name || x.Modified != y.Modified || x.IsDirectory != y.IsDirectory || (!x.IsDirectory && x.SizeBytes != y.SizeBytes)
                || x.AttributesText != y.AttributesText || x.TagColor != y.TagColor || x.IsCloudOnly != y.IsCloudOnly) return false;
        }
        return true;
    }

    // ── Folders seen before ──

    private void Remember(string key, bool isLeft)
    {
        var (member, dir) = Sorting(isLeft);
        _known.TryGetValue(key, out var old);
        _known[key] = new KnownFolder
        {
            Items = isLeft ? _leftItems : _rightItems, Member = member, Direction = dir, Hidden = _showHidden,
            Cursor = old?.Cursor, Scroll = old?.Scroll ?? 0, Used = ++_knownClock
        };
        int rows = _known.Values.Sum(x => x.Items.Count);
        while (_known.Count > 2 && (_known.Count > MaxKnownFolders || rows > MaxKnownRows))
        {
            var oldest = _known.OrderBy(x => x.Value.Used).First();
            rows -= oldest.Value.Items.Count;
            _known.Remove(oldest.Key);
        }
    }

    /// <summary>The order and the cursor of the tabs when the program was closed, until each of them is shown.</summary>
    private readonly Dictionary<string, (string Member, SortDirection Direction, string Cursor)> _lastTime = new(StringComparer.OrdinalIgnoreCase);

    private (string Member, SortDirection Direction, string? Cursor)? LastPlace(bool isLeft, PanelTabState tab, bool isShown)
    {
        if (isShown && View(isLeft).Key.Equals(tab.Path, StringComparison.OrdinalIgnoreCase)) return (Sorting(isLeft).Member, Sorting(isLeft).Direction, List(isLeft).SelectedItem?.Name);
        if (_known.TryGetValue(tab.Path, out var known)) return (known.Member, known.Direction, known.Cursor);
        return _lastTime.TryGetValue(tab.Path, out var last) ? last : null;
    }

    /// <summary>Keeps the cursor and the order of the folder that is about to leave the screen.</summary>
    private void RememberPlace(bool isLeft)
    {
        if (!_known.TryGetValue(View(isLeft).Key, out var known)) return;
        var grid = List(isLeft);
        (known.Member, known.Direction) = Sorting(isLeft);
        known.Items = isLeft ? _leftItems : _rightItems;
        known.Cursor = grid.SelectedItem?.Name;
        known.Scroll = grid.ScrollOffset;
    }

    // ── A disk that does not answer ──

    private async Task ShowBusyLaterAsync(bool isLeft, int load, string path)
    {
        await Task.Delay(400);
        var view = View(isLeft);
        if (load != view.Load || !view.Waiting) return;
        string name = Path.GetFileName(ArchivePlace.Shown(path).TrimEnd('\\', '/')) is { Length: > 0 } n ? n : path;
        List(isLeft).SetBusy(T("Opening “{0}”…   Esc cancels", name));
    }

    /// <summary>Esc: stops waiting for a disk or server and stays in the folder that is on screen.</summary>
    private bool CancelOpening(bool isLeft)
    {
        var view = View(isLeft);
        if (!view.Waiting) return false;
        view.Load++; // the answer, if it ever comes, is ignored
        view.Waiting = false;
        List(isLeft).SetBusy("");
        var tab = Tab(isLeft);
        if (ReferenceEquals(tab, view.Tab) && view.Path.Length > 0 && tab.Path != view.Path)
        {
            if (tab.BackStack.Count > 0 && tab.BackStack.Peek().Equals(view.Path, StringComparison.OrdinalIgnoreCase)) tab.BackStack.Pop();
            tab.Path = view.Path;
            RenderBreadcrumbs(isLeft);
            UpdateNavButtons(isLeft, tab);
        }
        return true;
    }

    // ── Changes made by other programs ──

    private void Watch(bool isLeft, string path)
    {
        var view = View(isLeft);
        if (view.Watcher != null && view.Watcher.Path.TrimEnd('\\').Equals(path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return;
        StopWatching(view);
        int load = view.Load;
        _ = Task.Run(() =>
        {
            try
            {
                // An open watcher would keep a USB disk from being ejected
                string root = Path.GetPathRoot(path) ?? "";
                if (!root.StartsWith(@"\\", StringComparison.Ordinal) && new DriveInfo(root).DriveType is not (DriveType.Fixed or DriveType.Network)) return;
                var w = new FileSystemWatcher(path)
                {
                    NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size | NotifyFilters.LastWrite | NotifyFilters.Attributes
                };
                void Changed(object s, FileSystemEventArgs e) => Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() => RefreshSoon(isLeft, w)));
                w.Created += Changed;
                w.Deleted += Changed;
                w.Changed += Changed;
                w.Renamed += (s, e) => Changed(s, e);
                w.EnableRaisingEvents = true;
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    if (view.Load == load && view.Watcher == null) view.Watcher = w; else w.Dispose();
                }));
            }
            catch (Exception ex) when (ex is ArgumentException or IOException or UnauthorizedAccessException) { } // no notices from this disk
        });
    }

    private static void StopWatching(PanelView view)
    {
        var old = view.Watcher;
        view.Watcher = null;
        view.WatchDelay?.Stop();
        if (old != null) Task.Run(old.Dispose); // may wait for a disk that is gone
    }

    private void RefreshSoon(bool isLeft, FileSystemWatcher source)
    {
        var view = View(isLeft);
        if (!ReferenceEquals(view.Watcher, source)) return;
        if (view.WatchDelay == null)
        {
            view.WatchDelay = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(400) };
            view.WatchDelay.Tick += async (_, _) =>
            {
                view.WatchDelay.Stop();
                if (!view.Waiting && view.Tab == Tab(isLeft) && !view.Tab.IsRemote) await RefreshPanelAsync(isLeft);
            };
        }
        // Not restarted by further changes: during a long copy the list refreshes regularly
        if (!view.WatchDelay.IsEnabled) view.WatchDelay.Start();
    }

    // ── Folder sizes ──

    /// <summary>Counts folder sizes in the background, only on fast disks in this computer.</summary>
    private void CountFolderSizes(bool isLeft, string path, List<FileEntryItem> items)
    {
        if (!_autoSizes || _folded == isLeft || !items.Any(x => x.IsDirectory && !x.IsParentEntry && x.SizeBytes < 0)) return;
        var cts = new CancellationTokenSource();
        View(isLeft).Sizes = cts;
        var ct = cts.Token;
        _ = Task.Run(async () =>
        {
            await Task.Delay(250); // passing quickly through folders starts no counting
            if (ct.IsCancellationRequested || !FileSystemService.IsFastLocalDrive(path)) return;
            await FileSystemService.CalculateFolderSizesAsync(items, ct, () => Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() =>
            {
                if (ct.IsCancellationRequested) return;
                if (Sorting(isLeft).Member == "SizeBytes") SortPanel(isLeft);
                else List(isLeft).Refresh();
                UpdatePanelFooter(isLeft);
            })));
        });
    }

    private void UpdateNavButtons(bool isLeft, PanelTabState tab)
    {
        (isLeft ? BtnLeftBack : BtnRightBack).IsEnabled = tab.BackStack.Count > 0;
        (isLeft ? BtnLeftForward : BtnRightForward).IsEnabled = tab.ForwardStack.Count > 0;
        (isLeft ? BtnLeftUp : BtnRightUp).IsEnabled = tab.Place != null ? tab.Place.Above(tab.Path) != null : Path.GetPathRoot(tab.Path) != tab.Path;
        var star = isLeft ? LeftStarIcon : RightStarIcon;
        bool marked = Bookmarks.Has(tab.Path);
        if (marked) star.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, "AccentBlue");
        else star.ClearValue(System.Windows.Shapes.Shape.FillProperty);
    }

    private static void FocusGridRow(FileListView grid)
    {
        if (grid.SelectedItems.Count == 0) grid.SelectedIndex = Math.Max(0, grid.SelectedIndex);
        grid.ScrollToRow(grid.SelectedIndex);
        grid.Focus();
    }
}
