using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// A phone in a panel, with everything that it shows over the cable, and a list of all its photos and films. A path is
/// "phone:number/storage/folder". Everything asked from the phone goes through its one line, before a copy that goes on.
/// </summary>
internal sealed partial class PhoneInPanel : IPlace
{
    public const string Scheme = "phone:";
    private const string Media = "*";

    /// <summary>Pictures up to this size are fetched without asking.</summary>
    public const long SmallFile = 30L << 20;
    private const long LargestCache = 500L << 20;

    private readonly string _id, _serial;
    private PhoneLine? _line;
    private string _device = "", _folder = "";
    private List<(string Name, long Free, long Total)> _storages = new();

    public PhoneInPanel(string id)
    {
        _id = id;
        _serial = Uri.UnescapeDataString(id.Substring(Scheme.Length));
        Title = PhoneSettings.NameOf(_serial) is { Length: > 0 } name ? name : T("Phone");
    }

    public static string IdOf(string path) => path.IndexOf('/') is > 0 and var at ? path.Substring(0, at) : path;
    public static string PathOf(string serial) => Scheme + Uri.EscapeDataString(serial) + "/";

    public string Title { get; private set; }
    public string Badge { get; private set; } = "";
    public string Serial => _serial;

    /// <summary>The device of Windows, and empty while the phone is away.</summary>
    public string Device => _device;
    public IReadOnlyList<(string Name, long Free, long Total)> Storages => _storages;

    /// <summary>Files are being deleted or changed, and the phone does one thing at a time.</summary>
    private bool IsBusy => _isChanging || PhoneTasks.All.Any(t => t.Job.Serial == _serial && t.IsCleaning);

    // ── Connecting ──

    /// <summary>What a phone that was just connected tells about itself. Null when it cannot be read yet.</summary>
    public static async Task<PhoneInPanel?> MeetAsync(string device, string name)
    {
        var about = await Task.Run(() =>
        {
            try
            {
                using var phone = new CablePhone(device);
                return phone.Look() == PhoneState.Ready ? (phone.Serial, phone.Spaces()) : default;
            }
            catch (PhoneException) { return default; }
        });
        if (about.Serial == null) return null;
        PhoneSettings.SaveName(about.Serial, name);
        var place = (PhoneInPanel)Places.Of(PathOf(about.Serial))!;
        (place._device, place._storages, place.Title, place.Badge) = (device, about.Item2, name, T("Cable"));
        return place;
    }

    /// <summary>A memory card or a folder shown in the same way, for the window with photos.</summary>
    public void UseFolder(string folder) => _folder = folder;

    /// <summary>The cable was taken out, or the program ends.</summary>
    public void Leave()
    {
        (_device, _storages, Badge) = ("", new(), "");
        if (_line == null) return;
        _line = null;
        PhoneTasks.Release(_serial);
    }

    /// <summary>After the cable was taken out and put in again the old connection is dead, so the question is asked twice.</summary>
    private T Ask<T>(Func<IPhoneSource, PhoneCall, T> work, CancellationToken cancel = default)
    {
        try { return Once(PhoneUrgency.Shown, work, cancel); }
        catch (PhoneException ex) when (ex.Message != PhoneReason.Silent)
        {
            Line().Renew();
            return Once(PhoneUrgency.Shown, work, cancel);
        }
    }

    private T Once<T>(PhoneUrgency urgency, Func<IPhoneSource, PhoneCall, T> work, CancellationToken cancel)
    {
        try { return Line().Ask(urgency, work, cancel); }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { throw new PhoneException(PhoneReason.Away); } // the line was closed because the phone has gone
    }

    private PhoneLine Line() => _line ??= PhoneTasks.LineOf(_serial, _folder);

    // ── Paths ──

    private string Inside(string path) => path.Substring(Math.Min(path.Length, _id.Length)).Trim('/');

    /// <summary>With one storage its folders are shown at once, as if it was the phone itself.</summary>
    private string RealFolder(string inside) => inside.Length == 0 && _storages.Count == 1 ? _storages[0].Name : inside;

    public static bool IsMedia(string path) => path.EndsWith("/" + Media, StringComparison.Ordinal) && path.StartsWith(Scheme, StringComparison.Ordinal);

    public IReadOnlyList<(string Name, string Path)> Parts(string path)
    {
        var parts = new List<(string, string)> { (Title, _id + "/") };
        string at = _id;
        var names = Inside(path).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < names.Length; i++)
        {
            at += "/" + names[i];
            if (i == 0 && _storages.Count == 1 && names[0] == _storages[0].Name) continue;
            parts.Add((names[i] == Media ? T("All photos and videos") : names[i], at));
        }
        return parts;
    }

    public (string Path, string Select)? Above(string path)
    {
        string inside = Inside(path);
        if (inside.Length == 0 || _storages.Count == 1 && inside == _storages[0].Name) return null;
        int at = inside.LastIndexOf('/');
        string above = at < 0 ? "" : inside.Substring(0, at), name = inside.Substring(at + 1);
        if (_storages.Count == 1 && above == _storages[0].Name) above = "";
        return ($"{_id}/{above}", name == Media ? T("All photos and videos") : name);
    }

    public string Footer(string path) => _storages.Count > 0 ? T("Free {0}", FileEntryItem.FormatBytes(_storages.Sum(s => s.Free))) : "";

    // ── Lists ──

    public async Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel)
    {
        if (IsBusy) return (new(), T("Files on the phone are being changed. The list comes back afterwards."));
        if (_device.Length == 0 && _folder.Length == 0) return (new(), T("Connect the phone {0}", Title));
        string inside = Inside(path);
        try
        {
            if (inside == Media) return (await ListMediaAsync(path, found, cancel), "");
            string folder = RealFolder(inside);
            var files = await Task.Run(() => Ask((s, _) => s.Browse(folder), cancel), cancel);
            if (files == null) return (new(), T("This folder is no longer on the phone."));
            var items = files.Select(ItemOf).ToList();
            if (Above(path) is { } above) items.Insert(0, Parent(above.Path));
            else items.Insert(0, new FileEntryItem { Name = T("All photos and videos"), FullPath = $"{_id}/{Media}", IsRemote = true, IsDirectory = true, SizeBytes = -1, IsFirst = true });
            return (items, "");
        }
        catch (OperationCanceledException) { return (new(), ""); } // the panel shows something else already
        catch (PhoneException ex) { return (new(), ex.Message == PhoneReason.Silent ? PhoneTexts.Missing(PhoneState.Stuck) : T("The phone does not answer now. Unlock it and refresh the panel.") + "\n" + PhoneTexts.Reason(ex.Message)); }
    }

    /// <summary>A phone answers for one folder after another, so this would take long.</summary>
    public Task<List<FileEntryItem>>? ListAll(string path) => null;

    private static FileEntryItem Parent(string path) => new() { Name = "..", FullPath = path, IsRemote = true, IsDirectory = true, IsParentEntry = true };

    private FileEntryItem ItemOf(PhoneFile f) => new()
    {
        Name = f.Name, FullPath = $"{_id}/{f.Path}", IsRemote = true, IsDirectory = f.IsFolder, SizeBytes = f.IsFolder ? -1 : f.Size, Modified = f.Modified, IsHidden = f.Name.StartsWith(".", StringComparison.Ordinal),
        Extension = f.IsFolder ? "" : Path.GetExtension(PhonePlace.SafeName(f.Name)).TrimStart('.').ToLowerInvariant(), Handle = f
    };

    private Task<List<FileEntryItem>> ListMediaAsync(string path, Action<int> found, CancellationToken cancel) => Task.Run(() =>
    {
        var files = Ask((s, call) =>
        {
            var all = new List<PhoneFile>();
            s.List(f =>
            {
                call.Beat();
                all.Add(f);
                if (all.Count % 200 == 0) found(all.Count);
            }, cancel);
            return all;
        }, cancel);
        var journals = PhoneTasks.Journals(_serial);
        var items = new List<FileEntryItem> { Parent($"{_id}/") };
        foreach (var f in PhoneChoice.Distinct(files))
        {
            var item = ItemOf(f);
            // Without the storage, as in every list of all files in subfolders
            item.Name = f.Path.Split('\n')[0] is var full && _storages.Count == 1 ? full.Substring(full.IndexOf('/') + 1) : full;
            var copies = journals.Select(j => j.Find(f.Path)).Where(e => e is { State: PhoneCopyState.Copied } && e.Is(f)).ToList();
            item.AttributesText = copies.Any(e => e!.IsChecked) ? "✓" : copies.Count > 0 ? "•" : "";
            items.Add(item);
        }
        return items;
    }, cancel);

    // ── Files for the preview ──

    public string? AskBeforeFetching(FileEntryItem item) => item.SizeBytes <= SmallFile ? null : T("The whole file has to come from the phone before it can be shown: {0}.", item.SizeDisplay);
    public Task<byte[]?> StartOfAsync(FileEntryItem item, int size, CancellationToken cancel) => Task.FromResult<byte[]?>(null);
    public Task NewFileAsync(string path, string name) => throw new IOException(T("This works on local folders only."));

    private static string Cache => Path.Combine(Path.GetTempPath(), "MarGibFiles", "phone");

    public async Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel)
    {
        var answers = new List<(FileEntryItem, string?, string?)>();
        foreach (var item in items)
            try { answers.Add((item, await Task.Run(() => Fetch(item, progress, cancel), cancel), null)); }
            catch (PhoneException ex) { answers.Add((item, null, PhoneTexts.Reason(ex.Message))); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { answers.Add((item, null, ex.Message)); }
        return answers;
    }

    private string Fetch(FileEntryItem item, Action<long, long> progress, CancellationToken cancel)
    {
        if (item.Handle is not PhoneFile file) throw new PhoneException(PhoneReason.Gone);
        if (IsBusy) throw new PhoneException(T("Files on the phone are being changed. The list comes back afterwards."));
        string folder = Path.Combine(Cache, PhoneJournal.SumOf($"{_serial}\n{file.Path}\n{file.Size}\n{file.Modified.Ticks}").Substring(0, 16)), target = Path.Combine(folder, PhonePlace.SafeName(file.Name));
        if (new FileInfo(target) is { Exists: true } known && known.Length == file.Size) return target;
        MakeRoom(file.Size);
        Directory.CreateDirectory(folder);
        var urgency = file.Size <= SmallFile ? PhoneUrgency.Shown : PhoneUrgency.LargePreview;
        string part = target + ".part";
        try
        {
            using (var to = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None))
                Once(urgency, (s, call) =>
                {
                    // The numbers of files are other ones after every new connection, so the file is looked for by its path
                    var now = s.Browse(file.Folder)?.Find(f => f.Name == file.Name && !f.IsFolder && f.Size == file.Size) ?? throw new PhoneException(PhoneReason.Gone);
                    using var from = s.Open(now, 0, out long _);
                    var bytes = new byte[4 << 20];
                    for (int n; (n = from.Read(bytes, 0, bytes.Length)) > 0;)
                    {
                        call.Beat();
                        to.Write(bytes, 0, n);
                        progress(to.Length, file.Size);
                        if ((call.IsCancelled || cancel.IsCancellationRequested) && s.GivesParts) throw new OperationCanceledException();
                    }
                    return true;
                }, cancel);
            if (File.Exists(target)) File.Delete(target);
            File.Move(part, target);
            File.SetLastWriteTime(target, PhoneMedia.IsPossible(file.Modified) ? file.Modified : DateTime.Now);
            return target;
        }
        finally { try { File.Delete(part); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } }
    }

    /// <summary>The oldest previews go when all of them would take too much.</summary>
    private static void MakeRoom(long size)
    {
        if (!Directory.Exists(Cache)) return;
        var all = new DirectoryInfo(Cache).GetFiles("*", SearchOption.AllDirectories).OrderBy(f => f.LastAccessTime).ToList();
        long total = all.Sum(f => f.Length) + size;
        foreach (var f in all)
        {
            if (total <= LargestCache) return;
            total -= f.Length;
            try { Remove(f.Directory!); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    /// <summary>What was opened in another program is protected, and Windows deletes nothing that is.</summary>
    private static void Remove(DirectoryInfo folder)
    {
        foreach (var f in folder.GetFiles("*", SearchOption.AllDirectories)) if (f.IsReadOnly) f.IsReadOnly = false;
        folder.Delete(true);
    }

    /// <summary>Previews are not copies, and nothing of them stays after the program.</summary>
    public static void ClearCache()
    {
        try { if (Directory.Exists(Cache)) Remove(new DirectoryInfo(Cache)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    // ── What can be done ──

    public string? WhyNot(PlaceAction action, FileEntryItem? item = null) => action switch
    {
        PlaceAction.SearchText => T("The content of files on a phone cannot be searched."),
        _ => WhyNoChange()
    };

    public bool CopiesItself => true;

    public async Task<TransferJob?> CopyAsync(Window owner, IReadOnlyList<FileEntryItem> items, string from, string to, bool isMove)
    {
        if (IsBusy) throw new IOException(T("Files on the phone are being changed. The list comes back afterwards."));
        bool isMedia = IsMedia(from);
        string shown = RealFolder(isMedia ? "" : Inside(from));
        var disk = new PhoneDisk(to);
        var (files, folders, route) = await Task.Run(() => Collect(items));
        if (files.Count == 0 && folders.Count == 0) return null;
        var job = new PhoneJob
        {
            Serial = _serial, PhoneName = Title, SourceFolder = _folder, Route = route, Volume = disk.Volume, Target = disk.Target, KeepsDuplicates = true, BaseFolder = shown,
            Layout = isMedia ? PhoneLayout.Flat : PhoneLayout.FromPanel
        };
        // Folders come too when nothing is in them
        if (!isMedia) foreach (string folder in folders) Directory.CreateDirectory(disk.PathOf(PhonePlace.FolderOf(job, new PhoneFile { Path = folder + "/x" }, DateTime.MinValue)));

        var taken = files.Where(f => disk.Look(PhonePlace.Numbered(PhonePlace.FolderOf(job, f, DateTime.MinValue), PhonePlace.SafeName(f.Name), 0)) != null).ToList();
        if (taken.Count > 0)
            switch (AskAboutTaken(owner, taken.Select(f => f.Name).ToList(), replaces: false))
            {
                case null: return null;
                case Taken.Skip: files = files.Except(taken).ToList(); break;
            }
        if (files.Count == 0) return null;
        long needed = files.Sum(f => PhoneChoice.OnDisk(f.Size, PhoneDisk.ClusterOf(Path.GetPathRoot(disk.Target)))), free = disk.Free;
        if (needed > free) throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(needed), FileEntryItem.FormatBytes(free)));
        var task = PhoneTasks.Begin(job, files);
        task.IsMove = isMove;
        await task.Ended;
        return null;
    }

    /// <summary>The files of the chosen rows, with those in folders below them.</summary>
    private (List<PhoneFile> Files, List<string> Folders, PhoneRoute Route) Collect(IReadOnlyList<FileEntryItem> items) => Ask((s, call) =>
    {
        var files = items.Where(i => !i.IsDirectory).Select(i => i.Handle).OfType<PhoneFile>().ToList();
        var folders = new List<string>();
        var stack = new Stack<string>(items.Where(i => i is { IsDirectory: true, IsParentEntry: false }).Select(i => i.Handle).OfType<PhoneFile>().Select(f => f.Path));
        while (stack.Count > 0)
        {
            string folder = stack.Pop();
            folders.Add(folder);
            foreach (var f in s.Browse(folder) ?? new())
            {
                call.Beat();
                if (f.IsFolder) stack.Push(f.Path); else files.Add(f);
            }
        }
        return (PhoneChoice.Distinct(files), folders, s.Route);
    });

    private enum Taken { KeepBoth, Skip, Replace }

    /// <summary>Null to do nothing. A copy from a phone never replaces a file.</summary>
    private static Taken? AskAboutTaken(Window owner, List<string> taken, bool replaces)
    {
        Taken? answer = null;
        const int shown = 10;
        string names = string.Join("\n", taken.Take(shown)) + (taken.Count > shown ? "\n" + T("+ {0} more", taken.Count - shown) : "");
        var win = Controls.Ui.Dialog(owner, T("These files are already in the folder"), 560);
        System.Windows.Controls.Button Way(string text, Taken way, bool main = false) => Controls.Ui.Button(win, text, () => { answer = way; win.Close(); }, main);
        var buttons = new List<System.Windows.Controls.Button> { Controls.Ui.Cancel(win), Way(T("Keep both"), Taken.KeepBoth), Way(T("Skip these"), Taken.Skip, main: true) };
        if (replaces) buttons.Insert(1, Way(T("Replace"), Taken.Replace));
        var note = replaces ? Controls.Ui.Note(T("Replaced files stay on this computer for 30 days: {0}", Backups)) : null;
        win.Content = Controls.Ui.Rows(null, new UIElement?[] { Controls.Ui.Text(names), note, Controls.Ui.Bottom(null, buttons.ToArray()) }.OfType<UIElement>().ToArray());
        win.ShowDialog();
        return answer;
    }
}
