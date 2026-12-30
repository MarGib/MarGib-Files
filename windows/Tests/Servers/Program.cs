using System.Diagnostics;
using System.Reflection;
using System.Text;
using System.Web.Script.Serialization;
using MarGibFiles.Servers;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>The files of a server: first the language that is spoken with it alone, then the whole way through the ssh of Windows.</summary>
internal static partial class Program
{
    private static readonly string Folder = Path.Combine(Path.GetTempPath(), "margib servers " + Process.GetCurrentProcess().Id);

    private static int Main(string[] args)
    {
        Console.OutputEncoding = Encoding.UTF8;
        Directory.CreateDirectory(Folder);
        if (args.Length == 2 && args[0] == "speed") { Speed(int.Parse(args[1])); return 0; }
        if (args.Length == 2 && args[0] is "serve" or "serveold") { Serve(int.Parse(args[1]), args[0] == "serveold"); return 0; }
        ServerCopy.Waits = new[] { 0, 0, 0, 0 };
        int failed = 0, passed = 0;
        foreach (var check in typeof(Program).GetMethods(BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly).Where(m => args.Length == 0 || args.Contains(m.Name)))
            try
            {
                var watch = Stopwatch.StartNew();
                var run = Task.Factory.StartNew(() => check.Invoke(null, null), TaskCreationOptions.LongRunning);
                if (!run.Wait(120_000)) throw new Exception("hangs");
                passed++;
                if (args.Length > 0 || watch.Elapsed.TotalSeconds > 5) Console.WriteLine($"{check.Name}: {watch.Elapsed.TotalSeconds:0.0} s");
            }
            catch (AggregateException ex) { failed++; var why = ex.InnerException!.InnerException ?? ex.InnerException; Console.WriteLine($"error: {check.Name}: {(args.Length > 0 ? why.ToString() : why.Message)}"); }
            catch (Exception ex) { failed++; Console.WriteLine($"error: {check.Name}: {ex.Message}"); }
        // What Git has stored can only be read
        foreach (var file in new DirectoryInfo(Folder).EnumerateFiles("*", SearchOption.AllDirectories).Where(f => f.IsReadOnly)) file.IsReadOnly = false;
        // A program of Git that waits for more to read goes after a while
        for (int wait = 0; ; wait++)
            try { Directory.Delete(Folder, true); break; }
            catch (IOException) when (wait < 50) { Thread.Sleep(100); }
        Console.WriteLine($"{passed} checks passed, {failed} failed.");
        return failed == 0 ? 0 : 1;
    }

    private static void Same<T>(T expected, T actual, string what = "") { if (!EqualityComparer<T>.Default.Equals(expected, actual)) throw new Exception($"{what}: expected <{expected}>, got <{actual}>"); }

    private static void Fails(ServerTrouble expected, Action action, string what = "")
    {
        try { action(); }
        catch (ServerException ex) { Same(expected, ex.Trouble, $"{what} ({ex.Said})"); return; }
        throw new Exception($"{what}: nothing failed, expected {expected}");
    }

    /// <summary>A server without ssh in between.</summary>
    private static Sftp Speak(SftpServer server)
    {
        Pipe to = new(), from = new();
        new Thread(() => server.Serve(to, from)) { IsBackground = true }.Start();
        return new Sftp(from, to);
    }

    private static string ReadAll(IServerFiles files, string path, long size = 0)
    {
        var to = new MemoryStream();
        files.Read(path, 0, size, to, _ => { }, default);
        return Encoding.UTF8.GetString(to.ToArray());
    }

    private static MemoryStream Bytes(string text) => new(Encoding.UTF8.GetBytes(text));

    // ── What ssh says ──

    public static void EveryQuestionOfSshIsRecognized()
    {
        var all = (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(File.ReadAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "ssh-prompts.json")));
        foreach (Dictionary<string, object> one in (object[])all["prompts"])
        {
            string text = (string)one["text"];
            Same((string)one["kind"], SshTalk.KindOf(text).ToString().ToLowerInvariant(), text);
            if (one.TryGetValue("fingerprint", out var print)) Same((string)print, SshTalk.FingerprintIn(text), text);
            if (one.TryGetValue("key", out var key)) Same((string)key, SshTalk.KeyIn(text), text);
        }
        var names = new Dictionary<string, ServerTrouble> { ["changedKey"] = ServerTrouble.ChangedKey, ["refusedByUser"] = ServerTrouble.RefusedKey, ["wrongLogin"] = ServerTrouble.WrongLogin, ["noAnswer"] = ServerTrouble.NoAnswer, ["noSftp"] = ServerTrouble.NoSftp };
        foreach (Dictionary<string, object> one in (object[])all["ends"]) Same(names[(string)one["kind"]], SshTalk.WhyEnded((string)one["text"]), (string)one["text"]);
    }

    // ── The language alone ──

    public static void AFolderIsRead()
    {
        var server = new SftpServer();
        server.Folder("/home");
        for (int i = 0; i < 1234; i++) server.Put($"/home/file {i:0000}.txt", new string('x', i));
        server.Folder("/home/sub");
        server.Put("/home/sub/deep");
        using var files = Speak(server);
        var list = files.List("/home");
        Same(1235, list.Count);
        Same(77L, list.Single(e => e.Name == "file 0077.txt").Size);
        Same(new DateTime(2023, 11, 14, 22, 13, 20, DateTimeKind.Utc).ToLocalTime(), list[0].Modified);
        Same("sub", list.Single(e => e.IsFolder).Name);
        Same(Convert.ToInt32("644", 8), list[0].Rights);
        Fails(ServerTrouble.Missing, () => files.List("/none"));
        server.Folder("/closed", 0);
        Fails(ServerTrouble.Denied, () => files.List("/closed"));
        Same("/", files.FullPath(""));
        Same("/home", files.FullPath("/home/sub/.."));
    }

    public static void NamesComeThroughWhole()
    {
        var server = new SftpServer();
        using var files = Speak(server);
        var names = new[] { "zażółć gęślą jaźń", "it's", "a \"b\"", "100%", "#1", "a;b", "-x", "a*", "CON", "dot.", "Name", "name", "two\nlines", "back\\slash", "日本語", "😀" };
        foreach (string name in names) files.Write("/" + name, Bytes(name), 0, _ => { }, default);
        Same(string.Join("|", names.OrderBy(n => n, StringComparer.Ordinal)), string.Join("|", files.List("/").Select(e => e.Name).OrderBy(n => n, StringComparer.Ordinal)));
        foreach (string name in names) Same(name, ReadAll(files, "/" + name), name);

        // A name that is not UTF-8 can be renamed and deleted like any other
        string odd = "/bad\xF3\xFF";
        lock (server.Files) { server.Files[odd] = new SftpServer.Node(); server.Files["/sm\xC3"] = new SftpServer.Node(); }
        var found = files.List("/").Where(e => e.Name.StartsWith("bad") || e.Name.StartsWith("sm")).ToList();
        Same(2, found.Count);
        files.Rename("/" + found.Single(e => e.Name.StartsWith("bad")).Name, "/good");
        files.DeleteFile("/" + found.Single(e => e.Name.StartsWith("sm")).Name);
        Same(true, server.Get("/good") != null, "renamed");
        lock (server.Files) Same(false, server.Files.Keys.Any(k => k == odd || k == "/sm\xC3"), "still there");
    }

    public static void NamesThatWouldLeaveTheFolderAreNotShown()
    {
        var server = new SftpServer();
        server.Put("/fine");
        server.ExtraNames.AddRange(new[] { "../x", "/etc/passwd", "a/b", "" });
        using var files = Speak(server);
        Same("fine", string.Join("|", files.List("/").Select(e => e.Name)));
    }

    public static void LinksShowWhereTheyLead()
    {
        var server = new SftpServer();
        server.Folder("/real");
        server.Put("/real/a", "12345");
        server.Link("/toFolder", "real");
        server.Link("/toFile", "/real/a");
        server.Link("/broken", "nowhere");
        server.Link("/round", "round");
        using var files = Speak(server);
        var list = files.List("/").ToDictionary(e => e.Name);
        Same(true, list["toFolder"] is { IsLink: true, IsFolder: true, IsBroken: false }, "to a folder");
        Same(true, list["toFile"] is { IsLink: true, IsFolder: false, Size: 5 }, "to a file");
        Same(true, list["broken"] is { IsLink: true, IsFolder: false, IsBroken: true }, "broken");
        Same(true, list["round"].IsBroken, "round");
        Same("a", files.List("/toFolder")[0].Name);
        Same("/real", files.RealPath("/toFolder"));
        Same(true, files.Look("/toFolder") is { IsLink: true, IsFolder: false }, "looked at itself");
        files.DeleteFile("/toFolder");
        Same("12345", server.Get("/real/a"), "the target stays");
    }

    public static void ReasonsAreFound()
    {
        var server = new SftpServer();
        server.Folder("/full");
        server.Put("/full/a");
        server.Folder("/closed", Convert.ToUInt32("555", 8));
        server.Put("/closed/a");
        server.Put("/secret", "x", 0);
        using var files = Speak(server);
        Fails(ServerTrouble.Taken, () => files.NewFolder("/full"), "folder that is there");
        Fails(ServerTrouble.NotEmpty, () => files.DeleteFolder("/full"), "folder with files");
        Fails(ServerTrouble.Taken, () => files.Rename("/secret", "/full"), "taken name");
        Fails(ServerTrouble.Missing, () => files.Rename("/none", "/other"), "nothing to rename");
        Fails(ServerTrouble.Denied, () => files.DeleteFile("/closed/a"), "closed folder");
        Fails(ServerTrouble.Denied, () => ReadAll(files, "/secret"), "secret file");
        Fails(ServerTrouble.Failed, () => files.Write("/full/a", Bytes("new"), 0, _ => { }, default), "never over an old file");
        Same("", server.Get("/full/a"));
        Same(true, files.Look("/none") == null, "nothing there");
        files.Rename("/secret", "/Secret");
        Same("/Secret /closed /closed/a /full /full/a", server.Names);
        files.Dispose();
        Same(0, server.OpenHandles, "files left open");
    }

    public static void ContentStaysTheSame()
    {
        var random = new Random(5);
        var data = new byte[5_000_001];
        random.NextBytes(data);
        foreach (var (limits, most) in new[] { (true, int.MaxValue), (false, int.MaxValue), (false, 1000), (true, 70_001) })
        {
            var server = new SftpServer { MostRead = most };
            if (!limits) server.Extensions.Remove("limits@openssh.com");
            using var files = Speak(server);
            long sent = 0, got = 0;
            files.Write("/big", new MemoryStream(data), 0, n => sent += n, default);
            var back = new MemoryStream();
            files.Read("/big", 0, data.Length, back, n => got += n, default);
            Same(true, back.ToArray().SequenceEqual(data), $"limits {limits}, at most {most}");
            Same((long)data.Length, sent);
            Same((long)data.Length, got);
            Same(Convert.ToUInt32("600", 8), server.Files["/big"].Mode & 0xFFF, "only for the user");

            // From the middle, as after a broken connection; and with a size that is not true any more
            foreach (long size in new long[] { 0, data.Length / 2, data.Length, data.Length * 3L })
            {
                back = new MemoryStream();
                files.Read("/big", 1_234_567, size, back, _ => { }, default);
                Same(true, back.ToArray().SequenceEqual(data.Skip(1_234_567)), $"from the middle, size {size}");
            }
            files.Write("/big", new MemoryStream(data, 3_000_000, 1_000_000), 3_000_000, _ => { }, default);
            Same(true, server.Files["/big"].Data.ToArray().SequenceEqual(data), "written into the middle");
            files.Write("/empty", new MemoryStream(), 0, _ => { }, default);
            Same("", ReadAll(files, "/empty"));
        }
    }

    public static void AFileIsReplacedOnlyWhole()
    {
        var server = new SftpServer();
        server.Put("/page", "old");
        server.Put("/part", "new");
        using (var files = Speak(server))
        {
            Same(true, files.Replace("/part", "/page"));
            Same("/page", server.Names);
            Same("new", server.Get("/page"));
            Same(true, files.SetAbout("/page", Convert.ToInt32("751", 8), new DateTime(2026, 5, 6, 7, 8, 9)));
            var now = files.Look("/page")!;
            Same("751", Convert.ToString(now.Rights, 8));
            Same(new DateTime(2026, 5, 6, 7, 8, 9), now.Modified);
            Same(true, files.CopyInside("/page", "/copy", default));
            Same("new", server.Get("/copy"));
            Same(4096L * 500, files.FreeSpace("/"));
        }
        server.Extensions.Clear();
        server.Put("/part", "newest");
        using (var files = Speak(server))
        {
            Same(false, files.Replace("/part", "/page"));
            Same("new", server.Get("/page"));
            Same(false, files.CopyInside("/page", "/other", default));
            Same(-1L, files.FreeSpace("/"));
        }
    }

    public static void AFullServerIsTold()
    {
        var server = new SftpServer { Room = 1_000_000 };
        using var files = Speak(server);
        Fails(ServerTrouble.Failed, () => files.Write("/big", new MemoryStream(new byte[3_000_000]), 0, _ => { }, default));
        Same(true, files.IsAlive, "alive");
        Same(1, files.List("/").Count);
    }

    public static void ABrokenConnectionEndsEverything()
    {
        var server = new SftpServer { BreaksAfter = 2_000_000 };
        using var files = Speak(server);
        Fails(ServerTrouble.Lost, () => files.Write("/big", new MemoryStream(new byte[9_000_000]), 0, _ => { }, default), "writing");
        Same(false, files.IsAlive, "alive");
        Fails(ServerTrouble.Lost, () => files.List("/"), "afterwards");
    }

    public static void StoppingDoesNotWait()
    {
        var server = new SftpServer();
        server.Put("/a", new string('x', 1_000_000));
        using var files = Speak(server);
        server.IsSilent = true;
        foreach (var work in new Action<CancellationToken>[] { c => files.List("/", c), c => files.Read("/a", 0, 1_000_000, new MemoryStream(), _ => { }, c), c => files.Write("/b", Bytes("x"), 0, _ => { }, c) })
        {
            using var cancel = new CancellationTokenSource(200);
            var watch = Stopwatch.StartNew();
            try { work(cancel.Token); throw new Exception("not stopped"); } catch (OperationCanceledException) { }
            if (watch.ElapsedMilliseconds > 1000) throw new Exception($"waited {watch.ElapsedMilliseconds} ms");
        }
    }

    public static void NothingStaysOpenAfterStopping()
    {
        var server = new SftpServer { Delay = 30 };
        server.Put("/a", new string('x', 1_000_000));
        using (var files = Speak(server))
        {
            for (int i = 0; i < 40; i++)
            {
                using var cancel = new CancellationTokenSource(i * 3);
                try { files.Read("/a", 0, 1_000_000, new MemoryStream(), _ => { }, cancel.Token); } catch (OperationCanceledException) { }
            }
            Same(1, files.List("/").Count);
            Thread.Sleep(300);
        }
        Thread.Sleep(200);
        Same(0, server.OpenHandles, "files left open");
    }

    public static void ManyThreadsAtOnce()
    {
        var server = new SftpServer { Delay = 2 };
        using var files = Speak(server);
        Parallel.For(0, 200, new ParallelOptions { MaxDegreeOfParallelism = 16 }, i =>
        {
            string text = new((char)('a' + i % 26), 1000 * i);
            files.Write("/" + i, Bytes(text), 0, _ => { }, default);
            Same(text, ReadAll(files, "/" + i, i % 2 == 0 ? text.Length : 0));
        });
        Same(200, files.List("/").Count);
    }

    public static void AFarServerIsNotMuchSlower()
    {
        var server = new SftpServer { Delay = 50 };
        server.Put("/a", new string('x', 20_000_000));
        using var files = Speak(server);
        var watch = Stopwatch.StartNew();
        files.Read("/a", 0, 20_000_000, new MemoryStream(), _ => { }, default);
        if (watch.ElapsedMilliseconds > 2500) throw new Exception($"reading took {watch.ElapsedMilliseconds} ms");
    }

    public static void OtherWordsAreNotSftp()
    {
        var from = new Pipe();
        var welcome = Encoding.ASCII.GetBytes("Welcome to this server!\n");
        from.Write(welcome, 0, welcome.Length);
        Fails(ServerTrouble.NoSftp, () => new Sftp(from, new Pipe()));
    }

    // ── Through ssh ──

    private const string User = "tester";
    private static string Hosts => Path.Combine(Folder, "known hosts");

    /// <summary>Nothing of the user's own settings, keys and known servers is read or changed.</summary>
    private static string[] Apart(string config = "none") => new[] { "-F", config, "-oUserKnownHostsFile=\"" + Hosts + "\"", "-oGlobalKnownHostsFile=none", "-oIdentityAgent=none", "-oIdentitiesOnly=yes" };

    private static IServerFiles Connect(SshServer server, Func<string, string?> answer, CancellationToken cancel = default) => Ssh.Connect("127.0.0.1", server.Port, User, answer, cancel, Apart());

    private static Func<string, string?> Answers(string? password, List<string>? asked = null, string? key = "yes") => question =>
    {
        var kind = SshTalk.KindOf(question);
        if (asked != null) lock (asked) asked.Add(kind.ToString());
        return kind switch { SshQuestion.HostKey => key, SshQuestion.Password => password, _ => null };
    };

    private static int RunningSsh() => Process.GetProcessesByName("ssh").Length;

    public static void ThroughSshWithAPassword()
    {
        int before = RunningSsh();
        foreach (string password in new[] { "zażółć gęślą", "a \"b\" %PATH% ^&|", "", "日本 " })
        {
            using var server = new SshServer { Password = password };
            server.Files.Put("/hello.txt", "from the server");
            File.Delete(Hosts);
            var asked = new List<string>();
            string print = "";
            using (var files = Connect(server, q => { if (SshTalk.KindOf(q) == SshQuestion.HostKey) print = SshTalk.FingerprintIn(q); return Answers(password, asked)(q); }))
            {
                Same("HostKey Password", string.Join(" ", asked), "asked");
                Same(server.Fingerprint, print);
                Same("from the server", ReadAll(files, "/hello.txt"));
                files.Write("/zażółć", Bytes("tak"), 0, _ => { }, default);
                Same("tak", server.Files.Get("/zażółć"));
            }
            asked.Clear();
            using (Connect(server, Answers(password, asked))) Same("Password", string.Join(" ", asked), "the second time");
        }
        for (int i = 0; i < 30 && RunningSsh() > before; i++) Thread.Sleep(100);
        Same(before, RunningSsh(), "ssh still running");
    }

    public static void AWrongPasswordIsSentOnce()
    {
        using var server = new SshServer();
        var asked = new List<string>();
        Fails(ServerTrouble.WrongLogin, () => Connect(server, Answers("wrong", asked)));
        Same("HostKey Password", string.Join(" ", asked));
        Same(1, server.Tries.Count(t => t == "password bad"), "sent");
        try { Connect(server, Answers(null)); throw new Exception("connected"); } catch (OperationCanceledException) { }
        Same(1, server.Tries.Count(t => t == "password bad"), "nothing sent when the user gives up");
    }

    public static void TheKeyOfAServerIsGuarded()
    {
        using var server = new SshServer();
        try { Connect(server, Answers(server.Password, key: null)); throw new Exception("connected"); } catch (OperationCanceledException) { }
        Fails(ServerTrouble.RefusedKey, () => Connect(server, Answers(server.Password, key: "no")), "refused");
        Same(0, server.Tries.Count(t => t.StartsWith("password")), "passwords sent");
        using (Connect(server, Answers(server.Password))) { }
        using var other = new SshServer();
        File.WriteAllText(Hosts, File.ReadAllText(Hosts).Replace("]:" + server.Port, "]:" + other.Port));
        Fails(ServerTrouble.ChangedKey, () => Connect(other, Answers(server.Password)), "changed");
        Same(0, other.Tries.Count, "tries with a changed key");
    }

    public static void OtherEndsAreTold()
    {
        int port;
        using (var server = new SshServer { HasSftp = false })
        {
            port = server.Port;
            Fails(ServerTrouble.NoSftp, () => Connect(server, Answers(server.Password)), "no sftp");
        }
        Fails(ServerTrouble.NoAnswer, () => Ssh.Connect("127.0.0.1", port, User, Answers(""), default, Apart()), "nobody there");
        Fails(ServerTrouble.NoAnswer, () => Ssh.Connect("no-such-server.invalid", 22, User, Answers(""), default, Apart()), "no such name");
    }

    public static void ACodeIsAskedFor()
    {
        using var server = new SshServer { AsksForCode = true };
        string asked = "";
        using var files = Connect(server, q => SshTalk.KindOf(q) switch { SshQuestion.HostKey => "yes", SshQuestion.Other => (asked = q) != "" ? "123456" : null, _ => null });
        Same(true, asked.Contains("Verification code"), asked);
        Same(0, files.List("/").Count);
    }

    public static void AKeyWithAPassphrase()
    {
        string keygen = Path.Combine(Path.GetDirectoryName(Ssh.Program)!, "ssh-keygen.exe"), key = Path.Combine(Folder, "my key");
        using (var made = Process.Start(new ProcessStartInfo(keygen, $"-q -t ed25519 -N \"open me\" -C test -f \"{key}\"") { UseShellExecute = false, CreateNoWindow = true })!) made.WaitForExit();
        using var server = new SshServer { TakesKeys = true };
        var more = Apart().Concat(new[] { "-i", key }).ToArray();
        string asked = "", given = "open me";
        string? Answer(string q) => SshTalk.KindOf(q) switch { SshQuestion.HostKey => "yes", SshQuestion.Passphrase => (asked = SshTalk.KeyIn(q)) != "" ? given : null, _ => server.Password };
        using (Ssh.Connect("127.0.0.1", server.Port, User, Answer, default, more)) { }
        Same(key, asked);
        Same("publickey good", server.Tries.Last());
        // Without the passphrase the password is still possible
        foreach (string other in new[] { "", "wrong" })
        {
            given = other;
            using (Ssh.Connect("127.0.0.1", server.Port, User, Answer, default, more)) { }
            Same("password good", server.Tries.Last(), other);
        }
    }

    public static void StoppingWhileConnecting()
    {
        // A door that nobody opens
        var silent = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        silent.Start();
        using var cancel = new CancellationTokenSource(700);
        var watch = Stopwatch.StartNew();
        try { Ssh.Connect("127.0.0.1", ((System.Net.IPEndPoint)silent.LocalEndpoint).Port, User, Answers(""), cancel.Token, Apart()); throw new Exception("connected"); }
        catch (OperationCanceledException) { }
        silent.Stop();
        if (watch.ElapsedMilliseconds > 2000) throw new Exception($"waited {watch.ElapsedMilliseconds} ms");
    }

    public static void AConnectionThatBreaksIsLost()
    {
        using var server = new SshServer();
        using var files = Connect(server, Answers(server.Password));
        server.Files.Put("/a", "x");
        Same(1, files.List("/").Count);
        server.Break();
        Fails(ServerTrouble.Lost, () => files.List("/"));
        Same(false, files.IsAlive, "alive");
    }

    public static void SettingsOfSshCount()
    {
        using var server = new SshServer();
        string config = Path.Combine(Folder, "config");
        File.WriteAllText(config, $"Host work\n  HostName 127.0.0.1\n  Port {server.Port}\n  User {User}\n  RemoteCommand uptime\n  RequestTTY no\n");
        using var files = Ssh.Connect("work", 22, "", Answers(server.Password), default, Apart(config));
        Same(0, files.List("/").Count);
    }

    public static void AProgramNextToThisOneIsNotStarted()
    {
        // "ProxyCommand helper" has to mean the one that the user has installed
        using var server = new SshServer();
        string here = AppDomain.CurrentDomain.BaseDirectory, trap = Path.Combine(here, "margib-trap.cmd"), sprung = Path.Combine(Folder, "sprung"), config = Path.Combine(Folder, "config2");
        File.WriteAllText(trap, $"@echo x> \"{sprung}\"\r\n");
        File.WriteAllText(config, "Host work\n  HostName 127.0.0.1\n  ProxyCommand margib-trap.cmd\n");
        try { Fails(ServerTrouble.NoAnswer, () => Ssh.Connect("work", 22, User, Answers(""), default, Apart(config))); }
        finally { File.Delete(trap); }
        Same(false, File.Exists(sprung), "started");
    }

    public static void APasswordIsNowhereToBeSeen()
    {
        using var server = new SshServer { Password = "Sesame-12345" };
        var seen = new StringBuilder();
        using (Connect(server, q =>
        {
            using var all = new System.Management.ManagementObjectSearcher("SELECT CommandLine FROM Win32_Process WHERE Name = 'ssh.exe' OR Name = 'MarGibFiles.exe'");
            foreach (var one in all.Get()) seen.AppendLine(one["CommandLine"] as string);
            return Answers(server.Password)(q);
        }))
            Same(true, seen.ToString().Contains("sftp"), "the command was looked at");
        Same(false, seen.ToString().Contains("Sesame"), "password in a command");
    }

    /// <summary>A server to try the program with. The password is "test".</summary>
    private static void Serve(int port, bool isOld)
    {
        using var server = new SshServer(port) { Password = "test", HasSftp = !isOld, Shell = isOld ? StartShell : null };
        var files = server.Files;
        foreach (string folder in new[] { "/home", "/home/tester", "/home/tester/public_html", "/home/tester/public_html/images", "/home/tester/Dokumenty", "/home/tester/.config", "/etc" }) files.Folder(folder);
        files.Put("/home/tester/public_html/index.html", "<!DOCTYPE html>\n<html>\n  <body>\n    <h1>Example</h1>\n  </body>\n</html>\n");
        files.Put("/home/tester/public_html/style.css", "h1 { color: teal; }\n");
        files.Put("/home/tester/Dokumenty/zażółć.txt", "Zażółć gęślą jaźń\n");
        files.Put("/home/tester/.profile", "# hidden\n");
        files.Put("/etc/hosts", "127.0.0.1 localhost\n");
        files.Put("/home/tester/public_html/data.unknown", "one\n");
        files.Link("/home/tester/www", "public_html");
        files.Link("/home/tester/broken", "nowhere");
        Console.WriteLine($"port {server.Port}, {server.Fingerprint}");
        for (string? line; (line = Console.ReadLine()) != null;)
            if (line == "names") Console.WriteLine(files.Names);
            else if (line == "break") server.Break();
            else if (line.StartsWith("cat ")) Console.WriteLine(files.Get(line.Substring(4)));
            else if (line.StartsWith("size ")) Console.WriteLine(files.Get(line.Substring(5))?.Length);
            else if (line.StartsWith("cat1 ")) Console.WriteLine(files.Get(line.Substring(5))?.Split('\n')[0]);
            else if (line.StartsWith("change ")) files.Put(line.Substring(7), "changed by somebody else\n");
            else if (line.StartsWith("rights ")) Console.WriteLine(files.RightsOf(line.Substring(7)));
    }

    // ── Speed, only when asked for ──

    private static void Speed(int delay)
    {
        using (var alone = Speak(new SftpServer { Delay = delay }))
        {
            var watch = Stopwatch.StartNew();
            alone.Write("/big", new MemoryStream(new byte[500_000_000]), 0, _ => { }, default);
            Console.WriteLine($"500 MB there without ssh: {watch.Elapsed.TotalSeconds:0.00} s");
        }
        using var server = new SshServer();
        server.Files.Delay = delay;
        server.Files.Folder("/many");
        for (int i = 0; i < 10_000; i++) server.Files.Put($"/many/file {i}.txt", "x");
        using var files = Connect(server, Answers(server.Password));
        void Time(string what, Action work) { var watch = Stopwatch.StartNew(); work(); Console.WriteLine($"{what}: {watch.Elapsed.TotalSeconds:0.00} s"); }
        Time("folder of 10 000", () => files.List("/many"));
        var data = new byte[500_000_000];
        Time("500 MB there", () => files.Write("/big", new MemoryStream(data), 0, _ => { }, default));
        Time("500 MB back", () => files.Read("/big", 0, data.Length, Stream.Null, _ => { }, default));
        Time("200 small files there, one after another", () => { for (int i = 0; i < 200; i++) files.Write("/s" + i, Bytes("small"), 0, _ => { }, default); });
        Time("200 small files back", () => { for (int i = 0; i < 200; i++) ReadAll(files, "/s" + i, 5); });
    }
}
