using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Backups;

/// <summary>A file that can be brought back from a cloud.</summary>
public sealed class BackupPiece
{
    /// <summary>The name of a source and the path in it, with slashes.</summary>
    public string Path = "";

    /// <summary>Where it lies in the cloud.</summary>
    public string File = "";
    public long Size;
    public bool IsFar;

    /// <summary>When it was replaced; null for the latest copy.</summary>
    public DateTime? Until;
}

/// <summary>What one copy has replaced.</summary>
public sealed class BackupStamp
{
    public DateTime At;
    public string Folder = "";
    public int Files;
    public long Size;
}

/// <summary>The earlier versions in a cloud, and the way back.</summary>
public static class BackupPast
{
    private static DateTime? MomentOf(string stamp) => DateTime.TryParseExact(stamp, BackupCopy.TimeFormat, CultureInfo.InvariantCulture, DateTimeStyles.None, out var at) ? at : null;

    /// <summary>The copies that have replaced something, the newest first, without looking into them.</summary>
    public static List<BackupStamp> Stamps(Backup backup, BackupTarget target)
    {
        string top = backup.EarlierOf(target);
        if (!Directory.Exists(SafeCopy.Long(top))) return new List<BackupStamp>();
        return Read(top).Where(e => e.IsDirectory).Select(e => (At: MomentOf(e.Name), e.Name)).Where(e => e.At != null)
            .Select(e => new BackupStamp { At = e.At!.Value, Folder = Path.Combine(top, e.Name) }).OrderByDescending(s => s.At).ToList();
    }

    /// <summary>With the number and the size of the files.</summary>
    public static List<BackupStamp> Measured(Backup backup, BackupTarget target, CancellationToken cancel)
    {
        var all = Stamps(backup, target);
        foreach (var stamp in all) foreach (var (_, e) in Walk(stamp.Folder, "", cancel)) { stamp.Files++; stamp.Size += e.Size; }
        return all;
    }

    /// <summary>The files as they were before the copy of that moment; without one, the latest copy.</summary>
    public static List<BackupPiece> AsOf(Backup backup, BackupTarget target, WebBooks books, DateTime? before, CancellationToken cancel)
    {
        var all = new Dictionary<string, BackupPiece>(StringComparer.OrdinalIgnoreCase);
        var copied = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        foreach (var s in books.AllSent) copied[s.Key] = s.Value.At > DateTime.MinValue ? s.Value.At.ToLocalTime() : DateTime.MinValue;
        string top = backup.BaseOf(target);
        foreach (var source in Read(top).Where(e => e.IsDirectory && !e.Name.Equals(backup.Earlier, StringComparison.OrdinalIgnoreCase)))
            foreach (var (path, e) in Walk(Path.Combine(top, source.Name), source.Name, cancel))
                // A file that came with that copy was not there before
                if (Shown(path) is { } shown && !(before is { } moment && copied.TryGetValue(WebNames.KeyOf(shown), out var at) && at >= moment))
                    all[WebNames.KeyOf(shown)] = new BackupPiece { Path = shown, File = Path.Combine(top, path.Replace('/', '\\')), Size = e.Size, IsFar = e.IsCloudOnly || target.IsDisk };
        if (before != null)
            // The oldest one that was replaced since then is the one that stood there at that time
            foreach (var stamp in Stamps(backup, target).Where(s => s.At >= before))
                foreach (var (path, e) in Walk(stamp.Folder, "", cancel))
                    if (Shown(path) is { } shown) all[WebNames.KeyOf(shown)] = new BackupPiece { Path = shown, File = Path.Combine(stamp.Folder, path.Replace('/', '\\')), Size = e.Size, IsFar = e.IsCloudOnly || target.IsDisk, Until = stamp.At };
        return all.Values.OrderBy(p => p.Path, StringComparer.CurrentCultureIgnoreCase).ToList();

        string? Shown(string path) => !backup.IsEncrypted ? path : path.EndsWith(Encryption.Extension, StringComparison.OrdinalIgnoreCase) ? path.Substring(0, path.Length - Encryption.Extension.Length) : null;
    }

    /// <summary>Copies the files into a new folder. What is not on this computer comes from the account.</summary>
    /// <returns>What could not be brought back, and why.</returns>
    public static List<(string Path, string Why)> Restore(IEnumerable<BackupPiece> pieces, string folder, string? password, Action<long>? moved, CancellationToken cancel)
    {
        var problems = new List<(string, string)>();
        Directory.CreateDirectory(SafeCopy.Long(folder));
        foreach (var piece in pieces)
        {
            cancel.ThrowIfCancellationRequested();
            string to = Path.Combine(folder, piece.Path.Replace('/', '\\'));
            try
            {
                Directory.CreateDirectory(SafeCopy.Long(Path.GetDirectoryName(to)!));
                if (password == null) SafeCopy.Copy(piece.File, to, replace: false, verify: false, null, cancel);
                else
                {
                    if (File.Exists(SafeCopy.Long(to))) throw new IOException(LocalizationService.T("A file with this name has appeared in the meantime."));
                    Encryption.Decrypt(SafeCopy.Long(piece.File), SafeCopy.Long(to), password);
                    File.SetLastWriteTimeUtc(SafeCopy.Long(to), File.GetLastWriteTimeUtc(SafeCopy.Long(piece.File)));
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException) { Services.ProblemLog.Error("cloud", ex, piece.File, to); problems.Add((piece.Path, ex.Message)); }
            moved?.Invoke(piece.Size);
        }
        return problems;
    }

    /// <summary>Deletes earlier versions for good. The current copies stay.</summary>
    public static void Clear(Backup backup, BackupTarget target, IEnumerable<BackupStamp> stamps, CancellationToken cancel)
    {
        string top = backup.EarlierOf(target);
        foreach (var stamp in stamps)
        {
            cancel.ThrowIfCancellationRequested();
            if (!stamp.Folder.StartsWith(top + "\\", StringComparison.OrdinalIgnoreCase) || MomentOf(Path.GetFileName(stamp.Folder)) == null || SafeCopy.IsLink(stamp.Folder)) continue;
            Directory.Delete(SafeCopy.Long(stamp.Folder), recursive: true);
        }
    }

    private static List<DirectoryEntry> Read(string folder)
    {
        try { return DirectoryReader.Read(folder); }
        catch (Win32Exception ex) { throw new IOException(ex.Message, ex); }
    }

    private static IEnumerable<(string Path, DirectoryEntry Entry)> Walk(string folder, string shown, CancellationToken cancel)
    {
        var left = new Stack<string>();
        left.Push("");
        while (left.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            string at = left.Pop();
            foreach (var e in Read(Path.Combine(folder, at.Replace('/', '\\'))))
            {
                string path = WebNames.Join(at, e.Name);
                if (e.IsDirectory) { if (!e.IsLink) left.Push(path); }
                else if (!e.Name.EndsWith(SafeCopy.PartSuffix, StringComparison.OrdinalIgnoreCase) && !e.Name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) yield return (shown.Length == 0 ? path : shown + "/" + path, e);
            }
        }
    }
}
