using System.IO;

namespace MarGibFiles.Git;

/// <summary>How changes came back that had waited aside.</summary>
public enum GitReturn
{
    Whole,
    /// <summary>Some files have both versions in them now, and the entry stays.</summary>
    Conflict,
    /// <summary>They could not come back yet, and are still put aside.</summary>
    Waits
}

/// <summary>What stands in the middle of its way.</summary>
public sealed class GitStanding
{
    /// <summary>Null when changes that were put aside did not fit.</summary>
    public Unfinished? What;

    /// <summary>The names of both sides as the user knows them, not as Git does. Empty for changes that were put aside.</summary>
    public string Mine = "";

    /// <summary>A branch, or the subject of a commit. Empty while commits are put in order.</summary>
    public string Other = "";

    /// <summary>Which commit of how many.</summary>
    public (int Now, int All)? Turn;

    /// <summary>This program has begun it, and knows where it goes back to.</summary>
    public bool IsOwn;
}

public enum GitFate
{
    Keep,
    /// <summary>Becomes a part of the one before it.</summary>
    Join,
    Leave
}

/// <summary>One line of the list in which commits are put in order.</summary>
public sealed class GitEntryInOrder
{
    public readonly string Id;
    public GitFate Fate;

    /// <summary>Other words than before.</summary>
    public string? Words;

    public GitEntryInOrder(string id, GitFate fate = GitFate.Keep, string? words = null) => (Id, Fate, Words) = (id, fate, words);
}

/// <summary>
/// Work that brings two histories together, and can stop half way: merging, moving a branch onto another one, taking
/// over or reverting commits. Each of them can be broken off or finished, also when another program has begun it.
/// </summary>
public sealed partial class GitRepository
{
    /// <summary>More commits than this are not put in order.</summary>
    public const int MostInOrder = 100;

    /// <summary>Merging without touching files exists since this version.</summary>
    private static readonly Version Preview = new(2, 38);

    /// <summary>Nothing waits for an editor.</summary>
    private GitCall Quiet(params string[] arguments)
    {
        var call = Act(arguments);
        call.More["GIT_EDITOR"] = call.More["GIT_SEQUENCE_EDITOR"] = ":";
        return call;
    }

    /// <summary>Whether every change of a known file is recorded.</summary>
    public bool IsClean() => Status().Changes.All(c => c.IsUntracked);

    /// <summary>The files that would not fit, before anything is touched. Null when this Git cannot say.</summary>
    public List<string>? WouldConflict(string other)
    {
        if (Program.Version < Preview) return null;
        var answer = Ask("merge-tree", "--write-tree", "--name-only", "-z", "--no-messages", "HEAD", other).Answer();
        return answer.Code switch
        {
            0 => new(),
            1 => answer.Text.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries).Skip(1).ToList(), // the first word is the tree
            _ => throw answer.Problem()
        };
    }

    /// <summary>Runs one of the operations.</summary>
    /// <param name="aside">Changes that are not recorded wait aside and come back at the end.</param>
    private GitReturn Join(GitOperation operation, string name, bool aside, Action run)
    {
        CheckFinished();
        if (Conflicts().Count > 0) throw new GitException(GitReason.Conflict);
        string? shelf = aside && Shelve("", null) ? Shelved().First().Commit.Id : null;
        try
        {
            Recorded(operation, () =>
            {
                try { run(); }
                catch (GitException problem) { Stopped(problem); }
            }, shelf == null ? name : name + "\n" + shelf);
        }
        catch
        {
            // In the middle of the way they still wait
            if (Place.Unfinished == null) BringBack(shelf);
            throw;
        }
        return BringBack(shelf);
    }

    /// <summary>Git has stopped. Returns when there is nothing to stop for, and otherwise says why.</summary>
    private void Stopped(GitException problem)
    {
        // A commit whose changes are here already is passed over, as Git itself does it when branches are moved
        while (Place.Unfinished is Unfinished.CherryPick or Unfinished.Revert && Conflicts().Count == 0)
        {
            string command = Place.Unfinished == Unfinished.Revert ? "revert" : "cherry-pick", head = Place.Unfinished == Unfinished.Revert ? "REVERT_HEAD" : "CHERRY_PICK_HEAD";
            if (Ask("diff", "--cached", "--quiet", "HEAD", "--").Answer().Code != 0) throw problem;
            string at = OwnLine(head);
            if (Quiet(command, "--skip").Answer().Code == 0) return;
            if (OwnLine(head) == at) throw problem;
        }
        if (Conflicts().Count > 0) throw new GitException(GitReason.Conflict);
        // Git says nothing at all when there is nothing left to revert
        if (problem.Reason == GitReason.Unknown && problem.Message.Length == 0 && Place.Unfinished == null && IsClean()) return;
        throw problem;
    }

    private GitReturn BringBack(string? shelf)
    {
        if (shelf == null) return GitReturn.Whole;
        // Whatever goes wrong, they are still put aside
        try { return Shelved().Find(s => s.Commit.Id == shelf) is { } entry && UnshelveUnseen(entry).Count > 0 ? GitReturn.Conflict : GitReturn.Whole; }
        catch (Exception ex) when (ex is GitException or IOException or UnauthorizedAccessException) { return GitReturn.Waits; }
    }

    private bool Exists(string reference) => Ask("show-ref", "--verify", "--quiet", reference).Answer().Code == 0;

    /// <summary>Joins a branch with the present one. The name is the short one, which also gets into the words of the commit.</summary>
    public GitReturn Merge(string name, bool aside)
    {
        // A tag of the same name would be taken before the branch
        string exact = Exists("refs/tags/" + name) ? (Exists(HeadsStart + name) ? "heads/" : "remotes/") + name : name;
        return Join(GitOperation.Merge, name, aside, () => Quiet("-c", "merge.autoStash=false", "merge", "--quiet", "--ff", "--no-edit", "--no-stat", exact).Run());
    }

    /// <summary>Commits that only the second one has, the newest first.</summary>
    public List<GitCommit> CommitsBetween(string from, string to) =>
        GitCommit.Parse(Ask("log", "-z", "--no-show-signature", "--encoding=UTF-8", "--format=" + GitCommit.Fields, to, "--not", from, "--").Run().Text);

    /// <summary>Whether the user has told Git to put own commits on top when something new comes from the server.</summary>
    public bool LikesRebase()
    {
        foreach (string name in new[] { $"branch.{Place.Head.Branch}.rebase", "pull.rebase" })
            if (Ask("config", "--get", name).Answer() is { Code: 0 } answer) return answer.Text.Trim().ToLowerInvariant() is not ("false" or "no" or "off" or "0" or "");
        return false;
    }

    /// <summary>Commits of this branch that no server has, the newest first, and never more than one over <see cref="MostInOrder"/>.</summary>
    public List<GitCommit> UnsentHere() =>
        GitCommit.Parse(Ask("log", "-z", "--no-show-signature", "--encoding=UTF-8", "--topo-order", "--max-count=" + (MostInOrder + 1), "--format=" + GitCommit.Fields, "HEAD", "--not", "--remotes", "--").Run().Text);

    /// <summary>What a server has is never written anew, and neither is a history in which branches were joined. Says so by failing.</summary>
    public void CheckRebase(string onto)
    {
        int Count(string[] before, string[] after) =>
            int.TryParse(Ask(new[] { "rev-list", "--count" }.Concat(before).Concat(new[] { onto + "..HEAD" }).Concat(after).Concat(new[] { "--" }).ToArray()).Run().Text.Trim(), out int count) ? count : 0;
        if (Count(new[] { "--merges" }, new string[0]) > 0) throw new GitException(GitReason.HasMerges);
        if (Count(new string[0], new[] { "--not", "--remotes" }) < Count(new string[0], new string[0])) throw new GitException(GitReason.Sent);
    }

    /// <summary>Moves the commits that only the present branch has onto another one.</summary>
    public GitReturn Rebase(string name, string onto, bool aside)
    {
        CheckRebase(onto);
        return Join(GitOperation.Rebase, name, aside, () => Quiet("-c", "rebase.updateRefs=false", "-c", "rebase.autoStash=false", "rebase", "--quiet", "--no-autosquash", "--no-stat", "--empty=drop", onto).Run());
    }

    /// <summary>Takes commits over from another branch, the oldest first.</summary>
    public GitReturn Pick(IReadOnlyList<GitCommit> commits, bool aside) =>
        commits.Count == 0 ? GitReturn.Whole : Join(GitOperation.Move, commits[0].Subject, aside, () => Quiet(new[] { "cherry-pick", "-x" }.Concat(commits.Select(c => c.Id)).ToArray()).Run());

    /// <summary>Records the opposite of a commit, which stays in the history.</summary>
    public GitReturn Revert(GitCommit commit, bool aside) =>
        Join(GitOperation.Revert, commit.Subject, aside, () => Quiet(new[] { "revert", "--no-edit" }.Concat(commit.Parents.Length > 1 ? new[] { "-m", "1" } : new string[0]).Concat(new[] { commit.Id }).ToArray()).Run());

    /// <summary>
    /// Writes commits that no server has anew, in this order, the oldest first. Says whether the files are as before,
    /// which they have to be when nothing was left out.
    /// </summary>
    public (bool IsSame, GitReturn Back) Tidy(IReadOnlyList<GitEntryInOrder> entries, bool aside)
    {
        var unsent = UnsentHere();
        if (entries.Count != unsent.Count || unsent.Count > MostInOrder || unsent.Any(c => c.Parents.Length > 1 || !entries.Any(e => e.Id == c.Id))) throw new GitException(GitReason.Sent);
        if (unsent.Count == 0) return (true, GitReturn.Whole);
        Directory.CreateDirectory(OwnFolder);
        // The shell that Git brings with it reads these paths
        static string Quoted(string path) => "'" + path.Replace('\\', '/').Replace("'", "'\\''") + "'";
        var list = new System.Text.StringBuilder();
        int files = 0;
        string? words = null;
        void Close()
        {
            if (words == null) return;
            string file = Path.Combine(OwnFolder, "words-" + files++);
            File.WriteAllText(file, words.Replace("\r\n", "\n"));
            list.Append("exec git commit --quiet --amend --only --allow-empty --no-verify --cleanup=whitespace -F ").Append(Quoted(file)).Append('\n');
            words = null;
        }
        bool isFirst = true;
        foreach (var entry in entries.Where(e => e.Fate != GitFate.Leave))
        {
            // Without one before it there is nothing to become a part of
            bool isPart = entry.Fate == GitFate.Join && !isFirst;
            if (!isPart)
            {
                Close();
                words = entry.Words;
            }
            list.Append(isPart ? "fixup " : "pick ").Append(entry.Id).Append('\n');
            isFirst = false;
        }
        Close();
        string order = Path.Combine(OwnFolder, "order");
        File.WriteAllText(order, list.Length > 0 ? list.ToString() : "noop\n");
        string? before = TargetOf("HEAD", "^{tree}");
        var back = Join(GitOperation.Tidy, "", aside, () =>
        {
            var call = Quiet("-c", "rebase.updateRefs=false", "-c", "rebase.autoStash=false", "-c", "rebase.missingCommitsCheck=ignore", "-c", "rebase.abbreviateCommands=false",
                "rebase", "--quiet", "-i", "--empty=keep", "--no-autosquash", "--no-stat", unsent[unsent.Count - 1].Parents.FirstOrDefault() ?? "--root");
            call.More["GIT_SEQUENCE_EDITOR"] = "cp " + Quoted(order);
            call.Run();
        });
        return (entries.Any(e => e.Fate == GitFate.Leave) || TargetOf("HEAD", "^{tree}") == before, back);
    }

    // ── In the middle of the way ──

    private string OwnLine(string name) => GitPlace.Read(Path.Combine(Place.Own, name)) is { } bytes ? System.Text.Encoding.UTF8.GetString(bytes).Trim() : "";

    /// <summary>The operation of this program that is still open. After a break an older one can be there, so it has to have begun at the same commit.</summary>
    private GitPoint? OpenStep()
    {
        if (Steps().FirstOrDefault() is not { After: null } step) return null;
        string begun = OwnLine("rebase-merge/orig-head") is { Length: > 0 } rebase ? rebase : OwnLine("sequencer/head");
        return (begun.Length > 0 ? begun : CommitAt("HEAD")) == step.Before ? step : null;
    }

    /// <summary>The branch that stands at a commit, or else the subject of it.</summary>
    public string TitleOf(string commit)
    {
        string? name = Ask("for-each-ref", "--points-at=" + commit, "--format=%(refname)", "refs/heads", "refs/remotes").Run().Text.Split('\n').FirstOrDefault(n => n.Length > 0 && !n.EndsWith("/HEAD", StringComparison.Ordinal));
        return name == null ? SubjectOf(commit) : name.Substring(name.StartsWith(HeadsStart, StringComparison.Ordinal) ? HeadsStart.Length : "refs/remotes/".Length);
    }

    public string SubjectOf(string commit) => Ask("log", "--max-count=1", "--no-show-signature", "--encoding=UTF-8", "--format=%s", commit, "--").Run().Text.Trim();

    /// <summary>What has not come to its end, or null.</summary>
    public GitStanding? Standing()
    {
        var what = Place.Unfinished;
        if (what == null && Conflicts().Count == 0) return null;
        var standing = new GitStanding { What = what };
        string present = Place.Head.Branch ?? Place.Head.Commit ?? "";
        switch (what)
        {
            case null: standing.Other = present; break;
            case Unfinished.Rebase:
                string mine = OwnLine("rebase-merge/head-name"), onto = OwnLine("rebase-merge/onto"), begun = OwnLine("rebase-merge/orig-head");
                standing.Mine = mine.StartsWith(HeadsStart, StringComparison.Ordinal) ? mine.Substring(HeadsStart.Length) : begun.Substring(0, Math.Min(7, begun.Length));
                if (onto.Length > 0) standing.Other = TitleOf(onto);
                if (int.TryParse(OwnLine("rebase-merge/msgnum"), out int now) && int.TryParse(OwnLine("rebase-merge/end"), out int all)) standing.Turn = (now, all);
                break;
            default:
                standing.Mine = present;
                standing.Other = what switch { Unfinished.Merge => TitleOf("MERGE_HEAD"), Unfinished.CherryPick => SubjectOf("CHERRY_PICK_HEAD"), Unfinished.Revert => SubjectOf("REVERT_HEAD"), _ => "" };
                break;
        }
        if (what != null && OpenStep() is { } step)
        {
            standing.IsOwn = true;
            string name = step.More.Split('\n')[0];
            if (step.Operation == GitOperation.Tidy || name.Length > 0 && what is Unfinished.Merge or Unfinished.Rebase) standing.Other = name;
        }
        return standing;
    }

    /// <summary>Whether this program can end it. The rest is for the terminal.</summary>
    public bool CanEnd(Unfinished? what) => what != Unfinished.Bisect && !Directory.Exists(Path.Combine(Place.Own, "rebase-apply"));

    private string CommandOf(Unfinished what) => !CanEnd(what) ? throw new GitException(what) : what switch { Unfinished.Merge => "merge", Unfinished.Rebase => "rebase", Unfinished.CherryPick => "cherry-pick", _ => "revert" };

    /// <summary>Goes on after all conflicts are solved, to the end or to the next conflict.</summary>
    public GitReturn Finish()
    {
        if (Conflicts().Count > 0) throw new GitException(GitReason.Conflict);
        if (Place.Unfinished is not { } what)
        {
            FinishShelf();
            return GitReturn.Whole;
        }
        string command = CommandOf(what);
        var step = OpenStep();
        try { (what == Unfinished.Merge ? Quiet("commit", "--quiet", "--no-edit", "--cleanup=strip") : Quiet(command, "--continue")).Run(); }
        catch (GitException problem) { Stopped(problem); }
        if (Place.Unfinished != null) throw new GitException(GitReason.Conflict);
        return AfterAll(step);
    }

    /// <summary>Goes back to where it began.</summary>
    public GitReturn Abort(IGitBin bin)
    {
        if (Place.Unfinished is not { } what)
        {
            AbortShelf(bin);
            return GitReturn.Whole;
        }
        string command = CommandOf(what);
        var step = OpenStep();
        Quiet(command, "--abort").Run();
        return AfterAll(step);
    }

    private GitReturn AfterAll(GitPoint? step)
    {
        if (step == null) return GitReturn.Whole;
        try { Close(step); }
        catch (Exception ex) when (ex is GitException or IOException) { } // the operation counts, and not its entry
        return BringBack(step.More.IndexOf('\n') is >= 0 and var at ? step.More.Substring(at + 1) : null);
    }
}
