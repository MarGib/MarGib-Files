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
        using (var zip = ZipNames.OpenRead(archive))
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
            System.Windows.Automation.AutomationProperties.SetName(right, name);
            Grid.SetRow(left, row);
            Grid.SetRow(right, row);
            Grid.SetColumn(right, 1);
            table.Children.Add(left);
            table.Children.Add(right);
        }
        win.Content = Ui.Rows(null, table, Ui.Bottom(null, Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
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
        var list = Ui.NamedAsWindow(new ListBox { Height = 210 });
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
