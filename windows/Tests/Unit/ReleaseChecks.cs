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
            Check.Same((string?)((Dictionary<string, object>)c["newest"])["windows"], Releases.Newest(new JavaScriptSerializer().Serialize(c["releases"]), (string)c["installed"], ReleasePlace.Server)?.Version, (string)c["name"]);
    }

    public static void AddressesAreOursOnly()
    {
        string List(string address) => $"[{{\"tag_name\":\"v9.0.0\",\"draft\":false,\"body\":\"a \\\"quote\\\" ] }}\",\"assets\":[{{\"name\":\"MarGibFiles.exe\",\"browser_download_url\":\"{address}MarGibFiles.exe\"}},{{\"name\":\"MarGibFiles.exe.sig\",\"browser_download_url\":\"{address}MarGibFiles.exe.sig\"}}]}}]";
        Check.Same(Releases.Server + "/9.0.0/MarGibFiles.exe", Releases.Newest(List("https://example.com/"), "3.0.0", ReleasePlace.Server)!.File);
        Check.True(Releases.Newest(List("https://example.com/"), "3.0.0", ReleasePlace.GitHub) == null, "a foreign address");
        Check.Same("https://github.com/MarGib/MarGib-Files/releases/download/v9.0.0/MarGibFiles.exe.sig", Releases.Newest(List("https://github.com/MarGib/MarGib-Files/releases/download/v9.0.0/"), "3.0.0", ReleasePlace.GitHub)!.Signature);
        Check.Throws<FormatException>(() => Releases.Newest("<!doctype html><title>Host</title>", "3.0.0", ReleasePlace.Server));
    }

    /// <summary>Two places on this computer. What each address answers is set by the check.</summary>
    private sealed class Host : IDisposable
    {
        public readonly ConcurrentDictionary<string, Action<HttpListenerContext>> Pages = new();
        public readonly ConcurrentQueue<string> Agents = new();
        public readonly string Address;
        private readonly HttpListener _listener = new();
        private readonly (string, string, string, string, Func<byte[], byte[], bool>) _before = (Releases.Server, Releases.GitHubList, Releases.GitHubFiles, Releases.Scheme, Releases.IsSigned);

        public Host()
        {
            var free = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
            free.Start();
            Address = $"http://localhost:{((IPEndPoint)free.LocalEndpoint).Port}/";
            free.Stop();
            _listener.Prefixes.Add(Address);
            _listener.Start();
            new Thread(Answer) { IsBackground = true }.Start();
            (Releases.Server, Releases.GitHubList, Releases.GitHubFiles, Releases.Scheme) = (Address + "own", Address + "hub", Address + "files/", "http");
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

        public string List(string version) => $"[{{\"tag_name\":\"v{version}\",\"assets\":[{{\"name\":\"MarGibFiles.exe\",\"browser_download_url\":\"{Address}files/{version}/MarGibFiles.exe\"}},{{\"name\":\"MarGibFiles.exe.sig\",\"browser_download_url\":\"{Address}files/{version}/MarGibFiles.exe.sig\"}}]}}]";

        public void Dispose()
        {
            (Releases.Server, Releases.GitHubList, Releases.GitHubFiles, Releases.Scheme, Releases.IsSigned) = _before;
            _listener.Close();
        }
    }

    private static string Find(params ReleasePlace[] places)
    {
        var (found, hasAnswer) = Releases.FindAsync(places, "3.5.1").Result;
        return $"{string.Join(" ", found.Select(r => r.Place + ":" + r.Version))} {(hasAnswer ? "answer" : "silence")}".Trim();
    }

    public static void PlacesAreAskedTogether()
    {
        using var host = new Host();
        const ReleasePlace Own = ReleasePlace.Server, Hub = ReleasePlace.GitHub;
        Check.Same("silence", Find(Own, Hub), "404 everywhere");
        Check.Same("silence", Find(), "no place");
        host.Give("/own/releases.json", "[]");
        Check.Same("answer", Find(Own, Hub), "nothing new, the other is silent");
        host.Give("/own/releases.json", "<html>the page of the host</html>");
        Check.Same("silence", Find(Own), "a page instead of the list");
        host.Give("/hub", host.List("3.5.3"));
        Check.Same("GitHub:3.5.3 answer", Find(Own, Hub), "one of two");
        host.Give("/own/releases.json", host.List("3.5.2"));
        Check.Same("GitHub:3.5.3 answer", Find(Own, Hub), "the higher one");
        Check.Same("Server:3.5.2 answer", Find(Own), "only the chosen place");
        host.Give("/own/releases.json", host.List("3.5.3"));
        Check.Same("Server:3.5.3 GitHub:3.5.3 answer", Find(Hub, Own), "the same in both");
        host.Send("/own/releases.json", "/moved.json");
        host.Give("/moved.json", host.List("3.6.0"));
        Check.Same("Server:3.6.0 answer", Find(Own), "a new address");
        host.Send("/moved.json", "/moved.json");
        Check.Same("silence", Find(Own), "round and round");
        host.Send("/own/releases.json", "ftp://localhost/list");
        Check.Same("silence", Find(Own), "a way that is not safe");
        host.Give("/own/releases.json", new byte[(8 << 20) + 1]);
        Check.Same("silence", Find(Own), "too large");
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
            // The connection breaks in the middle
            host.Pages[$"/{ReleasePlace.Server}/{inside}.exe"] = c => { c.Response.ContentLength64 = exe.Length; c.Response.OutputStream.Write(exe, 0, exe.Length / 2); c.Response.OutputStream.Flush(); c.Response.Abort(); };
            Check.Same("no file", Take("0.0.1", own), "half of the file");
        }
        finally { File.Delete(target); }
    }
}
