using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>The same as with links of a disk, on a server that shows its links and on one that shows them as plain folders.</summary>
internal static partial class Program
{
    private static FtpServer LinkedServer(bool hidesLinks)
    {
        var server = new FtpServer { HidesLinks = hidesLinks };
        server.Put("/box/in/a.txt", "a");
        server.Put("/other/precious.txt", "p");
        server.Put("/other/deep/b.txt", "b");
        server.Put("/box/in/way", "", "lrwxrwxrwx", "../../other");
        server.Put("/way", "", "lrwxrwxrwx", "/other");
        foreach (string folder in new[] { "/to", "/box", "/box/in", "/other", "/other/deep" }) server.Folders.Add(folder);
        return server;
    }

    private static Server Reach(FtpServer server, string host = "127.0.0.1") => new(new RemoteSite { Protocol = "FTP", Host = host, Port = server.Port, Username = "u", PassiveMode = true }, "p");
    private static void Untouched(FtpServer server, string what) => Same("p b", server.Get("/other/precious.txt") + " " + server.Get("/other/deep/b.txt"), what + ", the other folder");

    private static List<string> Remove(FtpServer server, string path)
    {
        var there = Reach(server);
        int slash = path.LastIndexOf('/');
        var e = there.Do(f => f.List(path.Substring(0, slash + 1))).Find(x => x.Name == path.Substring(slash + 1))!;
        var errors = new List<string>();
        ServerPlace.Delete(there, new[] { (path, e is { IsFolder: true, IsLink: false }) }, new TransferJob { Title = "x" }, errors);
        return errors;
    }

    private static TransferJob MoveThere(FtpServer server, string path, string target, bool isInside, bool isMove = true)
    {
        var there = Reach(server);
        int slash = path.LastIndexOf('/');
        var e = there.Do(f => f.List(path.Substring(0, slash + 1))).Find(x => x.Name == path.Substring(slash + 1))!;
        var job = new TransferJob { Title = "x" };
        ServerCopy.RunAsync(job, there, isInside ? there : null, new[] { new FileEntryItem { Name = e.Name, FullPath = path, IsDirectory = e.IsFolder, SizeBytes = e.Size, Handle = e } }, target, isMove, (_, _) => DialogsService.ConflictResolution.Replace, _ => true).Wait();
        return job;
    }

    public static void DeletingOnAServerLeavesWhatALinkLeadsTo()
    {
        foreach (bool hides in new[] { false, true })
        {
            using var server = LinkedServer(hides);
            var errors = Remove(server, "/box").Concat(Remove(server, "/way")).ToList();
            Untouched(server, "hidden " + hides);
            Same(hides ? "2" : "0", errors.Count.ToString(), "errors: " + string.Join(" ", errors));
            Same((!hides).ToString(), (server.Get("/way") == null && server.Get("/box/in/way") == null).ToString(), "the links themselves are gone");
            Same(null, server.Get("/box/in/a.txt"), "the file in the folder");
        }
    }

    public static void MovingOnAServerLeavesWhatALinkLeadsTo()
    {
        foreach (bool hides in new[] { false, true })
            foreach (string path in new[] { "/box", "/way" })
            {
                string here = Path.Combine(Folder, "from" + ++_tree);
                Directory.CreateDirectory(here);
                using (var server = LinkedServer(hides)) { MoveThere(server, path, here, false); Untouched(server, path + " to a disk, hidden " + hides); }
                using (var server = LinkedServer(hides)) { server.Put("/to" + path + "/in/a.txt", "old"); MoveThere(server, path, "/to", true); Untouched(server, path + " into a folder that was there, hidden " + hides); }
            }
    }

    public static void AFileOnAServerIsNotMovedOntoItself()
    {
        foreach (bool hides in new[] { false, true })
            foreach (bool refuses in new[] { false, true })
                foreach (bool isMove in new[] { true, false })
                {
                    using var server = LinkedServer(hides);
                    server.RefusesReplacing = refuses;
                    MoveThere(server, "/other/precious.txt", "/way", true, isMove);
                    Untouched(server, $"through a link, move {isMove}, hidden {hides}");
                    MoveThere(server, "/way/precious.txt", "/other", true, isMove);
                    Untouched(server, $"out of a link, move {isMove}, hidden {hides}");
                    foreach (string host in new[] { "127.0.0.1", "localhost" })
                    {
                        var job = new TransferJob { Title = "x" };
                        var item = new FileEntryItem { Name = "precious.txt", FullPath = "/other/precious.txt", SizeBytes = 1 };
                        ServerCopy.RunAsync(job, Reach(server), Reach(server, host), new[] { item }, "/other", isMove, (_, _) => DialogsService.ConflictResolution.Replace, _ => true).Wait();
                        Untouched(server, $"from the same server as {host}, move {isMove}, hidden {hides}");
                    }
                }
    }

    public static void AFolderIsSentIntoOneWithALink()
    {
        // The user sees a folder there and is asked about each file in it, so only the file with that name changes
        using var server = LinkedServer(false);
        string mine = Path.Combine(Folder, "sent" + ++_tree, "box", "in", "way");
        Directory.CreateDirectory(mine);
        File.WriteAllText(Path.Combine(mine, "precious.txt"), "new");
        var item = Item(Path.GetDirectoryName(Path.GetDirectoryName(mine))!);
        Copy(server, false, new List<FileEntryItem> { item }, "/", null, DialogsService.ConflictResolution.Skip);
        Untouched(server, "skipped");
        Same("", string.Join(" ", Copy(server, false, new List<FileEntryItem> { item }, "/").Errors) , "errors");
        Same("new b", server.Get("/other/precious.txt") + " " + server.Get("/other/deep/b.txt"), "replaced " + server.Shown);
    }
}
