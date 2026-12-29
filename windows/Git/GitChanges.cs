using System.IO;
using System.Text;

namespace MarGibFiles.Git;

public enum LineKind
{
    Same,
    Added,
    Removed,
    /// <summary>Between two parts: equal lines that are not shown.</summary>
    Gap,
    /// <summary>Only side by side: the other side has a line here and this one has not.</summary>
    None
}

public sealed class DiffLine
{
    public LineKind Kind;

    /// <summary>Numbers from 1.</summary>
    public int? Old, New;
    public string Text = "";

    /// <summary>Words that differ from those in the line of the other version.</summary>
    public List<(int Start, int Length)>? Marks;

    /// <summary>In a gap: the lines that are not shown, and the name under which they can be opened.</summary>
    public List<string>? Hidden;
    public int Fold;
}

public sealed class GitDiff
{
    /// <summary>A view of changes stops at the first of these.</summary>
    internal const int MostLines = 5000, MostBytes = 2 << 20;

    public List<DiffLine> Lines = new();
    public bool IsBinary;

    /// <summary>There is more than is shown.</summary>
    public bool IsCut;

    /// <summary>The output of "git diff" for one file.</summary>
    public static GitDiff Parse(byte[] bytes)
    {
        var diff = new GitDiff();
        // Lines that are still to come in this part, before and after
        int oldLeft = 0, newLeft = 0, old = 0, now = 0;
        var lines = Decode(bytes).Split('\n');
        for (int i = 0; i < lines.Length; i++)
        {
            string line = lines[i];
            if (i == lines.Length - 1 && line.Length == 0) break;
            if (diff.Lines.Count >= MostLines)
            {
                diff.IsCut = true;
                break;
            }
            if (oldLeft <= 0 && newLeft <= 0)
            {
                if (Part(line) is { } part)
                {
                    (old, oldLeft, now, newLeft) = part;
                    if (diff.Lines.Count > 0) diff.Lines.Add(new DiffLine { Kind = LineKind.Gap });
                }
                else if (line.StartsWith("Binary files ", StringComparison.Ordinal)) diff.IsBinary = true;
                continue;
            }
            LineKind? kind = line.Length == 0 ? null : line[0] switch { ' ' => LineKind.Same, '+' => LineKind.Added, '-' => LineKind.Removed, _ => null };
            if (kind is not { } known) continue; // "\ No newline at end of file"
            var next = new DiffLine { Kind = known, Text = line.Substring(1) };
            if (known != LineKind.Added) (next.Old, oldLeft) = (old++, oldLeft - 1);
            if (known != LineKind.Removed) (next.New, newLeft) = (now++, newLeft - 1);
            diff.Lines.Add(next);
        }
        return diff;
    }

    /// <summary>"@@ -12,7 +12,9 @@", where a missing length is one line.</summary>
    internal static (int, int, int, int)? Part(string line)
    {
        var words = line.Split(' ');
        if (words.Length < 4 || words[0] != "@@") return null;
        static (int, int)? Range(string word, char sign)
        {
            if (word.Length < 2 || word[0] != sign) return null;
            var parts = word.Substring(1).Split(',');
            int count = 1;
            return int.TryParse(parts[0], out int start) && (parts.Length == 1 || int.TryParse(parts[1], out count)) ? (start, count) : null;
        }
        return Range(words[1], '-') is var (a, b) && Range(words[2], '+') is var (c, d) ? (a, b, c, d) : null;
    }

    /// <summary>A whole file as new.</summary>
    internal static GitDiff Added(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var bytes = new byte[Math.Min(file.Length, MostBytes)];
        int size = 0;
        for (int read; size < bytes.Length && (read = file.Read(bytes, size, bytes.Length - size)) > 0;) size += read;
        Array.Resize(ref bytes, size);
        // Git tells text from the rest by a zero in the first 8000 bytes too
        if (Array.IndexOf(bytes, (byte)0, 0, Math.Min(size, 8000)) >= 0) return new GitDiff { IsBinary = true };
        var lines = Decode(bytes).Split('\n');
        int count = lines[lines.Length - 1].Length == 0 ? lines.Length - 1 : lines.Length;
        return new GitDiff
        {
            Lines = lines.Take(Math.Min(count, MostLines)).Select((text, i) => new DiffLine { Kind = LineKind.Added, New = i + 1, Text = text }).ToList(),
            IsCut = file.Length > size || count > MostLines
        };
    }

    /// <summary>Texts that are not UTF-8 are read as Windows writes them in this country.</summary>
    private static string Decode(byte[] bytes)
    {
        // The end may be in the middle of a character
        int end = bytes.Length;
        for (int i = 1; i <= 3 && i <= bytes.Length; i++)
        {
            byte b = bytes[bytes.Length - i];
            if (b >= 0xC0) end = bytes.Length - i;
            if (b is < 0x80 or >= 0xC0) break;
        }
        try { new UTF8Encoding(false, true).GetCharCount(bytes, 0, end); }
        catch (DecoderFallbackException) { return Encoding.Default.GetString(bytes); }
        return Encoding.UTF8.GetString(bytes);
    }
}

/// <summary>Why a new file should not be recorded without a thought.</summary>
public enum GitDoubt
{
    /// <summary>It may hold a password or a key.</summary>
    Secret,
    /// <summary>Something in it looks like a key.</summary>
    Key,
    Large,
    /// <summary>A repository of its own, or a folder with very many files.</summary>
    Folder
}

/// <summary>Puts files into the Recycle Bin and takes them out again.</summary>
public interface IGitBin
{
    /// <summary>Fails when the file could not be brought back later.</summary>
    void Put(string path);
    void Restore(string path);
}

public sealed partial class GitRepository
{
    /// <summary>GitHub refuses files over 100 MB, and even half of it is rarely meant.</summary>
    private const long LargeFile = 50 << 20;

    /// <summary>Options that keep Git from running programs for a comparison.</summary>
    private static readonly string[] DiffOptions = { "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--ignore-submodules=dirty", "--submodule=short" };

    private static readonly string[] SecretStarts = { ".env", "id_rsa", "id_ed25519" }, SecretEnds = { ".pem", ".key", ".p12", ".pfx" };

    /// <summary>Names of files that hold passwords and keys.</summary>
    public static bool IsSecret(string name) =>
        SecretStarts.Any(s => name.StartsWith(s, StringComparison.OrdinalIgnoreCase)) || SecretEnds.Any(s => name.EndsWith(s, StringComparison.OrdinalIgnoreCase));

    /// <summary>Known files are chosen from the start, new ones only without a doubt.</summary>
    public GitDoubt? DoubtAbout(GitChange change)
    {
        if (!change.IsUntracked) return null;
        if (change.IsFolder) return GitDoubt.Folder;
        if (IsSecret(change.Path.Substring(change.Path.LastIndexOf('/') + 1))) return GitDoubt.Secret;
        return SizeOf(change.Path) >= LargeFile ? GitDoubt.Large : null;
    }

    private long SizeOf(string path)
    {
        var file = new FileInfo(Place.Full(path));
        return file.Exists ? file.Length : 0;
    }

    /// <summary>The last commit, or nothing at all before the first one.</summary>
    private string Base()
    {
        var answer = Ask("rev-parse", "--quiet", "--verify", "HEAD^{commit}").Answer();
        return answer.Code switch { 0 => "HEAD", 1 => Nothing(), _ => throw answer.Problem() };
    }

    /// <summary>The name of an empty folder, which depends on the kind of the repository.</summary>
    private string Nothing() => Ask("hash-object", "-t", "tree", "--stdin").Run().Text.Trim();

    /// <summary>The changes of a file that is too large to be read whole, as Git tells them. Null stands for the files on the disk.</summary>
    public GitDiff Diff(string? before, string? after, GitChange change)
    {
        if (change.IsUntracked) return change.IsFolder ? new GitDiff() : GitDiff.Added(Place.Full(change.Path));
        var versions = before == null ? new[] { "-R", after! } : after == null ? new[] { before } : new[] { before, after };
        var call = Ask(DiffOptions.Concat(new[] { "--unified=3" }).Concat(versions).ToArray()).Paths(change.Paths);
        call.Most = GitDiff.MostBytes;
        var answer = call.Run();
        var diff = GitDiff.Parse(answer.Bytes);
        diff.IsCut |= answer.IsCut;
        return diff;
    }

    /// <summary>Records the chosen files, whole. What another program has prepared and is not chosen stays prepared.</summary>
    public void Commit(string message, IReadOnlyCollection<GitChange> changes)
    {
        CheckFinished();
        // Without paths Git would take everything
        if (changes.Count == 0 || message.Trim().Length == 0) throw new GitException(GitReason.Unknown);
        var added = changes.Where(c => c.IsUntracked).Select(c => c.Path).ToList();
        try
        {
            if (added.Count > 0) Act(new[] { "add", "--intent-to-add" }.Concat(FromInput).ToArray()).SendPaths(added).Run();
            // Without the first option Git makes up an address from the name of the computer
            Recorded(GitOperation.Commit, () => Act(new[] { "-c", "user.useConfigOnly=true", "commit", "--quiet", "--only", "--cleanup=whitespace", "--message=" + message.Replace("\r\n", "\n") }.Concat(FromInput).ToArray())
                .SendPaths(changes.SelectMany(c => c.Paths)).Run());
        }
        catch
        {
            Forget(added);
            throw;
        }
    }

    /// <summary>Makes files unknown to Git again.</summary>
    private void Forget(List<string> added)
    {
        if (added.Count == 0) return;
        try { Act(new[] { "reset", "--quiet" }.Concat(FromInput).ToArray()).SendPaths(added).Answer(); }
        catch (Exception ex) when (ex is GitException or IOException) { }
    }

    /// <summary>The name and the address that commits will carry; null when Git does not know who records.</summary>
    public string? Author()
    {
        var answer = Ask("-c", "user.useConfigOnly=true", "var", "GIT_AUTHOR_IDENT").Answer();
        int end = answer.Text.LastIndexOf('>');
        return answer.Code == 0 && end > 0 ? answer.Text.Substring(0, end + 1) : null;
    }

    /// <summary>Only for this repository.</summary>
    public void SetAuthor(string name, string email)
    {
        Act("config", "--local", "user.name", name.Trim()).Run();
        Act("config", "--local", "user.email", email.Trim()).Run();
    }

    /// <summary>Whether there is a last version to go back to.</summary>
    public static bool CanRestore(GitChange change) => change.Sign != GitSign.New && !change.IsFolder;

    /// <summary>
    /// Puts back the last version of files. The present ones go to the Recycle Bin first; when one cannot, nothing
    /// changes. Gives back the paths that are now in the Recycle Bin.
    /// </summary>
    public List<string> Restore(IEnumerable<GitChange> changes, IGitBin bin)
    {
        var chosen = changes.Where(CanRestore).ToList();
        var moved = new List<string>();
        if (chosen.Count == 0) return moved;
        Check(GitAccess.Change);
        try
        {
            foreach (string path in chosen.Select(c => Place.Full(c.Path)).Where(File.Exists))
            {
                bin.Put(path);
                moved.Add(path);
            }
            Act(new[] { "restore", "--source=HEAD", "--staged", "--worktree" }.Concat(FromInput).ToArray()).SendPaths(chosen.SelectMany(c => c.Paths)).Run();
            return moved;
        }
        catch
        {
            foreach (string path in moved)
                try { bin.Restore(path); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            throw;
        }
    }
}
