using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Archives;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// The inside of an archive in a panel. It is read in the same way as a server, so looking, searching, sums and comparing need
/// nothing of their own. A path is "arc://", the path of the archive, those of archives inside it, and the folder.
/// </summary>
public sealed partial class ArchivePlace : ServerPlace
{
    /// <summary>Asks the user for a password. Called on other threads than that of the windows.</summary>
    public static AskPassword AskUser = (_, _) => null;

    private const string Scheme = "arc://";

    /// <summary>Archives in archives deeper than this are a trick to keep a program busy.</summary>
    private const int MostDeep = 4;

    /// <summary>What is larger is unpacked for the preview only when the user agrees.</summary>
    private const long LargeFile = 500L << 20;

    /// <summary>The preview beside the panel does not make this much work each time the cursor moves.</summary>
    private const long MuchBefore = 64L << 20;

    private readonly string[] _chain;
    private readonly ArchiveFiles _files;

    private ArchivePlace(string id, string[] chain, ArchiveFiles files)
        : base(id, new Server(new RemoteSite { Protocol = "SFTP", Name = NameIn(chain[chain.Length - 1]), Host = chain[0] }, null, _ => files)) => (_chain, _files, Key) = (chain, files, id);

    private static readonly Dictionary<string, ArchivePlace> Known = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>One list for the whole program: an archive in an archive often has the same password.</summary>
    private static readonly ArchivePasswords Passwords = new();

    public string Key { get; }

    /// <summary>The archive on the disk. For one inside another it is the outermost.</summary>
    public string File => _chain[0];
    public bool IsInside => _chain.Length > 1;

    /// <summary>What was opened; null as long as it was not.</summary>
    public Archive? Archive => _files.Known;

    // ── Paths ──

    private static string IdOf(IEnumerable<string> chain) => Scheme + string.Join(":", chain.Select(Uri.EscapeDataString));
    private static string NameIn(string path) => path.Substring(path.LastIndexOfAny(new[] { '\\', '/' }) + 1);
    private static string[]? ChainOf(string path)
    {
        if (!path.StartsWith(Scheme, StringComparison.Ordinal)) return null;
        var chain = path.Substring(Scheme.Length).Split('/')[0].Split(':').Select(Uri.UnescapeDataString).ToArray();
        // Only a whole path: another one would depend on where this program was started
        return chain[0].Length > 3 && (chain[0][1] == ':' && chain[0][2] == '\\' || chain[0].StartsWith(@"\\", StringComparison.Ordinal)) && chain.Skip(1).All(p => p.Length > 0) ? chain : null;
    }

    public static ArchivePlace? Of(string path)
    {
        if (ChainOf(path) is not { } chain) return null;
        string id = IdOf(chain);
        lock (Known) return Known.TryGetValue(id, out var place) ? place : Known[id] = new ArchivePlace(id, chain, new ArchiveFiles(chain, Passwords));
    }

    /// <summary>The path of an archive that lies on a disk, or in another archive.</summary>
    public static string PathOfFile(string file) => ChainOf(file) is { } outer ? IdOf(outer.Concat(new[] { Of(file)!.Inside(file).Trim('/') })) + "/" : IdOf(new[] { file }) + "/";

    /// <summary>As the user would write it: C:\Downloads\photos.zip\2024. Other paths stay as they are.</summary>
    public static string Shown(string path) => ChainOf(path) is { } chain ? (string.Join("\\", chain) + "\\" + Of(path)!.Inside(path).Trim('/')).TrimEnd('\\').Replace('/', '\\') : path;

    /// <summary>The place that somebody has typed as a path of a disk that goes on in an archive; null when there is none.</summary>
    public static async Task<string?> FindAsync(string typed)
    {
        var parts = typed.TrimEnd('\\').Split('\\');
        string? file = await Task.Run(() =>
        {
            for (int count = parts.Length; count > 1; count--)
            {
                string start = string.Join("\\", parts.Take(count));
                if (Directory.Exists(start)) return null;
                if (System.IO.File.Exists(start)) return ArchiveFormat.OpensAsFolder(start) ? start : null;
            }
            return null;
        });
        if (file == null) return null;
        string path = PathOfFile(file), rest = typed.TrimEnd('\\').Substring(file.Length).Trim('\\').Replace('\\', '/');
        while (rest.Length > 0)
        {
            var place = Of(path)!;
            var inner = (await place.OpenAsync(default)).Entries.FirstOrDefault(e => !e.IsFolder && (rest + "/").StartsWith(e.Path + "/", StringComparison.OrdinalIgnoreCase));
            if (inner == null) return place.PathOf(rest);
            path = PathOfFile(place.PathOf(inner.Path));
            rest = rest.Substring(inner.Path.Length).Trim('/');
        }
        return path;
    }

    public override IReadOnlyList<(string Name, string Path)> Parts(string path)
    {
        string root = Path.GetPathRoot(File) ?? "", at = root;
        var parts = new List<(string, string)> { (root.TrimEnd('\\'), root) };
        var names = File.Substring(root.Length).Split('\\');
        foreach (string name in names.Take(names.Length - 1)) parts.Add((name, at = Path.Combine(at, name)));
        for (int i = 0; i < _chain.Length; i++)
        {
            string id = IdOf(_chain.Take(i + 1)), folder = id;
            parts.Add((NameIn(_chain[i]), id + "/"));
            var inside = (i + 1 < _chain.Length ? _chain[i + 1] : Inside(path)).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (string name in i + 1 < _chain.Length ? inside.Take(inside.Length - 1) : inside) parts.Add((name, folder += "/" + name));
        }
        return parts;
    }

    /// <summary>How many of the parts lead to the archive itself.</summary>
    public int PartOfArchive => File.Substring((Path.GetPathRoot(File) ?? "").Length).Split('\\').Length + _chain.Skip(1).Sum(p => p.Split('/').Length);

    public override (string Path, string Select)? Above(string path)
    {
        if (Inside(path).Trim('/').Length > 0) return base.Above(path);
        if (!IsInside) return (Path.GetDirectoryName(File)!, Path.GetFileName(File));
        string outer = IdOf(_chain.Take(_chain.Length - 1)), file = _chain[_chain.Length - 1];
        return (outer + "/" + (file.LastIndexOf('/') is > 0 and var at ? file.Substring(0, at) : ""), NameIn(file));
    }

    // ── What it says about itself ──

    public override bool IsServer => false;
    public override string? Refusal => _files.Lock switch
    {
        ArchiveLock.Open => null,
        ArchiveLock.Signed => T("This archive is digitally signed. A change would break the signature."),
        _ => T("This archive can only be read. A ZIP on a disk of this computer can also be changed.")
    };
    public override string Title => NameIn(_chain[_chain.Length - 1]);

    /// <summary>"7Z", or "TAR.GZ" when a TAR was packed as a whole.</summary>
    public override string Badge
    {
        get
        {
            if (Archive is not { } archive) return Path.GetExtension(Title).TrimStart('.').ToUpperInvariant();
            string filter = archive.Filter switch { "gzip" => "GZ", "bzip2" => "BZ2", "xz" => "XZ", "zstd" => "ZST", "lzip" => "LZ", "lzma" => "LZMA", "compress" => "Z", _ => "" };
            return archive.Format == "raw" ? filter : archive.Format.ToUpperInvariant() + (filter.Length > 0 ? "." + filter : "");
        }
    }

    public override string Footer(string path) => (Refusal != null ? T("Read only") : "ZIP") + (Archive is { } archive ? " · " + T("Unpacked: {0}", FileEntryItem.FormatBytes(archive.Entries.Sum(e => Math.Max(0, e.Size)))) : "");

    public static string Say(ArchiveException ex) => ex.Trouble switch
    {
        ArchiveTrouble.NoArchive => T("This is not an archive that can be opened here."),
        ArchiveTrouble.NeedsPassword or ArchiveTrouble.WrongPassword => T("The password is not right."),
        ArchiveTrouble.Unsupported => ex.Detail.Length > 0 ? T("This way of compression is not supported: {0}", ex.Detail) : T("This way of compression is not supported."),
        ArchiveTrouble.Disk => T("The archive could not be read from the disk."),
        ArchiveTrouble.Memory => T("This archive needs more memory than an archive may take."),
        ArchiveTrouble.TooMany => T("There are too many files in this archive."),
        ArchiveTrouble.PartMissing => T("Part {0} is missing.", ex.Detail),
        ArchiveTrouble.CutZip => T("A ZIP archive cut into files .z01, .z02 cannot be opened. Join it first with the program that made it."),
        ArchiveTrouble.OldWindows => T("Archives can be opened in Windows 10 version 1803 and newer. This Windows is older."),
        ArchiveTrouble.NoReader when ex.Detail.Length > 0 => T("The part of the program that reads archives did not start: {0}", ex.Detail),
        ArchiveTrouble.NoReader => T("The part of the program that reads archives is missing. Install the program again."),
        ArchiveTrouble.NoSpace => ex.Detail.Split(' ') is { Length: 2 } sizes ? T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(long.Parse(sizes[0])), FileEntryItem.FormatBytes(long.Parse(sizes[1]))) : new Win32Exception(112).Message,
        ArchiveTrouble.NotMade => T("The archive could not be made.") + (ex.Detail.Length > 0 ? "\n" + ex.Detail : ""),
        ArchiveTrouble.NotWhole => T("The new archive could not be read back, so it was not kept."),
        ArchiveTrouble.ChangedMeanwhile => T("Another program has changed this file in the meantime, so nothing was written."),
        ArchiveTrouble.NoOldVersion => T("The program does not have the earlier version of this archive any more."),
        ArchiveTrouble.Taken => T("“{0}” already exists.", NameIn(ex.Detail)),
        _ => T("The archive is damaged.")
    };

    /// <summary>Goes to the problem log and comes back in the words of the user.</summary>
    private IOException Failed(Exception ex)
    {
        ProblemLog.Error("archive", ex, File);
        return new IOException(Say(ex), ex);
    }

    private static string Say(Exception ex) => ex is ArchiveException archive ? Say(archive) : ex.Message;

    internal (string File, ArchiveFiles.Lists Held) TakeInner(string path, CancellationToken cancel) => _files.TakeInner(path, cancel);

    // ── The list ──

    private Task<Archive> OpenAsync(CancellationToken cancel, Action? beat = null) => Task.Run(() => _files.Open(cancel, beat), cancel);

    public override async Task<(List<FileEntryItem> Items, string Message)> ListAsync(string path, Action<int> found, CancellationToken cancel)
    {
        var up = new List<FileEntryItem>();
        if (Above(path) is { } above) up.Add(new FileEntryItem { Name = "..", FullPath = above.Path, IsRemote = true, IsDirectory = true, IsParentEntry = true });
        try
        {
            if (_chain.Length > MostDeep) return (up, T("There are too many archives in one another."));
            var archive = await OpenAsync(cancel, () => found(0));
            string inside = "/" + Inside(path).Trim('/');
            bool marksLocked = archive.IsEncrypted && archive.Entries.Any(e => e.HasContent && !e.IsEncrypted);
            foreach (var e in await Task.Run(() => _files.In(inside), cancel))
            {
                var item = ItemOf(inside, ArchiveFiles.Shown(e));
                item.SizeBytes = e.IsFolder ? _files.SizeOfFolder(e.Path) : e.Size;
                if (marksLocked && e.IsEncrypted) item.AttributesText = "*";
                up.Add(item);
            }
            return (up, "");
        }
        catch (OperationCanceledException) { return (up, cancel.IsCancellationRequested ? "" : T("The archive is protected with a password. Refresh the panel to enter it.")); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return (up, Failed(ex).Message); }
    }

    /// <summary>The folder of the disk where the archive was, when it is not there any more.</summary>
    public override string? Instead(string path)
    {
        if (System.IO.File.Exists(File)) return null;
        string? now = Path.GetDirectoryName(File);
        while (now != null && !Directory.Exists(now)) now = Path.GetDirectoryName(now);
        return now;
    }

    /// <summary>Reads the names again in the way of another language.</summary>
    public void ReadNamesAs(CultureInfo language) => _files.ReadNamesAs(language);

    // ── Looking ──

    public override string? AskBeforeFetching(FileEntryItem item) => item.SizeBytes <= LargeFile ? null : T("“{0}” has {1}. Unpack it to look at it?", item.Name, item.SizeDisplay);

    /// <summary>Whether the preview beside the panel may show it while the cursor moves: without a question about a password and without much work.</summary>
    public bool IsQuick(FileEntryItem item) => _files.Find(Inside(item.FullPath)) is { } entry && (!entry.IsEncrypted || _files.HasPassword) && Archive!.Before(entry) <= MuchBefore;

    public override Task<List<(FileEntryItem Item, string? File, string? WhyNot)>> FetchAsync(IReadOnlyList<FileEntryItem> items, Action<long, long> progress, CancellationToken cancel) => Task.Run(() =>
    {
        try
        {
            var found = _files.Bring(items.Select(i => Inside(i.FullPath)).ToList(), progress, cancel);
            return items.Select((item, i) => (item, found[i].File, found[i].Why is { } why ? Say(why) : null)).ToList();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { string why = Failed(ex).Message; return items.Select(i => (i, (string?)null, (string?)why)).ToList(); }
    }, cancel);

    // ── Unpacking ──

    public override string? WhyNot(PlaceAction action, FileEntryItem? item = null) => action == PlaceAction.SearchText ? null : Refusal;

    /// <summary>Unpacks everything. It comes in a folder of its own, but not in two when the archive has one already.</summary>
    /// <returns>The job, and what the user should be led to.</returns>
    public async Task<(TransferJob? Job, string Name)> UnpackAllAsync(Window owner, string to)
    {
        var archive = await OpenAsync(default);
        if (archive.SingleFolder is { } single && !Directory.Exists(Path.Combine(to, single)) && !System.IO.File.Exists(Path.Combine(to, single))) return (await UnpackAsync(owner, new(), to), single);
        string folder = Path.Combine(to, ArchiveFormat.Stem(archive.SingleFolder ?? Title));
        if (Directory.Exists(folder) || System.IO.File.Exists(folder)) folder = TransferService.FreeName(folder);
        // The only folder in it gets the free name itself
        return (await UnpackAsync(owner, new(), folder, isInSingle: archive.SingleFolder != null), Path.GetFileName(folder));
    }

    /// <summary>The files and folders with their new paths, and only those that are wanted.</summary>
    private static List<(ArchiveEntry Entry, string Path)> Chosen(Archive archive, List<string> paths, CopyWish? wish)
    {
        var chosen = archive.Below(paths);
        if (wish?.Names is { } names)
            chosen = chosen.ConvertAll(c =>
            {
                // The first part of the new path is the chosen file or folder
                int end = c.Path.IndexOf('/'), at = paths.IndexOf(end < 0 ? c.Entry.Path : c.Entry.Path.Substring(0, c.Entry.Path.Length - c.Path.Length + end));
                return at < 0 ? c : (c.Entry, names[at] + (end < 0 ? "" : c.Path.Substring(end)));
            });
        return wish?.Only == null ? chosen : chosen.FindAll(c => !c.Entry.IsFolder && wish.Takes(NameIn(c.Entry.Path), c.Entry.Size, c.Entry.Time ?? DateTime.MinValue));
    }

    /// <param name="paths">Files and folders in the archive; none means all of them.</param>
    private async Task<TransferJob?> UnpackAsync(Window owner, List<string> paths, string to, bool isInSingle = false, CopyWish? wish = null, Taken? taken = null)
    {
        if (Places.Of(to) is { } place)
        {
            // A server gets the files from the disk: a packed one can only be read in one go
            string bench = Path.Combine(ServerFolders.Tools, Guid.NewGuid().ToString("N"));
            try
            {
                if (await UnpackAsync(owner, paths, bench, wish: wish, taken: taken) is not { IsFailed: false } first) return null;
                TransferService.Jobs.Remove(first);
                var made = await Task.Run(() => DirectoryReader.Read(bench).ConvertAll(e => new FileEntryItem { Name = e.Name, FullPath = Path.Combine(bench, e.Name), IsDirectory = e.IsDirectory }));
                if (made.Count == 0) return first;
                var sent = await place.SendAsync(owner, made, to, isMove: false, wish == null ? null : new CopyWish { Answer = wish.Answer });
                if (taken != null) taken.IsWhole &= sent is { IsFailed: false, Errors.Count: 0 } && sent.Finished == first.Finished;
                return sent;
            }
            finally { await Task.Run(() => ServerFolders.Remove(bench)); }
        }
        using var held = await Task.Run(() => _files.Held());
        var archive = held.Archive;
        var chosen = Chosen(archive, paths, wish);
        if (isInSingle) chosen = chosen.Where(c => c.Path.IndexOf('/') > 0).Select(c => (c.Entry, c.Path.Substring(c.Path.IndexOf('/') + 1))).ToList();
        if (archive.IsSuspicious(chosen.Select(c => c.Entry)) && !DialogsService.ShowConfirm(owner, Title,
            T("{0} come out of an archive of {1}. Archives that harm computers look like this. Unpack it?", FileEntryItem.FormatBytes(chosen.Sum(c => Math.Max(0, c.Entry.Size))), FileEntryItem.FormatBytes(archive.PackedSize)), isDanger: true, yes: T("Unpack"), enterCancels: true)) return null;

        var job = new TransferJob { Title = $"{T("Unpack")}: {(paths.Count == 1 ? NameIn(paths[0]) : Title)}", DetailText = T("Opening…"), SpeedText = "" };
        TransferService.Jobs.Insert(0, job);
        var clock = Stopwatch.StartNew();
        long told = -100;
        int files = chosen.Count(c => c.Entry.HasContent);
        var done = new Unpacked();
        var replaced = new List<string>();
        var help = new UnpackHelp
        {
            Password = _files.Ask, FreeName = path => TransferService.FreeName(path), Save = path => { if (SafeCopy.MoveToRecycleBin(path)) replaced.Add(path); },
            Clashes = list => wish?.Answer != null ? Decide(owner, to, list, wish.Answer) : owner.Dispatcher.Invoke(() => Decide(owner, to, list, null)),
            Progress = (now, all, file) =>
            {
                job.PauseEvent.Wait(job.Cts.Token);
                if (clock.ElapsedMilliseconds - told < 100) return;
                told = clock.ElapsedMilliseconds;
                job.Percent = Math.Min(100, now * 100.0 / Math.Max(1, all));
                job.SpeedText = $"{now / 1048576.0 / Math.Max(0.1, clock.Elapsed.TotalSeconds):0.0} MB/s";
                job.DetailText = $"{FileEntryItem.FormatBytes(now)} / {FileEntryItem.FormatBytes(all)} • {Path.GetFileName(file)}";
            }
        };
        using var doing = ProblemLog.Doing("archive");
        try { done = await Task.Run(() => archive.Unpack(chosen, to, help, job.Cts.Token)); }
        catch (OperationCanceledException) { TransferService.Jobs.Remove(job); return null; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { TransferService.Jobs.Remove(job); throw Failed(ex); }

        Record(job, done, replaced);
        if (paths.Count == 0 && archive.UnsafeNames.Count > 0) job.Errors.Add(T("Left out, because their names lead out of the archive: {0}", string.Join(", ", archive.UnsafeNames.Take(12)) + (archive.UnsafeNames.Count > 12 ? $", … +{archive.UnsafeNames.Count - 12}" : "")));
        foreach (var (name, why) in done.Skipped)
        {
            if (why != null) ProblemLog.Error("archive", why, PathOf(name), to);
            job.Errors.Add(why == null ? T("Skipped, because it is not a usual file: {0}", name) : $"{name}\n{Say(why)}");
        }
        if (done.EndedBy is { } end and not OperationCanceledException) job.Errors.Insert(0, Failed(end).Message);
        (job.Finished, job.IsFailed, job.IsDone) = (done.Files, done.EndedBy != null, done.EndedBy == null);
        if (job.IsDone) job.Percent = 100;
        if (taken != null)
        {
            taken.Files = chosen.Where(c => !c.Entry.IsFolder).Select(c => c.Entry.Path).ToList();
            taken.IsWhole = job.IsDone && done.Skipped.Count == 0 && chosen.TrueForAll(c => c.Entry.IsFolder || done.Places.ContainsKey(c.Entry));
        }
        int renamed = done.Places.Keys.Count(e => e.IsRenamed);
        job.DetailText = done.EndedBy is OperationCanceledException ? T("Cancelled") : $"{done.Files}/{files}" + (renamed > 0 ? " • " + T("Names changed for Windows: {0}", renamed) : "");
        return job;
    }

    /// <summary>One question about all files that are there already.</summary>
    private static bool Decide(Window owner, string to, IReadOnlyList<ArchiveClash> clashes, DialogsService.ConflictResolution? given)
    {
        string root = DirectoryReader.Slashed(to);
        var there = clashes.Select(c => (Clash: c, Old: new FileInfo(SafeCopy.Long(c.Target)))).ToList();
        var conflicts = there.ConvertAll(t => new Conflict(t.Clash.Target.Substring(root.Length), t.Clash.Target, t.Clash.Entry.Size, t.Old.Length, t.Clash.Entry.Time ?? DateTime.MinValue, t.Old.LastWriteTime));
        var answer = given ?? ConflictWindow.Ask(owner, to, conflicts);
        for (int i = 0; i < clashes.Count; i++)
            clashes[i].Answer = conflicts[i].Means(answer) switch { DialogsService.ConflictResolution.Replace => ClashAnswer.Replace, DialogsService.ConflictResolution.Skip => ClashAnswer.Skip, _ => ClashAnswer.KeepBoth };
        return answer != DialogsService.ConflictResolution.Cancel;
    }

    /// <summary>A new folder goes away as a whole. In one that was there before, only what came from the archive.</summary>
    private static void Record(TransferJob job, Unpacked done, List<string> replaced)
    {
        var action = new UndoAction { Title = job.Title };
        foreach (string path in replaced) action.Steps.Add(new UndoStep { Kind = UndoStepKind.Made, To = path, HasReplaced = true });
        string whole = "";
        foreach (string path in done.Made)
        {
            if (whole.Length > 0 && path.StartsWith(whole, StringComparison.OrdinalIgnoreCase)) continue;
            bool isFolder = Directory.Exists(SafeCopy.Long(path));
            if (isFolder) whole = path + "\\";
            action.Steps.Add(new UndoStep { Kind = UndoStepKind.Made, To = path, IsDirectory = isFolder });
        }
        HistoryService.Record(action);
        job.UndoId = action.Id;
    }

    /// <summary>Reads everything and compares the sums; null after "Cancel".</summary>
    public async Task<List<string>?> TestAsync()
    {
        var job = new TransferJob { Title = $"{T("Test Archive")}: {Title}", DetailText = Title, SpeedText = "" };
        TransferService.Jobs.Insert(0, job);
        try
        {
            var bad = await Task.Run(() =>
            {
                using var held = _files.Held(job.Cts.Token);
                return held.Archive.Test(_files.Ask, (now, all) =>
                {
                    job.PauseEvent.Wait(job.Cts.Token);
                    job.Percent = Math.Min(100, now * 100.0 / Math.Max(1, all));
                }, job.Cts.Token);
            });
            return bad.ConvertAll(b => $"{b.Name}\n{Say(b.Why)}");
        }
        catch (OperationCanceledException) { return null; }
        catch (ArchiveException ex) { throw Failed(ex); }
        finally { TransferService.Jobs.Remove(job); }
    }

    // ── The end ──

    /// <summary>What is not in any tab any more forgets its list, its files and, with the last one, the passwords.</summary>
    /// <param name="paths">All paths of all tabs, also those to which they can go back.</param>
    public static void Keep(IEnumerable<string> paths)
    {
        List<ArchivePlace> gone;
        lock (Known)
        {
            if (Known.Count == 0) return;
            // An inner archive needs the outer one
            var used = paths.Select(ChainOf).OfType<string[]>().ToList();
            gone = Known.Values.Where(p => !used.Exists(c => c.Length >= p._chain.Length && c.Take(p._chain.Length).SequenceEqual(p._chain, StringComparer.OrdinalIgnoreCase))).ToList();
            foreach (var place in gone) Known.Remove(place.Key);
            if (Known.Count == 0) Passwords.Clear();
        }
        if (gone.Count > 0) Task.Run(() => gone.ForEach(p => p._files.Close()));
    }
}
