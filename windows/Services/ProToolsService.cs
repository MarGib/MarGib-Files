using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

public static class ProToolsService
{
    private static string TagsPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "tags.ini");

    private static string MacrosPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "macros.ini");

    // #18 Natural Sort (file2.txt before file10.txt)
    public sealed class NaturalSortComparer : IComparer<string>
    {
        public static readonly NaturalSortComparer Instance = new();
        public int Compare(string? a, string? b)
        {
            if (a == null && b == null) return 0;
            if (a == null) return -1;
            if (b == null) return 1;
            int ia = 0, ib = 0;
            while (ia < a.Length && ib < b.Length)
            {
                if (char.IsDigit(a[ia]) && char.IsDigit(b[ib]))
                {
                    long na = 0, nb = 0;
                    while (ia < a.Length && char.IsDigit(a[ia])) { if (na < 1_000_000_000_000_000L) na = na * 10 + (a[ia] - '0'); ia++; }
                    while (ib < b.Length && char.IsDigit(b[ib])) { if (nb < 1_000_000_000_000_000L) nb = nb * 10 + (b[ib] - '0'); ib++; }
                    if (na != nb) return na.CompareTo(nb);
                }
                else
                {
                    int cmp = char.ToUpperInvariant(a[ia]).CompareTo(char.ToUpperInvariant(b[ib]));
                    if (cmp != 0) return cmp;
                    ia++; ib++;
                }
            }
            return a.Length.CompareTo(b.Length);
        }
    }

    // #16 User Color Tags (in-memory cached so folder navigation never re-reads disk)
    private static Dictionary<string, string>? _tagsCache;

    public static Dictionary<string, string> LoadTags()
    {
        if (_tagsCache != null) return _tagsCache;
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (File.Exists(TagsPath))
            {
                foreach (var raw in File.ReadAllLines(TagsPath, Encoding.UTF8))
                {
                    int sep = raw.LastIndexOf('|');
                    if (sep > 0) map[raw.Substring(0, sep)] = raw.Substring(sep + 1).Trim();
                }
            }
        }
        catch { }
        _tagsCache = map;
        return map;
    }

    public static void SetTag(string fullPath, string colorName)
    {
        // A new one, because a folder may be read in the background right now
        var map = new Dictionary<string, string>(LoadTags(), StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrWhiteSpace(colorName)) map.Remove(fullPath);
        else map[fullPath] = colorName;
        SaveTags(map);
    }

    private static void SaveTags(Dictionary<string, string> map)
    {
        _tagsCache = map;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(TagsPath)!);
            File.WriteAllLines(TagsPath, map.Select(kv => $"{kv.Key}|{kv.Value}"), Encoding.UTF8);
        }
        catch { }
    }

    /// <summary>The file has another name now.</summary>
    public static void MoveTag(string from, string to)
    {
        if (!LoadTags().TryGetValue(from, out string? color)) return;
        var map = new Dictionary<string, string>(LoadTags(), StringComparer.OrdinalIgnoreCase);
        map.Remove(from);
        map[to] = color;
        SaveTags(map);
    }

    // #10 Strip Polish diacritics to ASCII
    public static string StripDiacritics(string input)
    {
        var norm = input.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(norm.Length);
        foreach (char c in norm)
        {
            if (c == 'ł') { sb.Append('l'); continue; }
            if (c == 'Ł') { sb.Append('L'); continue; }
            var cat = System.Globalization.CharUnicodeInfo.GetUnicodeCategory(c);
            if (cat != System.Globalization.UnicodeCategory.NonSpacingMark)
                sb.Append(c);
        }
        return sb.ToString().Normalize(NormalizationForm.FormC);
    }

    // ── Lists of sums ──

    public static string ManifestOf(IEnumerable<FileSum> sums) => string.Concat(sums.Select(s => $"{s.Sha256}  {s.Item.Name}\r\n"));

    /// <summary>The lines of a list in the way of sha256sum: the sum and the name of the file.</summary>
    public static List<(string Sum, string Name)> ReadManifest(string text) => Regex.Matches(text, @"^([0-9A-Fa-f]{64}) [ *]?([^\r\n]+)\r?$", RegexOptions.Multiline).Cast<Match>()
        .Select(m => (m.Groups[1].Value.ToLowerInvariant(), m.Groups[2].Value)).ToList();

    // #23 Split & Join Large Files (.001, .002, ...)
    public static Task<int> SplitFileAsync(string src, string outDir, int partSizeMb)
    {
        return Task.Run(() =>
        {
            long chunk = Math.Max(1, partSizeMb) * 1024L * 1024L;
            byte[] buf = new byte[1024 * 256];
            int part = 0;
            string name = Path.GetFileName(src);
            using var inFs = File.OpenRead(src);
            while (inFs.Position < inFs.Length)
            {
                part++;
                string partPath = Path.Combine(outDir, $"{name}.{part:000}");
                long left = chunk;
                using var outFs = new FileStream(partPath, FileMode.CreateNew); // never over an existing part
                while (left > 0)
                {
                    int toRead = (int)Math.Min(buf.Length, left);
                    int r = inFs.Read(buf, 0, toRead);
                    if (r <= 0) break;
                    outFs.Write(buf, 0, r);
                    left -= r;
                }
            }
            return part;
        });
    }

    public static Task<int> JoinFilesAsync(string firstPartPath, string outFile) => Task.Run(() =>
    {
        string stem = Regex.Replace(firstPartPath, @"\.\d{3}$", "");
        var (count, missing) = FileParts.Find(Path.GetFileName(stem), Directory.EnumerateFiles(Path.GetDirectoryName(stem)!).Select(f => Path.GetFileName(f)));
        if (missing.Count > 0) throw new IOException(LocalizationService.T("Missing: {0}. Nothing was joined.", string.Join(", ", missing.Take(5)) + (missing.Count > 5 ? "…" : "")));
        Encryption.WriteWhole(outFile, output =>
        {
            for (int part = 1; part <= count; part++)
            {
                using var input = File.OpenRead($"{stem}.{part:000}");
                input.CopyTo(output, 1 << 18);
            }
        });
        return count;
    });

    // #21 Pattern Selection Matcher (supports *.ext, substring, >10MB, <100KB)
    public static bool MatchesPattern(FileEntryItem item, string pattern)
    {
        if (item.IsParentEntry || string.IsNullOrWhiteSpace(pattern)) return false;
        pattern = pattern.Trim();
        if (pattern.StartsWith(">") || pattern.StartsWith("<"))
        {
            bool gt = pattern.StartsWith(">");
            var m = Regex.Match(pattern.Substring(1).Trim(), @"^(\d+(?:[.,]\d+)?)\s*(B|K|KB|M|MB|G|GB)?$", RegexOptions.IgnoreCase);
            if (!m.Success) return false;
            double val = double.Parse(m.Groups[1].Value.Replace(',', '.'), System.Globalization.CultureInfo.InvariantCulture);
            long mult = m.Groups[2].Value.ToUpperInvariant() switch { "K" or "KB" => 1024, "M" or "MB" => 1024 * 1024, "G" or "GB" => 1024L * 1024 * 1024, _ => 1 };
            long threshold = (long)(val * mult);
            return gt ? item.SizeBytes > threshold : item.SizeBytes < threshold;
        }
        string regex = "^" + Regex.Escape(pattern).Replace("\\*", ".*").Replace("\\?", ".") + "$";
        return Regex.IsMatch(item.Name, regex, RegexOptions.IgnoreCase);
    }

    // #22 Export File List (CSV / TXT / Markdown)
    public static void ExportFileList(string outPath, IEnumerable<FileEntryItem> items, string format)
    {
        var list = items.Where(i => !i.IsParentEntry).ToList();
        var sb = new StringBuilder();
        if (format == "csv")
        {
            sb.AppendLine("Name,Ext,SizeBytes,Modified,Path");
            foreach (var i in list) sb.AppendLine($"\"{i.Name.Replace("\"", "\"\"")}\",{i.Extension},{Math.Max(0, i.SizeBytes)},{i.ModifiedDisplay},\"{i.FullPath.Replace("\"", "\"\"")}\"");
        }
        else if (format == "md")
        {
            sb.AppendLine("| Name | Ext | Size | Modified |");
            sb.AppendLine("|---|---|---:|---|");
            foreach (var i in list) sb.AppendLine($"| {i.Name} | {i.Extension} | {i.SizeDisplay} | {i.ModifiedDisplay} |");
        }
        else
        {
            foreach (var i in list) sb.AppendLine($"{i.SizeDisplay,10}  {i.ModifiedDisplay,16}  {i.Name}");
        }
        File.WriteAllText(outPath, sb.ToString(), Encoding.UTF8);
    }

    /// <summary>Files that could be the same, because they have the same size.</summary>
    public static List<FileEntryItem> SameSize(IEnumerable<FileEntryItem> items) => items.Where(x => !x.IsDirectory && (!x.IsRemote || DirectoryReader.IsAddress(x.FullPath)) && !x.IsCloudOnly && x.SizeBytes > 0)
        .GroupBy(x => x.FullPath, StringComparer.Ordinal).Select(g => g.First()).GroupBy(x => x.SizeBytes).Where(g => g.Count() > 1).SelectMany(g => g).ToList();

    /// <summary>Files with the same content. One file on two ways is not a duplicate, and deleting it would delete the only one.</summary>
    public static List<List<FileEntryItem>> SameContent(IEnumerable<FileSum> sums)
    {
        var known = new Dictionary<(string, string), bool>();
        return sums.Where(s => s.Problem == null).GroupBy(s => (s.Item.SizeBytes, s.Sha256)).Where(g => g.Count() > 1).Select(g =>
        {
            var files = new List<FileEntryItem>();
            foreach (var s in g) if (!files.Exists(f => IsOne(f, s.Item))) files.Add(s.Item);
            return files;
        }).Where(g => g.Count > 1).OrderByDescending(g => g[0].SizeBytes).ToList();

        bool IsOne(FileEntryItem a, FileEntryItem b)
        {
            if (!a.IsRemote && !b.IsRemote) return SafeCopy.IsSame(a.FullPath, b.FullPath);
            if (a.Name != b.Name) return false;
            var (p, q) = (Way(a), Way(b));
            if (known.TryGetValue((p.Folder, q.Folder), out bool isOne)) return isOne;
            return known[(p.Folder, q.Folder)] = SameFolder.Is(p.Side, p.Inside, q.Side, q.Inside);
        }

        static (SameFolder.Side? Side, string Folder, string Inside) Way(FileEntryItem file)
        {
            string folder = file.FullPath.Substring(0, file.FullPath.Length - file.Name.Length);
            return Places.Of(folder) is ServerPlace place ? (question => place.Server.Do(question), folder, place.Inside(folder)) : (null, folder, folder);
        }
    }

    // #15 Custom Macros (Label|Command)
    public static List<(string Label, string Command)> LoadMacros()
    {
        var list = new List<(string, string)>();
        try
        {
            if (!File.Exists(MacrosPath)) return list;
            foreach (var raw in File.ReadAllLines(MacrosPath, Encoding.UTF8))
            {
                int sep = raw.IndexOf('|');
                if (sep > 0) list.Add((raw.Substring(0, sep).Trim(), raw.Substring(sep + 1).Trim()));
            }
        }
        catch { }
        return list;
    }

    public static void SaveMacros(List<(string Label, string Command)> macros)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(MacrosPath)!);
            File.WriteAllLines(MacrosPath, macros.Select(m => $"{m.Label}|{m.Command}"), Encoding.UTF8);
        }
        catch { }
    }
}
