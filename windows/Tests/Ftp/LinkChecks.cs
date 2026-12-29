using System.Diagnostics;
using MarGibFiles.Models;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>A link to a folder is moved and deleted itself. What it leads to belongs to another place, and nothing may be missing there.</summary>
internal static partial class Program
{
    private static int _tree;

    /// <summary>"box" with a file, a folder, and links that lead to "other"; "other" holds a file and an empty folder.</summary>
    private static string Tree()
    {
        string root = Path.Combine(Folder, "links" + ++_tree);
        Directory.CreateDirectory(Path.Combine(root, "box", "in"));
        Directory.CreateDirectory(Path.Combine(root, "other", "empty"));
        Directory.CreateDirectory(Path.Combine(root, "to"));
        File.WriteAllText(Path.Combine(root, "box", "in", "a.txt"), "a");
        File.WriteAllText(Path.Combine(root, "other", "precious.txt"), "p");
        Link(root, "/J", @"box\in\junction", "other");
        // Windows makes these two only for an administrator or in the mode for developers
        Link(root, "/D", @"box\symbolic", "other");
        Link(root, "", @"box\file", @"other\precious.txt");
        Link(root, "/J", "way", "other");
        return root;
    }

    private static void Link(string root, string kind, string link, string target) =>
        Cmd($"mklink {kind} \"{Path.Combine(root, link)}\" \"{Path.Combine(root, target)}\"");

    private static int Cmd(string command)
    {
        using var p = Process.Start(new ProcessStartInfo("cmd.exe", $"/d /c \"{command}\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true })!;
        p.WaitForExit();
        return p.ExitCode;
    }

    private static void Untouched(string root, string what) =>
        Same("empty precious.txt=p", string.Join(" ", Directory.GetFileSystemEntries(Path.Combine(root, "other")).OrderBy(x => x).Select(x => Path.GetFileName(x) + (File.Exists(x) ? "=" + File.ReadAllText(x) : ""))), what + ", the other folder");

    private static FileEntryItem Item(string path) => new() { Name = Path.GetFileName(path), FullPath = path, IsDirectory = Directory.Exists(path) };

    private static List<string> Move(string from, string to, bool isMove = true)
    {
        TransferJob? job = null;
        TransferService.RunLocalCopyOrMoveAsync(new List<FileEntryItem> { Item(from) }, to, isMove, j => job = j, () => { }, _ => DialogsService.ConflictResolution.Replace).Wait();
        return job!.Errors.ToList();
    }

    public static void DeletingForeverLeavesWhatALinkLeadsTo()
    {
        string root = Tree();
        foreach (string name in new[] { "way", "box" })
        {
            Same("", string.Join(" ", FileSystemService.DeleteItems(new[] { Item(Path.Combine(root, name)) }, forever: true).Errors), "errors");
            Same("False", Directory.Exists(Path.Combine(root, name)).ToString(), name + " is there");
            Untouched(root, name);
        }
    }

    public static void TheRecycleBinLeavesWhatALinkLeadsTo()
    {
        string root = Tree();
        foreach (string name in new[] { "way", "box" })
        {
            string path = Path.Combine(root, name);
            Same("", string.Join(" ", FileSystemService.DeleteItems(new[] { Item(path) }, forever: false).Errors), "errors");
            Same("False", Directory.Exists(path).ToString(), name + " is there");
            Untouched(root, name);
            RecycleBin.Restore(path); // nothing of this check stays in the Recycle Bin
            Untouched(root, name + " restored");
        }
    }

    /// <summary>Another disk, for which a letter for a folder of this one stands in.</summary>
    private static void WithOtherDisk(string folder, Action<string> work)
    {
        string letter = "ZYXWVUTSRQ".First(c => !Directory.Exists(c + ":\\")) + ":";
        if (Cmd($"subst {letter} \"{folder}\"") != 0) throw new Exception("no letter for the other disk");
        try { work(letter + "\\"); }
        finally { Cmd($"subst {letter} /d"); }
    }

    public static void MovingLeavesWhatALinkLeadsTo()
    {
        foreach (string name in new[] { "box", "way" })
        {
            string root = Tree();
            Move(Path.Combine(root, name), Path.Combine(root, "to"));
            Untouched(root, name + " on one disk");

            root = Tree();
            Directory.CreateDirectory(Path.Combine(root, "to", name, "in"));
            Move(Path.Combine(root, name), Path.Combine(root, "to"));
            Untouched(root, name + " into a folder that was there");

            root = Tree();
            WithOtherDisk(Path.Combine(root, "to"), disk => Move(Path.Combine(root, name), disk));
            Untouched(root, name + " to another disk");
        }
    }

    public static void AFileIsNotMovedOntoItself()
    {
        foreach (bool isMove in new[] { true, false })
        {
            string root = Tree(), file = Path.Combine(root, "other", "precious.txt");
            Move(file, Path.Combine(root, "way"), isMove);
            Untouched(root, "through a link, move " + isMove);
            WithOtherDisk(Path.Combine(root, "other"), disk => Move(file, disk, isMove));
            Untouched(root, "through another letter, move " + isMove);
            Move(Path.Combine(root, "other"), Path.Combine(root, "box", "in"), isMove);
        }
    }

    public static void SynchronizingDoesNotEnterLinks()
    {
        string root = Tree();
        var found = FolderDifferences.Find(Path.Combine(root, "box"), Path.Combine(root, "to"), true, default);
        Same("in", string.Join(" ", found.List.Select(d => d.Name)), "what differs");
        found = FolderDifferences.Find(root, Path.Combine(root, "to"), true, default);
        Same(false.ToString(), found.List.Exists(d => d.Name == "way").ToString(), "the link is in the list");
        Untouched(root, "after comparing");
    }

    public static void AFolderIsNotMovedOntoItself()
    {
        foreach (bool isMove in new[] { true, false })
        {
            string root = Tree();
            WithOtherDisk(root, disk =>
            {
                Same("1", Move(Path.Combine(root, "other"), disk, isMove).Count.ToString(), "errors");
                Untouched(root, "a folder through another letter, move " + isMove);
            });
        }
    }

    private static int Alike(params FileEntryItem[] files) => ProToolsService.SameContent(files.Select(f => new FileSum(f, "sum", "", null))).Count;

    public static void OneFileOnTwoWaysIsNoDuplicate()
    {
        string root = Tree(), other = Path.Combine(root, "other");
        void Check(string way)
        {
            FileEntryItem[] List(string folder) => new[] { new FileEntryItem { Name = "precious.txt", FullPath = Path.Combine(folder, "precious.txt"), SizeBytes = 1 } };
            Same("0", Alike(List(other)[0], List(way)[0]).ToString(), "duplicates, " + way);
        }
        Check(Path.Combine(root, "way"));
        WithOtherDisk(other, Check);
        if (Far(other) is { } far) Check(far);
        File.Copy(Path.Combine(other, "precious.txt"), Path.Combine(root, "to", "precious.txt"));
        Same("1", Alike(new FileEntryItem { FullPath = Path.Combine(other, "precious.txt"), SizeBytes = 1 }, new FileEntryItem { FullPath = Path.Combine(root, "to", "precious.txt"), SizeBytes = 1 }).ToString(), "real duplicates");
        Untouched(root, "after looking");
    }

    /// <summary>The disk of this computer as its own server shows it. Only an administrator may go there.</summary>
    private static string? Far(string path, string server = "localhost") => $@"\\{server}\{path[0]}$" + path.Substring(2) is var far && Directory.Exists(far) ? far : null;

    public static void AFileInTheNetworkIsNotMovedOntoItself()
    {
        string root = Tree(), other = Path.Combine(root, "other");
        if (Far(other) is not { } far || Far(other, "127.0.0.1") is not { } farther) { Console.WriteLine("no server in the network to check with"); return; }
        foreach (bool isMove in new[] { true, false })
            foreach (var (from, to) in new[] { (other, far), (far, other), (far, farther), (far, Path.Combine(Far(root)!, "way")), (Path.Combine(root, "way"), far) })
            {
                Move(Path.Combine(from, "precious.txt"), to, isMove);
                Untouched(root, $"{from} to {to}, move {isMove}");
                // What decides when the server gives no numbers
                Same("True", SafeCopy.IsOneFolder(from, to).ToString(), "one folder, " + to);
                Untouched(root, "after looking");
            }
        Same("1", Move(other, Far(root)!).Count.ToString(), "errors for a folder");
        Untouched(root, "a folder onto itself");

        string there = Path.Combine(Far(root)!, "to");
        Same("False", SafeCopy.IsOneFolder(other, there).ToString(), "two folders");
        File.WriteAllText(Path.Combine(root, "to", "precious.txt"), "old");
        Same("", string.Join(" ", Move(Path.Combine(other, "precious.txt"), there, false)), "errors");
        Same("p", File.ReadAllText(Path.Combine(root, "to", "precious.txt")), "replaced");
        File.WriteAllText(Path.Combine(root, "to", "precious.txt"), "old");
        Same("", string.Join(" ", Move(Path.Combine(root, "to", "precious.txt"), Path.Combine(Far(root)!, "box"))), "errors");
        Same("old", File.ReadAllText(Path.Combine(root, "box", "precious.txt")), "moved");
        Untouched(root, "at the end");
    }

    public static void DeletingInTheNetworkLeavesWhatALinkLeadsTo()
    {
        string root = Tree();
        if (Far(root) is not { } far) return;
        foreach (string name in new[] { "way", "box" })
        {
            Same("", string.Join(" ", FileSystemService.DeleteItems(new[] { Item(Path.Combine(far, name)) }, forever: true).Errors), "errors");
            Same("False", Directory.Exists(Path.Combine(root, name)).ToString(), name + " is there");
            Untouched(root, name);
        }
    }

    /// <summary>A file of another disk may have the same number, so the disk has to be asked about as well. The first folders of two disks have one number.</summary>
    public static void TwoFilesAreNotOne()
    {
        string root = Tree(), a = Path.Combine(root, "other", "precious.txt"), b = Path.Combine(root, "to", "precious.txt");
        File.WriteAllText(b, "p");
        File.SetLastWriteTimeUtc(b, File.GetLastWriteTimeUtc(a));
        Same("False", SafeCopy.IsSame(a, b).ToString(), "two files");
        Same("False", SafeCopy.IsSame(a, Path.Combine(root, "nothing.txt")).ToString(), "a file that is not there");
        var disks = DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Fixed && d.IsReady && d.DriveFormat == "NTFS").Select(d => d.Name).ToList();
        foreach (string x in disks) foreach (string y in disks) Same((x == y).ToString(), SafeCopy.IsSame(x, y).ToString(), x + " and " + y);
    }

    /// <summary>Windows keeps answers of a server for a while. The folders are listed before each trial, so that there is something to keep.</summary>
    public static void OldAnswersOfAServerDoNotCount()
    {
        string root = Tree(), other = Path.Combine(root, "other");
        if (Far(other) is not { } far || Far(other, "127.0.0.1") is not { } farther) return;
        string to = Path.Combine(Far(root)!, "to");
        for (int i = 0; i < 80; i++)
        {
            foreach (string folder in new[] { far, farther, to }) Directory.GetFileSystemEntries(folder);
            Same("True", SafeCopy.IsOneFolder(i % 2 == 0 ? far : other, farther).ToString(), "one folder, trial " + i);
            Same("False", SafeCopy.IsOneFolder(far, to).ToString(), "two folders, trial " + i);
        }
        Same("", string.Join(" ", Directory.GetFiles(Path.Combine(root, "to"))), "left behind");
        Untouched(root, "after 80 trials");
    }

    public static void AFolderThatCannotBeWrittenIsReadAsBefore()
    {
        string root = Tree(), other = Path.Combine(root, "other"), to = Path.Combine(root, "to");
        if (Far(other) is not { } far) return;
        File.WriteAllText(Path.Combine(to, "precious.txt"), "old");
        string who = Environment.UserDomainName + "\\" + Environment.UserName;
        Cmd($"icacls \"{other}\" /deny \"{who}:(WD)\"");
        try { Same("", string.Join(" ", Move(Path.Combine(far, "precious.txt"), to, false)), "errors"); }
        finally { Cmd($"icacls \"{other}\" /remove:d \"{who}\""); }
        Same("p", File.ReadAllText(Path.Combine(to, "precious.txt")), "copied");
        Untouched(root, "after copying");
    }
}
