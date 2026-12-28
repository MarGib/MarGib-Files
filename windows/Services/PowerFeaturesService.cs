using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;

namespace MarGibFiles.Services;

/// <summary>Bookmarks, searching and synchronizing.</summary>
public static class PowerFeaturesService
{
    // ── Bookmarks ──

    private static string BookmarksPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "bookmarks.ini");

    private static List<string>? _bookmarks;

    /// <summary>Bookmarks are kept in memory, and a folder on a disk that is away now stays among them.</summary>
    public static IReadOnlyList<string> LoadBookmarks()
    {
        if (_bookmarks != null) return _bookmarks;
        var list = new List<string>();
        try { if (File.Exists(BookmarksPath)) list = File.ReadAllLines(BookmarksPath, Encoding.UTF8).Where(x => x.Trim().Length > 0).Distinct(StringComparer.OrdinalIgnoreCase).ToList(); }
        catch (IOException) { }
        return _bookmarks = list;
    }

    public static void ToggleBookmark(string path)
    {
        var list = LoadBookmarks().ToList();
        if (list.RemoveAll(x => x.Equals(path, StringComparison.OrdinalIgnoreCase)) == 0) list.Add(path);
        _bookmarks = list;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(BookmarksPath)!);
            File.WriteAllLines(BookmarksPath, list, Encoding.UTF8);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    // ── Searching ──

    private const int MaxResults = 5000;
    private const long MaxTextSize = 2 * 1024 * 1024;

    /// <returns>The file to go to, or all results to show in the panel.</returns>
    public static (string? GoTo, List<FileEntryItem>? Results) ShowSearchDialog(Window owner, string folder)
    {
        string? goTo = null;
        List<FileEntryItem>? toPanel = null;
        CancellationTokenSource? running = null;
        var results = new List<FileEntryItem>();
        var win = Ui.Dialog(owner, T("Search files"), 920, 600);

        var name = Ui.Input();
        var text = Ui.Input();
        var place = Ui.Input(folder);
        var fields = new Grid();
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        fields.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        fields.Children.Add(Ui.Field(T("part of a name or *.jpg"), name, 0));
        var second = Ui.Field(T("text inside files (optional)"), text, 0);
        Grid.SetColumn(second, 2);
        fields.Children.Add(second);

        var table = Ui.Table((T("Name"), "Name", 260), (T("Folder"), "Folder", 0), (T("Size"), "SizeDisplay", 90), (T("Modified"), "ModifiedDisplay", 130));
        Ui.AddIcons(table);
        table.SelectionMode = DataGridSelectionMode.Single;
        var hint = Ui.Note(T("Search by a part of the name, by the text inside, or by both."));
        Button go = null!, feed = null!;

        async void Search()
        {
            running?.Cancel();
            if (name.Text.Trim().Length == 0 && text.Text.Length == 0) { name.Focus(); return; }
            var mine = running = new CancellationTokenSource();
            var found = results = new List<FileEntryItem>();
            table.ItemsSource = null;
            go.IsEnabled = feed.IsEnabled = false;
            hint.Text = T("Searching…");
            string root = place.Text.Trim(), wantedName = name.Text.Trim(), wantedText = text.Text;

            void Show(bool final)
            {
                List<FileEntryItem> now;
                lock (found) now = found.ToList();
                int selected = table.SelectedIndex;
                table.ItemsSource = now;
                hint.Text = now.Count == 0 ? T(final ? "Nothing found" : "Searching…") : now.Count >= MaxResults ? T("First {0} results", MaxResults) : T("Found: {0}", now.Count) + (final ? "" : "…");
                feed.IsEnabled = go.IsEnabled = now.Count > 0;
                if (now.Count > 0) table.SelectedIndex = Math.Max(0, selected);
            }

            // Results appear while the search goes on
            int shown = 0;
            var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(400) };
            timer.Tick += (_, _) =>
            {
                int count;
                lock (found) count = found.Count;
                if (count == shown || !ReferenceEquals(running, mine)) return;
                shown = count;
                Show(false);
            };
            timer.Start();
            await Task.Run(() => FindFiles(root, wantedName, wantedText, found, mine.Token));
            timer.Stop();
            if (ReferenceEquals(running, mine)) Show(true);
        }

        void Go()
        {
            if (table.SelectedItem is not FileEntryItem it) return;
            goTo = it.FullPath;
            win.DialogResult = true;
        }
        go = Ui.Button(win, T("Go to file"), Go);
        feed = Ui.Button(win, T("Feed to panel"), () =>
        {
            running?.Cancel();
            lock (results) toPanel = results.ToList();
            win.DialogResult = true;
        });
        go.IsEnabled = feed.IsEnabled = false;
        table.MouseDoubleClick += (_, _) => Go();
        table.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; Go(); }
            else if (e.Key == Key.Space && table.SelectedItem is FileEntryItem it) { e.Handled = true; QuickLookWindow.Show(win, it.FullPath); }
        };
        win.Closed += (_, _) => running?.Cancel();
        var where = new DockPanel();
        var choose = Ui.Button(win, T("Choose…"), () => place.Text = Ui.AskFolder(place.Text) ?? place.Text);
        (choose.MinHeight, choose.Padding) = (0, new Thickness(12, 0, 12, 0)); // as high as the field
        DockPanel.SetDock(choose, Dock.Right);
        where.Children.Add(choose);
        where.Children.Add(place);
        System.Windows.Automation.AutomationProperties.SetName(place, T("Folder"));
        win.Content = Ui.Rows(table, fields, Ui.Field(T("Folder"), where), table, Ui.Bottom(hint, Ui.Close(win), feed, go, Ui.Button(win, T("Search"), Search, main: true)));
        win.Loaded += (_, _) => name.Focus();
        win.ShowDialog();
        return (goTo, toPanel);
    }

    /// <summary>Walks a tree of folders with one system call per folder; the text of files is read only when the name fits.</summary>
    internal static void FindFiles(string root, string name, string text, List<FileEntryItem> found, CancellationToken cancel)
    {
        bool pattern = name.IndexOfAny(new[] { '*', '?', '<', '>' }) >= 0;
        var probe = new FileEntryItem();
        var tags = ProToolsService.LoadTags();
        var queue = new Queue<string>();
        queue.Enqueue(root.TrimEnd('\\') + "\\");
        while (queue.Count > 0)
        {
            string folder = queue.Dequeue();
            foreach (var e in DirectoryReader.TryRead(folder))
            {
                if (cancel.IsCancellationRequested || found.Count >= MaxResults) return;
                string path = folder + e.Name;
                if (e.IsDirectory && !e.IsLink && !e.Name.Equals("$Recycle.Bin", StringComparison.OrdinalIgnoreCase)) queue.Enqueue(path + "\\");
                probe.Name = e.Name;
                probe.SizeBytes = e.Size;
                if (name.Length > 0 && !(pattern ? ProToolsService.MatchesPattern(probe, name) : e.Name.IndexOf(name, StringComparison.OrdinalIgnoreCase) >= 0)) continue;
                if (text.Length > 0 && (e.IsDirectory || e.IsCloudOnly || e.Size > MaxTextSize || !Contains(path, text))) continue;
                var item = FileSystemService.MakeItem(e, path, tags);
                lock (found) found.Add(item);
            }
        }
    }

    private static bool Contains(string path, string text)
    {
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[file.Length];
            int count = 0, n;
            while (count < bytes.Length && (n = file.Read(bytes, count, bytes.Length - count)) > 0) count += n;
            return TextFiles.Decode(bytes, count).Text.IndexOf(text, StringComparison.OrdinalIgnoreCase) >= 0;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    // ── Synchronizing ──

    public sealed class SyncRow
    {
        public bool IsSelected { get; set; } = true;
        public string Name { get; set; } = "";
        public string Direction { get; set; } = "";
        public string Reason { get; set; } = "";
        public string SizeDisplay { get; set; } = "";
        public string ModifiedDisplay { get; set; } = "";
        public string FileKind { get; set; } = "";
        internal TransferService.Source Source = null!;
    }

    /// <summary>
    /// What is missing or older on one of the two sides, and how many hidden files that differ were left out. Folders that
    /// are on both sides are not opened.
    /// </summary>
    internal static (List<SyncRow> Rows, int Skipped) FindDifferences(string left, string right, bool withHidden)
    {
        int skipped = 0;
        static Dictionary<string, DirectoryEntry> Entries(string folder)
        {
            var map = new Dictionary<string, DirectoryEntry>(StringComparer.OrdinalIgnoreCase);
            foreach (var e in DirectoryReader.Read(folder)) if (!e.IsLink && !(e.IsHidden && (e.Attributes & FileAttributes.System) != 0)) map[e.Name] = e; // Windows keeps its own there
            return map;
        }
        var l = Entries(left);
        var r = Entries(right);
        var rows = new List<SyncRow>();
        foreach (string name in l.Keys.Union(r.Keys, StringComparer.OrdinalIgnoreCase).OrderBy(x => x, ProToolsService.NaturalSortComparer.Instance))
        {
            bool isLeft = l.TryGetValue(name, out var a), isRight = r.TryGetValue(name, out var b);
            bool toRight = isLeft;
            string reason = T("missing on the other side");
            if (isLeft && isRight)
            {
                if (a.IsDirectory || b.IsDirectory) continue;
                double seconds = (a.Modified - b.Modified).TotalSeconds;
                if (a.Size == b.Size && Math.Abs(seconds) <= 2) continue; // FAT keeps time in steps of 2 s
                toRight = seconds >= 0;
                reason = T("newer, replaces the older");
            }
            if (!withHidden && (isLeft && a.IsHidden || isRight && b.IsHidden)) { skipped++; continue; }
            var from = toRight ? a : b;
            rows.Add(new SyncRow
            {
                Name = name, Reason = reason, Direction = T(toRight ? "→ to right" : "← to left"),
                SizeDisplay = from.IsDirectory ? T("folder") : FileEntryItem.FormatBytes(from.Size),
                ModifiedDisplay = $"{from.Modified:yyyy-MM-dd HH:mm}", FileKind = from.IsDirectory ? "dir" : FileEntryItem.KindOf(Path.GetExtension(name)),
                Source = new TransferService.Source(Path.Combine(toRight ? left : right, name), Path.Combine(toRight ? right : left, name), from.IsDirectory)
            });
        }
        return (rows, skipped);
    }

    /// <summary>What the automatic check has shown last. The same differences are not shown every minute.</summary>
    private static string _told = "";

    public static List<TransferService.Source> ShowSyncDialog(Window owner, string left, string right, bool withHidden, bool automatic)
    {
        var chosen = new List<TransferService.Source>();
        string title = T("Synchronize folders");
        List<SyncRow> rows;
        int skipped;
        try { (rows, skipped) = FindDifferences(left, right, withHidden); }
        catch (System.ComponentModel.Win32Exception ex)
        {
            if (!automatic) DialogsService.ShowInfo(owner, title, ex.Message, "⚠", "#F59E0B");
            return chosen;
        }
        if (rows.Count == 0)
        {
            _told = "";
            if (!automatic) DialogsService.ShowInfo(owner, title, T(left.Equals(right, StringComparison.OrdinalIgnoreCase) ? "Both panels show the same folder." : "Both folders hold the same files.") + (skipped > 0 ? "\n" + T("Hidden files that differ and were skipped: {0}", skipped) : ""), "✓", "#22C55E");
            return chosen;
        }
        string found = string.Join("\n", rows.Select(r => $"{r.Source.Target}|{r.SizeDisplay}").Prepend($"{left}|{right}"));
        if (automatic && found == _told) return chosen;
        _told = found;

        var win = Ui.Dialog(owner, title, 920, 600);
        var table = Ui.Table((T("Name"), "Name", 0), (T("Direction"), "Direction", 110), (T("Reason"), "Reason", 190), (T("Size"), "SizeDisplay", 90), (T("Modified"), "ModifiedDisplay", 130));
        Ui.AddIcons(table);
        var copy = Ui.Button(win, T("Copy selected"), () =>
        {
            chosen.AddRange(rows.Where(r => r.IsSelected).Select(r => r.Source));
            win.DialogResult = true;
        }, main: true);
        Ui.AddCheckColumn(table, "IsSelected", () => copy.IsEnabled = rows.Any(r => r.IsSelected));
        table.ItemsSource = rows;
        win.Content = Ui.Rows(table, Ui.Text($"{left}   ⇄   {right}", "TextSecondary"), table,
            Ui.Bottom(Ui.Note(T("Replaced files go to the Recycle Bin, and Ctrl+Z brings them back.") + (skipped > 0 ? "\n" + T("Hidden files that differ and were skipped: {0}", skipped) : "")), Ui.Cancel(win), copy));
        win.ShowDialog();
        return chosen;
    }
}
