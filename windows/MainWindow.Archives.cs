using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Archives;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;

namespace MarGibFiles;

/// <summary>Archives in the panels: going in, taking files out, and the menu of the sign behind the path.</summary>
public partial class MainWindow
{
    private const string IconArchive = "M4,6.5 A2,2 0 0 1 6,4.5 H18 A2,2 0 0 1 20,6.5 V17.5 A2,2 0 0 1 18,19.5 H6 A2,2 0 0 1 4,17.5 Z M12,4.5 V6 M12,8 V9.5 M12,11.5 V13 M10.8,15 H13.2 V17 H10.8 Z";

    /// <summary>A version of the past or an archive that can only be read: files come out of it, and nothing goes in.</summary>
    private static bool IsFixed(PanelTabState tab) => tab.Place is ServerPlace { Refusal: not null };

    /// <summary>What Windows would start, and not open.</summary>
    private static bool IsProgram(string file) =>
        (Environment.GetEnvironmentVariable("PATHEXT") + ";.lnk;.url;.ps1;.scr;.msi;.reg;.hta;.jar;.appref-ms;.pif;.msc;.chm").Split(';').Contains(Path.GetExtension(file), StringComparer.OrdinalIgnoreCase);

    // ── Going in ──

    /// <summary>Whether Enter on this file goes inside it.</summary>
    private static Task<bool> OpensAsFolderAsync(FileEntryItem item) => item.IsDirectory || item.IsCloudOnly ? Task.FromResult(false)
        : Places.Of(item.FullPath) is { } place ? Task.FromResult(place is ArchivePlace && ArchiveFormat.LooksLikeOne(item.Name))
        : Task.Run(() => ArchiveFormat.OpensAsFolder(item.FullPath));

    private async Task EnterArchiveAsync(bool isLeft, FileEntryItem item)
    {
        if (Places.Of(item.FullPath) is { } place && (place is not ArchivePlace || place.AskBeforeFetching(item) is { } question && !DialogsService.ShowConfirm(this, item.Name, question, yes: T("Unpack"))))
        {
            if (place is not ArchivePlace) ShowToast(T("Copy the files to this computer first."));
            return;
        }
        await NavigateAsync(isLeft, ArchivePlace.PathOfFile(item.FullPath));
        FocusGridRow(List(isLeft));
    }

    /// <summary>A path that was typed and goes on in an archive.</summary>
    private async Task<string?> InArchiveAsync(string typed)
    {
        try { return await ArchivePlace.FindAsync(typed); }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowToast(ex is ArchiveException archive ? ArchivePlace.Say(archive) : ex.Message); }
        return null;
    }

    /// <summary>Shows a file of an archive in the program that Windows has for it. A change there would be lost, so it cannot be saved.</summary>
    private async Task OpenFromArchiveAsync(ArchivePlace place, FileEntryItem item)
    {
        if (IsProgram(item.Name)) { ShowProblem(item.Name, T("A program in an archive is not started. Unpack it first.")); return; }
        if (await FetchFromPlaceAsync(this, place, item) is { } file) OpenWithWindows(file);
    }

    private void OpenWithWindows(string file, Window? window = null)
    {
        try { Process.Start(new ProcessStartInfo(file) { UseShellExecute = true, WorkingDirectory = Path.GetDirectoryName(file) }); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(window ?? this, Path.GetFileName(file), ex.Message, "✕", "#EF4444"); }
    }

    /// <summary>Forgets archives that no tab shows and to which none can go back.</summary>
    private void KeepArchives()
    {
        if (FileWorkGate.IsIdle) ArchivePlace.Keep(_leftTabs.Concat(_rightTabs).SelectMany(t => t.BackStack.Concat(t.ForwardStack).Append(t.Path)));
    }

    // ── Taking out ──

    /// <summary>Unpacks a whole archive, and the panels show it.</summary>
    private async Task UnpackAsync(ArchivePlace place, string to)
    {
        using (var work = BeginFileWork())
        {
            if (work == null) return;
            QueueBorder.Visibility = Visibility.Visible;
            try { TellUnpacked(await place.UnpackAllAsync(this, to), to); }
            catch (OperationCanceledException) { }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowProblem(place.Title, ex is ArchiveException archive ? ArchivePlace.Say(archive) : ex.Message); }
            if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed;
        }
        FileSystemService.ForgetSizesIn(to);
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }

    private bool TellUnpacked((TransferJob? Job, string Name) done, string to)
    {
        if (done.Job is not { } job) return false;
        if (job.Errors.Count > 0) ShowErrors(job);
        else if (job.IsDone) ShowToast(T("Unpacked to: {0}", ArchivePlace.Shown(DirectoryReader.Slashed(to) + done.Name)));
        RemoveJobLater(job);
        return !job.IsFailed;
    }

    /// <summary>"Unpack" from the menu: the chosen archive, or the one that the panel shows.</summary>
    private async Task UnpackChosenAsync()
    {
        var item = ActiveGrid.SelectedItem;
        if (ActiveTab.Place is ArchivePlace shown && (item == null || item.IsParentEntry || item.IsDirectory || !ArchiveFormat.LooksLikeOne(item.Name))) { await UnpackAsync(shown, BesideArchive(shown)); return; }
        if (!OneFileOnly(out item)) return;
        string folder = ActiveTab.Place is ArchivePlace inside && ResultFolder == ActiveTab.Path ? BesideArchive(inside) : ResultFolder;
        if (ActiveTab.Place is null or ArchivePlace) { await UnpackAsync(ArchivePlace.Of(ArchivePlace.PathOfFile(item.FullPath))!, folder); return; }
        await ToolAsync(T("Unpack"), T("Unpacking…"), new[] { item }, folder, async (files, to) =>
        {
            try { TellUnpacked(await ArchivePlace.Of(ArchivePlace.PathOfFile(files[0]))!.UnpackAllAsync(this, to), folder); }
            catch (ArchiveException ex) { throw new IOException(ArchivePlace.Say(ex), ex); }
            return "";
        });
    }

    /// <summary>The other panel when files can go there, or the folder where the archive lies.</summary>
    private string BesideArchive(ArchivePlace place) => OppositeTab.Place is null or ServerPlace { IsServer: true } ? OppositeTab.Path : Path.GetDirectoryName(place.File)!;

    /// <summary>Nothing can be put into an archive, but the archive can come out.</summary>
    private async Task RefuseAsync(PanelTabState tab)
    {
        if (tab.Place is not ArchivePlace place) { ShowToast(((ServerPlace)tab.Place!).Refusal!); return; }
        if (DialogsService.ShowConfirm(this, place.Title, place.Refusal!, yes: T("Unpack to a Folder"))) await UnpackAsync(place, Path.GetDirectoryName(place.File)!);
    }

    private async Task TestArchiveAsync(ArchivePlace place)
    {
        QueueBorder.Visibility = Visibility.Visible;
        try
        {
            if (await place.TestAsync() is not { } bad) return;
            if (bad.Count == 0) DialogsService.ShowInfo(this, place.Title, T("The archive is whole. All files can be read."), "✓", "#22C55E");
            else ShowProblem(place.Title, T("Damaged files: {0}", bad.Count) + "\n\n" + string.Join("\n\n", bad.Take(12)));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ShowProblem(place.Title, ex is ArchiveException archive ? ArchivePlace.Say(archive) : ex.Message); }
        finally { if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed; }
    }

    // ── The menu of the sign behind the path ──

    private void ShowArchiveMenu(bool isLeft, ArchivePlace place)
    {
        var menu = GitMenu.Under(isLeft ? LeftGit : RightGit);
        string beside = BesideArchive(place), home = Path.GetDirectoryName(place.File)!;
        if (place.Archive is { } archive)
        {
            menu.Items.Add(ArchiveHeader(place, archive, beside, menu));
            menu.Items.Add(new Separator());
            AddMenuItem(menu, T("Unpack to a New Folder Here"), () => UnpackAsync(place, home));
            AddMenuItem(menu, T("Unpack to…"), async () => { if (Ui.AskFolder(home) is { } to) await UnpackAsync(place, to); });
            menu.Items.Add(new Separator());
            AddMenuItem(menu, T("Test Archive"), () => TestArchiveAsync(place));
            menu.Items.Add(ItemFor(_commands["comparePanels"]));
            if (archive.HasOldNames)
            {
                var letters = new MenuItem { Header = T("Letters in Names") };
                foreach (var language in SupportedLanguages)
                    AddMenuItem(letters, language.DisplayName, async () =>
                    {
                        await Task.Run(() => place.ReadNamesAs(CultureInfo.GetCultureInfo(language.Code)));
                        // The folder can have another name now
                        await NavigateAsync(isLeft, place.PathOf("/"));
                        await RefreshPanelAsync(isLeft, focusGrid: true);
                    });
                menu.Items.Add(letters);
            }
        }
        if (!place.IsInside) AddMenuItem(menu, T("Open in Another Program"), () => { OpenWithWindows(place.File); return Task.CompletedTask; });
        if (menu.Items.Count > 0) menu.IsOpen = true;
    }

    private MenuItem ArchiveHeader(ArchivePlace place, Archive archive, string beside, ContextMenu menu)
    {
        int files = archive.Entries.Count(e => !e.IsFolder);
        var lines = new StackPanel { Margin = new Thickness(10, 6, 10, 4), MaxWidth = 380 };
        lines.Children.Add(Ui.Text(place.Title, size: 14, bold: true));
        lines.Children.Add(Ui.Note($"{place.Badge}   •   {FileEntryItem.FormatBytes(archive.PackedSize)}"));
        lines.Children.Add(Ui.Note(T("Folders: {0}, files: {1} · {2}", archive.Entries.Count - files, files, T("Unpacked: {0}", FileEntryItem.FormatBytes(archive.Entries.Sum(e => Math.Max(0, e.Size)))))));
        lines.Children.Add(Ui.Note(T(archive.IsEncrypted ? "Protected with a password" : "Without a password") + (place.Refusal != null ? "   •   " + T("Read only") : "")));
        if (archive.Missing is { Length: > 0 } missing) lines.Children.Add(Ui.Text(T("Part {0} is missing.", missing), "AccentRed", 12));
        if (archive.UnsafeNames.Count > 0) lines.Children.Add(Ui.Text(T("Left out, because their names lead out of the archive: {0}", archive.UnsafeNames.Count), "AccentAmber", 12));
        string folder = Path.GetFileName(ArchivePlace.Shown(beside).TrimEnd('\\', '/')) is { Length: > 0 } name ? name : beside;
        var button = Ui.Button(this, T("Unpack to {0}", folder), async () => { menu.IsOpen = false; await UnpackAsync(place, beside); }, main: true);
        button.Margin = new Thickness(0, 9, 0, 2);
        button.ToolTip = ArchivePlace.Shown(beside);
        lines.Children.Add(button);
        return GitMenu.Plain(lines);
    }

    // ── Comparing panels ──

    /// <summary>Files that are the same in an archive and in the other panel, and whether only sizes and times could tell it for some.</summary>
    private static Task<(HashSet<string> Same, bool IsGuess)> SameInArchiveAsync(List<FileEntryItem> left, List<FileEntryItem> right, bool isRough) => Task.Run(() =>
    {
        var (same, isAnyGuess) = (new HashSet<string>(StringComparer.OrdinalIgnoreCase), false);
        var sums = new Dictionary<ArchivePlace, Dictionary<string, uint>>();
        ArchiveLikeness.Side SideOf(FileEntryItem item)
        {
            var side = new ArchiveLikeness.Side { Size = item.SizeBytes, Time = item.Modified, File = item.IsRemote ? null : item.FullPath };
            if (Places.Of(item.FullPath) is not ArchivePlace { Archive: { } archive } place) return side;
            // The sum of a file with a password can be one of something else
            if (!sums.TryGetValue(place, out var known)) sums[place] = known = archive.Entries.Where(e => e.Crc != null && !e.IsEncrypted).ToDictionary(e => e.Path, e => e.Crc!.Value);
            if (known.TryGetValue(place.Inside(item.FullPath).Trim('/'), out uint sum)) side.Sum = sum;
            return side;
        }
        var others = right.Where(i => !i.IsDirectory).GroupBy(i => i.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
        foreach (var item in left.Where(i => !i.IsDirectory))
        {
            if (!others.TryGetValue(item.Name, out var other)) continue;
            try
            {
                bool isSame = ArchiveLikeness.IsSame(SideOf(item), SideOf(other), default, out bool isGuess);
                // The times of an FTP server say little
                if (isSame || isGuess && isRough && item.SizeBytes == other.SizeBytes) same.Add(item.Name);
                isAnyGuess |= isGuess;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it counts as different
        }
        return (same, isAnyGuess);
    });

    // ── The row of function keys ──

    /// <summary>In an archive F5 unpacks, and keys that would change something are gray when it can only be read.</summary>
    private void ShowKeysOfPlace()
    {
        bool isArchive = ActiveTab.Place is ArchivePlace;
        string? refusal = (ActiveTab.Place as ArchivePlace)?.Refusal;
        if (_keyBar == (isArchive, refusal)) return;
        _keyBar = (isArchive, refusal);
        foreach (var (id, title, button, text) in _barKeys)
        {
            if (id == "copyToOther") System.Windows.Automation.AutomationProperties.SetName(button, text.Text = T(isArchive ? "Unpack" : title));
            else if (id is "rename" or "edit" or "moveToOther" or "newFolder" or "moveToTrash")
            {
                button.IsEnabled = refusal == null;
                button.ToolTip = refusal;
                ToolTipService.SetShowOnDisabled(button, true);
            }
        }
    }

    private (bool, string?) _keyBar;
    private readonly List<(string Id, string Title, Button Button, TextBlock Text)> _barKeys = new();
}
