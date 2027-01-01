using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Services;

namespace MarGibFiles.Archives;

/// <summary>Everything that one action changes in an archive. Paths are those of the entries.</summary>
public sealed class ArchivePlan
{
    /// <summary>With everything below them.</summary>
    public readonly HashSet<string> Remove = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The new path of each old one.</summary>
    public readonly Dictionary<string, string> Rename = new(StringComparer.OrdinalIgnoreCase);
    public readonly List<string> Folders = new();
    public List<PackItem> Add = new();
}

/// <summary>Whether an archive can be changed.</summary>
public enum ArchiveLock { Open, ReadOnly, Signed }

/// <summary>
/// Changes inside a ZIP. A new archive is written beside the old one: what stays is copied as it is, still packed. The old
/// one is not touched before the new one is complete and was read back.
/// </summary>
public sealed partial class Archive
{
    /// <summary>Asks only the end of the file.</summary>
    public ArchiveLock LookAtLock()
    {
        if (Format != "zip" || _parts.Count != 1 || Missing != null) return ArchiveLock.ReadOnly;
        try
        {
            using var file = Hold(File);
            var zip = new ZipFileParts(file);
            // The numbers of the entries have to be the same on both sides
            return zip.Parts.Count != _count ? ArchiveLock.ReadOnly : zip.IsSigned ? ArchiveLock.Signed : ArchiveLock.Open;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ArchiveLock.ReadOnly; }
    }

    /// <summary>Opened so that nobody can write into it, but its name can be given to another file.</summary>
    internal static FileStream Hold(string path) => new(DirectoryReader.LongPath(path), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);

    /// <summary>The password that opens the encrypted files, asked for when it is not known; null when there are none.</summary>
    public string? PasswordOf(AskPassword ask, CancellationToken cancel)
    {
        if (Entries.Where(e => e.IsEncrypted && e.HasContent).OrderBy(e => e.Size).FirstOrDefault() is not { } entry) return null;
        var keys = new ArchiveKeys(_passwords, ask);
        keys.Next(entry.Path);
        while (true)
        {
            using var reader = new ArchiveReader("read", _parts, keys.Current, new[] { entry.Source!.Value }, cancel);
            ArchiveException? why = null;
            try { while (reader.Next() is var kind && kind != 'Q') if (kind == 'Z') why = reader.Failure; }
            catch (ArchiveException ex) { why = ex; }
            if (why == null) { keys.Worked(); return keys.Current; }
            if (!why.IsAboutPassword) throw why;
            keys.Next(entry.Path);
        }
    }

    /// <summary>What becomes of the entries.</summary>
    private sealed class Fate
    {
        public readonly HashSet<int> Gone = new();
        public readonly Dictionary<int, string> Names = new();

        /// <summary>New ones, and those that have to be made again, because everything in them has gone.</summary>
        public readonly List<string> Folders = new();

        /// <summary>Folders that will have an entry of their own.</summary>
        public readonly HashSet<string> Known = new(StringComparer.OrdinalIgnoreCase);
    }

    private static IEnumerable<string> Above(string path)
    {
        while (path.LastIndexOf('/') is > 0 and var at) yield return path = path.Substring(0, at);
    }

    private static ArchiveException Taken(string path) => new(ArchiveTrouble.Taken, path);

    private Fate Decide(ArchivePlan plan)
    {
        // The nearest one counts
        string? IsIn(string path, ICollection<string> some) => some.Count == 0 ? null : some.Contains(path) ? path : Above(path).FirstOrDefault(some.Contains);
        bool IsRemoved(string path) => IsIn(path, plan.Remove) is { } gone && (IsIn(path, plan.Rename.Keys) is not { } moved || moved.Length < gone.Length);
        string? NewName(string path) => IsIn(path, plan.Rename.Keys) is { } from ? plan.Rename[from] + path.Substring(from.Length) : null;

        var fate = new Fate();
        // What will be there, and whether it is a folder
        var there = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        var emptied = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var found = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (number, path, isFolder) in Entries.Select(e => (e.Number, e.Path, e.IsFolder)).Concat(_again.Select(a => ((int?)a.Key, a.Value, true))))
        {
            found.Add(path);
            bool isGone = IsRemoved(path);
            string? name = NewName(path);
            if ((isGone || name != null) && Above(path).FirstOrDefault() is { } folder && !IsRemoved(folder) && NewName(folder) == null) emptied.Add(folder);
            // A folder that is known only from its files goes away with them
            if (number is not { } n) continue;
            if (isGone) { fate.Gone.Add(n); continue; }
            if (name != null) fate.Names[n] = name;
            there[name ?? path] = isFolder;
        }
        if (plan.Remove.Concat(plan.Rename.Keys).FirstOrDefault(p => !found.Contains(p)) is { } missing) throw new FileNotFoundException(new System.ComponentModel.Win32Exception(2).Message, missing);
        foreach (var pair in plan.Rename)
        {
            bool isItself = pair.Key.Equals(pair.Value, StringComparison.OrdinalIgnoreCase); // only the size of letters changes
            if (!isItself && (found.Contains(pair.Value) && !IsRemoved(pair.Value) && NewName(pair.Value) == null || (pair.Value + "/").StartsWith(pair.Key + "/", StringComparison.OrdinalIgnoreCase))) throw Taken(pair.Value);
        }
        if (plan.Rename.Values.Distinct(StringComparer.OrdinalIgnoreCase).Count() != plan.Rename.Count) throw Taken(plan.Rename.Values.First());

        // Folders that others stand in
        var folders = new HashSet<string>(there.Keys.SelectMany(Above), StringComparer.OrdinalIgnoreCase);
        fate.Folders.AddRange(emptied.Where(f => !folders.Contains(f) && !there.ContainsKey(f)));
        foreach (string folder in plan.Folders)
        {
            if (there.ContainsKey(folder) || folders.Contains(folder)) throw Taken(folder);
            fate.Folders.Add(folder);
        }
        folders.UnionWith(fate.Folders);
        // A file cannot take the place of a folder, nor stand in the way of one
        var replaced = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in plan.Add)
        {
            bool isKnown = there.TryGetValue(item.Name, out bool isFolder);
            if (isKnown ? isFolder != item.IsFolder : !item.IsFolder && folders.Contains(item.Name)) throw Taken(item.Name);
            if (Above(item.Name).FirstOrDefault(up => there.TryGetValue(up, out bool isOne) && !isOne) is { } file) throw Taken(file);
            if (!item.IsFolder) replaced.Add(item.Name);
        }
        if (replaced.Count > 0)
            foreach (var e in Entries.Where(e => e.Number != null && !e.IsFolder))
                if (replaced.Contains(fate.Names.TryGetValue(e.Number!.Value, out string? name) ? name : e.Path)) fate.Gone.Add(e.Number.Value);
        fate.Known.UnionWith(there.Where(t => t.Value).Select(t => t.Key).Concat(fate.Folders));
        return fate;
    }

    /// <summary>Writes the changed archive in the place of the old one. All of it is done or nothing.</summary>
    /// <param name="password">For new files.</param>
    /// <param name="skipped">Gets files that could not be read; they are taken out of the plan.</param>
    /// <returns>What brings the old archive back.</returns>
    public string Change(ArchivePlan plan, string? password, List<(string, Exception?)> skipped, Action<long, long, string?> progress, CancellationToken cancel)
    {
        const int longestName = 60_000;
        if (plan.Folders.Concat(plan.Rename.Values).Any(n => Encoding.UTF8.GetByteCount(n) > longestName)) throw new PathTooLongException(new System.ComponentModel.Win32Exception(206).Message);
        if (HasChanged) throw new ArchiveException(ArchiveTrouble.ChangedMeanwhile);
        string home = Path.GetDirectoryName(File)!, part = ArchiveVersions.PartIn(home), packed = ArchiveVersions.PartIn(home);
        var old = Hold(File);
        bool isKept = false;
        try
        {
            if ((System.IO.File.GetAttributes(DirectoryReader.LongPath(File)) & FileAttributes.ReadOnly) != 0) throw new UnauthorizedAccessException(new System.ComponentModel.Win32Exception(5).Message);
            Decide(plan); // a name that is taken is told before the work
            long added = plan.Add.Sum(i => i.Size), all = old.Length + 2 * added, done = 0;
            if (SafePath.FreeSpace(home) is >= 0 and var free && free < old.Length + added) throw new ArchiveException(ArchiveTrouble.NoSpace, $"{old.Length + added} {free}");
            // Whatever goes wrong with new files is known before the large archive is written
            if (plan.Add.Count > 0) ArchivePack.Make(plan.Add, packed, new PackWish { Password = password, Progress = (now, _, file) => progress(Math.Min(now, added) + (file == null ? added : 0), all, file) }, skipped, cancel);
            var fate = Decide(plan);
            var zip = new ZipFileParts(old);
            foreach (var e in Entries)
                if (e.Number is { } n && (n >= zip.Parts.Count || zip.Parts[n] is var it && (it.IsFolder != e.IsFolder || e.Crc != null && !e.IsEncrypted && (it.Crc != e.Crc || it.Size != e.Size)))) throw new ArchiveException(ArchiveTrouble.Damaged);
            using (var to = new FileStream(DirectoryReader.LongPath(part), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read, 1 << 16))
            {
                System.IO.File.SetAttributes(DirectoryReader.LongPath(part), FileAttributes.Hidden);
                var writer = new ZipFileParts.Writer(to, count => progress(2 * added + (done += count), all, File), cancel);
                writer.Copy(zip, (n, entry) => fate.Gone.Contains(n) ? null : fate.Names.TryGetValue(n, out string? name) ? entry.Renamed(name) : entry);
                foreach (string folder in fate.Folders) writer.Folder(folder, DateTime.Now);
                if (plan.Add.Count > 0)
                {
                    using var fresh = Hold(packed);
                    writer.Copy(new ZipFileParts(fresh), (_, entry) => entry.IsFolder && fate.Known.Contains(entry.Text!.TrimEnd('/')) ? null : entry);
                }
                writer.Finish(zip.Comment);
                to.Flush(flushToDisk: true);
            }
            ReadBack(part, cancel);
            cancel.ThrowIfCancellationRequested();
            string id = ArchiveVersions.Swap(File, old, part);
            isKept = true;
            return id;
        }
        catch (UnusualZipException) { throw new ArchiveException(ArchiveTrouble.Damaged); }
        finally
        {
            if (!isKept) old.Dispose();
            SafePath.TryDelete(part);
            SafePath.TryDelete(packed);
        }
    }

    /// <summary>The other program has to find the same in the new archive.</summary>
    private static void ReadBack(string part, CancellationToken cancel)
    {
        using var file = Hold(part);
        var made = new ZipFileParts(file).Parts;
        for (bool isAgain = false; ; isAgain = true)
        {
            using var reader = new ArchiveReader("list", new[] { part }, null, null, cancel);
            try
            {
                int count = 0;
                while (reader.Next() is var kind && kind != 'Q')
                {
                    if (kind != 'E') continue;
                    var header = reader.Header;
                    if (header.Number != count++ || header.Number >= made.Count) throw new ArchiveException(ArchiveTrouble.NotWhole);
                    var its = made[header.Number];
                    bool isSameName = its.Text is not { } a || Unicode(header.Name) is not { } b || PlainPath(a) == PlainPath(b);
                    if (!isSameName || its.IsFolder != (header.Kind == 1) || header.Kind == 0 && header.Size >= 0 && header.Size != its.Size) throw new ArchiveException(ArchiveTrouble.NotWhole);
                }
                if (count != made.Count) throw new ArchiveException(ArchiveTrouble.NotWhole);
                return;
            }
            catch (ArchiveException) when (reader.WasCut && !isAgain) { }
            catch (ArchiveException ex) when (ex.Trouble is not (ArchiveTrouble.NoReader or ArchiveTrouble.NotWhole)) { throw new ArchiveException(ArchiveTrouble.NotWhole, ex.Message); }
        }
    }
}

/// <summary>
/// Earlier versions of changed archives, for undo. Each is an open file without a name: it takes no second copy, nobody sees
/// it, and Windows frees its space when the archive is closed or the program ends, however that happens.
/// </summary>
public static class ArchiveVersions
{
    private const int Most = 10;
    private const long MostBytes = 1L << 30;

    private sealed class Version
    {
        public readonly string Id = Guid.NewGuid().ToString("N");
        public string Path = "";
        public FileStream File = null!;

        /// <summary>The file that has taken its place. When another one is there, a change of somebody else would be lost.</summary>
        public FileMark After;
    }

    private static readonly List<Version> All = new(); // the newest last

    internal static string PartIn(string folder) => Path.Combine(folder, Guid.NewGuid().ToString("N").Substring(0, 12) + ".mgpart");

    /// <summary>Gives the name of an archive to a new file, and keeps the old one, which is open.</summary>
    internal static string Swap(string path, FileStream old, string part)
    {
        if (SafePath.MarkOfFile(path) is not { } now || now != SafePath.MarkOf(old.SafeFileHandle)) throw new ArchiveException(ArchiveTrouble.ChangedMeanwhile);
        string aside = PartIn(Path.GetDirectoryName(path)!), long1 = DirectoryReader.LongPath(path), long2 = DirectoryReader.LongPath(part), long3 = DirectoryReader.LongPath(aside);
        File.SetAttributes(long2, File.GetAttributes(long1) | FileAttributes.Hidden);
        for (int turn = 1; ; turn++)
            try
            {
                // Rights, streams and the date of making go over to the new file
                File.Replace(long2, long1, long3, ignoreMetadataErrors: true);
                break;
            }
            catch (IOException)
            {
                if (!File.Exists(long1) && File.Exists(long3)) File.Move(long3, long1); // it had already been moved aside
                // A virus scanner looks at every new file for a moment
                if (turn == 10 || !File.Exists(long2)) throw;
                Thread.Sleep(100);
            }
        File.SetAttributes(long1, File.GetAttributes(long1) & ~FileAttributes.Hidden | File.GetAttributes(long3) & FileAttributes.Hidden);
        SafePath.TryDelete(aside); // it stays readable for this program
        var version = new Version { Path = path, File = old, After = SafePath.MarkOfFile(path) ?? default };
        lock (All)
        {
            All.Add(version);
            for (long all = 0; ;)
            {
                all = All.Sum(v => v.File.Length);
                if (All.Count == 1 || All.Count <= Most && all <= MostBytes) break;
                All[0].File.Dispose();
                All.RemoveAt(0);
            }
        }
        return version.Id;
    }

    /// <summary>Puts an earlier version back in its place.</summary>
    /// <returns>What brings back the one that was there.</returns>
    public static string GoBack(string id)
    {
        // The archive can be closed at the same time, and then its versions wait until this one is back
        lock (All) return Return(id);
    }

    private static string Return(string id)
    {
        var version = All.Find(v => v.Id == id) ?? throw new ArchiveException(ArchiveTrouble.NoOldVersion);
        string path = version.Path, home = Path.GetDirectoryName(path)!, part = PartIn(home);
        var now = Archive.Hold(path);
        bool isKept = false;
        try
        {
            if (SafePath.MarkOf(now.SafeFileHandle) != version.After) throw new ArchiveException(ArchiveTrouble.ChangedMeanwhile);
            if (SafePath.FreeSpace(home) is >= 0 and var free && free < version.File.Length) throw new ArchiveException(ArchiveTrouble.NoSpace, $"{version.File.Length} {free}");
            using (var to = new FileStream(DirectoryReader.LongPath(part), FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                version.File.Position = 0;
                version.File.CopyTo(to, 1 << 20);
                to.Flush(flushToDisk: true);
            }
            var before = SafePath.MarkOf(version.File.SafeFileHandle);
            File.SetLastWriteTimeUtc(DirectoryReader.LongPath(part), DateTime.FromFileTimeUtc(before.Written));
            All.Remove(version); // it gives its place to the one that is there now
            string back;
            try { back = Swap(path, now, part); }
            catch { All.Add(version); throw; }
            isKept = true;
            var after = SafePath.MarkOfFile(path) ?? default;
            // What was before that version finds its copy now
            foreach (var v in All.Where(v => v.After == before)) v.After = after;
            version.File.Dispose();
            return back;
        }
        finally
        {
            if (!isKept) now.Dispose();
            SafePath.TryDelete(part);
        }
    }

    /// <summary>The archive is closed.</summary>
    public static void Forget(string path)
    {
        lock (All)
        {
            foreach (var version in All.Where(v => v.Path.Equals(path, StringComparison.OrdinalIgnoreCase))) version.File.Dispose();
            All.RemoveAll(v => v.Path.Equals(path, StringComparison.OrdinalIgnoreCase));
        }
    }
}
