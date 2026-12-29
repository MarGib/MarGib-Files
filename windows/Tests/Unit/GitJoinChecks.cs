using System.Text;
using MarGibFiles.Git;
using static MarGibFiles.Tests.GitChecks;

namespace MarGibFiles.Tests;

/// <summary>Joining, moving, reverting and putting in order, with everything that can stop half way.</summary>
internal static class GitJoinChecks
{
    /// <summary>Two branches that have changed the same lines of "a.txt". The present one is "main".</summary>
    private static GitRepository TwoBranches(GitFolder f, string name)
    {
        var r = f.Repository(name);
        void Record(string words)
        {
            f.Git(name, "add", "-A");
            f.Git(name, "commit", "-qm", words);
        }
        f.Write(name + "/both.txt", "1\n");
        f.Write(name + "/gone.txt", "text\nto\nstay\n");
        f.Write(name + "/ż ó.bin", "\0 first");
        Record("Second");
        f.Git(name, "switch", "-qc", "zdjęcia");
        f.Write(name + "/a.txt", "one\nTHEIRS\nthree\n");
        f.Write(name + "/gone.txt", "text\nto\nchange\n");
        f.Write(name + "/ż ó.bin", "\0 theirs");
        f.Write(name + "/new.txt", "same\ntheirs\n");
        f.Write(name + "/fits.txt", "fits\n");
        Record("On the other branch");
        f.Git(name, "switch", "-q", "main");
        f.Write(name + "/a.txt", "one\nMINE\nthree\n");
        f.Git(name, "rm", "-q", "gone.txt");
        f.Write(name + "/ż ó.bin", "\0 mine");
        f.Write(name + "/new.txt", "same\nmine\n");
        Record("On main");
        return r;
    }

    private static string Pieces(GitMerged merged) => string.Join(" / ", merged.Pieces.Select(p => (p.Same ?? $"[{p.Mine}|{p.Base}|{p.Other}]").Replace("\n", ".")));
    private static string TextOf(GitRepository r, string name) => Pieces(r.Merged(r.Conflicted().Single(c => c.Path == name))!);

    private static void SolveAll(GitFolder f, GitRepository r)
    {
        foreach (var file in r.Conflicted()) r.Take(file, GitSide.Mine, f);
    }

    private static void Undo(GitRepository r)
    {
        var step = r.LastStep()!;
        Check.Same(GitWay.Free, r.WayBack(step));
        r.Undo(step, GitWay.Free);
    }

    private static void Stops(Action action, string what = "") => Check.Same(GitReason.Conflict, Fails(action, what).Reason);

    public static void TheSidesAreTheOnesOfTheUser() => With(f =>
    {
        foreach (bool aside in new[] { false, true })
            foreach (string what in new[] { "merge", "rebase", "pick" })
            {
                string name = what + aside;
                var r = TwoBranches(f, name);
                if (aside)
                {
                    f.Write(name + "/both.txt", "not recorded\n");
                    f.Write(name + "/unknown.txt", "new\n");
                }
                string before = GitDailyChecks.Everything(f, name);
                var their = r.References().Branches.Single(b => b.Name == "zdjęcia");
                var commit = r.CommitsBetween("HEAD", their.Full).Single();
                if (r.WouldConflict(their.Full) is { } wrong) Check.Same(4, wrong.Count);
                GitReturn Run() => what switch { "merge" => r.Merge("zdjęcia", aside), "rebase" => r.Rebase("zdjęcia", their.Full, aside), _ => r.Pick(new[] { commit }, aside) };
                Stops(() => Run(), name);
                var standing = r.Standing()!;
                Check.Same(("main", true, what == "pick" ? "On the other branch" : "zdjęcia"), (standing.Mine, standing.IsOwn, standing.Other));
                Check.Same(what == "rebase" ? (1, 1) : null, standing.Turn);
                Same("one. / [MINE.|two.|THEIRS.] / three.", TextOf(r, "a.txt"));
                Same("same. / [mine.||theirs.]", TextOf(r, "new.txt"));
                var gone = r.Conflicted().Single(c => c.Path == "gone.txt");
                Check.True(gone.Mine == null && gone.Other != null && r.Merged(gone) == null, "a deleted file");
                var binary = r.Conflicted().Single(c => c.Path == "ż ó.bin");
                Check.True(r.Merged(binary) == null, "not a text");
                Same("\0 mine", Encoding.UTF8.GetString(r.Contents(binary.Mine!)));

                // All the way back
                Check.Same(GitReturn.Whole, r.Abort(f));
                Same(before, GitDailyChecks.Everything(f, name));
                Check.True(r.LastStep() == null && r.Standing() == null, "something is left");

                // And to the end
                Stops(() => Run());
                Stops(() => r.Finish());
                SolveAll(f, r);
                Check.True(!File.Exists(f[name + "/gone.txt"]), "the file is back");
                Check.Same(GitReturn.Whole, r.Finish());
                Same("one\nMINE\nthree\n", File.ReadAllText(f[name + "/a.txt"]));
                Same("\0 mine", File.ReadAllText(f[name + "/ż ó.bin"]));
                Same("fits\n", File.ReadAllText(f[name + "/fits.txt"]));
                Same(aside ? "M both.txt, N unknown.txt" : "", Listed(r.Status()));
                Check.Same(0, r.Shelved().Count);
                if (what == "merge") Same("Merge branch 'zdjęcia'", f.Git(name, "log", "-1", "--format=%s"));
                Undo(r);
                Same("On main", f.Git(name, "log", "-1", "--format=%s"));
            }
    });

    public static void ConflictsAreSolvedByChoice() => With(f =>
    {
        var r = TwoBranches(f, "r");
        Stops(() => r.Merge("zdjęcia", false));
        var file = r.Conflicted().Single(c => c.Path == "a.txt");
        var merged = r.Merged(file)!;
        // Somebody has saved it in the meantime, and has solved it there
        Thread.Sleep(20);
        f.Write("r/a.txt", "by hand\n");
        Check.Same(GitReason.ChangedMeanwhile, Fails(() => r.Solve(file, merged, "x\n")).Reason);
        merged = r.Merged(file)!;
        Same("by hand.", Pieces(merged));
        r.Solve(file, merged, "one\nBOTH ż\n");
        Same("one\nBOTH ż\n", File.ReadAllText(f["r/a.txt"]));
        Check.Same(3, r.Conflicted().Count);
        // The other side of those that can only be taken whole
        foreach (var other in r.Conflicted()) r.Take(other, GitSide.Other, f);
        Same("\0 theirs", File.ReadAllText(f["r/ż ó.bin"]));
        Check.True(File.Exists(f["r/gone.txt"]), "the file did not come");
        r.Finish();
        Same("", Listed(r.Status()));

        // A side that has deleted a file: it goes to the bin
        r = TwoBranches(f, "d");
        Stops(() => r.Rebase("zdjęcia", "refs/heads/zdjęcia", false));
        r.Take(r.Conflicted().Single(c => c.Path == "gone.txt"), GitSide.Mine, f);
        Check.True(f.Bin.ContainsKey(f["d/gone.txt"]), "it is lost");
    });

    public static void EndsOfLinesAndOwnMarksStay() => With(f =>
    {
        var r = f.Repository("r");
        string line = new('=', 40);
        void Record(string middle)
        {
            f.Write("r/a.txt", $"<<<<<<< not a mark\r\n{line}\r\n{middle}\r\nend");
            f.Git("r", "commit", "-qam", middle);
        }
        Record("first");
        f.Git("r", "switch", "-qc", "other");
        Record("other");
        f.Git("r", "switch", "-q", "main");
        Record("mine");
        Stops(() => r.Merge("other", false));
        var file = r.Conflicted().Single();
        var merged = r.Merged(file)!;
        Same($"<<<<<<< not a mark.{line}. / [mine.|first.|other.] / end", Pieces(merged));
        r.Solve(file, merged, $"<<<<<<< not a mark\n{line}\nmine\nother\nend");
        Same($"<<<<<<< not a mark\r\n{line}\r\nmine\r\nother\r\nend", File.ReadAllText(f["r/a.txt"]));
        r.Finish();
        // The last line has no end, on both sides
        var pieces = GitMerged.Parse("a\n<<<<<\nmine\n|||||\n=====\nother\n>>>>>\n", 5, "a\nmine", "a\n", "a\nother");
        Check.Same(("mine", "other", "mine\nother"), (pieces[1].Mine, pieces[1].Other, pieces[1].Both));
    });

    public static void ACommitIsReverted() => With(f =>
    {
        var r = f.Repository("r");
        void Record(string name, string text, string words)
        {
            f.Write(name, text);
            r.Commit(words, r.Status().Changes);
        }
        Record("r/a.txt", "one\nTWO\nthree\n", "Changed");
        var changed = Log(r, "", false, 0)[0];
        Record("r/b.txt", "b\n", "Later");
        r.Revert(changed, false);
        Same("one\ntwo\nthree\n", File.ReadAllText(f["r/a.txt"]));
        Same("Revert \"Changed\"", f.Git("r", "log", "-1", "--format=%s"));
        // Nothing is left to revert, so nothing is recorded and nothing is open
        int count = Log(r, "", false, 0).Count;
        r.Revert(changed, false);
        Check.True(Log(r, "", false, 0).Count == count && r.Standing() == null, "something was recorded");
        // A conflict, and the way back
        Record("r/a.txt", "one\nother\nthree\n", "Other");
        string before = GitDailyChecks.Everything(f, "r");
        Stops(() => r.Revert(changed, false));
        Check.Same((Unfinished.Revert, "Changed"), (r.Standing()!.What, r.Standing()!.Other));
        r.Abort(f);
        Same(before, GitDailyChecks.Everything(f, "r"));

        // A joined branch as a whole
        r = TwoBranches(f, "m");
        Stops(() => r.Merge("zdjęcia", false));
        SolveAll(f, r);
        r.Finish();
        r.Revert(Log(r, "", false, 0).Single(c => c.Parents.Length == 2), false);
        Check.True(!File.Exists(f["m/fits.txt"]) && r.Standing() == null, "the branch is still there");
    });

    public static void WhatWasPutAsideCanHaveAConflict() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/fits.txt", "fits\n");
        f.Git("r", "add", "-A");
        f.Git("r", "commit", "-qm", "Second");
        f.Write("r/a.txt", "one\nASIDE\nthree\n");
        f.Write("r/fits.txt", "changed\n");
        f.Write("r/new.txt", "new\n");
        r.Shelve("mine", null);
        f.Write("r/a.txt", "one\nNOW\nthree\n");
        f.Git("r", "commit", "-qam", "Third");
        f.Write("r/later.txt", "other work\n");
        string before = GitDailyChecks.Everything(f, "r");
        var entry = r.Shelved()[0];
        Same("a.txt", string.Join(", ", r.Unshelve(entry, false)));
        var standing = r.Standing()!;
        Check.Same((null, "", "main"), (standing.What, standing.Mine, standing.Other));
        Same("one. / [ASIDE.|two.|NOW.] / three.", TextOf(r, "a.txt"));
        r.Abort(f);
        Same(before, GitDailyChecks.Everything(f, "r"));
        Check.True(r.Shelved().Count == 1 && r.Standing() == null, "the entry is gone");

        r.Unshelve(entry, false);
        SolveAll(f, r);
        r.Finish();
        Same("one\nASIDE\nthree\n", File.ReadAllText(f["r/a.txt"]));
        Same("M a.txt, M fits.txt, N later.txt, N new.txt", Listed(r.Status()));
        Same("", f.Git("r", "diff", "--cached", "--name-only"));
    });

    public static void CommitsArePutInOrder() => With(f =>
    {
        const string name = "it's a ż repo";
        var r = f.Repository(name);
        var ids = new List<string>();
        foreach (string n in new[] { "a", "b", "c", "d", "e" })
        {
            f.Write($"{name}/{n}.new", n);
            r.Commit($"File {n}\n\nWords of {n}", r.Status().Changes);
            ids.Add(f.Git(name, "rev-parse", "HEAD"));
        }
        string first = r.UnsentHere().Last().Id, before = GitDailyChecks.Everything(f, name);
        const string words = "It's \"new\" & $HOME `x` żółć\n\n# not a comment";
        var list = new GitEntryInOrder[] { new(first), new(ids[2], GitFate.Keep, words), new(ids[0], GitFate.Join), new(ids[4], GitFate.Join), new(ids[1]), new(ids[3], GitFate.Keep, "Last") };
        Check.Same((true, GitReturn.Whole), r.Tidy(list, false));
        Same("Last|File b\n\nWords of b|" + words + "|First", string.Join("|", f.Git(name, "log", "--format=%B%x00").Split('\0').Select(l => l.Trim()).Where(l => l.Length > 0)));
        Check.Same(GitOperation.Tidy, r.LastStep()!.Operation);
        Undo(r);
        Same(before, GitDailyChecks.Everything(f, name));

        // One is left out, with changes that wait aside
        f.Write(name + "/a.txt", "not recorded\n");
        list = new[] { first }.Concat(ids).Select(id => new GitEntryInOrder(id, id == ids[1] ? GitFate.Leave : GitFate.Keep)).ToArray();
        r.Tidy(list, true);
        Check.True(!File.Exists(f[name + "/b.new"]) && File.Exists(f[name + "/c.new"]), "the wrong one was left out");
        Same("M a.txt", Listed(r.Status()));
        // What is on a server cannot be changed
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git(name, "remote", "add", "origin", "../server.git");
        r.Push(CancellationToken.None);
        Check.Same(0, r.UnsentHere().Count);
        Fails(() => r.Tidy(list, true));
        Check.True(Fails(() => r.Rebase("x", ids[0], true)).Reason is GitReason.Sent or GitReason.HasMerges, "it was allowed");
    });

    public static void BothSidesHaveSomethingNew() => With(f =>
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
        one.Commit("One", one.Status().Changes);
        one.Push(none);
        f.Write("two/c.txt", "c\n");
        two.Commit("Two", two.Status().Changes);
        Check.Same(GitReason.BothSides, Fails(() => two.Pull(none)).Reason);
        Check.True(!two.LikesRebase(), "it likes to move");
        f.Git("two", "config", "pull.rebase", "merges");
        Check.True(two.LikesRebase(), "it does not like to move");
        two.Merge("origin/main", false);
        Same("Merge remote-tracking branch 'origin/main'", f.Git("two", "log", "-1", "--format=%s"));
        Undo(two);
        two.Rebase("origin/main", "refs/remotes/origin/main", false);
        Same("Two\nOne\nFirst", f.Git("two", "log", "--format=%s"));
        // A hook that says no leaves everything as it was
        Undo(two);
        f.Program_("two/.git/hooks/pre-rebase", "exit 1");
        string before = GitDailyChecks.Everything(f, "two");
        two.Trust(Fails(() => two.Rebase("origin/main", "refs/remotes/origin/main", false)).Found);
        Fails(() => two.Rebase("origin/main", "refs/remotes/origin/main", false));
        Same(before, GitDailyChecks.Everything(f, "two"));
        Check.True(two.Standing() == null, "something is open");
    });

    /// <summary>A tag of the same name, and a merge that was begun in a terminal.</summary>
    public static void WhatAnotherProgramHasBegunIsKnown() => With(f =>
    {
        var r = TwoBranches(f, "r");
        f.Git("r", "tag", "zdjęcia", "HEAD~1");
        f.Type("r", "merge", "-q", "heads/zdjęcia");
        var standing = r.Standing()!;
        Check.Same((Unfinished.Merge, "main", "zdjęcia", false), (standing.What, standing.Mine, standing.Other, standing.IsOwn));
        Check.Same(Unfinished.Merge, Fails(() => r.Merge("zdjęcia", false)).Unfinished);
        r.Abort(f);
        Stops(() => r.Merge("zdjęcia", false));
        Check.Same(4, r.Conflicted().Count);
        r.Abort(f);
        // One that this program cannot end
        f.Git("r", "bisect", "start");
        Check.True(!r.CanEnd(r.Standing()!.What), "it can be ended");
        Check.Same(Unfinished.Bisect, Fails(() => r.Abort(f)).Unfinished);
    });
}
