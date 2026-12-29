using System.Text;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;
using Answer = MarGibFiles.Services.DialogsService.ConflictResolution;

namespace MarGibFiles.Tests;

/// <summary>Copying and moving with servers, also when the connection breaks at the worst moment.</summary>
internal static partial class Program
{
    private static Server Open(SftpServer files) => new(new RemoteSite { Protocol = "SFTP", Host = "test", Port = 22 }, null, _ => Speak(files));

    private static TransferJob Copy(Server? from, Server? to, string target, bool isMove, Answer answer, params string[] paths) => Copy(from, to, target, isMove, answer, null, false, paths);

    private static TransferJob Copy(Server? from, Server? to, string target, bool isMove, Answer answer, TransferJob? job, bool mayWriteStraight, params string[] paths)
    {
        job ??= new TransferJob { Title = "x" };
        var items = paths.Select(p =>
        {
            if (from == null) return new FileEntryItem { Name = Path.GetFileName(p), FullPath = p, IsDirectory = Directory.Exists(p) };
            var e = from.Do(f => f.Look(p)) ?? throw new Exception(p + " is missing");
            return new FileEntryItem { Name = e.Name, FullPath = p, IsDirectory = e.IsFolder, SizeBytes = e.Size, Modified = e.Modified, Handle = e };
        }).ToList();
        ServerCopy.RunAsync(job, from, to, items, target, isMove, (_, _) => answer, _ => mayWriteStraight).Wait();
        return job;
    }

    private static string Good(TransferJob job, string what = "") { Same("", string.Join(" | ", job.Errors), what + " errors"); Same(true, job.IsDone, "done"); return ""; }

    private static string Here(string name)
    {
        string folder = Path.Combine(Folder, name + " " + Guid.NewGuid().ToString("N").Substring(0, 6));
        Directory.CreateDirectory(folder);
        return folder;
    }

    private static string File1(string folder, string name, string text)
    {
        string path = Path.Combine(folder, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        File.SetLastWriteTime(path, new DateTime(2024, 5, 6, 7, 8, 9));
        return path;
    }

    public static void AFolderGoesThereAndBack()
    {
        var files = new SftpServer();
        var server = Open(files);
        string from = Here("tree"), tree = Path.Combine(from, "zdjęcia 日本");
        for (int i = 0; i < 40; i++) File1(tree, $"a\\b{i % 5}\\plik ł{i}.txt", "text " + i);
        File1(tree, "empty.txt", "");
        Directory.CreateDirectory(Path.Combine(tree, "nothing in it"));
        Good(Copy(null, server, "/", false, Answer.Cancel, tree));
        Same("text 7", files.Get("/zdjęcia 日本/a/b2/plik ł7.txt"), "a file");
        Same(false, files.Names.Contains(".part"), "parts");
        var one = server.Do(f => f.Look("/zdjęcia 日本/a/b2/plik ł7.txt"))!;
        Same(Convert.ToInt32("644", 8), one.Rights, "rights");
        Same(new DateTime(2024, 5, 6, 7, 8, 9), one.Modified, "time");

        string back = Here("back");
        Good(Copy(server, null, back, false, Answer.Cancel, "/zdjęcia 日本"));
        string Tree(string at) => string.Join("\n", Directory.GetFileSystemEntries(at, "*", SearchOption.AllDirectories).OrderBy(x => x, StringComparer.Ordinal).Select(x => x.Substring(at.Length) + (File.Exists(x) ? "=" + File.ReadAllText(x) + File.GetLastWriteTime(x) : "")));
        Same(Tree(from), Tree(back), "both trees");
        Same(0, files.OpenHandles, "open files");
    }

    public static void WhatIsAlreadyThere()
    {
        foreach (bool isUp in new[] { true, false })
            foreach (var (answer, expected) in new[] { (Answer.Replace, "a.txt=new"), (Answer.KeepBoth, "a (1).txt=new a.txt=old"), (Answer.Skip, "a.txt=old"), (Answer.ReplaceOlder, "a.txt=old"), (Answer.Cancel, "a.txt=old") })
            {
                var files = new SftpServer();
                var server = Open(files);
                string here = Here("there");
                files.Put("/a.txt", isUp ? "old" : "new", 0x1ED).Time = isUp ? 1_800_000_000u : 1_000_000_000u; // the arriving one is always older
                string path = File1(here, "a.txt", isUp ? "new" : "old");
                var job = isUp ? Copy(null, server, "/", false, answer, path) : Copy(server, null, here, false, answer, "/a.txt");
                Same(0, job.Errors.Count, "errors");
                Same(expected, isUp ? string.Join(" ", files.Names.Replace(".txt /", ".txt|/").Split('|').Select(n => n.Trim('/') + "=" + files.Get(n))) : string.Join(" ", Directory.GetFiles(here).OrderBy(x => x, StringComparer.Ordinal).Select(x => Path.GetFileName(x) + "=" + File.ReadAllText(x))), $"{answer}, up {isUp}");
                if (isUp && answer == Answer.Replace) Same(0x1ED, server.Do(f => f.Look("/a.txt"))!.Rights, "the rights of the old one");
            }
    }

    public static void MovingFromAServer()
    {
        var files = new SftpServer();
        files.Folder("/box"); files.Folder("/box/in"); files.Put("/box/in/a.txt", "a"); files.Put("/box/b.txt", "b"); files.Folder("/other"); files.Put("/other/precious.txt", "p");
        var server = Open(files);
        string here = Here("moved");
        Good(Copy(server, null, here, true, Answer.Cancel, "/box"));
        Same("/other /other/precious.txt", files.Names, "on the server");
        Same("a b", File.ReadAllText(Path.Combine(here, "box", "in", "a.txt")) + " " + File.ReadAllText(Path.Combine(here, "box", "b.txt")), "here");

        // A link to a folder is not entered, and then its folder stays
        files.Folder("/box"); files.Put("/box/b.txt", "b"); files.Link("/box/way", "/other");
        var job = Copy(server, null, Here("moved"), true, Answer.Cancel, "/box");
        Same(1, job.Errors.Count, string.Join(" ", job.Errors));
        Same("/box /box/way /other /other/precious.txt", files.Names, "after a link");
    }

    public static void MovingToAServer()
    {
        var files = new SftpServer();
        var server = Open(files);
        string here = Here("margib-check"), path = File1(here, "margib-check.txt", "x");
        Good(Copy(null, server, "/", true, Answer.Cancel, path));
        Same("x", files.Get("/margib-check.txt"));
        Same(false, File.Exists(path), "still here");
        RecycleBin.Restore(path); // the file was only in the Recycle Bin, and nothing of this check stays there
        Same("x", File.ReadAllText(path));
        // What did not arrive stays
        files.Room = 0;
        if (Copy(null, server, "/", true, Answer.KeepBoth, path).Errors.Count == 0) throw new Exception("no error was told");
        Same("x", File.ReadAllText(path));
        Same("/margib-check.txt", files.Names, "on the server");
    }

    public static void InsideOfOneServer()
    {
        foreach (bool canCopy in new[] { true, false })
        {
            var files = new SftpServer();
            if (!canCopy) files.Extensions.Remove("copy-data");
            var server = Open(files);
            files.Folder("/a"); files.Folder("/a/in"); files.Put("/a/in/x.txt", "x"); files.Folder("/b");
            Good(Copy(server, server, "/b", false, Answer.Cancel, "/a"));
            Same("/a /a/in /a/in/x.txt /b /b/a /b/a/in /b/a/in/x.txt", files.Names, "copied");
            Same("x", files.Get("/b/a/in/x.txt"));
            // The same place again is a second copy
            Good(Copy(server, server, "/a/in", false, Answer.Cancel, "/a/in/x.txt"));
            Same("x", files.Get("/a/in/x (1).txt"), "beside");
            files.Files.Remove("/a/in/x (1).txt");
            // Moved into a folder that is there, with another file in it
            files.Put("/b/a/in/y.txt", "y"); files.Files.Remove("/b/a/in/x.txt");
            Good(Copy(server, server, "/b", true, Answer.Cancel, "/a"));
            Same("/b /b/a /b/a/in /b/a/in/x.txt /b/a/in/y.txt", files.Names, "merged");
            Good(Copy(server, server, "/", true, Answer.Cancel, "/b/a"));
            Same("/a /a/in /a/in/x.txt /a/in/y.txt /b", files.Names, "moved as one");
            if (Copy(server, server, "/a/in", true, Answer.Cancel, "/a").Errors.Count == 0) throw new Exception("a folder went into itself");
            Same("/a /a/in /a/in/x.txt /a/in/y.txt /b", files.Names, "after that");
        }
    }

    public static void FromOneServerToAnother()
    {
        SftpServer one = new() { FreeBlocks = 1 << 20 }, two = new() { FreeBlocks = 1 << 20 };
        Server from = Open(one), to = Open(two);
        string big = new string('b', 7_000_000);
        one.Folder("/a"); one.Put("/a/big", big); one.Put("/a/small", "s");
        Good(Copy(from, to, "/", false, Answer.Cancel, "/a"));
        Same(true, two.Get("/a/big") == big, "the big one");
        two.Files.Clear(); two.Folder("/");
        one.BreaksIn = 30;
        two.BreaksIn = 20;
        Good(Copy(from, to, "/", true, Answer.Cancel, "/a"));
        Same(true, two.Get("/a/big") == big && two.Get("/a/small") == "s", "after two breaks");
        Same("/a /a/big /a/small", two.Names, "there");
        Same("", one.Names, "left");
    }

    /// <summary>At every step in turn. The last request before the break was done by the server, although no answer came.</summary>
    public static void ABreakAtEveryStep()
    {
        string here = Here("steps"), path = File1(here, "page.html", "the new page");
        for (int step = 1; step < 40; step++) // the very first request belongs to connecting
        {
            var files = new SftpServer { BreaksIn = step };
            files.Put("/page.html", "the old page", 0x1ED);
            var server = Open(files);
            Good(Copy(null, server, "/", false, Answer.Replace, path), "sending, step " + step);
            Same("the new page", files.Get("/page.html"), "sent, step " + step);
            Same("/page.html", files.Names, "on the server, step " + step);
            Same(0x1ED | 0x8000u, files.Files["/page.html"].Mode, "rights, step " + step);

            files = new SftpServer();
            files.Folder("/from"); files.Put("/from/page.html", "the page"); files.Folder("/to");
            server = Open(files);
            server.Do(f => f.List("/"));
            files.BreaksIn = step;
            Good(Copy(server, server, "/to", true, Answer.Cancel, "/from/page.html"), "moving, step " + step);
            Same("/from /to /to/page.html", files.Names, "moved, step " + step);

            string back = Here("back");
            files.BreaksIn = step;
            Good(Copy(server, null, back, true, Answer.Cancel, "/to"), "bringing, step " + step);
            Same("the page", File.ReadAllText(Path.Combine(back, "to", "page.html")), "came, step " + step);
            Same("/from", files.Names, "left, step " + step);
        }
    }

    public static void ALargeFileGoesOn()
    {
        string here = Here("large"), text = string.Concat(Enumerable.Range(0, 3_000_000).Select(i => i.ToString("0000000"))), path = File1(here, "large.txt", text);
        var files = new SftpServer { FreeBlocks = 1 << 20, BreaksIn = 60 };
        var server = Open(files);
        Good(Copy(null, server, "/", false, Answer.Cancel, path));
        Same(true, files.Get("/large.txt") == text, "sent whole");
        Same("/large.txt", files.Names);
        string back = Here("large back");
        server.Do(f => f.List("/"));
        files.BreaksIn = 60;
        Good(Copy(server, null, back, false, Answer.Cancel, "/large.txt"));
        Same(true, File.ReadAllText(Path.Combine(back, "large.txt")) == text, "came whole");
        Same(1, Directory.GetFiles(back).Length, "files here");
    }

    public static void AServerThatCannotReplaceSafely()
    {
        var files = new SftpServer();
        files.Extensions.Remove("posix-rename@openssh.com");
        files.Put("/a.txt", "old");
        var server = Open(files);
        string path = File1(Here("straight"), "a.txt", "new");
        if (Copy(null, server, "/", false, Answer.Replace, path).Errors.Count == 0) throw new Exception("it was not told");
        Same("/a.txt old", files.Names + " " + files.Get("/a.txt"), "without consent");
        string kept = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "servers", "replaced");
        var before = Directory.Exists(kept) ? Directory.GetDirectories(kept) : Array.Empty<string>();
        Good(Copy(null, server, "/", false, Answer.Replace, null, true, path));
        Same("/a.txt new", files.Names + " " + files.Get("/a.txt"), "with consent");
        string mine = Directory.GetDirectories(kept).Except(before).Single();
        Same("old", File.ReadAllText(Path.Combine(mine, "a.txt")), "the old version");
        Directory.Delete(mine, true);
    }

    public static void ALinkIsWrittenThrough()
    {
        var files = new SftpServer();
        files.Folder("/real"); files.Put("/real/a.txt", "old", 0x1ED); files.Link("/a.txt", "real/a.txt");
        Good(Copy(null, Open(files), "/", false, Answer.Replace, File1(Here("link"), "a.txt", "new")));
        Same("new", files.Get("/real/a.txt"));
        Same("real/a.txt", files.Files["/a.txt"].Target, "the link");
    }

    public static void AServerThatStaysAwayPausesTheCopy()
    {
        var files = new SftpServer();
        bool isAway = true;
        int connections = 0;
        var server = new Server(new RemoteSite { Protocol = "SFTP", Host = "test" }, null, _ => isAway && ++connections > 2 ? throw new ServerException(ServerTrouble.NoAnswer) : Speak(files));
        string path = File1(Here("away"), "a.txt", "x");
        var job = new TransferJob { Title = "x" };
        server.Do(f => f.List("/"));
        files.BreaksIn = 6;
        // The first connection of the copy stands, and then nothing answers
        var copy = Task.Run(() => Copy(null, server, "/", false, Answer.Cancel, job, false, path));
        SpinWait.SpinUntil(() => job.IsPaused || copy.IsCompleted, 10_000);
        Same(true, job.IsPaused, "paused: " + job.DetailText);
        isAway = false;
        job.IsPaused = false;
        Good(copy.Result);
        Same("x", files.Get("/a.txt"));

        // Cancel while it waits
        var other = new TransferJob { Title = "x" };
        files.BreaksIn = int.MaxValue;
        var second = new Server(new RemoteSite { Protocol = "SFTP", Host = "test" }, null, _ => { if (files.BreaksIn == 5) throw new ServerException(ServerTrouble.NoAnswer); files.BreaksIn = 5; return Speak(files); });
        copy = Task.Run(() => Copy(null, second, "/", false, Answer.KeepBoth, other, false, path));
        SpinWait.SpinUntil(() => other.IsPaused || copy.IsCompleted, 10_000);
        other.Cts.Cancel();
        if (!copy.Wait(3000)) throw new Exception("Cancel waits");
    }

    // ── Files that are open here ──

    public static void ADraftGoesBack()
    {
        var files = new SftpServer();
        files.Folder("/real"); files.Put("/real/a?.txt", "first", 0x1ED); files.Link("/a.txt", "real/a?.txt");
        var place = new ServerPlace("sftp://test", Open(files));
        var draft = ServerDraft.Fetch(place, "/a.txt", (_, _) => { }, default);
        try
        {
            Same("first", File.ReadAllText(draft.File));
            Same("sftp://test/real/a?.txt", draft.Address);
            Same(false, draft.IsChanged, "changed at first");
            Same(draft, ServerDraft.Fetch(place, "/real/a?.txt", (_, _) => { }, default), "the same file is not fetched twice");
            for (int i = 0; i < 3; i++)
            {
                Thread.Sleep(30); // the clock of the disk has to go on
                File.WriteAllText(draft.File, "save " + i);
                Same(true, draft.IsChanged, "changed");
                // Another program keeps it open
                using (new FileStream(draft.File, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite)) draft.SendAsync(null!).Wait();
                Same("save " + i, files.Get("/real/a?.txt"));
                Same(false, draft.IsChanged, "changed after sending");
            }
            Same("/a.txt /real /real/a?.txt", files.Names, "on the server");
            Same(0x1ED | 0x8000u, files.Files["/real/a?.txt"].Mode, "rights");

            // A newer one on the server comes, but own changes are never written over
            files.Put("/real/a?.txt", "by somebody else");
            var newer = ServerDraft.Fetch(place, "/a.txt", (_, _) => { }, default);
            Same("by somebody else", File.ReadAllText(newer.File));
            File.WriteAllText(newer.File, "mine");
            files.Put("/real/a?.txt", "again somebody else");
            Same("mine", File.ReadAllText(ServerDraft.Fetch(place, "/a.txt", (_, _) => { }, default).File));
            string file = newer.File;
            ServerDraft.CloseAll();
            Same("mine", File.ReadAllText(file), "what was not sent stays");
            Same(false, File.Exists(draft.File), "what was sent goes");

            // Every start finds it again until something is decided
            for (int start = 0; start < 2; start++)
            {
                bool isFound = false;
                foreach (var found in ServerDraft.Left())
                {
                    isFound |= found.File == file;
                    if (found.File == file && start == 1) ServerDraft.Discard(found.Folder, found.Note);
                    else found.Note.Dispose();
                }
                Same(true, isFound, "found at start " + start);
                Same(start == 0, File.Exists(file), "after start " + start);
            }
            Same(false, ServerDraft.Left().Count(l => { l.Note.Dispose(); return l.File == file; }) > 0, "discarded changes come again");
            Same(false, File.Exists(Path.GetDirectoryName(file) + ".txt"), "the note stays");
            Same("again somebody else", files.Get("/real/a?.txt"), "the file on the server");
        }
        finally { ServerDraft.CloseAll(); }
    }

    public static void ADraftIsNotSentToAServerThatIsAway()
    {
        var files = new SftpServer();
        files.Put("/a.txt", "old");
        bool isAway = false;
        var place = new ServerPlace("sftp://test", new Server(new RemoteSite { Protocol = "SFTP", Host = "test" }, null, _ => isAway ? throw new ServerException(ServerTrouble.NoAnswer) : Speak(files)));
        var draft = ServerDraft.Fetch(place, "/a.txt", (_, _) => { }, default);
        File.WriteAllText(draft.File, "new");
        isAway = true;
        files.BreaksIn = 0;
        try { draft.SendAsync(null!).Wait(); throw new Exception("nothing was told"); }
        catch (AggregateException ex) when (ex.InnerException is IOException) { }
        Same(true, draft.IsChanged, "still to be sent");
        isAway = false;
        draft.SendAsync(null!).Wait();
        Same("new", files.Get("/a.txt"));
        ServerDraft.CloseAll();
        Same(false, File.Exists(draft.File));
    }

    public static void ManySmallFilesToAFarServer()
    {
        var files = new SftpServer { Delay = 50 };
        string here = Here("many");
        for (int i = 0; i < 200; i++) File1(here, $"box\\{i}.txt", "x" + i);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        Good(Copy(null, Open(files), "/", false, Answer.Cancel, Path.Combine(here, "box")));
        Console.WriteLine($"200 small files at 50 ms: {watch.Elapsed.TotalSeconds:0.0} s");
    }
}
