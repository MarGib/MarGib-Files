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

    private async void BtnF5Copy_Click(object sender, RoutedEventArgs e) => await StartTransferAsync(false);
    private async void BtnF6Move_Click(object sender, RoutedEventArgs e) => await StartTransferAsync(true);

    private async Task StartTransferAsync(bool isMove)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count == 0) { ShowToast(NothingSelected); return; }
        using var work = BeginFileWork();
        if (work == null) return;

        if (ActiveTab.IsRemote || OppositeTab.IsRemote) { await TransferWithServerAsync(items, isMove); return; }

        bool isLeft = _leftActive;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        string dest = OppositeTab.Path;
        var sources = items.Select(i => new TransferService.Source(i.FullPath, Path.Combine(dest, Path.GetFileName(i.FullPath.TrimEnd('\\'))), i.IsDirectory)).ToList();
        await RunTransferAsync(sources, dest, isMove);
        await Task.WhenAll(RefreshPanelAsync(isLeft, selectIndex: isMove ? index : null), RefreshPanelAsync(!isLeft));
    }

    private static string NothingSelected => UiStrings.Pick("Select files or folders first.", "Najpierw zaznacz pliki lub foldery.", "Zuerst Dateien oder Ordner auswählen.", "Sélectionnez d’abord des fichiers ou dossiers.", "Seleziona prima file o cartelle.", "Selecciona primero archivos o carpetas.", "Selecteer eerst bestanden of mappen.", "Selecione primeiro ficheiros ou pastas.", "Nejprve vyberte soubory nebo složky.", "Спочатку виберіть файли або папки.");

    /// <summary>Puts a job into the queue and completes when it ends. Problems with single files are shown together at the end.</summary>
    private async Task RunTransferAsync(List<TransferService.Source> sources, string dest, bool isMove, bool askAboutConflicts = true)
    {
        TransferJob? job = null;
        QueueBorder.Visibility = Visibility.Visible;
        await TransferService.RunAsync(sources, dest, isMove,
            j => { job = j; TransferService.Jobs.Insert(0, j); ShowActiveJobs(); },
            () => { },
            askAboutConflicts ? (src, dst) => Dispatcher.Invoke(() => DialogsService.ShowConflictDialog(this, src, dst)) : null);
        ShowActiveJobs();
        FileSystemService.InvalidateFolderSize(dest);
        foreach (var s in sources) FileSystemService.InvalidateFolderSize(s.Path);
        if (job == null) return;
        if (job.Errors.Count > 0) ShowErrors(job);
        RemoveJobLater(job);
    }

    private void ShowActiveJobs()
    {
        int active = TransferService.Jobs.Count(j => !j.IsDone && !j.IsFailed);
        TxtActiveBadge.Text = active > 0 ? $"⇄ {active}" : $"v{UpdateService.CurrentVersion}";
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
        if (isMove || ActiveTab.IsRemote == OppositeTab.IsRemote)
        {
            ShowToast(UiStrings.Pick("With a server only copying is possible.", "Z serwerem można tylko kopiować.", "Mit einem Server ist nur Kopieren möglich.", "Avec un serveur, seule la copie est possible.", "Con un server è possibile solo copiare.", "Con un servidor solo se puede copiar.", "Met een server kan alleen worden gekopieerd.", "Com um servidor só é possível copiar.", "Se serverem lze jen kopírovat.", "Із сервером можна лише копіювати."));
            return;
        }
        var from = ActiveTab;
        var to = OppositeTab;
        bool isLeft = _leftActive;
        int done = 0;
        foreach (var it in items.Where(i => !i.IsDirectory))
        {
            try
            {
                ShowToast($"{++done}/{items.Count}: {it.Name}");
                if (from.IsRemote) await RemoteClientService.DownloadFtpFileAsync(from.RemoteSite!, it.FullPath, Path.Combine(to.Path, it.Name), from.SessionPassword);
                else await RemoteClientService.UploadFtpFileAsync(to.RemoteSite!, it.FullPath, to.Path, to.SessionPassword);
            }
            catch (Exception ex)
            {
                DialogsService.ShowInfo(this, it.Name, ex.Message, "⚠", "#EF4444");
                break;
            }
        }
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
        var target = sender is FileListView grid ? DropTarget(grid, e) : null;
        e.Effects = !e.Data.GetDataPresent(DataFormats.FileDrop) || target == null ? DragDropEffects.None
            : e.KeyStates.HasFlag(DragDropKeyStates.ShiftKey) ? DragDropEffects.Move : DragDropEffects.Copy;
        e.Handled = true;
    }

    /// <summary>The folder under the pointer, or the one that the panel shows.</summary>
    private string? DropTarget(FileListView grid, DragEventArgs e)
    {
        var tab = Tab(ReferenceEquals(grid, GridLeft));
        if (tab.IsRemote) return null;
        return grid.ItemAt(e.GetPosition(grid)) is { IsDirectory: true } folder ? folder.FullPath : tab.Path;
    }

    private async void GridLeft_Drop(object sender, DragEventArgs e) => await HandleDropAsync(GridLeft, e);
    private async void GridRight_Drop(object sender, DragEventArgs e) => await HandleDropAsync(GridRight, e);

    private async Task HandleDropAsync(FileListView grid, DragEventArgs e)
    {
        string? dest = DropTarget(grid, e);
        if (dest == null || e.Data.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } paths) return;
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
                ? UiStrings.Pick($"Cut: {paths.Length}. Paste with Ctrl+V.", $"Wycięto: {paths.Length}. Wklej przez Ctrl+V.", $"Ausgeschnitten: {paths.Length}. Einfügen mit Strg+V.", $"Coupé : {paths.Length}. Collez avec Ctrl+V.", $"Tagliati: {paths.Length}. Incolla con Ctrl+V.", $"Cortados: {paths.Length}. Pega con Ctrl+V.", $"Geknipt: {paths.Length}. Plak met Ctrl+V.", $"Cortados: {paths.Length}. Cole com Ctrl+V.", $"Vyjmuto: {paths.Length}. Vložte pomocí Ctrl+V.", $"Вирізано: {paths.Length}. Вставте через Ctrl+V.")
                : UiStrings.Pick($"Copied: {paths.Length}. Paste with Ctrl+V.", $"Skopiowano: {paths.Length}. Wklej przez Ctrl+V.", $"Kopiert: {paths.Length}. Einfügen mit Strg+V.", $"Copié : {paths.Length}. Collez avec Ctrl+V.", $"Copiati: {paths.Length}. Incolla con Ctrl+V.", $"Copiados: {paths.Length}. Pega con Ctrl+V.", $"Gekopieerd: {paths.Length}. Plak met Ctrl+V.", $"Copiados: {paths.Length}. Cole com Ctrl+V.", $"Zkopírováno: {paths.Length}. Vložte pomocí Ctrl+V.", $"Скопійовано: {paths.Length}. Вставте через Ctrl+V."));
        }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); } // held by another program
    }

    private async Task PasteFromClipboardAsync()
    {
        if (ActiveTab.IsRemote) return;
        string[] paths;
        bool cut = false;
        try
        {
            var data = Clipboard.GetDataObject();
            if (data?.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } found)
            {
                ShowToast(UiStrings.Pick("There are no files on the clipboard.", "W schowku nie ma plików.", "Keine Dateien in der Zwischenablage.", "Aucun fichier dans le presse-papiers.", "Nessun file negli appunti.", "No hay archivos en el portapapeles.", "Geen bestanden op het klembord.", "Não há ficheiros na área de transferência.", "Ve schránce nejsou soubory.", "У буфері обміну немає файлів."));
                return;
            }
            paths = found;
            if (data.GetData(DropEffectFormat) is MemoryStream effect && effect.Length >= 4)
                cut = ((DragDropEffects)BitConverter.ToInt32(effect.ToArray(), 0) & DragDropEffects.Move) != 0;
            if (cut) Clipboard.Clear();
        }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); return; }
        await PutFilesAsync(paths, ActiveTab.Path, cut);
    }

    // ── New, rename, duplicate, delete ──

    private static string AlreadyExists(string name) => UiStrings.Pick($"“{name}” already exists.", $"„{name}” już istnieje.", $"„{name}“ existiert bereits.", $"« {name} » existe déjà.", $"“{name}” esiste già.", $"«{name}» ya existe.", $"“{name}” bestaat al.", $"“{name}” já existe.", $"„{name}“ už existuje.", $"«{name}» уже існує.");

    /// <summary>Asks for a name until it is one that Windows accepts; null when the user gives up.</summary>
    private string? AskName(string title, string label, string suggestion)
    {
        while (true)
        {
            string? name = DialogsService.PromptText(this, title, label, suggestion)?.Trim();
            if (string.IsNullOrEmpty(name)) return null;
            if (name!.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && !name.EndsWith(".", StringComparison.Ordinal)) return name;
            DialogsService.ShowInfo(this, title, UiStrings.Pick("A name cannot contain \\ / : * ? \" < > | or end with a dot.", "Nazwa nie może zawierać \\ / : * ? \" < > | ani kończyć się kropką.", "Ein Name darf kein \\ / : * ? \" < > | enthalten und nicht mit einem Punkt enden.", "Un nom ne peut pas contenir \\ / : * ? \" < > | ni finir par un point.", "Un nome non può contenere \\ / : * ? \" < > | né finire con un punto.", "Un nombre no puede contener \\ / : * ? \" < > | ni terminar en punto.", "Een naam mag geen \\ / : * ? \" < > | bevatten en niet op een punt eindigen.", "Um nome não pode conter \\ / : * ? \" < > | nem terminar com um ponto.", "Název nesmí obsahovat \\ / : * ? \" < > | ani končit tečkou.", "Назва не може містити \\ / : * ? \" < > | або закінчуватися крапкою."), "⚠", "#F59E0B");
            suggestion = name;
        }
    }

    private static void Record(string title, UndoStep step)
    {
        var action = new UndoAction { Title = title };
        action.Steps.Add(step);
        HistoryService.Record(action);
    }

    private async void BtnNewFile_Click(object sender, RoutedEventArgs e) => await NewFileAsync();

    private async Task NewFileAsync()
    {
        if (ActiveTab.IsRemote) return;
        string? name = AskName(UiStrings.NewFile, UiStrings.NameLabel, "notes.txt");
        if (name == null) { FocusGridRow(ActiveGrid); return; }
        string path = Path.Combine(ActiveTab.Path, name);
        try
        {
            if (!File.Exists(path))
            {
                using (new FileStream(path, FileMode.CreateNew)) { }
                Record($"{UiStrings.NewFile}: {name}", new UndoStep { Kind = UndoStepKind.Created, To = path });
            }
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
            EditorService.OpenEditor(this, path);
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); }
    }

    private async void BtnF4Edit_Click(object sender, RoutedEventArgs e)
    {
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) { await NewFileAsync(); return; }
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not { IsDirectory: false } item) { ShowToast(NothingSelected); return; }
        if (EditorService.OpenEditor(this, item.FullPath)) await RefreshPanelAsync(_leftActive);
    }

    private async void BtnF7MkDir_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string? name = AskName(UiStrings.NewFolder, UiStrings.NameLabel, UiStrings.NewFolder);
        if (name == null) { FocusGridRow(ActiveGrid); return; }
        string path = Path.Combine(ActiveTab.Path, name);
        try
        {
            if (Directory.Exists(path) || File.Exists(path)) ShowToast(AlreadyExists(name));
            else
            {
                Directory.CreateDirectory(path);
                Record($"{UiStrings.NewFolder}: {name}", new UndoStep { Kind = UndoStepKind.Created, To = path, IsDirectory = true });
            }
            await RefreshPanelAsync(_leftActive, focusGrid: true, selectName: name);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex.Message); FocusGridRow(ActiveGrid); }
    }

    private async void BtnF2Rename_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote || ActiveGrid.SelectedItem is not { IsParentEntry: false } item) return;
        string old = Path.GetFileName(item.FullPath.TrimEnd('\\'));
        string? name = AskName(UiStrings.Rename, UiStrings.NameLabel, old);
        if (name == null || name == old) { FocusGridRow(ActiveGrid); return; }
        string target = Path.Combine(Path.GetDirectoryName(item.FullPath)!, name);
        try
        {
            bool onlyCase = name.Equals(old, StringComparison.OrdinalIgnoreCase);
            if (!onlyCase && (File.Exists(target) || Directory.Exists(target))) ShowToast(AlreadyExists(name));
            else
            {
                SafeCopy.Rename(item.FullPath, target);
                Record($"{UiStrings.Rename}: {old} → {name}", new UndoStep { Kind = UndoStepKind.Moved, From = item.FullPath, To = target, IsDirectory = item.IsDirectory });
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

    private async void BtnF8Delete_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (ActiveTab.IsRemote || items.Count == 0) return;
        bool isLeft = _leftActive;
        string folder = ActiveTab.Path;
        // USB sticks, memory cards and network disks have no Recycle Bin, and Windows would delete without a word
        bool hasBin = FileSystemService.HasRecycleBin(folder);
        bool forever = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) || !hasBin;
        string what = items.Count == 1 ? $"„{items[0].Name}”" : items.Count.ToString();
        string question = forever
            ? UiStrings.Pick($"Delete permanently: {what}?\nThis cannot be undone.", $"Usunąć trwale: {what}?\nTego nie da się cofnąć.", $"Endgültig löschen: {what}?\nDas kann nicht rückgängig gemacht werden.", $"Supprimer définitivement : {what} ?\nCette action est irréversible.", $"Eliminare definitivamente: {what}?\nNon si può annullare.", $"¿Eliminar definitivamente: {what}?\nNo se puede deshacer.", $"Definitief verwijderen: {what}?\nDit kan niet ongedaan worden gemaakt.", $"Eliminar definitivamente: {what}?\nNão é possível desfazer.", $"Trvale smazat: {what}?\nTuto akci nelze vrátit.", $"Видалити назавжди: {what}?\nЦе не можна скасувати.")
            : UiStrings.Pick($"Move to the Recycle Bin: {what}?", $"Przenieść do Kosza: {what}?", $"In den Papierkorb verschieben: {what}?", $"Mettre à la Corbeille : {what} ?", $"Spostare nel Cestino: {what}?", $"¿Mover a la Papelera: {what}?", $"Naar de Prullenbak verplaatsen: {what}?", $"Mover para a Reciclagem: {what}?", $"Přesunout do koše: {what}?", $"Перемістити до Кошика: {what}?");
        if (forever && !hasBin) question += "\n\n" + UiStrings.Pick("This disk has no Recycle Bin.", "Ten dysk nie ma Kosza.", "Dieses Laufwerk hat keinen Papierkorb.", "Ce disque n’a pas de Corbeille.", "Questo disco non ha un Cestino.", "Este disco no tiene Papelera.", "Dit station heeft geen Prullenbak.", "Este disco não tem Reciclagem.", "Tento disk nemá koš.", "Цей диск не має Кошика.");
        if ((forever || _confirmDelete) && !DialogsService.ShowConfirm(this, UiStrings.Delete, question, isDanger: forever)) { FocusGridRow(ActiveGrid); return; }

        using var work = BeginFileWork();
        if (work == null) return;
        int index = Math.Max(0, ActiveGrid.SelectedIndex);
        if (items.Count > 1 || items[0].IsDirectory) ShowToast(UiStrings.Pick("Deleting…", "Usuwanie…", "Wird gelöscht…", "Suppression…", "Eliminazione…", "Eliminando…", "Verwijderen…", "A eliminar…", "Mazání…", "Видалення…"));
        var (deleted, errors) = await Task.Run(() => FileSystemService.DeleteItems(items, forever));
        if (!forever && deleted.Count > 0)
        {
            var action = new UndoAction { Title = $"{UiStrings.Delete}: {what}" };
            foreach (var it in deleted) action.Steps.Add(new UndoStep { Kind = UndoStepKind.Trashed, From = it.FullPath, IsDirectory = it.IsDirectory });
            HistoryService.Record(action);
        }
        FileSystemService.InvalidateFolderSize(folder);
        await RefreshPanelAsync(isLeft, focusGrid: _leftActive == isLeft, selectIndex: index);
        if (errors.Count > 0) DialogsService.ShowInfo(this, UiStrings.Delete, string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
        else ShowToast(forever
            ? $"{UiStrings.Pick("Deleted", "Usunięto", "Gelöscht", "Supprimé", "Eliminati", "Eliminados", "Verwijderd", "Eliminados", "Smazáno", "Видалено")}: {what}"
            : $"{UiStrings.Pick("In the Recycle Bin", "W Koszu", "Im Papierkorb", "Dans la Corbeille", "Nel Cestino", "En la Papelera", "In de Prullenbak", "Na Reciclagem", "V koši", "У Кошику")}: {what}   (Ctrl+Z)");
    }

    private async void BtnUndo_Click(object sender, RoutedEventArgs e) => await UndoOrRedoAsync(undo: true);
    private async void BtnRedo_Click(object sender, RoutedEventArgs e) => await UndoOrRedoAsync(undo: false);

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
