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

    private static Server OtherName(SftpServer files) => new(new RemoteSite { Protocol = "SFTP", Host = "other-name", Port = 22 }, null, _ => Speak(files));

    private static TransferJob MoveRow(Server server, string path, Server? to, string target, bool isMove = true)
    {
        var job = new TransferJob { Title = "x" };
        ServerCopy.RunAsync(job, server, to, new[] { Row(server, path) }, target, isMove, (_, _) => Answer.Replace, _ => true).Wait();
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
        foreach (bool hides in new[] { false, true })
            foreach (bool canReplace in new[] { true, false })
                foreach (bool isMove in new[] { true, false })
                {
                    var files = Linked(hides, canReplace);
                    var server = Open(files);
                    string before = files.Names;
                    void Check(string what) { Untouched(files, $"{what}, move {isMove}, hidden {hides}"); Same(before, files.Names, "on the server, " + what); }
                    MoveRow(server, "/other/precious.txt", server, "/way", isMove); Check("through a link");
                    MoveRow(server, "/way/precious.txt", server, "/other", isMove); Check("out of a link");
                    MoveRow(server, "/other/precious.txt", Open(files), "/other", isMove); Check("one server saved twice");
                    MoveRow(server, "/other/precious.txt", OtherName(files), "/other", isMove); Check("one server under two names");
                    MoveRow(server, "/other/precious.txt", OtherName(files), "/way", isMove); Check("two names and a link");
                    files.Link("/to/precious.txt", "/other/precious.txt"); before = files.Names;
                    if (isMove) { MoveRow(server, "/to/precious.txt", server, "/other"); Check("a link onto its file"); }
                }
    }

    public static void AFolderIsNotMovedOntoItself()
    {
        var files = Linked(false);
        files.Folder("/other/empty");
        string before = files.Names;
        Same(1, MoveRow(Open(files), "/other", OtherName(files), "/").Errors.Count, "errors");
        Same(before, files.Names, "on the server");
        Untouched(files, "one server under two names");
    }

    public static void ADiskAndAServerAreTold()
    {
        var files = Linked(false);
        var server = Open(files);
        Same(false, SameFolder.Is(null, Folder, q => server.Do(q), "/other"), "a disk and a server");
        Same(false, SameFolder.Is(q => server.Do(q), "/other", q => server.Do(q), "/to"), "two folders");
        Same(true, SameFolder.Is(q => server.Do(q), "/other", q => server.Do(q), "/way"), "one folder");
        Same("", string.Join(" ", Directory.GetFileSystemEntries(Folder, "*" + SafeCopy.PartSuffix)), "left on the disk");
        Untouched(files, "after looking");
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
