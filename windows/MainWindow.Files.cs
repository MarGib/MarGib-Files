using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Clipboard = System.Windows.Clipboard;
using DataFormats = System.Windows.DataFormats;
using DataObject = System.Windows.DataObject;
using DragDropEffects = System.Windows.DragDropEffects;
using DragEventArgs = System.Windows.DragEventArgs;

namespace MarGibFiles;

/// <summary>Creating, renaming, copying, moving and deleting files.</summary>
public partial class MainWindow
{
    // ── Copy and move ──

    private async Task StartTransferAsync(bool isMove)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) { ShowToast(NothingSelected); return; }
        if (!isMove && await CopyInSiteAsync(items)) return;
        using var work = BeginFileWork();
        if (work == null) return;
        KeepSelection(_leftActive);

        if (ActiveTab.Place is { CopiesItself: true } from) { work.Dispose(); await CopyFromPlaceAsync(from, items, isMove); return; }
        if (OppositeTab.Place is { } to)
        {
            if (IsFixed(OppositeTab)) { work.Dispose(); await RefuseAsync(OppositeTab); return; }
            await SendToPlaceAsync(to, items, OppositeTab.Path, isMove);
            return;
        }

        bool isLeft = _leftActive;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        string dest = OppositeTab.Path;
        var sources = items.Select(i => new TransferService.Source(i.FullPath, Path.Combine(dest, Path.GetFileName(i.FullPath.TrimEnd('\\'))), i.IsDirectory)).ToList();
        await RunTransferAsync(sources, dest, isMove);
        await Task.WhenAll(RefreshPanelAsync(isLeft, selectIndex: isMove ? index : null), RefreshPanelAsync(!isLeft));
    }

    /// <summary>Copies with a choice of the folder, the names, the files, and what happens to those that are there.</summary>
    private async Task CopyToAsync()
    {
        var items = GetSelectedItems(ActiveGrid).Where(i => !i.IsParentEntry).ToList();
        if (items.Count == 0) { ShowToast(NothingSelected); return; }
        var place = ActiveTab.Place;
        if (place is { TakesWishes: false }) { ShowToast(T("Copy the files to this computer first.")); return; }
        // Where nothing can be written no path can begin
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string Usable(PanelTabState tab, string otherwise) => tab.Place is null or ServerPlace { Refusal: null } ? tab.Path : otherwise;
        string here = Usable(ActiveTab, Usable(OppositeTab, home)), start = Usable(OppositeTab, here);
        if (CopyToWindow.Ask(this, items, start, text => WholePath(here, text)) is not { } order) return;

        KeepSelection(_leftActive);
        bool isLeft = _leftActive;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        using (var work = BeginFileWork())
        {
            if (work == null) return;
            if (place != null) { work.Dispose(); await CopyFromPlaceAsync(place, order.Items, order.IsMove, order.Target, order.Wish); return; }
            if (Places.Of(order.Target) is { } to) { await SendToPlaceAsync(to, order.Items, order.Target, order.IsMove, order.Wish); return; }
            var sources = order.Items.Select((item, i) => new TransferService.Source(item.FullPath, Path.Combine(order.Target, order.Wish.Names![i]), item.IsDirectory)).ToList();
            await RunTransferAsync(sources, order.Target, order.IsMove, wish: order.Wish);
        }
        await Task.WhenAll(RefreshPanelAsync(isLeft, selectIndex: order.IsMove ? index : null), RefreshPanelAsync(!isLeft));
    }

    private static string NothingSelected => T("Select files or folders first.");

    /// <summary>Puts a job into the queue and completes when it ends. Problems with single files are shown together at the end.</summary>
    private async Task<TransferJob?> RunTransferAsync(List<TransferService.Source> sources, string dest, bool isMove, bool askAboutConflicts = true, CopyWish? wish = null)
    {
        TransferJob? job = null;
        if (isMove && !await MayMoveAsync(sources)) return null;
        QueueBorder.Visibility = Visibility.Visible;
        await TransferService.RunAsync(sources, dest, isMove,
            j => { job = j; TransferService.Jobs.Insert(0, j); },
            () => { },
            askAboutConflicts ? list => wish?.Answer ?? Dispatcher.Invoke(() => ConflictWindow.Ask(Front, dest, list)) : null, wish);
        FileSystemService.InvalidateFolderSize(dest);
        foreach (var s in sources) FileSystemService.InvalidateFolderSize(s.Path);
        _ = RefreshDrivesAsync();
        if (job == null) return null;
        if (job.Errors.Count > 0) ShowErrors(job); else if (job.IsDone) TellArrived(dest, sources.Count, isMove);
        RemoveJobLater(job);
        return job;
    }

    /// <summary>
    /// Asks before files in folders of a server in the network are moved one by one: links there look like folders. A folder
    /// that only gets a new path goes with its links as they are.
    /// </summary>
    private async Task<bool> MayMoveAsync(List<TransferService.Source> sources)
    {
        bool isBlind = await Task.Run(() => sources.Exists(s => s.IsDirectory && SafeCopy.IsFar(s.Path)
            && (!string.Equals(Path.GetPathRoot(s.Path), Path.GetPathRoot(s.Target), StringComparison.OrdinalIgnoreCase) || Directory.Exists(SafeCopy.Long(s.Target)) || File.Exists(SafeCopy.Long(s.Target)))));
        return !isBlind || DialogsService.ShowConfirm(Front, T("Move"), T("This server does not tell links from folders. If there is a link to another folder inside, the files in that other folder will be moved too."), yes: T("Move"), enterCancels: true);
    }

    private void ShowErrors(TransferJob job)
    {
        const int shown = 12;
        string text = string.Join("\n\n", job.Errors.Take(shown));
        if (job.Errors.Count > shown) text += $"\n\n… +{job.Errors.Count - shown}";
        DialogsService.ShowInfo(Front, job.Title, text, "⚠", "#F59E0B");
    }

    private async void RemoveJobLater(TransferJob job)
    {
        await Task.Delay(job.Errors.Count > 0 ? 60_000 : 15_000);
        TransferService.Jobs.Remove(job);
        if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
    }

    // ── Drag and drop, also with other programs ──

    private void Grid_DragStarted(object? sender, EventArgs e)
    {
        if (sender is not FileListView grid) return;
        if (DataOf(GetSelectedItems(grid)) is not { } data) return;
        if (data is not FilesOnDemand files) { DragDrop.DoDragDrop(grid, data, DragDropEffects.Copy | DragDropEffects.Move); return; }
        var last = DragDropEffects.None;
        void Told(object o, System.Windows.GiveFeedbackEventArgs f) => last = f.Effects;
        void GoesOn(object o, System.Windows.QueryContinueDragEventArgs q) => OnDragGoesOn(q, files, last);
        grid.GiveFeedback += Told;
        grid.QueryContinueDrag += GoesOn;
        files.IsDragged = true;
        try { DragDrop.DoDragDrop(grid, new System.Windows.DataObject(files), DragDropEffects.Copy | DragDropEffects.Move); }
        finally
        {
            grid.GiveFeedback -= Told;
            grid.QueryContinueDrag -= GoesOn;
        }
    }

    private void Grid_DragOver(object sender, DragEventArgs e)
    {
        e.Effects = EffectOf(e, sender is FileListView grid ? DropTarget(grid, e) : null);
        e.Handled = true;
    }

    /// <summary>The folder under the pointer, or the one that the panel shows.</summary>
    private string? DropTarget(FileListView grid, DragEventArgs e)
    {
        var tab = Tab(ReferenceEquals(grid, GridLeft));
        return grid.ItemAt(e.GetPosition(grid)) is { IsDirectory: true } folder ? folder.FullPath : tab.Path;
    }

    private async void GridLeft_Drop(object sender, DragEventArgs e) => await HandleDropAsync(GridLeft, e);
    private async void GridRight_Drop(object sender, DragEventArgs e) => await HandleDropAsync(GridRight, e);

    private async Task HandleDropAsync(FileListView grid, DragEventArgs e)
    {
        string? dest = DropTarget(grid, e);
        if (dest != null) await DropAsync(dest, e);
    }

    /// <summary>A place outside the lists, such as a tab or a row of the sidebar, takes files that are dropped on it.</summary>
    private void AcceptFiles(FrameworkElement target, string? dest) => AcceptFiles(target, () => dest);

    private void AcceptFiles(FrameworkElement target, Func<string?> dest)
    {
        target.AllowDrop = true;
        void Over(object sender, DragEventArgs e)
        {
            e.Effects = EffectOf(e, dest());
            e.Handled = true;
        }
        target.DragEnter += Over;
        target.DragOver += Over;
        target.Drop += async (_, e) => { e.Handled = true; if (dest() is { } folder) await DropAsync(folder, e); };
    }

    private static DragDropEffects EffectOf(DragEventArgs e, string? dest) => !HasFiles(e.Data) || dest == null ? DragDropEffects.None
        : e.KeyStates.HasFlag(DragDropKeyStates.ShiftKey) ? DragDropEffects.Move : DragDropEffects.Copy;

    private async Task DropAsync(string dest, DragEventArgs e)
    {
        var paths = PathsIn(e.Data);
        bool isMove = e.KeyStates.HasFlag(DragDropKeyStates.ShiftKey);
        // Letting go over the same folder is a slip of the hand, not a wish for a second copy
        paths = paths.Where(p => !IsIn(p, dest) && !p.TrimEnd('\\').Equals(dest.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)).ToArray();
        await PutFilesAsync(paths, dest, isMove);
    }

    private static bool IsIn(string path, string folder) =>
        string.Equals(DirectoryReader.ParentOf(path), folder.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase);

    private async Task PutFilesAsync(string[] paths, string dest, bool isMove)
    {
        var remote = paths.Where(DirectoryReader.IsAddress).ToList();
        if (remote.Count > 0)
        {
            using var copying = BeginFileWork();
            if (copying == null) return;
            await PutFromServersAsync(remote, dest, isMove);
            await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
            paths = paths.Except(remote).ToArray();
        }
        var sources = await Task.Run(() => paths.Select(p => (Path: p, IsFolder: Directory.Exists(p))).Where(p => p.IsFolder || File.Exists(p.Path))
            .Select(p => new TransferService.Source(p.Path, Path.Combine(dest, Path.GetFileName(p.Path.TrimEnd('\\'))), p.IsFolder)).ToList());
        if (sources.Count == 0) return;
        using var work = BeginFileWork();
        if (work == null) return;
        if (Places.Of(dest) is { } place)
        {
            await SendToPlaceAsync(place, sources.Select(s => new FileEntryItem { Name = Path.GetFileName(s.Target), FullPath = s.Path, IsDirectory = s.IsDirectory }).ToList(), dest, isMove);
            return;
        }
        await RunTransferAsync(sources, dest, isMove);
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }

    // ── Clipboard, shared with Explorer ──

    private void CopyToClipboard(bool cut)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (DataOf(items, cut) is not { } data) { ShowToast(NothingSelected); return; }
        ShowToast(CopyService.Put(data, cut) ?? T(cut ? "Cut: {0}. Paste with Ctrl+V." : "Copied: {0}. Paste with Ctrl+V.", items.Count));
    }

    /// <summary>The only selected file, when it is a picture.</summary>
    private FileEntryItem? ChosenImage => GetSelectedItems(ActiveGrid) is { Count: 1 } one && one[0] is { FileKind: "img" } item && item.Extension != "svg" ? item : null;

    private async Task CopyImageAsync()
    {
        if (ChosenImage is not { } item) return;
        string? path = ActiveTab.Place is { } place ? await FetchFromPlaceAsync(this, place, item) : item.FullPath;
        if (path == null) return;
        var copying = CopyService.ImageAsync(path);
        if (await Task.WhenAny(copying, Task.Delay(300)) != copying) ShowToast(T("Opening…"));
        ShowToast(await copying);
    }

    /// <summary>One file from a server or a phone is fetched first; more of them have to be copied here by the user.</summary>
    private async Task ShareAsync()
    {
        var items = GetSelectedItems(ActiveGrid).Where(i => !i.IsParentEntry).ToList();
        if (items.Count == 0) return;
        var place = ActiveTab.Place;
        if (place != null && (items.Count > 1 || items[0].IsDirectory)) { ShowToast(T("Copy the files to this computer first.")); return; }
        var paths = place == null ? items.ConvertAll(i => i.FullPath) : await FetchFromPlaceAsync(this, place, items[0]) is { } file ? new List<string> { file } : null;
        if (paths != null) Controls.SharePanel.Show(this, null, paths, place != null, false, ShowToast);
    }

    private async Task PasteFromClipboardAsync(bool move)
    {
        string[] paths;
        bool cut = move;
        try
        {
            var data = Clipboard.GetDataObject();
            paths = PathsIn(data);
            if (paths.Length == 0)
            {
                ShowToast(T("There are no files on the clipboard."));
                return;
            }
            if (data!.GetData(CopyService.EffectFormat) is MemoryStream effect && effect.Length >= 4)
                cut |= ((DragDropEffects)BitConverter.ToInt32(effect.ToArray(), 0) & DragDropEffects.Move) != 0;
            if (cut) Clipboard.Clear();
        }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); return; }
        await PutFilesAsync(paths, ActiveTab.Path, cut);
    }

    // ── New, rename, duplicate, delete ──

    private static string AlreadyExists(string name) => T("“{0}” already exists.", name);

    /// <summary>Asks for a name until it is one that Windows accepts; null when the user gives up.</summary>
    private string? AskName(string title, string label, string suggestion)
    {
        while (true)
        {
            string? name = DialogsService.PromptText(this, title, label, suggestion)?.Trim();
            if (string.IsNullOrEmpty(name)) return null;
            if (name!.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && !name.EndsWith(".", StringComparison.Ordinal)) return name;
            DialogsService.ShowInfo(this, title, T("A name cannot contain \\ / : * ? \" < > | or end with a dot."), "⚠", "#F59E0B");
            suggestion = name;
        }
    }

    private static void Record(string title, UndoStep step)
    {
        var action = new UndoAction { Title = title };
        action.Steps.Add(step);
        HistoryService.Record(action);
    }

    private async Task NewFileAsync()
    {
        if (IsRefused(PlaceAction.Write)) return;
        string? name = AskName(T("New file"), T("Name:"), T(StartValues.NewFile) + StartValues.NewFileExtension);
        if (name == null) { FocusGridRow(ActiveGrid); return; }
        if (ActiveTab.Place is { } place)
        {
            await ChangePlaceAsync(place, async () =>
            {
                await place.NewFileAsync(ActiveTab.Path, name);
                await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
                if (ActiveGrid.SelectedItem is { IsDirectory: false } made && made.Name == name) await place.EditAsync(this, made, ShowToast);
            }, name);
            return;
        }
        string path = Path.Combine(ActiveTab.Path, name);
        try
        {
            if (File.Exists(path) || Directory.Exists(path)) { ShowToast(AlreadyExists(name)); await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name); return; }
            using (new FileStream(path, FileMode.CreateNew)) { }
            Record($"{T("New file")}: {name}", new UndoStep { Kind = UndoStepKind.Created, To = path });
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
            EditorService.OpenEditor(this, path);
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); }
    }

    private async void BtnF4Edit_Click(object sender, RoutedEventArgs e)
    {
        if (IsRefused(PlaceAction.Edit)) return;
        if (ActiveGrid.SelectedItem is { IsDirectory: false } known && SameHere(_leftActive, known) is { } same) { EditorService.OpenEditor(this, same); return; }
        if (ActiveTab.Place is { } place && ActiveGrid.SelectedItem is { IsDirectory: false } there) { await ChangePlaceAsync(place, () => place.EditAsync(this, there, ShowToast), there.Name); return; }
        if (ActiveGrid.SelectedItem is not { IsDirectory: false } item) { ShowToast(NothingSelected); return; }
        if (EditorService.OpenEditor(this, item.FullPath)) await RefreshPanelAsync(_leftActive);
    }

    private async void BtnF7MkDir_Click(object sender, RoutedEventArgs e)
    {
        if (IsRefused(PlaceAction.NewFolder)) return;
        string? name = AskName(T("New folder"), T("Name:"), T(StartValues.NewFolder));
        if (name == null) { FocusGridRow(ActiveGrid); return; }
        if (ActiveTab.Place is { } place) { await ChangePlaceAsync(place, () => place.NewFolderAsync(ActiveTab.Path, name), name); return; }
        string path = Path.Combine(ActiveTab.Path, name);
        try
        {
            if (Directory.Exists(path) || File.Exists(path)) ShowToast(AlreadyExists(name));
            else
            {
                Directory.CreateDirectory(path);
                Record($"{T("New folder")}: {name}", new UndoStep { Kind = UndoStepKind.Created, To = path, IsDirectory = true });
            }
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnF2Rename_Click(object sender, RoutedEventArgs e)
    {
        if (IsRefused(PlaceAction.Rename) || ActiveGrid.SelectedItem is not { IsParentEntry: false } item) return;
        string old = ActiveTab.Place != null ? item.Name.Substring(item.Name.LastIndexOf('/') + 1) : Path.GetFileName(item.FullPath.TrimEnd('\\'));
        string? name = AskName(T("Rename"), T("Name:"), old);
        if (name == null || name == old) { FocusGridRow(ActiveGrid); return; }
        if (ActiveTab.Place is { } place) { await ChangePlaceAsync(place, () => place.RenameAsync(item, name), name); return; }
        string target = Path.Combine(Path.GetDirectoryName(item.FullPath)!, name);
        try
        {
            bool onlyCase = name.Equals(old, StringComparison.OrdinalIgnoreCase);
            if (!onlyCase && (File.Exists(target) || Directory.Exists(target))) ShowToast(AlreadyExists(name));
            else
            {
                SafeCopy.Rename(item.FullPath, target);
                Naming.Moved(item.FullPath, target);
                Record($"{T("Rename")}: {old} → {name}", new UndoStep { Kind = UndoStepKind.Moved, From = item.FullPath, To = target, IsDirectory = item.IsDirectory });
            }
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnDuplicateHere_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0 || IsRefused(PlaceAction.Write)) return;
        if (ActiveTab.Place is PhoneInPanel) { ShowToast(T("This works on local folders only.")); return; }
        using var work = BeginFileWork();
        if (work == null) return;
        bool isLeft = _leftActive;
        string folder = ActiveTab.Path;
        // Copying to the same path makes "name (1)"
        if (ActiveTab.Place is { } place)
        {
            QueueBorder.Visibility = Visibility.Visible;
            if (await place.CopyAsync(this, items, folder, folder, isMove: false) is { } job)
            {
                if (job.Errors.Count > 0) ShowErrors(job);
                RemoveJobLater(job);
            }
            await RefreshPanelAsync(isLeft, focusGrid: true);
            return;
        }
        await RunTransferAsync(items.Select(i => new TransferService.Source(i.FullPath, i.FullPath, i.IsDirectory)).ToList(), folder, isMove: false);
        await RefreshPanelAsync(isLeft, focusGrid: true);
    }

    private async Task DeleteAsync(bool forever)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (IsRefused(PlaceAction.Delete) || items.Count == 0) return;
        KeepSelection(_leftActive);
        if (await DeleteInSiteAsync(items)) return;
        if (ActiveTab.Place is { } place)
        {
            bool isCopyWanted = false;
            await ChangePlaceAsync(place, async () => isCopyWanted = await place.DeleteAsync(this, items));
            if (isCopyWanted) await StartTransferAsync(isMove: false);
            return;
        }
        bool isLeft = _leftActive;
        string folder = ActiveTab.Path;
        // USB sticks, memory cards and network disks have no Recycle Bin, and Windows would delete without a word
        bool hasBin = FileSystemService.HasRecycleBin(folder);
        forever |= !hasBin;
        string what = items.Count == 1 ? $"„{items[0].Name}”" : items.Count.ToString();
        string question = forever
            ? T("Delete permanently: {0}?\nThis cannot be undone.", what)
            : T("Move to the Recycle Bin: {0}?", what);
        if (forever && !hasBin) question += "\n\n" + T("This disk has no Recycle Bin.");
        bool isBlind = forever && items.Exists(i => i.IsDirectory) && SafeCopy.IsFar(folder);
        if (isBlind) question += "\n\n" + T("This server does not tell links from folders. If there is a link to another folder inside, the files in that other folder will be deleted too.");
        // Somebody who thinks of the folder as a copy would lose the file everywhere
        var cloud = Clouds.Of(folder) is { } its && !Clouds.IsKnown(its) ? its : null;
        var known = cloud == null ? null : Ui.Check(T("Do not say this about {0} again", cloud.Name), false);
        if (cloud != null) question += "\n\n" + T("It will also disappear from the account {0} and from your other devices.", cloud.Name);
        if (forever || _confirmDelete || cloud != null)
        {
            if (!DialogsService.ShowConfirm(this, T("Delete"), question, isDanger: forever, enterCancels: isBlind, box: known, yes: T("Delete"))) { FocusGridRow(ActiveGrid); return; }
            if (known?.IsChecked == true) Clouds.Know(cloud!);
        }

        using var work = BeginFileWork();
        if (work == null) return;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        if (items.Count > 1 || items[0].IsDirectory) ShowToast(T("Deleting…"));
        var (deleted, errors) = await Task.Run(() => FileSystemService.DeleteItems(items, forever));
        if (!forever && deleted.Count > 0)
        {
            RecordTrashed(deleted, what);
        }
        FileSystemService.InvalidateFolderSize(folder);
        await RefreshPanelAsync(isLeft, focusGrid: _leftActive == isLeft, selectIndex: index);
        if (errors.Count > 0) DialogsService.ShowInfo(this, T("Delete"), string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
        else ShowToast(forever
            ? $"{T("Deleted")}: {what}"
            : $"{T("In the Recycle Bin")}: {what}   (Ctrl+Z)");
    }

    internal static void RecordTrashed(List<FileEntryItem> deleted, string what)
    {
        var action = new UndoAction { Title = $"{T("Delete")}: {what}" };
        foreach (var it in deleted) action.Steps.Add(new UndoStep { Kind = UndoStepKind.Trashed, From = it.FullPath, IsDirectory = it.IsDirectory });
        HistoryService.Record(action);
    }

    private async Task UndoOrRedoAsync(bool undo)
    {
        using var work = BeginFileWork();
        if (work == null) return;
        var (_, done, _, message) = undo ? await HistoryService.UndoAsync() : await HistoryService.RedoAsync();
        if (done > 0) await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
        ActiveGrid.Focus();
        ShowToast(message);
    }
}
