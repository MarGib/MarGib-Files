using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using MarGibFiles.Services;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;
using RichTextBox = System.Windows.Controls.RichTextBox;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>What can be done with the file on the screen: a new name, the Recycle Bin, the other panel, and undoing all of that.</summary>
internal sealed partial class QuickLookWindow
{
    /// <summary>Something done in this window, by its number in the history.</summary>
    private sealed class Deed
    {
        public int Id;

        /// <summary>A new name, or a file that left the list when <see cref="To"/> is empty.</summary>
        public string From = "", To = "";
        public int Place;

        /// <summary>The file while it is away.</summary>
        public AlbumEntry? Removed;
    }

    /// <summary>The name that was given last, for the idea of the next one.</summary>
    private static string _lastName = "";
    private readonly List<Deed> _deeds = new();

    // ── The clipboard ──

    /// <summary>A file from a phone, a server or the past lies here only for a moment.</summary>
    private static bool IsFetched(string path) => new[] { Path.GetTempPath(), Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) }
        .Any(f => path.StartsWith(Path.Combine(f, "MarGibFiles") + "\\", StringComparison.OrdinalIgnoreCase));

    /// <summary>The file itself. Of one that was fetched only its picture can be copied.</summary>
    private void Copy()
    {
        string path = _shown.Path;
        if (IsFetched(path)) { if (_shown.Kind == "img") CopyImage(); return; }
        if (CopyService.File(path) is { } said) _bar.Say(_shown.Facts?.Place != null ? T("Copied the original, with the place where it was taken. Without it: Share") : said);
    }

    private async void CopyImage()
    {
        var shown = _shown;
        string said = await CopyService.ImageAsync(shown.Path);
        if (shown == _shown) _bar.Say(said);
    }

    /// <summary>Everything that the list shows.</summary>
    private void CopyAll() => _bar.Say(CopyService.Files(_album!.Entries.Where(e => !e.IsGone && !e.IsAway).Select(e => e.Path)));

    private void Reveal() => Process.Start("explorer.exe", $"/select,\"{_shown.Path}\"");

    private static MainWindow Main => (MainWindow)System.Windows.Application.Current.MainWindow;

    /// <summary>The file that is shown, when this computer has only a copy of it to look at.</summary>
    private FileEntryItem? Real => _send == null ? Places.RealOf(_shown.Path) : null;

    public string? WhyNoEdit => Real is { } real ? Places.Of(real.FullPath)?.WhyNot(PlaceAction.Edit, real) : null;

    /// <summary>A copy is never edited: the window closes, and the file itself opens. False for a file of this computer.</summary>
    public bool EditsReal()
    {
        if (Real is not { } real) return false;
        if (WhyNoEdit is { } why) DialogsService.ShowInfo(this, real.Name, why);
        else
        {
            _toEdit = real;
            Close();
        }
        return true;
    }

    public void OpenElsewhere()
    {
        if (Real is { } real) { Main.OpenReal(this, real, _shown.Path); return; }
        try { Process.Start(new ProcessStartInfo(_shown.Path) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(this, Path.GetFileName(_shown.Path), ex.Message, "✕", "#EF4444"); }
    }

    // ── A new name ──

    /// <summary>The file on the screen, when it is one of this computer that can get another name.</summary>
    private string? OwnPath => _host != null && _album != null && _shown.IsMedia && !DirectoryReader.IsAddress(_shown.Path) && !IsFetched(_shown.Path) ? _shown.Path : null;

    private static string FolderName(string folder) => Path.GetFileName(folder.TrimEnd('\\')) is { Length: > 0 } name ? name : folder;

    private async void StartNaming()
    {
        if (OwnPath is not { } path || _bar.Field.IsOpen || _shown.IsMissing) return;
        var shown = _shown;
        _bar.OpenField(Path.GetFileName(path), _album!.Count > 1 ? T("{0} of {1}", _album.Now + 1, _album.Count) : "", CanTurn(true));
        ShowLowerBar();
        ShowIdeas();
        var files = await Task.Run(() => Naming.Companions(path));
        if (shown == _shown && shown.Path == path && _bar.Field.IsOpen) _bar.Field.ShowCompanions(files);
    }

    /// <summary>Again when more is known about the file.</summary>
    private void ShowIdeas()
    {
        if (!_bar.Field.IsOpen) return;
        var f = _shown.Facts;
        _bar.Field.ShowIdeas(Naming.Ideas(_shown.Kind is "audio" or "book", f?.Title ?? "", f?.Artist ?? "", f?.Track ?? 0, f?.Day ?? "", _lastName, _bar.Field.Old));
    }

    private void CloseField()
    {
        if (!_bar.Field.IsOpen) return;
        _bar.CloseField();
        if (_reader != null) _reader.FocusPages(); else if (_shown.Picture != null) _shown.Picture.Focus(); else Focus();
        ShowFull();
    }

    /// <summary>Saves the name, and with <paramref name="forward"/> the file beside this one gets the field.</summary>
    private void SaveAndGo(bool? forward) => WhenNamed(() =>
    {
        if (forward is not { } way || !CanTurn(way)) return;
        Turn(way);
        StartNaming();
    });

    private bool _isSaving;

    /// <summary>Does something when the name that is being written is saved. When it cannot be saved, nothing happens but a message.</summary>
    private async void WhenNamed(Action then)
    {
        var field = _bar.Field;
        if (!field.IsOpen) { then(); return; }
        if (_isSaving) return;
        if (field.Stem == field.Old || OwnPath is not { } path)
        {
            CloseField();
            then();
            return;
        }
        string stem = field.Stem;
        var companions = field.Companions;
        if (Naming.ProblemOf(stem, field.Ending) is { } problem) { field.ShowProblem(problem); return; }
        if (TransferService.Uses(path)) { field.ShowProblem(T("This file is being copied now.")); return; }
        using var work = FileWorkGate.TryEnter();
        if (work == null) { field.ShowProblem(FileWorkGate.BlockedMessage); return; }
        _isSaving = true;
        try
        {
            string to = await RenameAsync(path, stem, companions);
            _lastName = stem;
            _deeds.Add(new Deed { Id = HistoryService.Last(isUndo: true), From = path, To = to });
            CloseField();
            HasName(path, to);
            _bar.Say(T("Renamed."), canUndo: true);
            RefreshPanels();
            then();
        }
        catch (NameTakenException ex) { field.ShowProblem(ex.Message, await Task.Run(() => Naming.FreeStem(path, stem, companions))); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { field.ShowProblem(ex.Message); }
        finally { _isSaving = false; }
    }

    /// <summary>The player may hold the file. Then it lets go of it for a moment.</summary>
    private async Task<string> RenameAsync(string path, string stem, IReadOnlyCollection<string> companions)
    {
        try { return await Task.Run(() => Naming.Rename(path, stem, companions)); }
        catch (IOException ex) when (_player != null && Naming.IsInUse(ex)) { }
        var player = _player;
        player?.Release();
        string now = path;
        try
        {
            return now = await Task.Run(() =>
            {
                WaitUntilFree(path);
                return Naming.Rename(path, stem, companions);
            });
        }
        finally { if (player == _player) player?.GoOn(now); }
    }

    /// <summary>The player needs a moment to close the file after it was told to.</summary>
    private static void WaitUntilFree(string path)
    {
        for (int i = 0; i < 40; i++)
            try
            {
                using (new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.None)) return;
            }
            catch (IOException ex) when (Naming.IsInUse(ex)) { Thread.Sleep(50); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return; }
    }

    /// <summary>The file goes on under another name, also while it plays.</summary>
    private void HasName(string from, string to)
    {
        if (_album!.Rename(from, to) is { } entry) _list.Refresh(entry);
        if (!_shown.Path.Equals(from, StringComparison.OrdinalIgnoreCase)) return;
        // It was still being read under its old name, or that name was already missing
        if (!_shown.IsOpen) { Start(to, false, false, 80); return; }
        _shown.Path = to;
        if (_player != null) _player.FilePath = to;
        _reader?.ShowName(Path.GetFileName(to));
        if (_shown.Picture != null) AutomationProperties.SetName(_shown.Picture, Path.GetFileName(to));
        Title = Path.GetFileName(to);
        ShowBar();
        _ = ReadFactsAsync(_shown, _album.Current);
    }

    /// <summary>The panels read their folders again, and the cursor stays on this file.</summary>
    private async void RefreshPanels()
    {
        await _host!.RefreshAsync();
        if (IsVisible && _album?.Current is { } entry) _files!.PointTo(entry);
    }

    // ── The Recycle Bin and the other panel ──

    /// <summary>Out of the list; the next one comes to the screen. After the last one the window closes.</summary>
    private Deed TakeOut(string path)
    {
        var deed = new Deed { From = path, Place = _album!.Find(path) };
        if (deed.Place < 0) return deed;
        deed.Removed = _album.Remove(deed.Place);
        if (_album.Count == 0) { Close(); return deed; }
        if (_album.Kind.Length > 0) _list.Show(_album);
        if (_shown.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) ShowCurrent(); else ShowPlace();
        ShowSide();
        return deed;
    }

    private bool _isWorking;

    private async void Delete()
    {
        if (OwnPath is not { } path || _shown.IsMissing || _isWorking) return;
        if (TransferService.Uses(path)) { _bar.Say(T("This file is being copied now.")); return; }
        _isWorking = true;
        try
        {
            var (files, hasBin) = await Task.Run(() => (Naming.Companions(path).Prepend(path).ToList(), FileSystemService.HasRecycleBin(Path.GetDirectoryName(path)!)));
            string what = files.Count == 1 ? $"„{Path.GetFileName(path)}”" : string.Join(", ", files.Select(Path.GetFileName));
            string question = hasBin ? T("Move to the Recycle Bin: {0}?", what) : T("Delete permanently: {0}?\nThis cannot be undone.", what) + "\n\n" + T("This disk has no Recycle Bin.");
            if ((!hasBin || _host!.AsksBeforeTrash) && !DialogsService.ShowConfirm(this, T("Delete"), question, isDanger: !hasBin)) return;
            using var work = FileWorkGate.TryEnter();
            if (work == null) { _bar.Say(FileWorkGate.BlockedMessage); return; }
            if (OwnPath != path) return; // another file came to the screen meanwhile
            var player = _player;
            player?.Release();
            var (gone, errors) = await Task.Run(() =>
            {
                if (player != null) WaitUntilFree(path);
                return FileSystemService.DeleteItems(files.Select(FileSystemService.EntryOf).OfType<FileEntryItem>().ToList(), forever: !hasBin);
            });
            if (hasBin && gone.Count > 0) MainWindow.RecordTrashed(gone, what);
            int id = hasBin && gone.Count > 0 ? HistoryService.Last(isUndo: true) : 0;
            if (gone.All(g => !g.FullPath.Equals(path, StringComparison.OrdinalIgnoreCase)))
            {
                if (player == _player) player?.GoOn(path);
                if (id > 0) _deeds.Add(new Deed { Id = id });
                if (errors.Count > 0) DialogsService.ShowInfo(this, T("Delete"), string.Join("\n\n", errors), "⚠", "#F59E0B");
            }
            else
            {
                var deed = TakeOut(path);
                deed.Id = id;
                if (id > 0) _deeds.Add(deed);
                _bar.Say($"{T(hasBin ? "In the Recycle Bin" : "Deleted")}: {what}", canUndo: id > 0);
            }
            RefreshPanels();
        }
        finally { _isWorking = false; }
    }

    private async void Transfer(bool isMove)
    {
        if (OwnPath is not { } path || _shown.IsMissing || _isWorking) return;
        if (_host!.OtherFolder is not { } folder) { _bar.Say(T("This works on local folders only.")); return; }
        if (Path.GetDirectoryName(path)!.TrimEnd('\\').Equals(folder.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) { _bar.Say(T("The other panel shows the same folder.")); return; }
        if (TransferService.Uses(path)) { _bar.Say(T("This file is being copied now.")); return; }
        using var work = FileWorkGate.TryEnter();
        if (work == null) { _bar.Say(FileWorkGate.BlockedMessage); return; }
        _isWorking = true;
        try
        {
            var files = await Task.Run(() => Naming.Companions(path).Prepend(path).ToList());
            var player = isMove && _shown.Path == path ? _player : null;
            player?.Release();
            if (player != null) await Task.Run(() => WaitUntilFree(path));
            var job = await _host.CarryAsync(files, folder, isMove);
            bool isGone = isMove && !await Task.Run(() => File.Exists(SafeCopy.Long(path)));
            if (!isGone && player != null && player == _player) player.GoOn(path);
            if (job == null || job.UndoId == 0) return;
            var deed = isGone && IsVisible ? TakeOut(path) : new Deed();
            deed.Id = job.UndoId;
            _deeds.Add(deed);
            _bar.Say(T(isMove ? "Moved to {0}: {1}" : "Copied to {0}: {1}", FolderName(folder), Path.GetFileName(path)), canUndo: true);
            if (_album!.Current is { } entry) _files!.PointTo(entry);
        }
        finally { _isWorking = false; }
    }

    // ── Undo ──

    /// <summary>Only what was done in this window. The rest belongs to the panel.</summary>
    private async void Undo(bool isUndo)
    {
        if (_host == null || _isWorking) return;
        int id = HistoryService.Last(isUndo);
        if (id == 0) { _bar.Say(T(isUndo ? "Nothing to undo." : "Nothing to redo.")); return; }
        if (_deeds.Find(d => d.Id == id) is not { } deed) { _bar.Say(T("The last change was made outside of this window. Undo it in the panel.")); return; }
        using var work = FileWorkGate.TryEnter();
        if (work == null) { _bar.Say(FileWorkGate.BlockedMessage); return; }
        _isWorking = true;
        try
        {
            string touched = deed.To.Length > 0 && isUndo ? deed.To : deed.From;
            var player = touched.Length > 0 && _shown.Path.Equals(touched, StringComparison.OrdinalIgnoreCase) ? _player : null;
            player?.Release();
            if (player != null) await Task.Run(() => WaitUntilFree(touched));
            var (_, done, _, message) = isUndo ? await HistoryService.UndoAsync() : await HistoryService.RedoAsync();
            bool isPlaying = player != null && player == _player;
            if (done == 0) { if (isPlaying) player!.GoOn(touched); }
            else if (deed.To.Length > 0)
            {
                var (from, to) = isUndo ? (deed.To, deed.From) : (deed.From, deed.To);
                HasName(from, to);
                if (isPlaying) player!.GoOn(to);
                if (_album!.Find(to) is >= 0 and var n && n != _album.Now) Go(n);
            }
            else if (isUndo && deed.Removed is { } entry)
            {
                _album!.PutBack(deed.Place, entry);
                deed.Removed = null;
                if (_album.Kind.Length > 0) _list.Show(_album);
                ShowCurrent();
                ShowSide();
            }
            else if (!isUndo && deed.From.Length > 0)
            {
                var again = TakeOut(deed.From);
                (deed.Place, deed.Removed) = (again.Place, again.Removed);
            }
            _bar.Say(message);
            if (done > 0) RefreshPanels();
        }
        finally { _isWorking = false; }
    }

    // ── Menus ──

    private static MenuItem MakeItem(string title, string symbol, string keys, Action run)
    {
        var item = new MenuItem { Header = title, InputGestureText = keys };
        if (symbol.Length > 0) item.Icon = Symbols.Of(symbol, item);
        item.Click += (_, _) => run();
        return item;
    }

    private void ShowMore()
    {
        var menu = MakeMenu(isAtPicture: false);
        (menu.PlacementTarget, menu.Placement) = (_bar.More, PlacementMode.Top);
        menu.IsOpen = true;
    }

    /// <param name="isAtPicture">Opened with the right button.</param>
    private ContextMenu MakeMenu(bool isAtPicture)
    {
        var menu = new ContextMenu();
        void AddItems()
        {
            menu.Items.Clear();
            AddAll(menu, isAtPicture);
        }
        // It can be opened long after the picture came
        AddItems();
        menu.Opened += (_, _) => AddItems();
        return menu;
    }

    /// <summary>For a book, whose reader has no other buttons for the file.</summary>
    private void FillBookMenu(ContextMenu menu, bool isMarked)
    {
        void Add(string title, string symbol, string keys, Action run) => menu.Items.Add(MakeItem(T(title), symbol, keys, run));
        Add("Open in another program", "openSelected", "", OpenElsewhere);
        Add("Share…", "share", "S", () => Share(false));
        Add("Details", "metadata", "Ctrl+I", ToggleDetails);
        menu.Items.Add(new Separator());
        if (OwnPath != null)
        {
            Add("Rename", "rename", "F2", StartNaming);
            Add("Move to Recycle Bin", "moveToTrash", "Del", Delete);
            menu.Items.Add(new Separator());
        }
        AddAll(menu, isAtPicture: false, isMarked);
    }

    private void AddAll(ContextMenu menu, bool isAtPicture, bool isMarked = false)
    {
        void Add(string title, string symbol, string keys, Action run) => menu.Items.Add(MakeItem(T(title), symbol, keys, run));
        var path = _shown.Path;
        bool isFetched = IsFetched(path);
        if (!isFetched) Add("Copy", "copy", isMarked ? "" : "Ctrl+C", Copy);
        if (isAtPicture) Add("Copy Image", "copy", isFetched ? "Ctrl+C" : "", CopyImage);
        if (menu.Items.Count > 0) menu.Items.Add(new Separator());
        if (isAtPicture || _reader == null && _bar.Share.Visibility != Visibility.Visible) Add("Share…", "share", "S", () => Share(false));
        if (isAtPicture) Add("Send by E-mail…", "mail", "", () => Share(true));
        if (menu.Items.Count > 0 && menu.Items[menu.Items.Count - 1] is not Separator) menu.Items.Add(new Separator());
        if (OwnPath != null)
        {
            Add("Copy to Other Panel", "copyToOther", "F5", () => Transfer(false));
            Add("Move to Other Panel", "moveToOther", "F6", () => Transfer(true));
            menu.Items.Add(new Separator());
            Add("Show in Explorer", "revealInFinder", "", Reveal);
            Add("Copy Path", "copyPath", "", () =>
            {
                try { System.Windows.Clipboard.SetText(path); _bar.Say(T("Path copied.")); }
                catch (System.Runtime.InteropServices.ExternalException ex) { _bar.Say(ex.Message); }
            });
        }
        Add("Metadata and EXIF…", "metadata", "", () => ProDialogsService.ShowMetadataDialog(this, path, _album?.Current is { IsAway: true } far ? far.Path : null));
        if (OwnPath != null)
        {
            var tags = MainWindow.MakeTagMenu(color =>
            {
                ProToolsService.SetTag(path, color);
                RefreshPanels();
                _ = ReadFactsAsync(_shown, _album!.Current);
            });
            tags.Icon = Symbols.Of("tags", tags);
            menu.Items.Add(tags);
        }
        if (_shown.Kind != "audio") return;
        var next = MakeItem(T("Play the Next Track Afterwards"), "", "", () => PreviewOptions.PlayNext = !PreviewOptions.PlayNext);
        next.IsChecked = PreviewOptions.PlayNext;
        menu.Items.Add(new Separator());
        menu.Items.Add(next);
    }

    // ── Sharing ──

    private void Share(bool byMail) =>
        SharePanel.Show(this, _reader?.MoreButton ?? (_bar.Share.IsVisible ? _bar.Share : null), new[] { _shown.Path }, IsFetched(_shown.Path), byMail, text => _bar.Say(text));
}
