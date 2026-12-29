using System.Text;
using System.Web.Script.Serialization;
using MarGibFiles.Editing;
using MarGibFiles.Git;

namespace MarGibFiles.Tests;

/// <summary>What the program reads from Git and from its files. The cases are shared with the versions for macOS and Ubuntu.</summary>
internal static class GitCaseChecks
{
    private static readonly Dictionary<string, object> All =
        (Dictionary<string, object>)new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(File.ReadAllText("shared/git-cases.json"));

    private static object[] List(object? value) => (object[]?)value ?? new object[0];

    /// <summary>What is not there is null.</summary>
    private static object? Get(object of, string key) => ((Dictionary<string, object>)of).TryGetValue(key, out var value) ? value : null;
    private static string Text(object of, string key) => (string)Get(of, key)!;
    private static bool Is(object of, string key) => Get(of, key) is true;

    private static void Each(string section, Action<object> check)
    {
        var cases = List(All[section]);
        Check.True(cases.Length > 0, "no cases of " + section);
        foreach (var c in cases) check(c);
    }

    /// <summary>For cases with an input and one answer.</summary>
    private static void Pairs(string section, Func<string, object?> answer) => Each(section, c => Check.Same(List(c)[1], answer((string)List(c)[0]), $"{section}: {List(c)[0]}"));

    private static string Shown(GitAddress a) => a.Kind switch { ServerKind.OnlyHere => "none", ServerKind.GitHub => "github:" + a.Name, ServerKind.Server => "server:" + a.Name, _ => "folder:" + a.Name };

    private static string Name(GitReason reason) => reason switch
    {
        GitReason.NotOwner => "not owner", GitReason.ServerKey => "server key", GitReason.BothSides => "both sides", GitReason.NoAuthor => "no author", GitReason.NoServer => "no server",
        _ => reason.ToString().ToLowerInvariant()
    };

    private static void CheckChanges(List<GitChange> changes, object? cases)
    {
        string Line(string path, string sign, string? from, bool a, bool b, bool c) => $"{sign} {path} < {from} {a} {b} {c}";
        Check.Same(string.Join("\n", List(cases).Select(c => Line(Text(c, "path"), Text(c, "sign"), (string?)Get(c, "from"), Is(c, "untracked"), Is(c, "folder"), Is(c, "partly")))),
            string.Join("\n", changes.Select(c => Line(c.Path, c.Letter, c.From, c.IsUntracked, c.IsFolder, c.IsPartlyPrepared))));
    }

    public static void VersionsAndHeads()
    {
        Each("version", c =>
        {
            var expected = List(List(c)[1]);
            Check.Same(expected.Length == 0 ? null : new Version((int)expected[0], (int)expected[1]), GitProgram.ParseVersion((string)List(c)[0]), (string)List(c)[0]);
        });
        Pairs("head", text => GitHead.Parse(Encoding.UTF8.GetBytes(text)) is var h && h.Branch != null ? "branch:" + h.Branch : h.Commit != null ? "commit:" + h.Commit : "unknown");
    }

    public static void Settings()
    {
        Each("config", c =>
        {
            string what = Text(c, "what");
            var config = GitConfig.Parse(Encoding.UTF8.GetBytes(Text(c, "text")));
            Check.Same(string.Join("\n", List(Get(c, "unusual"))), string.Join("\n", config.Unusual), what);
            Check.Same(Is(c, "bare"), config.IsBare, what);
            Check.Same((string?)Get(c, "worktree"), config.Worktree, what);
            if (Get(c, "branch") is not string branch) return;
            Check.Same(Text(c, "server"), Shown(config.AddressFor(branch)), what);
            Check.Same((string?)Get(c, "upstream"), config.Upstream(branch) is var (remote, name) ? remote + "/" + name : null, what);
        });
        Check.True(GitConfig.Parse(new byte[] { 0x5B, 0x61, 0x5D, 0x0A, 0xFF }).Unusual.Count > 0, "a file that is not text is taken as harmless");
        Check.True(GitConfig.Parse(null).Unusual.Count > 0, "a file that cannot be read is taken as harmless");
    }

    /// <summary>Git writes every backslash twice, and a drive looks like the name of a server.</summary>
    public static void FoldersOfWindows()
    {
        var config = GitConfig.Parse(Encoding.UTF8.GetBytes("[remote \"origin\"]\n\turl = C:\\\\Users\\\\Alex\\\\server.git\n"));
        Check.Same(0, config.Unusual.Count);
        Check.Same(@"folder:C:\Users\Alex\server.git", Shown(config.AddressFor("main")));
        Check.True(GitConfig.Parse(Encoding.UTF8.GetBytes("[remote \"origin\"]\n\turl = C:\\\\a\\b\n")).Unusual.Count == 1, "a single backslash is taken as harmless");
        foreach (var (url, shown) in new[] { ("D:/a/b", "folder:D:/a/b"), (@"\\nas\git\a", @"folder:\\nas\git\a"), ("file:///C:/a/b", "folder:C:/a/b"), ("file://nas/a", "folder://nas/a"), (@"..\a", @"folder:..\a") })
            Check.Same(shown, Shown(GitAddress.From(url)), url);
    }

    public static void Addresses()
    {
        Each("address", c =>
        {
            var address = GitAddress.From(Text(c, "url"));
            Check.Same(Text(c, "shown"), Shown(address), Text(c, "url"));
            Check.Same((string?)Get(c, "page"), address.Page, Text(c, "url"));
        });
        Pairs("plain_address", url => GitAddress.IsPlain(url));
        Pairs("cleaned", GitAddress.Clean);
        Each("link", c => Check.Same((string?)Get(c, "link"), GitAddress.From(Text(c, "url")).PageOf(Text(c, "version"), Text(c, "path"), Is(c, "folder"))));
    }

    public static void StatesOfFiles() => Each("status", c =>
    {
        string what = Text(c, "what");
        var status = GitStatus.Parse(Text(c, "output"));
        Check.Same((string?)Get(c, "branch"), status.Branch, what);
        Check.Same((string?)Get(c, "commit"), status.Commit, what);
        Check.Same((string?)Get(c, "upstream"), status.Upstream, what);
        Check.Same((int?)Get(c, "ahead"), status.Distance?.Ahead, what);
        Check.Same((int?)Get(c, "behind"), status.Distance?.Behind, what);
        CheckChanges(status.Changes, Get(c, "changes"));
        foreach (var folder in (Dictionary<string, object>?)Get(c, "signs") ?? new())
        {
            var signs = status.SignsIn(folder.Key);
            foreach (var name in (Dictionary<string, object>)folder.Value)
                Check.Same((string?)name.Value, signs[name.Key] is { } sign ? GitChange.LetterOf(sign) : null, $"{what}: {folder.Key}/{name.Key}");
        }
    });

    public static void AnswersOfTheServer()
    {
        Pairs("push", output =>
        {
            try { return GitRepository.ParsePush(output) switch { true => "sent", false => "nothing", _ => null }; }
            catch (GitException ex) { return Name(ex.Reason); }
        });
        Each("progress", c =>
        {
            var found = GitProgress.Parse((string)List(c)[0]);
            Check.Same((string?)List(c)[1], found?.Step.ToString().ToLowerInvariant(), (string)List(c)[0]);
            Check.Same((int?)List(c)[2], found?.Percent, (string)List(c)[0]);
        });
    }

    public static void Errors()
    {
        Pairs("error", text => Name(GitProgram.ReasonOf(text)));
        Each("endangered", c => Check.Same(string.Join("\n", List(List(c)[1])), string.Join("\n", GitProgram.Endangered((string)List(c)[0]))));
    }

    public static void DifferencesAndHistory()
    {
        Each("diff", c =>
        {
            var diff = GitDiff.Parse(Encoding.UTF8.GetBytes(Text(c, "output")));
            Check.Same(string.Join("\n", List(Get(c, "lines")).Select(l => string.Join("|", List(l)))),
                string.Join("\n", diff.Lines.Select(l => $"{l.Kind.ToString().ToLowerInvariant()}|{l.Old}|{l.New}|{l.Text}")), Text(c, "what"));
            Check.Same(Is(c, "binary"), diff.IsBinary, Text(c, "what"));
        });
        Each("log", c => Check.Same(
            string.Join("\n", List(Get(c, "commits")).Select(x => $"{Get(x, "id")} {string.Join(",", List(Get(x, "parents")))} {Get(x, "author")} {Get(x, "email")} {Get(x, "time")} {Get(x, "subject")}")),
            string.Join("\n", GitCommit.Parse(Text(c, "output")).Select(x => $"{x.Id} {string.Join(",", x.Parents)} {x.Author} {x.Email} {x.Time} {x.Subject}"))));
        Each("files", c => CheckChanges(GitCommit.ParseFiles(Text(c, "output")), Get(c, "changes")));
    }

    public static void BranchesAndNames()
    {
        Each("branches", c =>
        {
            string Expected(string list) => string.Join("\n", List(Get(c, list)).Select(b => $"{Get(b, "name")}|{Get(b, "remote")}|{Get(b, "id")}|{Get(b, "current")}|{Get(b, "upstream")}|{Get(b, "gone")}|{Get(b, "ahead")}|{Get(b, "behind")}|{Get(b, "author")}|{Get(b, "email")?.ToString().ToLowerInvariant()}|{Get(b, "time")}|{Get(b, "subject")}"));
            string Found(List<GitReference> list) => string.Join("\n", list.Select(b => $"{b.Name}|{b.Server}|{b.Commit}|{b.IsCurrent}|{(b.Upstream.StartsWith("refs/remotes/") ? b.Upstream.Substring(13) : "")}|{b.IsGone}|{b.Ahead}|{b.Behind}|{b.Person.Name}|{b.Person.Email}|{b.Time}|{b.Subject}"));
            var all = new GitReferences(GitReference.Parse(Text(c, "output"), List(Get(c, "remotes")).Cast<string>()));
            Check.Same(Expected("here"), Found(all.Branches));
            Check.Same(Expected("server"), Found(all.Remotes));
            Check.Same(string.Join("\n", List(Get(c, "tags")).Select(t => $"{Get(t, "name")} {Get(t, "id")} {Get(t, "time")}")), string.Join("\n", all.Tags.Select(t => $"{t.Name} {t.Commit} {t.Time}")));
            Check.Same(string.Join("\n", List(Get(c, "people")).Select(p => string.Join("|", List(p)))), string.Join("\n", all.People().Select(p => $"{p.Person.Name}|{p.Person.Email}|{p.Count}")));
        });
        Pairs("initials", name => new GitPerson(name, "").Initials);
        Pairs("person_color", email => new GitPerson("", email).Color);
        Each("branch_search", c => Check.Same((bool)List(c)[2], GitNames.Has(GitNames.Plain((string)List(c)[0]), GitNames.Plain((string)List(c)[1])), $"{List(c)[0]}: {List(c)[1]}"));
        Pairs("secret", name => GitRepository.IsSecret(name));
    }

    /// <summary>The numbers of lines come after the files that they belong to.</summary>
    public static void NumbersOfLines() => Each("counts", c =>
    {
        var counts = (Dictionary<string, object?>)Get(c, "counts")!;
        var files = GitChange.ParseRaw(string.Concat(counts.Keys.Select(p => $":100644 100644 1 2 M\0{p}\0")) + Text(c, "output"));
        Check.Same(string.Join("\n", counts.Select(n => $"{n.Key}: {string.Join("/", List(n.Value))}")), string.Join("\n", files.Select(f => $"{f.Path}: {(f.Added is { } a ? $"{a}/{f.Removed}" : "")}")));
    });

    /// <summary>Which button is colored.</summary>
    public static void WhatToDoNext() => Each("next_step", c =>
    {
        int Number(string key) => Get(c, key) is int n ? n : 0;
        var changes = Enumerable.Range(0, Number("conflicts") + Number("changes")).Select(i => new GitChange { Path = "f" + i, Sign = i < Number("conflicts") ? GitSign.Conflict : GitSign.Changed }).ToList();
        var status = new GitStatus { Branch = "x", Commit = "1", Changes = changes, Distance = Get(c, "ahead") is int ahead ? (ahead, Number("behind")) : null };
        string? next = GitAdvisor.For(status, Is(c, "unfinished") ? Unfinished.Merge : null, Is(c, "server")) switch
        {
            GitAdvice.Resolve => "solve", GitAdvice.Finish => "finish", GitAdvice.Pull => $"pull {Number("behind")}", GitAdvice.Commit => $"commit {changes.Count}", GitAdvice.Push => $"push {Number("ahead")}",
            GitAdvice.PushBranch => "push branch", _ => null
        };
        Check.Same((string?)Get(c, "next"), next, Text(c, "what"));
    });

    /// <summary>Every branch and tag in the order of Git, what the lists show of them, and the people.</summary>
    public static void References() => Each("references", c =>
    {
        var all = new GitReferences(GitReference.Parse(Text(c, "output"), List(Get(c, "remotes")).Cast<string>()));
        Check.Same(string.Join("\n", List(Get(c, "branches")).Select(b => $"{Get(b, "kind")}|{Get(b, "name")}|{Get(b, "remote")}|{Get(b, "commit")}|{Get(b, "upstream")}|{Get(b, "gone")}|{Get(b, "ahead")}|{Get(b, "behind")}|{Get(b, "author")}|{Text(b, "mail").ToLowerInvariant()}|{Get(b, "time")}|{Get(b, "subject")}")),
            string.Join("\n", all.All.Select(b => $"{b.Kind switch { GitReferenceKind.Branch => "here", GitReferenceKind.Remote => "server", _ => "tag" }}|{b.Name}|{b.Server}|{b.Commit}|{(b.Upstream.StartsWith("refs/remotes/") ? b.Upstream.Substring(13) : "")}|{b.IsGone}|{b.Ahead}|{b.Behind}|{b.Person.Name}|{b.Person.Email}|{b.Time}|{b.Subject}")));
        var shown = new HashSet<GitReference>(all.Branches.Concat(all.Remotes).Concat(all.Tags));
        Check.Same(string.Join("\n", List(Get(c, "listed"))), string.Join("\n", all.All.Where(shown.Contains).Select(b => b.Kind == GitReferenceKind.Remote ? b.Server + "/" + b.Name : b.Name)));
    });

    /// <summary>The words of a line that have changed; no words when the lines have too little in common. Here spaces beside a word are not marked.</summary>
    public static void ChangedWords() => Each("words", c =>
    {
        string before = Text(c, "before"), after = Text(c, "after");
        var (removed, added) = TextCompare.Words(before, after);
        static string Of(string line, List<(int Start, int Length)> marks) => string.Join("|", marks.Select(m => line.Substring(m.Start, m.Length)));
        string Wanted(string side) => string.Join("|", List(Get(c, side)).Cast<string>().Select(w => w.Trim().Length > 0 ? w.Trim() : w));
        Check.Same(Wanted("removed"), Of(before, removed), before);
        Check.Same(Wanted("added"), Of(after, added), after);
    });

    /// <summary>The same graph in short: the column of a commit and the columns of the lines around it.</summary>
    public static void ShortGraphs() => Each("graph", c =>
    {
        var lanes = new GitLanes("");
        foreach (var (commit, row) in List(Get(c, "commits")).Zip(List(Get(c, "rows")), (a, b) => (a, (string)b)))
        {
            var found = lanes.Add((string)List(commit)[0], List(List(commit)[1]).Cast<string>().ToList());
            string Of(char way, IEnumerable<(int Lane, int Color)> lines) => string.Concat(lines.Select(l => $" {way}{l.Lane}"));
            var wanted = row.TrimEnd('…', ' ').Split(' ');
            var parts = (found.Lane + Of('p', found.Past) + Of('i', found.Above) + Of('o', found.Below)).Split(' ');
            // Those that do not fit are left out there
            Check.Same(string.Join(" ", wanted.OrderBy(p => p, StringComparer.Ordinal)),
                string.Join(" ", parts.Where(p => !row.EndsWith("…") || wanted.Contains(p)).OrderBy(p => p, StringComparer.Ordinal)), Text(c, "what"));
        }
    });

    public static void Graphs() => Each("lanes", c =>
    {
        static string Pairs(IEnumerable<(int, int)> lines) => string.Join(" ", lines.Select(l => $"{l.Item1}:{l.Item2}"));
        static string Of(object? lines) => string.Join(" ", List(lines).Select(l => string.Join(":", List(l))));
        var lanes = new GitLanes(Text(c, "head"));
        foreach (var (commit, row) in List(Get(c, "commits")).Zip(List(Get(c, "rows")), (a, b) => (a, b)))
        {
            var found = lanes.Add((string)List(commit)[0], List(List(commit)[1]).Cast<string>().ToList());
            Check.Same($"{Get(row, "lane")} {Get(row, "color")} [{Of(Get(row, "above"))}] [{Of(Get(row, "below"))}] [{Of(Get(row, "past"))}]",
                $"{found.Lane} {found.Color} [{Pairs(found.Above)}] [{Pairs(found.Below)}] [{Pairs(found.Past)}]", $"{Text(c, "what")}: {List(commit)[0]}");
        }
    });
}
