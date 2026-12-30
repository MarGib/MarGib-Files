using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Finding and taking a new version, with the cases shared by all systems and a server of its own.</summary>
internal static class ReleaseChecks
{
    private static object Shared(string name) => new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "shared", "releases", name)));

    public static void SignaturesAreTheSameOnEverySystem()
    {
        var all = (Dictionary<string, object>)Shared("signatures.json");
        byte[] key = Convert.FromBase64String((string)all["key"]);
        var cases = (object[])all["cases"];
        Check.Same(10, cases.Length);
        foreach (Dictionary<string, object> c in cases)
        {
            byte[] file = Convert.FromBase64String((string)c["file"]), signature = Convert.FromBase64String((string)c["signature"]);
            Check.Same((bool)c["good"], AuthorSignature.IsSignedWith(key, file, signature), (string)c["name"]);
            Check.True(!AuthorSignature.IsSigned(file, signature), c["name"] + ": the key of the trials is not the author's");
        }
    }

    public static void TheNewestIsTheSameOnEverySystem()
    {
        foreach (Dictionary<string, object> c in (object[])Shared("lists.json"))
            Check.Same((string?)((Dictionary<string, object>)c["newest"])["windows"], Releases.After((string)c["installed"], new[] { Releases.Newest(new JavaScriptSerializer().Serialize(c["releases"]), ReleasePlace.Server, "") }).FirstOrDefault()?.Version, (string)c["name"]);
    }

    public static void AddressesAreOursOnly()
    {
        const string List = "[{\"tag_name\":\"v9.0.0\",\"draft\":false,\"body\":\"a \\\"quote\\\" ] }\",\"assets\":[{\"name\":\"MarGibFiles.exe\",\"browser_download_url\":\"https://example.com/a.exe\"},{\"name\":\"MarGibFiles.exe.sig\"}]}]";
        Check.Same("https://a.example/9.0.0/MarGibFiles.exe", Releases.Newest(List, ReleasePlace.Server, "https://a.example/")!.File);
        Check.Same("https://a.example/9.0.0/MarGibFiles.exe.sig", Releases.Newest(List, ReleasePlace.Server, "https://a.example/")!.Signature);
        Check.Throws<FormatException>(() => Releases.Newest("<!doctype html><title>Host</title>", ReleasePlace.Server, ""));
    }

    public static void AnOwnServerIsSafeOrLocal()
    {
        foreach (var (typed, address) in new[]
        {
            (" https://server.example.com/margib/ ", "https://server.example.com/margib"), ("https://server.example.com:8443/a/releases.json", "https://server.example.com:8443/a"), ("https://server.example.com", "https://server.example.com"),
            ("http://nas/files", "http://nas/files"), ("http://nas.local", "http://nas.local"), ("http://nas.lan/", "http://nas.lan"), ("http://a.internal", "http://a.internal"), ("http://a.home.arpa", "http://a.home.arpa"),
            ("http://10.1.2.3", "http://10.1.2.3"), ("http://172.16.0.1", "http://172.16.0.1"), ("http://172.31.0.1:81", "http://172.31.0.1:81"), ("http://192.168.1.5", "http://192.168.1.5"), ("http://169.254.1.1", "http://169.254.1.1"), ("http://127.0.0.1", "http://127.0.0.1"),
            ("http://[::1]", "http://[::1]"), ("http://[fd00::1]:80", "http://[fd00::1]"), ("http://[fe80::1]", "http://[fe80::1]"),
            ("http://server.example.com", null), ("http://172.32.0.1", null), ("http://172.15.0.1", null), ("http://192.169.0.1", null), ("http://8.8.8.8", null), ("http://134744072", null), ("http://[2001:db8::1]", null), ("http://local.example.com", null),
            ("https://name:word@server.example.com", null), ("https://server.example.com/?a=1", null), ("https://server.example.com/#a", null), ("server.example.com", null), ("ftp://nas", null), ("file:///C:/files", null), ("smb://nas/files", null), ("files", null), (@"\files", null), (@"\\nas", null), (@"\\?\C:\files", null), (@"\\.\C:\files", null), (@"C:\fi*les", null),
            (@" C:\files\ ", @"C:\files"), ("d:/files/releases.json", @"d:\files"), (@"E:\", @"E:\"), (@"\\nas\files", @"\\nas\files"), (@"\\nas.lan\files\margib\", @"\\nas.lan\files\margib"), (@"\\192.168.1.5\files", @"\\192.168.1.5\files"),
            ("https://", null), ("", null)
        }) Check.Same(address, Releases.AddressOf(typed), typed);

        Uri safe = new("https://a.example/"), local = new("http://nas/"), far = new("http://a.example/");
        Check.True(Releases.MayAsk(safe, safe) && Releases.MayAsk(safe, local) && Releases.MayAsk(local, local), "allowed ways");
        Check.True(!Releases.MayAsk(local, safe) && !Releases.MayAsk(far, safe) && !Releases.MayAsk(far, local), "forbidden ways");
        Check.Same("https://a.example/x%2Fy?z=%3D", new Uri(safe, "/x%2Fy?z=%3D").AbsoluteUri, "an address stays as it was sent");
    }

    /// <summary>Two places on this computer. What each address answers is set by the check.</summary>
    private sealed class Host : IDisposable
    {
        public readonly ConcurrentDictionary<string, Action<HttpListenerContext>> Pages = new();
        public readonly ConcurrentQueue<string> Agents = new();
        public readonly string Address;
        private readonly HttpListener _listener = new();
        private readonly (string, string, string, Func<byte[], byte[], bool>) _before = (Releases.Server, Releases.GitHubList, Releases.GitHubFiles, Releases.IsSigned);

        public Host()
        {
            var free = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
            free.Start();
            Address = $"http://localhost:{((IPEndPoint)free.LocalEndpoint).Port}/";
            free.Stop();
            _listener.Prefixes.Add(Address);
            _listener.Start();
            new Thread(Answer) { IsBackground = true }.Start();
            (Releases.Server, Releases.GitHubList, Releases.GitHubFiles) = (Address + "author", Address + "hub", Address + "files");
            Releases.IsSigned = (_, signature) => Encoding.ASCII.GetString(signature) == "good";
        }

        private void Answer()
        {
            while (true)
            {
                HttpListenerContext c;
                try { c = _listener.GetContext(); } catch (Exception ex) when (ex is HttpListenerException or ObjectDisposedException or InvalidOperationException) { return; }
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    Agents.Enqueue(c.Request.UserAgent);
                    try
                    {
                        if (Pages.TryGetValue(c.Request.Url.AbsolutePath, out var page)) page(c); else c.Response.StatusCode = 404;
                        c.Response.Close();
                    }
                    catch (Exception ex) when (ex is HttpListenerException or InvalidOperationException) { }
                });
            }
        }

        public void Give(string path, string text) => Give(path, Encoding.UTF8.GetBytes(text));
        public void Give(string path, byte[] bytes) => Pages[path] = c => c.Response.OutputStream.Write(bytes, 0, bytes.Length);
        public void Send(string path, string to) => Pages[path] = c => { c.Response.StatusCode = 302; c.Response.Headers["Location"] = to; };

        public static string List(string version) => $"[{{\"tag_name\":\"v{version}\",\"assets\":[{{\"name\":\"MarGibFiles.exe\"}},{{\"name\":\"MarGibFiles.exe.sig\"}}]}}]";

        public void Dispose()
        {
            (Releases.Server, Releases.GitHubList, Releases.GitHubFiles, Releases.IsSigned) = _before;
            _listener.Close();
        }
    }

    public static void PlacesAreAskedTogether()
    {
        using var host = new Host();
        const ReleasePlace Author = ReleasePlace.Server, Hub = ReleasePlace.GitHub, Own = ReleasePlace.Own;
        string Find(params ReleasePlace[] places)
        {
            var answers = Task.WhenAll(places.Select(p => Releases.AskAsync(p, host.Address + "copy/"))).Result;
            return $"{string.Join(" ", Releases.After("3.5.1", answers.Select(a => a.Newest)).Select(r => r.Place + ":" + r.Version))} {(answers.Any(a => a.HasAnswer) ? "answer" : "silence")}".Trim();
        }
        Check.Same("silence", Find(Author, Hub, Own), "404 everywhere");
        Check.Same("silence", Find(), "no place");
        host.Give("/author/releases.json", "[]");
        Check.Same("answer", Find(Author, Hub), "nothing new, the other is silent");
        host.Give("/author/releases.json", "<html>the page of the host</html>");
        Check.Same("silence", Find(Author), "a page instead of the list");
        host.Give("/hub", Host.List("3.5.3"));
        Check.Same("GitHub:3.5.3 answer", Find(Author, Hub), "one of two");
        host.Give("/author/releases.json", Host.List("3.5.2"));
        Check.Same("GitHub:3.5.3 Server:3.5.2 answer", Find(Author, Hub), "the higher one first");
        Check.Same("Server:3.5.2 answer", Find(Author), "only the chosen place");
        host.Give("/author/releases.json", Host.List("3.5.3"));
        host.Give("/copy/releases.json", Host.List("3.5.3"));
        Check.Same("Own:3.5.3 Server:3.5.3 GitHub:3.5.3 answer", Find(Hub, Author, Own), "the same everywhere");
        host.Give("/copy/releases.json", Host.List("3.5.0"));
        Check.Same("3.5.0", Releases.AskAsync(Own, host.Address + "copy").Result.Newest?.Version, "an old copy is named too");
        Check.Same("Server:3.5.3 answer", Find(Author, Own), "an old copy does not win");
        Check.Same("answer", Find(Own), "only the old copy");
        Check.True(!Releases.AskAsync(Own, "http://server.example.com").Result.HasAnswer, "no address for this");
        host.Send("/author/releases.json", "/moved.json");
        host.Give("/moved.json", Host.List("3.6.0"));
        Check.Same("Server:3.6.0 answer", Find(Author), "a new address");
        host.Send("/moved.json", "/moved.json");
        Check.Same("silence", Find(Author), "round and round");
        host.Send("/author/releases.json", "http://server.example.com/releases.json");
        Check.Same("silence", Find(Author), "a way that is not safe");
        host.Give("/author/releases.json", new byte[(8 << 20) + 1]);
        Check.Same("silence", Find(Author), "too large");
        Check.Same("MarGibFiles", string.Join(" ", host.Agents.Distinct()), "nothing about the user");
    }

    public static void OnlyTheAnnouncedVersionIsTaken()
    {
        using var host = new Host();
        // This program has the name and the version that the test needs
        string us = typeof(ReleaseChecks).Assembly.Location, target = Path.Combine(Path.GetTempPath(), "MarGibFilesTest-" + Guid.NewGuid().ToString("N") + ".new");
        byte[] exe = File.ReadAllBytes(us);
        var info = FileVersionInfo.GetVersionInfo(us);
        string inside = $"{info.FileMajorPart}.{info.FileMinorPart}.{info.FileBuildPart}";
        Check.Same("MarGib Files", info.ProductName, "the test itself");

        Release Of(ReleasePlace place, string version) => new() { Place = place, Version = version, File = host.Address + $"{place}/{version}.exe", Signature = host.Address + $"{place}/{version}.sig" };
        void Put(ReleasePlace place, string version, byte[] file, string signature) { host.Give($"/{place}/{version}.exe", file); host.Give($"/{place}/{version}.sig", signature); }
        string Take(string installed, params Release[] from)
        {
            string answer = Releases.Take(from, target, installed) switch { true => "taken", false => "no file", null => "foreign" };
            Check.Same(answer == "taken", File.Exists(target), answer + ": the file");
            if (answer == "taken") Check.True(File.ReadAllBytes(target).SequenceEqual(exe), "the same bytes");
            File.Delete(target);
            return answer;
        }
        try
        {
            Release own = Of(ReleasePlace.Server, inside), hub = Of(ReleasePlace.GitHub, inside);
            Check.Same("no file", Take("0.0.1", own, hub), "404");
            Put(ReleasePlace.Server, inside, exe, "good");
            Check.Same("taken", Take("0.0.1", own));
            Check.Same("foreign", Take(inside, own), "it is installed already");
            Put(ReleasePlace.Server, inside, exe, "bad");
            Check.Same("foreign", Take("0.0.1", own), "a bad signature");
            Check.Same("foreign", Take("0.0.1", own, hub), "a bad signature, and nothing in the other place");
            Put(ReleasePlace.GitHub, inside, exe, "good");
            Check.Same("taken", Take("0.0.1", own, hub), "the other place helps");
            Put(ReleasePlace.Server, "9.9.9", exe, "good");
            Check.Same("foreign", Take("0.0.1", Of(ReleasePlace.Server, "9.9.9")), "an old file under a new number");
            Put(ReleasePlace.Server, inside, Encoding.ASCII.GetBytes("MZ and nothing more"), "good");
            Check.Same("foreign", Take("0.0.1", own), "no program");
            Release other = Of(ReleasePlace.Own, "9.9.9");
            Check.Same("Server GitHub", string.Join(" ", Releases.Same(own, new[] { other, hub, own, null }).Select(x => x.Place)), "only the same version steps in");

            // A folder instead of a server
            string folder = Directory.CreateDirectory(target + "-folder").FullName, version = Directory.CreateDirectory(Path.Combine(folder, inside)).FullName;
            try
            {
                Check.True(!Releases.AskAsync(ReleasePlace.Own, folder).Result.HasAnswer, "an empty folder");
                File.WriteAllText(Path.Combine(folder, "releases.json"), Host.List(inside));
                var copy = Releases.AskAsync(ReleasePlace.Own, folder + @"\").Result.Newest!;
                Check.Same(Path.Combine(version, "MarGibFiles.exe"), copy.File);
                Check.Same("no file", Take("0.0.1", copy), "a list without files");
                File.Copy(us, copy.File);
                File.WriteAllText(copy.Signature, "bad");
                Check.Same("foreign", Take("0.0.1", copy), "a bad signature in the folder");
                File.WriteAllText(copy.Signature, "good");
                Check.Same("taken", Take("0.0.1", copy), "from the folder");
                using (new FileStream(copy.File, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) Check.Same("no file", Take("0.0.1", copy), "a file that is locked");
                var clock = Stopwatch.StartNew();
                Check.True(!Releases.AskAsync(ReleasePlace.Own, @"\\192.0.2.1\files").Result.HasAnswer, "a share that is not there");
                Check.True(clock.Elapsed.TotalSeconds < 32, $"it took {clock.Elapsed}");
            }
            finally { Directory.Delete(folder, true); }

            // The connection breaks in the middle
            host.Pages[$"/{ReleasePlace.Server}/{inside}.exe"] = c => { c.Response.ContentLength64 = exe.Length; c.Response.OutputStream.Write(exe, 0, exe.Length / 2); c.Response.OutputStream.Flush(); c.Response.Abort(); };
            Check.Same("no file", Take("0.0.1", own), "half of the file");
        }
        finally { File.Delete(target); }
    }
}
