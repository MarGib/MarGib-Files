using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using DataGrid = System.Windows.Controls.DataGrid;
using ListBox = System.Windows.Controls.ListBox;

namespace MarGibFiles.Services;

/// <summary>Windows of single tools: the inside of an archive, metadata, comparing texts, duplicates, own commands.</summary>
public static class ProDialogsService
{
    // ── Inside a ZIP ──

    private sealed class ZipRow
    {
        public string Name { get; set; } = "";
        public string Size { get; set; } = "";
        public string Packed { get; set; } = "";
        public string FileKind => FileEntryItem.KindOf(Path.GetExtension(Name));
    }

    public static void ShowZipBrowser(Window owner, string archive, string target, string? address = null)
    {
        // The files go to a temporary folder first when the target is a server
        string Shown(string folder) => address == null ? folder : DirectoryReader.Slashed(address) + folder.Substring(target.Length).TrimStart('\\');
        List<ZipRow> rows;
        using (var zip = ZipFile.OpenRead(archive))
            rows = zip.Entries.Where(e => e.Name.Length > 0).OrderBy(e => e.FullName, ProToolsService.NaturalSortComparer.Instance)
                .Select(e => new ZipRow { Name = e.FullName, Size = FileEntryItem.FormatBytes(e.Length), Packed = FileEntryItem.FormatBytes(e.CompressedLength) }).ToList();

        var win = Ui.Dialog(owner, Path.GetFileName(archive), 780, 540);
        var table = Ui.Table((T("Name"), "Name", 0), (T("Size"), "Size", 100), (T("Packed"), "Packed", 130));
        Ui.AddIcons(table);
        table.ItemsSource = rows;
        var note = Ui.Note(T("Entries: {0}. Target: {1}", rows.Count, address ?? target));

        async Task Unpack(bool all)
        {
            var wanted = all ? null : new HashSet<string>(table.SelectedItems.Cast<ZipRow>().Select(r => r.Name));
            if (wanted is { Count: 0 }) { note.Text = T("Select a file or folder first."); return; }
            using var work = FileWorkGate.TryEnter();
            if (work == null) { note.Text = FileWorkGate.BlockedMessage; return; }
            note.Text = T("Unpacking…");
            win.IsEnabled = false;
            try
            {
                string folder = all ? Path.Combine(target, Path.GetFileNameWithoutExtension(archive)) : target;
                if (all && (Directory.Exists(folder) || File.Exists(folder))) folder = TransferService.FreeName(folder);
                var skipped = await Task.Run(() => ZipService.Unpack(archive, folder, wanted == null ? null : e => wanted.Contains(e.FullName)));
                note.Text = T("Unpacked to: {0}", Shown(folder));
                if (skipped.Count > 0) DialogsService.ShowInfo(win, T("Unpack"), string.Join("\n", skipped.Take(12)), "⚠", "#F59E0B");
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
            {
                note.Text = T("Unpacking failed.");
                DialogsService.ShowInfo(win, T("Unpack"), ex.Message, "✕", "#EF4444");
            }
            finally { win.IsEnabled = true; }
        }

        win.Content = Ui.Rows(table, table, Ui.Bottom(note, Ui.Close(win),
            Ui.Button(win, T("Unpack selected"), async () => await Unpack(false)), Ui.Button(win, T("Unpack all"), async () => await Unpack(true), main: true)));
        win.ShowDialog();
    }

    // ── Metadata ──

    public static void ShowMetadataDialog(Window owner, string path, string? address = null)
    {
        var win = Ui.Dialog(owner, $"{T("Metadata and EXIF…").TrimEnd('…')} — {Path.GetFileName(path)}", 620);
        var table = new Grid();
        table.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        table.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var (name, value) in ProToolsService.ReadMetadata(path, address))
        {
            int row = table.RowDefinitions.Count;
            table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var left = Ui.Note(name);
            left.Margin = new Thickness(0, 5, 22, 5);
            var right = new System.Windows.Controls.TextBox { Text = value, IsReadOnly = true, BorderThickness = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent, Padding = new Thickness(0, 4, 0, 4), TextWrapping = TextWrapping.Wrap, FontSize = 12.5 };
            Grid.SetRow(left, row);
            Grid.SetRow(right, row);
            Grid.SetColumn(right, 1);
            table.Children.Add(left);
            table.Children.Add(right);
        }
        win.Content = Ui.Rows(null, table, Ui.Bottom(null, Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
    }

    // ── Comparing texts ──

    private sealed class DiffRow
    {
        public string LeftNumber { get; set; } = "";
        public string Left { get; set; } = "";
        public string RightNumber { get; set; } = "";
        public string Right { get; set; } = "";
        public string Kind { get; set; } = "";
    }

    public static void ShowDiffDialog(Window owner, string leftFile, string rightFile, string leftTitle, string rightTitle)
    {
        string[] left, right;
        try
        {
            foreach (string f in new[] { leftFile, rightFile })
                if (new FileInfo(f).Length > 5 * 1024 * 1024) { DialogsService.ShowInfo(owner, Path.GetFileName(f), T("This is not a text file."), "⚠", "#F59E0B"); return; }
            left = ReadLines(leftFile);
            right = ReadLines(rightFile);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, T("Compare Text Files (Left ↔ Right)"), ex.Message, "✕", "#EF4444"); return; }

        var rows = Compare(left, right);
        int differences = rows.Count(r => r.Kind.Length > 0);
        if (differences == 0) { DialogsService.ShowInfo(owner, T("Compare Text Files (Left ↔ Right)"), T("The files are identical."), "✓", "#22C55E"); return; }

        var win = Ui.Dialog(owner, $"{Path.GetFileName(leftFile)} ↔ {Path.GetFileName(rightFile)}", 1080, 640);
        var table = new DataGrid { IsReadOnly = true, Margin = new Thickness(0, 8, 0, 0), ItemsSource = rows, SelectionMode = DataGridSelectionMode.Single, GridLinesVisibility = DataGridGridLinesVisibility.None, FontFamily = new System.Windows.Media.FontFamily("Consolas") };
        table.AlternatingRowBackground = System.Windows.Media.Brushes.Transparent;
        VirtualizingPanel.SetVirtualizationMode(table, VirtualizationMode.Recycling);
        foreach (var (title, property, width) in new[] { ("", "LeftNumber", 46.0), (leftTitle, "Left", 0), ("", "RightNumber", 46), (rightTitle, "Right", 0) })
            table.Columns.Add(new DataGridTextColumn { Header = title, Binding = new Binding(property), Width = width > 0 ? width : new DataGridLength(1, DataGridLengthUnitType.Star), CanUserSort = false });
        var style = new Style(typeof(DataGridRow), (Style)owner.FindResource(typeof(DataGridRow)));
        foreach (var (kind, brush) in new[] { ("changed", "CmpUniqueBg"), ("left", "CmpDiffBg"), ("right", "CmpNewerBg") })
        {
            var trigger = new DataTrigger { Binding = new Binding("Kind"), Value = kind };
            trigger.Setters.Add(new Setter(System.Windows.Controls.Control.BackgroundProperty, new DynamicResourceExtension(brush)));
            style.Triggers.Add(trigger);
        }
        table.RowStyle = style;
        // The color of a row says what differs, so a selected one keeps it and only gets a line below
        var cell = new Style(typeof(System.Windows.Controls.DataGridCell), (Style)owner.FindResource(typeof(System.Windows.Controls.DataGridCell)));
        var chosen = new Trigger { Property = System.Windows.Controls.DataGridCell.IsSelectedProperty, Value = true };
        chosen.Setters.Add(new Setter(System.Windows.Controls.Control.ForegroundProperty, new DynamicResourceExtension("TextPrimary")));
        chosen.Setters.Add(new Setter(System.Windows.Controls.Control.FontWeightProperty, FontWeights.Bold));
        cell.Triggers.Add(chosen);
        table.CellStyle = cell;
        void Next()
        {
            int from = table.SelectedIndex;
            int next = rows.FindIndex(Math.Min(from + 1, rows.Count - 1), r => r.Kind.Length > 0);
            // From one block of differences to the next
            while (next > 0 && next == from + 1 && rows[from].Kind.Length > 0) { from = next; next = rows.FindIndex(Math.Min(from + 1, rows.Count - 1), r => r.Kind.Length > 0); }
            if (next < 0 || next <= from) next = rows.FindIndex(r => r.Kind.Length > 0);
            table.SelectedIndex = next;
            table.ScrollIntoView(rows[next]);
        }
        win.Content = Ui.Rows(table, table, Ui.Bottom(Ui.Note(T("Lines that differ: {0}", differences)), Ui.Close(win), Ui.Button(win, T("Next difference"), Next, main: true)));
        win.Loaded += (_, _) => Next();
        win.ShowDialog();
    }

    private static string[] ReadLines(string file)
    {
        var bytes = File.ReadAllBytes(file);
        return TextFiles.Decode(bytes, bytes.Length).Text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
    }

    /// <summary>
    /// Finds the longest common sequence of lines, so that one inserted line does not make all the following
    /// ones differ. The same beginning and end are set aside first; a very large middle is compared line by line.
    /// </summary>
    private static List<DiffRow> Compare(string[] a, string[] b)
    {
        var rows = new List<DiffRow>();
        int start = 0;
        while (start < a.Length && start < b.Length && a[start] == b[start]) start++;
        int endA = a.Length, endB = b.Length;
        while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) { endA--; endB--; }
        void Add(int i, int j, string kind) => rows.Add(new DiffRow
        {
            LeftNumber = i >= 0 ? (i + 1).ToString() : "", Left = i >= 0 ? a[i] : "", RightNumber = j >= 0 ? (j + 1).ToString() : "", Right = j >= 0 ? b[j] : "", Kind = kind
        });

        for (int i = 0; i < start; i++) Add(i, i, "");
        int n = endA - start, m = endB - start;
        if ((long)n * m <= 25_000_000)
        {
            var common = new int[n + 1, m + 1];
            for (int i = n - 1; i >= 0; i--)
                for (int j = m - 1; j >= 0; j--)
                    common[i, j] = a[start + i] == b[start + j] ? common[i + 1, j + 1] + 1 : Math.Max(common[i + 1, j], common[i, j + 1]);
            var onlyLeft = new List<int>();
            var onlyRight = new List<int>();
            void Flush()
            {
                // A removed and an added line next to each other are one changed line
                int pairs = Math.Min(onlyLeft.Count, onlyRight.Count);
                for (int k = 0; k < pairs; k++) Add(onlyLeft[k], onlyRight[k], "changed");
                for (int k = pairs; k < onlyLeft.Count; k++) Add(onlyLeft[k], -1, "left");
                for (int k = pairs; k < onlyRight.Count; k++) Add(-1, onlyRight[k], "right");
                onlyLeft.Clear();
                onlyRight.Clear();
            }
            int x = 0, y = 0;
            while (x < n || y < m)
            {
                if (x < n && y < m && a[start + x] == b[start + y]) { Flush(); Add(start + x++, start + y++, ""); }
                else if (y >= m || (x < n && common[x + 1, y] >= common[x, y + 1])) onlyLeft.Add(start + x++);
                else onlyRight.Add(start + y++);
            }
            Flush();
        }
        else
            for (int k = 0; k < Math.Max(n, m); k++)
                Add(k < n ? start + k : -1, k < m ? start + k : -1, k >= n ? "right" : k >= m ? "left" : a[start + k] == b[start + k] ? "" : "changed");
        for (int k = 0; endA + k < a.Length; k++) Add(endA + k, endB + k, "");
        return rows;
    }

    // ── Duplicates ──

    private sealed class DuplicateRow
    {
        public bool IsSelected { get; set; }
        public int Group { get; set; }
        public string Name { get; set; } = "";
        public string Folder { get; set; } = "";
        public string SizeDisplay { get; set; } = "";
        public string ModifiedDisplay { get; set; } = "";
        public string FileKind => Item.FileKind;
        public FileEntryItem Item = null!;
    }

    /// <returns>Files to delete. At least one copy of every file always stays.</returns>
    public static List<FileEntryItem> ShowDuplicatesDialog(Window owner, List<List<FileEntryItem>> groups)
    {
        var chosen = new List<FileEntryItem>();
        var rows = groups.SelectMany((g, i) => g.Select((it, k) => new DuplicateRow
        {
            Group = i + 1, Name = it.FullPath.Substring(it.FullPath.LastIndexOfAny(new[] { '\\', '/' }) + 1), Folder = it.Folder, SizeDisplay = it.SizeDisplay, ModifiedDisplay = it.ModifiedDisplay, Item = it, IsSelected = k > 0
        })).ToList();
        var win = Ui.Dialog(owner, T("Files with identical content"), 920, 600);
        var table = Ui.Table((T("Group"), "Group", 70), (T("Name"), "Name", 240), (T("Folder"), "Folder", 0), (T("Size"), "SizeDisplay", 90), (T("Modified"), "ModifiedDisplay", 130));
        Ui.AddIcons(table, 1);
        table.Margin = new Thickness(0);
        var note = Ui.Note("");
        System.Windows.Controls.Button remove = null!;
        void Update()
        {
            bool whole = rows.GroupBy(r => r.Group).Any(g => g.All(r => r.IsSelected));
            note.Text = whole ? T("Leave one copy in every group.") : T("Will be freed: {0}", FileEntryItem.FormatBytes(rows.Where(r => r.IsSelected).Sum(r => r.Item.SizeBytes)));
            remove.IsEnabled = !whole && rows.Any(r => r.IsSelected);
        }
        remove = Ui.Button(win, T("Move checked to Recycle Bin"), () => { chosen.AddRange(rows.Where(r => r.IsSelected).Select(r => r.Item)); win.DialogResult = true; }, main: true);
        Ui.AddCheckColumn(table, "IsSelected", Update);
        table.ItemsSource = rows;
        Update();
        win.Content = Ui.Rows(table, table, Ui.Bottom(note, Ui.Close(win), remove));
        win.ShowDialog();
        return chosen;
    }

    // ── Own commands ──

    public static void ShowMacrosDialog(Window owner, string folder)
    {
        var macros = ProToolsService.LoadMacros();
        var win = Ui.Dialog(owner, T("My commands"), 660);
        var list = new ListBox { Height = 210 };
        var name = Ui.Input();
        var command = Ui.Input();
        void Reload()
        {
            list.Items.Clear();
            foreach (var m in macros) list.Items.Add($"{m.Label}   —   {m.Command}");
        }
        void Run()
        {
            if (list.SelectedIndex < 0) return;
            // The folder goes in as a variable, so its name can never be read as a part of the command
            var start = new ProcessStartInfo("cmd.exe", "/k " + macros[list.SelectedIndex].Command.Replace("\"{dir}\"", "\"%MGFOLDER%\"").Replace("{dir}", "\"%MGFOLDER%\"")) { WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = false };
            start.EnvironmentVariables["MGFOLDER"] = folder;
            try { Process.Start(start); win.Close(); }
            catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(win, T("My commands"), ex.Message, "✕", "#EF4444"); }
        }
        var add = Ui.Button(win, T("Add"), () =>
        {
            if (command.Text.Trim().Length == 0) { command.Focus(); return; }
            macros.Add((name.Text.Trim().Length > 0 ? name.Text.Trim().Replace("|", "/") : command.Text.Trim(), command.Text.Trim()));
            ProToolsService.SaveMacros(macros);
            Reload();
            name.Text = command.Text = "";
            list.SelectedIndex = macros.Count - 1;
        });
        var remove = Ui.Button(win, T("Remove"), () =>
        {
            if (list.SelectedIndex < 0) return;
            macros.RemoveAt(list.SelectedIndex);
            ProToolsService.SaveMacros(macros);
            Reload();
        });
        list.MouseDoubleClick += (_, _) => Run();
        Reload();
        if (macros.Count > 0) list.SelectedIndex = 0;
        win.Content = Ui.Rows(null, list, Ui.Field(T("Name:"), name), Ui.Field(T("Command; {dir} is the current folder").Replace("{{", "{").Replace("}}", "}"), command),
            Ui.Bottom(null, remove, add, Ui.Close(win), Ui.Button(win, T("Run in Terminal"), Run, main: true)));
        win.ShowDialog();
    }
}
