using System;
using System.Collections.Generic;
using System.Collections.Specialized;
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
        using var work = BeginFileWork();
        if (work == null) return;

        if (ActiveTab.Place is { CopiesItself: true } from) { work.Dispose(); await CopyFromPlaceAsync(from, items, isMove); return; }
        if (OppositeTab.Place is { } to)
        {
            if (ActiveTab.IsRemote) ShowToast(T("Copy through a local folder."));
            else await SendToPlaceAsync(to, items, OppositeTab.Path, isMove);
            return;
        }
        if (ActiveTab.IsRemote || OppositeTab.IsRemote) { await TransferWithServerAsync(items, isMove); return; }

        bool isLeft = _leftActive;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        string dest = OppositeTab.Path;
        var sources = items.Select(i => new TransferService.Source(i.FullPath, Path.Combine(dest, Path.GetFileName(i.FullPath.TrimEnd('\\'))), i.IsDirectory)).ToList();
        await RunTransferAsync(sources, dest, isMove);
        await Task.WhenAll(RefreshPanelAsync(isLeft, selectIndex: isMove ? index : null), RefreshPanelAsync(!isLeft));
    }

    private static string NothingSelected => T("Select files or folders first.");

    /// <summary>Puts a job into the queue and completes when it ends. Problems with single files are shown together at the end.</summary>
    private async Task RunTransferAsync(List<TransferService.Source> sources, string dest, bool isMove, bool askAboutConflicts = true)
    {
        TransferJob? job = null;
        if (isMove && !await MayMoveAsync(sources)) return;
        QueueBorder.Visibility = Visibility.Visible;
        await TransferService.RunAsync(sources, dest, isMove,
            j => { job = j; TransferService.Jobs.Insert(0, j); },
            () => { },
            askAboutConflicts ? list => Dispatcher.Invoke(() => DialogsService.ShowConflicts(this, dest, list)) : null);
        FileSystemService.InvalidateFolderSize(dest);
        foreach (var s in sources) FileSystemService.InvalidateFolderSize(s.Path);
        _ = RefreshDrivesAsync();
        if (job == null) return;
        if (job.Errors.Count > 0) ShowErrors(job);
        RemoveJobLater(job);
    }

    /// <summary>
    /// Asks before files in folders of a server in the network are moved one by one: links there look like folders. A folder
    /// that only gets a new path goes with its links as they are.
    /// </summary>
    private async Task<bool> MayMoveAsync(List<TransferService.Source> sources)
    {
        bool isBlind = await Task.Run(() => sources.Exists(s => s.IsDirectory && SafeCopy.IsFar(s.Path)
            && (!string.Equals(Path.GetPathRoot(s.Path), Path.GetPathRoot(s.Target), StringComparison.OrdinalIgnoreCase) || Directory.Exists(SafeCopy.Long(s.Target)) || File.Exists(SafeCopy.Long(s.Target)))));
        return !isBlind || DialogsService.ShowConfirm(this, T("Move"), T("This server does not tell links from folders. If there is a link to another folder inside, the files in that other folder will be moved too."), yes: T("Move"), enterCancels: true);
    }

    private void ShowErrors(TransferJob job)
    {
        const int shown = 12;
        string text = string.Join("\n\n", job.Errors.Take(shown));
        if (job.Errors.Count > shown) text += $"\n\n… +{job.Errors.Count - shown}";
        DialogsService.ShowInfo(this, job.Title, text, "⚠", "#F59E0B");
    }

    private async void RemoveJobLater(TransferJob job)
    {
        await Task.Delay(job.Errors.Count > 0 ? 60_000 : 15_000);
        TransferService.Jobs.Remove(job);
        if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
    }

    private async Task TransferWithServerAsync(List<FileEntryItem> items, bool isMove)
    {
        if (isMove) { ShowToast(T("Moving to or from a server is not supported. Copy instead.")); return; }
        if (ActiveTab.IsRemote && OppositeTab.IsRemote) { ShowToast(T("Copy through a local folder.")); return; }
        var from = ActiveTab;
        var to = OppositeTab;
        bool isLeft = _leftActive, download = from.IsRemote;
        var server = download ? from : to;
        string what = items.Count == 1 ? items[0].Name : items.Count.ToString();
        var job = new TransferJob { Title = T(download ? "Download: {0}" : "Upload: {0}", what), DetailText = T("Connecting…") };
        TransferService.Jobs.Insert(0, job);
        QueueBorder.Visibility = Visibility.Visible;
        await RemoteClientService.CopyAsync(server.RemoteSite!, server.SessionPassword, download, items, to.Path, job, names => Dispatcher.Invoke(() =>
        {
            const int shown = 10;
            string list = string.Join("\n", names.Take(shown)) + (names.Count > shown ? "\n" + T("+ {0} more", names.Count - shown) : "");
            return DialogsService.ShowReplaceOnServer(this, list);
        }));
        if (job.Errors.Count > 0) ShowErrors(job);
        RemoveJobLater(job);
        await RefreshPanelAsync(!isLeft);
    }

    // ── Drag and drop, also with other programs ──

    private void Grid_DragStarted(object? sender, EventArgs e)
    {
        if (sender is not FileListView grid) return;
        var paths = GetSelectedItems(grid).Where(i => !i.IsRemote).Select(i => i.FullPath).ToArray();
        if (paths.Length > 0) DragDrop.DoDragDrop(grid, new DataObject(DataFormats.FileDrop, paths), DragDropEffects.Copy | DragDropEffects.Move);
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
        if (tab.IsRemote && tab.Place == null) return null;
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
    private void AcceptFiles(FrameworkElement target, string? dest)
    {
        target.AllowDrop = true;
        void Over(object sender, DragEventArgs e)
        {
            e.Effects = EffectOf(e, dest);
            e.Handled = true;
        }
        target.DragEnter += Over;
        target.DragOver += Over;
        target.Drop += async (_, e) => { e.Handled = true; if (dest != null) await DropAsync(dest, e); };
    }

    private static DragDropEffects EffectOf(DragEventArgs e, string? dest) => !e.Data.GetDataPresent(DataFormats.FileDrop) || dest == null ? DragDropEffects.None
        : e.KeyStates.HasFlag(DragDropKeyStates.ShiftKey) ? DragDropEffects.Move : DragDropEffects.Copy;

    private async Task DropAsync(string dest, DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } paths) return;
        bool isMove = e.KeyStates.HasFlag(DragDropKeyStates.ShiftKey);
        // Letting go over the same folder is a slip of the hand, not a wish for a second copy
        paths = paths.Where(p => !IsIn(p, dest) && !p.TrimEnd('\\').Equals(dest.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)).ToArray();
        await PutFilesAsync(paths, dest, isMove);
    }

    private static bool IsIn(string path, string folder) =>
        string.Equals(Path.GetDirectoryName(path.TrimEnd('\\'))?.TrimEnd('\\'), folder.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

    private async Task PutFilesAsync(string[] paths, string dest, bool isMove)
    {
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

    private const string DropEffectFormat = "Preferred DropEffect";

    private void CopyToClipboard(bool cut)
    {
        var paths = GetSelectedItems(ActiveGrid).Where(i => !i.IsRemote).Select(i => i.FullPath).ToArray();
        if (paths.Length == 0) { ShowToast(NothingSelected); return; }
        var list = new StringCollection();
        list.AddRange(paths);
        var data = new DataObject();
        data.SetFileDropList(list);
        data.SetData(DropEffectFormat, new MemoryStream(BitConverter.GetBytes((int)(cut ? DragDropEffects.Move : DragDropEffects.Copy | DragDropEffects.Link))));
        try
        {
            Clipboard.SetDataObject(data, copy: true);
            ShowToast(cut
                ? T("Cut: {0}. Paste with Ctrl+V.", paths.Length)
                : T("Copied: {0}. Paste with Ctrl+V.", paths.Length));
        }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); } // held by another program
    }

    private async Task PasteFromClipboardAsync(bool move)
    {
        if (ActiveTab.IsRemote && ActiveTab.Place == null) return;
        string[] paths;
        bool cut = move;
        try
        {
            var data = Clipboard.GetDataObject();
            if (data?.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } found)
            {
                ShowToast(T("There are no files on the clipboard."));
                return;
            }
            paths = found;
            if (data.GetData(DropEffectFormat) is MemoryStream effect && effect.Length >= 4)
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
        if (ActiveTab.Place != null) { ShowToast(T("This works on local folders only.")); return; }
        if (ActiveTab.IsRemote) return;
        string? name = AskName(T("New file"), T("Name:"), T(StartValues.NewFile) + StartValues.NewFileExtension);
        if (name == null) { FocusGridRow(ActiveGrid); return; }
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
        if (ActiveTab.Place is { } place && ActiveGrid.SelectedItem is { IsDirectory: false } there) { await ChangePlaceAsync(place, () => place.EditAsync(this, there, ShowToast), there.Name); return; }
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not { IsDirectory: false } item) { ShowToast(NothingSelected); return; }
        if (EditorService.OpenEditor(this, item.FullPath)) await RefreshPanelAsync(_leftActive);
    }

    private async void BtnF7MkDir_Click(object sender, RoutedEventArgs e)
    {
        if (IsRefused(PlaceAction.NewFolder) || ActiveTab.IsRemote && ActiveTab.Place == null) return;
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
        if (IsRefused(PlaceAction.Rename) || ActiveTab.IsRemote && ActiveTab.Place == null || ActiveGrid.SelectedItem is not { IsParentEntry: false } item) return;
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
                Record($"{T("Rename")}: {old} → {name}", new UndoStep { Kind = UndoStepKind.Moved, From = item.FullPath, To = target, IsDirectory = item.IsDirectory });
            }
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnDuplicateHere_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (ActiveTab.IsRemote || items.Count == 0) return;
        using var work = BeginFileWork();
        if (work == null) return;
        bool isLeft = _leftActive;
        string folder = ActiveTab.Path;
        // Copying to the same path makes "name (1)"
        await RunTransferAsync(items.Select(i => new TransferService.Source(i.FullPath, i.FullPath, i.IsDirectory)).ToList(), folder, isMove: false);
        await RefreshPanelAsync(isLeft, focusGrid: true);
    }

    private async Task DeleteAsync(bool forever)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (IsRefused(PlaceAction.Delete) || items.Count == 0) return;
        if (ActiveTab.Place is { } place)
        {
            bool isCopyWanted = false;
            await ChangePlaceAsync(place, async () => isCopyWanted = await place.DeleteAsync(this, items));
            if (isCopyWanted) await StartTransferAsync(isMove: false);
            return;
        }
        if (ActiveTab.IsRemote) return;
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
        if ((forever || _confirmDelete) && !DialogsService.ShowConfirm(this, T("Delete"), question, isDanger: forever, enterCancels: isBlind)) { FocusGridRow(ActiveGrid); return; }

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

    private static void RecordTrashed(List<FileEntryItem> deleted, string what)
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
