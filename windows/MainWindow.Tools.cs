using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using MarGibFiles.Archives;
using MarGibFiles.Controls;
using MarGibFiles.Git;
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
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.Cryptography.CryptographicException or NotSupportedException or ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            DialogsService.ShowInfo(this, title, ex.Message, "✕", "#EF4444");
        }
        if (TxtToast.Text == note) ToastBorder.Visibility = Visibility.Collapsed;
    }

    /// <summary>On a disk or on a server.</summary>
    private bool OneFileOnly(out FileEntryItem item)
    {
        item = ActiveGrid.SelectedItem!;
        if (IsOnDiskOrServer(ActiveTab) && item is { IsParentEntry: false, IsDirectory: false }) return true;
        ShowToast(!IsOnDiskOrServer(ActiveTab) ? T("This works on local folders only.") : OneFile);
        return false;
    }

    /// <summary>Where the results of tools go: the other panel, or this one when the other shows a phone.</summary>
    private string ResultFolder => IsOnDiskOrServer(OppositeTab) && !IsFixed(OppositeTab) ? OppositeTab.Path : ActiveTab.Path;

    /// <summary>A path for a result that takes the place of nothing.</summary>
    private static string FreeIn(string folder, string name) => Path.Combine(folder, name) is var path && (File.Exists(path) || Directory.Exists(path)) ? TransferService.FreeName(path) : path;

    private async void ToolbarButton_Click(object sender, RoutedEventArgs e) => await _commands[(string)((FrameworkElement)sender).Tag].Run();

    private static void OpenLink(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { } // no browser
    }

    // ── Looking ──

    private void MiReveal_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        string argument = ActiveGrid.SelectedItem is { IsParentEntry: false } item ? $"/select,\"{item.FullPath}\"" : $"\"{ActiveTab.Path}\"";
        Process.Start("explorer.exe", argument);
    }

    private void MiCopyPath_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        string text = items.Count > 0 ? string.Join(Environment.NewLine, items.Select(i => ArchivePlace.Shown(i.FullPath))) : ArchivePlace.Shown(ActiveTab.Path);
        CopyPath(text);
    }

    private void CopyPath(string text)
    {
        try { System.Windows.Clipboard.SetText(text); ShowToast(T("Path copied.")); }
        catch (System.Runtime.InteropServices.ExternalException ex) { ShowToast(ex.Message); }
    }

    private async void BtnMetadata_Click(object sender, RoutedEventArgs e) { if (OneFileOnly(out var it) && await RealAsync(it) is { } file) ProDialogsService.ShowMetadataDialog(this, file, it.IsRemote ? it.FullPath : null); }

    /// <summary>The path of a file on the disk. One from a server is fetched as for the preview.</summary>
    private Task<string?> RealAsync(FileEntryItem item) => Places.Of(item.FullPath) is { } place ? FetchFromPlaceAsync(this, place, item) : Task.FromResult<string?>(item.FullPath);

    private async void BtnHash_Click(object sender, RoutedEventArgs e)
    {
        var files = GetSelectedItems(ActiveGrid).Where(i => !i.IsDirectory).ToList();
        if (files.Count < 2 && !OneFileOnly(out _)) return;
        if (!IsOnDiskOrServer(ActiveTab)) { ShowToast(T("This works on local folders only.")); return; }
        await WorkAsync(T("Checksums"), T("Calculating…"), async () =>
        {
            var sums = await SumsAsync(T("Checksums"), files);
            if (sums.Count == 1)
            {
                if (sums[0].Problem != null) throw new IOException(sums[0].Problem!.Message);
                DialogsService.ShowHashesDialog(this, files[0].Name, sums[0].Sha256, sums[0].Md5);
            }
            else DialogsService.ShowHashesDialog(this, sums.ConvertAll(s => new DialogsService.FileSums { Name = s.Item.Name, Sha256 = s.Problem?.Message ?? s.Sha256, Md5 = s.Md5 }));
            return "";
        });
    }

    private static List<FileEntryItem> FilesIn(string folder) => DirectoryReader.Read(folder).Where(e => !e.IsDirectory)
        .Select(e => new FileEntryItem { Name = e.Name, FullPath = DirectoryReader.Slashed(folder) + e.Name, SizeBytes = e.Size }).OrderBy(i => i.Name, ProToolsService.NaturalSortComparer.Instance).ToList();

    private async void BtnShaCreate_Click(object sender, RoutedEventArgs e)
    {
        if (!IsOnDiskOrServer(ActiveTab)) { ShowToast(T("This works on local folders only.")); return; }
        if (IsRefused(PlaceAction.Write)) return;
        string folder = ActiveTab.Path;
        await WorkAsync(T("Checksums"), T("Calculating…"), async () =>
        {
            var files = await Task.Run(() => FilesIn(folder));
            var sums = await SumsAsync(T("Checksums"), files);
            if (sums.Find(s => s.Problem != null) is { } bad) throw new IOException($"{bad.Item.Name}\n{bad.Problem!.Message}");
            // An old list tells what has changed since then
            string name = "checksums.sha256", text = ProToolsService.ManifestOf(sums);
            for (int n = 1; files.Exists(f => f.Name.Equals(name, StringComparison.OrdinalIgnoreCase)); n++) name = $"checksums ({n}).sha256";
            if (Places.Of(folder) is ServerPlace place) await place.NewFileAsync(folder, name, System.Text.Encoding.UTF8.GetBytes(text));
            else File.WriteAllText(Path.Combine(folder, name), text, System.Text.Encoding.UTF8);
            return T("{0}, files: {1}", name, sums.Count);
        });
    }

    private async void BtnShaVerify_Click(object sender, RoutedEventArgs e)
    {
        if (!OneFileOnly(out var item)) return;
        await WorkAsync(T("Checksums"), T("Checking…"), async () =>
        {
            var place = Places.Of(item.FullPath) as ServerPlace;
            string folder = DirectoryReader.Slashed(DirectoryReader.ParentOf(item.FullPath));
            var (text, there) = await Task.Run(() => (place == null ? File.ReadAllText(item.FullPath) : place.Text(item), FilesIn(folder).ToDictionary(f => f.Name, StringComparer.Ordinal)));
            var lines = ProToolsService.ReadManifest(text);
            if (lines.Count == 0) throw new InvalidDataException(T("This is not a SHA-256 list."));
            var (files, missing) = (new List<(string Sum, FileEntryItem Item)>(), new List<string>());
            foreach (var (sum, name) in lines)
            {
                if (there.TryGetValue(name, out var here)) files.Add((sum, here));
                // A file of a subfolder, or on a disk the same name in other letters
                else if (await Task.Run(() => InSubfolder(place, folder, name)) is { } file) files.Add((sum, file));
                else missing.Add(name);
            }
            var sums = await SumsAsync(T("Checksums"), files.ConvertAll(f => f.Item));
            var changed = files.Where((f, i) => sums[i].Problem != null || sums[i].Sha256 != f.Sum).Select(f => f.Item.Name).ToList();
            var wrong = changed.Concat(missing).ToList();
            bool good = wrong.Count == 0;
            string names = string.Join("\n", wrong.Take(10)) + (wrong.Count > 10 ? "\n" + T("+ {0} more", wrong.Count - 10) : "");
            DialogsService.ShowInfo(this, T(good ? "All files are intact." : "Some files differ."), T("Correct: {0}\nChanged: {1}\nMissing: {2}", lines.Count - wrong.Count, changed.Count, missing.Count) + (good ? "" : "\n\n" + names), good ? "✓" : "⚠", good ? "#22C55E" : "#F59E0B");
            return "";
        });
    }

    private static FileEntryItem? InSubfolder(ServerPlace? place, string folder, string name)
    {
        if (place != null) return name.IndexOf('/') > 0 ? place.FindAsync(new[] { folder + name }).GetAwaiter().GetResult().Find(f => !f.IsDirectory) : null;
        try { return new FileInfo(Path.Combine(folder, name)) is { Exists: true } file ? new FileEntryItem { Name = name, FullPath = file.FullName, SizeBytes = file.Length } : null; }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or IOException) { return null; } // a name from another system that cannot be here
    }

    // ── Archives and encryption ──

    private async void BtnPackZip_Click(object sender, RoutedEventArgs e)
    {
        var items = GetSelectedItems(ActiveGrid);
        if (!IsOnDiskOrServer(ActiveTab)) { ShowToast(T("This works on local folders only.")); return; }
        if (items.Count == 0) { ShowToast(NothingSelected); return; }
        bool isPast = IsFixed(ActiveTab);
        if (isPast && OppositeTab.IsRemote && OppositeTab.Place is not ServerPlace { Refusal: null }) { ShowToast(((ServerPlace)ActiveTab.Place!).Refusal!); return; }
        string first = NameIn(items[0].FullPath);
        string stem = (items.Count == 1 ? (items[0].IsDirectory ? first : Path.GetFileNameWithoutExtension(PhonePlace.SafeName(first))) : ActiveTab.Label).Trim(':');
        if (PackWindow.Ask(this, items, PhonePlace.SafeName(stem)) is not var (name, wish)) return;
        SavePreferences();
        string folder = isPast ? OppositeTab.Path : ActiveTab.IsRemote ? ActiveTab.Path : ArchivePack.CommonFolder(items.Select(i => i.FullPath)) ?? ActiveTab.Path;
        await ToolAsync(T("Pack"), T("Packing…"), items, folder, async (files, to) =>
        {
            string target = FreeIn(to, name);
            var job = new TransferJob { Title = $"{T("Pack")}: {Path.GetFileName(target)}", DetailText = T("Packing…"), SpeedText = "" };
            TransferService.Jobs.Insert(0, job);
            QueueBorder.Visibility = Visibility.Visible;
            var clock = Stopwatch.StartNew();
            long told = -100;
            wish.Progress = (now, all, file) =>
            {
                job.PauseEvent.Wait(job.Cts.Token);
                if (clock.ElapsedMilliseconds - told < 100) return;
                told = clock.ElapsedMilliseconds;
                job.Percent = Math.Min(100, now * 100.0 / all);
                job.DetailText = file == null ? T("Checking…") : $"{FileEntryItem.FormatBytes(now)} / {FileEntryItem.FormatBytes(all)} • {Path.GetFileName(file)}";
            };
            try
            {
                var skipped = await Task.Run(() => ArchivePack.Pack(files, target, wish, job.Cts.Token));
                if (to == folder) HistoryService.Record(new UndoAction { Title = job.Title, Steps = { new UndoStep { Kind = UndoStepKind.Made, To = target } } });
                if (skipped.Count > 0) ShowProblem(T("Pack"), string.Join("\n", skipped.Take(12).Select(s => s.Why == null ? T("{0} is a link to a folder and was skipped.", s.Path) : $"{s.Path}: {s.Why.Message}")) + (skipped.Count > 12 ? $"\n… +{skipped.Count - 12}" : ""));
            }
            catch (ArchiveException ex) { throw new IOException(ArchivePlace.Say(ex), ex); }
            finally
            {
                TransferService.Jobs.Remove(job);
                if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
            }
            return T("Packed: {0} ({1})", Path.GetFileName(target), FileEntryItem.FormatBytes(new FileInfo(target).Length));
        });
    }

    private async void BtnSplit_Click(object sender, RoutedEventArgs e)
    {
        if (!OneFileOnly(out var item)) return;
        string? answer = DialogsService.PromptText(this, T("Split file"), T("Size of one part in MB:"), StartValues.SplitMegabytes.ToString());
        if (answer == null) return;
        if (!int.TryParse(answer, out int mb) || mb < 1) { ShowToast(T("Enter a number of megabytes.")); return; }
        if (item.SizeBytes / (mb * 1024L * 1024) >= 999) { ShowProblem(T("Split file"), T("That would make more than 999 parts. Choose a larger size.")); return; }
        await ToolAsync(T("Split file"), T("Splitting…"), new[] { item }, ResultFolder, async (files, to) => T("Parts created: {0}", await ProToolsService.SplitFileAsync(files[0], to, mb)));
    }

    private async void BtnJoin_Click(object sender, RoutedEventArgs e)
    {
        if (!OneFileOnly(out var item)) return;
        if (!System.Text.RegularExpressions.Regex.IsMatch(item.Name, @"\.\d{3}$")) { ShowToast(T("Select a part such as name.001.")); return; }
        // All parts are needed, although one is selected
        string stem = NameIn(item.FullPath).Substring(0, NameIn(item.FullPath).Length - 4);
        var parts = !item.IsRemote ? new List<FileEntryItem> { item } : ActiveItems.Where(i => !i.IsDirectory && NameIn(i.FullPath) is var n && n.Length == stem.Length + 4 && n.StartsWith(stem + ".", StringComparison.OrdinalIgnoreCase) && n.Skip(stem.Length + 1).All(char.IsDigit)).ToList();
        await ToolAsync(T("Join Parts (.001)"), T("Joining…"), parts, ResultFolder, async (files, to) =>
        {
            string target = FreeIn(to, Path.GetFileNameWithoutExtension(files[0]));
            return T("Joined {0} parts: {1}", await ProToolsService.JoinFilesAsync(files[0], target), Path.GetFileName(target));
        });
    }

    private async void BtnEncrypt_Click(object sender, RoutedEventArgs e)
    {
        if (!OneFileOnly(out var item)) return;
        string title = T("Encrypt with AES-256");
        string? password = DialogsService.PromptPassword(this, title, T("Password. There is no way to recover it."));
        if (string.IsNullOrEmpty(password)) return;
        string? again = DialogsService.PromptPassword(this, title, T("Repeat the password"));
        if (again == null) return;
        if (again != password) { ShowProblem(title, T("The passwords differ.")); return; }
        await ToolAsync(title, T("Encrypting…"), new[] { item }, DirectoryReader.ParentOf(item.FullPath) + (item.IsRemote ? "/" : "\\"), async (files, to) =>
        {
            string target = FreeIn(to, Path.GetFileName(files[0]) + Encryption.Extension);
            await Encryption.EncryptAsync(files[0], target, password!);
            return T("Encrypted: {0}. The original stays.", Path.GetFileName(target));
        });
    }

    private async void BtnDecrypt_Click(object sender, RoutedEventArgs e)
    {
        if (!OneFileOnly(out var item)) return;
        string? extension = Encryption.Extensions.FirstOrDefault(x => item.Name.EndsWith(x, StringComparison.OrdinalIgnoreCase));
        if (extension == null) { ShowToast(T("Select an .mgenc file.")); return; }
        string? password = DialogsService.PromptPassword(this, T("Decrypt"), T("Password:"));
        if (string.IsNullOrEmpty(password)) return;
        await ToolAsync(T("Decrypt"), T("Decrypting…"), new[] { item }, DirectoryReader.ParentOf(item.FullPath) + (item.IsRemote ? "/" : "\\"), async (files, to) =>
        {
            string name = Path.GetFileName(files[0]), target = FreeIn(to, name.Substring(0, name.Length - extension.Length));
            await Encryption.DecryptAsync(files[0], target, password!);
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
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        foreach (var it in GetSelectedItems(ActiveGrid))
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
        if (!IsOnDiskOrServer(ActiveTab)) { ShowToast(T("This works on local folders only.")); return; }
        await SearchInAsync(this, _leftActive, ActiveTab.Path);
    }

    /// <summary>Looks for a text in all files of a version; what is found opens in the panel next to the active one.</summary>
    internal void SearchVersion(Window owner, GitPast past, string words) => _ = SearchInAsync(owner, !_leftActive, past.PathOf(""), words);

    private async Task SearchInAsync(Window owner, bool isLeft, string folder, string words = "")
    {
        var (file, results) = SearchWindow.Show(owner, folder, HasHistory, this, words);
        if (file == null && results == null) return;
        if (owner != this) Activate();
        if (file != null)
        {
            await NavigateAsync(isLeft, DirectoryReader.IsAddress(file) ? DirectoryReader.ParentOf(file) + "/" : Path.GetDirectoryName(file)!);
            await RefreshPanelAsync(isLeft, focusGrid: true, selectName: NameIn(file));
        }
        else if (results != null) ShowResults(isLeft, results);
    }

    private bool _comparing;
    private bool AreDatesRough => FolderDifferences.IsRough(Tab(true).Path) || FolderDifferences.IsRough(Tab(false).Path);

    /// <summary>Marks what differs. Null when something else was opened meanwhile, which marks it anew.</summary>
    private async Task<(int UniqueLeft, int UniqueRight, int Different, int Folders, string Notes)?> MarkDifferencesAsync()
    {
        var (leftItems, rightItems) = (_leftItems, _rightItems);
        HashSet<string>? same = null;
        string notes = "";
        bool isPast = Tab(true).Place is PastPlace || Tab(false).Place is PastPlace, isArchive = !isPast && (Tab(true).Place is ArchivePlace || Tab(false).Place is ArchivePlace);
        if (isPast && await SameAsThenAsync() is var (then, lineEnds))
        {
            same = then;
            if (lineEnds > 0) notes = "\n" + T("Same text with other line ends: {0}", lineEnds);
        }
        if (isArchive)
        {
            (same, bool isGuess) = await SameInArchiveAsync(leftItems, rightItems, AreDatesRough);
            if (isGuess) notes = "\n" + T("Only sizes and times were compared, not the contents.");
        }
        if (!_comparing || leftItems != _leftItems || rightItems != _rightItems) return null;
        var (left, right, different, folders) = FileSystemService.ComparePanels(leftItems, rightItems, AreDatesRough, same, isArchive ? ArchiveLikeness.IsSameTime : null);
        if (same != null) { GridLeft.Refresh(); GridRight.Refresh(); }
        return (left, right, different, folders, notes);
    }

    private async Task ComparePanelsAsync()
    {
        _comparing = !_comparing;
        foreach (var it in _leftItems.Concat(_rightItems)) it.CompareTag = "";
        if (_comparing)
        {
            Unfold();
            if (string.Equals(View(true).Key, View(false).Key, StringComparison.OrdinalIgnoreCase)) { _comparing = false; ShowToast(T("Both panels show the same folder.")); }
            else if (await MarkDifferencesAsync() is var (left, right, different, folders, notes))
            {
                bool isSame = left + right + different == 0;
                ShowToast((isSame ? T(folders == 0 ? "Both panels hold the same files." : "In what was checked there are no differences.") : T("Only left: {0} · only right: {1} (green) · different: {2} (blue is newer)", left, right, different))
                    + (folders > 0 ? "\n" + T(IsFixed(Tab(true)) || IsFixed(Tab(false)) ? "The contents of common folders ({0}) were not compared." : "The contents of common folders ({0}) were not compared. Synchronizing does that.", folders) : "") + notes);
            }
        }
        else ShowToast(T("Comparison off."));
        GridLeft.Refresh();
        GridRight.Refresh();
    }

    private async void BtnSync_Click(object sender, RoutedEventArgs e)
    {
        if (IsFixed(ActiveTab) || IsFixed(OppositeTab)) { ShowToast(((ServerPlace)(IsFixed(ActiveTab) ? ActiveTab : OppositeTab).Place!).Refusal!); return; }
        if (!IsOnDiskOrServer(Tab(true)) || !IsOnDiskOrServer(Tab(false))) { ShowToast(T("Synchronization needs a local folder in both panels.")); return; }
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
            (left, right) = (DirectoryReader.Slashed(left) + folder, DirectoryReader.Slashed(right) + folder);
            await Task.WhenAll(NavigateAsync(true, left), NavigateAsync(false, right));
            if (Tab(true).Path == left && Tab(false).Path == right) await SynchronizeAsync();
            return;
        }
        if (chosen.Count == 0) return;
        if (DirectoryReader.IsAddress(left) || DirectoryReader.IsAddress(right))
        {
            QueueBorder.Visibility = Visibility.Visible;
            foreach (bool isToRight in new[] { true, false })
            {
                string from = DirectoryReader.Slashed(isToRight ? left : right);
                var names = new HashSet<string>(chosen.Where(c => c.Path.StartsWith(from, StringComparison.Ordinal)).Select(c => c.Path), StringComparer.Ordinal);
                var items = found.List.Where(d => d.IsToRight == isToRight && names.Contains(from + d.Name)).Select(d => new FileEntryItem { Name = d.Name, FullPath = from + d.Name, IsDirectory = d.From.IsDirectory, SizeBytes = d.From.Size, Modified = d.From.Modified }).ToList();
                if (items.Count > 0) IsWhole(await ServerPlace.ReplaceAsync(this, items, isToRight ? right : left));
            }
            await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
            return;
        }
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

    private async void BtnDiffFiles_Click(object sender, RoutedEventArgs e)
    {
        if (GridLeft.SelectedItem is not { IsDirectory: false } l || GridRight.SelectedItem is not { IsDirectory: false } r) { ShowToast(T("Select a file in each panel.")); return; }
        if (await RealAsync(l) is { } left && await RealAsync(r) is { } right) Controls.DiffWindow.Open(left, right, l.FullPath, r.FullPath);
    }

    private async void BtnFindDupes_Click(object sender, RoutedEventArgs e)
    {
        await WorkAsync(T("Files with identical content"), T("Comparing contents…"), async () =>
        {
            var sums = await SumsAsync(T("Files with identical content"), ProToolsService.SameSize(_leftItems.Concat(_rightItems)));
            var groups = await Task.Run(() => ProToolsService.SameContent(sums));
            if (groups.Count == 0) return T("No duplicates.");
            var extra = ProDialogsService.ShowDuplicatesDialog(this, groups);
            foreach (var there in extra.Where(x => x.IsRemote && Places.Of(x.FullPath) is not ServerPlace { Refusal: not null }).GroupBy(x => (ServerPlace)Places.Of(x.FullPath)!)) await there.Key.DeleteAsync(this, there.ToList());
            extra.RemoveAll(x => x.IsRemote);
            if (extra.Count == 0) return "";
            var (deleted, errors) = await Task.Run(() => FileSystemService.DeleteItems(extra, forever: false));
            RecordTrashed(deleted, deleted.Count.ToString());
            if (errors.Count > 0) ShowProblem(T("Delete"), string.Join("\n\n", errors.Take(12)));
            return T("Moved to Recycle Bin: {0}", deleted.Count);
        });
    }

    private async void BtnMultiRename_Click(object sender, RoutedEventArgs e)
    {
        if (!IsOnDiskOrServer(ActiveTab)) { ShowToast(T("This works on local folders only.")); return; }
        if (IsRefused(PlaceAction.Rename)) return;
        var items = GetSelectedItems(ActiveGrid);
        if (items.Count <= 1 && !ActiveGrid.IsMarking) items = ActiveItems.Where(x => !x.IsParentEntry).ToList();
        if (ActiveTab.Place is ServerPlace place)
        {
            var plan = new List<(FileEntryItem Item, string NewName)>();
            DialogsService.ShowMultiRenameDialog(this, items, plan, new HashSet<string>(ActiveItems.Select(x => NameIn(x.FullPath)), StringComparer.Ordinal));
            if (plan.Count == 0) return;
            await WorkAsync(T("Rename"), T("Renaming…"), async () =>
            {
                var (count, errors) = await place.RenameManyAsync(plan);
                if (errors.Count > 0) ShowProblem(T("Rename"), string.Join("\n\n", errors.Take(12)));
                return T("Renamed: {0}", count);
            });
            return;
        }
        int renamed = DialogsService.ShowMultiRenameDialog(this, items);
        if (renamed == 0) return;
        await RefreshPanelAsync(_leftActive);
        ShowToast(T("Renamed: {0}", renamed));
    }

    private async void BtnFolderSizes_Click(object sender, RoutedEventArgs e)
    {
        if (!IsOnDiskOrServer(ActiveTab)) return;
        bool isLeft = _leftActive;
        var items = ActiveItems;
        ShowToast(T("Calculating folder sizes…"));
        _toastTimer.Stop(); // on a server it can take long; Esc and going elsewhere stop it
        var stop = View(isLeft).Sizes = new CancellationTokenSource();
        try { await FileSystemService.CalculateFolderSizesAsync(items, stop.Token, () => Dispatcher.BeginInvoke(new Action(() => List(isLeft).Refresh())), force: true); }
        catch (OperationCanceledException) { }
        catch (System.ComponentModel.Win32Exception ex) { ShowToast(ex.Message); return; }
        if (stop.IsCancellationRequested) { ToastBorder.Visibility = Visibility.Collapsed; return; }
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
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
        // Windows Terminal is a part of Windows 11 only, and can be removed there too
        if (!StartIn(ActiveTab.Path, "wt.exe", "-d .", isSure: false)) StartIn(ActiveTab.Path, "powershell.exe", "-NoExit");
    }

    private void BtnMacros_Click(object sender, RoutedEventArgs e)
    {
        if (ActiveTab.IsRemote) ShowToast(T("This works on local folders only."));
        else ProDialogsService.ShowMacrosDialog(this, ActiveTab.Path);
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
        if (command.Length == 0) return;
        if (ActiveTab.IsRemote) { ShowToast(T("This works on local folders only.")); return; }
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
