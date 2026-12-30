using System.Text;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Tests;

/// <summary>A website: what counts as a change, and that no file on either side can be lost on the way.</summary>
internal static partial class Program
{
    private const string Root = "/www";

    /// <summary>A website with its folder here, its records and a server that stands in this program.</summary>
    private sealed class TestSite : IDisposable
    {
        private readonly Func<CancellationToken, IWebsiteFiles> _connect;
        private readonly Server? _ftp;
        public readonly string Here = Path.Combine(Folder, "site " + Guid.NewGuid().ToString("N").Substring(0, 8));
        public readonly CancellationTokenSource Stop = new();
        public Website Site;
        public WebBooks Books;

        public TestSite(SftpServer server) : this() => _connect = _ => Speak(server);

        public TestSite(FtpServer server) : this()
        {
            _ftp = new Server(new RemoteSite { Protocol = "FTP", Host = "127.0.0.1", Port = server.Port, Username = "u", PassiveMode = true }, "p");
            _connect = cancel => (IWebsiteFiles)_ftp.ForCopying(cancel);
        }

        public TestSite(Func<IWebsiteFiles> connect, string root) : this() => (_connect, Site) = (_ => connect(), Website.Of("example.org", Here, "sftp://jan@example.org", root));

        private TestSite()
        {
            WebWork.Waits = new[] { 0, 0, 0, 0, 0, 0, 0, 0, 1 };
            Directory.CreateDirectory(Here);
            Site = Website.Of("example.org", Here, "sftp://jan@example.org", Root);
            Books = new WebBooks(Here + " books");
            _connect = null!;
        }

        public void Write(string path, string text, int minutes = 0)
        {
            string to = Site.PathHere(path);
            Directory.CreateDirectory(Path.GetDirectoryName(to)!);
            File.WriteAllText(to, text);
            File.SetLastWriteTimeUtc(to, new DateTime(2026, 5, 1, 10, 0, 0, DateTimeKind.Utc).AddMinutes(minutes));
        }

        public string? Read(string path) => File.Exists(Site.PathHere(path)) ? File.ReadAllText(Site.PathHere(path)) : null;

        public WebWork Work() => new(Site, Books, _connect, f => { if (_ftp != null) _ftp.Forget(f); else f.Dispose(); }, Stop.Token);

        public WebSurvey Look()
        {
            using var work = Work();
            Books.Theirs = work.Look(_ => { });
            return WebCompare.Survey(Site, Books, Books.Theirs);
        }

        public string Shown() => string.Join(", ", Look().Rows.Select(r => $"{r.Key} {r.State}"));

        public List<WebTask> Do(WebDeed deed, Func<WebRow, bool>? which = null, bool withoutCopy = false) => Do(Look().Rows.Where(which ?? (_ => true)).Select(r => new WebTask(deed, r) { WithoutCopy = withoutCopy }).ToList());

        public List<WebTask> Do(List<WebTask> tasks)
        {
            using var work = Work();
            work.Run(tasks);
            return tasks;
        }

        public void SendAll() => Fine(Do(WebDeed.Send, r => r.IsToSend));
        public void Dispose() => Stop.Cancel();
    }

    private static void Fine(IEnumerable<WebTask> tasks) { foreach (var t in tasks) if (!t.IsDone) throw new Exception($"{t.Row.Key}: {t.Problem}"); }
    private static void Stopped(WebStop why, WebTask task) { if (task.Problem is not WebStopException ex || ex.Why != why) throw new Exception($"{task.Row.Key}: expected {why}, got {task.Problem?.ToString() ?? "done"}"); }

    private static SftpServer NewSite()
    {
        var server = new SftpServer { Clock = TimeSpan.FromHours(5) };
        server.Folder(Root);
        return server;
    }

    public static void AWebsiteKnowsWhatHasChanged()
    {
        foreach (double hours in new[] { 5, -3, 0.01 })
        {
            var server = NewSite();
            server.Clock = TimeSpan.FromHours(hours);
            using var site = new TestSite(server);
            foreach (string name in new[] { "same", "mine", "theirs", "both", "gone here", "gone there", "gone here changed there", "gone there changed here", "gone both" }) site.Write($"pages/{name}.html", name);
            site.Write(".env", "secret");
            site.Write("node_modules/a.js", "x");
            Same(9, site.Look().ToSend, "at the beginning");
            site.SendAll();
            Same("", site.Shown(), "after sending");
            Same(null, server.Get(Root + "/.env"), "a file with passwords");

            foreach (string name in new[] { "mine", "both", "gone there changed here" }) site.Write($"pages/{name}.html", "MINE", 5);
            foreach (string name in new[] { "theirs", "both", "gone here changed there" }) server.Put($"{Root}/pages/{name}.html", "their very own").Time = 1_800_000_000;
            foreach (string name in new[] { "gone here", "gone here changed there", "gone both" }) File.Delete(site.Site.PathHere($"pages/{name}.html"));
            lock (server.Files) foreach (string name in new[] { "gone there", "gone there changed here", "gone both" }) server.Files.Remove($"{Root}/pages/{name}.html");
            server.Put(Root + "/uploaded.jpg", "by a visitor");
            site.Write("new.css", "p {}");
            site.Write("pages/same.html", "same", 90); // only touched
            Same("new.css New, pages/both.html Both, pages/gone here changed there.html DeletedHereChangedThere, pages/gone here.html DeletedHere, pages/gone there changed here.html DeletedThereChangedHere, pages/gone there.html DeletedThere, pages/mine.html Changed, pages/theirs.html Newer, uploaded.jpg OnlyThere",
                string.Join(", ", site.Look().Rows.OrderBy(r => r.Key, StringComparer.Ordinal).Select(r => $"{r.Key} {r.State}")), $"with a clock of {hours} hours");
            // The same after the program was closed
            site.Books = new WebBooks(site.Here + " books");
            Same(9, site.Look().Rows.Count, "read again");
            var ways = site.Look().WaysIn("", false);
            Same(WebWay.Both, ways["pages"]);
            Same(WebWay.Up, ways["new.css"]);
        }
    }

    public static void AnUnknownFileIsComparedByItsContent()
    {
        var server = NewSite();
        using var site = new TestSite(server);
        site.Write("a.html", "one"); server.Put(Root + "/a.html", "one");
        site.Write("b.html", "two"); server.Put(Root + "/b.html", "TWO");
        site.Write("c.html", "three"); server.Put(Root + "/c.html", "3");
        var survey = site.Look();
        Same("a.html Unchecked, b.html Unchecked, c.html Differs", string.Join(", ", survey.Rows.Select(r => $"{r.Key} {r.State}")));
        Same((2, 6L), WebCompare.SmallUnchecked(survey));
        using var files = Speak(server);
        WebCompare.CheckContents(site.Site, site.Books, survey, files, WebCompare.IsSmall, _ => { }, default);
        Same("b.html Differs, c.html Differs", string.Join(", ", survey.Rows.Select(r => $"{r.Key} {r.State}")));
        Same("b.html Unchecked, c.html Differs", site.Shown(), "what is equal is remembered");
    }

    public static void ReplacingKeepsRightsTimeAndTheOldFile()
    {
        var server = NewSite();
        server.Put(Root + "/a.php", "old", 0x1B4); // 664
        using var site = new TestSite(server);
        site.Write("a.php", "newer");
        site.Write("deep/er/b.css", "b");
        Fine(site.Do(WebDeed.Send));
        Same("newer", server.Get(Root + "/a.php"));
        Same(0x1B4u, server.Files[Root + "/a.php"].Mode & 0xFFF, "rights of the old file");
        Same(0x1A4u, server.Files[Root + "/deep/er/b.css"].Mode & 0xFFF, "rights of a new file");
        Same(0x1EDu, server.Files[Root + "/deep/er"].Mode & 0xFFF, "rights of a new folder");
        Same((uint)(File.GetLastWriteTimeUtc(site.Site.PathHere("a.php")) - new DateTime(1970, 1, 1)).TotalSeconds, server.Files[Root + "/a.php"].Time, "time");
        var past = site.Books.History().Single(e => e.Path == "a.php");
        Same("old", Encoding.UTF8.GetString(site.Books.Read(past.Before)!), "the earlier version");
        Same("newer", Encoding.UTF8.GetString(site.Books.Read(past.After)!), "the sent version");
        Same(0, site.Books.TakeBegun().Count, "notes");

        // Back, and back again
        var row = new WebRow { Key = "a.php", PathHere = "a.php", PathThere = "a.php", There = site.Books.Theirs!.Files["a.php"].There };
        Fine(site.Do(new List<WebTask> { new(WebDeed.PutBack, row) { Sum = past.Before } }));
        Same("old", server.Get(Root + "/a.php"), "put back");
        Same("newer", site.Read("a.php"), "the file here");
        Same("a.php Changed", site.Shown());
        Same(true, site.Books.Find("a.php")!.IsBack);
        site.SendAll();
        Same("newer", server.Get(Root + "/a.php"), "sent again");
        Same(false, site.Books.Find("a.php")!.IsBack);
        site.Books.Tidy(true);
        Same(0, site.Books.History().Count);
        Same(false, site.Books.Has(past.Before), "cleared");
    }

    public static void WhatSomebodyElseHasChangedIsNotReplaced()
    {
        // At every moment of sending somebody else saves the same file. Their work is on the server or in the history afterwards
        int lost = 0;
        for (int moment = 0; moment < 24; moment++)
        {
            var server = NewSite();
            using var site = new TestSite(server);
            site.Write("a.html", "first");
            site.SendAll();
            site.Write("a.html", "second one");
            var tasks = site.Look().Rows.Select(r => new WebTask(WebDeed.Send, r)).ToList();
            server.Then = (moment, () => server.Put(Root + "/a.html", "somebody else").Time = 1_800_000_000);
            site.Do(tasks);
            bool isThere = server.Get(Root + "/a.html") == "somebody else", isKept = site.Books.History().Any(e => e.Before != null && Encoding.UTF8.GetString(site.Books.Read(e.Before)!) == "somebody else");
            // Between the last look and the swap there is one step in which nothing can help
            if (!isThere && !isKept && server.Then == null) lost++;
            if (tasks[0].Problem != null) Stopped(WebStop.ChangedThere, tasks[0]);
            Same(false, server.Names.Contains(".part"), "left on the server");
        }
        Same(1, lost, "moments at which it is lost");
    }

    public static void ABrokenConnectionLosesNothing()
    {
        // The connection breaks at every single request
        for (int at = 0; at < 60; at++)
        {
            var server = NewSite();
            using var site = new TestSite(server);
            site.Write("a.html", "first");
            site.Write("b/c.css", "c");
            site.SendAll();
            site.Write("a.html", "second one");
            site.Write("d/e.js", "e");
            File.Delete(site.Site.PathHere("b/c.css"));
            var rows = site.Look().Rows;
            server.BreaksIn = at;
            var tasks = rows.Select(r => new WebTask(r.State == WebState.DeletedHere ? WebDeed.DeleteThere : WebDeed.Send, r)).ToList();
            Fine(site.Do(tasks));
            server.BreaksIn = int.MaxValue;
            Same("second one", server.Get(Root + "/a.html"), $"broken at {at}");
            Same("e", server.Get(Root + "/d/e.js"), $"broken at {at}");
            Same("", site.Shown(), $"broken at {at}");
            using (var work = site.Work()) work.Clean();
            Same("/www /www/a.html /www/b /www/d /www/d/e.js", server.Names, $"broken at {at}");
            Same(1, site.Books.History().Count(e => e.How == SentHow.ByHand && e.Before != null), "earlier version");
        }
    }

    public static void ALargeFileGoesOnWhereItStopped()
    {
        var server = NewSite();
        using var site = new TestSite(server);
        site.Write("film.mp4", new string('x', 12 << 20) + "end");
        var tasks = site.Look().Rows.Select(r => new WebTask(WebDeed.Send, r)).ToList();
        server.BreaksAfter = 9 << 20;
        long moved = 0;
        using (var work = site.Work())
        {
            work.Moved = n => { if (n > 0) Interlocked.Add(ref moved, n); };
            work.Waiting = _ => server.BreaksAfter = long.MaxValue;
            work.Run(tasks);
        }
        Fine(tasks);
        Same(site.Read("film.mp4"), server.Get(Root + "/film.mp4"));
        if (moved > 16 << 20) throw new Exception($"{moved >> 20} MB went instead of 12");
        Same("", site.Shown());
    }

    public static void ASiteWaitsForAnAnswer()
    {
        var server = NewSite();
        server.Put(Root + "/big.bin", new string('b', 21 << 20));
        server.Put(Root + "/a.html", "old");
        server.Extensions.Remove("posix-rename@openssh.com");
        using var site = new TestSite(server);
        site.Write("big.bin", "small");
        site.Write("a.html", "new and longer");
        var tasks = site.Do(WebDeed.Send);
        Stopped(WebStop.NoSwap, tasks.Single(t => t.Row.Key == "a.html"));
        Stopped(WebStop.TooLarge, tasks.Single(t => t.Row.Key == "big.bin"));
        Same("/www /www/a.html /www/big.bin", server.Names);
        Same("old", server.Get(Root + "/a.html"), "nothing without the consent");
        site.Site = site.Site.With(isDirect: true);
        Fine(site.Do(WebDeed.Send, withoutCopy: true));
        Same("new and longer", server.Get(Root + "/a.html"));
        Same("small", server.Get(Root + "/big.bin"));
        Same("", site.Shown());

        // Straight into the file, with the connection broken in the middle of it
        for (int at = 0; at < 16; at++)
        {
            site.Write("a.html", $"text number {at}", at);
            var rows = site.Look().Rows;
            server.BreaksIn = at;
            Fine(site.Do(rows.Select(r => new WebTask(WebDeed.Send, r) { WithoutCopy = false }).ToList()));
            server.BreaksIn = int.MaxValue;
            Same($"text number {at}", server.Get(Root + "/a.html"));
        }
    }

    public static void FilesComeFromTheServer()
    {
        var server = NewSite();
        server.Put(Root + "/one.txt", "zażółć").Time = 1_750_000_000;
        server.Put(Root + "/sub/two.txt", "two");
        server.Folder(Root + "/sub");
        server.Put(Root + "/a:b.txt", "no such name here");
        server.Link(Root + "/link.txt", "one.txt");
        server.Link(Root + "/round", "/www");
        using var site = new TestSite(server);
        site.Write("two.txt", "mine");
        site.SendAll();
        var tasks = site.Do(WebDeed.Fetch, r => r.State == WebState.OnlyThere);
        Same(3, tasks.Count);
        Stopped(WebStop.BadName, tasks.Single(t => t.Row.Key == "a:b.txt"));
        Same("zażółć", site.Read("one.txt"));
        Same(1_750_000_000L, (long)(File.GetLastWriteTimeUtc(site.Site.PathHere("one.txt")) - new DateTime(1970, 1, 1)).TotalSeconds, "time");
        Same("two", site.Read("sub/two.txt"));
        Same("a:b.txt OnlyThere", site.Shown());
        Same("link.txt round", string.Join(" ", site.Look().Closed.OrderBy(x => x, StringComparer.Ordinal)), "links");

        // Changed here after it was looked at
        server.Put(Root + "/one.txt", "newer there").Time = 1_760_000_000;
        var rows = site.Look().Rows.Where(r => r.State == WebState.Newer).ToList();
        site.Write("one.txt", "just saved");
        Stopped(WebStop.ChangedHere, site.Do(rows.Select(r => new WebTask(WebDeed.Fetch, r)).ToList())[0]);
        Same("just saved", site.Read("one.txt"));

        // A link is not replaced
        site.Write("link.txt", "mine");
        var link = new WebTask(WebDeed.Send, new WebRow { Key = "link.txt", PathHere = "link.txt", PathThere = "link.txt", Here = (4, File.GetLastWriteTimeUtc(site.Site.PathHere("link.txt"))), State = WebState.New });
        site.Do(new List<WebTask> { link });
        Stopped(WebStop.IsLink, link);
    }

    public static void AMissingFolderHereDeletesNothing()
    {
        var server = NewSite();
        using var site = new TestSite(server);
        site.Write("a.html", "a");
        site.SendAll();
        string away = site.Here + " away";
        Directory.Move(site.Here, away);
        Refuses(() => site.Look(), "without the folder");
        Directory.CreateDirectory(site.Here);
        Refuses(() => site.Look(), "with an empty folder");
        Directory.Delete(site.Here);
        Directory.Move(away, site.Here);
        Same("", site.Shown());

        static void Refuses(Action action, string what)
        {
            try { action(); }
            catch (IOException ex) when (ex is not ServerException) { return; }
            throw new Exception(what + " something was found");
        }
    }

    public static void OneNameInTwoWritings()
    {
        var server = NewSite();
        string mac = "zażółć".Normalize(NormalizationForm.FormD);
        server.Folder(Root + "/" + mac);
        server.Put($"{Root}/{mac}/{mac}.html", "old");
        using var site = new TestSite(server);
        site.Write("zażółć/zażółć.html", "newer");
        site.Write("zażółć/new.html", "n");
        Same(2, site.Look().Rows.Count);
        Fine(site.Do(WebDeed.Send));
        Same("newer", server.Get($"{Root}/{mac}/{mac}.html"));
        Same("n", server.Get($"{Root}/{mac}/new.html"));
        lock (server.Files) Same(5, server.Files.Count, "no second folder");
        Same("", site.Shown());
    }

    public static void AWebsiteOverFtp()
    {
        foreach (bool isExact in new[] { true, false })
            foreach (bool refusesReplacing in new[] { false, true })
            {
                using var server = new FtpServer { IsExact = isExact, Clock = TimeSpan.FromHours(5), RefusesReplacing = refusesReplacing };
                string how = $"exact {isExact}, refuses {refusesReplacing}";
                server.Put("/www/old.html", "old");
                server.Put("/www/sub/x.css", "x");
                using var site = new TestSite(server);
                site.Write("old.html", "newer");
                site.Write("a b/zażółć.html", "z");
                Same("a b/zażółć.html New, old.html Differs, sub/x.css OnlyThere", site.Shown(), how);
                Fine(site.Do(WebDeed.Send, r => r.State != WebState.OnlyThere));
                Same("newer", server.Get("/www/old.html"), how);
                Same("z", server.Get("/www/a b/zażółć.html"), how);
                Same("sub/x.css OnlyThere", site.Shown(), how);
                Fine(site.Do(WebDeed.Fetch));
                Same("x", site.Read("sub/x.css"), how);
                Same("", site.Shown(), how);
                if (isExact) lock (server.Files) Same(File.GetLastWriteTimeUtc(site.Site.PathHere("old.html")), server.Files["/www/old.html"].Time, "time, " + how);
                server.Put("/www/old.html", "other");
                Same("old.html Newer", site.Shown(), how);
                site.Write("old.html", "mine again");
                Same("old.html Both", site.Shown(), how);
                Fine(site.Do(WebDeed.Send));
                Same("mine again", server.Get("/www/old.html"), how);
                Same(1, site.Books.History().Count(e => site.Books.Read(e.Before) is { } b && Encoding.UTF8.GetString(b) == "other"), "kept, " + how);
                Fine(site.Do(new List<WebTask> { new(WebDeed.DeleteThere, Gone(site)) }));
                Same(null, server.Get("/www/sub/x.css"), how);
                lock (server.Files) Same(false, server.Files.Keys.Any(k => k.Contains(".mg-")), "left, " + how);
            }

        static WebRow Gone(TestSite site)
        {
            File.Delete(site.Site.PathHere("sub/x.css"));
            return site.Look().Rows.Single();
        }
    }

    public static void AWebsiteOfManyFiles()
    {
        var server = NewSite();
        using var site = new TestSite(server);
        for (int i = 0; i < 20_000; i++)
        {
            if (i % 200 == 0) { Directory.CreateDirectory(site.Site.PathHere($"d{i / 200}")); server.Folder($"{Root}/d{i / 200}"); }
            string name = $"d{i / 200}/f{i}.txt";
            File.WriteAllText(site.Site.PathHere(name), "text " + i);
            server.Put($"{Root}/{name}", "text " + i);
        }
        var sent = new List<Sent>();
        var theirs = site.Work().Look(_ => { });
        foreach (var f in theirs.Files) sent.Add(new Sent { PathHere = f.Key, PathThere = f.Value.Path, Size = f.Value.There.Size, Time = File.GetLastWriteTimeUtc(site.Site.PathHere(f.Key)), Sum = "x", There = f.Value.There, At = DateTime.UtcNow });
        site.Books.Remember(sent);
        site.Write("d5/f1000.txt", "changed");
        var watch = System.Diagnostics.Stopwatch.StartNew();
        Same("d5/f1000.txt Changed", site.Shown());
        Console.WriteLine($"  20 000 files looked at in {watch.ElapsedMilliseconds} ms");
    }

    public static void WhatIsNeverSent()
    {
        foreach (string path in new[] { ".git", ".env", ".ENV.local", "id_rsa", "id_rsa.pub", "x/server.key", "a/Thumbs.db", "b/~lock~", "c/.mg-0011223344556677.part", "node_modules" }) Same(true, Skip.Usual.Has(path), path);
        foreach (string path in new[] { ".htaccess", ".well-known", "vendor", "environment.html", "keys.html", "git", "part.html" }) Same(false, Skip.Usual.Has(path), path);
        var own = new Skip(new[] { "/stats", "*.log", "docs/old/", " ", "a?.txt" });
        Same("/stats *.log /docs/old a?.txt", string.Join(" ", own.Rules));
        Same(true, own.Has("stats")); Same(false, own.Has("x/stats")); Same(true, own.Has("x/y.LOG")); Same(true, own.Has("docs/old")); Same(false, own.Has("x/docs/old")); Same(true, own.Has("ab.txt")); Same(false, own.Has("abc.txt"));
        Same(true, own.HasWithin("docs/old/x/y.html"));
        Same(true, Skip.HoldsPasswords("a/.env.production"));
    }

    public static void AWebsiteIsDescribedInOneLine()
    {
        var site = Website.Of("Mój \"blog\"", @"C:\Strony\blog\", "sftp://jan@example.org:2222", "/home/jan/www/").With(address: "https://example.org", atOnce: true, isDirect: true, isSaved: true, skip: new Skip(new[] { "*.log", "a \\ b" }));
        var again = Website.FromLine(site.Write())!;
        Same(site.Write(), again.Write());
        Same(true, site.Equals(again));
        Same("posts/a.html", site.InsideHere(@"c:\strony\BLOG\posts\a.html"));
        Same(null, site.InsideHere(@"C:\Strony\blog2"));
        Same("", site.InsideThere("sftp://jan@example.org:2222/home/jan/www"));
        Same("posts", site.InsideThere("sftp://jan@example.org:2222/home/jan/www/posts"));
        Same(null, site.InsideThere("sftp://jan@example.org:2222/home/jan/www2"));
        Same(null, site.InsideThere("sftp://jan@example.org/home/jan/www"));
        Same("https://example.org/posts/a%20b.html", site.PageOf("posts/a b.html"));
        Same("https://example.org/posts/", site.PageOf("posts/index.php"));
        Same("https://example.org/", site.PageOf("img/a.png"));
        Same("https://example.org", Website.AddressIn(" example.org "));
        Same(null, Website.AddressIn("javascript:alert(1)"));
        Same(null, Website.AddressIn("file:///C:/x"));
        Same(Website.Unsaved("a", @"C:\x", "ftp://h", "/w").Id, Website.Unsaved("b", @"c:\X\", "ftp://h", "/w/").Id);
    }
}
