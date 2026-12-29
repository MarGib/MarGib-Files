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
            string problem = await Task.Run(() => FindFiles(root, wantedName, wantedText, found, mine.Token));
            timer.Stop();
            if (!ReferenceEquals(running, mine)) return;
            Show(true);
            if (problem.Length > 0) hint.Text = problem;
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
            else if (e.Key == Key.Space && table.SelectedItem is FileEntryItem it) { e.Handled = true; if (!it.IsRemote) QuickLookWindow.Show(win, it.FullPath); }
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
    /// <returns>Why the search could not be done, or came only to a part of the folders.</returns>
    internal static string FindFiles(string root, string name, string text, List<FileEntryItem> found, CancellationToken cancel)
    {
        bool pattern = name.IndexOfAny(new[] { '*', '?', '<', '>' }) >= 0;
        var probe = new FileEntryItem();
        var tags = ProToolsService.LoadTags();
        var queue = new Queue<string>();
        bool isFirst = true;
        queue.Enqueue(DirectoryReader.Slashed(root));
        while (queue.Count > 0)
        {
            string folder = queue.Dequeue();
            List<DirectoryEntry> entries;
            try { entries = isFirst ? DirectoryReader.Read(folder) : DirectoryReader.TryRead(folder); }
            catch (System.ComponentModel.Win32Exception ex) { return ex.Message; }
            isFirst = false;
            foreach (var e in entries)
            {
                if (cancel.IsCancellationRequested || found.Count >= MaxResults) return "";
                string path = folder + e.Name;
                if (e.IsDirectory && !e.IsLink && !e.Name.Equals("$Recycle.Bin", StringComparison.OrdinalIgnoreCase)) queue.Enqueue(DirectoryReader.Slashed(path));
                probe.Name = e.Name;
                probe.SizeBytes = e.Size;
                if (name.Length > 0 && !(pattern ? ProToolsService.MatchesPattern(probe, name) : e.Name.IndexOf(name, StringComparison.OrdinalIgnoreCase) >= 0)) continue;
                if (text.Length > 0 && (e.IsDirectory || e.IsCloudOnly || e.Size > MaxTextSize || !Contains(path, text))) continue;
                var item = FileSystemService.MakeItem(e, path, tags);
                lock (found) found.Add(item);
            }
        }
        return "";
    }

    private static bool Contains(string path, string text)
    {
        try
        {
            if (Places.Of(path) is ServerPlace place) return place.Bytes(path, MaxTextSize) is var all && TextFiles.Decode(all, all.Length).Text.IndexOf(text, StringComparison.OrdinalIgnoreCase) >= 0;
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
        internal FolderDifference Found = null!;
        internal TransferService.Source Source = null!;

        public bool IsSelected { get; set; }
        public bool CanBeCopied => Found.CanBeCopied;
        public string Name => Found.Name;
        public string Direction => !CanBeCopied ? "" : T(Found.IsToRight ? "→ to right" : "← to left");
        public string SizeDisplay => Found.From.IsDirectory ? T("folder") : FileEntryItem.FormatBytes(Found.From.Size);
        public string ModifiedDisplay => CanBeCopied ? $"{Found.From.Modified:yyyy-MM-dd HH:mm}" : "";
        public string FileKind => Found.From.IsDirectory ? "dir" : FileEntryItem.KindOf(Path.GetExtension(Name));
        public string Reason => Found.Reason switch
        {
            DifferenceReason.Missing => T("missing on the other side"),
            DifferenceReason.Newer => T("newer, replaces the older"),
            DifferenceReason.SameDate => T("same date, different size"),
            DifferenceReason.OtherKind => T("a file on one side, a folder on the other"),
            DifferenceReason.Inside => T("differs inside: {0}", Found.Count),
            _ => T("could not be checked")
        };
    }

    /// <summary>What was not compared, one line for each reason.</summary>
    public static string LeftOut(FolderDifferences found) => string.Join("\n", new[]
    {
        found.Hidden > 0 ? T("Hidden files that differ and were skipped: {0}", found.Hidden) : "",
        found.Links > 0 ? T("Links that were skipped: {0}", found.Links) : ""
    }.Where(line => line.Length > 0));

    /// <returns>What to copy, and the name of a folder that was opened to see what differs in it.</returns>
    public static (List<TransferService.Source> Chosen, string? Folder) ShowSyncDialog(Window owner, string left, string right, FolderDifferences found)
    {
        var chosen = new List<TransferService.Source>();
        string? folder = null;
        var rows = found.List.OrderBy(d => d.Name, ProToolsService.NaturalSortComparer.Instance).Select(d => new SyncRow
        {
            // Nothing is chosen when it is not known which file is the good one
            Found = d, IsSelected = d.Reason is DifferenceReason.Missing or DifferenceReason.Newer,
            Source = new TransferService.Source(DirectoryReader.Slashed(d.IsToRight ? left : right) + d.Name, DirectoryReader.Slashed(d.IsToRight ? right : left) + d.Name, d.From.IsDirectory)
        }).ToList();

        var win = Ui.Dialog(owner, T("Synchronize folders"), 920, 600);
        var table = Ui.Table((T("Name"), "Name", 0), (T("Direction"), "Direction", 130), (T("Reason"), "Reason", 235), (T("Size"), "SizeDisplay", 90), (T("Modified"), "ModifiedDisplay", 130));
        Ui.AddIcons(table);
        var copy = Ui.Button(win, T("Copy selected"), () =>
        {
            chosen.AddRange(rows.Where(r => r.IsSelected).Select(r => r.Source));
            win.DialogResult = true;
        }, main: true);
        void Update() => copy.IsEnabled = rows.Any(r => r.IsSelected);
        Update();
        Ui.AddCheckColumn(table, "IsSelected", Update, isShown: "CanBeCopied");
        table.ItemsSource = rows;
        bool Open()
        {
            if (table.SelectedItem is not SyncRow { Found.Reason: DifferenceReason.Inside } row) return false;
            folder = row.Name;
            win.Close();
            return true;
        }
        table.MouseDoubleClick += (_, e) => { if (e.OriginalSource is DependencyObject at && System.Windows.Controls.ItemsControl.ContainerFromElement(table, at) != null) Open(); };
        table.PreviewKeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) e.Handled = Open(); };
        string notes = string.Join("\n", new[]
        {
            T(DirectoryReader.IsAddress(left) || DirectoryReader.IsAddress(right) ? "Files that are replaced on a server cannot be brought back." : "Replaced files go to the Recycle Bin, and Ctrl+Z brings them back."),
            rows.Any(r => r.Found.Reason == DifferenceReason.Inside) ? T("Open folders that differ inside with a double click.") : "",
            LeftOut(found)
        }.Where(line => line.Length > 0));
        win.Content = Ui.Rows(table, Ui.Text($"{left}   ⇄   {right}", "TextSecondary"), table, Ui.Bottom(Ui.Note(notes), Ui.Cancel(win), copy));
        win.ShowDialog();
        return (chosen, folder);
    }
}
