namespace MarGibFiles.Git;

public sealed class GitCommit
{
    public string Id = "", Author = "", Subject = "";
    public string[] Parents = new string[0];

    /// <summary>Seconds since 1970.</summary>
    public long Time;

    public DateTime Date => DateTimeOffset.FromUnixTimeSeconds(Time).LocalDateTime;

    /// <summary>The output of "git log -z" with the fields divided by the byte 1F.</summary>
    public static List<GitCommit> Parse(string output)
    {
        var commits = new List<GitCommit>();
        foreach (string line in output.Split('\0'))
        {
            var parts = line.Split(new[] { (char)0x1F }, 5);
            if (parts.Length == 5 && long.TryParse(parts[3], out long time))
                commits.Add(new GitCommit { Id = parts[0], Parents = parts[1].Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries), Author = parts[2], Time = time, Subject = parts[4] });
        }
        return commits;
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
    /// <summary>How many commits are read at once.</summary>
    public const int Page = 200;

    /// <summary>One page of commits that touched a path; an empty path is the whole repository. A file is followed under its earlier names.</summary>
    public List<GitCommit> Log(string path, bool isFile, int skip)
    {
        // With --skip Git does not notice a new name among the commits that it passes over, so a file is read from the start
        int passed = isFile ? skip : 0;
        var call = Ask("log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "-z", "--format=%H%x1f%P%x1f%an%x1f%at%x1f%s", $"--max-count={passed + Page}",
            $"--skip={skip - passed}", isFile ? "--follow" : "--no-follow").Paths(new[] { path });
        try { return GitCommit.Parse(call.Run().Text).Skip(passed).ToList(); }
        catch (GitException ex) when (ex.Message.Contains("does not have any commits yet")) { return new(); }
    }

    /// <summary>All words of the author about a commit.</summary>
    public string Message(GitCommit commit) =>
        Ask("log", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--max-count=1", "--format=%B", commit.Id).Run().Text.TrimEnd();

    /// <summary>The commit and what was before it. A merge is shown against the branch that it was made on.</summary>
    private string[] VersionsOf(GitCommit commit) => new[] { commit.Parents.FirstOrDefault() ?? Nothing(), commit.Id };

    public List<GitChange> FilesOf(GitCommit commit) =>
        GitCommit.ParseFiles(Ask(DiffOptions.Concat(new[] { "--name-status", "-z" }).Concat(VersionsOf(commit)).ToArray()).Run().Text);

    public GitDiff DiffIn(GitCommit commit, GitChange file)
    {
        var versions = VersionsOf(commit);
        var diff = DiffOf(versions, file);
        if (diff.IsBinary) diff.Sizes = (SizeIn(versions[0], file.From ?? file.Path), SizeIn(versions[1], file.Path));
        return diff;
    }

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
