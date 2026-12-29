using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Threading;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>Packs and unpacks ZIP archives.</summary>
public static class ZipService
{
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
    /// Packs files and folders, also from different places. They lie side by side in the archive; those that
    /// share a name keep their folders. The archive gets its name only when it is complete.
    /// </summary>
    /// <param name="isKept">False for an archive that is deleted by itself, so there is nothing to undo.</param>
    /// <returns>What had to be left out, with the reason.</returns>
    public static List<string> Pack(List<string> paths, string target, bool isKept = true, CancellationToken stop = default)
    {
        // The same file can be listed twice, once by itself and once inside a chosen folder
        var chosen = paths.Select(p => p.TrimEnd('\\')).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        chosen.RemoveAll(p => chosen.Any(other => other.Length < p.Length && p.StartsWith(other + "\\", StringComparison.OrdinalIgnoreCase)));

        string common = CommonFolder(chosen) is { } c ? c.TrimEnd('\\') + "\\" : "";
        var repeated = new HashSet<string>(chosen.GroupBy(Path.GetFileName, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).Select(g => g.Key!), StringComparer.OrdinalIgnoreCase);
        string NameOf(string path)
        {
            string name = Path.GetFileName(path);
            if (!repeated.Contains(name)) return name;
            return common.Length > 0 ? path.Substring(common.Length) : path.Replace(":", "");
        }

        var skipped = new List<string>();
        string part = target + SafeCopy.PartSuffix;
        try
        {
            using (var file = new FileStream(part, FileMode.Create, FileAccess.Write))
            using (var zip = new ZipArchive(file, ZipArchiveMode.Create))
                foreach (string path in chosen)
                {
                    if (Directory.Exists(path)) AddFolder(zip, path, NameOf(path), part, skipped, stop);
                    else AddFile(zip, path, NameOf(path), skipped, stop);
                }
            File.Move(part, target);
            var made = new UndoAction { Title = $"{T("Pack to ZIP")}: {Path.GetFileName(target)}" };
            made.Steps.Add(new UndoStep { Kind = UndoStepKind.Made, To = target });
            if (isKept) HistoryService.Record(made);
        }
        catch
        {
            File.Delete(part);
            throw;
        }
        return skipped;
    }

    private static void AddFolder(ZipArchive zip, string folder, string name, string archive, List<string> skipped, CancellationToken stop)
    {
        List<DirectoryEntry> entries;
        try { entries = DirectoryReader.Read(folder); }
        catch (System.ComponentModel.Win32Exception ex) { skipped.Add($"{folder}: {ex.Message}"); return; }
        zip.CreateEntry(name.Replace('\\', '/') + "/").LastWriteTime = Directory.GetLastWriteTime(folder);
        foreach (var e in entries)
        {
            string path = Path.Combine(folder, e.Name);
            if (path.Equals(archive, StringComparison.OrdinalIgnoreCase)) continue;
            if (!e.IsDirectory) AddFile(zip, path, name + "\\" + e.Name, skipped, stop);
            else if (e.IsLink) skipped.Add(T("{0} is a link to a folder and was skipped.", path));
            else AddFolder(zip, path, name + "\\" + e.Name, archive, skipped, stop);
        }
    }

    // Files that are compressed already would only take time
    private static readonly HashSet<string> Packed = new(StringComparer.OrdinalIgnoreCase)
        { ".zip", ".7z", ".rar", ".gz", ".xz", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".mp3", ".m4a", ".aac", ".ogg", ".flac", ".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi", ".docx", ".xlsx", ".pptx", ".mgenc", ".ncenc" };

    private static void AddFile(ZipArchive zip, string path, string name, List<string> skipped, CancellationToken stop)
    {
        stop.ThrowIfCancellationRequested();
        FileStream source;
        try { source = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16, FileOptions.SequentialScan); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { skipped.Add($"{path}: {ex.Message}"); return; }
        using (source)
        {
            var entry = zip.CreateEntry(name.Replace('\\', '/'), Packed.Contains(Path.GetExtension(path)) ? CompressionLevel.NoCompression : CompressionLevel.Optimal);
            var time = File.GetLastWriteTime(SafeCopy.Long(path));
            entry.LastWriteTime = time.Year is >= 1980 and < 2108 ? time : new DateTime(1980, 1, 1); // the range of ZIP
            using var to = entry.Open();
            var buffer = new byte[1 << 18];
            for (int n; (n = source.Read(buffer, 0, buffer.Length)) > 0; stop.ThrowIfCancellationRequested()) to.Write(buffer, 0, n);
        }
    }

    /// <summary>Unpacks into a new folder. Entries that point outside of it, a known trick of harmful archives, are left out.</summary>
    public static List<string> Unpack(string archive, string folder, Func<ZipArchiveEntry, bool>? only = null)
    {
        var skipped = new List<string>();
        var made = new UndoAction { Title = $"{T("Unpack")}: {Path.GetFileName(archive)}" };
        ZipArchive zip;
        try { zip = ZipNames.OpenRead(archive); }
        catch (InvalidDataException) { throw new InvalidDataException(T("This is not a ZIP archive.")); }
        using (zip)
        {
            string root = Path.GetFullPath(folder).TrimEnd('\\') + "\\";
            long needed = zip.Entries.Sum(e => e.Length);
            string disk = Path.GetPathRoot(root) ?? "";
            if (!disk.StartsWith(@"\\", StringComparison.Ordinal) && new DriveInfo(disk).AvailableFreeSpace is var free && free < needed)
                throw new IOException(T("Not enough space: {0} needed, {1} free.", Models.FileEntryItem.FormatBytes(needed), Models.FileEntryItem.FormatBytes(free)));
            // A new folder goes away as a whole. In one that was there before, only what came from the archive
            bool isNew = !Directory.Exists(root);
            void MakeFolder(string path)
            {
                path = path.TrimEnd('\\');
                if (Directory.Exists(path)) return;
                MakeFolder(Path.GetDirectoryName(path)!);
                Directory.CreateDirectory(path);
                if (!isNew) made.Steps.Add(new UndoStep { Kind = UndoStepKind.CreatedFolder, To = path, IsDirectory = true });
            }
            if (isNew)
            {
                Directory.CreateDirectory(root);
                made.Steps.Add(new UndoStep { Kind = UndoStepKind.Made, To = root.TrimEnd('\\'), IsDirectory = true });
            }
            foreach (var entry in zip.Entries)
            {
                if (only != null && !only(entry)) continue;
                try
                {
                    string target = Path.GetFullPath(root + entry.FullName.Replace('/', '\\'));
                    if (!target.StartsWith(root, StringComparison.OrdinalIgnoreCase)) { skipped.Add(entry.FullName); continue; }
                    if (entry.Name.Length == 0) { MakeFolder(target); continue; }
                    MakeFolder(Path.GetDirectoryName(target)!);
                    if (File.Exists(target)) target = TransferService.FreeName(target);
                    entry.ExtractToFile(target, overwrite: false);
                    if (!isNew) made.Steps.Add(new UndoStep { Kind = UndoStepKind.Made, To = target });
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or InvalidDataException)
                {
                    skipped.Add($"{entry.FullName}: {ex.Message}");
                }
            }
        }
        HistoryService.Record(made);
        return skipped;
    }
}
