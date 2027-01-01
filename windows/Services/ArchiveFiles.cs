using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using MarGibFiles.Archives;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>Reads an archive in the way of a server, and keeps what was taken out of it to be looked at.</summary>
internal sealed class ArchiveFiles : IServerFiles
{
    private readonly string[] _chain;
    private readonly ArchivePasswords _passwords;
    private readonly object _opening = new(), _taking = new();
    private volatile Lists? _lists;
    private volatile ArchiveLock _lock = ArchiveLock.ReadOnly;

    /// <summary>In which the old names are read, when the user has chosen it.</summary>
    private CultureInfo? _language;

    public ArchiveFiles(string[] chain, ArchivePasswords passwords) => (_chain, _passwords) = (chain, passwords);

    /// <summary>What was read, and the copies that were taken out. They go away when it is old and nobody reads it any more.</summary>
    internal sealed class Lists : IDisposable
    {
        public Archive Archive = null!;

        /// <summary>That of the outer archive, which has the file of this one among its copies.</summary>
        public Lists? Outer;

        /// <summary>The files lie here as in the archive, so parts of an inner one and pictures of a page find one another.</summary>
        public readonly string Cache = Path.Combine(Mine, Guid.NewGuid().ToString("N").Substring(0, 8));
        public readonly Dictionary<string, List<ArchiveEntry>> Folders = new(StringComparer.OrdinalIgnoreCase);
        public readonly Dictionary<string, ArchiveEntry> Entries = new(StringComparer.OrdinalIgnoreCase);
        public readonly Dictionary<string, long> Sizes = new(StringComparer.OrdinalIgnoreCase);
        public readonly HashSet<ArchiveEntry> Taken = new();

        private int _users = 1;
        private volatile bool _isOld;
        public bool IsOld => _isOld;

        public Lists Hold() { Interlocked.Increment(ref _users); return this; }

        /// <summary>Ends one use.</summary>
        public void Dispose()
        {
            if (Interlocked.Decrement(ref _users) > 0) return;
            Remove(Cache);
            Outer?.Dispose();
        }

        public void Retire() { _isOld = true; Dispose(); }
    }

    public Archive? Known => _lists?.Archive;

    /// <summary>Whether it can be changed, as it was when it was opened.</summary>
    public ArchiveLock Lock => _lock;
    public bool HasPassword => _passwords.HasAny;
    public string? Ask(string name, bool wasWrong) => ArchivePlace.AskUser(Path.GetFileName(_chain[_chain.Length - 1].Replace('/', '\\')), wasWrong);

    // ── The list ──

    /// <summary>Reads the list when it is not known yet, or when the file is another one now.</summary>
    public Archive Open(CancellationToken cancel = default, Action? beat = null) => Now(cancel, beat).Archive;

    /// <summary>The archive and its copies stay until the result is disposed, also when it is closed or changed in the meantime.</summary>
    public Lists Held(CancellationToken cancel = default, Action? beat = null) { lock (_opening) return Now(cancel, beat).Hold(); }

    private Lists Now(CancellationToken cancel = default, Action? beat = null)
    {
        lock (_opening)
        {
            if (_lists is { } known && !known.Archive.HasChanged && known.Outer is not { IsOld: true }) return known;
            Drop();
            string file = _chain[0];
            Lists? from = null;
            if (_chain.Length > 1)
            {
                var outer = ArchivePlace.Of("arc://" + string.Join(":", _chain.Take(_chain.Length - 1).Select(Uri.EscapeDataString)))!;
                (file, from) = outer.TakeInner(_chain[_chain.Length - 1], cancel);
            }
            try
            {
                var archive = Archive.Open(file, _passwords, Ask, (_, _) => beat?.Invoke(), cancel);
                if (_language != null && archive.HasOldNames) archive.ReadNamesAs(_language);
                _lock = _chain.Length > 1 || SafeCopy.IsFar(file) ? ArchiveLock.ReadOnly : archive.LookAtLock();
                return _lists = Listed(archive, from);
            }
            catch { from?.Dispose(); throw; }
        }
    }

    private void Drop()
    {
        var old = _lists;
        _lists = null;
        old?.Retire();
    }

    private static Lists Listed(Archive archive, Lists? outer)
    {
        var lists = new Lists { Archive = archive, Outer = outer };
        lists.Folders[""] = new();
        foreach (var e in archive.Entries.Where(e => e.IsFolder)) lists.Folders[e.Path] = new();
        foreach (var e in archive.Entries)
        {
            lists.Entries[e.Path] = e;
            lists.Folders[FolderOf(e.Path)].Add(e);
            if (e.Size > 0)
                for (string folder = FolderOf(e.Path); folder.Length > 0; folder = FolderOf(folder)) lists.Sizes[folder] = (lists.Sizes.TryGetValue(folder, out long size) ? size : 0) + e.Size;
        }
        return lists;
    }

    public void ReadNamesAs(CultureInfo language)
    {
        lock (_opening)
        {
            if (_lists is not { } known) return;
            known.Archive.ReadNamesAs(_language = language);
            var outer = known.Outer?.Hold();
            Drop();
            _lists = Listed(known.Archive, outer);
        }
    }

    private static string Bare(string path) => path.Trim('/');
    private static string FolderOf(string path) => path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "";

    public List<ArchiveEntry> In(string folder) => Now().Folders.TryGetValue(Bare(folder), out var list) ? list : throw new IOException(T("This folder is no longer in the archive."));
    public long SizeOfFolder(string path) => _lists is { } lists && lists.Sizes.TryGetValue(path, out long size) ? size : 0;

    /// <summary>What is at a path, without opening the archive.</summary>
    public ArchiveEntry? Find(string path) => _lists is { } lists && lists.Entries.TryGetValue(Bare(path), out var entry) ? entry : null;

    public static ServerEntry Shown(ArchiveEntry e) => new() { Name = e.Name, IsFolder = e.IsFolder, IsLink = e.Kind is EntryKind.Link or EntryKind.Special, Size = e.Size, Modified = e.Time ?? DateTime.MinValue };

    // ── Files that are looked at ──

    private static string Base => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "archives");

    /// <summary>Two windows of the program must not tidy up after one another.</summary>
    private static string Mine => Path.Combine(Base, Process.GetCurrentProcess().Id.ToString());

    /// <summary>The files in the cache, all taken out in one go, in the order of the paths.</summary>
    public List<(string? File, Exception? Why)> Bring(IReadOnlyList<string> paths, Action<long, long> progress, CancellationToken cancel)
    {
        using var lists = Held(cancel);
        return Bring(lists, paths, progress, cancel);
    }

    private List<(string? File, Exception? Why)> Bring(Lists lists, IReadOnlyList<string> paths, Action<long, long> progress, CancellationToken cancel)
    {
        var wanted = paths.Select(p => lists.Entries.TryGetValue(Bare(p), out var entry) ? entry : null).ToList();
        string PlaceOf(ArchiveEntry e) => Path.Combine(lists.Cache, e.Path.Replace('/', '\\'));
        lock (_taking)
        {
            var missing = wanted.OfType<ArchiveEntry>().Distinct().Where(e => e.HasContent && !(lists.Taken.Contains(e) && File.Exists(SafeCopy.Long(PlaceOf(e))))).ToList();
            var why = new Dictionary<string, Exception?>();
            if (missing.Count > 0)
            {
                var done = lists.Archive.Unpack(missing.ConvertAll(e => (e, e.Path)), lists.Cache, new UnpackHelp { Password = Ask, Clashes = all => { foreach (var c in all) c.Answer = ClashAnswer.Replace; return true; }, Progress = (now, all, _) => progress(now, all) }, cancel);
                if (done.EndedBy is OperationCanceledException) throw done.EndedBy;
                foreach (var e in done.Places.Keys)
                {
                    lists.Taken.Add(e);
                    // A change would be lost, and the program that shows it can say so
                    File.SetAttributes(SafeCopy.Long(PlaceOf(e)), FileAttributes.ReadOnly);
                }
                foreach (var (name, reason) in done.Skipped) why[name] = reason;
                foreach (var e in missing.Where(e => !done.Places.ContainsKey(e) && !why.ContainsKey(e.Path))) why[e.Path] = done.EndedBy;
            }
            return wanted.ConvertAll(e => e == null ? (null, new ServerException(ServerTrouble.Missing))
                : lists.Taken.Contains(e) ? (PlaceOf(e), (Exception?)null) : ((string?)null, (why.TryGetValue(e.Path, out var reason) ? reason : null) ?? new IOException(T("Skipped, because it is not a usual file: {0}", e.Name))));
        }
    }

    /// <summary>Writes a change into the archive, and reads its new list at once.</summary>
    /// <returns>What brings the old archive back.</returns>
    public string Change(ArchivePlan plan, List<(string, Exception?)> skipped, Action<long, long, string?> progress, CancellationToken cancel)
    {
        lock (_opening)
        {
            var archive = Now(cancel).Archive;
            string? password = plan.Add.Exists(i => !i.IsFolder) ? archive.PasswordOf(Ask, cancel) : null;
            string id;
            // Nobody may read it while it is replaced
            lock (_taking) id = archive.Change(plan, password, skipped, progress, cancel);
            try { Now(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException) { } // the panel tells it
            return id;
        }
    }

    /// <summary>The contents of files that are not too large, without a copy on the disk.</summary>
    /// <param name="got">Gets the path and the beginning of a buffer; false when it has enough.</param>
    public void Read(IReadOnlyList<string> paths, long most, Func<string, byte[], int, bool> got, CancellationToken cancel)
    {
        using var lists = Held(cancel);
        lists.Archive.Read(paths.Select(p => lists.Entries.TryGetValue(Bare(p), out var e) ? e : null).OfType<ArchiveEntry>(), most, Ask, (e, bytes, size) => got(e.Path, bytes, size), cancel);
    }

    /// <summary>An archive in this one, with all its parts, as a file of the disk that stays as long as the lists are held.</summary>
    public (string File, Lists Held) TakeInner(string path, CancellationToken cancel)
    {
        var (stem, way, _) = ArchiveFormat.Cut(path);
        var parts = way == ArchiveFormat.Way.None ? new List<string> { path } : In(FolderOf(path)).Where(e => ArchiveFormat.Cut(e.Path) is var other && other.Way == way && other.Stem.Equals(stem, StringComparison.OrdinalIgnoreCase)).Select(e => e.Path).ToList();
        if (parts.Count == 0) parts.Add(path);
        int at = Math.Max(0, parts.FindIndex(p => p.Equals(path, StringComparison.OrdinalIgnoreCase)));
        var lists = Held(cancel);
        try
        {
            var found = Bring(lists, parts, (_, _) => { }, cancel);
            return (found[at].File ?? throw found[at].Why!, lists);
        }
        catch { lists.Dispose(); throw; }
    }

    /// <summary>The archive is in no tab any more.</summary>
    public void Close()
    {
        Lists? old;
        lock (_opening) (old, _lists) = (_lists, null);
        // Undo must not find a version while the copies are being removed
        if (_chain.Length == 1) ArchiveVersions.Forget(_chain[0]);
        old?.Retire();
    }

    private static void Remove(string folder)
    {
        try
        {
            if (!Directory.Exists(folder)) return;
            foreach (string file in Directory.EnumerateFiles(SafeCopy.Long(folder), "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        ServerFolders.Remove(folder);
    }

    /// <summary>What this run of the program has left, and earlier ones that ended suddenly.</summary>
    public static void ClearAll(bool withMine)
    {
        if (!Directory.Exists(Base)) return;
        foreach (string folder in Directory.GetDirectories(Base))
            if (folder == Mine ? withMine : !int.TryParse(Path.GetFileName(folder), out int id) || !IsRunning(id)) Remove(folder);

        static bool IsRunning(int id)
        {
            try { using var other = Process.GetProcessById(id); return other.ProcessName == Process.GetCurrentProcess().ProcessName; }
            catch (ArgumentException) { return false; }
        }
    }

    // ── In the way of a server ──

    private static T Told<T>(Func<T> work)
    {
        try { return work(); }
        catch (ArchiveException ex) { throw new IOException(ArchivePlace.Say(ex), ex); }
    }

    public bool IsAlive => true;
    public string FullPath(string path, CancellationToken cancel = default) => "/" + Bare(path);
    public string RealPath(string path, CancellationToken cancel = default) => "/" + Bare(path);
    public string PlaceOf(string folder, CancellationToken cancel = default) => "/" + Bare(folder);
    public List<ServerEntry> List(string folder, CancellationToken cancel = default) => Told(() => In(folder).ConvertAll(Shown));
    public ServerEntry? Look(string path, CancellationToken cancel = default) => Told(() => { Now(cancel); return Find(path) is { } e ? Shown(e) : null; });
    public long SizeOf(string path) => Told(() => { Now(); return Find(path) is { IsFolder: false } e ? e.Size : -1; });
    public long FreeSpace(string folder) => -1;

    public void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel)
    {
        using var lists = Told(() => Held(cancel));
        string file = Told(() => Bring(lists, new[] { path }, (_, _) => { }, cancel)[0] is var (found, why) && found != null ? found : throw why!);
        using var source = new FileStream(SafeCopy.Long(file), FileMode.Open, FileAccess.Read, FileShare.Read);
        source.Position = from;
        var part = new byte[1 << 17];
        // Its size is not always known before
        for (long left = size > 0 ? size : long.MaxValue; left > 0;)
        {
            cancel.ThrowIfCancellationRequested();
            int count = source.Read(part, 0, (int)Math.Min(part.Length, left));
            if (count == 0) return;
            to.Write(part, 0, count);
            left -= count;
            got(count);
        }
    }

    /// <summary>The place itself decides when the archive is closed.</summary>
    public void Dispose() { }

    private static ServerException No() => new(ServerTrouble.Denied);
    public void NewFolder(string path) => throw No();
    public void Rename(string from, string to) => throw No();
    public void DeleteFile(string path) => throw No();
    public void DeleteFolder(string path) => throw No();
    public void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel) => throw No();
    public bool Replace(string from, string to) => throw No();
    public bool SetAbout(string path, int rights, DateTime modified) => throw No();
    public bool CopyInside(string from, string to, CancellationToken cancel) => throw No();
}
