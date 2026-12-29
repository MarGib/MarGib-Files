using MarGibFiles.Models;
using MarGibFiles.Services;
using Answer = MarGibFiles.Services.DialogsService.ConflictResolution;

namespace MarGibFiles.Tests;

/// <summary>A link to a folder is moved and deleted itself. What it leads to belongs to another place, and nothing may be missing there.</summary>
internal static partial class Program
{
    private static SftpServer Linked(bool hidesLinks, bool canReplace = true)
    {
        var files = new SftpServer { HidesLinks = hidesLinks };
        if (!canReplace) files.Extensions.Remove("posix-rename@openssh.com");
        foreach (string folder in new[] { "/box", "/box/in", "/other", "/other/deep", "/to" }) files.Folder(folder);
        files.Put("/box/in/a.txt", "a");
        files.Put("/other/precious.txt", "p");
        files.Put("/other/deep/b.txt", "b");
        files.Link("/box/in/way", "../../other");
        files.Link("/way", "/other");
        return files;
    }

    private static void Untouched(SftpServer files, string what) => Same("p b", files.Get("/other/precious.txt") + " " + files.Get("/other/deep/b.txt"), what + ", the other folder");

    /// <summary>As the panel gives it, with what the list says about it.</summary>
    private static FileEntryItem Row(Server server, string path)
    {
        int slash = path.LastIndexOf('/');
        var e = server.Do(f => f.List(path.Substring(0, slash + 1))).Find(x => x.Name == path.Substring(slash + 1))!;
        return new FileEntryItem { Name = e.Name, FullPath = path, IsDirectory = e.IsFolder, SizeBytes = e.Size, Modified = e.Modified, Handle = e };
    }

    private static TransferJob MoveRow(Server server, string path, Server? to, string target)
    {
        var job = new TransferJob { Title = "x" };
        ServerCopy.RunAsync(job, server, to, new[] { Row(server, path) }, target, true, (_, _) => Answer.Replace, _ => true).Wait();
        return job;
    }

    public static void DeletingLeavesWhatALinkLeadsTo()
    {
        foreach (bool hides in new[] { false, true })
        {
            var files = Linked(hides);
            var server = Open(files);
            var errors = new List<string>();
            foreach (string path in new[] { "/box", "/way" })
                ServerPlace.Delete(server, new[] { (path, Row(server, path).Handle is Servers.ServerEntry { IsFolder: true, IsLink: false }) }, new TransferJob { Title = "x" }, errors);
            Untouched(files, "hidden " + hides);
            Same(hides ? 2 : 0, errors.Count, string.Join(" ", errors));
            Same(hides ? "/box /box/in /box/in/way /other /other/deep /other/deep/b.txt /other/precious.txt /to /way" : "/other /other/deep /other/deep/b.txt /other/precious.txt /to", files.Names, "on the server");
        }
    }

    public static void MovingLeavesWhatALinkLeadsTo()
    {
        foreach (bool hides in new[] { false, true })
            foreach (string path in new[] { "/box", "/way" })
            {
                var files = Linked(hides);
                MoveRow(Open(files), path, null, Here("links"));
                Untouched(files, $"{path} to a disk, hidden {hides}");

                files = Linked(hides);
                var server = Open(files);
                files.Folder("/to" + path); files.Folder("/to" + path + "/in"); files.Put("/to" + path + "/in/a.txt", "old");
                MoveRow(server, path, server, "/to");
                Untouched(files, $"{path} into a folder that was there, hidden {hides}");

                files = Linked(hides);
                server = Open(files);
                MoveRow(server, path, server, "/to");
                Untouched(files, $"{path} moved as one, hidden {hides}");

                files = Linked(hides);
                MoveRow(Open(files), path, Open(new SftpServer()), "/");
                Untouched(files, $"{path} to another server, hidden {hides}");
            }
    }

    public static void AFileIsNotMovedOntoItself()
    {
        foreach (bool canReplace in new[] { true, false })
        {
            var files = Linked(false, canReplace);
            var server = Open(files);
            MoveRow(server, "/other/precious.txt", server, "/way");
            Untouched(files, "through a link");
            MoveRow(server, "/other/precious.txt", Open(files), "/other");
            Untouched(files, "one server saved twice");
            files.Link("/to/precious.txt", "/other/precious.txt");
            MoveRow(server, "/to/precious.txt", server, "/other");
            Untouched(files, "a link onto its file");
        }
    }

    public static void ReplacingAFolderWithALinkInIt()
    {
        // The user sees a folder there and is asked about each file in it, so only the file with that name changes
        var files = Linked(false);
        string here = Here("replace"), box = Path.Combine(here, "box");
        File1(box, @"in\way\precious.txt", "new");
        Good(Copy(null, Open(files), "/", false, Answer.Skip, box));
        Untouched(files, "skipped");
        Good(Copy(null, Open(files), "/", false, Answer.Replace, box));
        Same("new b", files.Get("/other/precious.txt") + " " + files.Get("/other/deep/b.txt"), "replaced");
    }
}
