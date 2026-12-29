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
    public bool RefusesReplacing, RefusesModes, RefusesNewNames;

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
            catch (SocketException) { }
        }) { IsBackground = true }.Start();
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    public string Shown { get { lock (Files) return string.Join(", ", Files.Select(f => $"{f.Key} {f.Value.Mode} {(f.Value.Link != null ? "-> " + f.Value.Link : f.Value.Bytes.Length.ToString())}")); } }

    public void Put(string path, string text, string mode = "-rw-r--r--", string? link = null) { lock (Files) Files[path] = new Entry { Bytes = Encoding.UTF8.GetBytes(text), Mode = mode, Link = link }; }
    public string? Get(string path) { lock (Files) return Files.TryGetValue(path, out var f) ? Encoding.UTF8.GetString(f.Bytes) : null; }

    private void Talk(TcpClient client)
    {
        var utf8 = new UTF8Encoding(false);
        Stream stream = client.GetStream();
        var reader = new StreamReader(stream, utf8);
        bool isSafe = false;
        void Say(string text) { var b = utf8.GetBytes(text + "\r\n"); stream.Write(b, 0, b.Length); }
        TcpListener? data = null;
        string folder = "/", from = "";
        string Full(string p) => p.StartsWith("/", StringComparison.Ordinal) ? p : folder.TrimEnd('/') + "/" + p;
        string Real(string p) { lock (Files) return Files.TryGetValue(p, out var f) && f.Link != null ? Real(f.Link[0] == '/' ? f.Link : p.Substring(0, p.LastIndexOf('/') + 1) + f.Link) : p; }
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
                case "PWD": Say($"257 \"{folder}\""); break;
                case "CWD": folder = Full(rest).Length > 1 ? Full(rest).TrimEnd('/') : "/"; Say("250 ok"); break;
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
                        string at = folder.TrimEnd('/') + "/";
                        string[] lines;
                        lock (Files) lines = Files.Where(f => f.Key.StartsWith(at, StringComparison.Ordinal) && f.Key.IndexOf('/', at.Length) < 0).Select(f => $"{f.Value.Mode} 1 a a {f.Value.Bytes.Length} Jan 1 2024 {f.Key.Substring(at.Length)}{(f.Value.Link != null ? " -> " + f.Value.Link : "")}\r\n").ToArray();
                        var b = utf8.GetBytes(string.Concat(lines));
                        s.Write(b, 0, b.Length);
                    }
                    Say("226 done");
                    break;
                case "RETR":
                    byte[] whole;
                    lock (Files) whole = Files[Real(Full(rest))].Bytes;
                    Say("150 here it is");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe)) s.Write(whole, 0, whole.Length);
                    Say("226 done");
                    break;
                case "STOR":
                    string path = Real(Full(rest));
                    bool isNew;
                    lock (Files) isNew = !Files.ContainsKey(path);
                    if (isNew && RefusesNewNames) { Say("553 Could not create file."); break; }
                    lock (Files) if (isNew) Files[path] = new Entry(); else Files[path].Bytes = new byte[0]; // the old one is gone at once
                    Say("150 give");
                    using (var c = data!.AcceptTcpClient())
                    using (var s = Safe(c.GetStream(), isSafe))
                    {
                        var got = new MemoryStream();
                        var part = new byte[8192];
                        try
                        {
                            for (int n; (n = s.Read(part, 0, part.Length)) > 0;)
                            {
                                got.Write(part, 0, n);
                                lock (Files) if (Files.TryGetValue(path, out var file)) file.Bytes = got.ToArray();
                                OnBytes?.Invoke((int)got.Length);
                                if (got.Length < BreaksAfter) continue;
                                c.Client.LingerState = new LingerOption(true, 0);
                                c.Close();
                                client.Client.LingerState = new LingerOption(true, 0);
                                client.Close();
                                return;
                            }
                        }
                        catch (IOException) { } // the other side has gone
                    }
                    Say("226 done");
                    break;
                case "SIZE":
                    lock (Files) Say(Files.TryGetValue(Real(Full(rest)), out var sized) ? "213 " + sized.Bytes.Length : "550 no such file");
                    break;
                case "DELE":
                    lock (Files) Say(Files.Remove(Full(rest)) ? "250 deleted" : "550 no such file");
                    break;
                case "RNFR": from = Full(rest); lock (Files) Say(Files.ContainsKey(from) ? "350 and to" : "550 no such file"); break;
                case "RNTO":
                    lock (Files)
                    {
                        string to = Full(rest);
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
                case "MKD": Say("257 made"); break;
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
