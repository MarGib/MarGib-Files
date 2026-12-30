using System.IO;

namespace MarGibFiles.Git;

/// <summary>
/// Runs a typed command, with a point to go back to where it changes something. Which one that will be is not known
/// before, so all branches, tags and put aside changes are compared.
/// </summary>
public sealed partial class GitRepository
{
    /// <summary>The last commits of branches of a server that were written over.</summary>
    private const string KeptEnds = "refs/margib/server/";
    private const int MostEnds = 20;

    /// <summary>Commands that move no branch and touch no file that has changes.</summary>
    private static readonly HashSet<string> Harmless = new((" status log diff show blame annotate grep shortlog describe rev-parse rev-list ls-files ls-tree ls-remote cat-file for-each-ref show-ref show-branch " +
        "name-rev merge-base whatchanged count-objects help version check-ignore check-attr check-ref-format var cherry range-diff fetch push add stage mv config remote init clone worktree notes bugreport diagnose " +
        "diff-files diff-index diff-tree difftool fsck gc maintenance merge-tree pack-refs prune repack verify-commit verify-tag verify-pack archive bundle format-patch hash-object").Split(' '));

    /// <summary>Everything that a command can move.</summary>
    private sealed class State
    {
        public string? Branch, Commit;
        public readonly Dictionary<string, string> Refs = new();
        public List<(string Id, string Words)> Shelf = new();
    }

    private State StateNow(bool withShelf)
    {
        var state = new State { Branch = Place.Head.Branch is { } name ? HeadsStart + name : null };
        foreach (string line in Ask("for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags").Run().Text.Split('\n'))
            if (line.LastIndexOf(' ') is > 0 and var at) state.Refs[line.Substring(0, at)] = line.Substring(at + 1);
        state.Commit = state.Branch == null ? CommitAt("HEAD") : state.Refs.TryGetValue(state.Branch, out string? id) ? id : null;
        if (withShelf) state.Shelf = Shelved().Select(s => (s.Commit.Id, s.Words)).ToList();
        return state;
    }

    /// <summary>What the entry of a typed command holds, one after the other with a zero byte between them.</summary>
    private sealed class Notes
    {
        /// <summary>How the present branch goes back: "soft" for only the branch, "mixed" with what is prepared, "keep" with the files.</summary>
        public string? How;
        public readonly List<(string Name, string Old, string New)> Refs = new();

        /// <summary>The branch before and after, empty for none, when it is another one.</summary>
        public (string Old, string New)? Branch;

        /// <summary>A branch with the one of the server that it followed.</summary>
        public readonly List<(string Name, string Remote, string To)> Upstreams = new();

        /// <summary>Removed entries, the newest first.</summary>
        public List<(string Id, string Words)> Shelf = new();
        public string? Copy;

        /// <summary>Files that lost changes, with their state after the command.</summary>
        public List<(string Path, string State)> Files = new();

        /// <summary>A server had the new commit already.</summary>
        public bool IsKnown;

        public string Text
        {
            get
            {
                var words = new List<string>();
                void Add(string kind, string a = "", string b = "", string c = "") => words.AddRange(new[] { kind, a, b, c });
                if (How != null) Add("how", How);
                foreach (var (name, old, now) in Refs) Add("ref", name, old, now);
                if (Branch is var (before, after)) Add("branch", before, after);
                foreach (var (name, remote, to) in Upstreams) Add("upstream", name, remote, to);
                foreach (var (id, text) in Shelf) Add("shelf", id, text);
                if (Copy != null) Add("copy", Copy);
                foreach (var (path, state) in Files) Add("file", path, state);
                if (IsKnown) Add("known");
                return string.Join("\0", words);
            }
        }

        public static Notes Read(string text)
        {
            var (notes, words) = (new Notes(), text.Split('\0'));
            for (int i = 0; i + 3 < words.Length; i += 4)
            {
                var (a, b, c) = (words[i + 1], words[i + 2], words[i + 3]);
                switch (words[i])
                {
                    case "how": notes.How = a; break;
                    case "ref": notes.Refs.Add((a, b, c)); break;
                    case "branch": notes.Branch = (a, b); break;
                    case "upstream": notes.Upstreams.Add((a, b, c)); break;
                    case "shelf": notes.Shelf.Add((a, b)); break;
                    case "copy": notes.Copy = a; break;
                    case "file": notes.Files.Add((a, b)); break;
                    case "known": notes.IsKnown = true; break;
                }
            }
            return notes;
        }
    }

    /// <summary>Enough to notice that a file was changed again.</summary>
    private string StateOf(string path) => new FileInfo(Place.Full(path)) is { Exists: true } file ? $"{file.Length} {file.LastWriteTimeUtc.Ticks}" : "";

    /// <summary>Runs a command in a folder and gives back its code.</summary>
    /// <param name="agreed">What it takes away has to be what the user has agreed to.</param>
    /// <param name="tell">Gets the output as it comes.</param>
    /// <param name="hasPoint">Whether it can be taken back.</param>
    public int RunTyped(GitOrder order, string folder, GitLosses? agreed, IGitBin bin, Action<byte[], int> tell, CancellationToken cancel, out bool hasPoint)
    {
        hasPoint = false;
        Check(GitAccess.Change);
        var losses = Losses(order, folder);
        if (losses?.Print != agreed?.Print) throw new GitException(GitReason.ChangedMeanwhile);
        bool isHarmless = order.IsHelp || Harmless.Contains(order.Name);
        string? last = isHarmless ? null : Steps().FirstOrDefault()?.Id;
        // Files that a command writes over or deletes go to the Recycle Bin before
        var moved = new List<string>();
        int code = -1;
        try
        {
            if (losses != null)
                foreach (string file in losses.Danger == GitDanger.Remove ? losses.Covered.Concat(losses.Files) : losses.Covered)
                {
                    string path = Place.Full(file);
                    if (!File.Exists(path)) continue;
                    bin.Put(path);
                    moved.Add(path);
                }
            code = isHarmless ? RunHarmless(losses, Start) : WithPoint(order, losses, Start);
        }
        finally
        {
            if (code != 0)
                foreach (string path in moved)
                    try { if (!File.Exists(path)) bin.Restore(path); }
                    catch (IOException) { } // it is in the bin still
        }
        hasPoint = !isHarmless && Steps().FirstOrDefault() is { } now && now.Id != last;
        return code;

        int Start()
        {
            // The same settings as in a terminal, only the colors are asked for and nothing can wait for an answer
            var call = Within(folder, GitAccess.Change, new[] { "-c", "color.ui=always", "-c", "core.pager=cat" }.Concat(order.Words));
            call.More["GIT_EDITOR"] = call.More["GIT_SEQUENCE_EDITOR"] = "false";
            call.More["GIT_PAGER"] = "cat";
            call.More["TERM"] = "xterm-256color";
            call.More["LANGUAGE"] = System.Environment.GetEnvironmentVariable("LANGUAGE") ?? "";
            (call.Cancel, call.Tell) = (cancel, tell);
            return call.Answer().Code;
        }
    }

    private int RunHarmless(GitLosses? losses, Func<int> run)
    {
        if (losses?.Ends.Count > 0)
        {
            // The commits at which a server stood, before it is written over
            foreach (string id in losses.Ends) Act("update-ref", $"{KeptEnds}{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}-{id.Substring(0, 10)}", id).Run();
            foreach (string old in Ask("for-each-ref", "--sort=-refname", "--format=%(refname)", KeptEnds).Run().Text.Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries).Skip(MostEnds)) Act("update-ref", "-d", old).Run();
        }
        return run();
    }

    private int WithPoint(GitOrder order, GitLosses? losses, Func<int> run)
    {
        // These have a way back of their own
        GitOperation? operation = order.Name switch
        {
            "commit" => order.Parts.Has("", "--amend") ? GitOperation.Amend : GitOperation.Commit,
            "pull" => GitOperation.Pull, "merge" => GitOperation.Merge, "rebase" => GitOperation.Rebase, "revert" => GitOperation.Revert, "cherry-pick" => GitOperation.Move,
            _ => null
        };
        if (operation is not { } own) return WithNotes(order, losses, run);
        int code = 0;
        if (Place.Unfinished != null || order.Parts.Has("", "--continue", "--abort", "--skip", "--quit"))
        {
            var step = OpenStep();
            code = run();
            if (Place.Unfinished == null) AfterAll(step);
            return code;
        }
        try { Recorded(own, () => { if ((code = run()) != 0) throw new GitException(GitReason.Unknown); }); }
        catch (GitException) when (code != 0) { } // Git has said why in its output
        return code;
    }

    private int WithNotes(GitOrder order, GitLosses? losses, Func<int> run)
    {
        bool isShelf = order.Name == "stash" && order.Parts.Plain.FirstOrDefault() is "drop" or "clear";
        var before = StateNow(isShelf);
        // Before the first commit there is nothing to go back to
        if (before.Commit is not { } commit) return run();
        var lost = losses is { Danger: GitDanger.Discard, CanUndo: true } ? losses.Files : new();
        var first = new Notes { Copy = lost.Count == 0 ? null : losses!.Copy };
        var config = Place.Config;
        var step = Begin(GitOperation.Typed, before.Branch ?? "HEAD", commit, first.Copy, first.Text, CommitAt(Chain));
        try { return run(); }
        finally
        {
            // Whatever the command has said, something may have changed. It counts, and not whether its entry could be finished.
            try { FinishNotes(order, before, StateNow(isShelf), lost, first, config, step); }
            catch (Exception ex) when (ex is GitException or IOException) { }
        }
    }

    private void FinishNotes(GitOrder order, State before, State after, List<string> lost, Notes notes, GitConfig config, GitPoint step)
    {
        foreach (var pair in before.Refs)
        {
            string now = after.Refs.TryGetValue(pair.Key, out string? id) ? id : "";
            // The present branch goes back in its own way
            if (now == pair.Value || pair.Key == before.Branch && after.Branch == before.Branch) continue;
            notes.Refs.Add((pair.Key, pair.Value, now));
            if (now.Length == 0 && pair.Key.StartsWith(HeadsStart, StringComparison.Ordinal) && config.Upstream(pair.Key.Substring(HeadsStart.Length)) is var (remote, to)) notes.Upstreams.Add((pair.Key.Substring(HeadsStart.Length), remote, to));
        }
        notes.Shelf = before.Shelf.Where(e => !after.Shelf.Contains(e)).ToList();
        notes.Files = lost.Select(f => (f, StateOf(f))).ToList();
        if (after.Branch != before.Branch && notes.Files.Count + notes.Refs.Count > 0) notes.Branch = (before.Branch ?? "", after.Branch ?? "");
        if (after.Branch == before.Branch && after.Commit != before.Commit)
            notes.How = order.Name switch
            {
                "reset" when order.Parts.Has("", "--soft") => "soft",
                "reset" when !order.Parts.Has("", "--hard", "--keep", "--merge") => "mixed",
                "update-ref" => "soft",
                _ => "keep"
            };
        if (notes.How == null && notes.Refs.Count + notes.Shelf.Count + notes.Files.Count == 0)
        {
            MoveChain(step.Earlier, step.Id);
            return;
        }
        string present = after.Commit ?? "";
        notes.IsKnown = notes.How != null && present.Length > 0 && IsSent(present);
        // Everything that nothing leads to any more hangs on the entry
        var kept = (notes.Copy == null ? new string[0] : new[] { notes.Copy }).Concat(notes.Shelf.Select(s => s.Id)).ToList();
        foreach (var (_, old, _) in notes.Refs)
        {
            string? commit = CommitAt(old);
            if (commit != old) Act("update-ref", KeptTags + old, old).Run();
            if (commit != null) kept.Add(commit);
        }
        var whole = step.With(present);
        (whole.Copy, whole.More) = (kept.Count > 1 ? WriteBundle(kept) : kept.FirstOrDefault(), notes.Text);
        End(step, whole);
    }

    /// <summary>One commit that holds many.</summary>
    private string WriteBundle(List<string> kept) => WriteEntry("", kept.Cast<string?>().ToArray());

    /// <summary>Whether a typed command can be taken back.</summary>
    private GitWay WayBefore(GitPoint step)
    {
        if (step.After == null) return GitWay.Changed;
        var notes = Notes.Read(step.More);
        if (notes.How != null || notes.Branch != null || notes.Files.Count > 0)
        {
            string expected = notes.Branch?.New ?? step.Reference;
            if (Present != (expected.Length == 0 ? "HEAD" : expected) || (CommitAt("HEAD") ?? "") != step.After) return GitWay.Changed;
        }
        if (notes.Refs.Any(r => (TargetOf(r.Name) ?? "") != r.New) || notes.Files.Any(f => StateOf(f.Path) != f.State)) return GitWay.Changed;
        return notes.How != null && !notes.IsKnown && IsSent(step.After) ? GitWay.Sent : GitWay.Free;
    }

    /// <summary>Takes a typed command back.</summary>
    private void GoBefore(GitPoint step)
    {
        if (WayBefore(step) != GitWay.Free) throw new GitException(GitReason.Unknown);
        var notes = Notes.Read(step.More);
        // Deleted ones first, because the present branch can be among them
        foreach (var (name, old, now) in notes.Refs) if (now.Length == 0) Act("update-ref", name, old, "").Run();
        foreach (var (name, remote, to) in notes.Upstreams)
        {
            Act("config", "--local", $"branch.{name}.remote", remote).Run();
            Act("config", "--local", $"branch.{name}.merge", HeadsStart + to).Run();
        }
        if (notes.Branch is var (branch, _))
        {
            if (branch.Length == 0) Act("switch", "--quiet", "--detach", step.Before).Run();
            else if (step.After == step.Before) Act("symbolic-ref", "HEAD", branch).Run();
            else Act("switch", "--quiet", "--no-guess", branch.Substring(HeadsStart.Length)).Run();
        }
        foreach (var (name, old, now) in notes.Refs) if (now.Length > 0) Act("update-ref", name, old, now).Run();
        if (notes.How != null) Act("reset", "--quiet", "--" + notes.How, step.Before, "--").Run();
        if (notes.Copy is { } copy && notes.Files.Count > 0)
        {
            var names = notes.Files.Select(f => f.Path).ToList();
            var known = NamesIn("ls-files", "-z", "--full-name");
            // The second parent of the copy is what was prepared
            foreach (var (from, to) in new[] { (copy, "--worktree"), (copy + "^2", "--staged") })
            {
                var there = NamesIn("ls-tree", "-r", "-z", "--name-only", "--full-tree", from);
                // One that is neither there nor known here is passed over
                var some = names.Where(n => there.Contains(n) || known.Contains(n)).ToList();
                if (some.Count > 0) Act(new[] { "restore", "--quiet", "--source=" + from, to }.Concat(FromInput).ToArray()).SendPaths(some).Run();
            }
        }
        foreach (var (id, words) in Enumerable.Reverse(notes.Shelf)) Act("stash", "store", "--quiet", "-m", words, id).Run();
        foreach (var (_, old, _) in notes.Refs) if (TargetOf(KeptTags + old) != null) Act("update-ref", "-d", KeptTags + old).Run();
    }

    private HashSet<string> NamesIn(params string[] arguments) => new(Ask(arguments).Run().Text.Split('\0'));
}
