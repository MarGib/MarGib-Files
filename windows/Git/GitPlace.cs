using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace MarGibFiles.Git;

/// <summary>Something that was begun in another program and has to be finished there.</summary>
public enum Unfinished { Merge, Rebase, CherryPick, Revert, Bisect }

/// <summary>What is checked out, as far as the program can tell without Git.</summary>
public readonly struct GitHead
{
    public readonly string? Branch;

    /// <summary>Seven signs of the commit that is checked out without a branch.</summary>
    public readonly string? Commit;

    private GitHead(string? branch, string? commit) => (Branch, Commit) = (branch, commit);

    /// <summary>Kept in a way that only Git reads.</summary>
    public bool IsUnknown => Branch == null && Commit == null;

    public static GitHead Parse(byte[] bytes)
    {
        const string heads = "ref: refs/heads/";
        string line = Encoding.UTF8.GetString(bytes).TrimEnd('\r', '\n');
        if (line.StartsWith(heads, StringComparison.Ordinal))
        {
            // A name that cannot exist stands there when branches are kept in the newer way
            string name = line.Substring(heads.Length);
            return name is "" or ".invalid" ? default : new GitHead(name, null);
        }
        return line.Length is 40 or 64 && line.All(Uri.IsHexDigit) ? new GitHead(null, line.Substring(0, 7)) : default;
    }
}

/// <summary>
/// Where a repository is. What a folder is can be told without running Git at all; everything else is asked from
/// the Git of the system, and only after the settings of the repository were looked at.
/// </summary>
public sealed class GitPlace : IEquatable<GitPlace>
{
    /// <summary>Files of a repository that are larger than this are not read by the program itself.</summary>
    private const int Largest = 1 << 20;

    /// <summary>The folder with the files.</summary>
    public readonly string Root;

    /// <summary>Its own data: the branch, what is prepared.</summary>
    public readonly string Own;

    /// <summary>Data shared with other working folders of the same repository: settings, history, hooks.</summary>
    public readonly string Common;

    internal GitPlace(string root, string own, string common) => (Root, Own, Common) = (root, own, common);

    public bool Equals(GitPlace? other) => other != null && Same(Root, other.Root) && Same(Own, other.Own) && Same(Common, other.Common);
    public override bool Equals(object? obj) => Equals(obj as GitPlace);
    public override int GetHashCode() => StringComparer.OrdinalIgnoreCase.GetHashCode(Root);
    private static bool Same(string a, string b) => a.Equals(b, StringComparison.OrdinalIgnoreCase);

    // ── Finding ──

    /// <summary>The repository that a folder is in. Nothing for servers, for network folders and for the insides of ".git".</summary>
    public static GitPlace? Find(string folder)
    {
        if (!IsNear(folder) || Canonical(folder) is not { } path || !IsNear(path)) return null;
        if (path.Split('\\').Any(p => Same(p, ".git"))) return null;
        for (string? at = path; at != null; at = Path.GetDirectoryName(at))
            if (At(at) is { } place) return place;
        return null;
    }

    private static bool IsNear(string path)
    {
        if (path.Length < 3 || path[1] != ':') return false;
        try { return new DriveInfo(path.Substring(0, 1)).DriveType is DriveType.Fixed or DriveType.Removable or DriveType.Ram; }
        catch (ArgumentException) { return false; }
    }

    internal static GitPlace? At(string root)
    {
        const string sign = "gitdir: ";
        string own = Path.Combine(root, ".git");
        try
        {
            if (!Directory.Exists(own))
            {
                if (Read(own) is not { } bytes || Line(bytes) is var line && !line.StartsWith(sign, StringComparison.Ordinal)) return null;
                own = Path.GetFullPath(Path.Combine(root, line.Substring(sign.Length)));
            }
            string common = Read(Path.Combine(own, "commondir")) is { } where ? Path.GetFullPath(Path.Combine(own, Line(where))) : own;
            return Whole(new GitPlace(root, own, common));
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return null; }
    }

    /// <summary>A repository without files of its own, as on a server.</summary>
    internal static GitPlace? Bare(string folder) => Whole(new GitPlace(folder, folder, folder));

    /// <summary>The same signs by which Git knows its folder. It passes over a broken one and goes on to the folders above.</summary>
    private static GitPlace? Whole(GitPlace place)
    {
        if (Read(Path.Combine(place.Own, "HEAD")) is not { } head) return null;
        bool hasHead = Encoding.UTF8.GetString(head).StartsWith("ref: refs/", StringComparison.Ordinal) || GitHead.Parse(head).Commit != null;
        return hasHead && Directory.Exists(Path.Combine(place.Common, "objects")) && Directory.Exists(Path.Combine(place.Common, "refs")) ? place : null;
    }

    /// <summary>Null when the file is not there, is too large, or cannot be read.</summary>
    internal static byte[]? Read(string path)
    {
        try
        {
            var file = new FileInfo(path);
            if (!file.Exists || file.Length > Largest) return null;
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[Largest + 1];
            int size = 0;
            for (int read; size < bytes.Length && (read = stream.Read(bytes, size, bytes.Length - size)) > 0;) size += read;
            if (size > Largest) return null;
            Array.Resize(ref bytes, size);
            return bytes;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { return null; }
    }

    private static string Line(byte[] bytes) => Encoding.UTF8.GetString(bytes).TrimEnd('\r', '\n');

    // ── What is known at once ──

    public GitHead Head => Read(Path.Combine(Own, "HEAD")) is { } bytes ? GitHead.Parse(bytes) : default;

    /// <summary>The settings as far as the program understands them.</summary>
    public GitConfig Config => GitConfig.Parse(Read(Path.Combine(Common, "config")));

    public Unfinished? Unfinished
    {
        get
        {
            foreach (var (name, what) in new[]
            {
                ("rebase-merge", Git.Unfinished.Rebase), ("rebase-apply", Git.Unfinished.Rebase), ("MERGE_HEAD", Git.Unfinished.Merge),
                ("CHERRY_PICK_HEAD", Git.Unfinished.CherryPick), ("REVERT_HEAD", Git.Unfinished.Revert), ("BISECT_LOG", Git.Unfinished.Bisect)
            })
                if (File.Exists(Path.Combine(Own, name)) || Directory.Exists(Path.Combine(Own, name))) return what;
            return null;
        }
    }

    /// <summary>When the server answered for the last time. Git empties the file when it begins, so an empty one means that nothing came.</summary>
    public DateTime? LastFetch => new FileInfo(Path.Combine(Own, "FETCH_HEAD")) is { Exists: true, Length: > 0 } file ? file.LastWriteTime : null;

    /// <summary>The path as Git writes it, from the folder of the repository. The file itself may be missing.</summary>
    public string? Relative(string path)
    {
        string? whole = Directory.Exists(path) ? Canonical(path) : null;
        if (whole == null && Path.GetDirectoryName(path) is { } parent && Canonical(parent) is { } folder) whole = Path.Combine(folder, Path.GetFileName(path));
        if (whole == null) return null;
        if (Same(whole, Root)) return "";
        string start = Root.EndsWith("\\", StringComparison.Ordinal) ? Root : Root + "\\";
        return whole.StartsWith(start, StringComparison.OrdinalIgnoreCase) ? whole.Substring(start.Length).Replace('\\', '/') : null;
    }

    /// <summary>The path on the disk of something in the repository.</summary>
    public string Full(string relative) => relative.Length == 0 ? Root : Path.Combine(Root, relative.Replace('/', '\\'));

    // ── Paths without links, shortened names and letters of a wrong size ──

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint mode, uint flags, IntPtr template);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int GetFinalPathNameByHandleW(SafeFileHandle file, StringBuilder path, int size, int flags);

    /// <summary>Null when it does not exist, and for folders of other computers.</summary>
    internal static string? Canonical(string path)
    {
        const uint shareAll = 7, openExisting = 3, backupSemantics = 0x0200_0000;
        const string start = @"\\?\";
        if (!path.StartsWith(start, StringComparison.Ordinal)) path = path.StartsWith(@"\\", StringComparison.Ordinal) ? path : start + path.Replace('/', '\\');
        using var file = CreateFileW(path, 0, shareAll, IntPtr.Zero, openExisting, backupSemantics, IntPtr.Zero);
        if (file.IsInvalid) return null;
        var name = new StringBuilder(1024);
        int length = GetFinalPathNameByHandleW(file, name, name.Capacity, 0);
        if (length > name.Capacity)
        {
            name.Capacity = length;
            length = GetFinalPathNameByHandleW(file, name, name.Capacity, 0);
        }
        string found = name.ToString();
        return length <= 0 || !found.StartsWith(start, StringComparison.Ordinal) || found.StartsWith(start + "UNC", StringComparison.Ordinal) ? null : found.Substring(start.Length);
    }
}
