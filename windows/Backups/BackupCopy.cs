using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Backups;

/// <summary>One file that goes into one cloud, and what became of it.</summary>
public sealed class BackupTask
{
    public BackupTask(BackupRow row, int cloud) => (Row, Cloud) = (row, cloud);
    public readonly BackupRow Row;
    public readonly int Cloud;
    public BackupStop Stop;

    /// <summary>What Windows says about it.</summary>
    public string Said = "";
    public bool IsDone;
    public long Size => Row.Here?.Size ?? 0;
}

public sealed class BackupException : IOException
{
    public BackupException(BackupStop stop, string said = "") : base(said.Length > 0 ? said : stop.ToString()) => Stop = stop;
    public BackupStop Stop { get; }
}

/// <summary>
/// Copies files into the folders of clouds. A copy grows outside of the cloud and takes its place in one step, and the file that
/// was there before goes to the earlier versions, so whatever interrupts it, a whole file is always there.
/// </summary>
public sealed class BackupCopy
{
    public const string TimeFormat = "yyyy-MM-dd HH-mm-ss";
    private const string Swap = "swap|";

    private readonly Backup _backup;
    private readonly IReadOnlyList<WebBooks> _books;
    private readonly Encryption.Key? _key;
    private readonly CancellationToken _cancel;
    private readonly string _stamp = DateTime.Now.ToString(TimeFormat, CultureInfo.InvariantCulture);
    private readonly string _here;

    /// <summary>The names in the records, whatever their capital letters.</summary>
    private readonly List<Dictionary<string, string>> _known = new();

    /// <summary>Of each cloud: its disk, and whether something can grow on that disk outside of the cloud.</summary>
    private readonly (string Volume, bool IsHere)[] _disks;

    public BackupCopy(Backup backup, IReadOnlyList<WebBooks> books, Encryption.Key? key, CancellationToken cancel)
    {
        (_backup, _books, _key, _cancel) = (backup, books, key, cancel);
        _here = Path.Combine(backup.OwnMemory, "parts");
        Directory.CreateDirectory(_here);
        foreach (var book in books)
        {
            var known = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string name in book.AllSent.Keys) known[name] = name;
            _known.Add(known);
        }
        string own = BackupDisk.VolumeOf(_here);
        _disks = backup.Targets.Select(t => BackupDisk.VolumeOf(t.Path)).Select(v => (v, v.Length > 0 && v == own)).ToArray();
    }

    /// <summary>Gets the bytes that were written since the last call. May wait, to pause.</summary>
    public Action<long>? Moved;
    public Action<BackupTask>? Begun, Finished;

    /// <summary>After the file that is being copied nothing more begins.</summary>
    public volatile bool Ends;

    /// <summary>A file is just being written.</summary>
    public volatile bool IsWorking;

    /// <summary>How much of a disk has to stay free; checks change it.</summary>
    public static Func<long, long> Reserve = BackupDisk.ReserveOf;

    // ── What was interrupted ──

    /// <summary>Puts back what a former run has moved away without replacing it, and clears parts.</summary>
    public static void Repair(Backup backup, IReadOnlyList<WebBooks> books)
    {
        for (int i = 0; i < books.Count; i++)
        {
            // Without the cloud nothing can be said; the note stays
            if (!Directory.Exists(SafeCopy.Long(backup.Targets[i].Path))) continue;
            foreach (string note in books[i].TakeBegun())
                try
                {
                    if (!note.StartsWith(Swap, StringComparison.Ordinal)) { File.Delete(SafeCopy.Long(note)); continue; }
                    var parts = note.Split('|');
                    if (parts.Length == 3 && !File.Exists(SafeCopy.Long(parts[1])) && File.Exists(SafeCopy.Long(parts[2]))) BackupDisk.Move(parts[2], parts[1]);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { books[i].Begin(note); }
        }
        string here = Path.Combine(backup.OwnMemory, "parts");
        if (Directory.Exists(here)) foreach (string part in Directory.GetFiles(here)) TryDelete(part);
    }

    // ── Copying ──

    /// <summary>One file after another. A cloud that is full or that is not there any more does not stop the others.</summary>
    public void Run(IEnumerable<BackupTask> tasks)
    {
        // Nothing may go out readable by mistake
        if ((_key?.SaltText ?? "") != _backup.Salt) throw new InvalidOperationException("The key belongs to another copy.");
        var again = new List<BackupTask>();
        var stopped = new BackupStop[_books.Count];
        using var doing = Services.ProblemLog.Doing("cloud");
        foreach (bool isLast in new[] { false, true })
        {
            foreach (var task in isLast ? again.ToList() : tasks)
            {
                _cancel.ThrowIfCancellationRequested();
                if (Ends) throw new OperationCanceledException();
                if (stopped[task.Cloud] is var why and not BackupStop.None) { task.Stop = why; Finished?.Invoke(task); continue; }
                Begun?.Invoke(task);
                IsWorking = true;
                try { Copy(task); (task.IsDone, task.Stop, task.Said) = (true, BackupStop.None, ""); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException)
                {
                    (task.Stop, task.Said) = (StopOf(ex, task), ex.Message);
                    // Somebody may have saved it at this very moment
                    if (!isLast && task.Stop is (BackupStop.ChangedHere or BackupStop.Busy)) { again.Add(task); continue; }
                    Services.ProblemLog.Error("cloud", ex, task.Row.Path, _backup.Targets[task.Cloud].Path);
                    if (task.Stop is BackupStop.NoCloud) stopped[task.Cloud] = task.Stop;
                }
                finally { IsWorking = false; }
                Finished?.Invoke(task);
            }
        }
    }

    private BackupStop StopOf(Exception ex, BackupTask task)
    {
        const int sharing = 32, locked = 33, full = 112, fullHandle = 39, name = 123, tooLong = 206;
        if (ex is BackupException own) return own.Stop;
        if (!Directory.Exists(SafeCopy.Long(_backup.Targets[task.Cloud].Path))) return BackupStop.NoCloud;
        if (ex is UnauthorizedAccessException) return BackupStop.Denied;
        if (ex is FileNotFoundException or DirectoryNotFoundException) return BackupStop.Gone;
        if (ex is PathTooLongException) return BackupStop.BadName;
        return (ex.HResult & 0xFFFF) switch { sharing or locked => BackupStop.Busy, full or fullHandle => BackupStop.Full, 5 => BackupStop.Denied, name or tooLong => BackupStop.BadName, _ => BackupStop.Other };
    }

    private void Copy(BackupTask task)
    {
        var (row, target, books) = (task.Row, _backup.Targets[task.Cloud], _books[task.Cloud]);
        string from = _backup.PathHere(row.Path) ?? throw new BackupException(BackupStop.Gone), to = _backup.PathThere(target, row.Path);
        var file = new FileInfo(SafeCopy.Long(from));
        if (!file.Exists) throw new BackupException(BackupStop.Gone);
        if (new DirectoryEntry("", file.Attributes, 0, 0).IsCloudOnly) throw new BackupException(BackupStop.OnlyInCloud);
        var (size, time) = (file.Length, file.LastWriteTimeUtc);
        // The folder of a cloud that is not there is never made: its program would begin with an empty account
        if (!Directory.Exists(SafeCopy.Long(target.Path))) throw new BackupException(BackupStop.NoCloud);
        CheckThere(to, row.Cells[task.Cloud]?.There);
        long needed = _key == null ? size : Encryption.SizeOf(size);
        if (BackupDisk.SpaceOf(target.Path) is { } space && space.Free - needed < Reserve(space.Total)) throw new BackupException(BackupStop.Full);

        string folder = Path.GetDirectoryName(to)!;
        Directory.CreateDirectory(SafeCopy.Long(folder));
        string part = Path.Combine(_disks[task.Cloud].IsHere ? _here : folder, Guid.NewGuid().ToString("N").Substring(0, 12) + SafeCopy.PartSuffix);
        // The own folder is cleared at the next start anyway
        bool isNoted = !_disks[task.Cloud].IsHere;
        if (isNoted) books.Begin(part);
        try
        {
            string sum = Write(from, part, time);
            file.Refresh();
            if (!file.Exists || file.Length != size || file.LastWriteTimeUtc != time) throw new BackupException(BackupStop.ChangedHere);
            if (new FileInfo(SafeCopy.Long(part)).Length != needed) throw new BackupException(BackupStop.Other);
            CheckThere(to, row.Cells[task.Cloud]?.There);
            Put(part, to, row.Path, target, books);
            var now = new FileInfo(SafeCopy.Long(to));
            var there = new There(now.Length, now.LastWriteTimeUtc, now.LastWriteTimeUtc, 0);
            Note(task.Cloud, new Sent { PathHere = row.Path, PathThere = row.Path, Size = size, Time = time, Sum = sum, There = there, At = DateTime.UtcNow });
        }
        finally
        {
            TryDelete(part);
            if (isNoted && !File.Exists(SafeCopy.Long(part))) books.End(part);
        }
    }

    /// <summary>A note about a file that has got other capital letters takes the place of the former one.</summary>
    private void Note(int cloud, Sent sent)
    {
        string key = WebNames.KeyOf(sent.PathHere);
        if (_known[cloud].TryGetValue(key, out string other) && other != key) _books[cloud].Forget(other);
        _known[cloud][key] = key;
        _books[cloud].Remember(sent);
    }

    /// <summary>The file in the cloud has to be the one that the look has seen. Another one was put there since then.</summary>
    private static void CheckThere(string path, There? expected)
    {
        var file = new FileInfo(SafeCopy.Long(path));
        if (file.Exists != expected.HasValue || expected is { } e && (file.Length != e.Size || !BackupLook.IsNear(file.LastWriteTimeUtc, e.Time))) throw new BackupException(BackupStop.ChangedThere);
    }

    private string Write(string from, string part, DateTime time)
    {
        string sum;
        using (var sha = SHA256.Create())
        {
            using (var read = new FileStream(SafeCopy.Long(from), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, FileOptions.SequentialScan))
            using (var counted = new CryptoStream(read, sha, CryptoStreamMode.Read))
            using (var write = new FileStream(SafeCopy.Long(part), FileMode.CreateNew, FileAccess.Write, FileShare.Read, 1 << 16))
            {
                var stream = new Counting(write, n => { _cancel.ThrowIfCancellationRequested(); Moved?.Invoke(n); });
                string end = "";
                if (_key != null) end = ":" + WebCompare.Hex(Encryption.Encrypt(counted, stream, _key)); else counted.CopyTo(stream, 1 << 16);
                write.Flush(flushToDisk: true);
                sum = WebCompare.Hex(sha.Hash) + end;
            }
        }
        File.SetLastWriteTimeUtc(SafeCopy.Long(part), time);
        return sum;
    }

    /// <summary>Gives the finished file its place.</summary>
    private void Put(string part, string to, string shown, BackupTarget target, WebBooks books)
    {
        if (!File.Exists(SafeCopy.Long(to))) { BackupDisk.Move(part, to); return; }
        string earlier = EarlierPlace(target, shown);
        if (BackupDisk.Link(to, earlier))
        {
            try { BackupDisk.Replace(to, part); }
            catch { TryDelete(earlier); throw; }
            return;
        }
        // For a moment there is no file at the old place, so a note tells how to bring it back
        string note = Swap + to + "|" + earlier;
        books.Begin(note);
        BackupDisk.Move(to, earlier);
        try { BackupDisk.Move(part, to); }
        catch { BackupDisk.Move(earlier, to); books.End(note); throw; }
        books.End(note);
    }

    private string EarlierPlace(BackupTarget target, string shown)
    {
        string path = Path.Combine(_backup.EarlierOf(target), _stamp, shown.Replace('/', '\\')) + (_backup.IsEncrypted ? Encryption.Extension : "");
        Directory.CreateDirectory(SafeCopy.Long(Path.GetDirectoryName(path)!));
        for (int n = 2; File.Exists(SafeCopy.Long(path)); n++) path = Path.Combine(Path.GetDirectoryName(path)!, $"{Path.GetFileNameWithoutExtension(path)} ({n}){Path.GetExtension(path)}");
        return path;
    }

    // ── What is not here any more ──

    /// <summary>Moves copies of files that were deleted here to the earlier versions. Only when the user wants it.</summary>
    public void Retire(IEnumerable<BackupTask> tasks)
    {
        foreach (var task in tasks)
        {
            _cancel.ThrowIfCancellationRequested();
            var target = _backup.Targets[task.Cloud];
            string there = _backup.PathThere(target, task.Row.Path);
            try
            {
                CheckThere(there, task.Row.Cells[task.Cloud]?.There);
                if (_backup.PathHere(task.Row.Path) is { } here && File.Exists(SafeCopy.Long(here))) throw new BackupException(BackupStop.ChangedHere);
                BackupDisk.Move(there, EarlierPlace(target, task.Row.Path));
                if (_known[task.Cloud].TryGetValue(WebNames.KeyOf(task.Row.Path), out string known)) _books[task.Cloud].Forget(known);
                RemoveEmpty(Path.GetDirectoryName(there)!, _backup.BaseOf(target));
                task.IsDone = true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { (task.Stop, task.Said) = (StopOf(ex, task), ex.Message); }
            Finished?.Invoke(task);
        }
    }

    private static void RemoveEmpty(string folder, string top)
    {
        try
        {
            for (; folder.Length > top.Length && !Directory.EnumerateFileSystemEntries(SafeCopy.Long(folder)).Any(); folder = Path.GetDirectoryName(folder)!) Directory.Delete(SafeCopy.Long(folder));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The user wants it as it is, so it is not asked about again until one of the two files changes.</summary>
    public void Leave(BackupRow row)
    {
        for (int i = 0; i < _books.Count; i++)
            if (row.Cells[i] is { NeedsDecision: true } cell)
                Note(i, new Sent { PathHere = row.Path, PathThere = row.Path, Size = row.Here?.Size ?? -1, Time = row.Here?.Time ?? DateTime.MinValue, There = cell.There ?? new There(-1, DateTime.MinValue, DateTime.MinValue, 0), At = DateTime.UtcNow, IsBack = true });
    }

    /// <summary>The user has emptied the folder in the cloud and wants a new copy there.</summary>
    public static void Forget(WebBooks books) { foreach (string key in books.AllSent.Keys) books.Forget(key); }

    private static void TryDelete(string path)
    {
        try { File.Delete(SafeCopy.Long(path)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    private sealed class Counting : Stream
    {
        private readonly Stream _to;
        private readonly Action<long> _count;
        public Counting(Stream to, Action<long> count) => (_to, _count) = (to, count);
        public override void Write(byte[] buffer, int offset, int count) { _to.Write(buffer, offset, count); _count(count); }
        public override void Flush() => _to.Flush();
        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => _to.Length;
        public override long Position { get => _to.Position; set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }
}
