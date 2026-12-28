using System.IO;
using System.Text;

namespace MarGibFiles.Git;

/// <summary>A file in two versions.</summary>
public sealed class GitPair
{
    /// <summary>Larger files are not compared here.</summary>
    public const int Largest = 5 << 20;

    /// <summary>Null when there is no such file on this side.</summary>
    public byte[]? Before, After;
    public long SizeBefore, SizeAfter;
    public bool IsTooLarge => SizeBefore > Largest || SizeAfter > Largest;

    /// <summary>Git tells text from the rest by a zero in the first 8000 bytes too.</summary>
    public bool IsBinary => HasZero(Before) || HasZero(After);

    private static bool HasZero(byte[]? bytes) => bytes != null && Array.IndexOf(bytes, (byte)0, 0, Math.Min(bytes.Length, 8000)) >= 0 && !(bytes.Length > 1 && (bytes[0], bytes[1]) is (0xFF, 0xFE) or (0xFE, 0xFF));
}

public sealed partial class GitRepository
{
    /// <summary>The files that differ between two versions. Null stands for the files on the disk, and only one of them can be null.</summary>
    public List<GitChange> Files(string? before, string? after, string path = "")
    {
        var versions = before == null ? new[] { "-R", after! } : after == null ? new[] { before } : new[] { before, after };
        var files = GitChange.ParseRaw(Ask(DiffOptions.Concat(new[] { "--raw", "--numstat", "-z" }).Concat(versions).ToArray()).Paths(path.Length > 0 ? new[] { path } : new string[0]).Run().Text);
        if (before != null && after != null) return files;
        // Git does not compare files that it does not know yet
        foreach (var file in WithNewFiles(Status()).Changes.Where(c => c.IsUntracked && (path.Length == 0 || c.Path == path || c.Path.StartsWith(path + "/", StringComparison.Ordinal))))
            files.Add(before == null ? new GitChange { Path = file.Path, Sign = GitSign.Deleted, IsFolder = file.IsFolder } : file);
        return files.OrderBy(f => f.Path, StringComparer.OrdinalIgnoreCase).ToList();
    }

    /// <summary>Both versions of a file, read together. Null stands for the files on the disk.</summary>
    public GitPair Read(string? before, string? after, GitChange file)
    {
        var pair = new GitPair();
        var asked = new List<(bool IsBefore, string Name)>();
        foreach (bool isBefore in new[] { true, false })
        {
            string? version = isBefore ? before : after;
            string path = isBefore ? file.From ?? file.Path : file.Path;
            if (version != null) { asked.Add((isBefore, version + ":" + path)); continue; }
            var (bytes, size) = OnDisk(path);
            if (isBefore) (pair.Before, pair.SizeBefore) = (bytes, size); else (pair.After, pair.SizeAfter) = (bytes, size);
        }
        if (asked.Count == 0) return pair;
        var call = Ask("cat-file", "--batch").Send(string.Concat(asked.Select(a => a.Name + "\n")));
        call.Most = GitPair.Largest * 2 + 1024;
        var answer = call.Run();
        int at = 0;
        foreach (var (isBefore, name) in asked)
        {
            int end = Array.IndexOf(answer.Bytes, (byte)'\n', at);
            if (end < 0)
            {
                // The first one was so large that the second did not come
                if (isBefore) pair.SizeBefore = SizeOfVersion(name); else pair.SizeAfter = SizeOfVersion(name);
                break;
            }
            var words = Encoding.UTF8.GetString(answer.Bytes, at, end - at).Split(' ');
            at = end + 1;
            if (words.Length < 3 || words[words.Length - 2] != "blob" || !long.TryParse(words[words.Length - 1], out long size)) continue; // missing, or a repository inside
            byte[]? bytes = null;
            if (size <= GitPair.Largest && at + size <= answer.Bytes.Length) Array.Copy(answer.Bytes, at, bytes = new byte[size], 0, (int)size);
            if (isBefore) (pair.Before, pair.SizeBefore) = (bytes, size); else (pair.After, pair.SizeAfter) = (bytes, size);
            if (at + size + 1 > answer.Bytes.Length) at = answer.Bytes.Length; else at += (int)size + 1;
        }
        return pair;
    }

    private long SizeOfVersion(string name)
    {
        var answer = Ask("cat-file", "-s", name).Answer();
        return answer.Code == 0 && long.TryParse(answer.Text.Trim(), out long size) ? size : 0;
    }

    private (byte[]? Bytes, long Size) OnDisk(string path)
    {
        var file = new FileInfo(Place.Full(path));
        if (!file.Exists) return (null, 0);
        if (file.Length > GitPair.Largest) return (null, file.Length);
        using var stream = new FileStream(file.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var all = new MemoryStream();
        stream.CopyTo(all);
        return (all.ToArray(), all.Length);
    }

    /// <summary>A file as it was in a version.</summary>
    public byte[] FileIn(string version, string path) => Ask("cat-file", "blob", version + ":" + path).Run().Bytes;

    /// <summary>The commit that a name stands for, or null.</summary>
    public string? CommitOf(string name)
    {
        string? found = null;
        Search(new GitLogScope(), GitSearchKind.Name, name, CancellationToken.None, id => found = id);
        return found;
    }

    /// <summary>The last commit, or an empty folder before the first one.</summary>
    public string Last() => Base();
}
