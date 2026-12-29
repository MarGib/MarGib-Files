using System.IO;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Git;

/// <summary>Which commits a history shows.</summary>
public sealed class GitLogScope
{
    /// <summary>The whole name of a branch or a tag, "HEAD", or null for everything.</summary>
    public string? Reference;

    /// <summary>A file or a folder; empty for the whole repository.</summary>
    public string Path = "";
    public bool IsFile;

    /// <summary>Only commits of the person with this address.</summary>
    public string Email = "";

    /// <summary>Commits that were left out would leave holes in a graph.</summary>
    public bool HasGraph => Path.Length == 0 && Email.Length == 0;
}

public enum GitSearchKind
{
    /// <summary>The words about a commit and its author.</summary>
    Words,
    /// <summary>Lines that came or went.</summary>
    Content,
    /// <summary>An identifier, a branch or a tag.</summary>
    Name
}

/// <summary>
/// The commits of a repository, read as far as they are needed. Git works on in the background and waits when it is far
/// ahead, so nothing is counted twice however long the history is.
/// </summary>
public sealed class GitLogReader : IDisposable
{
    private readonly ChildProcess _git;
    private readonly object _reading = new(), _life = new();
    private readonly byte[] _part = new byte[1 << 16];
    private readonly List<byte> _line = new();
    private int _at, _size;
    private bool _isStopped, _isGone;

    internal GitLogReader(ChildProcess git) => _git = git;

    /// <summary>Everything was read.</summary>
    public bool IsAtEnd { get; private set; }

    /// <summary>Waits for Git, so it is called in the background.</summary>
    public List<GitCommit> Read(int count)
    {
        var commits = new List<GitCommit>();
        while (commits.Count < count && Next() is { } line)
            if (GitCommit.ParseLine(line) is { } commit) commits.Add(commit);
        return commits;
    }

    /// <summary>The next piece of the output up to a zero, or null at the end.</summary>
    internal string? Next()
    {
        lock (_reading)
        {
            while (!IsAtEnd && !_isStopped)
            {
                int end = Array.IndexOf(_part, (byte)0, _at, _size - _at);
                for (int i = _at; i < (end < 0 ? _size : end); i++) _line.Add(_part[i]);
                _at = end < 0 ? _size : end + 1;
                if (end >= 0)
                {
                    string text = Encoding.UTF8.GetString(_line.ToArray());
                    _line.Clear();
                    return text;
                }
                try { (_at, _size) = (0, _git.Output!.Read(_part, 0, _part.Length)); }
                catch (Exception ex) when (ex is IOException or ObjectDisposedException) { _size = 0; }
                if (_size > 0) continue;
                IsAtEnd = true;
                if (_isStopped) break;
                var (code, words) = _git.Result();
                // Before the first commit there is nothing to tell
                if (code != 0 && !words.Contains("does not have any commits yet")) throw GitProgram.Problem(words);
            }
            return null;
        }
    }

    /// <summary>Stops Git at once, also in the middle of reading.</summary>
    public void Dispose()
    {
        lock (_life)
        {
            if (_isStopped) return;
            _isStopped = true;
            _git.Stop();
        }
        System.Threading.Tasks.Task.Run(() =>
        {
            lock (_reading)
            {
                if (!_isGone) _git.Dispose();
                _isGone = true;
            }
        });
    }
}

public sealed partial class GitRepository
{
    private static readonly string[] LogOptions = { "log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z" };

    /// <summary>Not "--all", because that shows the inner commits of changes that were put aside.</summary>
    private static IEnumerable<string> StartOf(GitLogScope scope) =>
        scope.Reference != null ? new[] { scope.Reference } : new[] { "--branches", "--remotes", "--tags", "--ignore-missing", "HEAD" }; // before the first commit there is no HEAD

    private GitCall LogCall(GitLogScope scope, string format, params string[] more)
    {
        var all = LogOptions.Concat(new[] { "--format=" + format, scope.IsFile ? "--follow" : "--no-follow" }).Concat(more).ToList();
        if (scope.HasGraph) all.Add("--topo-order");
        // Without it a side that gave way in a merge would not be shown
        if (scope.Path.Length > 0 && !scope.IsFile) all.Add("--full-history");
        if (scope.Email.Length > 0) all.AddRange(new[] { "--regexp-ignore-case", "--fixed-strings", $"--author=<{scope.Email}>" });
        all.AddRange(StartOf(scope));
        return Ask(all.ToArray()).Paths(scope.Path.Length > 0 ? new[] { scope.Path } : new string[0]);
    }

    /// <summary>Starts reading the history. The caller closes it.</summary>
    public GitLogReader Log(GitLogScope scope) => new(LogCall(scope, GitCommit.Fields).Open());

    /// <summary>Looks for commits and tells every one at once. The order is that of Git, and a commit may come twice.</summary>
    public void Search(GitLogScope scope, GitSearchKind kind, string text, CancellationToken cancel, Action<string> onFound)
    {
        text = text.Trim();
        if (text.Length == 0) return;
        if (kind == GitSearchKind.Name)
        {
            if (text[0] == '-') return; // an option and not a name
            var answer = Ask("rev-parse", "--verify", "--quiet", text + "^{commit}").Answer();
            if (answer.Code == 0) onFound(answer.Text.Trim());
            return;
        }
        // Without the last option Git would run programs from the settings of the repository
        string[][] looks = kind == GitSearchKind.Content
            ? new[] { new[] { "--no-ext-diff", "--no-textconv", "-G" + Escape(text) } }
            : new[] { new[] { "--regexp-ignore-case", "--fixed-strings", "--grep=" + text }, new[] { "--regexp-ignore-case", "--fixed-strings", "--author=" + text } };
        // Two authors would mean one or the other, so the person is looked at here
        var wide = new GitLogScope { Reference = scope.Reference, Path = scope.Path, IsFile = scope.IsFile };
        foreach (var look in looks)
        {
            using var reader = new GitLogReader(LogCall(wide, "%H%x1f%ae", look).Open());
            using var stop = cancel.Register(reader.Dispose);
            while (reader.Next() is { } line)
            {
                var parts = line.Trim('\n').Split((char)0x1F);
                if (parts.Length == 2 && (scope.Email.Length == 0 || parts[1].Equals(scope.Email, StringComparison.OrdinalIgnoreCase))) onFound(parts[0]);
            }
            cancel.ThrowIfCancellationRequested();
        }
    }

    /// <summary>Signs that mean something in an expression are looked for as they are.</summary>
    internal static string Escape(string text)
    {
        var all = new StringBuilder();
        foreach (char c in text) (@"\^$.[|()*+?{".IndexOf(c) >= 0 ? all.Append('\\') : all).Append(c);
        return all.ToString();
    }

    /// <summary>Commits that no server has, at most a few thousand.</summary>
    public HashSet<string> Unsent()
    {
        if (Place.Config.Remotes.Count == 0) return new();
        var from = StartOf(new GitLogScope()).Where(s => s != "--remotes" && s != "--tags");
        return new(Ask(new[] { "rev-list", "--max-count=5000" }.Concat(from).Concat(new[] { "--not", "--remotes" }).ToArray()).Run().Text.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary>All words of the author about a commit, and its files with the numbers of lines. A merge is shown against the branch that it was made on.</summary>
    public (string Words, List<GitChange> Files) Details(GitCommit commit)
    {
        const char end = (char)0x1E;
        string text = Ask("-c", "log.showRoot=true", "log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--max-count=1", "-m", "--first-parent", "--no-ext-diff", "--no-textconv",
            "--find-renames", "--ignore-submodules=dirty", "--submodule=short", "--format=%B%x1e", "--raw", "--numstat", "-z", commit.Id, "--").Run().Text;
        int at = text.IndexOf(end);
        return at < 0 ? (text.Trim(), new()) : (text.Substring(0, at).Trim(), GitChange.ParseRaw(text.Substring(at + 1)));
    }

    /// <summary>What a commit was made from; an empty folder for the first one.</summary>
    public string Before(GitCommit commit) => commit.Parents.FirstOrDefault() ?? Nothing();

    /// <summary>A commit as a file that others can apply. A merge cannot be one.</summary>
    public byte[] Patch(string id) => Ask("format-patch", "-1", "--stdout", "--no-ext-diff", "--no-textconv", "--no-signature", id).Run().Bytes;
}
