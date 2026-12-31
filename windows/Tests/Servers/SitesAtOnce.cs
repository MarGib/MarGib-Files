using System.Diagnostics;
using MarGibFiles.Servers;
using MarGibFiles.Websites;

namespace MarGibFiles.Tests;

/// <summary>Changes that go to the server by themselves, and everything at which the program has to stop and ask.</summary>
internal static partial class Program
{
    private sealed class LiveSite : IDisposable
    {
        public readonly SftpServer Server = NewSite();
        public readonly TestSite Site;
        public readonly WebHost Host;

        public LiveSite(Action<TestSite>? before = null)
        {
            Site = new TestSite(Server);
            foreach (string name in new[] { "index.html", "a.css", "b.js", "gone.html" }) Site.Write(name, "first " + name);
            before?.Invoke(Site);
            Site.SendAll();
            Host = Start();
        }

        public WebHost Start()
        {
            Site.Site = Site.Site.With(atOnce: true);
            var host = new WebHost(Site.Site, Site.Books, (_, _) => Speak(Server), f => f.Dispose());
            Until(() => host.Survey != null, "the first look");
            Thread.Sleep(150);
            return host;
        }

        public string? There(string path) => Server.Get(Root + "/" + path);
        public void Dispose() { Host.Dispose(); Site.Dispose(); }
    }

    private static void Until(Func<bool> isSo, string what, int seconds = 12)
    {
        for (var watch = Stopwatch.StartNew(); !isSo(); Thread.Sleep(15)) if (watch.Elapsed.TotalSeconds > seconds) throw new Exception("never: " + what);
    }

    /// <summary>Long enough for a file to go, if it would.</summary>
    private static void Wait() => Thread.Sleep(1800);

    public static void ASavedFileGoesAtOnce()
    {
        using var live = new LiveSite();
        var watch = Stopwatch.StartNew();
        live.Site.Write("index.html", "saved", 1);
        Until(() => live.There("index.html") == "saved", "the saved file");
        Console.WriteLine($"  on the server after {watch.ElapsedMilliseconds} ms");
        if (watch.ElapsedMilliseconds > 2000) throw new Exception("too slow");

        // As editors do it: another file takes its name. And a whole folder at a time
        live.Site.Write("index.html.tmp", "saved again", 2);
        File.Delete(live.Site.Site.PathHere("index.html"));
        File.Move(live.Site.Site.PathHere("index.html.tmp"), live.Site.Site.PathHere("index.html"));
        string aside = live.Site.Here + " aside";
        Directory.CreateDirectory(aside + "\\in");
        File.WriteAllText(aside + "\\in\\new.html", "new");
        Directory.Move(aside, live.Site.Site.PathHere("folder"));
        Until(() => live.There("index.html") == "saved again" && live.There("folder/in/new.html") == "new", "both ways");
        Same(null, live.There("index.html.tmp"));

        // Only touched, and deleted
        Until(() => live.Site.Books.History().Count >= 7, "the notes about them"); // a moment after the file is there
        int events = live.Site.Books.History().Count;
        File.SetLastWriteTime(live.Site.Site.PathHere("a.css"), DateTime.Now);
        File.Delete(live.Site.Site.PathHere("gone.html"));
        Wait();
        Same(events, live.Site.Books.History().Count, "what went without need");
        Same("first gone.html", live.There("gone.html"), "nothing is deleted by itself");
        Same("gone.html DeletedHere", string.Join(", ", live.Host.Survey!.Rows.Select(r => $"{r.Key} {r.State}")));
        Same(true, live.Site.Books.History().All(e => e.How != SentHow.AtOnce || e.Path != "gone.html"));
    }

    public static void ManySavesArriveWhole()
    {
        using var live = new LiveSite(site => { for (int i = 0; i < 100; i++) site.Write($"m/{i}.html", "0"); });
        var random = new Random(5);
        var last = new Dictionary<int, string>();
        for (int i = 0; i < 1000; i++)
        {
            int file = random.Next(100);
            string text = last[file] = $"{i} " + new string('x', random.Next(3000));
            for (int attempt = 0; ; attempt++) try { File.WriteAllText(live.Site.Site.PathHere($"m/{file}.html"), text); break; } catch (IOException) when (attempt < 50) { Thread.Sleep(5); }
            Thread.Sleep(12);
        }
        // So many files in two seconds look like the work of a program
        Until(() => live.Host.Pause == WebPause.ManyFiles || live.Host.Waiting == 0, "an end", 30);
        if (live.Host.Pause != WebPause.None) live.Host.Resume(true);
        Until(() => last.All(l => live.There($"m/{l.Key}.html") == l.Value), "all of them", 30);
        Same(false, live.Server.Names.Contains(".part"));
    }

    /// <summary>A file that waits for its turn in a group may be saved again meanwhile. Nobody may ever see a half of it on the server.</summary>
    public static void OnlyWholeVersionsAreSeen()
    {
        using var live = new LiveSite();
        live.Server.Delay = 40; // a slow line, so the last ones wait long
        const int files = 8, parts = 4;
        bool isEnd = false;
        var halves = new System.Collections.Concurrent.ConcurrentBag<string>();
        var looks = new Thread(() =>
        {
            for (; !Volatile.Read(ref isEnd); Thread.Sleep(3))
                for (int i = 0; i < files; i++)
                    if (live.There($"h{i}.html") is { } text && !text.EndsWith("end", StringComparison.Ordinal)) halves.Add($"h{i}: {text.Length}");
        });
        looks.Start();
        try
        {
            // Every file has its own beginning, so that some are quiet while others are being saved
            Task.WaitAll(Enumerable.Range(0, files).Select(i => Task.Factory.StartNew(() =>
            {
                Thread.Sleep(i * 130);
                for (int version = 0; version < 3; version++)
                {
                    string path = live.Site.Site.PathHere($"h{i}.html");
                    for (int p = 0; p < parts; p++)
                    {
                        string piece = $"v{version} part {p} " + (p == parts - 1 ? "end" : "");
                        for (int n = 0; ; n++)
                            try { if (p == 0) File.WriteAllText(path, piece); else File.AppendAllText(path, piece); break; }
                            catch (IOException) when (n < 50) { Thread.Sleep(5); }
                        if (p < parts - 1) Thread.Sleep(350);
                    }
                    Thread.Sleep(700 + i * 60);
                }
            }, TaskCreationOptions.LongRunning)).ToArray());
            Until(() => Enumerable.Range(0, files).All(i => live.There($"h{i}.html") is { } t && t.StartsWith("v2") && t.EndsWith("end")), "the last versions", 30);
        }
        finally { Volatile.Write(ref isEnd, true); looks.Join(); }
        Same("", string.Join(", ", halves.Distinct()), "halves that were seen");
    }

    public static void ManyFilesAtATimeWait()
    {
        using var live = new LiveSite();
        for (int i = 0; i < 25; i++) live.Site.Write($"p{i}.html", "x");
        Until(() => live.Host.Pause == WebPause.ManyFiles, "a pause");
        Until(() => live.Host.Survey!.ToSend == 25, "all of them counted");
        Same(null, live.There("p3.html"));
        live.Host.Resume(false);
        Wait();
        Same(null, live.There("p3.html"), "only counted");
        live.Site.Write("p3.html", "saved now", 3);
        Until(() => live.There("p3.html") == "saved now", "a file saved afterwards");
        Same(null, live.There("p4.html"));
    }

    /// <summary>Not one of them may go before the others are counted, however the news about them is spread.</summary>
    public static void ManyFilesInANewFolderWaitTogether()
    {
        using var live = new LiveSite();
        for (int round = 0; round < 12; round++)
        {
            string folder = "new" + round, here = Path.Combine(live.Site.Here, folder);
            Directory.CreateDirectory(here);
            for (int i = 0; i < 25; i++)
            {
                File.WriteAllText(Path.Combine(here, $"p{i}.html"), "x");
                if (round % 6 > 0) Thread.Sleep(round % 6);
            }
            Until(() => live.Host.Pause == WebPause.ManyFiles, "a pause in round " + round);
            Wait();
            Same("", string.Join(" ", Enumerable.Range(0, 25).Where(i => live.There($"{folder}/p{i}.html") != null)), "on the server in round " + round);
            live.Host.Resume(false);
            Thread.Sleep(300);
        }
    }

    /// <summary>Windows tells only about the folder, not about the files in it.</summary>
    public static void AMovedFolderWithManyFilesWaits()
    {
        using var live = new LiveSite();
        string outside = live.Site.Here + "-outside";
        Directory.CreateDirectory(outside);
        for (int i = 0; i < 25; i++) File.WriteAllText(Path.Combine(outside, $"p{i}.html"), "x");
        Directory.Move(outside, Path.Combine(live.Site.Here, "moved"));
        Until(() => live.Host.Pause == WebPause.ManyFiles || live.There("moved/p24.html") != null, "a pause or a file");
        Wait();
        Same("", string.Join(" ", Enumerable.Range(0, 25).Where(i => live.There($"moved/p{i}.html") != null)), "on the server");
        live.Host.Resume(true);
        Until(() => Enumerable.Range(0, 25).All(i => live.There($"moved/p{i}.html") != null), "all of them after the consent");
    }

    public static void GitChangesWait()
    {
        using var live = new LiveSite(site =>
        {
            foreach (string folder in new[] { "objects", "refs/heads", "logs/refs" }) Directory.CreateDirectory(site.Here + "/.git/" + folder);
            File.WriteAllText(site.Here + "/.git/HEAD", "ref: refs/heads/main\n");
        });
        string git = live.Site.Here + "/.git/";
        File.WriteAllText(git + "index.lock", "");
        live.Site.Write("index.html", "of another branch", 1);
        Wait();
        Same("first index.html", live.There("index.html"), "while Git works");
        File.WriteAllText(git + "HEAD", "ref: refs/heads/redesign\n");
        File.Delete(git + "index.lock");
        Until(() => live.Host.Pause == WebPause.Branch, "a pause after another branch");
        Same(("main", "redesign", 1), live.Host.PauseAbout);
        live.Host.Resume(true);
        Until(() => live.There("index.html") == "of another branch", "after the consent");

        File.WriteAllText(git + "logs/refs/stash", "one\n");
        live.Site.Write("index.html", "stashed", 2);
        Until(() => live.Host.Pause == WebPause.Stash, "a pause after a stash");
        live.Host.Resume(false);
        File.WriteAllText(git + "MERGE_HEAD", "x");
        live.Site.Write("a.css", "merged", 3);
        Until(() => live.Host.Pause == WebPause.Unfinished, "a pause in a merge");
        Same("of another branch", live.There("index.html"));
    }

    public static void OneFileWaitsAndTheOthersGo()
    {
        using var live = new LiveSite();
        live.Site.Write("index.html", "a\n<<<<<<< HEAD\nb", 1);
        live.Site.Write("a.css", "", 1);
        live.Site.Write("b.js", "fine", 1);
        Until(() => live.There("b.js") == "fine" && live.Host.Held.Count == 2, "the good one");
        Same("a.css Emptied, index.html Conflict", string.Join(", ", live.Host.Held.OrderBy(h => h.Key, StringComparer.Ordinal).Select(h => $"{h.Key} {h.Value}")));
        live.Site.Write("index.html", "solved", 2);
        Until(() => live.There("index.html") == "solved", "after it was solved");

        // Somebody else has changed it on the server
        live.Server.Put(Root + "/b.js", "somebody else").Time = 1_800_000_000;
        live.Site.Write("b.js", "mine", 4);
        Until(() => live.Host.Survey!.Rows.Exists(r => r.Key == "b.js" && r.State == WebState.Both), "a conflict");
        Same("somebody else", live.There("b.js"));

        // An earlier version was put back, and stays until the file is saved again
        var past = live.Site.Books.History().First(e => e.Path == "index.html" && e.Before != null);
        var row = new WebRow { Key = "index.html", PathHere = "index.html", PathThere = "index.html", There = live.Site.Books.Theirs!.Files["index.html"].There };
        live.Host.Run(new List<WebTask> { new(WebDeed.PutBack, row) { Sum = past.Before } }, _ => { }, default);
        Wait();
        Same("first index.html", live.There("index.html"), "the earlier version");
        live.Site.Write("index.html", "again", 6);
        Until(() => live.There("index.html") == "again", "saved after that");
    }

    public static void AFileInTheHandsOfAnotherProgramWaits()
    {
        using var live = new LiveSite();
        using (var file = new FileStream(live.Site.Site.PathHere("index.html"), FileMode.Create, FileAccess.Write, FileShare.Read))
        {
            file.Write(new byte[] { 65, 66 }, 0, 2);
            file.Flush(true);
            Wait();
            Same("first index.html", live.There("index.html"));
            file.WriteByte(67);
        }
        Until(() => live.There("index.html") == "ABC", "the whole file");
    }

    public static void ChangesMadeWithoutTheProgramAreCounted()
    {
        using var live = new LiveSite();
        live.Host.Dispose();
        Thread.Sleep(200);
        live.Site.Write("index.html", "in the meantime", 1);
        using var again = live.Start();
        Wait();
        Same("first index.html", live.There("index.html"));
        Same(1, again.Survey!.ToSend);
        Same(0, again.Waiting);
        live.Site.Write("a.css", "now", 1);
        Until(() => live.There("a.css") == "now", "a new change");
        Same("first index.html", live.There("index.html"));
    }

    public static void AFolderThatGoesAwayDeletesNothing()
    {
        using var live = new LiveSite();
        string away = live.Site.Here + " away";
        Directory.Move(live.Site.Here, away);
        live.Host.Kick();
        Until(() => live.Host.FolderProblem != null, "its absence");
        Directory.CreateDirectory(live.Site.Here);
        live.Host.Kick();
        Wait();
        Directory.Delete(live.Site.Here);
        Directory.Move(away, live.Site.Here);
        Until(() => live.Host.FolderProblem == null, "its return", 15);
        live.Site.Write("index.html", "back", 1);
        Until(() => live.There("index.html") == "back", "a change after that");
        Same("first gone.html", live.There("gone.html"));
    }

    /// <summary>A tool that makes the website anew deletes its folder or puts another one in its place.</summary>
    public static void AFolderMadeAnewIsWatched()
    {
        using var live = new LiveSite();
        Directory.Delete(live.Site.Here, true);
        Directory.CreateDirectory(live.Site.Here);
        Wait();
        live.Site.Write("index.html", "made anew", 1);
        Until(() => live.There("index.html") == "made anew", "a change in the new folder", 15);
        // While the program or a virus scanner reads in it, Windows does not let a folder get another name. That may only last a moment
        for (int n = 0; ; n++)
            try { Directory.Move(live.Site.Here, live.Site.Here + " old"); break; }
            catch (IOException) when (n < 20) { Thread.Sleep(100); }
        Directory.CreateDirectory(live.Site.Here);
        live.Site.Write("index.html", "another folder", 2);
        Until(() => live.There("index.html") == "another folder", "a change in the other folder", 50);
        Same("first gone.html", live.There("gone.html"));
    }

    public static void ALostServerComesBack()
    {
        using var live = new LiveSite();
        int lost = 0;
        live.Host.Changed += () => { if (live.Host.IsLost) lost++; };
        for (int i = 1; i < 12; i++)
        {
            live.Server.BreaksIn = i;
            live.Site.Write("index.html", "number " + i, i);
            Until(() => live.There("index.html") == "number " + i, "number " + i);
            Until(() => live.Host.Survey!.ToSend == 0 && live.Host.Sending == 0, "rest");
        }
        if (lost == 0) throw new Exception("nobody was told");
    }

    /// <summary>The settings change while files go and are deleted, and while a question is open.</summary>
    public static void NewSettingsDisturbNothing()
    {
        using var live = new LiveSite(site => { for (int i = 0; i < 60; i++) site.Write($"d/{i}.html", "x"); });
        for (int i = 0; i < 60; i++) File.Delete(live.Site.Site.PathHere($"d/{i}.html"));
        live.Host.Kick();
        Until(() => live.Host.Survey!.Rows.Count(r => r.State == WebState.DeletedHere) == 60, "all deleted ones");
        var tasks = live.Host.Survey!.Rows.Select(r => new WebTask(WebDeed.DeleteThere, r)).ToList();
        live.Server.Delay = 2;
        var run = Task.Run(() => live.Host.Run(tasks, _ => { }, default));
        for (int i = 0; !run.IsCompleted; i++)
        {
            live.Host.Site = live.Host.Site.With(name: "n" + i, skip: i % 2 == 0 ? new Skip(new[] { "d" }) : Skip.Usual, atOnce: i % 3 == 0);
            Thread.Sleep(3);
        }
        run.Wait();
        Fine(tasks);
        Same(null, live.There("d/7.html"));
        live.Host.Site = live.Host.Site.With(skip: Skip.Usual, atOnce: true);
        Until(() => live.Host.Survey!.Rows.Count == 0, "peace");
    }
}
