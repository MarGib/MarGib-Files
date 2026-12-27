using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualBasic.FileIO;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

public static class FileSystemService
{
    /// <summary>The longest list of files from subfolders.</summary>
    public const int FlatLimit = 200_000;

    /// <summary>
    /// Flat / Branch View (Ctrl+B): lists every file under rootPath in one list
    /// with relative subfolder shown in the Extension/Name context.
    /// </summary>
    public static Task<List<FileEntryItem>> ListFlatDirectoryAsync(string rootPath, bool showHidden = false, CancellationToken ct = default)
        => Task.Run(() =>
        {
            var list = new List<FileEntryItem>();
            if (string.IsNullOrWhiteSpace(rootPath) || !Directory.Exists(rootPath)) return list;
            string root = rootPath.TrimEnd('\\') + "\\";
            var tags = ProToolsService.LoadTags();
            var stack = new Stack<string>();
            stack.Push(root);
            long biggest = 1;

            while (stack.Count > 0 && !ct.IsCancellationRequested && list.Count < FlatLimit)
            {
                string folder = stack.Pop();
                foreach (var e in DirectoryReader.TryRead(folder))
                {
                    if (e.IsHidden && !showHidden) continue;
                    string full = folder + e.Name;
                    if (e.IsDirectory)
                    {
                        if (!e.IsLink) stack.Push(full + "\\");
                        continue;
                    }
                    var it = MakeItem(e, full, tags);
                    it.Name = full.Substring(root.Length);
                    if (it.SizeBytes > biggest) biggest = it.SizeBytes;
                    list.Add(it);
                }
            }
            SetSizeRatios(list, biggest);
            return list;
        }, ct);

    public static string BuildHoverTooltip(FileEntryItem item, bool pl)
    {
        if (item.IsParentEntry) return pl ? "Wróć do katalogu nadrzędnego (Backspace)" : "Go to parent folder (Backspace)";
        if (item.IsRemote) return $"{item.Name}\n{item.FullPath}\n{item.SizeDisplay}";

        if (item.IsDirectory)
        {
            string counts = "";
            try
            {
                int dirs = Directory.GetDirectories(item.FullPath).Length;
                int files = Directory.GetFiles(item.FullPath).Length;
                counts = pl ? $"\nZawartość: {dirs} folderów, {files} plików" : $"\nContents: {dirs} folders, {files} files";
            }
            catch { }
            return $"[{item.IconGlyph}] {item.Name}{counts}\n{(pl ? "Zmodyfikowano" : "Modified")}: {item.ModifiedDisplay}\n{item.FullPath}\n\n{(pl ? "Enter — otwórz  •  Spacja — podgląd zawartości" : "Enter — open  •  Space — inspect contents")}";
        }
        return $"[{item.IconGlyph}] {item.Name}\n{(pl ? "Rozmiar" : "Size")}: {item.SizeDisplay} ({item.SizeBytes:N0} B)\n{(pl ? "Zmodyfikowano" : "Modified")}: {item.ModifiedDisplay}\n{(pl ? "Atrybuty" : "Attributes")}: {item.AttributesText}\n{item.FullPath}\n\n{(pl ? "Spacja — Quick Look  •  F4 — edytuj" : "Space — Quick Look  •  F4 — edit")}";
    }

    private static readonly ConcurrentDictionary<string, long> DirSizeCache = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Forgets the sizes counted inside a folder, so that a refresh counts them again.</summary>
    public static void ForgetSizesIn(string folder)
    {
        string prefix = folder.TrimEnd('\\') + "\\";
        foreach (var key in DirSizeCache.Keys)
            if (key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) DirSizeCache.TryRemove(key, out _);
    }

    public static void InvalidateFolderSize(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return;
        DirSizeCache.TryRemove(path, out _);
        try
        {
            var parent = Directory.GetParent(path)?.FullName;
            if (parent != null) DirSizeCache.TryRemove(parent, out _);
        }
        catch { }
    }

    /// <summary>
    /// Lists a folder on a background thread. The parent row always comes first, also when the folder
    /// cannot be read; then <c>Error</c> says why.
    /// </summary>
    public static Task<(List<FileEntryItem> Items, string? Error)> ListDirectoryAsync(string path, bool showHidden, Comparison<FileEntryItem> order)
        => Task.Run(() =>
        {
            var list = new List<FileEntryItem>();
            string? error = null;
            try
            {
                var parent = Directory.GetParent(path.Length > 3 ? path.TrimEnd('\\') : path);
                if (parent != null)
                    list.Add(new FileEntryItem { Name = "..", FullPath = parent.FullName, IsDirectory = true, IsParentEntry = true });

                var tags = ProToolsService.LoadTags();
                string prefix = path.EndsWith("\\", StringComparison.Ordinal) ? path : path + "\\";
                long biggest = 1;
                foreach (var e in DirectoryReader.Read(path))
                {
                    if (e.IsHidden && !showHidden) continue;
                    var it = MakeItem(e, prefix + e.Name, tags);
                    if (it.SizeBytes > biggest) biggest = it.SizeBytes;
                    list.Add(it);
                }
                SetSizeRatios(list, biggest);
                list.Sort(order);
            }
            catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                error = ex.Message;
            }
            return (list, error);
        });

    private static FileEntryItem MakeItem(in DirectoryEntry e, string fullPath, Dictionary<string, string> tags)
    {
        bool dir = e.IsDirectory;
        long size = e.Size;
        if (dir) DirSizeCache.TryGetValue(fullPath, out size);
        string tag = "";
        if (tags.Count > 0 && tags.TryGetValue(fullPath, out var found)) tag = found;
        return new FileEntryItem
        {
            Name = e.Name,
            FullPath = fullPath,
            Extension = dir ? "" : ExtensionOf(e.Name),
            IsDirectory = dir,
            IsHidden = e.IsHidden,
            IsCloudOnly = e.IsCloudOnly && !dir,
            SizeBytes = size,
            Modified = e.Modified,
            AttributesText = FormatAttrs(e.Attributes),
            TagColor = tag
        };
    }

    private static readonly ConcurrentDictionary<string, string> Extensions = new(StringComparer.Ordinal);

    // The same few extensions repeat thousands of times, so each upper-case text is made once
    private static string ExtensionOf(string name)
    {
        int dot = name.LastIndexOf('.');
        if (dot < 0 || dot == name.Length - 1) return "";
        string raw = name.Substring(dot + 1);
        return raw.Length > 12 ? raw.ToUpperInvariant() : Extensions.GetOrAdd(raw, x => x.ToUpperInvariant());
    }

    private static void SetSizeRatios(List<FileEntryItem> items, long biggest)
    {
        foreach (var it in items)
            if (!it.IsParentEntry && it.SizeBytes > 0)
                it.SizeRatio = it.SizeBytes * 100.0 / biggest;
    }

    private static string FormatAttrs(FileAttributes a)
    {
        string s = "";
        if ((a & FileAttributes.ReadOnly) != 0) s += "R";
        if ((a & FileAttributes.Hidden) != 0) s += "H";
        if ((a & FileAttributes.System) != 0) s += "S";
        if ((a & FileAttributes.Archive) != 0) s += "A";
        return string.IsNullOrEmpty(s) ? "—" : s;
    }

    private static readonly ConcurrentDictionary<string, (string Text, DateTime At)> DriveFreeCache = new(StringComparer.OrdinalIgnoreCase);

    public static string GetDriveFreeText(string path)
    {
        try
        {
            string root = Path.GetPathRoot(path) ?? "";
            if (string.IsNullOrEmpty(root)) return "";
            if (DriveFreeCache.TryGetValue(root, out var cached) && (DateTime.UtcNow - cached.At).TotalSeconds < 30)
                return cached.Text;
            var d = new DriveInfo(root);
            if (!d.IsReady) return "";
            string txt = $"{FileEntryItem.FormatBytes(d.AvailableFreeSpace)} / {FileEntryItem.FormatBytes(d.TotalSize)}";
            DriveFreeCache[root] = (txt, DateTime.UtcNow);
            return txt;
        }
        catch { return ""; }
    }

    private static readonly ConcurrentDictionary<string, bool> FastDriveCache = new(StringComparer.OrdinalIgnoreCase);

    public static bool IsFastLocalDrive(string path)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            // Skip cloud-synced / system roots for automatic recursive scans (manual Rozmiary still works)
            if (path.IndexOf("\\OneDrive", StringComparison.OrdinalIgnoreCase) >= 0) return false;
            if (path.Length <= 3 || path.StartsWith("C:\\Windows", StringComparison.OrdinalIgnoreCase) || path.StartsWith("C:\\Program Files", StringComparison.OrdinalIgnoreCase)) return false;

            string root = Path.GetPathRoot(path) ?? "";
            if (string.IsNullOrEmpty(root)) return false;
            if (FastDriveCache.TryGetValue(root, out bool cached)) return cached;

            var d = new DriveInfo(root);
            bool isFast = d.DriveType == DriveType.Fixed &&
                          (d.VolumeLabel ?? "").IndexOf("Google Drive", StringComparison.OrdinalIgnoreCase) < 0;
            FastDriveCache[root] = isFast;
            return isFast;
        }
        catch { return false; }
    }

    public static Task CalculateFolderSizesAsync(
        IEnumerable<FileEntryItem> entries,
        CancellationToken ct = default,
        Action? onBatchUpdated = null,
        bool force = false)
    {
        var dirs = entries.Where(e => e.IsDirectory && !e.IsParentEntry && !e.IsRemote).ToList();
        if (dirs.Count == 0) return Task.CompletedTask;

        return Task.Run(() =>
        {
            // Reading whole trees must not slow down the copying or browsing that goes on meanwhile
            var thread = Thread.CurrentThread;
            var usual = thread.Priority;
            thread.Priority = ThreadPriority.BelowNormal;
            try { Calculate(); }
            finally { thread.Priority = usual; }
        }, ct);

        void Calculate()
        {
            long maxBytes = Math.Max(1, entries.Where(x => !x.IsParentEntry).Select(x => x.SizeBytes).DefaultIfEmpty(1).Max());
            bool anyUpdated = false;
            var sw = System.Diagnostics.Stopwatch.StartNew();
            long lastNotifyMs = 0;

            foreach (var d in dirs)
            {
                if (ct.IsCancellationRequested) break;
                if (!force && DirSizeCache.TryGetValue(d.FullPath, out long cached))
                {
                    if (d.SizeBytes != cached) { d.SizeBytes = cached; anyUpdated = true; }
                    if (cached > maxBytes) maxBytes = cached;
                    continue;
                }

                long sum = 0;
                var stack = new Stack<string>();
                stack.Push(d.FullPath + "\\");
                while (stack.Count > 0 && !ct.IsCancellationRequested)
                {
                    string cur = stack.Pop();
                    foreach (var e in DirectoryReader.TryRead(cur))
                    {
                        if (!e.IsDirectory) sum += e.Size;
                        else if (!e.IsLink) stack.Push(cur + e.Name + "\\");
                    }
                }

                if (ct.IsCancellationRequested) break;
                DirSizeCache[d.FullPath] = sum;
                d.SizeBytes = sum;
                if (sum > maxBytes) maxBytes = sum;
                anyUpdated = true;

                // Throttle UI updates to at most once every 450 ms (prevents Dispatcher flood in large folders).
                if (sw.ElapsedMilliseconds - lastNotifyMs >= 450)
                {
                    lastNotifyMs = sw.ElapsedMilliseconds;
                    onBatchUpdated?.Invoke();
                }
            }

            if (anyUpdated && !ct.IsCancellationRequested)
            {
                foreach (var it in entries)
                    if (!it.IsParentEntry && it.SizeBytes > 0)
                        it.SizeRatio = it.SizeBytes * 100.0 / maxBytes;
                onBatchUpdated?.Invoke();
            }
        }
    }

    public static (int UniqueLeft, int UniqueRight, int Different) ComparePanels(List<FileEntryItem> left, List<FileEntryItem> right)
    {
        foreach (var it in left) it.CompareTag = "";
        foreach (var it in right) it.CompareTag = "";

        var lMap = left.Where(x => !x.IsParentEntry).ToDictionary(x => x.Name, StringComparer.OrdinalIgnoreCase);
        var rMap = right.Where(x => !x.IsParentEntry).ToDictionary(x => x.Name, StringComparer.OrdinalIgnoreCase);

        int uL = 0, uR = 0, diff = 0;
        foreach (var kv in lMap)
        {
            if (!rMap.TryGetValue(kv.Key, out var r)) { kv.Value.CompareTag = "unique"; uL++; }
            else if (!kv.Value.IsDirectory && !r.IsDirectory && (kv.Value.SizeBytes != r.SizeBytes || Math.Abs((kv.Value.Modified - r.Modified).TotalSeconds) > 2))
            {
                if (kv.Value.Modified > r.Modified) { kv.Value.CompareTag = "newer"; r.CompareTag = "diff"; }
                else { r.CompareTag = "newer"; kv.Value.CompareTag = "diff"; }
                diff++;
            }
        }
        foreach (var kv in rMap)
        {
            if (!lMap.ContainsKey(kv.Key)) { kv.Value.CompareTag = "unique"; uR++; }
        }
        return (uL, uR, diff);
    }

    public static bool HasRecycleBin(string path)
    {
        try
        {
            string root = Path.GetPathRoot(path) ?? "";
            return !root.StartsWith(@"\\", StringComparison.Ordinal) && new DriveInfo(root).DriveType == DriveType.Fixed;
        }
        catch (ArgumentException) { return false; }
    }

    public static (List<FileEntryItem> Deleted, List<string> Errors) DeleteItems(IEnumerable<FileEntryItem> items, bool forever)
    {
        var deleted = new List<FileEntryItem>();
        var errors = new List<string>();
        foreach (var it in items.Where(i => !i.IsParentEntry && !i.IsRemote))
        {
            try
            {
                if (forever) DeleteForever(it.FullPath, it.IsDirectory);
                else if (it.IsDirectory) FileSystem.DeleteDirectory(it.FullPath, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
                else FileSystem.DeleteFile(it.FullPath, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
                deleted.Add(it);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException or ArgumentException or NotSupportedException)
            {
                errors.Add($"{it.FullPath}\n{ex.Message}");
            }
        }
        return (deleted, errors);
    }

    private static void DeleteForever(string path, bool isFolder)
    {
        string full = SafeCopy.Long(path);
        var attributes = File.GetAttributes(full);
        // A link is removed itself; what it points to belongs to another place
        if (isFolder && (attributes & FileAttributes.ReparsePoint) == 0)
            foreach (var e in DirectoryReader.Read(path)) DeleteForever(Path.Combine(path, e.Name), e.IsDirectory);
        if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(full, attributes & ~FileAttributes.ReadOnly);
        if (isFolder) Directory.Delete(full, recursive: false); else File.Delete(full);
    }

    public static Task<(string Sha256, string Md5)> ComputeHashesAsync(string path)
    {
        return Task.Run(() =>
        {
            using var fs = File.OpenRead(path);
            using var sha = SHA256.Create();
            string s256 = BitConverter.ToString(sha.ComputeHash(fs)).Replace("-", "").ToLowerInvariant();
            fs.Position = 0;
            using var md5 = MD5.Create();
            string m5 = BitConverter.ToString(md5.ComputeHash(fs)).Replace("-", "").ToLowerInvariant();
            return (s256, m5);
        });
    }

    public static Task PackToZipAsync(IEnumerable<FileEntryItem> items, string destZip)
    {
        var list = items.Where(i => !i.IsParentEntry && !i.IsRemote).ToList();
        return Task.Run(() =>
        {
            if (File.Exists(destZip)) File.Delete(destZip);
            using var zip = ZipFile.Open(destZip, ZipArchiveMode.Create);
            foreach (var it in list)
            {
                if (it.IsDirectory)
                {
                    string baseDir = Path.GetDirectoryName(it.FullPath) ?? it.FullPath;
                    foreach (var f in Directory.GetFiles(it.FullPath, "*", System.IO.SearchOption.AllDirectories))
                    {
                        string entry = f.Substring(baseDir.Length).TrimStart('\\').Replace('\\', '/');
                        zip.CreateEntryFromFile(f, entry, CompressionLevel.Optimal);
                    }
                }
                else
                {
                    zip.CreateEntryFromFile(it.FullPath, it.Name, CompressionLevel.Optimal);
                }
            }
        });
    }

    public static Task UnpackZipAsync(string zipPath, string destDir)
    {
        return Task.Run(() =>
        {
            Directory.CreateDirectory(destDir);
            string fullRoot = Path.GetFullPath(destDir).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            using var zip = ZipFile.OpenRead(zipPath);
            foreach (var entry in zip.Entries)
            {
                if (string.IsNullOrEmpty(entry.Name)) continue;
                string outPath = Path.GetFullPath(Path.Combine(destDir, entry.FullName.Replace('/', '\\')));
                // Prevent Zip-Slip path traversal outside destination folder
                if (!outPath.StartsWith(fullRoot, StringComparison.OrdinalIgnoreCase))
                    continue;
                Directory.CreateDirectory(Path.GetDirectoryName(outPath)!);
                entry.ExtractToFile(outPath, overwrite: true);
            }
        });
    }
}
