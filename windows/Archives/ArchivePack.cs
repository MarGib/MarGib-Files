using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Services;

namespace MarGibFiles.Archives;

public enum PackFormat { Zip, SevenZip, TarGz, TarXz, TarZst }
public enum PackStrength { Fast, Normal, Strong }

/// <summary>What a new archive is to be.</summary>
public sealed class PackWish
{
    public PackFormat Format;
    public PackStrength Strength = PackStrength.Normal;

    /// <summary>Only for a format that can hide its contents.</summary>
    public string? Password;

    /// <summary>Bytes done and all of them, and the file that is read now; no file while the finished archive is checked.</summary>
    public Action<long, long, string?> Progress = (_, _, _) => { };
}

/// <summary>A file or a folder that goes into an archive.</summary>
public sealed class PackItem
{
    /// <summary>Where it lies, and its path in the archive, with "/" between the parts.</summary>
    public string Path = "", Name = "";
    public bool IsFolder;
    public long Size;
    public DateTime Time;

    /// <summary>Which of the chosen ones it belongs to.</summary>
    public int Of;
}

/// <summary>Makes archives. The work is done by the program that reads them; this side gives it the files.</summary>
public static class ArchivePack
{
    /// <summary>In the order of <see cref="PackFormat"/>.</summary>
    public static readonly string[] Endings = { ".zip", ".7z", ".tar.gz", ".tar.xz", ".tar.zst" };

    /// <summary>Files that are compressed already would only take time.</summary>
    private static readonly HashSet<string> Compressed = new(StringComparer.OrdinalIgnoreCase)
        { ".zip", ".7z", ".rar", ".gz", ".xz", ".zst", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".mp3", ".m4a", ".aac", ".ogg", ".flac", ".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi", ".docx", ".xlsx", ".pptx", ".mgenc", ".ncenc" };

    private static bool IsStored(PackItem item) => Compressed.Contains(Path.GetExtension(item.Name));

    public static bool CanHide(PackFormat format) => format is PackFormat.Zip or PackFormat.SevenZip;

    /// <summary>The format that a name asks for, and the name without its ending.</summary>
    public static (PackFormat? Format, string Stem) FormatOf(string name)
    {
        int at = Array.FindIndex(Endings, e => name.EndsWith(e, StringComparison.OrdinalIgnoreCase));
        return at < 0 ? (null, name) : ((PackFormat)at, name.Substring(0, name.Length - Endings[at].Length));
    }

    /// <summary>The nearest folder that holds everything on the list, or null when the files are on different disks.</summary>
    public static string? CommonFolder(IEnumerable<string> paths)
    {
        string? common = null;
        foreach (string path in paths)
        {
            string folder = Path.GetDirectoryName(path.TrimEnd('\\')) ?? path;
            if (common == null) { common = folder; continue; }
            while (!(folder.TrimEnd('\\') + "\\").StartsWith(common.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase))
            {
                string? up = Path.GetDirectoryName(common.TrimEnd('\\'));
                if (up == null) return null;
                common = up;
            }
        }
        return common;
    }

    /// <summary>
    /// Packs files and folders, also from different places. They lie side by side in the archive; those that share a name
    /// keep their folders. The archive gets its name only when it is complete and was read back well.
    /// </summary>
    /// <returns>What had to be left out, with the reason; null for a link to a folder.</returns>
    public static List<(string Path, Exception? Why)> Pack(IEnumerable<string> paths, string target, PackWish wish, CancellationToken cancel)
    {
        // The same file can be listed twice, once by itself and once inside a chosen folder
        var chosen = paths.Select(p => p.TrimEnd('\\')).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        chosen.RemoveAll(p => chosen.Any(other => other.Length < p.Length && p.StartsWith(other + "\\", StringComparison.OrdinalIgnoreCase)));
        string common = CommonFolder(chosen) is { } c ? c.TrimEnd('\\') + "\\" : "";
        var repeated = new HashSet<string>(chosen.GroupBy(Path.GetFileName, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).Select(g => g.Key!), StringComparer.OrdinalIgnoreCase);

        string part = target + ".mgpart";
        var skipped = new List<(string, Exception?)>();
        var items = Collect(chosen.ConvertAll(path =>
        {
            string name = Path.GetFileName(path);
            if (repeated.Contains(name)) name = common.Length > 0 ? path.Substring(common.Length) : path.Replace(":", "");
            return (path, name.Replace('\\', '/'));
        }), part, skipped, cancel);
        // 7z packs neighbours together, and what is packed already would only cut them into small pieces
        items = items.OrderBy(e => e.IsFolder ? 0 : wish.Format == PackFormat.SevenZip && IsStored(e) ? 2 : 1).ToList();
        try
        {
            Make(items, part, wish, skipped, cancel);
            // An archive of nothing would look like a copy of the files
            if (items.Count == 0 || items.TrueForAll(i => i.IsFolder) && skipped.Exists(s => s.Item2 != null))
                throw new ArchiveException(ArchiveTrouble.NotMade, string.Join("\n", skipped.Take(12).Select(s => s.Item2 == null ? s.Item1 : $"{s.Item1}: {s.Item2.Message}")) + (skipped.Count > 12 ? $"\n… +{skipped.Count - 12}" : ""));
            File.Move(DirectoryReader.LongPath(part), DirectoryReader.LongPath(target));
        }
        finally { File.Delete(DirectoryReader.LongPath(part)); }
        return skipped;
    }

    /// <summary>Writes the items to a new file and reads it back. Those that cannot be read are taken out of the list.</summary>
    internal static void Make(List<PackItem> items, string part, PackWish wish, List<(string, Exception?)> skipped, CancellationToken cancel)
    {
        while (Write(items, part, wish, cancel) is var (bad, why))
        {
            items.Remove(bad);
            skipped.Add((bad.Path, why));
        }
        Check(items, part, wish, cancel);
    }

    /// <summary>The chosen files, and folders with everything in them.</summary>
    /// <param name="except">The file that is just being made.</param>
    internal static List<PackItem> Collect(IReadOnlyList<(string Path, string Name)> chosen, string except, List<(string, Exception?)> skipped, CancellationToken cancel)
    {
        var entries = new List<PackItem>();
        int of = 0;
        foreach (var (path, name) in chosen) { Add(path, name); of++; }
        return entries;

        void Add(string path, string name)
        {
            cancel.ThrowIfCancellationRequested();
            string full = DirectoryReader.LongPath(path);
            if (!Directory.Exists(full))
            {
                var file = new FileInfo(full);
                if (file.Exists) entries.Add(new PackItem { Of = of, Path = path, Name = name, Size = file.Length, Time = file.LastWriteTimeUtc });
                else skipped.Add((path, new FileNotFoundException(new Win32Exception(2).Message)));
                return;
            }
            List<DirectoryEntry> inside;
            try { inside = DirectoryReader.Read(path); }
            catch (Win32Exception ex) { skipped.Add((path, ex)); return; }
            entries.Add(new PackItem { Of = of, Path = path, Name = name, IsFolder = true, Time = Directory.GetLastWriteTimeUtc(full) });
            foreach (var e in inside)
            {
                string at = Path.Combine(path, e.Name);
                // What a Mac leaves in every folder says nothing to anybody else
                if (at.Equals(except, StringComparison.OrdinalIgnoreCase) || e.Name == ".DS_Store" || e.Name.StartsWith("._", StringComparison.Ordinal)) continue;
                if (e.IsDirectory && e.IsLink) skipped.Add((at, null));
                else Add(at, name + "/" + e.Name);
            }
        }
    }

    /// <summary>Writes the archive once.</summary>
    /// <returns>A file that could not be read to its end. The archive has to be begun again without it.</returns>
    private static (PackItem Bad, Exception Why)? Write(List<PackItem> entries, string part, PackWish wish, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        // Every one that starts takes as much memory as it needs, but ends together with this program
        using var child = Start(part);
        using var stop = cancel.Register(child.Stop);
        var input = new BufferedStream(child.Input, 1 << 16);
        long all = Math.Max(1, entries.Sum(e => e.Size)), done = 0;
        try
        {
            if (wish.Password is { Length: > 0 } password) Send(input, 'P', Encoding.UTF8.GetBytes(password));
            Send(input, 'O', new[] { (byte)wish.Format, (byte)wish.Strength });
            var buffer = new byte[1 << 18];
            for (int i = 0; i < entries.Count; i++)
            {
                var e = entries[i];
                cancel.ThrowIfCancellationRequested();
                if (e.IsFolder) { Send(input, 'E', Header(i, e)); continue; }
                FileStream file;
                try { file = new FileStream(DirectoryReader.LongPath(e.Path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1, FileOptions.SequentialScan); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return (e, ex); }
                using (file)
                {
                    e.Size = file.Length;
                    Send(input, 'E', Header(i, e));
                    for (long left = e.Size; left > 0;)
                    {
                        int read;
                        try
                        {
                            read = file.Read(buffer, 0, (int)Math.Min(left, buffer.Length));
                            if (read == 0) throw new EndOfStreamException(new Win32Exception(38).Message); // it became shorter
                        }
                        catch (IOException ex) { return (e, ex); }
                        Send(input, 'D', buffer, read);
                        left -= read;
                        wish.Progress(done += read, all, e.Path);
                    }
                }
            }
            Send(input, 'Q', Array.Empty<byte>());
            input.Flush();
            child.Input.Dispose();
        }
        catch (IOException) { } // it ended early, and its answer says why
        var (code, said) = child.Ended();
        cancel.ThrowIfCancellationRequested();
        if (code == 0) return null;
        throw code == 28 ? new ArchiveException(ArchiveTrouble.NoSpace) : new ArchiveException(ArchiveTrouble.NotMade, said.Trim());
    }

    private static ChildProcess Start(string part)
    {
        using var program = ArchiveEngine.Open();
        using var output = new FileStream(DirectoryReader.LongPath(part), FileMode.Create, FileAccess.ReadWrite, FileShare.Read | FileShare.Inheritable, 1);
        try { return ChildProcess.OpenInto(output.SafeFileHandle, program.Name, "pack", Environment.SystemDirectory, ArchiveReader.Surroundings); }
        // For example when a virus scanner holds it
        catch (Win32Exception ex) { throw new ArchiveException(ArchiveTrouble.NoReader, ex.Message); }
    }

    private static void Send(Stream to, char kind, byte[] body, int size = -1)
    {
        if (size < 0) size = body.Length;
        to.WriteByte((byte)kind);
        to.Write(BitConverter.GetBytes(size), 0, 4);
        to.Write(body, 0, size);
    }

    private static byte[] Header(int number, PackItem e)
    {
        byte[] name = Encoding.UTF8.GetBytes(e.Name), head = new byte[40 + name.Length];
        void Put(int at, byte[] value) => Buffer.BlockCopy(value, 0, head, at, value.Length);
        long ticks = (e.Time - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).Ticks, seconds = ticks / TimeSpan.TicksPerSecond;
        if (ticks < 0) seconds--;
        Put(0, BitConverter.GetBytes(number));
        head[4] = (byte)(e.IsFolder ? 1 : 0);
        head[5] = (byte)(2 | 4 | (IsStored(e) && !e.IsFolder ? 16 : 0));
        Put(6, BitConverter.GetBytes((ushort)(e.IsFolder ? 0x1ED : 0x1A4))); // rwxr-xr-x and rw-r--r--
        Put(8, BitConverter.GetBytes(e.IsFolder ? 0 : e.Size));
        Put(16, BitConverter.GetBytes(seconds));
        Put(24, BitConverter.GetBytes((int)(ticks - seconds * TimeSpan.TicksPerSecond) * 100));
        Put(32, BitConverter.GetBytes(name.Length));
        Put(40, name);
        return head;
    }

    /// <summary>Reads the finished archive: everything has to be there, whole and with the right size.</summary>
    private static void Check(List<PackItem> entries, string part, PackWish wish, CancellationToken cancel)
    {
        var missing = entries.ToDictionary(e => e.Name, e => e.IsFolder ? 0 : e.Size, StringComparer.Ordinal);
        using var reader = new ArchiveReader("test", new[] { part }, wish.Password, null, cancel);
        try
        {
            ArchiveHeader header = new();
            while (reader.Next() is var kind && kind != 'Q')
                if (kind == 'P') wish.Progress(reader.Progress.Done, Math.Max(1, reader.Progress.All), null);
                else if (kind == 'E') header = reader.Header;
                else if (kind == 'Z')
                {
                    string name = Encoding.UTF8.GetString(header.Name).TrimEnd('/');
                    if (reader.Failure != null || !missing.TryGetValue(name, out long size) || header.Kind == 0 && header.Size >= 0 && header.Size != size) throw new ArchiveException(ArchiveTrouble.NotWhole);
                    missing.Remove(name);
                }
        }
        catch (ArchiveException ex) when (ex.Trouble != ArchiveTrouble.NoReader) { throw new ArchiveException(ArchiveTrouble.NotWhole, ex.Message); }
        if (missing.Count > 0) throw new ArchiveException(ArchiveTrouble.NotWhole);
    }
}
