using System.Diagnostics;
using System.Text;
using MarGibFiles.Git;
using MarGibFiles.Models;
using MarGibFiles.Services;
using Answer = MarGibFiles.Services.DialogsService.ConflictResolution;

namespace MarGibFiles.Tests;

/// <summary>A folder of a repository as it was at a commit: read and copied like a server, and never changed.</summary>
internal static partial class Program
{
    private static string Git(string folder, string arguments, string input = "")
    {
        var about = new ProcessStartInfo("git", "-c user.name=Test -c user.email=test@example.com -c core.autocrlf=false -c protocol.file.allow=always " + arguments)
        { WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        using var git = Process.Start(about)!;
        var errors = git.StandardError.ReadToEndAsync();
        var bytes = Encoding.UTF8.GetBytes(input);
        git.StandardInput.BaseStream.Write(bytes, 0, bytes.Length);
        git.StandardInput.Close();
        string said = git.StandardOutput.ReadToEnd().Trim();
        git.WaitForExit();
        Same(0, git.ExitCode, arguments + ": " + errors.Result);
        return said;
    }

    private static string Repository(string name, params (string Path, string Text)[] files)
    {
        GitService.FindProgramAsync().Wait();
        string root = Here(name);
        Git(root, "init -q");
        foreach (var (path, text) in files)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.Combine(root, path))!);
            File.WriteAllText(Path.Combine(root, path), text, new UTF8Encoding(false));
        }
        Git(root, "add -A");
        Git(root, "commit -qm First");
        return root;
    }

    private static PastPlace Then(string root, string label = "v1: a|b") => PastPlace.Of(new GitPast(root, Git(root, "rev-parse HEAD"), label).Key + "/")!;
    private static List<FileEntryItem> Shown(PastPlace place, string folder)
    {
        var (items, message) = place.ListAsync(place.Past.PathOf(folder), _ => { }, default).GetAwaiter().GetResult();
        Same("", message, folder);
        return items.FindAll(i => !i.IsParentEntry);
    }

    private static TransferJob Bring(PastPlace place, string folder, string target, Answer answer = Answer.Replace)
    {
        var job = new TransferJob { Title = "x" };
        var items = Shown(place, folder).ConvertAll(i => new FileEntryItem { Name = i.Name, FullPath = place.Inside(i.FullPath), IsDirectory = i.IsDirectory, SizeBytes = i.SizeBytes, Modified = i.Modified, Handle = i.Handle });
        ServerCopy.RunAsync(job, place.Server, null, items, target, false, (_, _) => answer, _ => true).Wait();
        return job;
    }

    public static void AVersionOfThePastIsCopied()
    {
        string large = new string('ż', 3_000_000);
        string root = Repository("old", ("a.txt", "one\r\ntwo\n"), ("posts/ż ó.md", "old\n"), ("posts/deep/x/y.txt", "y"), ("posts/large.bin", large), ("posts/empty", ""));
        var place = Then(root);
        Directory.Delete(Path.Combine(root, "posts"), true);
        File.WriteAllText(Path.Combine(root, "a.txt"), "now");
        Same("a.txt posts", string.Join(" ", Shown(place, "").Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal)));
        string to = Here("to");
        Good(Bring(place, "", to));
        Same("one\r\ntwo\n", File.ReadAllText(Path.Combine(to, "a.txt")), "bytes stay");
        Same("old\n", File.ReadAllText(Path.Combine(to, "posts", "ż ó.md")));
        Same(large, File.ReadAllText(Path.Combine(to, "posts", "large.bin")));
        Same("y", File.ReadAllText(Path.Combine(to, "posts", "deep", "x", "y.txt")));
        Same(0L, new FileInfo(Path.Combine(to, "posts", "empty")).Length);
        Same(false, Directory.EnumerateFiles(to, "*" + SafeCopy.PartSuffix, SearchOption.AllDirectories).Any(), "parts left");
        // Back over the present one, in the working folder itself
        Good(Bring(place, "", root));
        Same("one\r\ntwo\n", File.ReadAllText(Path.Combine(root, "a.txt")), "over the present one");
        Same("", Git(root, "status --porcelain"), "status");
        // Only the beginning, as for the preview, and then a whole file again
        var row = Shown(place, "posts").Find(i => i.Name == "large.bin")!;
        Same(100, place.StartOfAsync(row, 100, default).GetAwaiter().GetResult()!.Length);
        var fetched = place.FetchAsync(new[] { row }, (_, _) => { }, default).GetAwaiter().GetResult()[0];
        Same((null, 6_000_000L), (fetched.WhyNot, new FileInfo(fetched.File!).Length));
        Same(GitLikeness.Same, place.Compare(row, new FileEntryItem { Name = "large.bin", FullPath = Path.Combine(root, "posts", "large.bin") }, default));
        PastPlace.ClearLooked();
    }

    public static void WhatIsNotInAVersionIsSaid()
    {
        string root = Repository("said", ("lfs.bin", "version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 5\n"), ("good.txt", "good"));
        string id = Git(root, "rev-parse HEAD");
        Git(root, $"update-index --add --cacheinfo 160000,{id},own");
        string link = Git(root, "hash-object -w --stdin", "../../outside");
        Git(root, $"update-index --add --cacheinfo 120000,{link},way");
        Git(root, "commit -qm Second");
        string to = Here("said to"), kept = File1(to, "lfs.bin", "mine");
        var job = Bring(Then(root), "", to);
        Same(2, job.Errors.Count, string.Join(" | ", job.Errors));
        Same("mine", File.ReadAllText(kept), "replaced by an LFS pointer");
        Same("good", File.ReadAllText(Path.Combine(to, "good.txt")));
        Same(false, Directory.Exists(Path.Combine(to, "own")) && Directory.EnumerateFileSystemEntries(Path.Combine(to, "own")).Any(), "a repository of its own");
        Same("../../outside", File.Exists(Path.Combine(to, "way")) ? File.ReadAllText(Path.Combine(to, "way")) : "nothing", "a link");
        var (items, message) = PastPlace.Of(new GitPast(root, new string('1', 40), "x").Key + "/")!.ListAsync(new GitPast(root, new string('1', 40), "x").PathOf(""), _ => { }, default).GetAwaiter().GetResult();
        Same(true, items.Count == 0 && message.Length > 0, "a version that is gone: " + message);
    }

    public static void ThePastIsNeverChanged()
    {
        string root = Repository("kept", ("a.txt", "a"), ("b/c.txt", "c"));
        var place = Then(root);
        string to = Here("kept to");
        foreach (var action in (PlaceAction[])Enum.GetValues(typeof(PlaceAction))) Same(action == PlaceAction.SearchText, place.WhyNot(action) == null, action.ToString());
        var job = new TransferJob { Title = "x" };
        var row = Shown(place, "").Find(i => i.Name == "a.txt")!;
        ServerCopy.RunAsync(job, null, place.Server, new[] { new FileEntryItem { Name = "n.txt", FullPath = File1(to, "n.txt", "n") } }, "/", true, (_, _) => Answer.Replace, _ => true).Wait();
        Same(true, job.Errors.Count > 0 && File.Exists(Path.Combine(to, "n.txt")), "a file that went nowhere");
        foreach (Action change in new Action[] { () => place.NewFileAsync(place.Past.PathOf(""), "x", new byte[1]).Wait(), () => place.SendAsync(null!, new[] { row }, place.Past.PathOf(""), false).Wait(), () => place.DeleteAsync(null!, new[] { row }).Wait() })
        {
            try { change(); }
            catch (IOException) { continue; }
            throw new Exception("it was allowed");
        }
        Same("a.txt b", string.Join(" ", Shown(place, "").Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal)));
    }
}
