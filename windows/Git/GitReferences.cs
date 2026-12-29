namespace MarGibFiles.Git;

public enum GitReferenceKind { Branch, Remote, Tag }

/// <summary>A branch of this computer, a branch of a server, or a tag.</summary>
public sealed class GitReference
{
    public GitReferenceKind Kind;

    /// <summary>Without the name of the server.</summary>
    public string Name = "";
    public string Server = "";

    /// <summary>The whole name, which is never mistaken for another one.</summary>
    public string Full = "";
    public string Commit = "";
    public bool IsCurrent;

    /// <summary>The whole name of the branch of the server that belongs to it.</summary>
    public string Upstream = "";

    /// <summary>That branch does not exist any more.</summary>
    public bool IsGone;
    public int Ahead, Behind;

    /// <summary>Who made the last commit. Git does not know whose a branch is.</summary>
    public GitPerson Person = GitPerson.Nobody;
    public long Time;
    public string Subject = "";

    public string Shown => Kind == GitReferenceKind.Remote ? Server + "/" + Name : Name;

    internal const string Format = "--format=%(refname)%00%(objectname)%00%(*objectname)%00%(HEAD)%00%(upstream)%00%(upstream:track,nobracket)%00%(authorname)%00%(authoremail)%00%(creatordate:unix)%00%(contents:subject)";
    private const string Heads = "refs/heads/", Remotes = "refs/remotes/", Tags = "refs/tags/";

    /// <summary>The output of "git for-each-ref" with the fields above. Names of servers are needed, because they can have a slash.</summary>
    public static List<GitReference> Parse(string output, IEnumerable<string> remotes)
    {
        var known = remotes.OrderByDescending(r => r.Length).ToList();
        var all = new List<GitReference>();
        foreach (string line in output.Split('\n'))
        {
            var f = line.TrimEnd('\r').Split(new[] { '\0' }, 10);
            if (f.Length < 10) continue;
            var next = new GitReference
            {
                Full = f[0], Commit = f[2].Length > 0 ? f[2] : f[1], IsCurrent = f[3] == "*", Upstream = f[4], IsGone = f[5] == "gone",
                Person = new GitPerson(f[6], f[7]), Time = long.TryParse(f[8], out long time) ? time : 0, Subject = f[9]
            };
            foreach (string part in f[5].Split(','))
                if (part.Trim().Split(' ') is { Length: 2 } words && int.TryParse(words[1], out int count))
                    if (words[0] == "ahead") next.Ahead = count; else if (words[0] == "behind") next.Behind = count;
            if (f[0].StartsWith(Heads, StringComparison.Ordinal)) next.Name = f[0].Substring(Heads.Length);
            else if (f[0].StartsWith(Tags, StringComparison.Ordinal)) (next.Kind, next.Name) = (GitReferenceKind.Tag, f[0].Substring(Tags.Length));
            else if (f[0].StartsWith(Remotes, StringComparison.Ordinal))
            {
                string name = f[0].Substring(Remotes.Length);
                // "origin/HEAD" is only another name of a branch
                if (known.Find(r => name.StartsWith(r + "/", StringComparison.Ordinal)) is not { } server || name == server + "/HEAD") continue;
                (next.Kind, next.Server, next.Name) = (GitReferenceKind.Remote, server, name.Substring(server.Length + 1));
            }
            else continue;
            all.Add(next);
        }
        return all;
    }
}

/// <summary>Names as they are looked for.</summary>
public static class GitNames
{
    /// <summary>Small letters without accents, each in its place.</summary>
    public static string Plain(string text)
    {
        var plain = new System.Text.StringBuilder(text.Length);
        foreach (char c in text)
        {
            char low = char.ToLowerInvariant(c);
            plain.Append(low < 0x80 || char.IsSurrogate(low) ? low : low == 'ł' ? 'l' : low is >= (char)0xAC00 and <= (char)0xD7A3 ? low : low.ToString().Normalize(System.Text.NormalizationForm.FormD)[0]);
        }
        return plain.ToString();
    }

    /// <summary>Every word is somewhere in the name; both are plain.</summary>
    public static bool Has(string name, string words) => words.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).All(w => name.IndexOf(w, StringComparison.Ordinal) >= 0);
}

/// <summary>Known by the address, because names repeat.</summary>
public sealed class GitPerson
{
    public static readonly GitPerson Nobody = new("", "");

    public GitPerson(string name, string email) => (Name, Email) = (name.Trim(), email.Trim().TrimStart('<').TrimEnd('>').ToLowerInvariant());

    public string Name { get; }
    public string Email { get; }

    /// <summary>The first letters of the first two words of the name.</summary>
    public string Initials
    {
        get
        {
            // Names without spaces, such as Chinese ones, give one sign
            var first = Name.Split(new char[0], StringSplitOptions.RemoveEmptyEntries).Select(w => w.FirstOrDefault(char.IsLetterOrDigit)).Where(c => c != 0).Take(2);
            return new string(first.ToArray()).ToUpperInvariant();
        }
    }

    /// <summary>One of six colors, always the same for a person.</summary>
    public int Color => System.Text.Encoding.UTF8.GetBytes(Email).Sum(b => b) % 6;

    public override string ToString() => Email.Length == 0 ? Name : Name.Length == 0 ? Email : $"{Name} <{Email}>";
}

/// <summary>All branches and tags of a repository, the latest first.</summary>
public sealed class GitReferences
{
    public readonly List<GitReference> All;

    /// <summary>What the lists show: the present branch first, and of the server only what this computer has not.</summary>
    public readonly List<GitReference> Branches, Remotes, Tags;

    public GitReferences(List<GitReference> all)
    {
        All = all;
        Branches = all.Where(r => r.Kind == GitReferenceKind.Branch).OrderBy(r => !r.IsCurrent).ToList();
        var here = new HashSet<string>(Branches.Select(b => b.Name));
        var followed = new HashSet<string>(Branches.Select(b => b.Upstream));
        Remotes = all.Where(r => r.Kind == GitReferenceKind.Remote && !followed.Contains(r.Full) && !here.Contains(r.Name)).ToList();
        Tags = all.Where(r => r.Kind == GitReferenceKind.Tag).ToList();
    }

    public GitReference? Current => Branches.Find(b => b.IsCurrent);

    /// <summary>People and the number of branches that end with their commit. The name is the one used last.</summary>
    public List<(GitPerson Person, int Count)> People() =>
        Branches.Concat(Remotes).Where(b => b.Person.Email.Length > 0).GroupBy(b => b.Person.Email).Select(g => (g.OrderByDescending(b => b.Time).First().Person, g.Count()))
            .OrderByDescending(p => p.Item2).ThenBy(p => p.Person.Name, StringComparer.CurrentCultureIgnoreCase).ToList();

    /// <summary>The names that stand at each commit: the present branch, others of this computer, those of servers, tags.</summary>
    public Dictionary<string, List<GitReference>> ByCommit() =>
        All.GroupBy(r => r.Commit).ToDictionary(g => g.Key, g => g.OrderBy(r => !r.IsCurrent).ThenBy(r => r.Kind).ToList());
}

public sealed partial class GitRepository
{
    public GitReferences References() =>
        new(GitReference.Parse(Ask("for-each-ref", "--sort=-creatordate", GitReference.Format, "refs/heads", "refs/remotes", "refs/tags").Run().Text, Place.Config.Remotes.Select(r => r.Name)));

    /// <summary>The branch that others are made from; null when it cannot be known.</summary>
    public GitReference? MainOf(GitReferences all)
    {
        foreach (string server in Place.Config.Remotes.Select(r => r.Name).OrderBy(n => n != "origin"))
        {
            var answer = Ask("symbolic-ref", "--quiet", $"refs/remotes/{server}/HEAD").Answer();
            if (answer.Code != 0 || all.All.Find(r => r.Full == answer.Text.Trim()) is not { } there) continue;
            return all.Branches.Find(b => b.Name == there.Name) ?? there;
        }
        foreach (string name in new[] { "main", "master" })
            if ((all.Branches.Find(b => b.Name == name) ?? all.All.Find(r => r.Kind == GitReferenceKind.Remote && r.Name == name)) is { } found) return found;
        return null;
    }

    /// <summary>How many commits only one of two versions has.</summary>
    public (int First, int Second) Distance(string first, string second)
    {
        var words = Ask("rev-list", "--left-right", "--count", first + "..." + second, "--").Run().Text.Trim().Split('\t');
        return words.Length == 2 && int.TryParse(words[0], out int a) && int.TryParse(words[1], out int b) ? (a, b) : (0, 0);
    }

    /// <summary>The commit at which two versions parted; null when they have nothing in common.</summary>
    public string? Parting(string first, string second)
    {
        var answer = Ask("merge-base", first, second).Answer();
        return answer.Code == 0 ? answer.Text.Trim().Split('\n')[0] : null;
    }

    /// <summary>Starts a branch at a commit and changes to it.</summary>
    public void CreateBranch(string name, string at)
    {
        CheckFinished();
        if (!IsBranchName(name)) throw new GitException(GitReason.Unknown);
        Act("switch", "--quiet", "--no-guess", "--create", name, at).Run();
    }

    public bool IsTagName(string name) => name.Length > 0 && name[0] != '-' && Ask("check-ref-format", "refs/tags/" + name).Answer().Code == 0;

    /// <summary>Gives a commit a name. It stays on this computer.</summary>
    /// <param name="words">May be empty.</param>
    public void CreateTag(string name, string at, string words)
    {
        if (!IsTagName(name)) throw new GitException(GitReason.Unknown);
        if (words.Trim().Length == 0) Act("tag", "--no-sign", name, at).Run();
        else Act("-c", "user.useConfigOnly=true", "tag", "--no-sign", "--annotate", "--message=" + words.Replace("\r\n", "\n"), name, at).Run();
    }

    /// <summary>Commits that would be found nowhere any more without this branch.</summary>
    public List<GitCommit> OnlyIn(GitReference branch) =>
        GitCommit.Parse(Ask("log", "-z", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--format=" + GitCommit.Fields, branch.Full, "--not", "--exclude=" + branch.Full, "--glob=refs/heads/*", "--remotes", "--tags", "HEAD", "--").Run().Text);

    /// <summary>Removes a branch of this computer, with a way back. Whether something is lost has to be asked before.</summary>
    public void DeleteBranch(GitReference branch)
    {
        CheckFinished();
        if (branch.IsCurrent || branch.Kind != GitReferenceKind.Branch || CommitAt(branch.Full) != branch.Commit) throw new GitException(GitReason.Unknown);
        string more = Place.Config.Upstream(branch.Name) is var (remote, to) ? $"{remote}\n{HeadsStart}{to}" : "";
        RecordedAt(GitOperation.DeleteBranch, branch.Full, branch.Commit, null, more, () => Act("branch", "--quiet", "-D", branch.Name).Run());
    }

    /// <summary>Branches whose work is in the main one, and those that were removed from the server; only of the first ones nothing gets lost.</summary>
    public List<(GitReference Branch, bool IsMerged)> OldBranches(GitReferences all)
    {
        if (MainOf(all) is not { } main) return new();
        HashSet<string> Lines(params string[] arguments) => new(Ask(arguments).Run().Text.Split('\n'));
        var merged = Lines("for-each-ref", "--merged=" + main.Full, "--format=%(refname)", "refs/heads");
        // Those that are open in another folder
        var open = Lines("for-each-ref", "--format=%(if)%(worktreepath)%(then)%(refname)%(end)", "refs/heads");
        return all.Branches.Where(b => !b.IsCurrent && b.Name != main.Name && !open.Contains(b.Full) && (b.IsGone || merged.Contains(b.Full))).Select(b => (b, merged.Contains(b.Full))).ToList();
    }

    /// <summary>Only on this computer, with a way back.</summary>
    public void DeleteTag(GitReference tag)
    {
        string id = TargetOf(tag.Full) ?? throw new GitException(GitReason.Unknown), before = CommitAt(tag.Full) ?? throw new GitException(GitReason.Unknown);
        // A tag with words is a thing of its own, which Git would throw away
        string more = id == before ? "" : id;
        if (more.Length > 0) Act("update-ref", KeptTags + more, more).Run();
        RecordedAt(GitOperation.DeleteTag, tag.Full, before, null, more, () => Act("tag", "--delete", tag.Name).Run());
    }
}
