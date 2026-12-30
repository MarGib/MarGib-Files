namespace MarGibFiles.Git;

/// <summary>Which commit each line of a file comes from.</summary>
public sealed class GitBlame
{
    /// <summary>Longer files take Git too long.</summary>
    public const int Largest = 2 << 20, Longest = 20_000;

    /// <summary>For each line its commit, and null when it is not recorded yet.</summary>
    public readonly List<GitCommit?> Lines = new();

    /// <summary>The output of "git blame --porcelain". A commit is described only where it comes for the first time.</summary>
    public static GitBlame Parse(string output)
    {
        var blame = new GitBlame();
        var known = new Dictionary<string, GitCommit>();
        GitCommit? now = null;
        foreach (string line in output.Split('\n'))
        {
            if (line.StartsWith("\t", StringComparison.Ordinal))
            {
                blame.Lines.Add(now != null && now.Id.Any(c => c != '0') ? now : null);
                now = null;
                continue;
            }
            int space = line.IndexOf(' ');
            string name = space < 0 ? line : line.Substring(0, space), value = space < 0 ? "" : line.Substring(space + 1);
            if (now == null)
            {
                if (name.Length is 40 or 64 && !known.TryGetValue(name, out now)) known[name] = now = new GitCommit { Id = name };
                continue;
            }
            switch (name)
            {
                case "author": now.Author = value; break;
                case "author-mail": now.Email = value.Trim('<', '>'); break;
                case "author-time": long.TryParse(value, out now.Time); break;
                case "summary": now.Subject = value; break;
            }
        }
        return blame;
    }
}

public sealed partial class GitRepository
{
    /// <summary>Of the file on the disk, or as it was at a commit. Changes of spaces do not count.</summary>
    public GitBlame Blame(string? commit, string file, CancellationToken cancel)
    {
        var arguments = new List<string> { "blame", "--porcelain", "-w", "--no-textconv", "--encoding=UTF-8" };
        if (commit != null) arguments.Add(commit);
        var call = Ask(arguments.ToArray()).Paths(new[] { file });
        call.Cancel = cancel;
        return GitBlame.Parse(call.Run().Text);
    }
}
