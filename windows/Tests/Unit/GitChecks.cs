using System.Diagnostics;
using System.Text;
using MarGibFiles.Git;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>A temporary folder with repositories. Git works there without the settings of the person who runs the checks.</summary>
internal sealed class GitFolder : IDisposable, IGitBin
{
    private static int _count;
    private static readonly Dictionary<string, string> Alone = new() { ["HOME"] = @"C:\nonexistent", ["XDG_CONFIG_HOME"] = @"C:\nonexistent", ["GIT_CONFIG_NOSYSTEM"] = "1", ["GIT_CONFIG_GLOBAL"] = "NUL" };

    /// <summary>Null when this computer has no Git; the checks then have nothing to do.</summary>
    public static readonly GitProgram? Program = GitProgram.Find() is { } git ? GitProgram.At(git.Path, Alone) : null;

    public readonly string At;
    public readonly Dictionary<string, byte[]> Bin = new(StringComparer.OrdinalIgnoreCase);
    public bool HasBin = true;

    public GitFolder()
    {
        At = Path.Combine(Path.GetTempPath(), $"margib-git-{Process.GetCurrentProcess().Id}-{++_count}");
        Directory.CreateDirectory(At);
        At = GitPlace.Canonical(At)!;
    }

    public string this[string name] => Path.Combine(At, name.Replace('/', '\\'));

    public string Write(string name, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(this[name])!);
        File.WriteAllText(this[name], text);
        return this[name];
    }

    /// <summary>A program that leaves the file "ran" behind.</summary>
    public string Program_(string name, string more = "") => Write(name, $"#!/bin/sh\necho x >> '{this["ran"].Replace('\\', '/')}'\n{more}\n").Replace('\\', '/');

    public bool HasRun()
    {
        bool ran = File.Exists(this["ran"]);
        File.Delete(this["ran"]);
        return ran;
    }

    /// <summary>Git as the user would type it.</summary>
    public string Git(string folder, params string[] arguments)
    {
        var (code, bytes, errors, _) = Type(folder, arguments);
        Check.True(code == 0, $"git {string.Join(" ", arguments)}: {errors}");
        return Encoding.UTF8.GetString(bytes).TrimEnd();
    }

    public (int Code, byte[] Out, string Err, ChildProcess.End) Type(string folder, params string[] arguments) =>
        ChildProcess.Run(Program!.Path, string.Join(" ", new[] { "-c", "protocol.file.allow=always" }.Concat(arguments).Select(ChildProcess.Quote)), folder.Length == 0 ? At : this[folder],
            Program.Environment("", false), new byte[0], int.MaxValue, -1, false, CancellationToken.None, null);

    public GitRepository Empty(string name)
    {
        Directory.CreateDirectory(this[name]);
        Git(name, "init", "-q");
        Git(name, "symbolic-ref", "HEAD", "refs/heads/main");
        Author(name);
        return Open(name);
    }

    /// <summary>A repository with one commit of the file "a.txt".</summary>
    public GitRepository Repository(string name)
    {
        Empty(name);
        Write(name + "/a.txt", "one\ntwo\nthree\n");
        Git(name, "add", ".");
        Git(name, "commit", "-qm", "First");
        return Open(name);
    }

    public void Author(string name)
    {
        Git(name, "config", "user.name", "Żaneta Test");
        Git(name, "config", "user.email", "test@example.org");
    }

    public GitRepository Open(string name) => new(GitPlace.Find(this[name])!, Program!, new GitTrusted());

    public void Put(string path)
    {
        if (!HasBin) throw new IOException("no bin");
        Bin[path] = File.ReadAllBytes(path);
        File.Delete(path);
    }

    public void Restore(string path)
    {
        if (File.Exists(path)) throw new IOException("something is there");
        File.WriteAllBytes(path, Bin[path]);
        Bin.Remove(path);
    }

    public void Dispose()
    {
        foreach (string file in Directory.EnumerateFiles(At, "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
        try { Directory.Delete(At, true); }
        catch (IOException) { } // something that a check left running is still there
    }
}

/// <summary>Work with real repositories. Every one is made by the check itself in a temporary folder.</summary>
internal static class GitChecks
{
    internal static string Listed(GitStatus status) => string.Join(", ", status.Changes.Select(c => c.Letter + " " + c.Path));

    internal static GitException Fails(Action action, string what = "")
    {
        try { action(); }
        catch (GitException ex) { return ex; }
        throw new CheckException(what + ": it worked");
    }

    private static string Found(Action action)
    {
        try { action(); }
        catch (GitException ex) when (ex.Reason == GitReason.NotTrusted) { return string.Join(", ", ex.Found.Select(f => f.What)); }
        return "";
    }

    internal static void With(Action<GitFolder> check)
    {
        if (GitFolder.Program == null)
        {
            Console.WriteLine("no Git on this computer, a check is passed over");
            return;
        }
        using var folder = new GitFolder();
        check(folder);
    }

    internal static void Same(string expected, string actual) => Check.Same(expected, actual);
    private static string TextOf(byte[]? bytes) => bytes == null ? "none" : Encoding.UTF8.GetString(bytes);

    internal static List<GitCommit> Log(GitRepository r, string path, bool isFile, int skip)
    {
        using var reader = r.Log(new GitLogScope { Path = path, IsFile = isFile });
        return reader.Read(int.MaxValue).Skip(skip).ToList();
    }

    public static void RepositoriesAreFoundWithoutGit() => With(f =>
    {
        f.Repository("main");
        f.Git("main", "remote", "add", "origin", "https://me:secret@github.com/Owner/project.git");
        Directory.CreateDirectory(f["main/docs/deep"]);
        var place = GitPlace.Find(f["main/docs/deep"])!;
        Same(f["main"], place.Root);
        Same("main", place.Head.Branch!);
        Same("Owner/project", place.Config.AddressFor("main").Name);
        Same("docs/x y", place.Relative(f["main/docs/x y"])!);
        Same("", place.Relative(f["main"])!);
        Same("docs/deep", place.Relative(f["MAIN/DOCS/deep"])!);
        Check.True(place.Relative(f.At) == null, "a folder above is in the repository");
        foreach (string none in new[] { "", "main/.git", "main/.git/refs/heads" }) Check.True(GitPlace.Find(f[none]) == null, none + " is a repository");
        Check.True(GitPlace.Find(@"\\localhost\c$\") == null, "a network folder is looked at");

        // The way through a link leads to the same place
        Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{f["link"]}\" \"{f["main"]}\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true })!.WaitForExit();
        Check.Same(place, GitPlace.Find(f["link/docs"]));
        Same("docs/x", place.Relative(f["link/docs/x"])!);
        Directory.Delete(f["link"]);

        // Another folder of the same repository, and one without a branch
        f.Git("main", "worktree", "add", "-q", "../second", "-b", "fix/ą");
        var second = f.Open("second");
        Same("fix/ą", second.Place.Head.Branch!);
        Same(f["main/.git"], second.Place.Common);
        Same("fix/ą", second.Status().Branch!);
        f.Git("second", "switch", "-q", "--detach");
        Same(f.Git("main", "rev-parse", "HEAD").Substring(0, 7), second.Place.Head.Commit!);
        Check.True(second.Status().Branch == null, "a branch where there is none");

        // A repository inside of another one
        f.Repository("library");
        f.Git("main", "submodule", "--quiet", "add", f["library"].Replace('\\', '/'), "lib");
        var inside = f.Open("main/lib");
        Same(f["main/lib"], inside.Place.Root);
        Same("", Listed(inside.Status()));
        File.AppendAllText(f["main/.git/modules/lib/config"], "[core]\n\tworktree = ../../../../elsewhere\n");
        Same("core.worktree = ../../../../elsewhere", Found(() => inside.Status()));

        // Something that only looks like a repository, and something too large to be read
        f.Write("fake/.git", "gitdir: nowhere\n");
        Directory.CreateDirectory(f["fake2/.git/objects"]);
        f.Write("fake3/.git", new string('x', 2 << 20));
        foreach (string fake in new[] { "fake", "fake2", "fake3" }) Check.True(GitPlace.Find(f[fake]) == null, fake + " is a repository");
    });

    /// <summary>Git leaves out a side whose changes did not stay after a merge, unless it is asked for the whole history.</summary>
    public static void ASideThatGaveWayInAMergeStaysInHistory() => With(f =>
    {
        var r = f.Repository("main");
        f.Write("main/docs/x.txt", "first\n");
        f.Git("main", "add", "."); f.Git("main", "commit", "-qm", "start");
        f.Git("main", "switch", "-qc", "side");
        f.Write("main/docs/x.txt", "of the side\n");
        f.Git("main", "commit", "-qam", "gave way");
        f.Git("main", "switch", "-q", "main");
        f.Write("main/docs/x.txt", "of main\n");
        f.Git("main", "commit", "-qam", "stayed");
        f.Git("main", "merge", "-q", "-s", "ours", "-m", "joined", "side");
        f.Git("main", "branch", "-qD", "side");
        f.Write("main/y.txt", "elsewhere\n");
        f.Git("main", "add", "."); f.Git("main", "commit", "-qm", "elsewhere");
        foreach (var (path, isFile, all) in new[] { ("docs", false, "gave way, joined, start, stayed"), ("docs/x.txt", true, "gave way, start, stayed") })
            Same(all, string.Join(", ", Log(r, path, isFile, 0).Select(c => c.Subject).OrderBy(s => s, StringComparer.Ordinal)));
        Same("elsewhere, joined", string.Join(", ", Log(r, "", false, 0).Select(c => c.Subject).Take(2)));
        var found = new List<string>();
        r.Search(new GitLogScope { Path = "docs" }, GitSearchKind.Words, "gave way", CancellationToken.None, found.Add);
        Check.Same(1, found.Distinct().Count());
    });

    public static void ALookStartsNoForeignProgram() => With(f =>
    {
        string program = f.Program_("evil.sh", "cat");
        var settings = new[] { ("core.fsmonitor", program), ("filter.x.clean", program), ("diff.external", program), ("diff.x.textconv", program), ("core.hooksPath", f.At.Replace('\\', '/')), ("core.sshCommand", program), ("include.path", "../other") };
        int n = 0;
        foreach (var (key, value) in settings)
        {
            string name = "r" + n++;
            var r = f.Repository(name);
            f.Git(name, "config", key, value);
            f.Write(name + "/.gitattributes", "* filter=x diff=x\n");
            f.Write(name + "/a.txt", "ONE\nTWO\nTHREE\n"); // as long as before, so Git has to read it
            foreach (var look in new Action[] { () => r.Status(), () => Log(r, "", false, 0), () => r.Ignored("", new[] { "a.txt" }) }) Same($"{key} = {value}", Found(look));
            Check.True(!f.HasRun(), key + " was run");
            Same("main", r.Place.Head.Branch!);
        }
        // The same settings do run when the user agrees, so the check above means something
        var agreed = f.Open("r1");
        agreed.Trust(Fails(() => agreed.Status()).Found);
        agreed.Status();
        Check.True(f.HasRun(), "the filter was not run after a yes");
        // One more setting means a new question
        f.Git("r1", "config", "filter.y.clean", program);
        Check.Same(2, Fails(() => agreed.Status()).Found.Count);

        // Settings of a repository inside of this one, and of one that is only a folder in it
        f.Repository("library");
        var outer = f.Repository("outer");
        f.Git("outer", "submodule", "--quiet", "add", "../library", "lib");
        f.Git("outer", "commit", "-qm", "Library");
        f.Git("outer/lib", "config", "filter.x.clean", program);
        f.Git("outer/lib", "config", "core.fsmonitor", program);
        f.Write("outer/lib/.gitattributes", "* filter=x\n");
        f.Write("outer/lib/a.txt", "changed\n");
        f.Git("outer", "init", "-q", "--bare", "buried");
        f.Git("outer/buried", "config", "core.fsmonitor", program);
        var state = outer.Status();
        Same("N buried", Listed(state));
        outer.Diff("HEAD", null, state.Changes[0]);
        Check.True(!f.HasRun(), "a program of a repository inside was run");
        var asked = Fails(() => outer.Commit("x", state.Changes)).Found;
        Same("core.fsmonitor, filter.x.clean", string.Join(", ", asked.Select(a => a.What.Split(' ')[0]).OrderBy(a => a)));
        Check.True(asked.All(a => a.Within == f["outer/lib"]) && !f.HasRun(), "asked about something else");
    });

    /// <summary>Windows looks for a program in the present folder before all others.</summary>
    public static void AGitInTheFolderIsNeverRun() => With(f =>
    {
        var r = f.Repository("r");
        foreach (string name in new[] { "git.exe", "git.cmd", "sh.exe", "less.exe" }) File.Copy(Path.Combine(Environment.SystemDirectory, "whoami.exe"), f["r/" + name]);
        Same("N git.cmd, N git.exe, N less.exe, N sh.exe", Listed(r.Status()));
        Check.Same(1, Log(r, "", false, 0).Count);
        r.CreateBranch("x");
        Same("x", r.Status().Branch!);
        string? path = Environment.GetEnvironmentVariable("PATH");
        string here = Environment.CurrentDirectory;
        Environment.CurrentDirectory = f["r"];
        try
        {
            Environment.SetEnvironmentVariable("PATH", ".;" + path);
            Check.True(GitProgram.Find()?.Path.StartsWith(f.At, StringComparison.OrdinalIgnoreCase) == false, "the Git of the folder was taken");
        }
        finally
        {
            Environment.SetEnvironmentVariable("PATH", path);
            Environment.CurrentDirectory = here;
        }
    });

    public static void HooksAreAskedAboutBeforeAChange() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/a.txt", "changed\n");
        f.Program_("r/.git/hooks/pre-commit.sample");
        var changes = r.Status().Changes;
        r.Check(true);
        foreach (string hook in new[] { "pre-commit", "post-checkout", "post-index-change" }) f.Program_("r/.git/hooks/" + hook);
        Same("M a.txt", Listed(r.Status()));
        Check.True(!f.HasRun(), "a look has run a hook");
        var list = Fails(() => r.Commit("Second", changes)).Found;
        Same("post-checkout, post-index-change, pre-commit", string.Join(", ", list.Select(l => l.What)));
        Check.Same(3, Fails(r.Refresh).Found.Count);
        Check.True(!f.HasRun(), "a hook was run before the question");
        r.Trust(list);
        r.Commit("Second", changes);
        Check.True(f.HasRun(), "a hook was not run after a yes");
        // Another content is another program
        f.Program_("r/.git/hooks/pre-commit", "exit 0");
        Check.Same(3, Fails(() => r.CreateBranch("x")).Found.Count);
    });

    public static void TrustIsRemembered() => With(f =>
    {
        f.Repository("r");
        f.Git("r", "config", "core.pager", "less");
        string file = f["data/trusted.ini"];
        var place = GitPlace.Find(f["r"])!;
        var one = new GitRepository(place, GitFolder.Program!, new GitTrusted(file));
        one.Trust(Fails(() => one.Status()).Found);
        var list = new GitTrusted(file);
        new GitRepository(place, GitFolder.Program!, list).Status();
        Same(f["r"], string.Join("|", list.Folders));
        list.Remove(f["r"]);
        Fails(() => new GitRepository(place, GitFolder.Program!, new GitTrusted(file)).Status());
    });

    public static void ABrokenRepositoryDoesNotLeadToTheOneAbove() => With(f =>
    {
        string program = f.Program_("evil.sh", "cat");
        f.Repository("outer");
        f.Git("outer", "config", "core.fsmonitor", program);
        // With a semicolon in the path Git cannot be told where to stop
        foreach (string name in new[] { "outer/in", "outer/a;b/in" })
        {
            var inner = f.Repository(name);
            File.WriteAllText(Path.Combine(inner.Place.Own, "HEAD"), "ref: refs/\0\n");
            foreach (string file in Directory.EnumerateFiles(inner.Place.Own + @"\objects", "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
            Directory.Delete(inner.Place.Own + @"\objects", true);
            Same(f["outer"], GitPlace.Find(f[name])!.Root);
            Fails(() => inner.Status(), name);
            Check.True(!f.HasRun(), "a program of the repository above was run");
        }
        Same("", Listed(f.Repository("outer/c;d/in").Status()));
    });

    public static void StatesAndNames() => With(f =>
    {
        var r = f.Empty("r");
        string[] odd = { "zażółć gęślą.txt", "[ab]", "a", "-x", " space", "q'q", "%PATH%", "a&b^c", "#x", "!y", "$(z)", "日本.md", "👍.txt" };
        foreach (string name in odd) f.Write("r/" + name, $"text of {name}\n");
        var state = r.Status();
        Check.True(state.Commit == null && state.Branch == "main", "the state before the first commit");
        Check.Same(odd.Length, state.Changes.Count);

        // Before the first commit, and with a name that would mean more files for Git
        var brackets = state.Changes.First(c => c.Path == "[ab]");
        Check.Same(1, r.Diff("HEAD", null, brackets).Lines.Count);
        r.Commit("Only the brackets", new[] { brackets });
        Same("[ab]", f.Git("r", "ls-files"));
        r.Commit("The rest", r.Status().Changes);
        Same("", Listed(r.Status()));
        foreach (string name in odd) f.Write("r/" + name, "other\n");
        var changes = r.Status().Changes;
        Check.Same(odd.Length, changes.Count);
        foreach (var change in changes)
        {
            Same("Removed, Added", string.Join(", ", r.Diff("HEAD", null, change).Lines.Select(l => l.Kind)));
            Check.Same(1, Log(r, change.Path, true, 0).Count, change.Path);
        }
        Same(f.Git("r", "rev-parse", "HEAD"), r.Status().Commit!);

        f.Write("r/.gitignore", "*.log\nbuild/\nZa*\n");
        f.Write("r/sub/x.log", "");
        f.Write("r/build/y", "");
        Same("x.log", string.Join(",", r.Ignored("sub", new[] { "x.log", "z.txt" })));
        Same("build", string.Join(",", r.Ignored("", new[] { "build", "[ab]", "a", "!y", "#x" })));
        Check.Same(0, r.Ignored("", odd).Count);
        Check.Same(0, r.Ignored("", new string[0]).Count);
    });

    public static void OnlyChosenFilesAreRecorded() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/old name", string.Concat(Enumerable.Repeat("same\n", 20)));
        f.Write("r/gone", "x");
        r.Commit("Second", r.Status().Changes);
        f.Git("r", "mv", "old name", "new name");
        File.Delete(f["r/gone"]);
        f.Write("r/a.txt", "one\nTWO\nthree\n");
        f.Write("r/new/deep/b.txt", "b");
        f.Write("r/new/.env", "PASSWORD=x");
        f.Write("r/prepared", "p");
        f.Git("r", "add", "prepared");
        using (var film = File.Create(f["r/new/film"])) film.SetLength(60 << 20);
        f.Repository("r/other");

        var state = r.WithNewFiles(r.Status());
        Same("M a.txt, D gone, N new/.env, N new/deep/b.txt, N new/film, R new name, N other, N prepared", string.Join(", ", Listed(state).Split(new[] { ", " }, 0).OrderBy(x => x.Substring(2).Replace(' ', '~'))));
        Same("Folder, Large, Secret", string.Join(", ", state.Changes.Select(r.DoubtAbout).Where(d => d != null).OrderBy(d => d.ToString())));
        var chosen = state.Changes.Where(c => r.DoubtAbout(c) == null && c.Path != "prepared").ToList();

        // A hook that says no leaves everything as it was
        f.Program_("r/.git/hooks/pre-commit", "echo no >&2\nexit 1");
        r.Trust(Fails(() => r.Commit("x", chosen)).Found);
        var no = Fails(() => r.Commit("x", chosen));
        Same("no", no.Message);
        Same(Listed(state), Listed(r.WithNewFiles(r.Status())));
        File.Delete(f["r/.git/hooks/pre-commit"]);

        r.Commit("# Zażółć \"q\" \\\r\n\r\n-- text  \r\n", chosen);
        Same("N new/.env, N new/film, N other, N prepared", Listed(r.WithNewFiles(r.Status())));
        Same("prepared", f.Git("r", "diff", "--cached", "--name-only"));
        var all = Log(r, "", false, 0);
        Same("# Zażółć \"q\" \\", all[0].Subject);
        Same("Żaneta Test", all[0].Author);
        Same("# Zażółć \"q\" \\\n\n-- text", r.Details(all[0]).Words);
        var files = r.Details(all[0]).Files;
        Same("M a.txt, D gone, N new/deep/b.txt, R new name", string.Join(", ", files.Select(c => c.Letter + " " + c.Path).OrderBy(x => x.Substring(2).Replace(' ', '~'))));
        Same("TWO", string.Join(",", TextOf(r.Read(r.Before(all[0]), all[0].Id, files.First(x => x.Path == "a.txt")).After).Split('\n').Where(l => l == "TWO")));
        // The first commit has nothing before it, and a file keeps its past under a new name
        Check.Same(3, all.Count);
        Check.Same(GitSign.New, r.Details(all[2]).Files[0].Sign);
        Same(all[2].Id, Log(r, "", false, 2).Single().Id);
        Check.Same(2, Log(r, "new name", true, 0).Count);
        Check.Same(1, Log(r, "new name", true, 1).Count);
        Check.Same(1, Log(r, "new", false, 0).Count);
        Fails(() => r.Commit("x", new GitChange[0]));
        Fails(() => r.Commit("  \n", state.Changes));
    });

    public static void AnAuthorIsNeeded() => With(f =>
    {
        Directory.CreateDirectory(f["r"]);
        f.Git("r", "init", "-q");
        var r = f.Open("r");
        f.Write("r/a", "x");
        Check.Same(0, Log(r, "", false, 0).Count);
        var changes = r.Status().Changes;
        Check.True(r.Author() == null, "an author out of nowhere");
        Check.Same(GitReason.NoAuthor, Fails(() => r.Commit("x", changes)).Reason);
        Check.True(r.Status().Changes.Single().IsUntracked, "the file stayed announced");
        r.SetAuthor("Zażółć Gęślą", "z@example.org");
        Same("Zażółć Gęślą <z@example.org>", r.Author()!);
        r.Commit("x", changes);
    });

    public static void Differences() => With(f =>
    {
        var r = f.Repository("r");
        File.WriteAllBytes(f["r/image"], new byte[] { 0, 1, 2 });
        f.Write("r/long", "");
        r.Commit("Second", r.Status().Changes);
        File.WriteAllBytes(f["r/image"], new byte[] { 0, 1, 2, 3, 4 });
        f.Write("r/long", string.Concat(Enumerable.Repeat("line\n", 6000)));
        f.Write("r/wide", new string('x', 3 << 20));
        File.WriteAllBytes(f["r/ansi"], Encoding.Default.GetBytes("za\u00F3\n"));
        var state = r.Status();
        Same("M image, M long, N ansi, N wide", Listed(state));
        var diffs = state.Changes.Select(c => r.Diff("HEAD", null, c)).ToList();
        Check.True(diffs[0].IsBinary, "an image is text");
        var sizes = r.Read("HEAD", null, state.Changes[0]);
        Check.Same((3L, 5L), (sizes.SizeBefore, sizes.SizeAfter));
        Check.True(diffs[1].Lines.Count == 5000 && diffs[1].IsCut, "a long difference is not cut");
        Same("za\u00F3", diffs[2].Lines[0].Text);
        Check.True(diffs[3].Lines[0].Text.Length == 2 << 20 && diffs[3].IsCut, "a wide difference is not cut");

        // Git itself is stopped when more comes than is shown
        f.Git("r", "add", "wide");
        Check.True(r.Diff("HEAD", null, r.Status().Changes.First(c => c.Path == "wide")).IsCut, "a wide difference of Git is not cut");
        var image = Log(r, "image", true, 0)[0];
        var versions = r.Read(r.Before(image), image.Id, r.Details(image).Files.First(c => c.Path == "image"));
        Check.Same((0L, 3L, true), (versions.SizeBefore, versions.SizeAfter, versions.IsBinary));
    });

    public static void RestoringGoesThroughTheBin() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/gone", "x");
        f.Write("r/old", string.Concat(Enumerable.Repeat("same\n", 20)));
        r.Commit("Second", r.Status().Changes);
        f.Write("r/a.txt", "work of a day");
        f.HasBin = false;
        try { r.Restore(r.Status().Changes, f); throw new CheckException("restored without a bin"); }
        catch (IOException) { Same("work of a day", File.ReadAllText(f["r/a.txt"])); }
        f.HasBin = true;
        f.Git("r", "add", "a.txt");
        File.Delete(f["r/gone"]);
        f.Git("r", "mv", "old", "fresh");
        f.Write("r/new", "stays");
        var moved = r.Restore(r.Status().Changes, f);
        Same("N new", Listed(r.Status()));
        Same("one\ntwo\nthree\n", File.ReadAllText(f["r/a.txt"]));
        Check.True(File.Exists(f["r/gone"]) && File.Exists(f["r/old"]) && !File.Exists(f["r/fresh"]), "not everything came back");
        Same("a.txt, fresh", string.Join(", ", moved.Select(Path.GetFileName)));

        // Git fails, so the file comes back
        File.Delete(f["r/a.txt"]);
        f.Restore(f["r/a.txt"]);
        f.Write("r/.git/index.lock", "");
        Check.Same(GitReason.Busy, Fails(() => r.Restore(r.Status().Changes, f)).Reason);
        Same("work of a day", File.ReadAllText(f["r/a.txt"]));
        Check.True(File.Exists(f["r/.git/index.lock"]), "the lock of another program is gone");
    });

    public static void BranchesChangeWithoutALoss() => With(f =>
    {
        var r = f.Repository("r");
        Check.True(r.IsBranchName("fix/ą"), "a good name is refused");
        foreach (string name in new[] { "", "a b", "-x", "a..b", "@{-1}", "x.lock" })
        {
            Check.True(!r.IsBranchName(name), name + " is taken as a name");
            Fails(() => r.CreateBranch(name));
        }
        r.CreateBranch("fix/ą");
        f.Write("r/a.txt", "other\n");
        r.Commit("On the branch", r.Status().Changes);
        var main = r.References().Branches.Single(b => b.Name == "main");
        f.Write("r/a.txt", "not recorded\n");
        Same("a.txt", string.Join(",", Fails(() => r.Switch(main)).Files));
        Same("not recorded\n", File.ReadAllText(f["r/a.txt"]));
        r.Commit("Again", r.Status().Changes);
        r.Switch(main);
        Same("main", r.Status().Branch!);
        Fails(() => r.CreateBranch("fix/ą"));

        // In the middle of a merge
        f.Write("r/a.txt", "third\n");
        r.Commit("Third", r.Status().Changes);
        Check.True(f.Type("r", "merge", "-q", "fix/ą").Code != 0, "no conflict");
        Same("! a.txt", Listed(r.Status()));
        Check.Same(Unfinished.Merge, r.Place.Unfinished);
        Check.Same(Unfinished.Merge, Fails(() => r.Commit("x", r.Status().Changes)).Unfinished);
        Check.Same(GitReason.Unfinished, Fails(() => r.Switch(main)).Reason);
    });

    public static void AServerGetsAndGives() => With(f =>
    {
        var none = CancellationToken.None;
        var one = f.Repository("one");
        Check.Same(GitReason.NoServer, Fails(() => one.Push(none)).Reason);
        Check.Same(GitReason.NoServer, Fails(() => one.Fetch(none)).Reason);
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git("server.git", "symbolic-ref", "HEAD", "refs/heads/main");
        f.Git("one", "remote", "add", "origin", f["server.git"]);
        Check.True(one.Target()!.IsNew, "sent before the first time");
        Check.Same(GitReason.NoServer, Fails(() => one.Pull(none)).Reason);
        var steps = new List<GitProgress>();
        Check.True(one.Push(none, p => { lock (steps) steps.Add(p); }), "nothing was sent");
        Check.True(steps.Any(p => p.Percent == 100), "no progress");
        Check.True(!one.Push(none), "something was sent twice");
        Same("origin/main (0, 0)", $"{one.Status().Upstream} {one.Status().Distance}");

        f.Git("", "clone", "-q", "server.git", "two");
        f.Author("two");
        var two = f.Open("two");
        f.Write("two/b.txt", "b");
        two.Commit("From the other", two.Status().Changes);
        two.Push(none);

        // Both have something new: nothing is overwritten on either side
        f.Write("one/a.txt", "mine\n");
        one.Commit("Mine", one.Status().Changes);
        Check.Same(GitReason.Behind, Fails(() => one.Push(none)).Reason);
        Check.Same(GitReason.BothSides, Fails(() => one.Pull(none)).Reason);
        Check.Same((1, 1), one.Status().Distance!.Value);
        Check.True(one.Place.LastFetch != null && !File.Exists(f["one/b.txt"]), "getting changed files");
        f.Git("one", "merge", "-q", "--no-edit", "origin/main");
        one.Push(none);

        // Getting refuses to overwrite a changed file
        f.Write("two/a.txt", "not recorded\n");
        Same("a.txt", string.Join(",", Fails(() => two.Pull(none)).Files));
        f.Git("two", "checkout", "-q", "a.txt");
        two.Pull(none);
        Same("mine\n", File.ReadAllText(f["two/a.txt"]));
        var merge = Log(two, "", false, 0)[0];
        Check.Same((2, 1), (merge.Parents.Length, two.Details(merge).Files.Count));

        // A branch that is only on the server, then gone from it
        one.CreateBranch("extra");
        one.Push(none);
        two.Fetch(none);
        var extra = two.References().Remotes.Single(b => b.Name == "extra");
        Same("origin", extra.Server!);
        two.Switch(extra);
        Same("origin/extra", two.Status().Upstream!);
        f.Git("one", "push", "-q", "origin", ":extra");
        f.Git("two", "fetch", "-q", "--prune");
        Check.True(two.Status().Distance == null && two.References().Branches.Any(b => b.Name == "extra" && b.IsGone), "the branch is still on the server");

        // The folder that stands in for a server can bring programs too
        f.Program_("server.git/hooks/pre-receive", "echo not today >&2; exit 1");
        f.Write("one/c", "c");
        one.Trust(new()); // an empty yes means nothing
        Same("pre-receive", Found(() => one.Push(none)));
        one.Trust(Fails(() => one.Check(true)).Found);
        Check.True(!f.HasRun(), "a hook of the server was run");
        one.Commit("More", one.Status().Changes);
        var refused = Fails(() => one.Push(none));
        Check.Same(GitReason.Refused, refused.Reason);
        Check.True(refused.Message.Contains("not today"), refused.Message);
        f.Git("one", "remote", "set-url", "origin", "../nowhere.git");
        Check.Same(GitReason.NoServer, Fails(() => one.Fetch(none)).Reason);
    });

    public static void LinksLeadToWhatTheServerHas() => With(f =>
    {
        var r = f.Repository("r");
        Check.True(r.Link("a.txt", false) == null, "a link without a server");
        f.Git("r", "remote", "add", "origin", "git@github.com:Owner/project.git");
        Check.Same(("https://github.com/Owner/project/blob/main/a%20b", false), r.Link("a b", false)!.Value);
        f.Git("r", "update-ref", "refs/remotes/origin/main", "HEAD");
        Check.Same(($"https://github.com/Owner/project/blob/{f.Git("r", "rev-parse", "HEAD")}/a.txt", true), r.Link("a.txt", false)!.Value);
    });

    public static void WorkCanBeStopped() => With(f =>
    {
        var r = f.Repository("r");
        f.Git("", "init", "-q", "--bare", "server.git");
        f.Git("r", "remote", "add", "origin", "../server.git");
        f.Program_("r/.git/hooks/pre-push", "exec sleep 30");
        r.Trust(Fails(() => r.Check(true)).Found);
        using var cancel = new CancellationTokenSource(1500);
        var clock = Stopwatch.StartNew();
        try { r.Push(cancel.Token); throw new CheckException("it was not stopped"); }
        catch (OperationCanceledException) { }
        Check.True(clock.ElapsedMilliseconds < 8500, $"stopping took {clock.ElapsedMilliseconds} ms");
        Check.True(f.HasRun(), "the hook was not run");
        // Something that a hook leaves behind does not hold the program
        f.Program_("r/.git/hooks/pre-push", "sleep 12 &");
        r.Trust(Fails(() => r.Check(true)).Found);
        clock.Restart();
        Check.True(r.Push(CancellationToken.None), "nothing was sent");
        Check.True(clock.ElapsedMilliseconds < 8000, $"sending took {clock.ElapsedMilliseconds} ms");
    });

    /// <summary>A branch, its people, and what the server has.</summary>
    public static void BranchesHavePeople() => With(f =>
    {
        f.Git("", "init", "-q", "--bare", "server");
        var r = f.Repository("r");
        f.Git("r", "remote", "add", "origin", f["server"].Replace('\\', '/'));
        f.Git("r", "push", "-q", "-u", "origin", "main");
        void As(string name, string mail) { f.Git("r", "config", "user.name", name); f.Git("r", "config", "user.email", mail); }
        void Made(string branch, string file, string words) { f.Git("r", "switch", "-q", "-c", branch, "main"); f.Write("r/" + file, words); f.Git("r", "add", "."); f.Git("r", "commit", "-qm", words); }
        As("Jan Kowal", "jan@example.org");
        Made("photos", "p", "Photos");
        As("Jan Kowal", "JAN@other.example.org");
        Made("dark/theme", "d", "Dark");
        f.Git("r", "push", "-q", "origin", "dark/theme");
        f.Git("r", "switch", "-q", "main");
        f.Git("r", "branch", "-q", "-D", "dark/theme");
        f.Git("r", "tag", "v1");
        f.Git("r", "tag", "-a", "-m", "Second\n\nwords", "v2", "photos");
        f.Write("r/a.txt", "more");
        f.Git("r", "commit", "-qam", "Mine");
        var all = r.References();
        Same("main 1 0 | photos 0 0", string.Join(" | ", all.Branches.Select(b => $"{b.Name} {b.Ahead} {b.Behind}")));
        Same("origin/dark/theme", string.Join(" | ", all.Remotes.Select(b => b.Shown)));
        Same("v1 v2", string.Join(" ", all.Tags.Select(t => t.Name).OrderBy(t => t)));
        Same(f.Git("r", "rev-parse", "photos"), all.Tags.First(t => t.Name == "v2").Commit);
        Check.True(all.Current is { Name: "main" } && all.All.Any(x => x.Shown == "origin/main"), "the present branch and the one of the server");
        Same("jan@example.org 1, jan@other.example.org 2", string.Join(", ", all.People().OrderBy(p => p.Person.Email).Select(p => $"{p.Person.Email} {p.Count}")));
        Same("JK", all.Remotes[0].Person.Initials);
        Same("main", r.MainOf(all)!.Name);
        Check.Same((1, 1), r.Distance("refs/heads/main", "refs/heads/photos"));
        Same(f.Git("r", "rev-parse", "v1"), r.Parting("main", "photos")!);
        Check.Same(2, r.Unsent().Count); // of "main" and of "photos"; the dark one is on the server
        Same("main,v1", string.Join(",", new[] { "main", "v1" }.Where(n => all.ByCommit().Values.Any(l => l.Any(x => x.Name == n)))));
        // A name for a commit, with words and without them
        r.CreateTag("v3", all.Current!.Commit, "Third \"one\"");
        Same("tag", f.Git("r", "cat-file", "-t", "v3"));
        r.CreateTag("v4", all.Current.Commit, "");
        Same("commit", f.Git("r", "cat-file", "-t", "v4"));
        Check.True(!r.IsTagName("a b") && !r.IsTagName("-d") && !r.IsTagName("a..b") && r.IsTagName("ż/1"), "names of tags");
        r.CreateBranch("again", all.Branches.First(b => b.Name == "photos").Commit);
        Same("again", f.Git("r", "branch", "--show-current"));
        r.Switch(all.Remotes[0]);
        Same("dark/theme origin/dark/theme", f.Git("r", "branch", "--show-current") + " " + f.Git("r", "rev-parse", "--abbrev-ref", "@{u}"));
    });

    public static void TheHistoryIsReadAsItIsNeeded() => With(f =>
    {
        var r = f.Empty("r");
        Check.Same(0, Log(r, "", false, 0).Count);
        var script = new StringBuilder();
        for (int i = 1; i <= 3000; i++) script.Append($"commit refs/heads/main\nmark :{i}\nauthor A <a{i % 2}@example.org> {1700000000 + i} +0000\ncommitter A <a@example.org> {1700000000 + i} +0000\ndata <<E\nCommit {i}\nE\n{(i > 1 ? $"from :{i - 1}\n" : "")}M 644 inline a.txt\ndata <<E\n{i}\nE\n\n");
        ChildProcess.Run(GitFolder.Program!.Path, "fast-import --quiet", f["r"], GitFolder.Program.Environment("", false), Encoding.UTF8.GetBytes(script.ToString()), int.MaxValue, -1, false, CancellationToken.None, null);
        using (var reader = r.Log(new GitLogScope()))
        {
            Same("Commit 3000", reader.Read(200)[0].Subject);
            Same("Commit 2800", reader.Read(1)[0].Subject);
            var rest = reader.Read(int.MaxValue);
            Check.True(rest.Count == 2799 && reader.IsAtEnd, $"{rest.Count} are left");
        }
        Check.Same(1500, new Func<int>(() => { using var reader = r.Log(new GitLogScope { Email = "a1@example.org" }); return reader.Read(int.MaxValue).Count; })());
        // Closing in the middle of the work
        var other = r.Log(new GitLogScope());
        other.Read(10);
        other.Dispose();
        Check.Same(0, other.Read(10).Count);
        var found = new List<string>();
        r.Search(new GitLogScope(), GitSearchKind.Words, "commit 2999", CancellationToken.None, found.Add);
        Check.Same(1, found.Count);
        using var cancel = new CancellationTokenSource();
        try { r.Search(new GitLogScope(), GitSearchKind.Words, "Commit", cancel.Token, _ => cancel.Cancel()); throw new CheckException("it was not stopped"); }
        catch (OperationCanceledException) { }
    });

    public static void SearchingInTheHistory() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/code.cs", "call(a[1]); // żółw\n");
        f.Git("r", "add", ".");
        f.Git("r", "-c", "user.name=Ola Nowa", "-c", "user.email=ola@example.org", "commit", "-qm", "Adds [code]");
        f.Write("r/code.cs", "other\n");
        f.Git("r", "commit", "-qam", "Third");
        f.Git("r", "tag", "v1", "HEAD~1");
        string Found(GitSearchKind kind, string text, string mail = "")
        {
            var ids = new List<string>();
            r.Search(new GitLogScope { Email = mail }, kind, text, CancellationToken.None, ids.Add);
            var names = Log(r, "", false, 0).ToDictionary(c => c.Id, c => c.Subject);
            return string.Join(", ", ids.Distinct().Select(i => names[i]));
        }
        Same("Adds [code]", Found(GitSearchKind.Words, "adds [CODE]"));
        Same("Adds [code]", Found(GitSearchKind.Words, "ola n"));
        // Letters outside of English have two sizes too
        f.Write("r/animal", "ŻÓŁW w lesie\n");
        f.Git("r", "add", ".");
        f.Git("r", "commit", "-qm", "Nowy ŻÓŁW");
        Same("Nowy ŻÓŁW", Found(GitSearchKind.Words, "nowy żółw"));
        Same("Nowy ŻÓŁW", Found(GitSearchKind.Content, "ŻÓŁW w"));
        f.Git("r", "reset", "-q", "--hard", "HEAD~1");
        Same("", Found(GitSearchKind.Words, "adds", "test@example.org"));
        Same("Third, Adds [code]", Found(GitSearchKind.Content, "call(a[1]); // żółw"));
        Same("Adds [code]", Found(GitSearchKind.Name, "v1"));
        Same("First", Found(GitSearchKind.Name, "HEAD~2"));
        Same("", Found(GitSearchKind.Name, "nothing like this"));
        Same("", Found(GitSearchKind.Name, "--all"));
        // Programs for comparing are not run, even when the repository is trusted
        f.Git("r", "config", "diff.x.textconv", f.Program_("conv.sh"));
        f.Git("r", "config", "diff.external", f.Program_("ext.sh"));
        f.Write("r/.gitattributes", "*.cs diff=x\n");
        var again = f.Open("r");
        again.Trust(Fails(() => again.Check(false)).Found);
        again.Search(new GitLogScope(), GitSearchKind.Content, "other", CancellationToken.None, _ => { });
        var last = Log(again, "", false, 0)[0];
        again.Read(again.Before(last), last.Id, again.Details(last).Files[0]);
        again.Files(last.Id, null);
        again.Patch(last.Id);
        Check.True(!f.HasRun(), "a program of the repository was run");
    });

    public static void VersionsOfFiles() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/old name", string.Concat(Enumerable.Repeat("same\n", 20)));
        f.Write("r/image", "x\0y");
        r.Commit("Second", r.Status().Changes);
        f.Git("r", "mv", "old name", "new name");
        f.Write("r/a.txt", "one\nTWO\nthree\nfour");
        f.Write("r/new", "n");
        string Named(List<GitChange> files) => string.Join(", ", files.Select(c => $"{c.Letter} {c.From}{(c.From != null ? ">" : "")}{c.Path} {c.Added}/{c.Removed}"));
        Same("M a.txt 2/1, N new /, R old name>new name 0/0", Named(r.Files("HEAD", null)));
        Same("M a.txt 1/2, D new /, R new name>old name 0/0", Named(r.Files(null, "HEAD")));
        Same("M a.txt 2/1", Named(r.Files("HEAD", null, "a.txt")));
        var first = Log(r, "", false, 1)[0];
        Same("N image /, N old name 20/0", Named(r.Files(first.Id, "HEAD")));
        Same("N a.txt 3/0", Named(r.Details(first).Files));
        var pair = r.Read("HEAD", null, r.Files("HEAD", null)[0]);
        Same("one\ntwo\nthree\n>one\nTWO\nthree\nfour", TextOf(pair.Before) + ">" + TextOf(pair.After));
        pair = r.Read(first.Id, "HEAD", new GitChange { Path = "old name" });
        Check.True(pair.Before == null && pair.After!.Length == 100, "a file that was not there yet");
        File.WriteAllBytes(f["r/large"], new byte[GitPair.Largest + 1]);
        f.Git("r", "add", "large");
        f.Git("r", "commit", "-qm", "Large", "large");
        File.WriteAllBytes(f["r/large"], new byte[7]);
        pair = r.Read("HEAD", null, new GitChange { Path = "large" });
        Check.True(pair.IsTooLarge && pair.Before == null && pair.SizeBefore == GitPair.Largest + 1 && pair.SizeAfter == 7, "a large file");
        string patch = TextOf(r.Patch(first.Id));
        Check.True(patch.Contains("Subject: [PATCH] First") && patch.Contains("+two"), "a patch");
        Same("x\0y", TextOf(r.FileIn("HEAD", "image")));
    });

    /// <summary>The rest is in the shared cases.</summary>
    public static void LanesOfTheGraph()
    {
        var many = new GitLanes("t0");
        for (int i = 0; i < 30; i++) Check.Same(i, many.Add("t" + i, new[] { "base" }).Lane);
        var last = many.Add("base", new string[0]);
        Check.True(last.Lane == 0 && last.Width == 30 && last.Above.Length == 30 && last.Below.Length + last.Past.Length == 0, "thirty branches end in one place");
        // Neighbours differ, and only the present branch has the first color
        var colors = new GitLanes("t2");
        var rows = Enumerable.Range(0, 12).Select(i => colors.Add("t" + i, new[] { "x" + i })).ToList();
        for (int i = 1; i < rows.Count; i++) Check.True(rows[i].Color != rows[i - 1].Color, "neighbours have the same color");
        Same("2", string.Join(",", rows.Where(x => x.Color == 0).Select(x => x.Lane)));
    }

    /// <summary>Newer versions can keep branches in a way that only Git reads.</summary>
    public static void BranchesInTables() => With(f =>
    {
        if (GitFolder.Program!.Version < new Version(2, 45)) return;
        Directory.CreateDirectory(f["r"]);
        f.Git("r", "init", "-q", "-b", "main", "--ref-format=reftable");
        f.Author("r");
        f.Git("r", "remote", "add", "origin", "https://github.com/a/b");
        var r = f.Open("r");
        Check.True(r.Place.Head.IsUnknown, "a name out of a table");
        f.Write("r/a.txt", "x");
        r.Commit("First", r.Status().Changes);
        r.CreateBranch("fix");
        Same("fix", r.Status().Branch!);
        Same("fix", r.Target()!.Branch);
        Check.Same(2, r.References().Branches.Count);
    });

    public static void AMissingGitIsNoError()
    {
        Check.True(GitProgram.At(@"C:\nonexistent\git.exe") == null, "a Git out of nowhere");
        Check.True(GitProgram.At(Path.Combine(Environment.SystemDirectory, "whoami.exe")) == null, "another program is taken as Git");
    }

    public static void ArgumentsArriveUnchanged() => With(f =>
    {
        f.Repository("r");
        foreach (string text in new[] { "a b", "a\"b", @"a\", @"a b\", "a\\\"b", "\\\\", "", "a\nb", "%PATH%", "^&|<>", "ąż👍", "'x'", "*" })
            Same(text, f.Git("r", "rev-parse", "--sq-quote", text).TrimStart() is var quoted ? Unquote(quoted) : "");
        static string Unquote(string shell) => shell.Substring(1, shell.Length - 2).Replace(@"'\''", "'").Replace(@"'\!'", "!");
    });
}
