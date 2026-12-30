using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Principal;
using System.Text;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>
/// Takes things back out of the Recycle Bin. Every deleted file is kept there as "$R…" next to a small
/// "$I…" file with its original path, size and time of deletion.
/// </summary>
public static class RecycleBin
{
    /// <summary>Returns the most recently deleted item with this original path to its place.</summary>
    /// <param name="newer">So many with the same path were deleted after it.</param>
    public static void Restore(string originalPath, int newer = 0)
    {
        if (File.Exists(originalPath) || Directory.Exists(originalPath))
            throw new IOException(T("Something with this name is already there."));

        var found = Entries(Path.GetPathRoot(originalPath) ?? "")
            .Where(x => x.Original.Equals(originalPath, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(x => x.Deleted).Skip(newer).FirstOrDefault();
        if (found.Info == null)
            throw new FileNotFoundException(T("It is no longer in the Recycle Bin."));

        string content = Path.Combine(Path.GetDirectoryName(found.Info)!, "$R" + Path.GetFileName(found.Info).Substring(2));
        Directory.CreateDirectory(Path.GetDirectoryName(originalPath)!);
        if (Directory.Exists(content)) Directory.Move(content, originalPath);
        else File.Move(content, originalPath);
        File.Delete(found.Info);
    }

    private static IEnumerable<(string Info, string Original, long Deleted)> Entries(string root)
    {
        string? user = WindowsIdentity.GetCurrent().User?.Value;
        string bin = Path.Combine(root, "$Recycle.Bin", user ?? "");
        if (user == null || !Directory.Exists(bin)) yield break;
        foreach (string info in Directory.EnumerateFiles(bin, "$I*"))
            if (ReadInfo(info) is { } x) yield return (info, x.Original, x.Deleted);
    }

    private static (string Original, long Deleted)? ReadInfo(string file)
    {
        try
        {
            using var r = new BinaryReader(File.OpenRead(file), Encoding.Unicode);
            long version = r.ReadInt64();
            r.ReadInt64(); // size
            long deleted = r.ReadInt64();
            int chars = version == 2 ? r.ReadInt32() : 260; // Windows 10 and later write the length
            if (chars is <= 0 or > 32768) return null;
            string path = Encoding.Unicode.GetString(r.ReadBytes(chars * 2));
            int end = path.IndexOf('\0');
            return (end >= 0 ? path.Substring(0, end) : path, deleted);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }
}
