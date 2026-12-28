namespace MarGibFiles.Git;

/// <summary>From the least to the most important.</summary>
public enum GitSign
{
    /// <summary>A folder with changes inside.</summary>
    Inside,
    Deleted,
    Changed,
    New,
    Renamed,
    Conflict
}

public sealed class GitChange
{
    /// <summary>From the folder of the repository, with "/" between the names.</summary>
    public string Path = "";
    public GitSign Sign;

    /// <summary>The name before.</summary>
    public string? From;

    /// <summary>Git does not know the file yet.</summary>
    public bool IsUntracked;

    /// <summary>Another program has prepared one part of the changes, and there are more.</summary>
    public bool IsPartlyPrepared;

    /// <summary>Lines that came and went; null when they were not counted, as in what is not text.</summary>
    public int? Added, Removed;

    /// <summary>A whole new folder, or a repository inside of this one.</summary>
    public bool IsFolder;

    /// <summary>Both names, because a new name is recorded and taken back as one thing.</summary>
    public IEnumerable<string> Paths => From == null ? new[] { Path } : new[] { From, Path };

    public string Letter => LetterOf(Sign);

    public static string LetterOf(GitSign sign) => sign switch
    {
        GitSign.Deleted => "D", GitSign.Changed => "M", GitSign.New => "N", GitSign.Renamed => "R", GitSign.Conflict => "!", _ => "•"
    };

    /// <param name="code">What was prepared for the next commit, and what has changed since.</param>
    internal static GitChange? Create(string code, string sub, string path, string? from)
    {
        if (path.Length == 0) return null;
        GitSign sign;
        if (code == "U") sign = GitSign.Conflict;
        else if (code == "?") sign = GitSign.New;
        else if (code.Length != 2) return null;
        else if (code.Contains("D")) sign = GitSign.Deleted;
        else if (from != null) sign = GitSign.Renamed;
        else if (code.IndexOfAny(new[] { 'A', 'C' }) >= 0) sign = GitSign.New;
        else sign = GitSign.Changed;
        return new GitChange
        {
            Path = Clean(path), Sign = sign, From = from == null ? null : Clean(from), IsUntracked = code == "?",
            IsPartlyPrepared = code.Length == 2 && !code.Contains("."), IsFolder = sub.StartsWith("S", StringComparison.Ordinal) || path[path.Length - 1] == '/'
        };
    }

    /// <summary>The output of Git with "--raw --numstat -z": first the files, then the numbers of their lines.</summary>
    internal static List<GitChange> ParseRaw(string output)
    {
        var files = new List<GitChange>();
        var byPath = new Dictionary<string, GitChange>();
        var words = output.Split('\0');
        for (int i = 0; i < words.Length; i++)
        {
            string word = words[i].TrimStart('\n');
            if (word.StartsWith(":", StringComparison.Ordinal))
            {
                // :100644 100644 1111111 2222222 R066, then one path or two
                var about = word.Split(' ');
                char letter = about.Length > 4 && about[4].Length > 0 ? about[4][0] : 'M';
                string? from = letter is 'R' or 'C' && i + 2 < words.Length ? words[++i] : null;
                if (++i >= words.Length) break;
                var sign = letter switch { 'A' or 'C' => GitSign.New, 'D' => GitSign.Deleted, 'R' => GitSign.Renamed, 'U' => GitSign.Conflict, _ => GitSign.Changed };
                // A file in conflict is named twice
                if (byPath.ContainsKey(words[i])) continue;
                files.Add(byPath[words[i]] = new GitChange { Path = words[i], Sign = sign, From = letter == 'R' ? from : null, IsFolder = about[0] == ":160000" || about.Length > 1 && about[1] == "160000" });
                continue;
            }
            var counts = word.Split(new[] { '\t' }, 3);
            if (counts.Length < 3) continue;
            string path = counts[2];
            if (path.Length == 0 && i + 2 < words.Length) path = words[i += 2];
            if (byPath.TryGetValue(path, out var file) && int.TryParse(counts[0], out int added) && int.TryParse(counts[1], out int removed)) (file.Added, file.Removed) = (added, removed);
        }
        return files;
    }

    private static string Clean(string path) => path.EndsWith("/", StringComparison.Ordinal) ? path.Substring(0, path.Length - 1) : path;
}

/// <summary>Signs for the list of one folder.</summary>
public sealed class GitSigns
{
    internal bool AllNew;
    internal readonly Dictionary<string, GitSign> Names = new(StringComparer.OrdinalIgnoreCase);

    public GitSign? this[string name] => Names.TryGetValue(name, out var sign) ? sign : AllNew ? GitSign.New : null;
}

/// <summary>What has changed since the last commit.</summary>
public sealed class GitStatus
{
    /// <summary>Null without a branch.</summary>
    public string? Branch;

    /// <summary>Null before the first commit.</summary>
    public string? Commit;

    public string? Upstream;

    /// <summary>To send and to get. Null when the branch of the server does not exist (any more).</summary>
    public (int Ahead, int Behind)? Distance;

    public List<GitChange> Changes = new();

    /// <summary>Only one folder was looked at, because the whole repository takes too long.</summary>
    public bool IsPartial;

    /// <summary>The output of "git status --porcelain=v2 -z --branch". Lines of an unknown kind are passed over, as Git asks.</summary>
    public static GitStatus Parse(string output)
    {
        var status = new GitStatus();
        var lines = output.Split('\0');
        for (int i = 0; i < lines.Length; i++)
        {
            string line = lines[i];
            if (line.Length < 2) continue;
            string[] Words(int count) => line.Split(new[] { ' ' }, count);
            GitChange? change = null;
            switch (line[0])
            {
                case '#': status.TakeHeader(line); break;
                case '1' when Words(9) is { Length: 9 } w: change = GitChange.Create(w[1], w[2], w[8], null); break;
                case '2':
                    string? from = ++i < lines.Length ? lines[i] : null;
                    if (Words(10) is { Length: 10 } r) change = GitChange.Create(r[1], r[2], r[9], r[8].StartsWith("R", StringComparison.Ordinal) ? from : null);
                    break;
                case 'u' when Words(11) is { Length: 11 } u: change = GitChange.Create("U", u[2], u[10], null); break;
                case '?': change = GitChange.Create("?", "N...", line.Substring(2), null); break;
            }
            if (change != null) status.Changes.Add(change);
        }
        return status;
    }

    private void TakeHeader(string line)
    {
        const string start = "# branch.";
        if (!line.StartsWith(start, StringComparison.Ordinal) || line.IndexOf(' ', start.Length) is not (> 0 and var space)) return;
        string value = line.Substring(space + 1);
        switch (line.Substring(start.Length, space - start.Length))
        {
            case "oid": Commit = value.StartsWith("(", StringComparison.Ordinal) ? null : value; break;
            case "head": Branch = value == "(detached)" ? null : value; break;
            case "upstream": Upstream = value; break;
            case "ab":
                var parts = value.Split(' ');
                if (parts.Length == 2 && int.TryParse(parts[0].TrimStart('+'), out int ahead) && int.TryParse(parts[1].TrimStart('-'), out int behind)) Distance = (ahead, behind);
                break;
        }
    }

    /// <summary>Signs for the names in a folder, given from the folder of the repository.</summary>
    public GitSigns SignsIn(string folder)
    {
        var signs = new GitSigns();
        string start = folder.Length == 0 ? "" : folder + "/";
        foreach (var change in Changes)
        {
            if (change.IsFolder && change.IsUntracked && start.StartsWith(change.Path + "/", StringComparison.OrdinalIgnoreCase)) signs.AllNew = true;
            foreach (string path in change.Paths)
            {
                if (path.Length <= start.Length || !path.StartsWith(start, StringComparison.OrdinalIgnoreCase)) continue;
                int slash = path.IndexOf('/', start.Length);
                bool isHere = slash < 0;
                // What is gone has no row, and the old name neither
                if (isHere && (change.Sign == GitSign.Deleted || path != change.Path)) continue;
                string name = isHere ? path.Substring(start.Length) : path.Substring(start.Length, slash - start.Length);
                var sign = isHere || change.Sign == GitSign.Conflict ? change.Sign : GitSign.Inside;
                if (!signs.Names.TryGetValue(name, out var known) || sign > known) signs.Names[name] = sign;
            }
        }
        return signs;
    }
}

public sealed partial class GitRepository
{
    /// <summary>Without the last option Git runs programs from the settings of repositories inside of this one.</summary>
    private static readonly string[] StatusOptions = { "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignore-submodules=dirty" };

    private const int StatusLimit = 10_000;

    /// <summary>New files are listed one by one only up to this number.</summary>
    private const int MostNew = 10_000;

    /// <summary>Looks at the whole repository, or only at the given folder of it when that takes too long.</summary>
    public GitStatus Status(string folder = "", CancellationToken cancel = default)
    {
        GitCall Call()
        {
            var call = Ask(StatusOptions);
            (call.Limit, call.Cancel) = (StatusLimit, cancel);
            return call;
        }
        try { return GitStatus.Parse(Call().Run().Text); }
        catch (GitException ex) when (ex.Reason == GitReason.TooLong)
        {
            var status = GitStatus.Parse(Call().Paths(new[] { folder }).Run().Text);
            status.IsPartial = true;
            return status;
        }
    }

    /// <summary>Lets Git remember what it has looked at, which makes the next look faster. It writes, so it can run a hook.</summary>
    public void Refresh() => Act(StatusOptions).Run();

    /// <summary>Which of the names in a folder Git ignores.</summary>
    public HashSet<string> Ignored(string folder, IEnumerable<string> names)
    {
        // With a dot in front no name looks like an instruction for Git
        string start = folder.Length == 0 ? "./" : $"./{folder}/";
        var call = Ask("check-ignore", "-z", "--stdin").SendPaths(names.Select(n => start + n));
        (call.IsLiteral, call.Limit) = (false, StatusLimit);
        var answer = call.Answer();
        if (answer.Code is not (0 or 1)) throw answer.Problem(); // one means that there are none
        return new HashSet<string>(answer.Text.Split('\0').Where(p => p.Length > 0).Select(p => p.Substring(p.LastIndexOf('/') + 1)), StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Replaces new folders by the files in them, so that each can be chosen. What stays a folder is a repository of its
    /// own, or there are too many files.
    /// </summary>
    public GitStatus WithNewFiles(GitStatus status)
    {
        var folders = status.Changes.Where(c => c.IsUntracked && c.IsFolder).ToList();
        var all = status.Changes.Where(c => !c.IsUntracked || !c.IsFolder).ToList();
        if (folders.Count > 0)
        {
            const int longest = 20_000; // Windows takes no longer commands
            var call = Ask("ls-files", "--others", "--exclude-standard", "-z");
            bool fits = folders.Sum(f => f.Path.Length + 3) < longest;
            if (fits) call.Paths(folders.Select(f => f.Path));
            var files = call.Run().Text.Split('\0').Where(p => p.Length > 0 && (fits || folders.Any(f => p.StartsWith(f.Path + "/", StringComparison.Ordinal)))).ToList();
            all.AddRange(files.Count > MostNew ? folders : files.Select(p => GitChange.Create("?", "N...", p, null)!));
        }
        return new GitStatus
        {
            Branch = status.Branch, Commit = status.Commit, Upstream = status.Upstream, Distance = status.Distance, IsPartial = status.IsPartial,
            Changes = all.OrderBy(c => c.Path, StringComparer.Ordinal).ToList()
        };
    }
}
