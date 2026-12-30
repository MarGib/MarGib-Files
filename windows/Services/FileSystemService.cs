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
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

public static class FileSystemService
{
    /// <summary>The longest list of files from subfolders.</summary>
    public const int FlatLimit = 200_000;

    /// <summary>All files from a folder and its subfolders, named by their path from that folder.</summary>
    public static List<FileEntryItem> ListFlat(string folder, bool showHidden, Func<bool> cancelled)
    {
        var list = new List<FileEntryItem> { new() { Name = "..", FullPath = folder, IsDirectory = true, IsParentEntry = true } };
        string root = DirectoryReader.Slashed(folder);
        var tags = ProToolsService.LoadTags();
        var stack = new Stack<string>();
        stack.Push(root);
        long biggest = 1;
        while (stack.Count > 0 && list.Count < FlatLimit && !cancelled())
        {
            string at = stack.Pop();
            foreach (var e in DirectoryReader.TryRead(at))
            {
                if (e.IsHidden && !showHidden) continue;
                string full = at + e.Name;
                if (e.IsDirectory)
                {
                    if (!e.IsLink) stack.Push(DirectoryReader.Slashed(full));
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
    }

    public static string BuildHoverTooltip(FileEntryItem item)
    {
        if (item.IsParentEntry) return T("Parent folder");
        var text = new System.Text.StringBuilder(item.Name);
        if (item.IsDirectory && !item.IsRemote)
        {
            var inside = DirectoryReader.TryRead(item.FullPath);
            int folders = inside.Count(e => e.IsDirectory);
            text.Append('\n').Append(T("Folders: {0}, files: {1} · {2}", folders, inside.Count - folders, item.SizeBytes > 0 ? item.SizeDisplay : FileEntryItem.FormatBytes(inside.Where(e => !e.IsDirectory).Sum(e => e.Size)) + "+"));
        }
        else text.Append('\n').Append(T("Size")).Append(": ").Append(item.SizeDisplay).Append($" ({item.SizeBytes:N0} B)");
        text.Append('\n').Append(T("Modified")).Append(": ").Append(item.ModifiedDisplay);
        if (item.IsCloudOnly) text.Append('\n').Append(T("only in the cloud|file"));
        return text.Append('\n').Append(item.FullPath).ToString();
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
                if (path.StartsWith(@"\\", StringComparison.Ordinal)) ProblemLog.Error("server", ex, path);
                error = ex.Message;
            }
            return (list, error);
        });

    internal static FileEntryItem MakeItem(in DirectoryEntry e, string fullPath, Dictionary<string, string> tags)
    {
        if (DirectoryReader.IsAddress(fullPath)) return ServerPlace.ItemOf(e, fullPath);
        bool dir = e.IsDirectory;
        long size = e.Size;
        if (dir && !DirSizeCache.TryGetValue(fullPath, out size)) size = -1;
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

    /// <summary>One file or folder as in a list; null when it is not there.</summary>
    public static FileEntryItem? EntryOf(string path)
    {
        try
        {
            FileSystemInfo info = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
            if (!info.Exists) return null;
            return MakeItem(new DirectoryEntry(info.Name, info.Attributes, (info as FileInfo)?.Length ?? 0, info.LastWriteTime.ToFileTime()), info.FullName, ProToolsService.LoadTags());
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }

    private static readonly ConcurrentDictionary<string, string> Extensions = new(StringComparer.Ordinal);

    // The same few extensions repeat thousands of times, so each lower-case text is made once
    private static string ExtensionOf(string name)
    {
        int dot = name.LastIndexOf('.');
        if (dot < 0 || dot == name.Length - 1) return "";
        string raw = name.Substring(dot + 1);
        return raw.Length > 12 ? raw.ToLowerInvariant() : Extensions.GetOrAdd(raw, x => x.ToLowerInvariant());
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

    private static readonly ConcurrentDictionary<string, (long Free, DateTime At)> DriveFreeCache = new(StringComparer.OrdinalIgnoreCase);

    public static string GetDriveFreeText(string path)
    {
        try
        {
            string root = Path.GetPathRoot(path) ?? "";
            if (string.IsNullOrEmpty(root)) return "";
            if (DriveFreeCache.TryGetValue(root, out var cached) && (DateTime.UtcNow - cached.At).TotalSeconds < 30)
                return FileEntryItem.FormatSpace(cached.Free);
            var d = new DriveInfo(root);
            if (!d.IsReady) return "";
            DriveFreeCache[root] = (d.AvailableFreeSpace, DateTime.UtcNow);
            return FileEntryItem.FormatSpace(DriveFreeCache[root].Free);
        }
        catch { return ""; }
    }

    private static readonly ConcurrentDictionary<string, bool> FastDriveCache = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Not in the network, and not a disk that only pretends to be one, behind which there is a cloud.</summary>
    public static bool IsOnOwnDisk(string path)
    {
        try { return !SafeCopy.IsFar(path) && new DriveInfo(Path.GetPathRoot(path)!).VolumeLabel.IndexOf("Google Drive", StringComparison.OrdinalIgnoreCase) < 0; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    public static bool IsFastLocalDrive(string path)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            // Skip cloud-synced / system roots for automatic recursive scans (manual Rozmiary still works)
            if (path.IndexOf("\\OneDrive", StringComparison.OrdinalIgnoreCase) >= 0 || Clouds.Of(path) != null) return false;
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

    public static long SizeOfTree(FileEntryItem folder, CancellationToken cancel)
    {
        long sum = 0;
        var stack = new Stack<string>();
        stack.Push(DirectoryReader.Slashed(folder.FullPath));
        while (stack.Count > 0 && !cancel.IsCancellationRequested)
        {
            string at = stack.Pop();
            foreach (var e in DirectoryReader.TryRead(at))
            {
                if (!e.IsDirectory) sum += Math.Max(0, e.Size);
                else if (!e.IsLink) stack.Push(DirectoryReader.Slashed(at + e.Name));
            }
        }
        return sum;
    }

    public static Task CalculateFolderSizesAsync(
        IEnumerable<FileEntryItem> entries,
        CancellationToken ct = default,
        Action? onBatchUpdated = null,
        bool force = false)
    {
        var dirs = entries.Where(e => e.IsDirectory && !e.IsParentEntry && (!e.IsRemote || DirectoryReader.IsAddress(e.FullPath))).ToList();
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

                if (d.Handle is Servers.ServerEntry { IsLink: true }) continue;
                long sum = SizeOfTree(d, ct);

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

    private static Dictionary<string, FileEntryItem> ByName(List<FileEntryItem> items)
    {
        var map = new Dictionary<string, FileEntryItem>(StringComparer.OrdinalIgnoreCase);
        foreach (var it in items) if (!it.IsParentEntry) map[it.Name] = it;
        return map;
    }

    public static (int UniqueLeft, int UniqueRight, int Different, int Folders) ComparePanels(List<FileEntryItem> left, List<FileEntryItem> right, bool isRough = false, HashSet<string>? same = null, Func<DateTime, DateTime, bool>? likeTimes = null)
    {
        foreach (var it in left) it.CompareTag = "";
        foreach (var it in right) it.CompareTag = "";

        var lMap = ByName(left);
        var rMap = ByName(right);

        int uL = 0, uR = 0, diff = 0, folders = 0;
        foreach (var kv in lMap)
        {
            if (!rMap.TryGetValue(kv.Key, out var r)) { kv.Value.CompareTag = "unique"; uL++; }
            else if (kv.Value.IsDirectory && r.IsDirectory) folders++; // what is in them is not compared here
            else if (same != null && !kv.Value.IsDirectory && !r.IsDirectory)
            {
                if (same.Contains(kv.Key)) continue;
                kv.Value.CompareTag = r.CompareTag = "diff";
                if (likeTimes?.Invoke(kv.Value.Modified, r.Modified) == false) (kv.Value.Modified > r.Modified ? kv.Value : r).CompareTag = "newer";
                diff++;
            }
            else
            {
                bool isOneKind = kv.Value.IsDirectory == r.IsDirectory, isSameTime = isRough && kv.Value.SizeBytes == r.SizeBytes || FolderDifferences.IsSameTime(kv.Value.Modified, r.Modified);
                if (isOneKind && isSameTime && kv.Value.SizeBytes == r.SizeBytes) continue;
                kv.Value.CompareTag = r.CompareTag = "diff";
                if (isOneKind && !isSameTime) (kv.Value.Modified > r.Modified ? kv.Value : r).CompareTag = "newer";
                diff++;
            }
        }
        foreach (var kv in rMap)
        {
            if (!lMap.ContainsKey(kv.Key)) { kv.Value.CompareTag = "unique"; uR++; }
        }
        return (uL, uR, diff, folders);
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
        using var doing = ProblemLog.Doing("delete");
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
                ProblemLog.Error("delete", ex, it.FullPath);
                errors.Add($"{it.FullPath}\n{ex.Message}");
            }
        }
        return (deleted, errors);
    }

    private static void DeleteForever(string path, bool isFolder)
    {
        string full = SafeCopy.Long(path);
        var attributes = File.GetAttributes(full);
        // A server may show a link as a plain folder and still delete only the link, and a folder with something in it stays
        if (isFolder && SafeCopy.IsFar(path))
            try { Directory.Delete(full, recursive: false); return; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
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
            using var fs = File.OpenRead(SafeCopy.Long(path));
            using var sha = SHA256.Create();
            using var md5 = MD5.Create();
            var buffer = new byte[1 << 18];
            for (int n; (n = fs.Read(buffer, 0, buffer.Length)) > 0;)
            {
                sha.TransformBlock(buffer, 0, n, null, 0);
                md5.TransformBlock(buffer, 0, n, null, 0);
            }
            sha.TransformFinalBlock(buffer, 0, 0);
            md5.TransformFinalBlock(buffer, 0, 0);
            return (Hex(sha.Hash), Hex(md5.Hash));
        });
    }

    public static Task<string> Sha256Async(string path) => Task.Run(() =>
    {
        using var fs = File.OpenRead(SafeCopy.Long(path));
        using var sha = SHA256.Create();
        return Hex(sha.ComputeHash(fs));
    });

    internal static string Hex(byte[] bytes) => BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();

}
