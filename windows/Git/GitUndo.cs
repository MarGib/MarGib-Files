using MarGibFiles.Phone;

namespace MarGibFiles.Git;

public enum GitOperation
{
    Commit, Amend, Pull, Merge, Rebase, Tidy, Revert, Move, DeleteBranch, DeleteTag, DropStash,
    /// <summary>A command that the user typed.</summary>
    Typed
}

/// <summary>Whether the last operation can be taken back.</summary>
public enum GitWay
{
    Free,
    /// <summary>It was broken off, and the old state can be brought back.</summary>
    Broken,
    /// <summary>Something else has happened since then.</summary>
    Changed,
    /// <summary>A server has it already.</summary>
    Sent
}

/// <summary>One operation with the state before it.</summary>
public sealed class GitPoint
{
    private static readonly string[] Names = { "commit", "amend", "pull", "merge", "rebase", "tidy", "revert", "move", "delete-branch", "delete-tag", "drop-stash", "typed" };

    /// <summary>The commit that holds the entry, and the one before it.</summary>
    internal string Id = "", Earlier = "";

    /// <summary>The newest entry when this one was found as the last operation.</summary>
    internal string Newest = "";
    public GitOperation Operation;

    /// <summary>The whole name of the branch or tag.</summary>
    public string Reference = "";
    public string Before = "";

    /// <summary>Null when the operation never came to its end. Empty when the reference is gone.</summary>
    public string? After;

    /// <summary>Seconds since 1970.</summary>
    public long Time;

    /// <summary>A copy of files that were not recorded.</summary>
    public string? Copy;

    /// <summary>What else belongs to it: the branch of the server, or the name of changes that were put aside.</summary>
    public string More = "";

    internal GitPoint With(string? after) => new() { Id = Id, Earlier = Earlier, Operation = Operation, Reference = Reference, Before = Before, After = after, Time = Time, Copy = Copy, More = More };

    /// <summary>Whether it changed the files on the disk as well.</summary>
    internal bool MovesFiles => Operation is GitOperation.Pull or GitOperation.Merge or GitOperation.Rebase or GitOperation.Tidy or GitOperation.Revert or GitOperation.Move;

    internal string Words => JsonLine.Write(("v", 1), ("op", Names[(int)Operation]), ("ref", Reference), ("before", Before), ("after", After), ("time", Time), ("copy", Copy), ("more", More.Length > 0 ? More : null));

    /// <summary>Null for what another version of the program wrote and this one does not know.</summary>
    internal static GitPoint? Read(string record)
    {
        var parts = record.TrimStart('\n').Split(new[] { (char)0x1F }, 3);
        if (parts.Length < 3 || parts[1].Length == 0 || JsonLine.Read(parts[2].Trim()) is not { } words) return null;
        string? Word(string key) => words.TryGetValue(key, out var value) ? value as string : null;
        int operation = Array.IndexOf(Names, Word("op"));
        if (operation < 0 || Word("ref") is not { } reference || Word("before") is not { } before) return null;
        return new GitPoint
        {
            Id = parts[0], Earlier = parts[1].Split(' ')[0], Operation = (GitOperation)operation, Reference = reference, Before = before, After = Word("after"),
            Time = words.TryGetValue("time", out var time) && time is long seconds ? seconds : 0, Copy = Word("copy"), More = Word("more") ?? ""
        };
    }
}

/// <summary>
/// Points to go back to. Before anything moves a branch, the state is written down as a commit of its own in one
/// reference, with the old state as a parent, so Git never throws it away. It is never sent to a server.
/// </summary>
public sealed partial class GitRepository
{
    private const string Chain = "refs/margib/undo", HeadsStart = "refs/heads/";

    /// <summary>Removed tags that have words of their own stay here as long as they can come back.</summary>
    private const string KeptTags = "refs/margib/tags/";

    /// <summary>So many entries are shown and kept. The older ones go only now and then, because the whole chain has to be written anew.</summary>
    private const int KeptSteps = 20, MostSteps = 2 * KeptSteps;

    /// <summary>The names that Git always gives to an empty folder, by the two kinds of repositories.</summary>
    private const string NoFiles = "4b825dc642cb6eb9a060e54bf8d69288fbee4904", NoFiles256 = "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321";

    /// <summary>What stands under a name, also a tag with words of its own; null for nothing.</summary>
    private string? TargetOf(string name, string kind = "")
    {
        var answer = Ask("rev-parse", "--verify", "--quiet", "--end-of-options", name + kind).Answer();
        return answer.Code == 0 ? answer.Text.Trim() : null;
    }

    private string? CommitAt(string name) => CommitsAt(name)[0];

    /// <summary>Several at once, because on Windows starting Git takes longer than its work.</summary>
    private string?[] CommitsAt(params string[] names)
    {
        var lines = Ask("cat-file", "--batch-check=%(objectname) %(objecttype)").Send(string.Concat(names.Select(n => n + "^{commit}\n"))).Run().Text.Split('\n');
        return names.Select((_, i) => i < lines.Length && lines[i].Split(' ') is { Length: 2 } words && words[1] == "commit" ? words[0] : null).ToArray();
    }

    /// <summary>Whether a server has it. What a server has is never changed.</summary>
    public bool IsSent(string commit) => Ask("rev-list", "--max-count=1", commit, "--not", "--remotes", "--").Run().Text.Length == 0;

    /// <summary>The whole name of the present branch, or HEAD without one.</summary>
    private string Present => Place.Head.Branch is { } name ? HeadsStart + name : "HEAD";

    /// <summary>Writes an entry, and gives back its name.</summary>
    private string WriteEntry(string words, params string?[] parents)
    {
        string? parent = parents.FirstOrDefault();
        // The first entry writes the empty folder, and the others only name it
        string tree = parent == null ? Act("hash-object", "-t", "tree", "-w", "--stdin").Run().Text.Trim() : parent.Length == 40 ? NoFiles : NoFiles256;
        var arguments = new List<string> { "-c", "commit.gpgsign=false", "commit-tree", tree };
        foreach (string one in parents.OfType<string>().Distinct()) arguments.AddRange(new[] { "-p", one });
        return Act(arguments.ToArray()).Send(words).AsProgram().Run().Text.Trim();
    }

    private GitPoint AddStep(string earlier, GitPoint step)
    {
        var added = step.With(step.After);
        (added.Id, added.Earlier) = (WriteEntry(step.Words, earlier, step.Before, step.Copy), earlier);
        return added;
    }

    /// <summary>Fails when another program was faster.</summary>
    private void MoveChain(string to, string from) => Act("update-ref", Chain, to, from).Run();

    private GitPoint Begin(GitOperation operation, string reference, string before, string? copy, string more, string? last)
    {
        var step = AddStep(last ?? WriteEntry("{\"v\":1}"), // with an empty beginning the chain never leads into the real history
            new GitPoint { Operation = operation, Reference = reference, Before = before, Copy = copy, More = more, Time = DateTimeOffset.UtcNow.ToUnixTimeSeconds() });
        MoveChain(step.Id, last ?? "");
        return step;
    }

    /// <summary>Runs something that moves the present branch, with a point to go back to.</summary>
    private void Recorded(GitOperation operation, Action run, string more = "")
    {
        // Before the first commit there is nothing to go back to
        var now = CommitsAt("HEAD", Chain);
        if (now[0] is { } before) RecordedAt(operation, Present, before, null, more, now[1], run);
        else run();
    }

    private void RecordedAt(GitOperation operation, string reference, string before, string? copy, string more, Action run) => RecordedAt(operation, reference, before, copy, more, CommitAt(Chain), run);

    private void RecordedAt(GitOperation operation, string reference, string before, string? copy, string more, string? last, Action run)
    {
        var step = Begin(operation, reference, before, copy, more, last);
        bool isDone = false;
        try
        {
            run();
            isDone = true;
        }
        finally
        {
            // The operation counts, and not whether its entry could be finished
            try
            {
                string after = TargetOf(reference) ?? "";
                if (after == before && copy == null && (isDone || Place.Unfinished == null)) MoveChain(step.Earlier, step.Id);
                else if (isDone) End(step, step.With(after));
            }
            catch (Exception ex) when (ex is GitException or System.IO.IOException) { }
        }
    }

    /// <summary>Ends an entry with everything that became known.</summary>
    private void End(GitPoint step, GitPoint whole)
    {
        string id = AddStep(step.Earlier, whole).Id;
        MoveChain(id, step.Id);
        // Every time would be a waste, and the names are as good as thrown dice
        if (id[0] is '0' or '1') Shorten();
    }

    /// <summary>Writes down how an operation ended that has stopped on its way.</summary>
    private void Close(GitPoint step)
    {
        string after = TargetOf(step.Reference) ?? "";
        if (after == step.Before) MoveChain(step.Earlier, step.Id);
        else End(step, step.With(after));
    }

    /// <summary>The last operations, the newest first.</summary>
    public List<GitPoint> Steps()
    {
        var steps = new List<GitPoint>();
        // Without any operation yet Git only complains that there is no such name
        foreach (string record in Ask("log", "-z", "--first-parent", "--no-show-signature", "--max-count=" + KeptSteps, "--format=%H%x1f%P%x1f%B", Chain, "--").Answer().Text.Split('\0'))
            if (GitPoint.Read(record) is { } step) steps.Add(step);
            else break;
        return steps;
    }

    private void Shorten()
    {
        if (!int.TryParse(Ask("rev-list", "--count", "--first-parent", Chain, "--").Run().Text.Trim(), out int count) || count <= MostSteps) return;
        var steps = Steps();
        if (steps.Count == 0) return;
        string earlier = WriteEntry("{\"v\":1}");
        foreach (var step in Enumerable.Reverse(steps)) earlier = AddStep(earlier, step).Id;
        MoveChain(earlier, steps[0].Id);
        foreach (string name in Ask("for-each-ref", "--format=%(refname)", KeptTags).Run().Text.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries))
            if (!steps.Any(s => s.More.Contains(name.Substring(KeptTags.Length)))) Act("update-ref", "-d", name).Run();
    }

    /// <summary>The operation that would be taken back now. One that was broken off before it did anything is passed over.</summary>
    public GitPoint? LastStep()
    {
        var steps = Steps();
        var last = steps.Find(s => s.After != null || Place.Unfinished != null || TargetOf(s.Reference) != s.Before);
        if (last != null) last.Newest = steps[0].Id;
        return last;
    }

    /// <summary>Whether the last operation can be taken back.</summary>
    public GitWay WayBack(GitPoint step)
    {
        if (step.Operation == GitOperation.DropStash) return GitWay.Free;
        if (step.Operation == GitOperation.Typed) return WayBefore(step);
        bool isHere = step.Reference == Present;
        string now = TargetOf(step.Reference) ?? "";
        // After a break the branch can stand anywhere, so only what no server has may go
        if (step.After == null) return now.Length == 0 || isHere && (now == step.Before || !IsSent(now)) ? GitWay.Broken : GitWay.Changed;
        if (now != step.After || !isHere && (step.MovesFiles || step.Operation is GitOperation.Commit or GitOperation.Amend)) return GitWay.Changed;
        // What came from the server is there in any case, and going back takes nothing from it
        return step.After.Length > 0 && step.Operation != GitOperation.Pull && IsSent(step.After) ? GitWay.Sent : GitWay.Free;
    }

    /// <summary>Takes the last operation back. Gives back the description of a commit that is no more.</summary>
    /// <param name="step">What <see cref="LastStep"/> has just found.</param>
    /// <param name="way">What <see cref="WayBack"/> has just said about it.</param>
    public string? Undo(GitPoint step, GitWay way)
    {
        // An unfinished operation has its own way back, unless this very one was broken off
        if (step.After != null) CheckFinished();
        if (way is not (GitWay.Free or GitWay.Broken)) throw new GitException(GitReason.Unknown);
        // Another program may have been faster
        var now = CommitsAt(Chain, step.Reference);
        if (now[0] != step.Newest || step.After != null && step.Operation is not (GitOperation.DropStash or GitOperation.Typed) && (now[1] ?? "") != step.After) throw new GitException(GitReason.Unknown);
        string? words = null;
        switch (step.Operation)
        {
            case GitOperation.Commit or GitOperation.Amend:
                string after = step.After ?? CommitAt("HEAD") ?? throw new GitException(GitReason.Unknown);
                if (after == step.Before) break;
                var files = Ask("diff-tree", "-r", "-z", "--no-renames", "--name-only", step.Before, after, "--").Run().Bytes;
                words = Ask("log", "--max-count=1", "--no-show-signature", "--no-color", "--encoding=UTF-8", "--format=%B", after, "--").Run().Text.Trim();
                Act("reset", "--quiet", "--soft", step.Before, "--").Run();
                if (files.Length > 0) Act(new[] { "reset", "--quiet" }.Concat(FromInput).ToArray()).Send(files).Run();
                break;
            case GitOperation.DeleteBranch:
                Act("update-ref", step.Reference, step.Before, "").Run();
                var server = step.More.Split('\n');
                if (server.Length < 2) break;
                string branch = "branch." + step.Reference.Substring(HeadsStart.Length);
                Act("config", "--local", branch + ".remote", server[0]).Run();
                Act("config", "--local", branch + ".merge", server[1]).Run();
                break;
            case GitOperation.DeleteTag:
                Act("update-ref", step.Reference, step.More.Length > 0 ? step.More : step.Before, "").Run();
                if (step.More.Length > 0) Act("update-ref", "-d", KeptTags + step.More).Answer();
                break;
            case GitOperation.DropStash:
                Act("stash", "store", "--quiet", "-m", step.More, step.Copy ?? throw new GitException(GitReason.Unknown)).Run();
                break;
            case GitOperation.Typed: GoBefore(step); break;
            default: // keeps changes that are not recorded, or refuses and touches nothing
                Act("reset", "--quiet", "--keep", step.Before, "--").Run();
                break;
        }
        MoveChain(step.Earlier, step.Newest);
        return words;
    }
}
