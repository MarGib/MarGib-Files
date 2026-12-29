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
}
