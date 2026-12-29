using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>
/// Names in older ZIP archives, which do not say in which encoding they were written. All of them in one archive have the
/// same one, so it is chosen once: the one that gives the most letters of the language of this computer.
/// </summary>
public static class ZipNames
{
    /// <summary>Opens an archive with the names as they were meant.</summary>
    /// <exception cref="InvalidDataException">It is not a ZIP archive.</exception>
    public static ZipArchive OpenRead(string path) => ZipFile.Open(path, ZipArchiveMode.Read, EncodingOf(path));

    /// <summary>Null when no name needs it.</summary>
    private static Encoding? EncodingOf(string path)
    {
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var names = Unmarked(file);
            return names.Count == 0 ? null : Choose(names, CultureInfo.CurrentCulture);
        }
        catch (Exception ex) when (ex is EndOfStreamException or ArgumentException or NotSupportedException or OverflowException) { return null; } // the archive itself will tell what is wrong
    }

    private static readonly Dictionary<string, string> Letters = new()
    {
        ["pl"] = "ąćęłńóśźż", ["cs"] = "áčďéěíňóřšťúůýž", ["sk"] = "áäčďéíĺľňóôŕšťúýž", ["de"] = "äöüß", ["fr"] = "àâæçéèêëîïôœùûüÿ", ["es"] = "áéíñóúü", ["it"] = "àèéìíîòóùú", ["pt"] = "àáâãçéêíóôõúü",
        ["nl"] = "áéëïóöü", ["hu"] = "áéíóöőúüű", ["uk"] = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя", ["ru"] = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    };

    internal static Encoding Choose(IReadOnlyList<byte[]> names, CultureInfo culture)
    {
        var utf8 = new UTF8Encoding(false, true);
        if (names.All(n => IsWhole(utf8, n))) return utf8;
        string own = Letters.TryGetValue(culture.TwoLetterISOLanguageName, out string? letters) ? letters : "";
        // Older programs of Windows used the code page of the command line
        var pages = new[] { culture.TextInfo.OEMCodePage, culture.TextInfo.ANSICodePage, 437 }.Where(p => p is > 1 and not 65001).Distinct().Select(Encoding.GetEncoding).ToList();
        return pages.OrderByDescending(p => names.Sum(n => Value(p.GetString(n), own))).First();
    }

    internal static bool IsWhole(Encoding strict, byte[] bytes)
    {
        try { strict.GetCharCount(bytes); return true; }
        catch (DecoderFallbackException) { return false; }
    }

    private static int Value(string name, string own)
    {
        int value = 0;
        for (int i = 0; i < name.Length; i++)
        {
            char c = name[i];
            if (c < 0x80) continue;
            if (own.IndexOf(char.ToLowerInvariant(c)) >= 0) value += 3;
            else if (char.IsLetter(c)) value++;
            else value -= 2; // frames, signs of money and the like
            // In the middle of a word a large letter is hardly meant
            if (char.IsUpper(c) && i > 0 && char.IsLower(name[i - 1])) value -= 3;
        }
        return value;
    }

    /// <summary>Names from the list at the end of the archive that have other letters than English ones and no sign of UTF-8.</summary>
    internal static List<byte[]> Unmarked(Stream file)
    {
        var names = new List<byte[]>();
        var reader = new BinaryReader(file);
        // The last record is followed only by a comment
        int tail = (int)Math.Min(file.Length, 22 + 65535);
        file.Position = file.Length - tail;
        var bytes = reader.ReadBytes(tail);
        int at = bytes.Length - 22;
        while (at >= 0 && BitConverter.ToUInt32(bytes, at) != 0x06054B50) at--;
        if (at < 0) return names;
        long start = BitConverter.ToUInt32(bytes, at + 16);
        // Archives over 4 GB have the place written elsewhere
        if (start == uint.MaxValue && at >= 20 && BitConverter.ToUInt32(bytes, at - 20) == 0x07064B50)
        {
            file.Position = BitConverter.ToInt64(bytes, at - 12) + 48;
            start = reader.ReadInt64();
        }
        file.Position = start;
        using var list = new BufferedStream(file, 1 << 16);
        reader = new BinaryReader(list);
        while (list.Position + 46 <= list.Length && reader.ReadUInt32() == 0x02014B50)
        {
            reader.ReadUInt32();
            ushort flags = reader.ReadUInt16();
            reader.ReadBytes(18);
            int name = reader.ReadUInt16(), extra = reader.ReadUInt16(), comment = reader.ReadUInt16();
            reader.ReadBytes(12);
            var raw = reader.ReadBytes(name);
            if ((flags & 0x800) == 0 && raw.Any(b => b >= 0x80)) names.Add(raw);
            reader.ReadBytes(extra + comment);
        }
        return names;
    }
}
