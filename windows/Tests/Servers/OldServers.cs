using System.Diagnostics;
using System.Text;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>A server without SFTP, played by the shell that comes with Git.</summary>
internal static partial class Program
{
    private static readonly string Unix = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "usr", "bin");

    private static Process StartShell()
    {
        var info = new ProcessStartInfo(Path.Combine(Unix, "dash.exe"), "-c \"echo 'Welcome to example.org'; exec dash\"")
        {
            UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, CreateNoWindow = true, WorkingDirectory = Folder
        };
        info.EnvironmentVariables["PATH"] = Unix;
        return Process.Start(info)!;
    }

    private sealed class Ending : IDisposable
    {
        private readonly Process _process;
        public Ending(Process process) => _process = process;
        public void Dispose() { try { if (!_process.HasExited) _process.Kill(); } catch (InvalidOperationException) { } }
    }

    private static ShellFiles Old()
    {
        var shell = StartShell();
        return new ShellFiles(shell.StandardOutput.BaseStream, shell.StandardInput.BaseStream, new Ending(shell));
    }

    private static bool HasShell { get { if (File.Exists(Path.Combine(Unix, "dash.exe"))) return true; Console.WriteLine("no shell here, left out"); return false; } }

    public static void OldServerDoesEverything()
    {
        if (!HasShell) return;
        using var f = Old();
        string at = f.FullPath("") + "/old " + Guid.NewGuid().ToString("N").Substring(0, 8);
        f.NewFolder(at);
        Fails(ServerTrouble.Taken, () => f.NewFolder(at), "again");
        Same(null, f.Look(at + "/none"), "none");
        var all = new byte[300_000];
        new Random(5).NextBytes(all);
        for (int i = 0; i < 256; i++) all[i] = (byte)i;
        foreach (string name in new[] { "it's 100% $HOME `x`.txt", "-rf", "zażółć 雪.html", " two  spaces ", "a -> b" })
        {
            string path = at + "/" + name;
            f.Write(path, new MemoryStream(all), 0, _ => { }, default);
            Same((long)all.Length, f.SizeOf(path), name);
            var back = new MemoryStream();
            f.Read(path, 0, all.Length, back, _ => { }, default);
            Same(Convert.ToBase64String(all), Convert.ToBase64String(back.ToArray()), name + ", contents");
            back = new MemoryStream();
            f.Read(path, 299_990, all.Length, back, _ => { }, default);
            Same(10L, back.Length, name + ", the end");
            Fails(ServerTrouble.Taken, () => f.Write(path, Bytes("x"), 0, _ => { }, default), "only new");
        }
        Same("- two  spaces |-rf|a -> b|it's 100% $HOME `x`.txt|zażółć 雪.html", "-" + string.Join("|", f.List(at).Select(e => e.Name).OrderBy(n => n, StringComparer.Ordinal)), "names");
        var time = new DateTime(2024, 2, 29, 12, 34, 56, DateTimeKind.Utc);
        f.SetAbout(at + "/-rf", 0x1A4, time);
        Same(time, f.LookExactly(at + "/-rf")!.Exact, "time");
        Same(time, f.ListExactly(at).First(e => e.Name == "-rf").Exact, "time in a list");
        f.Write(at + "/part", Bytes("one"), 0, _ => { }, default);
        f.Write(at + "/part", Bytes("two"), 3, _ => { }, default);
        Same("onetwo", ReadAll(f, at + "/part", 6), "goes on");
        Fails(ServerTrouble.Failed, () => f.Write(at + "/part", Bytes("two"), 3, _ => { }, default), "from a wrong place");
        f.WriteOver(at + "/part", Bytes(""), _ => { }, default);
        Same(0L, f.SizeOf(at + "/part"), "empty");
        Fails(ServerTrouble.Taken, () => f.Rename(at + "/part", at + "/-rf"), "rename");
        Same(true, f.Replace(at + "/part", at + "/-rf"), "replace");
        Same(0L, f.SizeOf(at + "/-rf"), "replaced");
        Fails(ServerTrouble.Missing, () => f.DeleteFile(at + "/part"), "delete none");
        Fails(ServerTrouble.NotEmpty, () => f.DeleteFolder(at), "not empty");
        Fails(ServerTrouble.Missing, () => f.List(at + "/none"), "list none");
        Fails(ServerTrouble.Missing, () => ReadAll(f, at + "/none"), "read none");
        f.NewFolder(at + "/in side");
        Same(at + "/in side", f.PlaceOf(at + "/in side/"), "place");
        foreach (var e in f.List(at)) if (e.IsFolder) f.DeleteFolder(at + "/" + e.Name); else f.DeleteFile(at + "/" + e.Name);
        f.DeleteFolder(at);
        Same(null, f.Look(at), "gone");
        using var stop = new CancellationTokenSource();
        stop.Cancel();
        try { f.List("/", stop.Token); throw new Exception("not stopped"); } catch (OperationCanceledException) { }
        Same(true, f.IsAlive, "alive");
    }

    /// <summary>What other systems write in their lists.</summary>
    public static void OldListsAreRead()
    {
        var parse = typeof(ShellFiles).GetMethod("Parse", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static)!;
        string Of(string line) => parse.Invoke(null, new object[] { line }) is ServerEntry e ? $"{e.Name}|{e.Size}|{(e.IsFolder ? "d" : e.IsLink ? "l" : "f")}|{Convert.ToString(e.Rights, 8)}|{(e.Exact > DateTime.MinValue ? e.Exact.ToString("s") : "~" + (e.Modified > DateTime.MinValue ? e.Modified.ToUniversalTime().ToString("MM-dd HH:mm") : ""))}" : "";
        Same("a b.txt|12|f|644|2023-11-14T22:13:20", Of("-rw-r--r-- 1 1000 1000 12 1700000000 a b.txt"));
        Same("www|0|d|755|2023-11-14T22:13:20", Of("drwxr-xr-x    2 0        0                0 2023-11-14 22:13:20 +0000 www"));
        Same("x|5|f|600|~03-05 10:20", Of("-rw-------  1 0  0  5 Mar  5 10:20 x"));
        Same(" x|5|f|600|~03-05 00:00", Of("-rw-------  1 0  0  5 Mar  5  2019  x"));
        Same("to|3|l|777|~03-05 00:00", Of("lrwxrwxrwx 1 0 0 3 Mar 05 2019 to -> www"));
        Same("s|0|d|3775|2023-11-14T22:13:20", Of("drwxrwsr-t+ 2 0 0 0 1700000000 s"));
        Same("null|1|l|666|~03-05 00:00", Of("crw-rw-rw- 1 0 0 1, 3 Mar 5 2019 null"));
        Same("", Of("total 12"));
    }

    public static void WebsiteOnAnOldServer()
    {
        if (!HasShell) return;
        string root;
        using (var f = Old()) f.NewFolder(root = f.FullPath("") + "/www " + Guid.NewGuid().ToString("N").Substring(0, 8));
        using var site = new TestSite(Old, root);
        site.Write("index.html", "<h1>one</h1>");
        site.Write("img/logo.svg", "<svg/>");
        Same("img/logo.svg New, index.html New", site.Shown(), "before");
        using (var work = site.Work()) work.Run(site.Look().Rows.Where(r => r.IsToSend).Select(r => new Websites.WebTask(Websites.WebDeed.Send, r)).ToList());
        Same("", site.Shown(), "sent");
        site.Write("index.html", "<h1>two!</h1>", 5);
        Same("index.html Changed", site.Shown(), "changed");
        using (var work = site.Work()) work.Run(site.Look().Rows.Where(r => r.IsToSend).Select(r => new Websites.WebTask(Websites.WebDeed.Send, r)).ToList());
        Same("", site.Shown(), "sent again");
        using var see = Old();
        Same("<h1>two!</h1>", ReadAll(see, root + "/index.html", 13), "there");
    }

    /// <summary>The program finds out by itself, and the password is asked for once.</summary>
    public static void OldServerIsRecognized()
    {
        if (!HasShell) return;
        using var server = new SshServer { HasSftp = false, Shell = StartShell };
        var asked = new List<string>();
        using (var f = Ssh.Connect("127.0.0.1", server.Port, User, Answers(server.Password, asked), true, default, Apart()))
        {
            string at = f.FullPath("") + "/ssh.txt";
            f.Write(at, Bytes("over ssh"), 0, _ => { }, default);
            Same("over ssh", ReadAll(f, at, 8));
            f.DeleteFile(at);
        }
        server.Shell = null;
        ShellFiles.Patience = 1500;
        Fails(ServerTrouble.NoSftp, () => Ssh.Connect("127.0.0.1", server.Port, User, Answers(server.Password), true, default, Apart()), "no shell");
        ShellFiles.Patience = 15_000;
    }
}
