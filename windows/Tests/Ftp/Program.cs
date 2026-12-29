using System.Reflection;
using System.Text;
using MarGibFiles.Models;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Copies to a server that stands in this program. Whatever happens on the way, the old file stays until the new one is whole.</summary>
internal static partial class Program
{
    private const string Old = "the old page";
    private static readonly string Folder = Path.Combine(Path.GetTempPath(), "margib-ftp-" + System.Diagnostics.Process.GetCurrentProcess().Id);
    private static readonly string New = new('n', 3_000_000);

    private static int Main()
    {
        ServerCopy.Waits = new[] { 0, 0, 0, 0 };
        Directory.CreateDirectory(Folder);
        File.WriteAllText(Path.Combine(Folder, "page.html"), New);
        int failed = 0, passed = 0;
        foreach (var check in typeof(Program).GetMethods(BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly))
            try { check.Invoke(null, null); passed++; }
            catch (TargetInvocationException ex) { failed++; Console.WriteLine($"error: {check.Name}: {ex.InnerException!.Message}"); }
        FileSystemService.DeleteItems(new[] { new FileEntryItem { FullPath = Folder, IsDirectory = true } }, forever: true); // .NET stops at a link
        Console.WriteLine($"{passed} checks passed, {failed} failed.");
        return failed == 0 ? 0 : 1;
    }

    private static TransferJob Send(FtpServer server, string folder = "/", Action<TransferJob>? before = null)
    {
        var job = new TransferJob { Title = "x" };
        before?.Invoke(job);
        string path = Path.Combine(Folder, "page.html");
        var item = new FileEntryItem { Name = "page.html", FullPath = path, SizeBytes = new FileInfo(path).Length };
        Copy(server, false, new List<FileEntryItem> { item }, folder, job);
        return job;
    }

    private static TransferJob Copy(FtpServer server, bool isFromThere, List<FileEntryItem> items, string target, TransferJob? job = null, DialogsService.ConflictResolution answer = DialogsService.ConflictResolution.Replace)
    {
        job ??= new TransferJob { Title = "x" };
        var there = new Server(new RemoteSite { Protocol = server.Certificate != null ? "FTPS" : "FTP", Host = "127.0.0.1", Port = server.Port, Username = "u", PassiveMode = true }, "p");
        ServerCopy.RunAsync(job, isFromThere ? there : null, isFromThere ? null : there, items, target, false, (_, _) => answer, _ => false).Wait();
        return job;
    }

    private static void Same(string? expected, string? actual, string what)
    {
        static string Cut(string? s) => s == null ? "nothing" : s.Length > 200 ? $"{s.Length} letters {s[0]}" : s;
        if (expected != actual) throw new Exception($"{what}: expected <{Cut(expected)}>, got <{Cut(actual)}>");
    }

    private static void OnlyThePage(FtpServer server, string text, string what)
    {
        Same(text, server.Get("/page.html"), what);
        Same("/page.html", string.Join(", ", server.Files.Keys), what + ", files on the server");
    }

    // Files with one name from different folders, as in the list of all files in subfolders

    private static List<FileEntryItem> TwoPages(string text = "")
    {
        var items = new List<FileEntryItem>();
        foreach (string name in new[] { "a", "b" })
        {
            string path = Path.Combine(Folder, name, "same.txt");
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, text + name);
            items.Add(new FileEntryItem { Name = "same.txt", FullPath = path, SizeBytes = new FileInfo(path).Length });
        }
        return items;
    }

    public static void OneNameTwiceOnAServer()
    {
        using var server = new FtpServer();
        server.Put("/same.txt", Old);
        var job = Copy(server, false, TwoPages(), "/");
        Same("", string.Join(" ", job.Errors), "errors");
        Same("a b", string.Join(" ", server.Files.Keys.Select(server.Get).OrderBy(x => x)), "both files");

        server.Put("/x/same.txt", "x");
        server.Put("/y/same.txt", "y");
        var remote = new[] { "/x/same.txt", "/y/same.txt" }.Select(p => new FileEntryItem { Name = "same.txt", FullPath = p, SizeBytes = 1 }).ToList();
        string here = Path.Combine(Folder, "down");
        Directory.CreateDirectory(here);
        job = Copy(server, true, remote, here);
        Same("", string.Join(" ", job.Errors), "errors");
        Same("x y", string.Join(" ", Directory.GetFiles(here).Select(File.ReadAllText).OrderBy(x => x)), "both files here");
    }

    public static void OneNameTwiceInAFolder()
    {
        foreach (bool isMove in new[] { false, true })
        {
            string to = Path.Combine(Folder, "to" + isMove);
            Directory.CreateDirectory(to);
            File.WriteAllText(Path.Combine(to, "same.txt"), Old);
            // The answer "replace all" is about the file that was there
            TransferService.RunLocalCopyOrMoveAsync(TwoPages(), to, isMove, _ => { }, () => { }, _ => DialogsService.ConflictResolution.Replace).Wait();
            Same("a b", string.Join(" ", Directory.GetFiles(to).Select(File.ReadAllText).OrderBy(x => x)), isMove ? "both moved" : "both copied");
        }
    }

    public static void FoldersWithOneNameStayApart()
    {
        var folders = new List<FileEntryItem>();
        foreach (string name in new[] { "a", "b" })
        {
            string path = Path.Combine(Folder, "twice", name, "set");
            Directory.CreateDirectory(path);
            File.WriteAllText(Path.Combine(path, "same.txt"), name);
            folders.Add(new FileEntryItem { Name = "set", FullPath = path, IsDirectory = true });
        }
        using var server = new FtpServer();
        Copy(server, false, folders, "/");
        Same("/set (1)/same.txt=b /set/same.txt=a", string.Join(" ", server.Files.Keys.Where(k => k.EndsWith("same.txt")).OrderBy(k => k, StringComparer.Ordinal).Select(k => k + "=" + server.Get(k))), "on the server");
        foreach (bool isMove in new[] { false, true })
        {
            string to = Path.Combine(Folder, "sets" + isMove);
            Directory.CreateDirectory(to);
            // Nothing was there, so "skip" is about nothing
            TransferService.RunLocalCopyOrMoveAsync(folders, to, isMove, _ => { }, () => { }, _ => DialogsService.ConflictResolution.Skip).Wait();
            Same("a b", File.ReadAllText(Path.Combine(to, "set", "same.txt")) + " " + File.ReadAllText(Path.Combine(to, "set (1)", "same.txt")), isMove ? "moved" : "copied");
        }
    }

    public static void AFileIsReplaced()
    {
        using var server = new FtpServer();
        server.Put("/page.html", Old, "-rwxr-x--x");
        var job = Send(server);
        Same("", string.Join(" ", job.Errors), "errors");
        OnlyThePage(server, New, "the new file");
        Same("-rwxr-x--x", server.Files["/page.html"].Mode, "rights");
    }

    public static void ANewFileArrives()
    {
        using var server = new FtpServer();
        Send(server);
        OnlyThePage(server, New, "the new file");
    }

    public static void CancelKeepsTheOldFile()
    {
        using var server = new FtpServer();
        server.Put("/page.html", Old);
        var job = Send(server, before: j => server.OnBytes = n => { if (n > 100_000) j.Cts.Cancel(); });
        if (!job.IsFailed) throw new Exception("it was not cancelled");
        OnlyThePage(server, Old, "after Cancel");
    }

    public static void ABrokenConnectionKeepsTheOldFile()
    {
        using var server = new FtpServer { BreaksAfter = 200_000 };
        server.Put("/page.html", Old);
        var job = Send(server);
        if (job.Errors.Count == 0) throw new Exception("no error was told");
        OnlyThePage(server, Old, "after a lost connection");
    }

    /// <summary>As the server of Windows does it.</summary>
    public static void AServerThatDoesNotReplace()
    {
        using var server = new FtpServer { RefusesReplacing = true };
        server.Put("/page.html", Old);
        var job = Send(server);
        Same("", string.Join(" ", job.Errors), "errors");
        OnlyThePage(server, New, "the new file");
    }

    public static void AServerThatChangesNoNames()
    {
        using var server = new FtpServer { RefusesRename = (_, _) => true };
        server.Put("/page.html", Old);
        if (Send(server).Errors.Count == 0) throw new Exception("no error was told");
        OnlyThePage(server, Old, "after a refusal");
        // The old file was put aside already, and comes back
        server.RefusesRename = (from, _) => from.EndsWith(".part", StringComparison.Ordinal);
        if (Send(server).Errors.Count == 0) throw new Exception("no error was told");
        OnlyThePage(server, Old, "after a refusal in the middle");
    }

    /// <summary>The certificate is accepted only in the memory of this program.</summary>
    public static void AServerWithEncryption()
    {
        using var server = new FtpServer { Certificate = FtpServer.NewCertificate() };
        server.Put("/page.html", Old, "-rwxr-x--x");
        if (!Send(server).IsFailed) throw new Exception("an unknown certificate was accepted");
        OnlyThePage(server, Old, "with an unknown certificate");
        using var sha = System.Security.Cryptography.SHA256.Create();
        typeof(Certificates).GetField("_trusted", BindingFlags.NonPublic | BindingFlags.Static)!.SetValue(null,
            new Dictionary<string, string> { ["127.0.0.1:" + server.Port] = BitConverter.ToString(sha.ComputeHash(server.Certificate.GetRawCertData())).Replace('-', ':') });
        Same("", string.Join(" ", Send(server).Errors), "errors");
        OnlyThePage(server, New, "the new file");
        Same("-rwxr-x--x", server.Files["/page.html"].Mode, "rights");
    }

    public static void AServerThatTakesNoNewNames()
    {
        using var server = new FtpServer { RefusesNewNames = true };
        server.Put("/page.html", Old);
        var job = Send(server);
        if (job.Errors.Count == 0) throw new Exception("no error was told");
        OnlyThePage(server, Old, "after a refusal");
    }

    public static void AServerThatKeepsItsRights()
    {
        using var server = new FtpServer { RefusesModes = true };
        server.Put("/page.html", Old, "-rwxr-xr-x");
        var job = Send(server);
        OnlyThePage(server, New, "the new file");
        if (job.Errors.Count == 0) throw new Exception("lost rights were not told");
        server.Put("/page.html", Old);
        Same("", string.Join(" ", Send(server).Errors), "errors where the rights are the same");
    }

    /// <summary>What was written in the editor arrives on a server that has no command for rights.</summary>
    public static void AnEditedTextIsSaved()
    {
        foreach (bool refuses in new[] { false, true })
        {
            using var server = new FtpServer { RefusesModes = refuses };
            server.Put("/page.html", Old, "-rwxr-xr-x");
            var place = new ServerPlace("ftp://test", new Server(new RemoteSite { Protocol = "FTP", Host = "127.0.0.1", Port = server.Port, Username = "u", PassiveMode = true }, "p"));
            var draft = ServerDraft.Fetch(place, "/page.html", (_, _) => { }, default);
            try
            {
                foreach (string text in new[] { "first", "second" })
                {
                    Thread.Sleep(30);
                    File.WriteAllText(draft.File, text);
                    draft.SendAsync(null!).Wait();
                    Same(text, server.Get("/page.html"), $"the text, rights refused: {refuses}");
                    Same(false.ToString(), draft.IsChanged.ToString(), "still to be sent");
                }
            }
            finally { ServerDraft.CloseAll(); }
        }
    }

    public static void ALinkStaysALink()
    {
        using var server = new FtpServer();
        server.Put("/real/page.html", Old, "-rwxr-xr-x");
        server.Put("/page.html", "", "lrwxrwxrwx", "real/page.html");
        Same("", string.Join(" ", Send(server).Errors), "errors");
        Same("/page.html lrwxrwxrwx -> real/page.html, /real/page.html -rwxr-xr-x 3000000", server.Shown, "files on the server");
    }

    public static void FoldersAndLettersInNames()
    {
        using var server = new FtpServer();
        server.Put("/żółty kot #1/page.html", Old);
        Same("", string.Join(" ", Send(server, "/żółty kot #1").Errors), "errors");
        Same(New, server.Get("/żółty kot #1/page.html"), "the new file");
        Same(1.ToString(), server.Files.Count.ToString(), "files on the server");
    }
}
