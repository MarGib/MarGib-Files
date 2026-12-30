using System.IO;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Git;

/// <summary>A file that was found, or one place in it.</summary>
public sealed class GitHit
{
    /// <summary>So much of a line is shown, and so much of it before the place that was found.</summary>
    internal const int Shown = 300, Before = 60;

    /// <summary>From the folder of the repository.</summary>
    public string Path = "";

    /// <summary>Of a file in a version; on the disk everybody can ask for it.</summary>
    public long Size = -1;

    /// <summary>From one, and zero when only the name was looked for.</summary>
    public int Line;

    /// <summary>In signs, from zero.</summary>
    public int Column;
    public string Text = "";

    internal static GitHit At(string path, int line, int column, byte[] bytes)
    {
        string text = Encoding.UTF8.GetString(bytes);
        column = Encoding.UTF8.GetString(bytes, 0, Math.Min(column, bytes.Length)).Length;
        int start = text.Length - text.TrimStart().Length, from = column > start + Shown / 2 ? column - Before : Math.Min(start, column);
        if (from > 0 && char.IsLowSurrogate(text[from])) from--;
        string shown = text.Substring(from, Math.Min(Shown, text.Length - from)).TrimEnd();
        return new GitHit { Path = path, Line = line, Column = column, Text = from > start ? "…" + shown : shown };
    }
}

public sealed partial class GitRepository
{
    /// <summary>
    /// Looks in the files that Git takes care of, on the disk or in a version of the past. Without a commit new files count
    /// too, but not those that Git passes over.
    /// </summary>
    /// <param name="folder">From the folder of the repository; empty for all.</param>
    /// <param name="fits">Gets the name of a file and its size, which is below zero when nobody knows it yet.</param>
    /// <param name="text">Empty to look only for names.</param>
    /// <param name="found">False when there is enough.</param>
    public void Search(string? commit, string folder, Func<string, long, bool> fits, string text, Func<GitHit, bool> found, CancellationToken cancel)
    {
        if (text.Length == 0) SearchNames(commit, folder, fits, found, cancel);
        else SearchText(commit, folder, fits, text, found, cancel);
    }

    private long SizeOnDisk(string path)
    {
        try { return new FileInfo(System.IO.Path.Combine(Place.Root, path.Replace('/', '\\'))) is { Exists: true } file ? file.Length : -1; }
        catch (Exception ex) when (ex is IOException or ArgumentException or NotSupportedException or UnauthorizedAccessException) { return -1; }
    }

    private static string NameOf(string path) => path.Substring(path.LastIndexOf('/') + 1);

    private void SearchNames(string? commit, string folder, Func<string, long, bool> fits, Func<GitHit, bool> found, CancellationToken cancel)
    {
        if (commit != null)
        {
            foreach (var entry in FilesAt(commit, folder, true, cancel) ?? new())
                if (!entry.IsFolder && fits(entry.Name, entry.Size) && !found(new GitHit { Path = entry.Path, Size = entry.Size })) return;
            return;
        }
        var call = Ask("ls-files", "-z", "--cached", "--others", "--exclude-standard").Paths(new[] { folder });
        call.Cancel = cancel;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (string path in call.Run().Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries))
        {
            cancel.ThrowIfCancellationRequested();
            // A file with a conflict is named once for each side, and what was deleted is still known to Git
            if (seen.Add(path) && fits(NameOf(path), -1) && SizeOnDisk(path) is >= 0 and var size && fits(NameOf(path), size) && !found(new GitHit { Path = path, Size = size })) return;
        }
    }

    private void SearchText(string? commit, string folder, Func<string, long, bool> fits, string text, Func<GitHit, bool> found, CancellationToken cancel)
    {
        // In a version the sizes are asked for before, all at once
        var sizes = commit == null ? null : FilesAt(commit, folder, true, cancel)?.Where(e => !e.IsFolder && fits(e.Name, e.Size)).ToDictionary(e => e.Path, e => e.Size, StringComparer.Ordinal);
        if (commit != null && sizes is not { Count: > 0 }) return;
        var arguments = new List<string> { "grep", "-n", "--column", "-I", "-z", "-F", "-i", "--no-color", "--no-textconv" };
        if (commit == null) arguments.Add("--untracked");
        arguments.AddRange(new[] { "-e", text });
        if (commit != null) arguments.Add(commit);
        using var git = Ask(arguments.ToArray()).Paths(new[] { folder }).Open();
        using var stop = cancel.Register(git.Stop);
        var from = new BufferedStream(git.Output, 1 << 16);
        string? last = null;
        long size = -1;
        bool isWanted = false;
        while (Part(from, 0) is { } name)
        {
            string path = Encoding.UTF8.GetString(name);
            // The name of the version comes first, and a file can have a colon in its name too
            if (commit != null && path.StartsWith(commit + ":", StringComparison.Ordinal)) path = path.Substring(commit.Length + 1);
            int.TryParse(Encoding.ASCII.GetString(Part(from, 0) ?? new byte[0]), out int line);
            int.TryParse(Encoding.ASCII.GetString(Part(from, 0) ?? new byte[0]), out int column);
            var words = Part(from, (byte)'\n') ?? new byte[0];
            if (path != last)
            {
                last = path;
                isWanted = sizes == null ? fits(NameOf(path), size = SizeOnDisk(path)) : sizes.TryGetValue(path, out size);
            }
            if (!isWanted) continue;
            var hit = GitHit.At(path, line, Math.Max(0, column - 1), words);
            hit.Size = size;
            if (!found(hit)) return;
        }
        cancel.ThrowIfCancellationRequested();
        // One without any words is how Git says that there is nothing
        if (git.Result() is { Code: not 0, Err: { Length: > 0 } errors }) throw GitProgram.Problem(errors);
    }

    /// <summary>The next part up to a sign, or null at the end.</summary>
    private static byte[]? Part(Stream from, byte end)
    {
        var part = new MemoryStream();
        int b;
        while ((b = from.ReadByte()) >= 0 && b != end) part.WriteByte((byte)b);
        return b < 0 && part.Length == 0 ? null : part.ToArray();
    }
}
