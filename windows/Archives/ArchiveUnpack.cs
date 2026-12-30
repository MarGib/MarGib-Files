using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using MarGibFiles.Services;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Archives;

public enum ClashAnswer { KeepBoth, Replace, Skip }

/// <summary>A file that is on the disk already.</summary>
public sealed class ArchiveClash
{
    public ArchiveEntry Entry = null!;
    public string Target = "";
    public ClashAnswer Answer;
}

/// <summary>What the rest of the program does while an archive is unpacked.</summary>
public sealed class UnpackHelp
{
    public AskPassword Password = (_, _) => null;

    /// <summary>Gives every file that is there already an answer, once and before anything is written. False ends the work.</summary>
    public Func<IReadOnlyList<ArchiveClash>, bool> Clashes = _ => true;

    /// <summary>A name that is free, beside the one that is taken.</summary>
    public Func<string, string> FreeName = path => path;

    /// <summary>Puts a file into the Recycle Bin before it is replaced.</summary>
    public Action<string> Save = _ => { };

    /// <summary>Bytes done and all of them, and the file that is written now.</summary>
    public Action<long, long, string> Progress = (_, _, _) => { };
}

/// <summary>What came out of unpacking.</summary>
public sealed class Unpacked
{
    public int Files;

    /// <summary>Files and folders that were not there before, the outer ones first; removing them undoes the unpacking.</summary>
    public readonly List<string> Made = new();

    /// <summary>What was left out, with the reason; null for a link or a device, which are never made.</summary>
    public readonly List<(string Name, Exception? Why)> Skipped = new();

    /// <summary>Where every entry really is now.</summary>
    public readonly Dictionary<ArchiveEntry, string> Places = new();

    /// <summary>Why it stopped before the end, as after Cancel or on a full disk. The files listed here are complete.</summary>
    public Exception? EndedBy;
}

/// <summary>
/// Writing files from an archive. Everything in it comes from a stranger, so every file is made anew in a folder that is
/// reached without links, grows under a temporary name, and gets its own only when it is complete and right.
/// </summary>
public sealed partial class Archive
{
    /// <summary>What stays free on the disk when an archive does not tell how big its files are.</summary>
    private const long Reserve = 1L << 30, LookEvery = 64L << 20;

    /// <summary>More than this, packed 200 times smaller, is hardly ever honest.</summary>
    private const long Huge = 10_000_000_000, HugeRatio = 200;

    /// <summary>The entries at these paths with everything below them, each with the path that it gets in the target folder. Without paths all of them.</summary>
    public List<(ArchiveEntry Entry, string Path)> Below(ICollection<string> paths)
    {
        var chosen = new HashSet<string>(paths, StringComparer.OrdinalIgnoreCase);
        var found = new List<(ArchiveEntry, string)>();
        foreach (var e in Entries)
        {
            if (chosen.Count == 0) { found.Add((e, e.Path)); continue; }
            for (string path = e.Path; path.Length > 0; path = path.LastIndexOf('/') is > 0 and var at ? path.Substring(0, at) : "")
                if (chosen.Contains(path)) { found.Add((e, e.Path.Substring(path.LastIndexOf('/') + 1))); break; }
        }
        return found;
    }

    private static long SizeOf(IEnumerable<ArchiveEntry> entries) => (long)Math.Min(entries.Sum(e => (decimal)Math.Max(0, e.Size)), long.MaxValue);

    /// <summary>So much comes out of so little that the user should be asked first.</summary>
    public bool IsSuspicious(IEnumerable<ArchiveEntry> entries) => SizeOf(entries) is > Huge and var size && size / Math.Max(1, PackedSize) > HugeRatio;

    private sealed class Target
    {
        public ArchiveEntry Entry = null!;
        public string Path = "";
        public bool Replaces;
    }

    /// <summary>Unpacks the given entries to their paths in a folder, all in one go.</summary>
    /// <exception cref="ArchiveException">Nothing was written, for example because there is not enough space.</exception>
    public Unpacked Unpack(IReadOnlyList<(ArchiveEntry Entry, string Path)> entries, string folder, UnpackHelp help, CancellationToken cancel)
    {
        var result = new Unpacked();
        folder = Path.GetFullPath(folder).TrimEnd('\\');
        string PlaceOf(string path) => folder + "\\" + path.Replace('/', '\\');
        var folders = entries.Where(e => e.Entry.IsFolder).Select(e => (e.Entry, Path: PlaceOf(e.Path))).ToList();
        var files = new SortedDictionary<int, List<Target>>();
        foreach (var (e, path) in entries.Where(e => !e.Entry.IsFolder))
            if (!e.HasContent) result.Skipped.Add((e.Path, null));
            else
            {
                if (!files.TryGetValue(e.Source!.Value, out var targets)) files[e.Source.Value] = targets = new();
                targets.Add(new Target { Entry = e, Path = PlaceOf(path) });
            }
        if (Directory.Exists(DirectoryReader.LongPath(folder)))
        {
            var clashes = files.Values.SelectMany(t => t).Where(t => System.IO.File.Exists(DirectoryReader.LongPath(t.Path))).ToDictionary(t => t, t => new ArchiveClash { Entry = t.Entry, Target = t.Path });
            if (clashes.Count > 0 && !help.Clashes(clashes.Values.ToList())) throw new OperationCanceledException();
            foreach (var pair in clashes) pair.Key.Replaces = pair.Value.Answer == ClashAnswer.Replace;
            foreach (int number in files.Keys.ToList())
                if (files[number].RemoveAll(t => clashes.TryGetValue(t, out var c) && c.Answer == ClashAnswer.Skip) > 0 && files[number].Count == 0) files.Remove(number);
        }
        var written = files.Values.SelectMany(t => t).Select(t => t.Entry).ToList();
        long needed = SizeOf(written);
        string there = folder;
        while (!Directory.Exists(DirectoryReader.LongPath(there)) && Path.GetDirectoryName(there) is { } up) there = up;
        if (SafePath.FreeSpace(there) is >= 0 and var free && free < needed) throw new ArchiveException(ArchiveTrouble.NoSpace, $"{needed} {free}");

        var work = new Work(this, folder, help, result, needed, written.All(e => e.Size >= 0), cancel);
        try
        {
            work.MakeFolder(folder);
            foreach (var (e, path) in folders)
            {
                cancel.ThrowIfCancellationRequested();
                try { work.MakeFolder(path); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { result.Skipped.Add((e.Path, ex)); }
            }
            work.Files(files);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException) { result.EndedBy = ex; }
        // After "Cancel" at the question about a password only empty folders would stay
        if (result.EndedBy != null && result.Files == 0)
        {
            foreach (string path in Enumerable.Reverse(result.Made)) try { Directory.Delete(DirectoryReader.LongPath(path)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            result.Made.RemoveAll(path => !Directory.Exists(DirectoryReader.LongPath(path)));
        }
        // Folders get their dates when nothing changes in them any more
        var made = new HashSet<string>(result.Made, StringComparer.OrdinalIgnoreCase);
        foreach (var (e, path) in folders.Where(f => f.Entry.Time != null && made.Contains(f.Path)))
            try { Directory.SetLastWriteTime(DirectoryReader.LongPath(path), e.Time!.Value); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        return result;
    }

    private sealed class Work
    {
        private readonly Archive _archive;
        private readonly string _root;
        private readonly UnpackHelp _help;
        private readonly Unpacked _result;
        private readonly CancellationToken _cancel;
        private readonly byte[]? _mark;

        /// <summary>Without all sizes it is the part of the archive that was read that is counted.</summary>
        private readonly bool _isKnown;
        private readonly long _all;
        private long _done, _untilLook = LookEvery;

        /// <summary>Files of two folders of the archive can come to one place, and then none of them replaces the other.</summary>
        private readonly HashSet<string> _written = new(StringComparer.OrdinalIgnoreCase);

        /// <summary>Folders that are no links.</summary>
        private readonly HashSet<string> _safe = new(StringComparer.OrdinalIgnoreCase);

        public Work(Archive archive, string root, UnpackHelp help, Unpacked result, long all, bool isKnown, CancellationToken cancel) =>
            (_archive, _root, _help, _result, _all, _isKnown, _cancel, _mark) = (archive, root, help, result, all, isKnown, cancel, SafePath.MarkOf(archive.File));

        public void MakeFolder(string path)
        {
            if (_safe.Contains(path)) return;
            bool isInside = path.Length > _root.Length;
            if (isInside) MakeFolder(Path.GetDirectoryName(path)!);
            var info = new DirectoryInfo(DirectoryReader.LongPath(path));
            if (!info.Exists)
            {
                if (!isInside && Path.GetDirectoryName(path) is { } up && !Directory.Exists(DirectoryReader.LongPath(up))) MakeOuter(up);
                Directory.CreateDirectory(DirectoryReader.LongPath(path));
                _result.Made.Add(path);
            }
            // The folder itself may be a link: it is the one that the user has chosen. One inside could lead anywhere
            else if (isInside && (info.Attributes & FileAttributes.ReparsePoint) != 0 && SafePath.IsLink(path)) throw new IOException(new Win32Exception(4390).Message);
            _safe.Add(path);
        }

        private void MakeOuter(string path)
        {
            if (Path.GetDirectoryName(path) is { } up && !Directory.Exists(DirectoryReader.LongPath(up))) MakeOuter(up);
            Directory.CreateDirectory(DirectoryReader.LongPath(path));
            _result.Made.Add(path);
        }

        public void Files(SortedDictionary<int, List<Target>> files)
        {
            var numbers = new List<int>(files.Keys);
            int at = 0, failedAt = -1, cutAt = -1;
            var keys = new ArchiveKeys(_archive._passwords, _help.Password);
            if (files.Values.SelectMany(t => t).FirstOrDefault(t => t.Entry.IsEncrypted) is { } locked) keys.Next(locked.Entry.Path);
            // Every turn begins with a file that needs another password, or with the one at which the reader ended all at once
            while (at < numbers.Count)
            {
                using var reader = new ArchiveReader("read", _archive._parts, keys.Current, numbers.Skip(at), _cancel);
                string asked = Path.GetFileName(_archive.File);
                try
                {
                    while (reader.Next() is var kind && kind != 'Q')
                    {
                        if (kind == 'P') Progress(reader, "");
                        if (kind != 'E' || reader.Header.Kind != 0) continue;
                        if (at >= numbers.Count || reader.Header.Number != numbers[at]) throw new ArchiveException(ArchiveTrouble.Damaged);
                        var targets = files[numbers[at]];
                        var first = targets[0];
                        try
                        {
                            Write(reader, first);
                            if (first.Entry.IsEncrypted) keys.Worked();
                            foreach (var other in targets.Skip(1)) Copy(_result.Places[first.Entry], other);
                        }
                        catch (ArchiveException ex) when (ex.IsAboutPassword)
                        {
                            if (failedAt != numbers[at]) keys.Renew();
                            (failedAt, asked) = (numbers[at], first.Entry.Path);
                            throw;
                        }
                        // One file cannot be had, but the rest of the archive may still go well
                        catch (OneFileException ex) { _result.Skipped.AddRange(targets.Where(t => !_result.Places.ContainsKey(t.Entry)).Select(t => (t.Entry.Path, (Exception?)ex.InnerException))); }
                        at++;
                    }
                    if (at < numbers.Count) throw new ArchiveException(ArchiveTrouble.Damaged);
                }
                catch (ArchiveException ex) when (ex.IsAboutPassword) { keys.Next(asked); }
                catch (ArchiveException) when (reader.WasCut && cutAt != at) { cutAt = at; }
                catch (ArchiveException ex)
                {
                    // Nothing more can be read, but what is there stays
                    _result.Skipped.AddRange(numbers.Skip(at).SelectMany(n => files[n]).Select(t => (t.Entry.Path, (Exception?)ex)));
                    return;
                }
            }
        }

        private void Progress(ArchiveReader reader, string file) { if (!_isKnown) _help.Progress(reader.Progress.Done, reader.Progress.All, file); }

        /// <summary>An error that concerns one file only.</summary>
        private sealed class OneFileException : Exception { public OneFileException(Exception why) : base(why.Message, why) { } }

        /// <summary>Writes the content that comes next from the reader. A full disk or a lost one ends everything.</summary>
        private void Write(ArchiveReader reader, Target target)
        {
            var entry = target.Entry;
            string part = "";
            FileStream? file = null;
            Exception? failure = null;
            long size = 0;
            try
            {
                try
                {
                    MakeFolder(Path.GetDirectoryName(target.Path)!);
                    part = PartIn(target.Path);
                    file = new FileStream(DirectoryReader.LongPath(part), FileMode.CreateNew, FileAccess.Write, FileShare.None, 1);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && !IsFinal(ex)) { failure = ex; }
                char kind;
                while ((kind = reader.Next()) != 'Z')
                {
                    if (kind == 'P') Progress(reader, target.Path);
                    else if (kind != 'D') throw new ArchiveException(ArchiveTrouble.Damaged);
                    else if (failure == null)
                    {
                        size += reader.Size;
                        if (entry.Kind == EntryKind.File && entry.Size >= 0 && size > entry.Size) { failure = new ArchiveException(ArchiveTrouble.Damaged); continue; }
                        file!.Write(reader.Body, 0, reader.Size);
                        Written(reader.Size, target.Path);
                    }
                }
                failure ??= reader.Failure ?? (entry.Kind == EntryKind.File && entry.Size >= 0 && size != entry.Size ? new ArchiveException(ArchiveTrouble.Damaged) : null);
                file?.Dispose();
                if (failure is ArchiveException { IsAboutPassword: true })
                {
                    _done -= size; // it comes again
                    throw failure;
                }
                if (failure != null) throw new OneFileException(failure);
                Name(part, target);
                part = "";
            }
            catch (ArchiveException) when (reader.WasCut) { _done -= size; throw; }
            finally
            {
                file?.Dispose();
                if (part.Length > 0) SafePath.TryDelete(part);
            }
        }

        private static bool IsFinal(Exception ex) => (ex.HResult & 0xFFFF) is 19 or 21 or 39 or 55 or 59 or 64 or 112 or 1112 or 1167; // protected, not ready, full, gone

        private static string PartIn(string target) => Path.Combine(Path.GetDirectoryName(target)!, Guid.NewGuid().ToString("N").Substring(0, 12) + PartSuffix);
        private const string PartSuffix = ".mgpart";

        private void Written(int bytes, string file)
        {
            _done += bytes;
            if (_isKnown) _help.Progress(Math.Min(_done, _all), _all, file);
            if ((_untilLook -= bytes) > 0) return;
            _untilLook = LookEvery;
            if (SafePath.FreeSpace(_root) is >= 0 and < Reserve and var free) throw new IOException(new Win32Exception(112).Message, unchecked((int)0x80070070));
        }

        /// <summary>Another name of a file that was just unpacked. It becomes a file of its own: changing one must not change the other.</summary>
        private void Copy(string from, Target target)
        {
            string part = "";
            try
            {
                MakeFolder(Path.GetDirectoryName(target.Path)!);
                part = PartIn(target.Path);
                System.IO.File.Copy(DirectoryReader.LongPath(from), DirectoryReader.LongPath(part), overwrite: false);
                Name(part, target);
                part = "";
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && !IsFinal(ex)) { throw new OneFileException(ex); }
            finally { if (part.Length > 0) SafePath.TryDelete(part); }
        }

        /// <summary>Gives a finished file its name. Only a file that the user has agreed to replace is replaced.</summary>
        private void Name(string part, Target target)
        {
            try
            {
                if (target.Entry.Time is { } time) try { System.IO.File.SetLastWriteTime(DirectoryReader.LongPath(part), time); } catch (ArgumentException) { }
                if (_mark != null) SafePath.Mark(part, _mark);
                string path = target.Path;
                bool replaces = target.Replaces && _written.Add(path) && System.IO.File.Exists(DirectoryReader.LongPath(path));
                if (replaces) _help.Save(path);
                while (!SafePath.Move(part, path, replaces))
                {
                    string free = _help.FreeName(path);
                    if (free == path) throw new IOException(new Win32Exception(183).Message);
                    path = free;
                }
                if (!replaces) _result.Made.Add(path);
                _result.Places[target.Entry] = path;
                _result.Files++;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && !IsFinal(ex)) { throw new OneFileException(ex); }
        }
    }
}

/// <summary>Tells one state of a file from another, and one file from another.</summary>
internal struct FileMark
{
    public uint Disk;
    public ulong Number;
    public long Size, Written;

    public static bool operator ==(FileMark a, FileMark b) => (a.Disk, a.Number, a.Size, a.Written) == (b.Disk, b.Number, b.Size, b.Written);
    public static bool operator !=(FileMark a, FileMark b) => !(a == b);
    public override bool Equals(object? other) => other is FileMark mark && mark == this;
    public override int GetHashCode() => Number.GetHashCode();
}

/// <summary>What .NET cannot do with files, or does only with short paths.</summary>
internal static class SafePath
{
    public static bool IsLink(string folder) => new DirectoryEntry("", File.GetAttributes(DirectoryReader.LongPath(folder)), 0, 0).IsLink;
    public static long FreeSpace(string folder) => GetDiskFreeSpaceExW(folder.TrimEnd('\\') + "\\", out ulong free, out _, out _) ? (long)Math.Min(free, long.MaxValue) : -1;

    public static void TryDelete(string path)
    {
        try { File.Delete(DirectoryReader.LongPath(path)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>False when the name is taken.</summary>
    public static bool Move(string from, string to, bool replaces)
    {
        if (MoveFileExW(DirectoryReader.LongPath(from), DirectoryReader.LongPath(to), replaces ? 1 : 0)) return true;
        int error = Marshal.GetLastWin32Error();
        if (!replaces && (error is 80 or 183 || Directory.Exists(DirectoryReader.LongPath(to)))) return false;
        throw new IOException(new Win32Exception(error).Message, unchecked((int)0x80070000) | error);
    }

    // ── Which file it is ──

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct FileInformation { public uint Attributes; public long Created, Read, Written; public uint Disk, SizeHigh, SizeLow, Links, NumberHigh, NumberLow; }

    public static FileMark MarkOf(SafeFileHandle file) => GetFileInformationByHandle(file, out var i) ? new FileMark { Disk = i.Disk, Number = (ulong)i.NumberHigh << 32 | i.NumberLow, Size = (long)i.SizeHigh << 32 | i.SizeLow, Written = i.Written }
        : throw new IOException(new Win32Exception(Marshal.GetLastWin32Error()).Message);

    public static FileMark? MarkOfFile(string path)
    {
        using var file = CreateFileW(DirectoryReader.LongPath(path), 0, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);
        return file.IsInvalid ? null : MarkOf(file);
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInformation information);

    // ── "This file came from the internet" ──

    private const string Zone = ":Zone.Identifier";

    /// <summary>What Windows wrote beside a file that was downloaded; null for others.</summary>
    public static byte[]? MarkOf(string path)
    {
        using var handle = CreateFileW(DirectoryReader.LongPath(path) + Zone, 0x80000000, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (handle.IsInvalid) return null;
        using var file = new FileStream(handle, FileAccess.Read);
        var bytes = new byte[4096];
        int size = file.Read(bytes, 0, bytes.Length);
        return size > 0 ? bytes.Take(size).ToArray() : null;
    }

    public static void Mark(string path, byte[] mark)
    {
        using var handle = CreateFileW(DirectoryReader.LongPath(path) + Zone, 0x40000000, 0, IntPtr.Zero, 2, 0, IntPtr.Zero);
        if (handle.IsInvalid) return; // disks such as FAT have no place for it
        using var file = new FileStream(handle, FileAccess.Write);
        file.Write(mark, 0, mark.Length);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool MoveFileExW(string from, string to, int flags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetDiskFreeSpaceExW(string folder, out ulong free, out ulong total, out ulong allFree);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, uint sharing, IntPtr security, uint making, uint flags, IntPtr template);
}
