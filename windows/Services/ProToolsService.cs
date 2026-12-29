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
        var map = LoadTags();
        if (string.IsNullOrWhiteSpace(colorName)) map.Remove(fullPath);
        else map[fullPath] = colorName;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(TagsPath)!);
            File.WriteAllLines(TagsPath, map.Select(kv => $"{kv.Key}|{kv.Value}"), Encoding.UTF8);
        }
        catch { }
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

    // #11 Create & Verify directory .sha256 manifest
    public static async Task<int> CreateSha256ManifestAsync(string folder, string outFile)
    {
        int count = 0;
        var sb = new StringBuilder();
        var files = Directory.GetFiles(folder).OrderBy(x => x, NaturalSortComparer.Instance).ToList();
        foreach (var f in files)
        {
            if (f.Equals(outFile, StringComparison.OrdinalIgnoreCase)) continue;
            string sha = await FileSystemService.Sha256Async(f);
            sb.AppendLine($"{sha}  {Path.GetFileName(f)}");
            count++;
        }
        File.WriteAllText(outFile, sb.ToString(), Encoding.UTF8);
        return count;
    }

    /// <summary>How many files agree with the list, and the names of those that do not.</summary>
    public static async Task<(int Correct, List<string> Changed, List<string> Missing)> VerifySha256ManifestAsync(string manifestPath)
    {
        int correct = 0;
        var (changed, missing) = (new List<string>(), new List<string>());
        string dir = Path.GetDirectoryName(manifestPath) ?? ".";
        foreach (var raw in File.ReadLines(manifestPath, Encoding.UTF8))
        {
            var line = System.Text.RegularExpressions.Regex.Match(raw, @"^([0-9A-Fa-f]{64}) [ *]?(.+)$");
            if (!line.Success) continue;
            string name = line.Groups[2].Value.Replace('/', '\\'), full;
            try { full = Path.Combine(dir, name); }
            catch (ArgumentException) { missing.Add(name); continue; } // a name from another system that cannot be here
            if (!File.Exists(full)) { missing.Add(name); continue; }
            try
            {
                if (await FileSystemService.Sha256Async(full) == line.Groups[1].Value.ToLowerInvariant()) correct++;
                else changed.Add(name);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { changed.Add(name); }
        }
        return (correct, changed, missing);
    }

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

    /// <summary>Files with the same content in both panels: first by size, then by checksum.</summary>
    public static Task<List<List<FileEntryItem>>> FindDuplicatesInPanelsAsync(IEnumerable<FileEntryItem> a, IEnumerable<FileEntryItem> b)
    {
        var all = a.Concat(b).Where(x => !x.IsDirectory && !x.IsRemote && !x.IsCloudOnly && x.SizeBytes > 0).ToList();
        return Task.Run(() =>
        {
            var groups = new List<List<FileEntryItem>>();
            foreach (var sameSize in all.GroupBy(x => x.FullPath, StringComparer.OrdinalIgnoreCase).Select(g => g.First()).GroupBy(x => x.SizeBytes).Where(g => g.Count() > 1))
            {
                var bySum = new Dictionary<string, List<FileEntryItem>>();
                foreach (var it in sameSize)
                {
                    try
                    {
                        using var file = File.OpenRead(it.FullPath);
                        using var sha = SHA256.Create();
                        string sum = BitConverter.ToString(sha.ComputeHash(file));
                        if (!bySum.TryGetValue(sum, out var same)) bySum[sum] = same = new List<FileEntryItem>();
                        // The one file on two ways is not a duplicate, and deleting it would delete the only one
                        if (!same.Exists(x => SafeCopy.IsSame(x.FullPath, it.FullPath))) same.Add(it);
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                }
                groups.AddRange(bySum.Values.Where(g => g.Count > 1));
            }
            return groups.OrderByDescending(g => g[0].SizeBytes).ToList();
        });
    }

    public static List<(string Name, string Value)> ReadMetadata(string path)
    {
        var file = new FileInfo(path);
        var list = new List<(string, string)>
        {
            (T("Name"), file.Name), (T("Folder"), file.DirectoryName ?? ""), (T("Size"), $"{FileEntryItem.FormatBytes(file.Length)} ({file.Length:N0} B)"),
            (T("Created"), file.CreationTime.ToString("yyyy-MM-dd HH:mm:ss")), (T("Modified"), file.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")), (T("Attr"), file.Attributes.ToString())
        };
        if (!(file.Extension.ToLowerInvariant() is ".jpg" or ".jpeg" or ".png" or ".bmp" or ".tif" or ".tiff" or ".gif" or ".heic" or ".webp")) return list;
        try
        {
            using var stream = File.OpenRead(path);
            var frame = System.Windows.Media.Imaging.BitmapFrame.Create(stream, System.Windows.Media.Imaging.BitmapCreateOptions.DelayCreation | System.Windows.Media.Imaging.BitmapCreateOptions.IgnoreColorProfile, System.Windows.Media.Imaging.BitmapCacheOption.None);
            list.Add((T("Dimensions"), $"{frame.PixelWidth} × {frame.PixelHeight} px, {frame.DpiX:0} dpi"));
            if (frame.Metadata is not System.Windows.Media.Imaging.BitmapMetadata data) return list;

            object? Tag(int id)
            {
                foreach (string root in new[] { "/app1/ifd/exif/", "/ifd/exif/", "/app1/ifd/", "/ifd/" })
                    try { if (data.GetQuery($"{root}{{ushort={id}}}") is { } v) return v; }
                    catch (Exception ex) when (ex is NotSupportedException or InvalidOperationException or ArgumentException or IOException) { }
                return null;
            }
            static double? Ratio(object? v) => v is ulong u && (u >> 32) != 0 ? (double)(u & 0xFFFFFFFF) / (u >> 32) : null;
            void Put(string name, string? value) { if (!string.IsNullOrWhiteSpace(value)) list.Add((name, value!.Trim('\0', ' '))); }

            Put(T("Date taken"), Tag(0x9003) as string);
            Put(T("Camera make"), Tag(0x010F) as string);
            Put(T("Camera model"), Tag(0x0110) as string);
            Put(T("Lens"), Tag(0xA434) as string);
            if (Ratio(Tag(0x829A)) is { } time and > 0) Put(T("Exposure"), time < 1 ? $"1/{1 / time:0} s" : $"{time:0.#} s");
            if (Ratio(Tag(0x829D)) is { } f and > 0) Put(T("Aperture"), $"f/{f:0.0}");
            if (Tag(0x8827) is ushort iso) Put("ISO", iso.ToString());
            if (Ratio(Tag(0x920A)) is { } mm and > 0) Put(T("Focal length"), $"{mm:0.#} mm");
        }
        catch (Exception ex) when (ex is NotSupportedException or IOException or FileFormatException or ArgumentException or OverflowException or System.Runtime.InteropServices.COMException) { } // damaged, or no codec
        return list;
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
