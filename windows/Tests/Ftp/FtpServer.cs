using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace MarGibFiles.Tests;

/// <summary>A small FTP server on this computer that keeps its files in the memory and can misbehave.</summary>
internal sealed class FtpServer : IDisposable
{
    public sealed class Entry
    {
        public byte[] Bytes = new byte[0];
        public string Mode = "-rw-r--r--";
        public string? Link;
        public DateTime Time = new(2024, 1, 1, 12, 0, 0, DateTimeKind.Utc);
    }

    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly List<TcpClient> _clients = new();

    /// <summary>Whole paths of files. Folders are only those that hold one, and the first one.</summary>
    public readonly SortedDictionary<string, Entry> Files = new(StringComparer.Ordinal);
    public readonly List<string> Log = new();

    /// <summary>The connection breaks after so many bytes of a file.</summary>
    public int BreaksAfter = int.MaxValue;

    /// <summary>Called while a file arrives, with the number of its bytes.</summary>
    public Action<int>? OnBytes;
    /// <summary>With it files get the time of a clock that is wrong by so much.</summary>
    public TimeSpan? Clock;

    /// <summary>Knows the newer commands, with exact lists.</summary>
    public bool IsExact;

    private string Facts(string path, bool isFolder)
    {
        if (isFolder) return "type=dir;modify=20240101120000;UNIX.mode=0755;";
        var f = Files[path];
        int mode = 0;
        foreach (char c in f.Mode.Substring(1)) mode = mode << 1 | (c == '-' ? 0 : 1);
        return $"type={(f.Link != null ? "OS.unix=symlink" : "file")};size={f.Bytes.Length};modify={f.Time:yyyyMMddHHmmss};UNIX.mode=0{Convert.ToString(mode, 8)};";
    }

    private static string TimeOf(DateTime time) => (DateTime.UtcNow - time).TotalDays > 180 ? time.ToString("MMM d  yyyy", System.Globalization.CultureInfo.InvariantCulture) : time.ToString("MMM d HH:mm", System.Globalization.CultureInfo.InvariantCulture);
    public bool HidesLinks, RefusesReplacing, RefusesModes, RefusesNewNames;

    /// <summary>Gets the old name and the new one.</summary>
    public Func<string, string, bool>? RefusesRename;

    /// <summary>With it the server speaks FTPS.</summary>
    public X509Certificate2? Certificate;

    public static X509Certificate2 NewCertificate()
    {
        using var key = RSA.Create(2048);
        using var made = new CertificateRequest("CN=127.0.0.1", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1).CreateSelfSigned(DateTimeOffset.Now.AddDays(-1), DateTimeOffset.Now.AddDays(1));
        return new X509Certificate2(made.Export(X509ContentType.Pfx));
    }

    private Stream Safe(Stream stream, bool isWanted)
    {
        if (Certificate == null || !isWanted) return stream;
        var safe = new SslStream(stream);
        safe.AuthenticateAsServer(Certificate, false, SslProtocols.Tls12, false);
        return safe;
    }

    public FtpServer()
    {
        _listener.Start();
        new Thread(() =>
        {
            try
            {
                while (true)
                {
                    var client = _listener.AcceptTcpClient();
                    lock (_clients) _clients.Add(client);
                    new Thread(() => { try { Talk(client); } catch (Exception ex) when (ex is IOException or ObjectDisposedException or SocketException or InvalidOperationException) { } }) { IsBackground = true }.Start();
                }
            }
            catch (Exception ex) when (ex is SocketException or InvalidOperationException) { } // it was put away
        }) { IsBackground = true }.Start();
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    public string Shown { get { lock (Files) return string.Join(", ", Files.Select(f => $"{f.Key} {f.Value.Mode} {(f.Value.Link != null ? "-> " + f.Value.Link : f.Value.Bytes.Length.ToString())}")); } }

    public void Put(string path, string text, string mode = "-rw-r--r--", string? link = null) { lock (Files) Files[path] = new Entry { Bytes = Encoding.UTF8.GetBytes(text), Mode = mode, Link = link }; }
    public string? Get(string path) { lock (Files) return Files.TryGetValue(path, out var f) ? Encoding.UTF8.GetString(f.Bytes) : null; }

    /// <summary>Folders that were made. Those in the path of a file are there too.</summary>
    public readonly HashSet<string> Folders = new();
    public int SendsOnly = int.MaxValue;
    private bool IsFolder(string path) { lock (Files) return path == "/" || Folders.Contains(path) || Files.Keys.Concat(Folders).Any(k => k.StartsWith(path + "/", StringComparison.Ordinal)); }
    private IEnumerable<string> FoldersIn(string at) => Files.Keys.Select(k => k.Substring(0, k.LastIndexOf('/') + 1)).Concat(Folders.Select(f => f + "/")).Where(k => k.Length > at.Length && k.StartsWith(at, StringComparison.Ordinal)).Select(k => k.Substring(at.Length, k.IndexOf('/', at.Length) - at.Length)).Distinct();

    private void Talk(TcpClient client)
    {
        var utf8 = new UTF8Encoding(false);
        Stream stream = client.GetStream();
        var reader = new StreamReader(stream, utf8);
        bool isSafe = false;
        void Say(string text) { var b = utf8.GetBytes(text + "\r\n"); stream.Write(b, 0, b.Length); }
        TcpListener? data = null;
        string folder = "/", from = "";
        long start = 0;
        string Full(string p) => p.StartsWith("/", StringComparison.Ordinal) ? p : folder.TrimEnd('/') + "/" + p;
        string Real(string p)
        {
            // Links on the way count too
            string at = "";
            lock (Files)
                foreach (string part in p.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
                    if (part == "..") at = at.Substring(0, Math.Max(0, at.LastIndexOf('/')));
                    else if (Files.TryGetValue(at + "/" + part, out var f) && f.Link != null) at = Real(f.Link[0] == '/' ? f.Link : at + "/" + f.Link).TrimEnd('/');
                    else at += "/" + part;
            return at.Length == 0 ? "/" : at;
        }
        // The folder with its links followed, and the name itself
        string At(string p) { p = Full(p).TrimEnd('/'); int slash = p.LastIndexOf('/'); return Real(p.Substring(0, slash + 1)).TrimEnd('/') + p.Substring(slash); }
        Say("220 ready");
        while (reader.ReadLine() is { } line)
        {
            lock (Log) Log.Add(line);
            int space = line.IndexOf(' ');
            string word = (space < 0 ? line : line.Substring(0, space)).ToUpperInvariant(), rest = space < 0 ? "" : line.Substring(space + 1);
            switch (word)
            {
                case "AUTH" when Certificate != null:
                    Say("234 begin");
                    stream = Safe(stream, true);
                    reader = new StreamReader(stream, utf8);
                    break;
                case "PROT": isSafe = rest == "P"; Say("200 ok"); break;
                case "USER": Say("331 password"); break;
                case "PASS": Say("230 in"); break;
                case "PWD": Say($"257 \"{Real(folder).Replace("\"", "\"\"")}\" is where you are"); break;
                case "CWD":
                    string into = Full(rest).Length > 1 ? Full(rest).TrimEnd('/') : "/";
                    if (!IsFolder(Real(into))) { Say("550 no such folder"); break; }
                    folder = into;
                    Say("250 ok");
                    break;
                case "EPSV": Say("500 no"); break;
                case "PASV":
                    data?.Stop();
                    data = new TcpListener(IPAddress.Loopback, 0);
                    data.Start();
                    int port = ((IPEndPoint)data.LocalEndpoint).Port;
                    Say($"227 Entering Passive Mode (127,0,0,1,{port / 256},{port % 256})");
                    break;
                case "LIST":
                    Say("150 here");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe))
                    {
                        string at = Real(folder).TrimEnd('/') + "/";
                        string[] lines;
                        lock (Files) lines = FoldersIn(at).Select(f => $"drwxr-xr-x 1 a a 0 Jan 1 2024 {f}\r\n").Concat(Files.Where(f => f.Key.StartsWith(at, StringComparison.Ordinal) && f.Key.IndexOf('/', at.Length) < 0).Select(f => $"{(HidesLinks && f.Value.Link != null ? "drwxr-xr-x" : f.Value.Mode)} 1 a a {f.Value.Bytes.Length} {TimeOf(f.Value.Time)} {f.Key.Substring(at.Length)}{(!HidesLinks && f.Value.Link != null ? " -> " + f.Value.Link : "")}\r\n")).ToArray();
                        var b = utf8.GetBytes(string.Concat(lines));
                        s.Write(b, 0, b.Length);
                    }
                    Say("226 done");
                    break;
                case "MLSD" when IsExact:
                    Say("150 here");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe))
                    {
                        string at = Real(folder).TrimEnd('/') + "/";
                        lock (Files)
                        {
                            var lines = new[] { "type=cdir;modify=20240101120000; .\r\n" }.Concat(FoldersIn(at).Select(f => $"{Facts("", true)} {f}\r\n")).Concat(Files.Keys.Where(f => f.StartsWith(at, StringComparison.Ordinal) && f.IndexOf('/', at.Length) < 0).Select(f => $"{Facts(f, false)} {f.Substring(at.Length)}\r\n"));
                            var b = utf8.GetBytes(string.Concat(lines));
                            s.Write(b, 0, b.Length);
                        }
                    }
                    Say("226 done");
                    break;
                case "MLST" when IsExact:
                    lock (Files)
                    {
                        string whole1 = At(rest);
                        if (Files.ContainsKey(whole1)) Say($"250-about\r\n {Facts(whole1, false)} {whole1}\r\n250 end");
                        else Say(IsFolder(Real(Full(rest))) ? $"250-about\r\n {Facts("", true)} {whole1}\r\n250 end" : "550 no such file");
                    }
                    break;
                case "MFMT" when IsExact:
                    lock (Files)
                    {
                        string timed = At(rest.Substring(rest.IndexOf(' ') + 1));
                        if (!Files.TryGetValue(timed, out var f)) { Say("550 no such file"); break; }
                        f.Time = DateTime.ParseExact(rest.Substring(0, 14), "yyyyMMddHHmmss", null, System.Globalization.DateTimeStyles.AssumeUniversal | System.Globalization.DateTimeStyles.AdjustToUniversal);
                    }
                    Say("213 ok");
                    break;
                case "FEAT" when IsExact: Say("211-Features:\r\n MDTM\r\n MFMT\r\n MLST type*;size*;modify*;UNIX.mode*;\r\n SIZE\r\n211 End"); break;
                case "RETR":
                    byte[] whole;
                    lock (Files) whole = Files.TryGetValue(Real(Full(rest)), out var asked) ? asked.Bytes.Skip((int)start).ToArray() : null!;
                    if (whole == null) { Say("550 no such file"); break; }
                    start = 0;
                    Say("150 here it is");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe)) s.Write(whole, 0, Math.Min(whole.Length, SendsOnly));
                    Say(whole.Length > SendsOnly ? "426 broken" : "226 done");
                    break;
                case "REST": start = long.Parse(rest); Say("350 from there"); break;
                case "STOR" or "APPE":
                    string path = Real(Full(rest));
                    bool isNew;
                    lock (Files) isNew = !Files.ContainsKey(path);
                    if (isNew && RefusesNewNames) { Say("553 Could not create file."); break; }
                    lock (Files) if (isNew) Files[path] = new Entry(); else if (word == "STOR") Files[path].Bytes = new byte[0]; // the old one is gone at once
                    Say("150 give");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe))
                    {
                        var got = new MemoryStream();
                        lock (Files) got.Write(Files[path].Bytes, 0, Files[path].Bytes.Length);
                        int already = (int)got.Length;
                        var part = new byte[8192];
                        try
                        {
                            for (int n; (n = s.Read(part, 0, part.Length)) > 0;)
                            {
                                got.Write(part, 0, n);
                                lock (Files) if (Files.TryGetValue(path, out var file)) file.Bytes = got.ToArray();
                                OnBytes?.Invoke((int)got.Length);
                                if (got.Length - already < BreaksAfter) continue;
                                c.Client.LingerState = new LingerOption(true, 0);
                                c.Close();
                                client.Client.LingerState = new LingerOption(true, 0);
                                client.Close();
                                return;
                            }
                        }
                        catch (IOException) { } // the other side has gone
                    }
                    if (Clock is { } wrong) lock (Files) if (Files.TryGetValue(path, out var stored)) stored.Time = DateTime.UtcNow + wrong;
                    Say("226 done");
                    break;
                case "SIZE":
                    lock (Files) Say(Files.TryGetValue(Real(Full(rest)), out var sized) ? "213 " + sized.Bytes.Length : "550 no such file");
                    break;
                case "DELE":
                    lock (Files) Say(Files.Remove(At(rest)) ? "250 deleted" : "550 no such file");
                    break;
                case "RNFR": from = At(rest); lock (Files) Say(Files.ContainsKey(from) ? "350 and to" : "550 no such file"); break;
                case "RNTO":
                    lock (Files)
                    {
                        string to = At(rest);
                        if (RefusesRename?.Invoke(from, to) == true) { Say("550 Permission denied."); break; }
                        if (RefusesReplacing && Files.ContainsKey(to)) { Say("550 Cannot create a file when that file already exists."); break; }
                        Files[to] = Files[from];
                        Files.Remove(from);
                    }
                    Say("250 renamed");
                    break;
                case "SITE":
                    var words = rest.Split(new[] { ' ' }, 3);
                    if (RefusesModes || words[0] != "CHMOD") { Say("500 no"); break; }
                    lock (Files)
                    {
                        if (!Files.TryGetValue(Full(words[2]), out var f)) { Say("550 no such file"); break; }
                        string mode = "-";
                        foreach (char d in words[1]) mode += string.Concat("rwx".Select((c, i) => ((d - '0') >> (2 - i) & 1) == 1 ? c : '-'));
                        f.Mode = mode;
                    }
                    Say("200 changed");
                    break;
                case "QUIT": Say("221 bye"); return;
                case "MKD":
                    lock (Files) Say(Files.ContainsKey(Full(rest)) || !Folders.Add(Full(rest).TrimEnd('/')) ? "550 File exists" : "257 made");
                    break;
                case "RMD":
                    string gone = At(rest);
                    lock (Files) Say(Files.Keys.Concat(Folders).Any(k => k.StartsWith(gone + "/", StringComparison.Ordinal)) ? "550 Directory not empty" : Folders.Remove(gone) ? "250 gone" : "550 no such folder");
                    break;
                case "MDTM": lock (Files) Say(Files.TryGetValue(Real(Full(rest)), out var dated) ? $"213 {dated.Time:yyyyMMddHHmmss}" : "550 no such file"); break;
                case "FEAT": Say("500 none"); break;
                default: Say("200 ok"); break;
            }
        }
    }

    public void Dispose()
    {
        _listener.Stop();
        lock (_clients) foreach (var c in _clients) c.Close();
    }
}
