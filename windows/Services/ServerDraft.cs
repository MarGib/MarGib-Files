using System.IO;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Threading;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// A file of a server that lies on this computer for a while, because it is looked at, edited, or open in another program.
/// Each has a folder of its own, so that it keeps its name. A note beside it says where it belongs, and an own change that
/// has not been sent survives the end of the program.
/// </summary>
public sealed class ServerDraft
{
    private const long MostOfAll = 1L << 30;
    private static readonly List<ServerDraft> All = new();

    /// <summary>What the main window does when something was sent: gets the path on the server.</summary>
    public static Action<ServerDraft> Sent = _ => { };

    private readonly string _folder;
    private readonly FileStream _note; // open as long as the program uses the draft, so that another one leaves it alone
    private string _inside; // the real path on the server, never that of a link
    private long _size;
    private DateTime _modified;
    private byte[]? _sum; // only when the server does not tell the time
    private (long, DateTime) _known; // the file here when it was the same as on the server
    private FileSystemWatcher? _watcher;
    private DispatcherTimer? _quiet;
    private bool _isSending;

    private ServerDraft(ServerPlace place, string inside, string folder, string file, FileStream note) => (Place, _inside, _folder, File, _note) = (place, inside, folder, file, note);

    public ServerPlace Place { get; }

    /// <summary>Where it is on this computer.</summary>
    public string File { get; }
    public string Name => _inside.Substring(_inside.LastIndexOf('/') + 1);
    public string Address => Place.PathOf(_inside);

    /// <summary>The editor of this program sends it by itself.</summary>
    public bool IsEdited { get; set; }

    /// <summary>Has something that the server does not have.</summary>
    public bool IsChanged => StateOf(File) is { } now && now != _known;

    private static (long, DateTime)? StateOf(string file)
    {
        var info = new FileInfo(file);
        return info.Exists ? (info.Length, info.LastWriteTimeUtc) : null;
    }

    private static byte[] SumOf(Stream from) { using var sha = SHA256.Create(); return sha.ComputeHash(from); }

    // ── From the server ──

    /// <summary>The newest version, unless there is one here with own changes. Runs in the background.</summary>
    public static ServerDraft Fetch(ServerPlace place, string inside, Action<long, long> progress, CancellationToken cancel)
    {
        string real = inside;
        var now = place.Server.Do(f => Look(f, ref real), cancel);
        lock (All)
            if (All.FindLast(d => d.Place == place && d._inside == real) is { } known && System.IO.File.Exists(known.File) && (known.IsChanged || known._size == now.Size && known._modified == now.Modified && known._sum == null))
            {
                All.Remove(known);
                All.Add(known);
                return known;
            }

        MakeRoom(now.Size);
        long free = new DriveInfo(Path.GetPathRoot(ServerFolders.Opened)!).AvailableFreeSpace;
        if (now.Size > free) throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(now.Size), FileEntryItem.FormatBytes(free)));
        string folder = Path.Combine(ServerFolders.Opened, Guid.NewGuid().ToString("N").Substring(0, 12)), file = Path.Combine(folder, PhonePlace.SafeName(real.Substring(real.LastIndexOf('/') + 1)));
        Directory.CreateDirectory(folder);
        var draft = new ServerDraft(place, real, folder, file, new FileStream(folder + ".txt", FileMode.Create, FileAccess.ReadWrite, FileShare.Read));
        try
        {
            using (var to = new FileStream(SafeCopy.Long(file), FileMode.CreateNew, FileAccess.ReadWrite))
            {
                place.Server.Do(f =>
                {
                    to.SetLength(0);
                    f.Read(real, 0, now.Size, to, _ => progress(to.Length, now.Size), cancel);
                    return true;
                }, cancel);
                if (now.Modified == DateTime.MinValue) { to.Position = 0; draft._sum = SumOf(to); }
            }
            if (now.Modified > DateTime.MinValue) System.IO.File.SetLastWriteTime(SafeCopy.Long(file), now.Modified);
            draft.Remember(now);
        }
        catch { draft.Remove(); throw; }
        lock (All) All.Add(draft);
        return draft;
    }

    private static ServerEntry Look(IServerFiles files, ref string path)
    {
        var entry = files.Look(path) ?? throw new ServerException(ServerTrouble.Missing);
        if (entry.IsLink) entry = files.Look(path = files.RealPath(path)) ?? throw new ServerException(ServerTrouble.Missing);
        return entry;
    }

    private void Remember(ServerEntry there)
    {
        (_size, _modified, _known) = (there.Size, there.Modified, StateOf(File) ?? default);
        WriteNote();
    }

    private void WriteNote()
    {
        _note.SetLength(0);
        var to = new StreamWriter(_note);
        foreach (object line in new object[] { Address, Path.GetFileName(File), _size, _modified.Ticks, _known.Item1, _known.Item2.Ticks, _sum == null ? "" : Convert.ToBase64String(_sum) }) to.WriteLine(line);
        to.Flush();
    }

    private bool Remove()
    {
        _watcher?.Dispose();
        _quiet?.Stop();
        try
        {
            Directory.Delete(SafeCopy.Long(_folder), true);
            _note.Dispose();
            System.IO.File.Delete(_folder + ".txt");
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; } // still open in another program; the next start tries again
    }

    /// <summary>The oldest files that were only looked at go when all of them take too much.</summary>
    private static void MakeRoom(long size)
    {
        lock (All)
        {
            long all = size + All.Sum(d => d._size);
            foreach (var d in All.Take(Math.Max(0, All.Count - 3)).Where(d => d is { _watcher: null, IsEdited: false, IsChanged: false }).ToList())
            {
                if (all <= MostOfAll) return;
                if (d.Remove()) All.Remove(d);
                all -= d._size;
            }
        }
    }

    // ── Back to the server ──

    /// <summary>Sends the file as it is now. An <see cref="IOException"/> says why it did not go, and <see cref="OperationCanceledException"/> that the user gave up.</summary>
    public async Task SendAsync(Window owner)
    {
        while (_isSending) await Task.Delay(100);
        _isSending = true;
        // A folder of its own for each try: the one of the last try may just be deleted
        string sent = $"{_folder}.{Guid.NewGuid().ToString("N").Substring(0, 8)}.send", copy = Path.Combine(sent, Path.GetFileName(File));
        var job = new TransferJob { Title = T("Upload: {0}", Name) };
        job.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(TransferJob.IsPaused) && job.IsPaused) job.Cts.Cancel(); }; // the user has this file here and decides
        Task? copying = null;
        try
        {
            // Another program may go on writing meanwhile, and may keep the file open
            var state = StateOf(File) ?? throw new FileNotFoundException(T("It is no longer on this computer."));
            await Task.Run(() =>
            {
                Directory.CreateDirectory(sent);
                using (var from = new FileStream(SafeCopy.Long(File), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var to = new FileStream(SafeCopy.Long(copy), FileMode.Create)) from.CopyTo(to);
                System.IO.File.SetLastWriteTimeUtc(SafeCopy.Long(copy), state.Item2);
            });

            string target = _inside;
            bool isOther = await Task.Run(() => Place.Server.Do(WasChangedThere));
            if (isOther)
                switch (DialogsService.AskAboutChanged(owner, Name, Place.Title))
                {
                    case null: throw new OperationCanceledException();
                    case false:
                        string? name = DialogsService.PromptText(owner, T("Save as…"), T("Name:"), Name);
                        if (string.IsNullOrWhiteSpace(name) || name!.Contains("/")) throw new OperationCanceledException();
                        target = _inside.Substring(0, _inside.LastIndexOf('/') + 1) + name;
                        break;
                }

            bool isNew = target != _inside;
            string folder = target.LastIndexOf('/') is > 0 and var at ? target.Substring(0, at) : "/";
            var item = new FileEntryItem { Name = Path.GetFileName(copy), FullPath = copy, Modified = state.Item2.ToLocalTime() };
            copying = ServerCopy.RunAsync(job, null, Place.Server, new[] { item }, folder, false,
                (list, isRough) => isNew ? owner.Dispatcher.Invoke(() => ConflictWindow.Ask(owner, folder, list, isOnServer: true, isRough)) : DialogsService.ConflictResolution.Replace,
                old => owner.Dispatcher.Invoke(() => ServerPlace.MayWriteStraight(owner, Name, old)),
                new CopyWish { Names = new[] { target.Substring(target.LastIndexOf('/') + 1) } });
            await Ui.WaitAsync(owner, T("Save"), T("Saving on the server: {0}", Name), stop =>
            {
                using (stop.Register(job.Cts.Cancel)) copying.Wait();
                return "";
            });
            if (job.Cts.IsCancellationRequested && !job.IsPaused) throw new OperationCanceledException();
            if (job.Finished == 0 && (job.IsPaused || job.Errors.Count > 0)) throw new IOException(job.IsPaused ? job.LastProblem : string.Join("\n", job.Errors));
            if (job.Finished == 0) throw new OperationCanceledException();
            var now = await Task.Run(() => Place.Server.Do(f => Look(f, ref target)));
            _inside = target;
            if (now.Modified == DateTime.MinValue) { using var from = System.IO.File.OpenRead(copy); _sum = SumOf(from); } else _sum = null;
            (_size, _modified, _known) = (now.Size, now.Modified, state);
            WriteNote();
            Sent(this);
        }
        catch (ServerException ex) { throw new IOException(Place.Server.Say(ex), ex); }
        finally
        {
            _isSending = false;
            _ = (copying ?? Task.CompletedTask).ContinueWith(_ => { try { Directory.Delete(sent, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } });
        }
    }

    private bool WasChangedThere(IServerFiles files)
    {
        string path = _inside;
        if (files.Look(path) is not { } now) return false;
        if (now.IsLink) now = Look(files, ref path);
        if (now.Size != _size || now.Modified != _modified) return true;
        if (_sum == null) return false;
        using var content = new MemoryStream();
        files.Read(path, 0, now.Size, content, _ => { }, default);
        content.Position = 0;
        return !SumOf(content).SequenceEqual(_sum);
    }

    // ── Open in another program ──

    /// <summary>From now on every save in another program goes to the server.</summary>
    public void Watch()
    {
        if (_watcher != null) return;
        var screen = System.Windows.Application.Current.Dispatcher;
        _quiet = new DispatcherTimer(DispatcherPriority.Background, screen) { Interval = TimeSpan.FromMilliseconds(500) };
        _quiet.Tick += async (_, _) =>
        {
            _quiet.Stop();
            if (IsEdited || !IsChanged) return;
            if (_isSending) { _quiet.Start(); return; }
            await SendOrAskAsync(System.Windows.Application.Current.MainWindow);
            if (IsChanged && _isAgain) _quiet.Start();
        };
        // Many programs write a new file and give it the old name, so everything in the folder counts
        _watcher = new FileSystemWatcher(_folder) { NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.Size };
        void Later() => screen.BeginInvoke(new Action(() => { _isAgain = true; _quiet.Stop(); _quiet.Start(); }));
        _watcher.Changed += (_, _) => Later();
        _watcher.Created += (_, _) => Later();
        _watcher.Renamed += (_, _) => Later();
        _watcher.EnableRaisingEvents = true;
    }

    private bool _isAgain; // saved once more while it was being sent

    /// <summary>True when it is on the server.</summary>
    private async Task<bool> SendOrAskAsync(Window owner)
    {
        while (true)
        {
            _isAgain = false;
            try { await SendAsync(owner); return true; }
            catch (OperationCanceledException) { return false; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                if (!DialogsService.ShowConfirm(owner, T("Not saved on the server"), $"{Name}\n{ex.Message}\n\n{T("Your version stayed on the computer: {0}", File)}", yes: T("Try again"))) return false;
            }
        }
    }

    // ── The end and the next start ──

    /// <summary>Nothing stays here but own changes that are not on the server.</summary>
    public static void CloseAll()
    {
        lock (All)
        {
            foreach (var d in All) if (d.IsChanged) d._note.Dispose(); else if (!d.Remove()) d._note.Dispose();
            All.Clear();
        }
        ServerFolders.ClearOld();
        PastPlace.ClearLooked();
    }

    /// <summary>What a former run of the program has left. Files without own changes are deleted.</summary>
    public static List<(string Address, string Folder, string File, FileStream Note, string[] Lines)> Left()
    {
        var left = new List<(string, string, string, FileStream, string[])>();
        if (!Directory.Exists(ServerFolders.Opened)) return left;
        // Of a program that was ended while it was sending
        foreach (string sent in Directory.GetDirectories(ServerFolders.Opened, "*.send").Where(d => Directory.GetCreationTimeUtc(d) < DateTime.UtcNow.AddDays(-1)))
            try { Directory.Delete(sent, true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        foreach (string path in Directory.GetFiles(ServerFolders.Opened, "*.txt"))
        {
            FileStream? note = null;
            try
            {
                note = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
                string folder = path.Substring(0, path.Length - 4);
                var lines = new StreamReader(note).ReadToEnd().Split(new[] { "\r\n" }, StringSplitOptions.None);
                string file = lines.Length > 6 ? Path.Combine(folder, Path.GetFileName(lines[1])) : "";
                if (file.Length > 0 && ServerPlace.IsPath(lines[0]) && StateOf(file) is { } now && now != (long.Parse(lines[4]), new DateTime(long.Parse(lines[5]), DateTimeKind.Utc)))
                {
                    left.Add((lines[0], folder, file, note, lines));
                    continue;
                }
                if (Directory.Exists(folder)) Directory.Delete(folder, true);
                note.Dispose();
                System.IO.File.Delete(path);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or FormatException) { note?.Dispose(); } // another window of the program uses it
        }
        return left;
    }

    /// <summary>The file on the server stays as it is, and nobody asks about this one again.</summary>
    public static void Discard(string folder, FileStream note)
    {
        using (note) Directory.Delete(SafeCopy.Long(folder), true);
        System.IO.File.Delete(folder + ".txt");
    }

    /// <summary>Offers to send what was changed before the last end of the program and did not reach its server.</summary>
    public static async Task OfferLeftAsync(Window owner)
    {
        foreach (var (address, folder, file, note, lines) in await Task.Run(Left))
        {
            if (Places.Of(address) is not ServerPlace place) { note.Dispose(); continue; }
            string name = Path.GetFileName(file);
            DialogsService.Unsent way;
            do way = DialogsService.AskAboutUnsent(owner, name, place.Title);
            while (way == DialogsService.Unsent.Discard && !DialogsService.ShowConfirm(owner, T("Discard Changes?"), T("Your changes to “{0}” will be deleted from this computer. The file on the server stays as it is.", name) + "\n" + T("This cannot be undone."), isDanger: true, yes: T("Discard Changes"), enterCancels: true));
            switch (way)
            {
                case DialogsService.Unsent.Send:
                    var draft = new ServerDraft(place, place.Inside(address), folder, file, note)
                    {
                        _size = long.Parse(lines[2]), _modified = new DateTime(long.Parse(lines[3]), DateTimeKind.Local), _sum = lines[6].Length > 0 ? Convert.FromBase64String(lines[6]) : null,
                        _known = (long.Parse(lines[4]), new DateTime(long.Parse(lines[5]), DateTimeKind.Utc))
                    };
                    lock (All) All.Add(draft);
                    place.MayConnect();
                    await draft.SendOrAskAsync(owner);
                    break;
                case DialogsService.Unsent.Discard:
                    try { Discard(folder, note); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(owner, T("Discard Changes"), ex.Message); }
                    break;
                case DialogsService.Unsent.Show:
                    // The next start asks again, because nothing is decided yet
                    note.Dispose();
                    System.Diagnostics.Process.Start("explorer.exe", $"/select,\"{file}\"");
                    break;
                default: note.Dispose(); break;
            }
        }
    }
}
