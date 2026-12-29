using System.Text;
using MarGibFiles.Git;
using static MarGibFiles.Tests.GitChecks;

namespace MarGibFiles.Tests;

/// <summary>Versions of the past, searching, who changed the lines, and new repositories.</summary>
internal static class GitPastChecks
{
    private static readonly CancellationToken None = CancellationToken.None;

    public static void PathsOfVersions()
    {
        string id = string.Concat(Enumerable.Repeat("3f2a1c9", 6)).Substring(0, 40);
        var version = new GitPast(@"C:\a b\x;y|ż", id, "feature/one: 1");
        string path = version.PathOf("posts/ż ó.md");
        Check.Same((3, 1), (path.IndexOf("://", StringComparison.Ordinal), path.Count(c => c == ' ')));
        var back = GitPast.From(path)!;
        Check.Same((version.Root, id, version.Label, "posts/ż ó.md"), (back.Root, back.Id, back.Label, GitPast.Inside(path)));
        Same("", GitPast.Inside(version.PathOf("")));
        foreach (string bad in new[] { "git://x", $"git://posts:{id}:x/", $"git://C%3A%5Ca:{id.Substring(1)}:x/", $"git://C%3A%5Ca:-{id.Substring(1)}:x/", $"sftp://C%3A%5Ca:{id}:x/", @"C:\a" }) Check.True(GitPast.From(bad) == null, bad);
        foreach (string name in new[] { ".git", ".GIT", ".git ", ".git.", "git~1", ".git::$INDEX_ALLOCATION", ".git\\config", "..", ".", "" }) Check.True(!GitEntry.IsAllowed(name), name);
        foreach (string name in new[] { ".gitignore", ".github", "git", "...a", "ż" }) Check.True(GitEntry.IsAllowed(name), name);
    }

    public static void AFolderFromThePast() => With(f =>
    {
        var r = f.Repository("one");
        f.Write("one/posts/ż ó.md", "old\n");
        f.Write("one/posts/deep/x.txt", "x");
        f.Write("one/empty", "");
        f.Write("one/large", new string('ż', 200_000));
        f.Write("one/lfs.bin", "version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 5\n");
        f.Git("one", "add", ".");
        f.Git("one", "commit", "-qm", "Second");
        string id = f.Git("one", "rev-parse", "HEAD");
        Directory.Delete(f["one/posts"], true);
        Same("Second", r.Commit(id)!.Subject);
        Check.True(r.Commit(new string('0', 40)) == null, "a commit out of nothing");
        string Names(IEnumerable<GitEntry> list) => string.Join(", ", list.Select(e => e.Path + (e.IsFolder ? "/" : "")).OrderBy(n => n, StringComparer.Ordinal));
        Same("a.txt, empty, large, lfs.bin, posts/", Names(r.FilesAt(id, "", false, None)!));
        Same("posts/deep/, posts/ż ó.md", Names(r.FilesAt(id, "posts", false, None)!));
        Same("posts/deep/, posts/deep/x.txt, posts/ż ó.md", Names(r.FilesAt(id, "posts", true, None)!));
        Check.True(r.FilesAt(id, "none", false, None) == null, "a folder out of nothing");
        Fails(() => r.FilesAt(new string('0', 40), "", false, None));

        var all = r.FilesAt(id, "", true, None)!.Where(e => !e.IsFolder).ToDictionary(e => e.Path);
        using (var contents = r.Contents())
        {
            string Text(string mark)
            {
                var to = new MemoryStream();
                Check.True(contents.Read(mark, to.Write), "nothing was read");
                return Encoding.UTF8.GetString(to.ToArray());
            }
            Same("old\n", Text(all["posts/ż ó.md"].Id));
            Same("", Text(all["empty"].Id));
            Check.True(!contents.Read(new string('0', 40), (_, _, _) => { }), "a content out of nothing");
            Check.Same(200_000, Text(all["large"].Id).Length);
            Same("x", Text(all["posts/deep/x.txt"].Id));
            Check.True(GitContents.IsLfs(Encoding.UTF8.GetBytes(Text(all["lfs.bin"].Id))), "not seen as LFS");
            try { contents.Read(all["large"].Id, (_, _, _) => throw new OperationCanceledException()); }
            catch (OperationCanceledException) { }
            Check.True(contents.IsBroken, "it goes on in the middle");
        }

        // The same by what is in them, whatever their dates and ends of lines
        GitLikeness Like(string name, string text) => GitRepository.Compare(all[name], f.Write("other", text), None);
        Check.Same(GitLikeness.Same, Like("a.txt", "one\ntwo\nthree\n"));
        Check.Same(GitLikeness.LineEnds, Like("a.txt", "one\r\ntwo\r\nthree\r\n"));
        Check.Same(GitLikeness.Different, Like("a.txt", "one\r\ntwo\r\nThree\r\n"));
        Check.Same(GitLikeness.Different, Like("a.txt", "one\ntwo\nThree\n"));
        Check.Same(GitLikeness.Same, Like("empty", ""));
        // A CR alone, at the end, and at the edge of a part
        string edge = new string('a', (1 << 16) - 1) + "\r\n\r\rb\r";
        var kept = new MemoryStream();
        Check.Same((long)edge.Length - 1, GitRepository.ReadAll(new MemoryStream(Encoding.ASCII.GetBytes(edge)), true, None, (b, n) => kept.Write(b, 0, n)));
        Same(edge.Replace("\r\n", "\n"), Encoding.ASCII.GetString(kept.ToArray()));
    });

    public static void NothingLeavesTheFolder() => With(f =>
    {
        var r = f.Repository("one");
        string Tree(params (string Mode, string Id, string Name)[] entries)
        {
            var lines = Encoding.UTF8.GetBytes(string.Concat(entries.Select(e => $"{e.Mode} {(e.Mode == "040000" ? "tree" : "blob")} {e.Id}\t{e.Name}\0")));
            var (code, bytes, errors, _) = Services.ChildProcess.Run(GitFolder.Program!.Path, "mktree -z", f["one"], GitFolder.Program.Environment("", false), lines, int.MaxValue, -1, false, None, null);
            Check.Same(0, code, errors);
            return Encoding.UTF8.GetString(bytes).Trim();
        }
        f.Write("content", "bad");
        string bad = f.Git("one", "hash-object", "-w", f["content"]), inner = Tree(("100644", bad, "caught.txt"));
        string whole = Tree(("040000", inner, ".git"), ("040000", inner, ".."), ("100644", bad, "git~1"), ("100644", bad, "good.txt"), ("040000", Tree(("040000", inner, "..")), "sub"));
        string id = f.Git("one", "commit-tree", whole, "-m", "Trap");
        foreach (bool isDeep in new[] { false, true }) Same("good.txt, sub", string.Join(", ", r.FilesAt(id, "", isDeep, None)!.Select(e => e.Path).OrderBy(p => p, StringComparer.Ordinal)));
    });

    public static void TextsInFiles() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/docs/x y.txt", "Żółw idzie\nnic\n  a żÓŁW stoi\n");
        f.Write("r/.gitignore", "*.log\n");
        f.Git("r", "add", ".");
        f.Git("r", "commit", "-qm", "Second");
        f.Write("r/docs/new.txt", "żółw\n");
        f.Write("r/passed.log", "żółw\n");
        f.Write("r/docs/x y.txt", "żółw\n");
        string id = f.Git("r", "rev-parse", "HEAD");
        string Ask(string? commit, string folder, Func<string, long, bool> fits, string text, int most = 100)
        {
            var found = new List<string>();
            r.Search(commit, folder, fits, text, h => { found.Add(h.Line == 0 ? h.Path : $"{h.Path}:{h.Line}:{h.Column}:{h.Text}"); return found.Count < most; }, None);
            return string.Join("|", found);
        }
        bool All(string name, long size) => true;
        bool Txt(string name, long size) => name.EndsWith(".txt", StringComparison.Ordinal);
        Same("docs/new.txt:1:0:żółw|docs/x y.txt:1:0:żółw", Ask(null, "", All, "żółw"));
        Same("docs/x y.txt:1:0:Żółw idzie|docs/x y.txt:3:4:a żÓŁW stoi", Ask(id, "", All, "żółw"));
        Same("docs/x y.txt:1:0:Żółw idzie", Ask(id, "", All, "żółw", 1));
        Same("", Ask(id, "docs", (_, size) => size > 1024, "żółw"));
        Same("docs/x y.txt:2:0:nic", Ask(id, "docs", (_, size) => size < 1024, "nic"));
        Same("docs/new.txt:1:0:żółw", Ask(null, "docs", (name, _) => name.Contains("new"), "żółw"));
        Same("", Ask(null, "", All, "--not-there"));
        Same("docs/new.txt|docs/x y.txt", Ask(null, "docs", Txt, ""));
        Same("", Ask(null, "", (name, _) => name.Contains("log"), ""));
        Same("a.txt|docs/x y.txt", Ask(id, "", Txt, ""));
        var stopped = new CancellationTokenSource();
        stopped.Cancel();
        try { r.Search(null, "", All, "żółw", _ => true, stopped.Token); Check.True(false, "it was not stopped"); }
        catch (OperationCanceledException) { }

        // Long lines are cut around the place
        var hit = GitHit.At("a", 1, 1000, Encoding.UTF8.GetBytes(new string('a', 1000) + "needle" + new string('b', 1000)));
        Check.True(hit.Column == 1000 && hit.Text.StartsWith("…aaa", StringComparison.Ordinal) && hit.Text.Contains("needle") && hit.Text.Length == GitHit.Shown + 1, hit.Text);
    });

    public static void PeopleOfLines() => With(f =>
    {
        var r = f.Repository("r");
        f.Write("r/a.txt", "one\n  two\nthree\nnew\n");
        f.Git("r", "commit", "-qam", "Żółw: second");
        f.Write("r/a.txt", "one\n  two\nthree\nnew\nmore\n");
        string id = f.Git("r", "rev-parse", "HEAD");
        string Subjects(GitBlame blame) => string.Join("|", blame.Lines.Select(c => c?.Subject ?? ""));
        var now = r.Blame(null, "a.txt", None);
        Same("First|First|First|Żółw: second|", Subjects(now));
        var last = now.Lines[3]!;
        Check.True(last.Id == id && last.Time > 0 && last.Email.Contains("@") && !last.Email.Contains("<") && last.Author.Length > 0, last.Email);
        Same("First|First|First|Żółw: second", Subjects(r.Blame(id, "a.txt", None)));
        Fails(() => r.Blame(null, "none.txt", None));
    });

    public static void OnlyAddressesOfServers()
    {
        foreach (string good in new[] { "https://github.com/a/b.git", "https://me@example.com/b", "ssh://git@host:22/a/b", "git@github.com:a/b.git" }) Check.Same((good, GitRefusal.None), GitClone.AddressIn(good));
        Same("https://github.com/a/b", GitClone.AddressIn(" git clone https://github.com/a/b \n").Address);
        foreach (string bad in new[] { "", "ext::sh -c touch", "--upload-pack=x", "-u", "file:///etc", @"C:\x", @"\\server\x", "/tmp/x", "http://a/b", "git://a/b", "https://a", "https://-x/b", "me@-oProxy:b", "a:b", "https://a/b c", "fd::17/foo", "https://a/x::y", "@h:x" })
            Check.Same(GitRefusal.Form, GitClone.AddressIn(bad).Refusal, bad);
        Check.Same(GitRefusal.Password, GitClone.AddressIn("https://me:secret@example.com/b").Refusal);
        Check.Same(GitRefusal.Password, GitClone.AddressIn("https://ghp_" + string.Concat(Enumerable.Repeat("a1B2", 9)) + "@github.com/a/b").Refusal);
        Same("b|b||", string.Join("|", new[] { "https://github.com/a/b.git/", "git@h:b.git", "https://h/a/..", "https://h/a/con" }.Select(GitClone.NameOf)));
        Check.True(GitClone.IsLikely("https://github.com/a/b") && GitClone.IsLikely("git@h:b") && !GitClone.IsLikely("https://github.com/a/b/issues") && !GitClone.IsLikely("https://example.com/a/b"), "guessed wrongly");
    }

    public static void NewRepositories() => With(f =>
    {
        f.Repository("source");
        var git = GitFolder.Program!;
        void Bring(string address, string to, CancellationToken cancel = default) => GitClone.Clone(git, address, f[to], cancel);
        void Refuses(Action action)
        {
            try { action(); }
            catch (Exception ex) when (ex is GitException or IOException or OperationCanceledException) { return; }
            Check.True(false, "it was not refused");
        }
        // A folder of this computer is no server
        Refuses(() => Bring(f["source"], "copy"));
        Check.True(!Directory.Exists(f["copy"]), "a folder stayed");
        Refuses(() => Bring("ext::touch " + f["mark"].Replace('\\', '/'), "copy"));
        Check.True(!Directory.Exists(f["copy"]) && !File.Exists(f["mark"]), "a program was run");
        // What is there stays
        f.Write("taken/file", "mine");
        Refuses(() => Bring("https://127.0.0.1:1/x", "taken"));
        Check.True(File.Exists(f["taken/file"]), "a file is gone");
        Refuses(() => Bring("https://127.0.0.1:1/x", "copy"));
        Refuses(() => Bring("https://127.0.0.1:1/x", "copy", new CancellationToken(true)));
        Check.True(!Directory.Exists(f["copy"]), "a folder stayed");

        f.Write("new ż/file", "mine");
        GitClone.Create(git, f["new ż"]);
        Same("main", GitPlace.Find(f["new ż"])!.Head.Branch!);
        Refuses(() => GitClone.Create(git, f["new ż"]));
        Same("mine", File.ReadAllText(f["new ż/file"]));
        Directory.CreateDirectory(f["new ż/inside"]);
        Refuses(() => GitClone.Create(git, f["new ż/inside"]));
    });
}
