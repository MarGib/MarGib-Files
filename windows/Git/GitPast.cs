using System.IO;
using System.Security.Cryptography;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Git;

/// <summary>
/// Which version of a repository a path of a panel leads to: "git://C%3A%5CWork:3f2a…:v2.1/posts". It is bound to the commit and
/// not to the name of a branch or a tag, so what is shown never changes; the name is only for people.
/// </summary>
public sealed class GitPast
{
    public const string Scheme = "git://";
    public readonly string Root, Id, Label;

    public GitPast(string root, string id, string label) => (Root, Id, Label) = (root, id, label);

    /// <summary>The beginning of all paths in this version, without a slash at the end.</summary>
    public string Key => $"{Scheme}{Uri.EscapeDataString(Root)}:{Id}:{Uri.EscapeDataString(Label)}";
    public string PathOf(string inside) => Key + "/" + inside.Trim('/');

    /// <summary>The path in the repository, without a slash at its beginning.</summary>
    public static string Inside(string path) => path.IndexOf('/', Scheme.Length) is > 0 and var at ? path.Substring(at).Trim('/') : "";

    public static GitPast? From(string path)
    {
        if (!path.StartsWith(Scheme, StringComparison.Ordinal)) return null;
        var parts = path.Substring(Scheme.Length).Split('/')[0].Split(':');
        if (parts.Length != 3 || parts[1].Length is not (40 or 64) || !parts[1].All(c => c is (>= '0' and <= '9') or (>= 'a' and <= 'f'))) return null;
        string root = Uri.UnescapeDataString(parts[0]);
        // Only a whole path: another one would depend on where this program was started
        return root.Length > 2 && (root[1] == ':' && root[2] == '\\' || root.StartsWith(@"\\", StringComparison.Ordinal)) ? new GitPast(root, parts[1], Uri.UnescapeDataString(parts[2])) : null;
    }
}

/// <summary>A file or a folder in a version.</summary>
public sealed class GitEntry
{
    private const int Folder = 0x4000, Link = 0xA000, Submodule = 0xE000; // 040000, 120000 and 160000 in the numbers of Git
    private int _mode;

    /// <summary>The mark of its content.</summary>
    public string Id = "";

    /// <summary>With the folders on the way, divided by slashes.</summary>
    public string Path = "";
    public long Size;

    public string Name => Path.Substring(Path.LastIndexOf('/') + 1);
    public bool IsFolder => _mode is Folder or Submodule;
    public bool IsLink => _mode == Link;

    /// <summary>A repository of its own, of which only the number of a commit is kept.</summary>
    public bool IsSubmodule => _mode == Submodule;

    /// <summary>A line of "git ls-tree -l -z". Null also for names that Git itself refuses to write to a disk.</summary>
    internal static GitEntry? Parse(string line)
    {
        int tab = line.IndexOf('\t');
        if (tab < 0) return null;
        var words = line.Substring(0, tab).Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
        if (words.Length != 4) return null;
        string path = line.Substring(tab + 1);
        if (!path.Split('/').All(IsAllowed)) return null;
        return new GitEntry { _mode = Convert.ToInt32(words[0], 8), Id = words[2], Size = long.TryParse(words[3], out long size) ? size : 0, Path = path };
    }

    /// <summary>Windows takes ".git " and "git~1" for the folder with the settings of a repository as well.</summary>
    public static bool IsAllowed(string name)
    {
        string bare = name.Split(':', '\\')[0].TrimEnd(' ', '.').ToLowerInvariant();
        return name.Length > 0 && bare.Length > 0 && bare is not (".git" or "git~1");
    }
}

/// <summary>Reads the content of files from the repository, one after another and with one program for all of them.</summary>
public sealed class GitContents : IDisposable
{
    /// <summary>How the content that Git LFS keeps on a server is described in the repository.</summary>
    private static readonly byte[] Lfs = Encoding.ASCII.GetBytes("version https://git-lfs.github.com/spec/v1");

    private readonly ChildProcess _git;
    private readonly byte[] _part = new byte[1 << 16];
    private int _at, _size;

    internal GitContents(ChildProcess git) => _git = git;

    /// <summary>Something went wrong in the middle, so nothing more can be read.</summary>
    public bool IsBroken { get; private set; }

    /// <summary>Whether a content is only the description of a file that is somewhere else.</summary>
    public static bool IsLfs(byte[] start) => start.Length >= Lfs.Length && start.Take(Lfs.Length).SequenceEqual(Lfs);

    private bool Fill() => _at < _size || (_at = 0) + (_size = _git.Output!.Read(_part, 0, _part.Length)) > 0;

    /// <summary>Gives the content in pieces. False when the repository does not have it.</summary>
    /// <param name="took">May throw to stop, and then nothing more can be read from here.</param>
    public bool Read(string id, Action<byte[], int, int> took)
    {
        if (IsBroken) throw new EndOfStreamException();
        IsBroken = true;
        var question = Encoding.ASCII.GetBytes(id + "\n");
        _git.Input.Write(question, 0, question.Length);
        _git.Input.Flush();
        var line = new StringBuilder();
        while (Fill() && _part[_at++] is var b && b != '\n') line.Append((char)b);
        // "3f2a… blob 120", or "3f2a… missing"
        var words = line.ToString().Split(' ');
        if (words.Length != 3 || !long.TryParse(words[2], out long left))
        {
            if (words.Length != 2) throw new EndOfStreamException();
            return IsBroken = false;
        }
        for (; left > 0;)
        {
            if (!Fill()) throw new EndOfStreamException();
            int count = (int)Math.Min(left, _size - _at);
            took(_part, _at, count);
            _at += count;
            left -= count;
        }
        if (!Fill()) throw new EndOfStreamException();
        _at++; // the end of a line after the content
        IsBroken = false;
        return true;
    }

    public void Dispose() => _git.Dispose();
}

public sealed partial class GitRepository
{
    /// <summary>One commit, or null when it is not in the repository.</summary>
    public GitCommit? Commit(string id)
    {
        var answer = Ask("log", "--max-count=1", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z", "--format=" + GitCommit.Fields, id, "--").Answer();
        return answer.Code == 0 ? GitCommit.Parse(answer.Text).FirstOrDefault() : null;
    }

    /// <summary>What is in a folder of a version, or in all folders below it as well. Null when there was no such folder.</summary>
    public List<GitEntry>? FilesAt(string id, string folder, bool isDeep, CancellationToken cancel)
    {
        var arguments = new List<string> { "ls-tree", "-l", "-z", "--full-tree" };
        if (isDeep) arguments.AddRange(new[] { "-r", "-t" });
        arguments.Add($"{id}:{folder}");
        var call = Ask(arguments.ToArray());
        call.Cancel = cancel;
        var answer = call.Answer();
        if (answer.Code != 0) return folder.Length > 0 && GitProgram.ReasonOf(answer.Errors) == GitReason.Unknown ? null : throw answer.Problem();
        var found = answer.Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries).Select(GitEntry.Parse).OfType<GitEntry>().ToList();
        if (folder.Length > 0) foreach (var entry in found) entry.Path = folder + "/" + entry.Path;
        return found;
    }

    public GitContents Contents() => new(Ask("cat-file", "--batch").Open(answers: true));

    /// <summary>The mark that Git gives to a content. Its length has to be known at the beginning.</summary>
    /// <param name="turns">CR LF counts as LF, because Git may have stored a text with other ends of lines.</param>
    public static string MarkOf(Stream content, long length, bool turns, bool isLong, CancellationToken cancel)
    {
        using HashAlgorithm hash = isLong ? SHA256.Create() : SHA1.Create();
        var start = Encoding.ASCII.GetBytes($"blob {length}\0");
        hash.TransformBlock(start, 0, start.Length, null, 0);
        ReadAll(content, turns, cancel, (bytes, count) => hash.TransformBlock(bytes, 0, count, null, 0));
        hash.TransformFinalBlock(start, 0, 0);
        return string.Concat(hash.Hash.Select(b => b.ToString("x2")));
    }

    /// <returns>How many bytes went on.</returns>
    internal static long ReadAll(Stream from, bool turns, CancellationToken cancel, Action<byte[], int> took)
    {
        byte[] part = new byte[1 << 16], sent = new byte[(1 << 16) + 1];
        long all = 0;
        bool waits = false; // a CR was the last sign, and nobody knows yet what follows
        for (int count; (count = from.Read(part, 0, part.Length)) > 0;)
        {
            cancel.ThrowIfCancellationRequested();
            if (!turns) { took(part, count); all += count; continue; }
            int to = 0;
            for (int i = 0; i < count; i++)
            {
                if (waits && part[i] != '\n') sent[to++] = (byte)'\r';
                waits = part[i] == '\r';
                if (!waits) sent[to++] = part[i];
            }
            took(sent, to);
            all += to;
        }
        if (waits) { took(new[] { (byte)'\r' }, 1); all++; }
        return all;
    }

    /// <summary>Whether a file on the disk is the one of a version, whatever its date is.</summary>
    public static GitLikeness Compare(GitEntry entry, string file, CancellationToken cancel)
    {
        using var content = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        bool isLong = entry.Id.Length == 64;
        if (content.Length == entry.Size) return MarkOf(content, entry.Size, false, isLong, cancel) == entry.Id ? GitLikeness.Same : GitLikeness.Different;
        if (content.Length < entry.Size || ReadAll(content, true, cancel, (_, _) => { }) != entry.Size) return GitLikeness.Different;
        content.Position = 0;
        return MarkOf(content, entry.Size, true, isLong, cancel) == entry.Id ? GitLikeness.LineEnds : GitLikeness.Different;
    }
}

public enum GitLikeness { Different, Same, LineEnds }
