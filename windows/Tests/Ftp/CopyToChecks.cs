using MarGibFiles.Comfort;
using MarGibFiles.Models;
using MarGibFiles.Services;
using Answer = MarGibFiles.Services.DialogsService.ConflictResolution;

namespace MarGibFiles.Tests;

/// <summary>Copying with new names, a pattern and an answer for each file, on a disk and with a server.</summary>
internal static partial class Program
{
    private static int _trip;

    /// <summary>A folder "from" with pictures, texts, a folder "sea" and an empty one, and a folder "to".</summary>
    private static (string From, string To) Trip()
    {
        string root = Path.Combine(Folder, "trip" + ++_trip), from = Path.Combine(root, "from"), to = Path.Combine(root, "to");
        Directory.CreateDirectory(Path.Combine(from, "sea", "day"));
        Directory.CreateDirectory(Path.Combine(from, "sea", "empty"));
        Directory.CreateDirectory(to);
        foreach (string name in new[] { "a.jpg", "b.txt", @"sea\c.jpg", @"sea\day\d.jpg", @"sea\day\e.txt" }) File.WriteAllText(Path.Combine(from, name), "new " + Path.GetFileName(name));
        return (from, to);
    }

    /// <summary>All that is in a folder, files with their text.</summary>
    private static string All(string folder) => string.Join(" ", Directory.GetFileSystemEntries(folder, "*", SearchOption.AllDirectories).Select(p => (Path: p, Name: p.Substring(folder.Length + 1).Replace('\\', '/'))).OrderBy(p => p.Name, StringComparer.Ordinal).Select(p => p.Name + (File.Exists(p.Path) ? "=" + File.ReadAllText(p.Path).Replace(' ', '-') : "/")));

    private static TransferJob Bring(string from, string to, bool isMove, Func<List<Conflict>, Answer> ask, CopyWish? wish = null, params string[] names)
    {
        TransferJob? job = null;
        var sources = names.Select((n, i) => new TransferService.Source(Path.Combine(from, n), Path.Combine(to, wish?.Names?[i] ?? n), Directory.Exists(Path.Combine(from, n)))).ToList();
        TransferService.RunAsync(sources, to, isMove, j => job = j, () => { }, ask, wish).Wait();
        return job!;
    }

    private static Answer Nobody(List<Conflict> list) => throw new IOException("asked about " + list[0].Name);

    private static void Undo()
    {
        var (_, _, failed, message) = HistoryService.UndoAsync().Result;
        if (failed > 0) throw new Exception(message);
    }

    public static void APatternAndNewNamesOnADisk()
    {
        var (from, to) = Trip();
        var wish = new CopyWish { Names = new[] { "one.jpg", "coast" }, Only = new Pattern("*.jpg") };
        var job = Bring(from, Path.Combine(to, "x", "y"), false, Nobody, wish, "a.jpg", "sea");
        Same("", string.Join(" ", job.Errors), "errors");
        Same("x/ x/y/ x/y/coast/ x/y/coast/c.jpg=new-c.jpg x/y/coast/day/ x/y/coast/day/d.jpg=new-d.jpg x/y/one.jpg=new-a.jpg", All(to), "copied");
        Undo();
        Same("", All(to), "undone");
        Bring(from, to, true, Nobody, new CopyWish { Only = new Pattern("*.jpg") }, "a.jpg", "sea");
        Same("a.jpg=new-a.jpg sea/ sea/c.jpg=new-c.jpg sea/day/ sea/day/d.jpg=new-d.jpg", All(to), "moved");
        Same("b.txt=new-b.txt sea/ sea/day/ sea/day/e.txt=new-e.txt sea/empty/", All(from), "what stays");
    }

    public static void EachFileHasItsOwnAnswer()
    {
        var (from, to) = Trip();
        Directory.CreateDirectory(Path.Combine(to, "sea"));
        foreach (string name in new[] { "a.jpg", "b.txt", @"sea\c.jpg", @"sea\day" }) File.WriteAllText(Path.Combine(to, name), "old");
        string before = All(to);
        TransferJob Do(bool isMove, Answer mixed) => Bring(from, to, isMove, list =>
        {
            Same("a.jpg b.txt sea\\c.jpg sea\\day", string.Join(" ", list.Select(c => c.Name).OrderBy(n => n, StringComparer.Ordinal)), "asked about");
            foreach (var c in list)
            {
                Same((c.Name == @"sea\day").ToString(), c.IsMixed.ToString(), c.Name + " is a file and a folder");
                c.Choice = c.Name switch { "a.jpg" => Answer.Replace, "b.txt" => Answer.Skip, @"sea\day" => mixed, _ => Answer.KeepBoth };
            }
            return Answer.Each;
        }, null, "a.jpg", "b.txt", "sea");
        // A folder never takes the place of a file, whatever is answered
        Same("", string.Join(" ", Do(false, Answer.Replace).Errors), "errors");
        string after = All(to);
        Same("a.jpg=new-a.jpg b.txt=old sea/ sea/c (1).jpg=new-c.jpg sea/c.jpg=old sea/day=old sea/day (1)/ sea/day (1)/d.jpg=new-d.jpg sea/day (1)/e.txt=new-e.txt sea/empty/", after, "copied");
        Undo();
        Same(before, All(to), "undone");
        Same("0", HistoryService.RedoAsync().Result is var r ? r.Failed + (r.Failed > 0 ? r.Message : "") : "", "not done again");
        Same(after, All(to), "done again");
        Undo();
        Do(true, Answer.Skip);
        Same("a.jpg=new-a.jpg b.txt=old sea/ sea/c (1).jpg=new-c.jpg sea/c.jpg=old sea/day=old sea/empty/", All(to), "moved");
        Same("b.txt=new-b.txt sea/ sea/day/ sea/day/d.jpg=new-d.jpg sea/day/e.txt=new-e.txt sea/empty/", All(from), "what stays");
        Undo();
        Same(before, All(to), "undone again");
    }

    public static void ReplacingOlderFilesLeavesThoseOfTheSameDate()
    {
        var (from, to) = Trip();
        var now = DateTime.Now;
        foreach (var (name, seconds) in new[] { ("a.jpg", -1), ("b.txt", -60) })
        {
            File.WriteAllText(Path.Combine(to, name), "old");
            File.SetLastWriteTime(Path.Combine(from, name), now);
            File.SetLastWriteTime(Path.Combine(to, name), now.AddSeconds(seconds));
        }
        Bring(from, to, false, _ => Answer.ReplaceOlder, null, "a.jpg", "b.txt");
        Same("a.jpg=old b.txt=new-b.txt", All(to), "copied");
        Undo();
        Same("a.jpg=old b.txt=old", All(to), "undone");
    }

    public static void APatternAndNewNamesOnAServer()
    {
        var (from, to) = Trip();
        using var server = new FtpServer();
        var there = new Server(new RemoteSite { Protocol = "FTP", Host = "127.0.0.1", Port = server.Port, Username = "u", PassiveMode = true }, "p");
        TransferJob Run(Server? a, Server? b, List<FileEntryItem> items, string target, bool isMove, CopyWish wish)
        {
            var job = new TransferJob { Title = "x" };
            ServerCopy.RunAsync(job, a, b, items, target, isMove, (_, _) => Answer.Cancel, _ => false, wish).Wait();
            Same("", string.Join(" ", job.Errors), "errors");
            return job;
        }
        var wish = new CopyWish { Names = new[] { "one.jpg", "coast" }, Only = new Pattern("*.jpg") };
        Run(null, there, new() { Item(Path.Combine(from, "a.jpg")), Item(Path.Combine(from, "sea")) }, "/x/y", true, wish);
        Same("/x/y/coast/c.jpg /x/y/coast/day/d.jpg /x/y/one.jpg", string.Join(" ", server.Files.Keys.OrderBy(k => k, StringComparer.Ordinal)), "on the server");
        Same("b.txt=new-b.txt sea/ sea/day/ sea/day/e.txt=new-e.txt sea/empty/", All(from), "what stays");
        Run(there, null, new() { new FileEntryItem { Name = "coast", FullPath = "/x/y/coast", IsDirectory = true } }, Path.Combine(to, "new"), false, new CopyWish { Names = new[] { "back" }, Only = new Pattern("d*") });
        Same("new/ new/back/ new/back/day/ new/back/day/d.jpg=new-d.jpg", All(to), "from the server");
    }
}
