using System.Text;
using MarGibFiles.Git;
using static MarGibFiles.Tests.GitChecks;

namespace MarGibFiles.Tests;

/// <summary>Going back, parts of files, corrections, and changes that are put aside.</summary>
internal static class GitDailyChecks
{
    /// <summary>Everything that a step back may not change: files, what is prepared, branches.</summary>
    internal static string Everything(GitFolder f, string name)
    {
        var files = Directory.GetFiles(f[name]).OrderBy(p => p, StringComparer.Ordinal).Select(p => Path.GetFileName(p) + " " + Convert.ToBase64String(File.ReadAllBytes(p)));
        return string.Join("\n", files) + "\n" + f.Git(name, "for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags", "refs/remotes") + "\n" + f.Git(name, "status", "--porcelain=v2", "--branch");
    }

    private static void ForgetTheRest(GitFolder f, string name)
    {
        f.Git(name, "reflog", "expire", "--expire=now", "--all");
        f.Git(name, "gc", "-q", "--prune=now");
    }

    private static (GitPoint Step, GitWay Way)? Last(GitRepository r) => r.LastStep() is { } step ? (step, r.WayBack(step)) : null;
    private static string? UndoLast(GitRepository r) => Last(r) is var (step, way) ? r.Undo(step, way) : throw new Exception("no step");

    public static void ACommitIsTakenBack() => With(f =>
    {
        var one = f.Repository("one");
        Check.True(one.LastStep() == null, "there is a step");
        f.Write("one/a.txt", "changed\n");
        f.Write("one/ż.txt", "new\n");
        f.Write("one/other.txt", "prepared by another program\n");
        f.Git("one", "add", "other.txt");
        string before = Everything(f, "one");
        var chosen = one.Status().Changes.Where(c => c.Path != "other.txt").ToList();
        one.Commit("Zażółć \"it\\\n\nMore words", chosen);
        var (step, way) = Last(one)!.Value;
        Check.Same((GitOperation.Commit, "refs/heads/main", GitWay.Free), (step.Operation, step.Reference, way));
        ForgetTheRest(f, "one");
        Same("Zażółć \"it\\\n\nMore words", one.Undo(step, way)!);
        Same(before, Everything(f, "one"));
        Check.True(one.LastStep() == null, "the step is still there");
        Fails(() => one.Undo(step, way), "undone twice");

        // A hook that refuses leaves nothing behind
        f.Program_("one/.git/hooks/pre-commit", "exit 1");
        one.Trust(Fails(() => one.Commit("No", chosen)).Found);
        Fails(() => one.Commit("No", chosen));
        Check.True(one.LastStep() == null, "a refused commit left a step");
        Same(before, Everything(f, "one"));
        File.Delete(f["one/.git/hooks/pre-commit"]);

        // Another program went on, so nothing is taken back
        one.Commit("Again", chosen);
        f.Git("one", "commit", "-q", "--allow-empty", "-m", "By hand");
        (step, way) = Last(one)!.Value;
        Check.Same(GitWay.Changed, way);
        before = Everything(f, "one");
        Fails(() => one.Undo(step, way));
        Same(before, Everything(f, "one"));
        // The history of the user shows nothing of all this
        Check.Same(3, Log(one, "", false, 0).Count);
        Check.True(!f.Git("one", "log", "--format=%an").Contains("MarGib"), "the program is an author");
    });

    public static void GettingFromAServerIsTakenBack() => With(f =>
    {
        var none = CancellationToken.None;
        var one = f.Repository("one");
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git("server.git", "symbolic-ref", "HEAD", "refs/heads/main");
        f.Git("one", "remote", "add", "origin", "../server.git");
        one.Push(none);
        f.Git("", "clone", "-q", "server.git", "two");
        f.Author("two");
        var two = f.Open("two");
        f.Write("one/b.txt", "b\n");
        one.Commit("More", one.Status().Changes);
        var sent = one.LastStep()!;
        Check.Same(GitWay.Free, one.WayBack(sent));
        one.Push(none);
        Check.Same(GitWay.Sent, one.WayBack(sent));
        Fails(() => one.Undo(sent, GitWay.Sent));

        // Work that is not recorded yet stays
        f.Write("two/a.txt", "not recorded\n");
        two.Fetch(none);
        string before = Everything(f, "two");
        two.Pull(none);
        var (step, way) = Last(two)!.Value;
        Check.Same((GitOperation.Pull, GitWay.Free), (step.Operation, way));
        Check.True(two.Undo(step, way) == null, "words came back");
        Same(before, Everything(f, "two"));
        // With nothing new there is nothing to take back
        two.Pull(none);
        two.Pull(none);
        Check.Same(1, two.Steps().Count);
        // A file that would be lost: Git refuses and nothing changes
        f.Write("two/b.txt", "worked on\n");
        before = Everything(f, "two");
        Fails(() => UndoLast(two));
        Same(before, Everything(f, "two"));
        Check.Same(1, two.Steps().Count);
        // Nothing of it goes to the server
        two.Push(none);
        Check.True(!f.Git("server.git", "for-each-ref").Contains("margib"), "the server has steps");
    });

    public static void TheChainStaysShort() => With(f =>
    {
        var one = f.Repository("one");
        for (int n = 0; n < 45; n++)
        {
            f.Write("one/a.txt", n + "\n");
            one.Commit("Change " + n, one.Status().Changes);
        }
        Check.Same(20, one.Steps().Count);
        int kept = int.Parse(f.Git("one", "rev-list", "--count", "--first-parent", "refs/margib/undo"));
        Check.True(kept is >= 20 and <= 46, "kept " + kept);
        ForgetTheRest(f, "one");
        for (int n = 44; n >= 25; n--) Same("Change " + n, UndoLast(one)!);
        Same("44\n", File.ReadAllText(f["one/a.txt"]));
        Check.Same(26, Log(one, "", false, 0).Count);
    });

    public static void ABrokenOperationIsTakenBack() => With(f =>
    {
        var one = f.Repository("one");
        f.Write("one/a.txt", "changed\n");
        string before = Everything(f, "one");
        one.Commit("Broken off", one.Status().Changes);
        // As if the program was killed before it wrote how the operation ended
        string after = f.Git("one", "rev-parse", "HEAD"), words = f.Git("one", "log", "-1", "--format=%B", "refs/margib/undo").Replace($",\"after\":\"{after}\"", "");
        Check.True(!words.Contains(after), words);
        var parents = f.Git("one", "log", "-1", "--format=%P", "refs/margib/undo").Split(' ');
        f.Git("one", "update-ref", "refs/margib/undo", f.Git("one", "commit-tree", f.Git("one", "rev-parse", "refs/margib/undo^{tree}"), "-p", parents[0], "-p", parents[1], "-m", words));
        var (step, way) = Last(one)!.Value;
        Check.Same((null, GitWay.Broken), (step.After, way));
        Same("Broken off", one.Undo(step, way)!);
        Same(before, Everything(f, "one"));
        Check.True(one.LastStep() == null, "the step is still there");
    });

    private static GitChosen Chosen(GitRepository r, string name, params int[] parts)
    {
        var change = r.Status().Changes.Single(c => c.Path == name);
        var pair = r.Read("HEAD", null, change);
        Check.True(r.HasParts(change, pair), name + " has no parts");
        return new GitChosen { Change = change, Seen = pair, Parts = new HashSet<int>(parts) };
    }

    public static void PartsOfAFileAreRecorded() => With(f =>
    {
        var one = f.Repository("one");
        // The same lines again and again, so a part could land at a wrong place
        static string Text(int[] changed, bool more, string end)
        {
            var lines = new List<string>();
            for (int n = 0; n < 90; n++)
            {
                lines.Add(changed.Contains(n / 30) && n % 30 == 15 ? "żółw " + n / 30 : new[] { "a", "b", "c", "d", "e" }[n % 5]);
                if (more && n == 5) lines.AddRange(new[] { "new", "newer" });
            }
            return string.Join(end, lines);
        }
        // Git for Windows turns the ends of lines from the start, and other settings leave them
        foreach (var (end, last, turns) in new[] { ("\n", "\n", "false"), ("\r\n", "\r\n", "false"), ("\n", "", "false"), ("\r\n", "\r\n", "true"), ("\r\n", "", "true") })
        {
            f.Git("one", "config", "core.autocrlf", turns);
            f.Write("one/ł ą.txt", Text(new int[0], false, end) + last);
            f.Write("one/b.txt", Text(new int[0], false, end) + last);
            f.Git("one", "add", "-A");
            f.Git("one", "commit", "-q", "--allow-empty", "-m", "Before");
            string after = Text(new[] { 1, 2 }, true, end) + last + "end";
            f.Write("one/ł ą.txt", after);
            f.Write("one/b.txt", Text(new[] { 0, 2 }, false, end) + last);
            f.Write("one/new.txt", "new\n");
            var whole = one.Status().Changes.Where(c => c.Path == "new.txt").ToList();
            string before = Everything(f, "one"), old = Encoding.UTF8.GetString(one.FileIn("HEAD", "ł ą.txt"));
            var seen = Chosen(one, "ł ą.txt").Seen;
            Check.Same(4, new GitComparison(Encoding.UTF8.GetString(seen.Before!), Encoding.UTF8.GetString(seen.After!), false).Starts().Count);
            foreach (var parts in new[] { new[] { 0, 2 }, new[] { 1, 3 }, new[] { 0, 1, 2, 3 } })
            {
                string what = $"{string.Join(",", parts)} {end.Length} {last.Length} {turns}";
                one.Commit("Parts", whole, new[] { Chosen(one, "ł ą.txt", parts), Chosen(one, "b.txt", 1) }, false);
                Same(after, File.ReadAllText(f["one/ł ą.txt"]));
                // What is left is just the rest
                var left = one.Status();
                Check.True(left.Changes.All(c => !c.IsPartlyPrepared && !c.IsUntracked), what);
                Check.Same(parts.Length == 4 ? 1 : 2, left.Changes.Count, what);
                string recorded = Encoding.UTF8.GetString(one.FileIn("HEAD", "ł ą.txt"));
                foreach (var (n, words) in new[] { (0, "new"), (1, "żółw 1"), (2, "żółw 2"), (3, "end") }) Check.Same(parts.Contains(n), recorded.Contains(words), $"{what} {words}");
                // Just these places, and nothing else
                Same(Text(parts.Where(p => p is 1 or 2).ToArray(), parts.Contains(0), "\n") + last.Replace("\r", "") + (parts.Contains(3) ? "end" : ""), recorded.Replace("\r", ""));
                // Every end of a line is of one kind
                Check.True(recorded.Contains("\r\n") == old.Contains("\r\n") && (!recorded.Contains("\r\n") || recorded.Replace("\r\n", "").IndexOf('\n') < 0), what + ": ends of lines");
                Check.True(!File.Exists(f["one/.git/margib-index"]), "the list stayed");
                UndoLast(one);
                Same(before, Everything(f, "one"));
            }
            f.Git("one", "add", "-A");
            f.Git("one", "commit", "-q", "-m", "All");
            f.Git("one", "rm", "-q", "new.txt");
            f.Git("one", "commit", "-q", "-m", "Without");
        }

        // Changed after it was shown
        f.Write("one/a.txt", "first\n");
        var stale = Chosen(one, "a.txt", 0);
        f.Write("one/a.txt", "second\n");
        string state = Everything(f, "one");
        Check.Same(GitReason.ChangedMeanwhile, Fails(() => one.Commit("No", new GitChange[0], new[] { stale }, false)).Reason);
        // A hook that refuses
        f.Program_("one/.git/hooks/pre-commit", "exit 1");
        one.Trust(Fails(() => one.Commit("No", new GitChange[0], new[] { Chosen(one, "a.txt", 0) }, false)).Found);
        Fails(() => one.Commit("No", new GitChange[0], new[] { Chosen(one, "a.txt", 0) }, false));
        Same(state, Everything(f, "one"));
        Check.True(!File.Exists(f["one/.git/margib-index"]), "the list stayed");

        // Git keeps something else than what is on the disk, so no parts
        f.Write("one/.gitattributes", "a.txt filter=lfs\n");
        var change = one.Status().Changes.Single(c => c.Path == "a.txt");
        Check.True(!one.HasParts(change, new GitPair { Before = new byte[] { 65 }, After = new byte[] { 66 } }), "parts behind a filter");
    });

    public static void TheLastCommitIsCorrected() => With(f =>
    {
        Check.Same(GitLast.None, f.Empty("none").LastCommit().Last);
        var one = f.Repository("one");
        f.Write("one/a.txt", "one\n");
        one.Commit("Frist words", one.Status().Changes);
        Check.Same((GitLast.Free, "Frist words"), one.LastCommit());
        f.Write("one/a.txt", "two\n");
        f.Write("one/b.txt", "forgotten\n");
        string before = Everything(f, "one");
        int count = Log(one, "", false, 0).Count;

        // Only the words
        one.Commit("First words", new GitChange[0], new GitChosen[0], true);
        Same("one", f.Git("one", "show", "HEAD:a.txt"));
        Check.Same((GitLast.Free, "First words"), one.LastCommit());
        Same("First words", UndoLast(one)!);
        Same(before, Everything(f, "one"));
        // With a file, and with a part of another one
        var fresh = one.Status().Changes.Where(c => c.IsUntracked).ToList();
        one.Commit("First words", fresh, new[] { Chosen(one, "a.txt", 0) }, true);
        Check.Same((0, count), (one.Status().Changes.Count, Log(one, "", false, 0).Count));
        UndoLast(one);
        Same(before, Everything(f, "one"));

        // What a server has stays as it is
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git("one", "remote", "add", "origin", "../server.git");
        one.Push(CancellationToken.None);
        Check.Same(GitLast.Sent, one.LastCommit().Last);
        Fails(() => one.Commit("No", fresh, new GitChosen[0], true));
        // Nor is a commit that joins two branches
        f.Git("one", "switch", "-qc", "side");
        f.Git("one", "commit", "-q", "--allow-empty", "-m", "Side");
        f.Git("one", "switch", "-q", "main");
        f.Git("one", "merge", "-q", "--no-ff", "--no-edit", "side");
        Check.Same(GitLast.Merge, one.LastCommit().Last);
    });

    public static void FilesWithKeysAndIgnoredOnes() => With(f =>
    {
        var one = f.Repository("one");
        string key = "ghp_" + string.Concat(Enumerable.Repeat("x1", 18));
        f.Write("one/old key.txt", key + "\nrest\n");
        f.Write("one/ż.txt", "text\n");
        f.Git("one", "add", "-A");
        f.Git("one", "commit", "-qm", "More");
        // Removed is not added
        f.Write("one/old key.txt", "rest\n");
        f.Write("one/ż.txt", $"text\n{key}\n");
        f.Write("one/new.txt", "-----BEGIN RSA PRIVATE KEY-----\n");
        f.Write("one/fine.txt", "password = 1\n");
        f.Write("one/binary", "\0" + key);
        f.Write("one/large.txt", new string('x', 5 << 20) + $"\n{key}\n");
        Same("new.txt, ż.txt", string.Join(", ", one.WithKeys(one.Status().Changes).OrderBy(p => p, StringComparer.Ordinal)));
        foreach (string line in new[] { "  -----BEGIN OPENSSH PRIVATE KEY-----", key.Replace("ghp", "gho"), "github_pat_11ABC", "id=AKIAABCDEFGHIJKLMNOP" }) Check.True(GitGuard.HasKey(line), line);
        foreach (string line in new[] { "password = secret", "-----BEGIN PUBLIC KEY-----", "ghp_short", "AKIAabcdefghijklmnop", "github_pat_", "" }) Check.True(!GitGuard.HasKey(line), line);

        // Names that mean something else in the list of ignored files
        f.Write("one/.gitignore", "first");
        foreach (string name in new[] { "#a", "!b", "d[1].txt", "sub/h.txt", "ż ó.txt" })
        {
            f.Write("one/" + name, "x");
            Check.True(one.Ignore(GitGuard.Pattern(name), name) && one.Ignore(GitGuard.Pattern(name), name), name + " is kept");
            Check.True(one.WithNewFiles(one.Status()).Changes.All(c => c.Path != name), name + " is not ignored");
        }
        f.Write("one/d1.txt", "not this one");
        Check.True(one.Status().Changes.Any(c => c.Path == "d1.txt"), "too much is ignored");
        Same("first\n/#a\n/!b\n/d\\[1\\].txt\n/sub/h.txt\n/ż ó.txt\n", File.ReadAllText(f["one/.gitignore"]));
        Same(@"/g\ ", GitGuard.Pattern("g "));
        f.Write("one/x.log", "");
        one.Ignore(GitGuard.Ending("sub.d/x.log")!, "x.log");
        Check.True(one.Status().Changes.All(c => c.Path != "x.log"), "*.log is not ignored");
        Check.True(GitGuard.Ending(".gitignore") == null && GitGuard.Ending("a.b/none") == null, "an ending out of nothing");

        // One that Git keeps already: it stays on the disk and leaves the repository
        Check.True(!one.Ignore(GitGuard.Pattern("a.txt"), "a.txt"), "a.txt is not kept");
        one.StopKeeping("a.txt");
        var gone = one.Status().Changes.Where(c => c.Path == "a.txt").ToList();
        Check.Same((1, GitSign.Deleted), (gone.Count, gone[0].Sign));
        one.Commit("Not kept any more", gone, new GitChosen[0], false);
        Check.True(File.Exists(f["one/a.txt"]) && !f.Git("one", "ls-tree", "--name-only", "HEAD").Contains("a.txt"), "a.txt is still kept");
        Check.True(one.Status().Changes.All(c => c.Path != "a.txt"), "a.txt is new again");
        UndoLast(one);
        Check.True(File.Exists(f["one/a.txt"]) && f.Git("one", "ls-tree", "--name-only", "HEAD").Contains("a.txt"), "a.txt did not come back");

        Same("More, First", string.Join(", ", one.Descriptions()));
        Check.True(one.Template() == null, "a template out of nothing");
        f.Write("one/template", "What:\n# explains\n");
        f.Git("one", "config", "commit.template", "template");
        one.Trust(Fails(() => one.Template()).Found);
        Same("What:", GitGuard.WithoutComments(one.Template()!));
    });

    public static void ChangesArePutAsideAndComeBack() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/gone", "x\n");
        f.Write("r/old name", string.Concat(Enumerable.Repeat("same\n", 20)));
        r.Commit("Second", r.Status().Changes);
        Check.Same(0, r.Shelved().Count);
        Check.True(!r.Shelve("nothing", null), "nothing was put aside");

        // Changed, deleted, renamed and new ones, of which one stays
        f.Write("r/a.txt", "one\nTWO\nthree\n");
        f.Git("r", "rm", "-q", "gone");
        f.Git("r", "mv", "old name", "new name");
        f.Write("r/ż new/b.txt", "b\n");
        f.Write("r/stays", "s\n");
        var chosen = r.WithNewFiles(r.Status()).Changes.Where(c => c.Path != "stays").ToList();
        Check.Same(4, chosen.Count);
        Check.True(!r.IsMorePrepared(chosen), "more is prepared");
        f.Git("r", "add", "stays");
        Check.True(r.IsMorePrepared(chosen), "nothing more is prepared");
        f.Git("r", "reset", "-q", "stays");
        Check.True(r.Shelve("Half: of it", chosen), "nothing was put aside");
        Same("N stays", Listed(r.Status()));
        var entry = r.Shelved()[0];
        Check.Same(("Half: of it", "main"), (entry.Commit.Subject, entry.Branch));
        var files = r.FilesOf(entry);
        Same("M a.txt, D gone, N new name, D old name, N ż new/b.txt", string.Join(", ", files.Select(c => c.Letter + " " + c.Path)));
        var (from, to) = r.VersionsOf(entry, files[4]);
        Same("b\n", Encoding.UTF8.GetString(r.Read(from, to, files[4]).After!));
        (from, to) = r.VersionsOf(entry, files[0]);
        Same("one\nTWO\nthree\n", Encoding.UTF8.GetString(r.Read(from, to, files[0]).After!));

        // A new file in the way: nothing is touched
        f.Write("r/ż new/b.txt", "other\n");
        Same("ż new/b.txt", string.Join(", ", Fails(() => r.Unshelve(entry, false)).Files));
        Same("one\ntwo\nthree\n", File.ReadAllText(f["r/a.txt"]).Replace("\r", ""));
        Directory.Delete(f["r/ż new"], true);

        // Another program adds one in between, and the right one goes away
        f.Write("r/a.txt", "one\ntwo\nthree\nfour\n");
        f.Git("r", "stash", "push", "-q", "--", "a.txt");
        Check.Same(0, r.Unshelve(entry, false).Count);
        Same("b\n", File.ReadAllText(f["r/ż new/b.txt"]));
        Check.Same(6, r.WithNewFiles(r.Status()).Changes.Count);
        var left = r.Shelved();
        Check.Same((1, "", "main"), (left.Count, left[0].Commit.Subject, left[0].Branch));

        // The entry itself can be had back
        var (step, way) = Last(r)!.Value;
        Check.Same((GitOperation.DropStash, GitWay.Free), (step.Operation, way));
        r.Undo(step, way);
        var back = r.Shelved();
        Check.Same((2, entry.Commit.Id, "Half: of it"), (back.Count, back[0].Commit.Id, back[0].Commit.Subject));

        // Changes that do not fit together
        r.Commit("Third", r.WithNewFiles(r.Status()).Changes);
        f.Write("r/a.txt", "one\nother\nthree\nfive\n");
        r.Commit("Fourth", r.Status().Changes);
        Same("a.txt", string.Join(", ", r.Unshelve(left[0], false)));
        Check.Same(2, r.Shelved().Count);
        Fails(() => r.Unshelve(left[0], false));
        f.Git("r", "checkout", "-q", "HEAD", "--", "a.txt");

        // Everything, and the branch is clean; kept entries stay
        f.Write("r/new", "n");
        Check.True(r.Shelve("", null), "nothing was put aside");
        Same("", Listed(r.Status()));
        Check.Same(0, r.Unshelve(r.Shelved()[0], true).Count);
        Same("N new", Listed(r.Status()));
        Check.Same(3, r.Shelved().Count);
    });

    public static void ABranchIsChangedWithChangesPutAside() => With(f =>
    {
        var r = f.Repository("r");
        f.Git("r", "switch", "-qc", "other");
        f.Write("r/a.txt", "of the other\n");
        r.Commit("Other", r.Status().Changes);
        f.Git("r", "switch", "-q", "main");
        f.Write("r/a.txt", "mine\n");
        var other = r.References().Branches.Single(b => b.Name == "other");
        Check.Same(GitReason.WouldOverwrite, Fails(() => r.Switch(other)).Reason);
        r.ShelveAndSwitch(other);
        Same("of the other\n", File.ReadAllText(f["r/a.txt"]).Replace("\r", ""));
        Same("main", r.Shelved()[0].Branch);
        // When the branch cannot be had after all, nothing waits aside
        f.Git("r", "switch", "-q", "main");
        f.Write("r/a.txt", "again\n");
        Fails(() => r.ShelveAndSwitch(new GitReference { Name = "gone", Full = "refs/heads/gone" }));
        Same("again\n", File.ReadAllText(f["r/a.txt"]).Replace("\r", ""));
        Check.Same(1, r.Shelved().Count);
    });

    public static void BranchesAndTagsAreRemoved() => With(f =>
    {
        var none = CancellationToken.None;
        var r = f.Repository("r");
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git("r", "remote", "add", "origin", "../server.git");
        r.Push(none);
        f.Git("r", "branch", "merged");
        f.Git("r", "switch", "-qc", "work/ą");
        f.Write("r/b.txt", "b\n");
        r.Commit("Only here", r.Status().Changes);
        GitReference Of(string name) => r.References().All.Single(b => b.Shown == name);
        Fails(() => r.DeleteBranch(Of("work/ą")), "the present branch");
        r.Push(none);
        Check.Same(0, r.OnlyIn(Of("work/ą")).Count);
        f.Git("r", "switch", "-q", "main");
        f.Git("r", "push", "-q", "origin", "--delete", "work/ą");
        Same("Only here", string.Join(", ", r.OnlyIn(Of("work/ą")).Select(c => c.Subject)));
        Same("merged True, work/ą False", string.Join(", ", r.OldBranches(r.References()).OrderBy(b => b.Branch.Name).Select(b => $"{b.Branch.Name} {b.IsMerged}")));
        string before = Everything(f, "r"), config = File.ReadAllText(f["r/.git/config"]);
        r.DeleteBranch(Of("work/ą"));
        Check.True(r.References().Branches.All(b => b.Name != "work/ą"), "the branch is still there");
        ForgetTheRest(f, "r");
        UndoLast(r);
        Same(before, Everything(f, "r"));
        Check.Same(GitConfig.Parse(Encoding.UTF8.GetBytes(config)).Upstream("work/ą"), r.Place.Config.Upstream("work/ą"));

        // Tags with and without words
        r.CreateTag("plain", "HEAD", "");
        r.CreateTag("told", "HEAD", "Words of it");
        before = Everything(f, "r");
        foreach (string name in new[] { "plain", "told" })
        {
            r.DeleteTag(Of(name));
            ForgetTheRest(f, "r");
            UndoLast(r);
            Same(before, Everything(f, "r"));
        }
        Same("", f.Git("r", "for-each-ref", "refs/margib/tags"));
        Check.True(r.SendTag("told", none) && !r.SendTag("told", none), "sent wrongly");
        f.Git("r", "push", "-q", "origin", "merged");
        r.DeleteOnServer("origin", "merged", none);
        Check.True(!f.Git("server.git", "for-each-ref").Contains("merged"), "the server still has it");
    });
}
