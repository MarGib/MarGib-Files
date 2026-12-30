using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Archives;
using MarGibFiles.Comfort;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Image = System.Windows.Controls.Image;
using MenuItem = System.Windows.Controls.MenuItem;

namespace MarGibFiles;

/// <summary>Selecting by a pattern or by the kind of a file, the way back to what was selected, and opening in a program of choice.</summary>
public partial class MainWindow
{
    private void SelectByPattern(bool select)
    {
        var grid = ActiveGrid;
        if (PatternField.Ask(this, select, grid.Items) is { } pattern) Reselect(x => Fits(pattern, x), select);
        grid.Focus();
    }

    /// <summary>A size that is not known, as of most folders, is over no limit and under none.</summary>
    internal static bool Fits(Pattern pattern, FileEntryItem item) =>
        pattern.Fits(item.Name, item.SizeBytes >= 0 ? item.SizeBytes : null, item.Modified == DateTime.MinValue ? null : (DateTime.Now - item.Modified).TotalSeconds);

    /// <summary>What fits gets the new state, and the rest stays as it was.</summary>
    private void Reselect(Func<FileEntryItem, bool> fits, bool select)
    {
        var grid = ActiveGrid;
        // The row under the cursor counts as selected only when it was marked
        bool isMarking = grid.IsMarking;
        var wanted = grid.Items.Where(x => !x.IsParentEntry && (fits(x) ? select : isMarking && grid.IsSelected(x))).ToList();
        KeepSelection(_leftActive);
        grid.SetSelection(wanted);
    }

    /// <summary>All files with the ending of the one under the cursor; on a folder all folders.</summary>
    private void SelectType(bool select)
    {
        if (ActiveGrid.SelectedItem is not { IsParentEntry: false } one) return;
        string Ending(FileEntryItem x) => x.IsDirectory ? "" : NewNames.Parts(NameIn(x.FullPath)).Ending;
        string ending = Ending(one);
        Reselect(x => x.IsDirectory == one.IsDirectory && Ending(x).Equals(ending, StringComparison.OrdinalIgnoreCase), select);
    }

    private void InvertSelection()
    {
        var grid = ActiveGrid;
        var wanted = grid.Items.Where(x => !x.IsParentEntry && !(grid.IsSelected(x) && grid.IsMarking)).ToList();
        KeepSelection(_leftActive);
        grid.SetSelection(wanted);
    }

    /// <summary>Before the whole selection changes, or something is done with it. One file under the cursor is no selection.</summary>
    private void KeepSelection(bool isLeft)
    {
        CountVisit(isLeft);
        var grid = List(isLeft);
        if (grid.IsMarking) Tab(isLeft).LastSelection = (Tab(isLeft).Path, grid.SelectedItems.Where(x => !x.IsParentEntry).Select(x => x.FullPath).ToList());
    }

    /// <summary>Selects what was selected before; the second time the other way round.</summary>
    private void RestoreSelection()
    {
        var tab = ActiveTab;
        if (tab.LastSelection is not { } last || last.Folder != tab.Path) return;
        KeepSelection(_leftActive);
        var wanted = new HashSet<string>(last.Files);
        var found = ActiveGrid.Items.Where(x => !x.IsParentEntry && wanted.Contains(x.FullPath)).ToList();
        ActiveGrid.SetSelection(found);
        if (found.Count < wanted.Count) ShowToast(T("Selected: {0}. No longer there: {1}", found.Count, wanted.Count - found.Count));
    }

    /// <summary>The signs + − * / change the selection, wherever they are on this keyboard. Text fields take them before.</summary>
    protected override async void OnTextInput(TextCompositionEventArgs e)
    {
        base.OnTextInput(e);
        if (e.Handled || (e.Text switch { "+" => "selectPattern", "-" => "deselectPattern", "*" => "invertSelection", "/" => "restoreSelection", _ => null }) is not { } command) return;
        e.Handled = true;
        await _commands[command].Run();
    }

    /// <summary>With Alt there is no text, so the sign is asked for: + and − are not on the same keys everywhere.</summary>
    private static string? TypeCommand(Key key, ModifierKeys modifiers)
    {
        if (modifiers is not (ModifierKeys.Alt or (ModifierKeys.Alt | ModifierKeys.Shift))) return null;
        if (key is Key.Add or Key.Subtract) return key == Key.Add ? "selectType" : "deselectType";
        if (key is < Key.Oem1 or > Key.Oem102) return null;
        int code = KeyInterop.VirtualKeyFromKey(key);
        var state = new byte[256];
        if (modifiers.HasFlag(ModifierKeys.Shift)) state[0x10] = 0x80;
        var sign = new char[4];
        // Bit 2 leaves the state of the keyboard alone, so an accent that waits for its letter is not lost
        int count = ToUnicodeEx(code, 0, state, sign, sign.Length, 4, GetKeyboardLayout(0));
        return count != 1 ? null : sign[0] switch { '+' => "selectType", '-' => "deselectType", _ => null };
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int ToUnicodeEx(int key, int scan, byte[] state, [Out] char[] text, int size, int flags, IntPtr layout);
    [DllImport("user32.dll")] private static extern IntPtr GetKeyboardLayout(int thread);

    // ── Other programs ──

    /// <summary>The list is asked for when the submenu opens, and the menu does not wait for it.</summary>
    private MenuItem OpenWithMenu()
    {
        var menu = new MenuItem { Header = T("Open With"), Tag = "openWith", IsEnabled = CanOpenWith };
        MenuItem Note(string text) => new() { Header = text, IsEnabled = false };
        menu.Items.Add(Note(T("Looking for programs…")));
        menu.SubmenuOpened += async (_, e) =>
        {
            if (!ReferenceEquals(e.OriginalSource, menu)) return;
            var files = GetSelectedItems(ActiveGrid);
            var place = ActiveTab.Place;
            var found = files.Count == 0 || files.Exists(f => f.IsDirectory) ? new() : await WindowsFiles.ProgramsForAsync(files.ConvertAll(f => f.Name));
            menu.Items.Clear();
            foreach (var program in found)
            {
                var item = new MenuItem { Header = (program.IsDefault ? $"{program.Title} {T("(default)")}" : program.Title).Replace("_", "__"), Icon = program.Icon == null ? null : new Image { Source = program.Icon, Width = 16, Height = 16 } };
                item.Click += (_, _) => _ = OpenInAsync(program, place, files);
                menu.Items.Add(item);
            }
            if (found.Count > 0) menu.Items.Add(new Separator());
            var other = new MenuItem { Header = T("Other Program…"), IsEnabled = files.Count == 1 && !files[0].IsDirectory };
            other.Click += (_, _) => _ = OpenInAsync(null, place, files);
            menu.Items.Add(other);
        };
        return menu;
    }

    private bool CanOpenWith => ActiveTab.Place is null or ArchivePlace && GetSelectedItems(ActiveGrid) is { Count: > 0 } files && !files.Exists(f => f.IsDirectory);

    private async Task OpenInAsync(WindowsFiles.Program? program, IPlace? place, List<FileEntryItem> files)
    {
        var paths = new List<string>();
        foreach (var file in files)
        {
            if (place is ArchivePlace && IsProgram(file.Name)) { ShowProblem(file.Name, T("A program in an archive is not started. Unpack it first.")); return; }
            if ((place == null ? file.FullPath : await FetchFromPlaceAsync(this, place, file)) is not { } path) return;
            paths.Add(path);
        }
        if ((program != null ? await WindowsFiles.OpenAsync(program, paths) : await WindowsFiles.ChooseAsync(paths[0])) is { } problem) ShowProblem(files[0].Name, problem);
    }

    /// <summary>The window of Windows for the selected files, or for the folder when there are none.</summary>
    private async Task ShowPropertiesAsync()
    {
        var paths = GetSelectedItems(ActiveGrid).ConvertAll(x => x.FullPath);
        bool isFolder = paths.Count == 0;
        if (isFolder) paths.Add(ActiveTab.Path);
        if (!await WindowsFiles.ShowPropertiesAsync(paths) && !isFolder) await _commands["metadata"].Run();
    }
}
