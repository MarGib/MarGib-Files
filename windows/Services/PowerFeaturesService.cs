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

/// <summary>Bookmarks and synchronizing.</summary>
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
