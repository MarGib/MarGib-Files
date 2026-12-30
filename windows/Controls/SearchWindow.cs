using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;

namespace MarGibFiles.Controls;

/// <summary>Looks for files, in a folder or in a version that Git keeps.</summary>
internal static class SearchWindow
{
    private const int MaxResults = 5000;
    private const long MaxTextSize = 2 * 1024 * 1024;

    /// <summary>A row of the results: a file, or one line of it.</summary>
    internal sealed class Found
    {
        public FileEntryItem Item { get; }
        public int Line { get; }
        public int Column { get; }
        public string Text { get; } = "";
        public string Folder { get; }
        public string Name => Item.Name;
        public string FileKind => Item.FileKind;
        public string SizeDisplay => Item.SizeDisplay;
        public string ModifiedDisplay => Item.ModifiedDisplay;
        public override string ToString() => Name; // for screen readers

        public Found(FileEntryItem item) => (Item, Folder) = (item, ArchivePlace.Shown(item.Folder));

        /// <summary>Found by Git; the folder is told as it is in the repository.</summary>
        public Found(FileEntryItem item, GitHit hit) => (Item, Line, Column, Text, Folder) = (item, hit.Line, hit.Column, hit.Text, hit.Path.LastIndexOf('/') is > 0 and var at ? hit.Path.Substring(0, at) : "");
    }

    /// <param name="folder">Of a disk, of a server, or of a version.</param>
    /// <param name="isInGit">Whether the choice of files that Git keeps is worth showing.</param>
    /// <param name="host">Gives a file that can be looked at.</param>
    /// <param name="words">Looked for at once.</param>
    /// <returns>The file to go to, or all results to show in the panel.</returns>
    public static (string? GoTo, List<FileEntryItem>? Results) Show(Window owner, string folder, bool isInGit, IPreviewHost host, string words = "")
    {
        string? goTo = null;
        List<FileEntryItem>? toPanel = null;
        CancellationTokenSource? running = null;
        var results = new List<Found>();
        var past = GitPast.From(folder);
        string asked = "";
        var win = Ui.Dialog(owner, T("Search files"), 920, 600);

        var name = Ui.Input();
        var text = Ui.Input(words);
        var place = Ui.Input(past == null ? ArchivePlace.Shown(folder) : $"{Path.GetFileName(past.Root.TrimEnd('\\'))} @ {past.Label}{(GitPast.Inside(folder) is { Length: > 0 } inside ? "/" + inside : "")}");
        place.IsEnabled = past == null;
        var fields = new Grid();
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        fields.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        fields.Children.Add(Ui.Field(T("part of a name or *.jpg"), name, 0));
        var second = Ui.Field(T("text inside files (optional)"), text, 0);
        Grid.SetColumn(second, 2);
        fields.Children.Add(second);
        var onlyGit = Ui.Check(T("Only files kept in Git"), false);
        onlyGit.Visibility = isInGit && past == null ? Visibility.Visible : Visibility.Collapsed;

        var files = Ui.Table((T("Name"), "Name", 260), (T("Folder"), "Folder", 0), (T("Size"), "SizeDisplay", 90), (T("Modified"), "ModifiedDisplay", 130));
        var lines = Ui.Table((T("Name"), "Name", 220), (T("Line"), "Line", 60), (T("Text"), "Text", 0), (T("Folder"), "Folder", 190));
        var tables = new Grid();
        var table = files;
        foreach (var t in new[] { files, lines })
        {
            Ui.AddIcons(t);
            t.SelectionMode = DataGridSelectionMode.Single;
            tables.Children.Add(t);
        }
        lines.Visibility = Visibility.Collapsed;
        var hint = Ui.Note(T("Search by a part of the name, by the text inside, or by both."));
        Button go = null!, feed = null!;

        async void Search()
        {
            running?.Cancel();
            if (name.Text.Trim().Length == 0 && text.Text.Length == 0) { name.Focus(); return; }
            var mine = running = new CancellationTokenSource();
            var found = results = new List<Found>();
            string root = past != null || place.Text.Trim() == ArchivePlace.Shown(folder) ? folder : place.Text.Trim(), wantedName = name.Text.Trim(), wantedText = asked = text.Text;
            bool isGit = past != null || isInGit && onlyGit.IsChecked == true, isLines = isGit && wantedText.Length > 0;
            files.ItemsSource = lines.ItemsSource = null;
            table = isLines ? lines : files;
            (lines.Visibility, files.Visibility) = isLines ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
            go.IsEnabled = feed.IsEnabled = false;
            hint.Text = T("Searching…");

            void Show(bool final)
            {
                List<Found> now;
                lock (found) now = found.ToList();
                int selected = table.SelectedIndex;
                table.ItemsSource = now;
                hint.Text = now.Count == 0 ? T(final ? "Nothing found" : "Searching…")
                    : now.Count >= MaxResults ? T(isLines ? "First {0} results. Search for more words or in a smaller folder." : "First {0} results", MaxResults)
                    : T("Found: {0}", now.Count) + (final ? "" : "…");
                go.IsEnabled = now.Count > 0;
                feed.IsEnabled = now.Count > 0 && past == null;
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
            string problem = "";
            if (!isGit) problem = await Task.Run(() => FindFiles(root, wantedName, wantedText, found, mine.Token));
            else if (await Task.Run(() => GitPlace.Find(past?.Root ?? root)) is not { } at) problem = T("This folder is not in a Git repository.");
            else
            {
                var state = GitService.StateOf(at);
                try
                {
                    await GitService.FindProgramAsync();
                    if (state.Repository is { } repository) await Task.Run(() => FindInGit(repository, root, wantedName, wantedText, found, mine.Token));
                    else problem = T("Git could not do it.");
                }
                catch (OperationCanceledException) { }
                catch (GitException ex) when (ex.Reason == GitReason.NotTrusted && ReferenceEquals(running, mine))
                {
                    timer.Stop();
                    if (GitService.AskToTrust(win, state, ex.Found)) { Search(); return; }
                    problem = GitService.ShortTextOf(ex);
                }
                catch (GitException ex) { problem = GitService.TextOf(state, ex); }
                catch (IOException ex) { problem = ex.Message; }
            }
            timer.Stop();
            if (!ReferenceEquals(running, mine) || mine.IsCancellationRequested) return;
            Show(true);
            if (problem.Length > 0) hint.Text = problem;
        }

        void Go()
        {
            if (table.SelectedItem is not Found it) return;
            goTo = it.Item.FullPath;
            win.DialogResult = true;
        }
        async void Look()
        {
            if (table.SelectedItem is not Found it || it.Item.IsRemote && it.Item.IsDirectory) return;
            int length = asked.Length;
            var rows = table.Items.OfType<Found>().Select(f => f.Item).Distinct().ToList();
            var shown = table;
            var files = it.Item.IsDirectory ? null : new PreviewFiles
            {
                Folder = folder, IsFlat = true, Rows = rows, All = rows, Selected = shown.SelectedItems.OfType<Found>().Select(f => f.Item).Distinct().ToList(), Current = it.Item,
                PointTo = entry =>
                {
                    if (entry.Item.FullPath != entry.Path)
                    {
                        (entry.Item.FullPath, entry.Item.Name) = (entry.Path, entry.Name);
                        shown.Items.Refresh();
                    }
                    if (shown.Items.OfType<Found>().FirstOrDefault(f => f.Item == entry.Item) is not { } row || shown.SelectedItems.Count > 1) return;
                    shown.SelectedItem = row;
                    shown.ScrollIntoView(row);
                }
            };
            if (await host.FetchAsync(win, it.Item) is { } path && win.IsVisible) QuickLookWindow.Show(win, path, at: it.Line > 0 ? (it.Line, it.Column, length) : null, files: files, host: host);
        }
        go = Ui.Button(win, T("Go to file"), Go);
        feed = Ui.Button(win, T("Feed to panel"), () =>
        {
            running?.Cancel();
            // A file with several lines is one file
            lock (results) toPanel = results.GroupBy(r => r.Item.FullPath).Select(g => g.First().Item).ToList();
            win.DialogResult = true;
        });
        go.IsEnabled = feed.IsEnabled = false;
        if (past != null) feed.Visibility = Visibility.Collapsed;
        files.MouseDoubleClick += (_, _) => Go();
        lines.MouseDoubleClick += (_, _) => Look();
        foreach (var t in new[] { files, lines })
            t.PreviewKeyDown += (_, e) =>
            {
                if (e.Key is not (Key.Enter or Key.Space)) return;
                e.Handled = true;
                if (e.Key == Key.Enter && t == files) Go(); else Look();
            };
        win.Closed += (_, _) => running?.Cancel();
        var where = new DockPanel();
        var choose = Ui.Button(win, T("Choose…"), () => place.Text = Ui.AskFolder(place.Text) ?? place.Text);
        (choose.MinHeight, choose.Padding) = (0, new Thickness(12, 0, 12, 0)); // as high as the field
        if (past != null) choose.Visibility = Visibility.Collapsed;
        DockPanel.SetDock(choose, Dock.Right);
        where.Children.Add(choose);
        where.Children.Add(place);
        AutomationProperties.SetName(place, T("Folder"));
        win.Content = Ui.Rows(tables, fields, Ui.Field(T("Folder"), where), onlyGit, tables, Ui.Bottom(hint, Ui.Close(win), feed, go, Ui.Button(win, T("Search"), Search, main: true)));
        win.Loaded += (_, _) =>
        {
            if (words.Length == 0) { name.Focus(); return; }
            text.Focus();
            Search();
        };
        win.ShowDialog();
        return (goTo, toPanel);
    }

    /// <summary>Whether a name is wanted. A size that is not known yet does not decide.</summary>
    private static Func<string, long, bool> Wanted(string name)
    {
        if (name.Length == 0) return (_, _) => true;
        var pattern = new Comfort.Pattern(name, isFilter: true);
        return (n, size) => size < 0 && pattern.HasSize || pattern.Fits(n, size, null);
    }

    private static void FindInGit(GitRepository repository, string root, string name, string text, List<Found> found, CancellationToken cancel)
    {
        var past = GitPast.From(root);
        var place = past != null ? (PastPlace)Places.Of(root)! : null;
        string folder = past != null ? GitPast.Inside(root) : repository.Place.Relative(root) ?? "";
        var fits = Wanted(name);
        FileEntryItem? last = null;
        string lastPath = "";
        repository.Search(past?.Id, folder, (n, size) => (text.Length == 0 || size <= MaxTextSize) && fits(n, size), text, hit =>
        {
            if (last == null || hit.Path != lastPath)
            {
                int at = hit.Path.LastIndexOf('/');
                last = place != null ? place.ItemOf("/" + (at < 0 ? "" : hit.Path.Substring(0, at)), new ServerEntry { Name = hit.Path.Substring(at + 1), Size = hit.Size }) : FileSystemService.EntryOf(repository.Place.Full(hit.Path));
                lastPath = hit.Path;
            }
            if (last == null) return true; // gone meanwhile
            lock (found) found.Add(new Found(last, hit));
            return found.Count < MaxResults;
        }, cancel);
    }

    /// <summary>Walks a tree of folders with one system call per folder; the text of files is read only when the name fits.</summary>
    /// <returns>Why the search could not be done, or came only to a part of the folders.</returns>
    private static string FindFiles(string root, string name, string text, List<Found> found, CancellationToken cancel)
    {
        var fits = Wanted(name);
        var tags = ProToolsService.LoadTags();
        var queue = new Queue<string>();
        bool isFirst = true;
        queue.Enqueue(DirectoryReader.Slashed(root));
        // An archive packed as one piece would be read from its beginning for every file
        var archive = text.Length > 0 ? Places.Of(root) as ArchivePlace : null;
        var later = new Dictionary<string, FileEntryItem>(StringComparer.OrdinalIgnoreCase);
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
                if (!fits(e.Name, e.Size)) continue;
                if (text.Length > 0 && (e.IsDirectory || e.IsCloudOnly || e.Size > MaxTextSize || archive == null && !Contains(path, text))) continue;
                var item = FileSystemService.MakeItem(e, path, tags);
                if (archive != null) { later[archive.Inside(path).Trim('/')] = item; continue; }
                lock (found) found.Add(new Found(item));
            }
        }
        if (later.Count == 0) return "";
        try
        {
            archive!.Search(later.Keys.ToList(), text, MaxTextSize, path =>
            {
                lock (found) found.Add(new Found(later[path]));
                return found.Count < MaxResults;
            }, cancel);
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ex is Archives.ArchiveException damage ? ArchivePlace.Say(damage) : ex.Message; }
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
}
