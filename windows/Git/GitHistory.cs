namespace MarGibFiles.Git;

public sealed class GitCommit
{
    public string Id = "", Author = "", Email = "", Subject = "";
    public string[] Parents = new string[0];

    /// <summary>Seconds since 1970.</summary>
    public long Time;

    public GitPerson Person => new(Author, Email);
    public string ShortId => Id.Length > 7 ? Id.Substring(0, 7) : Id;
    public DateTime Date => DateTimeOffset.FromUnixTimeSeconds(Time).LocalDateTime;

    /// <summary>What the program asks for, divided by the byte 1F.</summary>
    internal const string Fields = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s";

    internal static GitCommit? ParseLine(string line) => Parse(line.TrimStart('\n').Split(new[] { (char)0x1F }, 6)) is { } commit ? commit : null;

    /// <summary>The output of "git log -z" with these fields; the address may be left out.</summary>
    public static List<GitCommit> Parse(string output) => output.Split('\0').Select(l => Parse(l.Split(new[] { (char)0x1F }, 5))).OfType<GitCommit>().ToList();

    private static GitCommit? Parse(string[] f)
    {
        bool hasEmail = f.Length == 6;
        if (f.Length < 5 || !long.TryParse(f[hasEmail ? 4 : 3], out long time)) return null;
        return new GitCommit { Id = f[0], Parents = f[1].Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries), Author = f[2], Email = hasEmail ? f[3] : "", Time = time, Subject = f[f.Length - 1] };
    }

    /// <summary>The output of "git diff --name-status -z".</summary>
    public static List<GitChange> ParseFiles(string output)
    {
        var words = output.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries);
        var files = new List<GitChange>();
        for (int i = 0; i < words.Length;)
        {
            char letter = words[i++][0];
            string? from = letter is 'R' or 'C' && i < words.Length ? words[i++] : null;
            if (i >= words.Length) break;
            var sign = letter switch { 'A' or 'C' => GitSign.New, 'D' => GitSign.Deleted, 'R' => GitSign.Renamed, _ => GitSign.Changed };
            files.Add(new GitChange { Path = words[i++], Sign = sign, From = letter == 'R' ? from : null });
        }
        return files;
    }
}

public sealed class GitBranch
{
    public string Name = "";

    /// <summary>Only on the server, or null for a branch of this computer.</summary>
    public string? Remote;
    public bool IsCurrent;

    /// <summary>The branch of the server that belongs to it.</summary>
    public string? Upstream;

    /// <summary>That branch does not exist any more.</summary>
    public bool IsGone;

    /// <summary>The time of its last commit, in seconds since 1970.</summary>
    public long Time;

    internal const string Format = "--format=%(refname)%00%(HEAD)%00%(upstream)%00%(symref)%00%(committerdate:unix)";
    private const string Here = "refs/heads/", There = "refs/remotes/";

    /// <summary>The output of "git for-each-ref" with the fields above. Names of remotes are needed, because they can have a slash.</summary>
    public static List<GitBranch> Parse(string output, IEnumerable<string> remotes)
    {
        var known = remotes.OrderByDescending(r => r.Length).ToList();
        var lines = output.Split('\n').Select(l => l.TrimEnd('\r').Split('\0')).Where(l => l.Length == 5).ToList();
        var names = new HashSet<string>(lines.Select(l => l[0]));
        var branches = new List<GitBranch>();
        foreach (var line in lines)
        {
            string name = Short(line[0]);
            string? remote = null;
            if (!line[0].StartsWith(Here, StringComparison.Ordinal))
            {
                // "origin/HEAD" is only another name of a branch
                remote = known.Find(r => name.StartsWith(r + "/", StringComparison.Ordinal));
                if (line[3].Length > 0 || remote == null) continue;
                name = name.Substring(remote.Length + 1);
            }
            branches.Add(new GitBranch
            {
                Name = name, Remote = remote, IsCurrent = line[1] == "*", Upstream = line[2].Length == 0 ? null : Short(line[2]),
                IsGone = line[2].Length > 0 && !names.Contains(line[2]), Time = long.TryParse(line[4], out long time) ? time : 0
            });
        }
        return branches;
    }

    private static string Short(string name) =>
        name.StartsWith(There, StringComparison.Ordinal) ? name.Substring(There.Length) : name.StartsWith(Here, StringComparison.Ordinal) ? name.Substring(Here.Length) : name;
}

public sealed partial class GitRepository
{
    /// <summary>
    /// The address of a file on GitHub at the present commit, and whether the server has that commit already; otherwise
    /// the link leads to what it has. Null for other servers.
    /// </summary>
    public (string Address, bool IsSent)? Link(string path, bool isFolder)
    {
        var config = Place.Config;
        string branch = Branch();
        if (config.RemoteFor(branch) is not { } remote) return null;
        string commit = Ask("rev-parse", "--verify", "HEAD^{commit}").Run().Text.Trim();
        bool isSent = Ask("for-each-ref", "--count=1", "--format=%(refname)", "--contains", commit, $"refs/remotes/{remote.Name}/").Run().Text.Length > 0;
        string version = isSent ? commit : config.Upstream(branch)?.Branch ?? branch;
        return version.Length > 0 && GitAddress.From(remote.Url).PageOf(version, path, isFolder) is { } page ? (page, isSent) : null;
    }

    // ── Branches ──

    /// <summary>The name of the present branch, or nothing without one.</summary>
    private string Branch()
    {
        if (Place.Head.Branch is { } name) return name;
        var answer = Ask("symbolic-ref", "--quiet", "--short", "HEAD").Answer();
        return answer.Code == 0 ? answer.Text.Trim() : "";
    }

    /// <summary>First those of this computer, then those that are only on the server; the latest ones first.</summary>
    public List<GitBranch> Branches()
    {
        var all = GitBranch.Parse(Ask("for-each-ref", "--sort=-committerdate", GitBranch.Format, "refs/heads", "refs/remotes").Run().Text, Place.Config.Remotes.Select(r => r.Name));
        var here = all.Where(b => b.Remote == null).ToList();
        return here.Concat(all.Where(b => b.Remote != null && here.All(h => h.Name != b.Name))).ToList();
    }

    /// <summary>Changes the files to those of another branch. Git refuses when changes would be lost.</summary>
    public void Switch(GitBranch branch)
    {
        CheckFinished();
        if (branch.Remote == null) Act("switch", "--quiet", "--no-guess", branch.Name).Run();
        else Act("switch", "--quiet", "--no-guess", "--track", "--create", branch.Name, $"refs/remotes/{branch.Remote}/{branch.Name}").Run();
    }

    /// <summary>Whether a new branch can have this name.</summary>
    public bool IsBranchName(string name) =>
        name.Length > 0 && !name.Contains("@{") && Ask("check-ref-format", "--branch", name).Answer().Code == 0; // the other form stands for a branch that was used before

    /// <summary>Starts a branch here and changes to it. Files stay as they are.</summary>
    public void CreateBranch(string name)
    {
        CheckFinished();
        if (!IsBranchName(name)) throw new GitException(GitReason.Unknown);
        Act("switch", "--quiet", "--no-guess", "--create", name).Run();
    }
}
