using System.Diagnostics;
using System.Text;
using MarGibFiles.Git;
using static MarGibFiles.Tests.GitChecks;

namespace MarGibFiles.Tests;

/// <summary>Commands for Git that the user types.</summary>
internal static class GitTypedChecks
{
    private static List<string> Split(string text) => GitTyped.Words(text, out _) ?? throw new CheckException("not clear: " + text);
    private static string Join(IEnumerable<string> words) => string.Join("|", words);

    private static (GitVerdict Verdict, GitOrder? Order, GitWhy Why, string Word, string? Like) Judge(GitRepository r, string line)
    {
        var verdict = r.Judge(Split(line), r.Commands(), out var order, out var why, out string word, out string? like);
        return (verdict, order, why, word, like);
    }

    private static GitOrder Order(GitRepository r, string line)
    {
        var (verdict, order, _, _, _) = Judge(r, line);
        Check.Same(GitVerdict.Run, verdict, line);
        return order!;
    }

    private static string In(GitRepository r, string within) => within.Length == 0 ? r.Place.Root : Path.Combine(r.Place.Root, within);

    /// <summary>What the program would ask about.</summary>
    private static GitLosses? Asked(GitRepository r, string within, string line) => r.Losses(Order(r, line), In(r, within));

    /// <summary>Runs a line after a yes to every question.</summary>
    private static (int Code, string Out) Type(GitFolder f, GitRepository r, string within, string line)
    {
        var order = Order(r, line);
        var output = new MemoryStream();
        int code = r.RunTyped(order, In(r, within), r.Losses(order, In(r, within)), f, (bytes, count) => output.Write(bytes, 0, count), CancellationToken.None, out _);
        return (code, Encoding.UTF8.GetString(output.ToArray()));
    }

    private static void Runs(GitFolder f, GitRepository r, string line, string within = "")
    {
        var (code, output) = Type(f, r, within, line);
        Check.True(code == 0, $"{line}: {code} {output}");
    }

    /// <summary>The user knows the settings and hooks of the repository.</summary>
    private static void Agree(GitRepository r) => r.Trust(GitTrust.Look(r.Place).Concat(GitTrust.Hooks(r.Place)).ToList());

    private static string Files(GitLosses? losses) => losses == null ? "" : Join(losses.Files);
    private static string Subjects(GitLosses? losses) => losses == null ? "" : Join(losses.Commits.Select(c => c.Subject));

    private static void UndoLast(GitRepository r, string what)
    {
        var step = r.LastStep() ?? throw new CheckException("no step: " + what);
        Check.Same(GitWay.Free, r.WayBack(step), what);
        r.Undo(step, GitWay.Free);
    }

    // ── Words ──

    public static void LinesIntoWords()
    {
        Same("commit|-m|a b|c \" $x|d e|", Join(Split("git  commit -m 'a b' \"c \\\" $x\" d\\ e ''")));
        Same("log|--|*.txt|*.md", Join(Split("log -- '*.txt' *.md")));
        // Paths of Windows stay what they are
        Same("add|sub\\new file.txt|C:\\x\\y", Join(Split("add 'sub\\new file.txt' C:\\x\\y")));
        foreach (var (text, sign) in new[] { ("status; touch x", ';'), ("log | sh", '|'), ("log $(id)", '$'), ("log `id`", '`'), ("a & b", '&'), ("log > x", '>'), ("a\nb", '\n') })
        {
            Check.True(GitTyped.Words(text, out char found) == null, text);
            Check.Same(sign, found, text);
        }
        Check.True(GitTyped.Words("commit -m 'a", out char open) == null && open == '\0', "an open quotation");
        foreach (string word in new[] { "a b", "it's", "", "$x", "zażółć.txt", "-x", "a\\b" }) Same("x|" + word, Join(Split("x " + GitTyped.Quoted(word))));
    }

    public static void OptionsInEveryForm()
    {
        static GitWords Parts(string command, string text) => new(command, Split(text));
        Check.True(Parts("clean", "-fdx").Has("f", "--force") && Parts("clean", "--forc").Has("f", "--force"), "force");
        Check.True(!Parts("commit", "-mfix").Has("f"), "a word is an option");
        Check.Same(("-m", "fix"), Parts("commit", "-am fix x").Values.Single());
        Same("x", Join(Parts("commit", "-am fix x").Plain));
        Same("a", Join(Parts("restore", "--source HEAD~1 a").Plain));
        Same("HEAD~1", Parts("restore", "--source=HEAD~1 a").Value("-s", "--source")!);
        Same("a|b", Join(Parts("checkout", "main -- a b").Paths!));
    }

    public static void WhatGoesToTheTerminal()
    {
        var cases = new (GitWhy? Why, string Lines)[]
        {
            (GitWhy.Editor, "commit;commit -a;commit --amend;commit -m x -e;rebase -i HEAD~3;rebase --inter;tag -a v1;config --edit;config -e;notes edit;branch --edit-description;merge --edit x"),
            (GitWhy.Asks, "add -p;add -i;checkout -p;restore -p;reset -p;stash -p;stash push --patch;commit -p;clean -i;mergetool;difftool"),
            (GitWhy.Programs, "gui;bisect run make;submodule foreach ls;rebase --exec ls x;rebase -x ls;filter-branch;grep -O x;grep -h -Osh x;grep --op=sh x;fetch --upload-pack=x;credential fill"),
            (null, "commit -m x;commit -am x;commit --amend --no-edit;commit -F x;tag v1;tag -a v1 -m x;rebase main;log -p;diff;clean -fd;commit --help;merge main;push;log --pretty=x")
        };
        foreach (var (why, lines) in cases)
            foreach (string line in lines.Split(';')) Check.Same(why, GitTyped.NeedsTerminal(new GitOrder(Split(line), 0)), line);
    }

    public static void SlipsOfTheFinger()
    {
        Check.Same((1, 1, 0), (GitTyped.Distance("comit", "commit"), GitTyped.Distance("stauts", "status"), GitTyped.Distance("log", "log")));
        var names = new GitCommands();
        Check.Same(("commit", "switch", null), (names.Like("comit"), names.Like("swtich"), names.Like("xyz")));
    }

    public static void WhatIsBeingTyped()
    {
        foreach (var (text, wanted, command, word) in new[]
        {
            ("", GitWanted.Command, "", ""), ("sw", GitWanted.Command, "", "sw"), ("git sw", GitWanted.Command, "", "sw"), ("git", GitWanted.Nothing, "", "git"),
            ("switch zd", GitWanted.Branch, "switch", "zd"), ("switch --cr", GitWanted.Option, "switch", "--cr"), ("checkout ", GitWanted.Version, "checkout", ""),
            ("checkout -- -a", GitWanted.File, "checkout", "-a"), ("push ", GitWanted.Server, "push", ""), ("push origin ma", GitWanted.ServerBranch, "push", "ma"),
            ("stash pop ", GitWanted.Shelved, "stash", ""), ("add 'my fi", GitWanted.File, "add", "my fi"), ("commit -m 'a b", GitWanted.File, "commit", "a b")
        })
        {
            var t = GitTyped.Typing(text);
            Check.Same((wanted, command, word), (t.Wanted, t.Command, t.Word), text);
        }
    }

    // ── The output ──

    private static List<GitPrinted> Read(out bool isCut, params string[] parts)
    {
        var screen = new GitScreen();
        foreach (string part in parts)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(part);
            screen.Add(bytes, bytes.Length);
        }
        screen.Finish();
        var (lines, cut) = screen.Take(int.MaxValue);
        isCut = cut;
        return lines;
    }

    private static string Text(string output) => string.Join("\n", Read(out _, output).Select(l => l.Text));

    public static void ColorsAreRead()
    {
        var line = Read(out _, "\x1b[33mab", "c\x1b[m d\x1b[1;32me\x1b[0m\n").Single();
        Same("abc de", line.Text);
        Check.Same((4, 0, 3, true), (line.At(2).Color, line.At(3).Color, line.At(5).Color, line.At(5).IsBold));
        line = Read(out _, "\x1b[38;5;196mx\x1b[38;2;10;200;10my\x1b[48;5;1mz").Single();
        Check.Same((2, 3, 3), (line.At(0).Color, line.At(1).Color, line.At(2).Color));
        // A color goes on in the next line
        Check.Same(2, Read(out _, "\x1b[31ma\nb\n")[1].At(0).Color);
    }

    public static void OtherSignsDoNothing()
    {
        Same("abcdefghi", Text("a\x1b]0;title\ab\x1b]8;;http://x\x1b\\c\x1b[2Jd\x1b[10;10He\x1b" + "cf\x1b(Bg\b\u009b31mh\u202ei"));
        Same("ab", Text("a\x1bP1;2|evil\x1b\\b\x1b]0;never ends"));
        Same("done\nnext", Text("10%\r50%\rdone\r\nnext"));
        Same("To https://example.com/x.git", Text("To https://user:secret@example.com/x.git"));
        Same("ż\tó", Text("ż\tó"));
        Check.Same(4001, Text(new string('x', 100_000)).Length);
    }

    public static void OnlyTheEndIsKept()
    {
        var screen = new GitScreen();
        byte[] many = Encoding.UTF8.GetBytes(string.Concat(Enumerable.Range(0, 2000).Select(n => $"line {n} with some more words in it\n")));
        var clock = Stopwatch.StartNew();
        // 200 MB
        for (int left = 200 << 20; left > 0; left -= many.Length) screen.Add(many, many.Length);
        Check.True(screen.Size <= GitScreen.Most, "too much is kept");
        var (lines, isCut) = screen.Take(int.MaxValue);
        Check.True(isCut && screen.Size == 0, "nothing was cut");
        Same("line 1999 with some more words in it", lines[lines.Count - 1].Text);
        Check.True(clock.ElapsedMilliseconds < 20_000, $"200 MB took {clock.ElapsedMilliseconds} ms");
    }

    // ── What runs ──

    public static void OnlyGitRunsFromTheLine() => With(f =>
    {
        var one = f.Repository("one");
        string evil = f.Program_("evil.sh");
        foreach (var (name, words) in new[] { ("st", "status --short"), ("twice", "st -b"), ("evil", "!" + evil), ("cc", "commit"), ("ring", "gnir"), ("gnir", "ring"), ("shell", "log | sh") }) f.Git("one", "config", "alias." + name, words);
        Agree(one);
        Same("status|--short|-b", Join(Order(one, "twice").Words));
        Check.Same((GitVerdict.Terminal, GitWhy.Programs), (Judge(one, "evil").Verdict, Judge(one, "evil").Why));
        Check.Same((GitVerdict.Terminal, GitWhy.Editor), (Judge(one, "cc").Verdict, Judge(one, "cc").Why));
        Check.Same(GitVerdict.Terminal, Judge(one, "shell").Verdict);
        Check.Same(GitVerdict.Nothing, Judge(one, "ring").Verdict);
        foreach (string line in new[] { "-c core.pager=x log", "-C /tmp status", "--git-dir=/x status", "--work-tree /x status", "--exec-path=/x status" }) Check.Same(GitVerdict.Refused, Judge(one, line).Verdict, line);
        Check.Same((GitVerdict.NoSuch, "comit", "commit"), (Judge(one, "comit -m x").Verdict, Judge(one, "comit -m x").Word, Judge(one, "comit -m x").Like));
        Check.Same(GitVerdict.Nothing, Judge(one, "").Verdict);
        Check.True(!f.HasRun(), "a program ran");

        var (code, output) = Type(f, one, "", "status");
        Check.True(code == 0 && output.Contains("nothing to commit"), output);
        f.Write("one/sub/b.txt", "x");
        output = Type(f, one, "sub", "status --short .").Out;
        Check.True(output.Contains("./") && output.Contains("\x1b"), output);
        // What Git says about a mistake comes as well
        (code, output) = Type(f, one, "", "show nothing-like-this");
        Check.True(code != 0 && output.Contains("nothing-like-this"), output);
        var names = one.Commands();
        var options = one.OptionsOf("diff", names);
        Check.True(options.Count > 50 && options.All(o => o.StartsWith("--")), "options: " + options.Count);
        Check.Same(0, one.OptionsOf("evil", names).Count);
        Check.True(!f.HasRun(), "a program ran later");
    });

    public static void AnEditorNeverHoldsTheLine() => With(f =>
    {
        var one = f.Repository("one");
        f.Write("one/a.txt", "changed\n");
        // As if the judgement had overlooked something
        var order = new GitOrder(new() { "commit", "-a" }, 0);
        var clock = Stopwatch.StartNew();
        int code = one.RunTyped(order, one.Place.Root, null, f, (_, _) => { }, CancellationToken.None, out bool hasPoint);
        Check.True(code != 0 && !hasPoint && clock.ElapsedMilliseconds < 10_000, $"{code} {hasPoint} {clock.ElapsedMilliseconds}");
        Check.True(one.LastStep() == null, "a step is left");

        // Cancel ends a helper as well
        f.Write("one/.git/hooks/pre-commit", "#!/bin/sh\nsleep 60\n");
        Agree(one);
        using var cancel = new CancellationTokenSource(1500);
        clock.Restart();
        try
        {
            one.RunTyped(Order(one, "commit -am x"), one.Place.Root, null, f, (_, _) => { }, cancel.Token, out _);
            throw new CheckException("it was not cancelled");
        }
        catch (OperationCanceledException) { }
        Check.True(clock.ElapsedMilliseconds < 15_000, $"cancel took {clock.ElapsedMilliseconds} ms");
    });

    public static void LostChangesAreNamedAndComeBack() => With(f =>
    {
        var one = f.Repository("one");
        f.Write("one/sub/b.txt", "b\n");
        f.Git("one", "add", ".");
        f.Git("one", "commit", "-qm", "Second");
        string Read(string name) => File.Exists(f["one/" + name]) ? File.ReadAllText(f["one/" + name]) : "";
        (string, string) Both() => (Read("a.txt"), Read("sub/b.txt"));
        f.Write("one/a.txt", "changed\n");
        f.Write("one/sub/b.txt", "prepared\n");
        f.Git("one", "add", "sub/b.txt");
        f.Write("one/sub/b.txt", "prepared and changed\n");
        f.Git("one", "config", "alias.back", "reset --hard");
        Agree(one);
        foreach (string line in new[] { "reset --hard", "reset --har", "back", "checkout -f", "switch -f main", "switch --discard-changes main", "checkout --force main" })
        {
            var losses = Asked(one, "", line);
            Same("a.txt|sub/b.txt", Files(losses));
            Check.True(losses!.CanUndo, line);
            Runs(f, one, line);
            Check.Same(("one\ntwo\nthree\n", "b\n"), Both(), line);
            UndoLast(one, line);
            Check.Same(("changed\n", "prepared and changed\n"), Both(), line);
            Same("prepared", f.Git("one", "show", ":sub/b.txt"));
        }
        foreach (var (within, line, files) in new[]
        {
            ("", "checkout -- a.txt", "a.txt"), ("", "checkout a.txt", "a.txt"), ("", "checkout .", "a.txt|sub/b.txt"), ("sub", "checkout .", "sub/b.txt"), ("sub", "restore b.txt", "sub/b.txt"),
            ("", "restore '*.txt'", "a.txt|sub/b.txt"), ("", "restore sub\\b.txt", "sub/b.txt"), ("", "restore --source HEAD~1 a.txt", "a.txt"), ("", "restore -SW .", "a.txt|sub/b.txt"), ("", "checkout HEAD -- sub", "sub/b.txt")
        })
        {
            Same(files, Files(Asked(one, within, line)));
            var old = Both();
            Runs(f, one, line, within);
            Check.True(old != Both(), "nothing happened: " + line);
            UndoLast(one, line);
            Check.Same(old, Both(), line);
            Same("prepared", f.Git("one", "show", ":sub/b.txt"));
        }
        foreach (string line in new[] { "restore --staged a.txt", "status", "checkout main", "switch main", "reset", "reset -- a.txt", "checkout -b other", "diff", "stash list" }) Check.True(Asked(one, "", line) == null, line);

        // Commits that leave the branch
        var both = Asked(one, "", "reset --hard HEAD~1");
        Check.Same(("Second", "a.txt|sub/b.txt"), (Subjects(both), Files(both)));
        Runs(f, one, "reset --hard HEAD~1");
        Check.True(!File.Exists(f["one/sub/b.txt"]), "the file is still there");
        UndoLast(one, "commits and changes");
        Check.Same(("changed\n", "prepared and changed\n"), Both());
        // Something else was written there since then
        Runs(f, one, "reset --hard");
        f.Write("one/a.txt", "newer\n");
        Check.Same(GitWay.Changed, one.WayBack(one.LastStep()!));

        // A yes is only good for what was shown
        var (order, seen) = (Order(one, "reset --hard"), Asked(one, "", "reset --hard"));
        f.Write("one/sub/b.txt", "more\n");
        Check.Same(GitReason.ChangedMeanwhile, Fails(() => one.RunTyped(order, one.Place.Root, seen, f, (_, _) => { }, CancellationToken.None, out _)).Reason);
        Same("newer\n", Read("a.txt"));
    });

    public static void DeletedFilesAreListedBefore() => With(f =>
    {
        var one = f.Repository("one");
        f.Write("one/.gitignore", "*.tmp\n");
        f.Git("one", "add", ".");
        f.Git("one", "commit", "-qm", "Ignore");
        f.Write("one/sub/new file.txt", "x");
        f.Write("one/zażółć x.txt", "x");
        f.Write("one/x.tmp", "x");
        f.Git("one", "config", "alias.wipe", "clean -fd");
        Agree(one);
        foreach (string line in new[] { "clean -fd", "clean -df", "clean --force -d", "clean --forc -d", "wipe" })
        {
            var losses = Asked(one, "", line);
            Check.Same(("sub|zażółć x.txt", false, false), (Files(losses), losses!.CanUndo, losses.IsUnknown), line);
        }
        Same("sub|x.tmp|zażółć x.txt", Files(Asked(one, "", "clean -fdx")));
        Same("sub/new file.txt", Files(Asked(one, "sub", "clean -fd")));
        Check.True(Asked(one, "", "clean -f -e 'zaż*'") == null && Asked(one, "", "clean -nfd") == null && Asked(one, "", "clean -d") == null, "asked without a reason");
        Runs(f, one, "clean -fdq");
        Check.True(!Directory.Exists(f["one/sub"]) && File.Exists(f["one/x.tmp"]), "clean took something else");

        var removed = Asked(one, "", "rm a.txt");
        Check.Same(("a.txt", GitDanger.Remove), (Files(removed), removed!.Danger));
        Check.True(Asked(one, "", "rm --cached a.txt") == null && Asked(one, "", "rm none.txt") == null, "rm");
        Check.True(Asked(one, "", "prune")!.Danger == GitDanger.Rescue && Asked(one, "", "reflog expire --expire=now --all")!.Danger == GitDanger.Rescue && Asked(one, "", "gc --prune=now")!.Danger == GitDanger.Rescue && Asked(one, "", "gc") == null, "rescue");
        // A deleted file waits in the bin
        Runs(f, one, "rm a.txt");
        Check.True(!File.Exists(f["one/a.txt"]) && f.Bin.ContainsKey(f["one/a.txt"]), "not in the bin");
        Same("D  a.txt", f.Git("one", "status", "--short", "--untracked-files=no"));

        // A new file that would be written over goes there as well
        f.Git("one", "commit", "-qam", "Without a");
        f.Bin.Clear();
        f.Write("one/a.txt", "mine\n");
        var covered = Asked(one, "", "checkout -f HEAD~1");
        Same("a.txt", Join(covered!.Covered));
        Runs(f, one, "checkout -f HEAD~1");
        Same("mine\n", Encoding.UTF8.GetString(f.Bin[f["one/a.txt"]]));
        Same("one\ntwo\nthree\n", File.ReadAllText(f["one/a.txt"]).Replace("\r", ""));
    });

    public static void LostCommitsAreNamedAndComeBack() => With(f =>
    {
        f.Git("", "init", "-q", "--bare", "server.git");
        var one = f.Repository("one");
        f.Git("one", "remote", "add", "origin", "../server.git");
        f.Git("one", "push", "-qu", "origin", "main");
        void Commit(string text)
        {
            f.Write("one/a.txt", text);
            f.Git("one", "commit", "-qam", text);
        }
        f.Git("one", "switch", "-qc", "side");
        Commit("Only here");
        f.Git("one", "tag", "-am", "Words", "v1");
        Commit("Newest");
        f.Git("one", "push", "-qu", "origin", "side");
        Commit("Not sent");
        string side = f.Git("one", "rev-parse", "side");
        f.Git("one", "switch", "-q", "main");

        foreach (string line in new[] { "branch -D side", "branch -d -f side", "branch --delete --force side", "branch -df side" })
        {
            var losses = Asked(one, "", line);
            Check.Same(("Not sent", GitDanger.Branch), (Subjects(losses), losses!.Danger), line);
            Runs(f, one, line);
            Check.True(one.Place.Config.Upstream("side") == null, "the upstream stayed");
            UndoLast(one, line);
            Same(side, f.Git("one", "rev-parse", "side"));
            Check.Same(("origin", "side"), one.Place.Config.Upstream("side")!.Value);
        }
        foreach (string line in new[] { "branch -f side main", "branch -M main side", "checkout -B side", "switch -C side" })
        {
            Same("Not sent", Subjects(Asked(one, "", line)));
            Runs(f, one, line);
            UndoLast(one, line);
            Check.Same((side, "main"), (f.Git("one", "rev-parse", "side"), f.Git("one", "branch", "--show-current")), line);
        }
        string tag = f.Git("one", "rev-parse", "v1");
        Same("v1", Join(Asked(one, "", "tag -d v1")!.Names));
        Runs(f, one, "tag -d v1");
        f.Git("one", "reflog", "expire", "--expire=now", "--all");
        f.Git("one", "gc", "-q", "--prune=now");
        UndoLast(one, "tag -d");
        Same(tag, f.Git("one", "rev-parse", "v1"));

        // Put aside changes
        foreach (string text in new[] { "first", "second" })
        {
            f.Write("one/a.txt", text);
            f.Git("one", "stash", "push", "-qm", text);
        }
        string list = f.Git("one", "stash", "list");
        Same("On main: first", Join(Asked(one, "", "stash drop 1")!.Names));
        foreach (string line in new[] { "stash drop", "stash drop stash@{1}", "stash clear" })
        {
            Check.True(Asked(one, "", line) != null, line);
            Runs(f, one, line);
            Check.True(f.Git("one", "stash", "list") != list, line);
            UndoLast(one, line);
        }
        Check.Same(2, f.Git("one", "stash", "list").Split('\n').Length);

        // Commits that a server has
        f.Git("one", "switch", "-q", "side");
        Check.True(Asked(one, "", "commit --amend -m x") == null && Asked(one, "", "reset HEAD~1") == null, "asked without a reason");
        foreach (string line in new[] { "reset HEAD~2", "reset --soft HEAD~2", "rebase --onto main main~0", "rebase -f main" }) Check.Same(GitDanger.Rewrite, Asked(one, "", line)!.Danger, line);
        Check.Same(1, Asked(one, "", "reset HEAD~2")!.Sent);
        foreach (string line in new[] { "reset --soft HEAD~2", "reset HEAD~2" })
        {
            Runs(f, one, line);
            UndoLast(one, line);
            Check.Same((side, ""), (f.Git("one", "rev-parse", "HEAD"), f.Git("one", "status", "--porcelain")), line);
        }
        // A commit from the line has the same way back as one from the window
        f.Write("one/a.txt", "typed");
        Runs(f, one, "commit -am 'From the line'");
        var step = one.LastStep()!;
        Check.Same((GitOperation.Commit, GitWay.Free), (step.Operation, one.WayBack(step)));
        Same("From the line", one.Undo(step, GitWay.Free)!);

        // The server
        f.Git("one", "checkout", "-q", "--", ".");
        string end = f.Git("one", "rev-parse", "origin/side");
        foreach (string line in new[] { "push --force origin main:side", "push -f origin main:side", "push origin +main:side", "push --forc origin main:side", "push --force-with-lease origin main:side" })
        {
            var losses = Asked(one, "", line);
            Check.Same(("Newest|Only here", GitDanger.Force), (Subjects(losses), losses!.Danger), line);
        }
        foreach (string line in new[] { "push origin --delete side", "push origin :side", "push -d origin side" })
        {
            var losses = Asked(one, "", line)!;
            Check.Same((GitDanger.ServerDelete, "side", 2), (losses.Danger, Join(losses.Names), losses.Commits.Count), line);
        }
        f.Git("one", "branch", "-qm", "side", "renamed");
        foreach (string line in new[] { "push --mirror", "push --prune origin 'refs/heads/*:refs/heads/*'" }) Same("side", Join(Asked(one, "", line)!.Names));
        Check.True(Asked(one, "", "push") == null, "push");
        Runs(f, one, "push -f origin main:side");
        Check.True(f.Git("one", "for-each-ref", "--format=%(objectname)", "refs/margib/server").Contains(end), "the end of the server is not kept");
    });

    public static void SuggestionsComeAtOnce() => With(f =>
    {
        var one = f.Repository("one");
        f.Write("one/sub/my file.txt", "x");
        f.Write("one/-strange.txt", "x");
        f.Git("one", "add", ".");
        f.Git("one", "commit", "-qm", "Files");
        f.Git("one", "branch", "pictures");
        f.Git("one", "branch", "old-pictures");
        f.Git("one", "tag", "v1");
        f.Write("one/a.txt", "changed");
        f.Write("one/new.txt", "new");
        var known = new GitKnown { Names = one.Commands(), References = one.References(), Changed = one.Status().Changes.Select(c => c.Path).ToList() };
        List<GitSuggestion> List(string within, string text) => one.Suggest(In(one, within), text, known);
        List<string> Lines(string within, string text) => List(within, text).Select(s => s.Line).ToList();
        Same("switch ", Lines("", "sw")[0]);
        Same("git commit ", Lines("", "git comm")[0]);
        Same("switch pictures |switch old-pictures |switch --create pict", Join(Lines("", "switch pict").Take(3)));
        Same("log v1 ", Lines("", "log v")[0]);
        Same("log --author=", Join(Lines("", "log --auth")));
        Check.True(Lines("", "commit --am").Contains("commit --amend "), "amend");
        Check.True(!List("", "diff --").Exists(s => s.Name.StartsWith("--no-")), "options with no");
        Same("diff --no-indent-heuristic ", Join(Lines("", "diff --no-ind")));
        // Changed files come first, and names are written so that Git gets exactly them
        var first = List("", "add ")[0];
        Check.Same(("a.txt", "changed|git", GitSuggested.File), (first.Name, first.Key, first.Kind));
        Same("add 'sub/my file.txt' ", Join(Lines("", "add my")));
        Same("add 'sub/my file.txt' ", Join(Lines("", "add sub\\my")));
        Same("add 'my file.txt' ", Join(Lines("sub", "add 'my f")));
        Same("add -- -strange.txt ", Join(Lines("", "add stran")));
        Same("add -- -strange.txt ", Join(Lines("", "add -- -str")));
        Same("add ../a.txt ", Join(Lines("sub", "add a.")));
        Check.Same((8, 0, 0), (Lines("", "").Count, Lines("", "git").Count, Lines("", "clone x").Count));

        // In a very large repository
        var large = new GitKnown { Names = known.Names, References = new(Enumerable.Range(0, 2000).Select(n => new GitReference { Name = "topic/" + n, Full = "refs/heads/topic/" + n }).ToList()) };
        large.Files(one.Place.Root, () => Enumerable.Range(0, 100_000).Select(n => $"folder {n % 300}/file {n}.txt").ToArray());
        one.Suggest(one.Place.Root, "add x", large);
        var clock = Stopwatch.StartNew();
        foreach (string text in new[] { "add zzz", "switch zzz", "log zzz", "add 99999", "checkout topic/19" }) one.Suggest(one.Place.Root, text, large);
        Check.True(clock.ElapsedMilliseconds < 250, $"five took {clock.ElapsedMilliseconds} ms");
    });

    public static void PathsAsTheyAreTyped()
    {
        Same("a/b", GitRepository.FromFolder("", "a/b"));
        Same("b", GitRepository.FromFolder("a", "a/b"));
        Same("../b", GitRepository.FromFolder("a/c", "a/b"));
        Same("../b", GitRepository.FromFolder("x", "b"));
    }
}
