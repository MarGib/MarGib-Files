using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using MarGibFiles.Archives;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

internal enum WayKind { Copy, Mail, Bluetooth, Windows, Place }

internal sealed class Way
{
    public readonly WayKind Kind;
    public readonly SharePlace? Place;
    public Way(WayKind kind, SharePlace? place = null) => (Kind, Place) = (kind, place);
}

/// <summary>Hands the copies over: to the clipboard, a mail program, Bluetooth, Windows, or a place where the user pastes them.</summary>
internal sealed partial class SharePanel
{
    /// <summary>Most mailboxes take messages of 25 MB, and an attachment grows by a third on its way.</summary>
    private const long Heavy = 18 << 20;

    public static readonly (string Id, string Name, string Address)[] MailPages =
    {
        ("gmail", "Gmail", "https://mail.google.com/mail/?view=cm&fs=1"), ("outlook", "Outlook.com", "https://outlook.live.com/mail/0/deeplink/compose")
    };

    /// <summary>The copies are wanted now.</summary>
    private async void Go(Way way)
    {
        _isWanted = true;
        _popup.IsOpen = false;
        try { await GiveAsync(way); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException) { Say(ex.Message); }
        finally { _work?.Stop(); }
    }

    private void Say(string message) => DialogsService.ShowInfo(_window, T("Share"), message, "!", "#F59E0B");

    /// <summary>False when the user would rather not send so much.</summary>
    private bool MayBeHeavy()
    {
        long size = _work is { IsDone: true } work ? work.Sum().Size : _isSmall && _photos == _paths.Count ? 0 : _size;
        if (size <= Heavy) return true;
        var ask = Ui.Dialog(_window, T("This message may not arrive"), 460);
        bool isAnswered = false;
        var buttons = new List<System.Windows.Controls.Button> { Ui.Cancel(ask), Ui.Button(ask, T("Send Anyway"), () => { isAnswered = true; ask.Close(); }) };
        if (_photos > 0 && !_isSmall) buttons.Add(Ui.Button(ask, T("Make Smaller"), () => { isAnswered = _isSmall = true; Prepare(); ask.Close(); }, main: true));
        ask.Content = Ui.Rows(null, Ui.Text(T("Mailboxes usually take up to 25 MB, and an attachment grows by a third on its way.")), Ui.Bottom(null, buttons.ToArray()));
        ask.ShowDialog();
        return isAnswered;
    }

    /// <summary>The address of the page or program for messages, or null when the user does not say.</summary>
    private string? AddressForMail()
    {
        if (ShareOptions.Mail.Length == 0 && !SystemShare.HasMailAddress && !SharePlacesWindow.AskMail(_window)) return null;
        string mail = ShareOptions.Mail;
        if (Array.Find(MailPages, p => p.Id == mail).Address is { } page) return page;
        if (SharePlaces.IsPage(mail)) return mail;
        if (SystemShare.HasMailAddress) return "mailto:";
        Say(T("There is no mail program on this computer. Choose a page in “More Places…”."));
        return null;
    }

    /// <summary>All of it: waits for the copies, writes them and opens what was chosen.</summary>
    private async Task GiveAsync(Way way)
    {
        ShareCard.CloseLast();
        string? address = way.Place?.Address;
        bool isMailProgram = false;
        if (way.Kind == WayKind.Mail)
        {
            if (!MayBeHeavy()) return;
            isMailProgram = ShareOptions.Mail is "" or "program" && SystemShare.HasMailProgram;
            if (!isMailProgram && (address = AddressForMail()) == null) return;
        }
        if (address?.StartsWith("https:", StringComparison.Ordinal) == true && !SystemShare.HasBrowser) { Say(T("There is no web browser on this computer.")); return; }
        if (way.Place is { } place && !SharePlaces.Load().Chosen.Contains(place.Id)) ShareOptions.LastPlace = place.Id;

        using var stop = new CancellationTokenSource();
        var card = new ShareCard(_window, () => { stop.Cancel(); _work?.Stop(); });
        card.WaitFrom(300, () => _work is { IsDone: false } work ? T("{0} of {1}", work.Done, _paths.Count) : "", _paths.Count);
        (List<string> Files, bool HasPlace)? made;
        var folder = new Lazy<string>(ShareCopy.NewFolder);
        try { made = await FilesAsync(folder, card, stop.Token); }
        catch (OperationCanceledException) { made = null; }
        catch { card.Close(); ShareCopy.Remove(folder); throw; }
        if (made is not { } ready || stop.IsCancellationRequested) { card.Close(); ShareCopy.Remove(folder); return; }

        if (way.Kind == WayKind.Copy)
        {
            card.Close();
            _tell(CopyService.Files(ready.Files));
            return;
        }
        if (way.Kind == WayKind.Windows)
        {
            card.Close();
            if (await SystemShare.ShowAsync(new WindowInteropHelper(_window).Handle, ready.Files, NameOf(ready.Files)) is { } problem) Say(problem);
            return;
        }
        if (isMailProgram)
        {
            card.Close();
            _tell(T("Opening…"));
            if (await SystemShare.MailAsync(ready.Files)) return;
            // The program said that it does, but it does not take files
            if ((address = AddressForMail()) == null) return;
            card = new ShareCard(_window, () => { });
        }
        // First the clipboard, then the page: whoever is quick finds the copy already there
        string said = way.Kind == WayKind.Bluetooth ? CopyService.Paths(ready.Files) : CopyService.Files(ready.Files);
        if (said != CopyService.Done) { card.Close(); Say(said); return; }
        bool isClean = _photos > 0 && !ready.HasPlace && _isClean;
        bool isOnePhoto = ready.Files.Count == 1 && _photos == 1 && !_isPacked;
        string title = way.Kind == WayKind.Bluetooth ? "Bluetooth" : isOnePhoto ? T("Your photo is ready to paste") : T("Ready to paste: {0}", way.Place?.Title ?? T("E-mail"));
        card.ShowReady(title, ready.Files, _isPacked ? null : _paths.Find(ShareCopy.IsPhoto) ?? _paths[0], way.Kind == WayKind.Bluetooth, address?.StartsWith("https:", StringComparison.Ordinal) == true, isClean, ready.HasPlace);
        if ((address != null ? SystemShare.Open(address) : SystemShare.OpenBluetooth()) is { } failure) Say($"{T("The program could not be opened.")}\n{failure}");
    }

    private static string NameOf(List<string> files) => files.Count == 1 ? Path.GetFileName(files[0]) : T("Files: {0}", files.Count);

    /// <summary>The paths of the copies, and whether a place is written in one of them. Null after a question was cancelled.</summary>
    private async Task<(List<string>, bool)?> FilesAsync(Lazy<string> folder, ShareCard card, CancellationToken stop)
    {
        if (_isPacked)
        {
            string name = _paths.Count == 1 ? Path.GetFileName(_paths[0].TrimEnd('\\')) : T(_photos == _paths.Count ? "Photos" : "Files");
            var (zip, unclean, unread) = await Task.Run(() => Pack(folder, name, stop));
            return MaySkip(unclean, unread, !File.Exists(zip), card) ? (new List<string> { zip }, _photos > 0 && !_isClean) : null;
        }
        if (_work == null || await _work.AllAsync() is not { } made) return null;
        var bad = _paths.Where((_, i) => made[i] == null).ToList();
        var good = made.Where(m => m != null).Select(m => m!).ToList();
        if (!MaySkip(bad, new(), good.Count == 0, card)) return null;
        var files = await Task.Run(() => good.ConvertAll(m => { stop.ThrowIfCancellationRequested(); return m.Write(folder, _isBorrowed); }));
        return (files, good.Exists(m => m.HasPlace) || _filmHasPlace);
    }

    /// <summary>Never sends the file itself in place of a copy that could not be made.</summary>
    private bool MaySkip(List<string> bad, List<string> unread, bool isAll, ShareCard card)
    {
        if (bad.Count + unread.Count == 0) return true;
        string text = string.Join("\n", new[] { ("Could not remove the data from {0}", bad), ("Could not read {0}", unread) }.Where(p => p.Item2.Count > 0).Select(p => T(p.Item1, string.Join(", ", p.Item2.Take(10).Select(Path.GetFileName)) + (p.Item2.Count > 10 ? $" + {p.Item2.Count - 10}" : "")) + "."));
        card.Hide();
        if (!isAll) return DialogsService.ShowConfirm(_window, T("Share"), text, yes: T("Skip"));
        Say($"{text}\n{T("Nothing was shared. Without “Remove place and camera data” the file itself is taken.")}");
        return false;
    }

    /// <summary>Photos become copies first; other files go into the ZIP as they are.</summary>
    private (string Zip, List<string> Bad, List<string> Unread) Pack(Lazy<string> folder, string name, CancellationToken stop)
    {
        var (inside, made, bad, unread) = (new List<string>(), new List<string>(), new List<string>(), new List<string>());
        foreach (string path in _paths)
        {
            stop.ThrowIfCancellationRequested();
            if (_photos == 0 || !ShareCopy.IsPhoto(path)) { inside.Add(path); continue; }
            if (ShareCopy.Prepare(path, _isSmall, _isClean) is not { } ready) { bad.Add(path); continue; }
            string copy = ready.Write(folder, false);
            if (!ready.IsSame) made.Add(copy);
            inside.Add(copy);
        }
        string zip = Path.Combine(folder.Value, name + ".zip");
        if (inside.Count > 0)
            try { unread.AddRange(ArchivePack.Pack(inside, zip, new PackWish(), stop).Select(s => s.Path)); }
            catch (ArchiveException ex) { throw new IOException(ArchivePlace.Say(ex), ex); }
        made.ForEach(File.Delete);
        return (zip, bad, unread);
    }
}
