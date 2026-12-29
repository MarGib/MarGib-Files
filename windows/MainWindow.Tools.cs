using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;

namespace MarGibFiles;

/// <summary>Commands that open a tool or work on the contents of files.</summary>
public partial class MainWindow
{
    private static string OneFile => T("Select one file.");
    private void ShowProblem(string title, string text) => DialogsService.ShowInfo(this, title, text, "⚠", "#F59E0B");

    /// <summary>Runs a longer operation: blocked during an update, with a note at the start and any error in a dialog.</summary>
    private async Task WorkAsync(string title, string note, Func<Task<string>> action)
    {
        using var work = BeginFileWork();
        if (work == null) return;
        ShowToast(note);
        _toastTimer.Stop(); // the note stays as long as the work takes
        try
        {
            string done = await action();
            await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
            if (done.Length > 0) ShowToast(done);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.Cryptography.CryptographicException or NotSupportedException or ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            DialogsService.ShowInfo(this, title, ex.Message, "✕", "#EF4444");
        }
        if (TxtToast.Text == note) ToastBorder.Visibility = Visibility.Collapsed;
    }

    private bool OneLocalFile(out FileEntryItem item)
    {
        item = ActiveGrid.SelectedItem!;
        if (!ActiveTab.IsRemote && item is { IsParentEntry: false, IsDirectory: false }) return true;
        ShowToast(ActiveTab.IsRemote ? T("This works on local folders only.") : OneFile);
        return false;
    }

    /// <summary>Where the results of tools go: the other panel, or this one when the other shows a server.</summary>
    private string ResultFolder => OppositeTab.IsRemote ? ActiveTab.Path : OppositeTab.Path;

    private async void ToolbarButton_Click(object sender, RoutedEventArgs e) => await _commands[(string)((FrameworkElement)sender).Tag].Run();

    private static void OpenLink(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { } // no browser
    }

    // ── Looking ──

    private async void BtnQuickLook_Click(object sender, RoutedEventArgs e) => await LookAsync();

    private async Task LookAsync()
    {
        var (grid, place) = (ActiveGrid, ActiveTab.Place);
        if (grid.SelectedItem is not { IsParentEntry: false } item || place != null && item.IsDirectory) return;
        Task<string?> Fetch(Window window, FileEntryItem file) => place == null ? Task.FromResult<string?>(file.FullPath) : FetchFromPlaceAsync(window, place, file);
        if (await Fetch(this, item) is { } path) QuickLookWindow.Show(this, path, step: grid.StepFile, fetch: Fetch);
    }

    private void MiReveal_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string argument = ActiveGrid.SelectedItem is { IsParentEntry: false } item ? $"/select,\"{item.FullPath}\"" : $"\"{ActiveTab.Path}\"";
        Process.Start("explorer.exe", argument);
    }

    private void MiCopyPath_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        string text = items.Count > 0 ? string.Join(Environment.NewLine, items.Select(i => i.FullPath)) : ActiveTab.Path;
        try { System.Windows.Clipboard.SetText(text); ShowToast(T("Path copied.")); }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); }
    }

    private void BtnMetadata_Click(object sender, RoutedEventArgs e) { if (OneLocalFile(out var it)) ProDialogsService.ShowMetadataDialog(this, it.FullPath); }

    private async void BtnHash_Click(object sender, RoutedEventArgs e)
    {
        var files = GetSelectedItems(ActiveGrid).Where(i => !i.IsDirectory && !i.IsRemote).ToList();
        if (files.Count > 1)
        {
            await WorkAsync(T("Checksums"), T("Calculating…"), async () =>
            {
                var sums = new List<DialogsService.FileSums>();
                foreach (var f in files)
                {
                    try { var (sha, md5) = await FileSystemService.ComputeHashesAsync(f.FullPath); sums.Add(new() { Name = f.Name, Sha256 = sha, Md5 = md5 }); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { sums.Add(new() { Name = f.Name, Sha256 = ex.Message }); }
                }
                DialogsService.ShowHashesDialog(this, sums);
                return "";
            });
            return;
        }
        if (!OneLocalFile(out var item)) return;
        await WorkAsync(T("Checksums"), T("Calculating…"), async () =>
        {
            var (sha, md5) = await FileSystemService.ComputeHashesAsync(item.FullPath);
            DialogsService.ShowHashesDialog(this, item.Name, sha, md5);
            return "";
        });
    }

    private async void BtnShaCreate_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        string folder = ActiveTab.Path, file = Path.Combine(folder, "checksums.sha256");
        if (File.Exists(file)) file = TransferService.FreeName(file); // an old list tells what has changed since then
        await WorkAsync(T("Checksums"), T("Calculating…"), async () => T("{0}, files: {1}", Path.GetFileName(file), await ProToolsService.CreateSha256ManifestAsync(folder, file)));
    }

    private async void BtnShaVerify_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        await WorkAsync(T("Checksums"), T("Checking…"), async () =>
        {
            var (ok, changed, missing) = await ProToolsService.VerifySha256ManifestAsync(item.FullPath);
            if (ok + changed.Count + missing.Count == 0) throw new InvalidDataException(T("This is not a SHA-256 list."));
            var wrong = changed.Concat(missing).ToList();
            bool good = wrong.Count == 0;
            string names = string.Join("\n", wrong.Take(10)) + (wrong.Count > 10 ? "\n" + T("+ {0} more", wrong.Count - 10) : "");
            DialogsService.ShowInfo(this, T(good ? "All files are intact." : "Some files differ."), T("Correct: {0}\nChanged: {1}\nMissing: {2}", ok, changed.Count, missing.Count) + (good ? "" : "\n\n" + names), good ? "✓" : "⚠", good ? "#22C55E" : "#F59E0B");
            return "";
        });
    }

    // ── Archives and encryption ──

    private async void BtnPackZip_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        if (items.Count == 0) { ShowToast(NothingSelected); return; }
        string first = Path.GetFileName(items[0].FullPath.TrimEnd('\\'));
        string? name = AskName(T("Pack to ZIP"), T("Name:"), (items.Count == 1 ? (items[0].IsDirectory ? first : Path.GetFileNameWithoutExtension(first)) : Path.GetFileName(ActiveTab.Path.TrimEnd('\\')).Trim(':')) + ".zip");
        if (name == null) return;
        if (!name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) name += ".zip";
        string folder = ZipService.CommonFolder(items.Select(i => i.FullPath)) ?? ActiveTab.Path;
        string target = Path.Combine(folder, name);
        if (File.Exists(target)) target = TransferService.FreeName(target);
        await WorkAsync(T("Pack to ZIP"), T("Packing…"), async () =>
        {
            var skipped = await Task.Run(() => ZipService.Pack(items.Select(i => i.FullPath).ToList(), target));
            if (skipped.Count > 0) ShowProblem(T("Pack to ZIP"), string.Join("\n", skipped.Take(12)));
            return T("Packed: {0} ({1})", Path.GetFileName(target), FileEntryItem.FormatBytes(new FileInfo(target).Length));
        });
    }

    private async void BtnUnpackZip_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        string target = Path.Combine(ResultFolder, Path.GetFileNameWithoutExtension(item.Name));
        if (Directory.Exists(target) || File.Exists(target)) target = TransferService.FreeName(target);
        await WorkAsync(T("Unpack"), T("Unpacking…"), async () =>
        {
            var skipped = await Task.Run(() => ZipService.Unpack(item.FullPath, target));
            if (skipped.Count > 0) ShowProblem(T("Unpack"), string.Join("\n", skipped.Take(12)));
            return T("Unpacked to: {0}", target);
        });
    }

    private async void BtnBrowseZip_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        try { ProDialogsService.ShowZipBrowser(this, item.FullPath, ResultFolder); }
        catch (InvalidDataException) { ShowProblem(item.Name, T("This is not a ZIP archive.")); }
        await RefreshPanelAsync(!_leftActive);
    }

    private async void BtnSplit_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        string? answer = DialogsService.PromptText(this, T("Split file"), T("Size of one part in MB:"), StartValues.SplitMegabytes.ToString());
        if (answer == null) return;
        if (!int.TryParse(answer, out int mb) || mb < 1) { ShowToast(T("Enter a number of megabytes.")); return; }
        if (item.SizeBytes / (mb * 1024L * 1024) >= 999) { ShowProblem(T("Split file"), T("That would make more than 999 parts. Choose a larger size.")); return; }
        await WorkAsync(T("Split file"), T("Splitting…"), async () => T("Parts created: {0}", await ProToolsService.SplitFileAsync(item.FullPath, ResultFolder, mb)));
    }

    private async void BtnJoin_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        if (!System.Text.RegularExpressions.Regex.IsMatch(item.Name, @"\.\d{3}$")) { ShowToast(T("Select a part such as name.001.")); return; }
        string target = Path.Combine(ResultFolder, Path.GetFileName(item.FullPath.Substring(0, item.FullPath.Length - 4)));
        if (File.Exists(target)) target = TransferService.FreeName(target);
        await WorkAsync(T("Join Parts (.001)"), T("Joining…"), async () => T("Joined {0} parts: {1}", await ProToolsService.JoinFilesAsync(item.FullPath, target), Path.GetFileName(target)));
    }

    private async void BtnEncrypt_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        string title = T("Encrypt with AES-256");
        string? password = DialogsService.PromptPassword(this, title, T("Password. There is no way to recover it."));
        if (string.IsNullOrEmpty(password)) return;
        string? again = DialogsService.PromptPassword(this, title, T("Repeat the password"));
        if (again == null) return;
        if (again != password) { ShowProblem(title, T("The passwords differ.")); return; }
        string target = item.FullPath + Encryption.Extension;
        if (File.Exists(target)) target = TransferService.FreeName(target);
        await WorkAsync(title, T("Encrypting…"), async () =>
        {
            await Encryption.EncryptAsync(item.FullPath, target, password!);
            return T("Encrypted: {0}. The original stays.", Path.GetFileName(target));
        });
    }

    private async void BtnDecrypt_Click(object sender, RoutedEventArgs e)
    {
        if (!OneLocalFile(out var item)) return;
        string? extension = Encryption.Extensions.FirstOrDefault(x => item.Name.EndsWith(x, StringComparison.OrdinalIgnoreCase));
        if (extension == null) { ShowToast(T("Select an .mgenc file.")); return; }
        string? password = DialogsService.PromptPassword(this, T("Decrypt"), T("Password:"));
        if (string.IsNullOrEmpty(password)) return;
        string target = item.FullPath.Substring(0, item.FullPath.Length - extension.Length);
        if (File.Exists(target)) target = TransferService.FreeName(target);
        await WorkAsync(T("Decrypt"), T("Decrypting…"), async () =>
        {
            await Encryption.DecryptAsync(item.FullPath, target, password!);
            return T("Decrypted: {0}", Path.GetFileName(target));
        });
    }

    // ── Lists, tags, selection ──

    private void BtnExportList_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Filter = "CSV (*.csv)|*.csv|Markdown (*.md)|*.md|Text (*.txt)|*.txt",
            FileName = T("{0} - files", Path.GetFileName(ActiveTab.Path.TrimEnd('\\', '/')).Trim(':')) + ".csv"
        };
        if (dialog.ShowDialog(this) != true) return;
        string format = Path.GetExtension(dialog.FileName).ToLowerInvariant() switch { ".md" => "md", ".txt" => "txt", _ => "csv" };
        try
        {
            ProToolsService.ExportFileList(dialog.FileName, ActiveItems, format);
            ShowToast(T("Saved: {0}", Path.GetFileName(dialog.FileName)));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowProblem(T("Export File List…"), ex.Message); }
    }

    private void SetTag(string color)
    {
        foreach (var it in GetSelectedItems(ActiveGrid).Where(i => !i.IsRemote))
        {
            ProToolsService.SetTag(it.FullPath, color);
            it.TagColor = color;
        }
        GridLeft.Refresh();
        GridRight.Refresh();
    }

    private void SelectByPattern(bool select)
    {
        string? pattern = DialogsService.PromptText(this, T(select ? "Select by pattern" : "Deselect by pattern"), T("Examples: *.jpg   photo?.png   >10MB   <50KB"), StartValues.Pattern);
        ActiveGrid.Focus();
        if (string.IsNullOrWhiteSpace(pattern)) return;
        var grid = ActiveGrid;
        // The row under the cursor counts as selected only when it was marked
        bool Marked(FileEntryItem x) => grid.IsSelected(x) && grid.IsMarking;
        grid.SetSelection(grid.Items.Where(x => !x.IsParentEntry && (ProToolsService.MatchesPattern(x, pattern!) ? select : Marked(x))));
    }

    private void BtnInvertSelection_Click(object sender, RoutedEventArgs e)
    {
        var grid = ActiveGrid;
        grid.SetSelection(grid.Items.Where(x => !x.IsParentEntry && !(grid.IsSelected(x) && grid.IsMarking)));
    }

    // ── Searching and comparing ──

    private async void BtnSearch_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        bool isLeft = _leftActive;
        var (file, results) = PowerFeaturesService.ShowSearchDialog(this, ActiveTab.Path);
        if (file != null)
        {
            await NavigateAsync(isLeft, Path.GetDirectoryName(file)!);
            await RefreshPanelAsync(isLeft, focusGrid: true, selectName: Path.GetFileName(file));
        }
        else if (results != null) ShowResults(isLeft, results);
    }

    private bool _comparing;

    private void ComparePanels()
    {
        _comparing = !_comparing;
        foreach (var it in _leftItems.Concat(_rightItems)) it.CompareTag = "";
        if (_comparing)
        {
            if (string.Equals(View(true).Key, View(false).Key, StringComparison.OrdinalIgnoreCase)) { _comparing = false; ShowToast(T("Both panels show the same folder.")); }
            else
            {
                var (left, right, different, folders) = FileSystemService.ComparePanels(_leftItems, _rightItems);
                bool isSame = left + right + different == 0;
                ShowToast((isSame ? T(folders == 0 ? "Both panels hold the same files." : "In what was checked there are no differences.") : T("Only left: {0} · only right: {1} (green) · different: {2} (blue is newer)", left, right, different))
                    + (folders > 0 ? "\n" + T("The contents of common folders ({0}) were not compared. Synchronizing does that.", folders) : ""));
            }
        }
        else ShowToast(T("Comparison off."));
        GridLeft.Refresh();
        GridRight.Refresh();
    }

    private async void BtnSync_Click(object sender, RoutedEventArgs e)
    {
        if (Tab(true).IsRemote || Tab(false).IsRemote) { ShowToast(T("Synchronization needs a local folder in both panels.")); return; }
        using var work = BeginFileWork();
        if (work != null) await SynchronizeAsync();
    }

    /// <summary>The check that runs by itself now.</summary>
    private CancellationTokenSource? _quietCheck;

    /// <summary>What was found last. The same differences are not shown by themselves again.</summary>
    private HashSet<string> _toldDifferences = new();

    private static HashSet<string> KeysOf(string left, string right, FolderDifferences found) => new(found.List.Select(d => $"{left}|{right}|{d.Name}|{d.Reason}|{d.IsToRight}|{d.From.Size}|{d.Count}"));

    private async Task SynchronizeAsync()
    {
        _quietCheck?.Cancel();
        string left = Tab(true).Path, right = Tab(false).Path, title = T("Synchronize folders");
        if (left.Equals(right, StringComparison.OrdinalIgnoreCase)) { DialogsService.ShowInfo(this, title, T("Both panels show the same folder."), "✓", "#22C55E"); return; }
        bool withHidden = _showHidden;
        FolderDifferences? found;
        try { found = await Ui.WaitAsync(this, title, T("Comparing contents…"), cancel => FolderDifferences.Find(left, right, withHidden, cancel)); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(this, title, ex.Message, "⚠", "#F59E0B"); return; }
        if (found == null) return;
        _toldDifferences = KeysOf(left, right, found);
        if (found.List.Count > 0) { await ShowDifferencesAsync(left, right, found); return; }
        string leftOut = PowerFeaturesService.LeftOut(found);
        DialogsService.ShowInfo(this, title, (T(leftOut.Length == 0 ? "Both folders hold the same files." : "In what was checked there are no differences.") + "\n" + leftOut).TrimEnd(), "✓", "#22C55E");
    }

    /// <summary>Never on top of a dialog or of copying that is under way, and it gives up after 10 seconds.</summary>
    private async Task SynchronizeByItselfAsync()
    {
        bool MayRun() => !OwnedWindows.OfType<Window>().Any(w => w is not (SettingsWindow or PhoneWindow)) && FileWorkGate.IsIdle && !Tab(true).IsRemote && !Tab(false).IsRemote;
        string left = Tab(true).Path, right = Tab(false).Path;
        if (!MayRun() || left.Equals(right, StringComparison.OrdinalIgnoreCase)) return;
        bool withHidden = _showHidden;
        var stop = _quietCheck = new CancellationTokenSource();
        FolderDifferences found;
        try { found = await Task.Run(() => FolderDifferences.Find(left, right, withHidden, stop.Token, TimeSpan.FromSeconds(10))); }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or OperationCanceledException) { return; }
        if (stop.IsCancellationRequested || !_autoSyncEnabled || !MayRun() || Tab(true).Path != left || Tab(false).Path != right) return;
        var now = KeysOf(left, right, found);
        bool isNew = !now.IsSubsetOf(_toldDifferences);
        if (isNew || !found.IsLate) _toldDifferences = now;
        if (!isNew) return;
        using var work = FileWorkGate.TryEnter();
        if (work != null) await ShowDifferencesAsync(left, right, found);
    }

    private async Task ShowDifferencesAsync(string left, string right, FolderDifferences found)
    {
        var (chosen, folder) = PowerFeaturesService.ShowSyncDialog(this, left, right, found);
        if (folder != null)
        {
            (left, right) = (Path.Combine(left, folder), Path.Combine(right, folder));
            await Task.WhenAll(NavigateAsync(true, left), NavigateAsync(false, right));
            if (Tab(true).Path == left && Tab(false).Path == right) await SynchronizeAsync();
            return;
        }
        if (chosen.Count == 0) return;
        bool toRight = chosen[0].Target.StartsWith(right.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);
        await RunTransferAsync(chosen, toRight ? right : left, isMove: false, askAboutConflicts: false);
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }

    private void BtnAutoSync_Click(object sender, RoutedEventArgs e)
    {
        _autoSyncEnabled = !_autoSyncEnabled;
        if (_autoSyncEnabled) _autoSyncTimer.Start(); else _autoSyncTimer.Stop();
        ShowToast(T(_autoSyncEnabled ? "Every 60 s the panels are compared; copying always waits for your decision." : "Automatic checking is off."));
    }

    private void BtnDiffFiles_Click(object sender, RoutedEventArgs e)
    {
        if (GridLeft.SelectedItem is { IsDirectory: false, IsRemote: false } l && GridRight.SelectedItem is { IsDirectory: false, IsRemote: false } r)
            ProDialogsService.ShowDiffDialog(this, l.FullPath, r.FullPath);
        else ShowToast(T("Select a file in each panel."));
    }

    private async void BtnFindDupes_Click(object sender, RoutedEventArgs e)
    {
        await WorkAsync(T("Files with identical content"), T("Comparing contents…"), async () =>
        {
            var groups = await ProToolsService.FindDuplicatesInPanelsAsync(_leftItems, _rightItems);
            if (groups.Count == 0) return T("No duplicates.");
            var extra = ProDialogsService.ShowDuplicatesDialog(this, groups);
            if (extra.Count == 0) return "";
            var (deleted, errors) = await Task.Run(() => FileSystemService.DeleteItems(extra, forever: false));
            RecordTrashed(deleted, deleted.Count.ToString());
            if (errors.Count > 0) ShowProblem(T("Delete"), string.Join("\n\n", errors.Take(12)));
            return T("Moved to Recycle Bin: {0}", deleted.Count);
        });
    }

    private async void BtnMultiRename_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count <= 1 && !ActiveGrid.IsMarking) items = ActiveItems.Where(x => !x.IsParentEntry).ToList();
        int renamed = DialogsService.ShowMultiRenameDialog(this, items);
        if (renamed == 0) return;
        await RefreshPanelAsync(_leftActive);
        ShowToast(T("Renamed: {0}", renamed));
    }

    private async void BtnFolderSizes_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) return;
        bool isLeft = _leftActive;
        var items = ActiveItems;
        ShowToast(T("Calculating folder sizes…"));
        await FileSystemService.CalculateFolderSizesAsync(items, onBatchUpdated: () => Dispatcher.BeginInvoke(new Action(() => List(isLeft).Refresh())), force: true);
        if (Sorting(isLeft).Member == "SizeBytes") SortPanel(isLeft); else List(isLeft).Refresh();
        UpdatePanelFooter(isLeft);
        ToastBorder.Visibility = Visibility.Collapsed;
    }

    private void BtnPhotoImport_Click(object sender, RoutedEventArgs e) => ImportPhotos(null);

    private Controls.PhoneWindow? _phoneWindow;

    /// <summary>The place in the active panel cannot do this, and has said why.</summary>
    private bool IsRefused(PlaceAction action)
    {
        if (ActiveTab.Place?.WhyNot(action) is not { } why) return false;
        ShowToast(why);
        return true;
    }

    /// <summary>After F6 the files are still on the phone. Only now, with verified copies, the question about deleting them comes.</summary>
    private void OnPhoneTaskEnded(PhoneTask task)
    {
        bool isGood = task.End == PhoneEnd.Done && task.Journal.Entries.All(e => e.State == PhoneCopyState.Copied);
        if (isGood && !task.IsMove) { PhoneTasks.All.Remove(task); RemoveJobLater(task.Row); return; }
        ImportPhotos(null);
        _phoneWindow!.ShowTask(task, asksToDelete: task.IsMove && task.End == PhoneEnd.Done);
    }

    /// <summary>The panels work as usual while the window is open, and while photos are copied.</summary>
    private void ImportPhotos(string? device)
    {
        if (_phoneWindow != null) { _phoneWindow.Activate(); return; }
        _phoneWindow = new Controls.PhoneWindow(this, device) { ShowFolder = async folder => await NavigateAsync(_leftActive, folder) };
        _phoneWindow.Closed += (_, _) => _phoneWindow = null;
        _phoneWindow.Show();
    }

    // ── Command line, terminal, own commands ──

    private void BtnTerminal_Click(object sender, RoutedEventArgs e)
    {
        // Windows Terminal is a part of Windows 11 only, and can be removed there too
        if (!ActiveTab.IsRemote && !StartIn(ActiveTab.Path, "wt.exe", "-d .", isSure: false)) StartIn(ActiveTab.Path, "powershell.exe", "-NoExit");
    }

    private void BtnMacros_Click(object sender, RoutedEventArgs e)
    {
        if (!ActiveTab.IsRemote) ProDialogsService.ShowMacrosDialog(this, ActiveTab.Path);
    }

    // The folder is passed as a working directory and never becomes a part of a command
    private bool StartIn(string folder, string program, string arguments, bool isSure = true)
    {
        try { Process.Start(new ProcessStartInfo(program, arguments) { WorkingDirectory = folder, UseShellExecute = true }); return true; }
        catch (System.ComponentModel.Win32Exception ex) { if (isSure) ShowToast(ex.Message); return false; }
    }

    private async void TxtCmdBar_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { e.Handled = true; TxtCmdBar.Clear(); ActiveGrid.Focus(); return; }
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        string command = TxtCmdBar.Text.Trim();
        if (command.Length == 0 || ActiveTab.IsRemote) return;
        TxtCmdBar.Clear();
        if (command.StartsWith("cd ", StringComparison.OrdinalIgnoreCase))
        {
            string target = Environment.ExpandEnvironmentVariables(command.Substring(3).Trim().Trim('"'));
            await NavigateAsync(_leftActive, Path.GetFullPath(Path.Combine(ActiveTab.Path, target)));
            ActiveGrid.Focus();
            return;
        }
        StartIn(ActiveTab.Path, "cmd.exe", $"/k {command}");
    }

    // ── Network ──

    private async void BtnSites_Click(object sender, RoutedEventArgs e)
    {
        if (ServerWindow.Show(this) is not { } path) return;
        BuildSidebar();
        await NavigateAsync(_leftActive, path);
        FocusGridRow(ActiveGrid);
    }

    private async void BtnConnectSmb_Click(object sender, RoutedEventArgs e)
    {
        string? share = DialogsService.PromptText(this, T("Connect to a Windows share"), T("Enter the server and the share."), @"\\");
        share = share?.Trim().Replace('/', '\\');
        if (share != null && share.StartsWith("smb:", StringComparison.OrdinalIgnoreCase)) share = share.Substring(4); // the way addresses are written on a Mac
        if (string.IsNullOrEmpty(share) || share!.Trim('\\').Length == 0) return;
        await NavigateAsync(_leftActive, share.StartsWith(@"\\", StringComparison.Ordinal) ? share : @"\\" + share.TrimStart('\\'));
    }

    private Task DisconnectAsync() => ActiveTab.Place is ServerPlace place ? DisconnectAsync(place) : Task.CompletedTask;

    /// <summary>Panels that show the server go to a folder of this computer.</summary>
    private async Task DisconnectAsync(ServerPlace place)
    {
        place.Disconnect();
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        foreach (var tab in _leftTabs.Concat(_rightTabs).Where(t => t.Place == place)) tab.Path = home;
        BuildSidebar();
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }
}
