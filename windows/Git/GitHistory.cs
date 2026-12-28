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

    /// <summary>What the program asks for, divided by the byte 1F, which only the last field may hold.</summary>
    internal const string Fields = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s";

    /// <summary>The output of "git log -z" with these fields.</summary>
    public static List<GitCommit> Parse(string output) => output.Split('\0').Select(ParseLine).OfType<GitCommit>().ToList();

    internal static GitCommit? ParseLine(string line)
    {
        var f = line.TrimStart('\n').Split(new[] { (char)0x1F }, 6);
        if (f.Length < 6 || !long.TryParse(f[4], out long time)) return null;
        return new GitCommit { Id = f[0], Parents = f[1].Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries), Author = f[2], Email = f[3], Time = time, Subject = f[5] };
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

    /// <summary>Changes the files to those of another branch. Git refuses when changes would be lost.</summary>
    public void Switch(GitReference branch)
    {
        CheckFinished();
        if (branch.Kind == GitReferenceKind.Branch) Act("switch", "--quiet", "--no-guess", branch.Name).Run();
        else Act("switch", "--quiet", "--no-guess", "--track", "--create", branch.Name, branch.Full).Run();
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
