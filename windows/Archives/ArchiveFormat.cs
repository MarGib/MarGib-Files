using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace MarGibFiles.Archives;

/// <summary>What an archive is, told by its first bytes, and which files belong to it.</summary>
public static class ArchiveFormat
{
    /// <summary>Files that are archives inside, but belong to another program.</summary>
    private static readonly HashSet<string> Documents = Words(
        "docx docm dotx xlsx xlsm xltx pptx pptm ppsx potx vsdx odt ods odp odg odf ott ots otp epub jar war ear apk aab xapk ipa xpi crx vsix nupkg whl appx msix appxbundle msixbundle " +
        "kra ora sketch fig xmind kmz 3mf fcstd usdz gbk svgz emz wmz a lib");

    /// <summary>Endings of files with only one other file inside.</summary>
    private static readonly HashSet<string> Packed = Words("gz bz2 xz zst lz lzma z");
    private static readonly HashSet<string> PackedTar = Words("tgz tbz tbz2 txz tzst tlz taz");
    private static readonly HashSet<string> Others = Words("zip rar 7z tar iso cab lha lzh cpio deb");

    private static readonly byte[][] Marks = new[]
    {
        "PK\x03\x04", "PK\x05\x06", "PK\x07\x08", "Rar!\x1a\x07", "7z\u00bc\u00af\x27\x1c", "\x1f\u008b\x08", "\u00fd7zXZ\0", "\x28\u00b5\x2f\u00fd", "LZIP\x01", "\x1f\u009d",
        "MSCF\0\0\0\0", "070701", "070702", "070707", "!<arch>\ndebian-binary"
    }.Select(Latin.GetBytes).ToArray();

    private static Encoding Latin => Encoding.GetEncoding(28591);
    private static HashSet<string> Words(string words) => new(words.Split(' '), StringComparer.OrdinalIgnoreCase);
    private static string Ending(string name) => name.LastIndexOf('.') is >= 0 and var at ? name.Substring(at + 1) : "";

    // ── What it is ──

    /// <summary>Whether the file is an archive that can be opened, whatever its name says.</summary>
    public static bool IsArchive(string path)
    {
        const int discMark = 0x8000; // the first 32 KB of a disc are free for its own use
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var start = new byte[512];
            int count = Fill(file, start);
            bool Has(string text, int at) => count >= at + text.Length && Latin.GetString(start, at, text.Length) == text;
            if (Marks.Any(m => count >= m.Length && m.SequenceEqual(start.Take(m.Length))) || IsTar(start, count)) return true;
            if (Has("BZh", 0) && Has("1AY&SY", 4) || Has("-lh", 2) && Has("-", 6)) return true;
            if (Ending(path).ToLowerInvariant() is "lzma" or "tlz") return count > 0 && start[0] == 0x5d;
            if (file.Length < discMark + 6) return false;
            file.Position = discMark;
            count = Fill(file, start);
            return Has("CD001", 1);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { return false; }
    }

    private static int Fill(Stream file, byte[] buffer)
    {
        int count = 0, read;
        while (count < buffer.Length && (read = file.Read(buffer, count, buffer.Length - count)) > 0) count += read;
        return count;
    }

    /// <summary>TAR from before 1988 has no mark, only a sum of its first block.</summary>
    private static bool IsTar(byte[] start, int count)
    {
        if (count < 512) return false;
        if (Latin.GetString(start, 257, 5) == "ustar") return true;
        string digits = new(Latin.GetString(start, 148, 8).Where(c => c is >= '0' and <= '7').ToArray());
        int sum = start.Select((b, i) => i is >= 148 and < 156 ? 32 : b).Sum();
        return start[0] != 0 && digits.Length > 0 && Convert.ToInt32(digits, 8) == sum;
    }

    /// <summary>Whether the name alone lets one expect an archive that opens as a folder. Asks no disk.</summary>
    public static bool LooksLikeOne(string name) => Ending(name) is var end && (Others.Contains(end) || Packed.Contains(end) || PackedTar.Contains(end) || Cut(name).Way != Way.None);

    /// <summary>Whether Enter goes inside: documents and programs that are ZIP files stay what they are.</summary>
    public static bool OpensAsFolder(string path)
    {
        if (Documents.Contains(Ending(path))) return false;
        try { return IsArchive(PartsOf(path).Paths[0]); }
        catch (IOException) { return IsArchive(path); }
        catch (UnauthorizedAccessException) { return false; }
    }

    // ── Names ──

    /// <summary>The name without what the archive added: "photos.tar.gz", "photos.part2.rar" and "photos.7z.001" give "photos".</summary>
    public static string Stem(string path)
    {
        string name = Path.GetFileName(path), stem = Cut(name).Stem;
        for (int i = 0; i < 2; i++)
        {
            string end = Ending(stem);
            bool isPacked = Packed.Contains(end);
            if (stem.Length <= end.Length + 1 || !isPacked && !Others.Contains(end) && !PackedTar.Contains(end)) break;
            stem = stem.Substring(0, stem.Length - end.Length - 1);
            if (!isPacked) break;
        }
        return stem.Length == 0 ? name : stem;
    }

    /// <summary>The name of the only file in a .gz and the like.</summary>
    internal static string PackedName(string path)
    {
        string name = Cut(Path.GetFileName(path)).Stem, end = Ending(name);
        if (name.Length <= end.Length + 1) return name + ".out";
        string before = name.Substring(0, name.Length - end.Length - 1);
        return Packed.Contains(end) ? before : PackedTar.Contains(end) ? before + ".tar" : name + ".out";
    }

    // ── Parts ──

    /// <summary>How the parts of one archive are numbered: not at all, name.part1.rar, name.rar with name.r00, or name.7z.001.</summary>
    internal enum Way { None, Part, Old, Plain }

    /// <summary>Takes the number of a part off a name.</summary>
    internal static (string Stem, Way Way, int Number) Cut(string name)
    {
        static int Number(string digits) => digits.Length is > 0 and < 9 && digits.All(c => c is >= '0' and <= '9') ? int.Parse(digits) : -1;
        string end = Ending(name);
        if (name.Length <= end.Length + 1 || end.Length < 3) return (name, Way.None, 0);
        string before = name.Substring(0, name.Length - end.Length - 1);
        if (Number(end) is >= 0 and var plain) return (before, Way.Plain, plain);
        if (end.Equals("rar", StringComparison.OrdinalIgnoreCase))
        {
            string part = Ending(before);
            if (before.Length > part.Length + 1 && part.StartsWith("part", StringComparison.OrdinalIgnoreCase) && Number(part.Substring(4)) is >= 0 and var n)
                return (before.Substring(0, before.Length - part.Length - 1), Way.Part, n);
            return (before, Way.Old, 0);
        }
        char first = char.ToLowerInvariant(end[0]);
        return end.Length == 3 && first is >= 'r' and <= 'y' && Number(end.Substring(1)) is >= 0 and var old ? (before, Way.Old, (first - 'r') * 100 + old + 1) : (name, Way.None, 0);
    }

    /// <summary>The name that the part with another number has.</summary>
    private static string NameOf(string like, string stem, Way way, int number) => way switch
    {
        Way.Plain => $"{stem}.{number.ToString().PadLeft(like.Length - stem.Length - 1, '0')}",
        Way.Part => stem + like.Substring(stem.Length, 5) + number.ToString().PadLeft(like.Length - stem.Length - ".part.rar".Length, '0') + like.Substring(like.Length - 4),
        Way.Old when number == 0 => stem + ".rar",
        Way.Old => $"{stem}.{(char)('r' + (number - 1) / 100)}{(number - 1) % 100:00}",
        _ => like
    };

    /// <summary>The name of the part that follows the last one that is there.</summary>
    internal static string? NextName(IReadOnlyList<string> paths)
    {
        string last = Path.GetFileName(paths[paths.Count - 1]);
        var (stem, way, number) = Cut(last);
        return way == Way.None ? null : NameOf(last, stem, way, number + 1);
    }

    /// <summary>The files of one archive next to the given one, in order. Any part leads to all of them.</summary>
    /// <returns>Also the name of the first one that is not there, when a later one is.</returns>
    internal static (List<string> Paths, string? Missing) PartsOf(string path)
    {
        string name = Path.GetFileName(path), folder = Path.GetDirectoryName(path) ?? path, end = Ending(name);
        bool isZipPart = end.Length == 3 && end[0] is 'z' or 'Z' && end.Skip(1).All(c => c is >= '0' and <= '9');
        if (isZipPart || end.Equals("zip", StringComparison.OrdinalIgnoreCase) && File.Exists(Path.ChangeExtension(path, "z01"))) throw new ArchiveException(ArchiveTrouble.CutZip);
        var (stem, way, _) = Cut(name);
        if (way == Way.None) return (new List<string> { path }, null);
        var found = new SortedDictionary<int, string>();
        foreach (string other in Directory.EnumerateFiles(folder, stem + ".*"))
        {
            var (theirs, their, n) = Cut(Path.GetFileName(other));
            if (their == way && theirs.Equals(stem, StringComparison.OrdinalIgnoreCase) && !found.ContainsKey(n)) found[n] = other;
        }
        int start = way == Way.Old ? 0 : 1, count = found.Keys.Where((n, i) => n == start + i).Count();
        string? missing = count < found.Count ? NameOf(name, stem, way, start + count) : null;
        if (count == 0) throw new ArchiveException(ArchiveTrouble.PartMissing, missing ?? name);
        return (found.Values.Take(count).ToList(), missing);
    }
}
