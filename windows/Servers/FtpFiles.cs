using System.IO;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
using System.Text.RegularExpressions;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Servers;

/// <summary>The files of an FTP or FTPS server. Every request may open a connection of its own, and Windows keeps two of them.</summary>
internal sealed class FtpFiles : IWebsiteFiles
{
    private const int AnswerPatience = 20_000, DataPatience = 30_000;
    private readonly RemoteSite _site;
    private readonly NetworkCredential _login;
    private readonly string _group = Guid.NewGuid().ToString("N");
    private readonly FtpControl _control;
    private int? _givenRights;
    private volatile bool _isClosed;

    public FtpFiles(RemoteSite site, string? password)
    {
        _site = site;
        _login = new NetworkCredential(site.Username, password ?? "");
        _control = new FtpControl(site, password);
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        Certificates.Watch();
    }

    public bool IsAlive => !_isClosed;

    public void Dispose()
    {
        _isClosed = true;
        _control.Dispose();
        try { Request(WebRequestMethods.Ftp.PrintWorkingDirectory, "/").ServicePoint.CloseConnectionGroup(_group); }
        catch (UriFormatException) { }
    }

    // ── Requests ──

    private FtpWebRequest Request(string method, string path)
    {
        string escaped = string.Join("/", path.Split('/').Select(Uri.EscapeDataString)), host = _site.Host.IndexOf(':') >= 0 ? $"[{_site.Host}]" : _site.Host;
        var r = (FtpWebRequest)WebRequest.Create(new Uri($"ftp://{host}:{_site.Port}{escaped}"));
        r.Method = method;
        r.Credentials = _login;
        r.UsePassive = _site.PassiveMode;
        r.UseBinary = true;
        r.EnableSsl = _site.Protocol == "FTPS";
        r.KeepAlive = true;
        r.ConnectionGroupName = _group;
        r.Timeout = AnswerPatience;
        r.ReadWriteTimeout = DataPatience;
        r.Proxy = null;
        return r;
    }

    /// <summary>Does something with the server and gives every trouble the same shape.</summary>
    private T Try<T>(Func<T> work, CancellationToken cancel = default)
    {
        if (_isClosed) throw new ServerException(ServerTrouble.Lost);
        try { return work(); }
        catch (Exception ex) when (ex is WebException or IOException or SocketException or ObjectDisposedException or AuthenticationException or InvalidOperationException && ex is not ServerException)
        {
            cancel.ThrowIfCancellationRequested();
            // A refused certificate comes out of .NET as another kind of error than all other troubles
            if (ex is AuthenticationException or WebException { Status: WebExceptionStatus.TrustFailure or WebExceptionStatus.SecureChannelFailure })
                throw Certificates.TakeRefused(_site.Host, _site.Port) ?? (Exception)new ServerException(ServerTrouble.Failed, ex.Message, ex);
            throw ex is WebException web ? new ServerException(KindOf(web), Said(web), web) : new ServerException(ServerTrouble.Lost, ex.Message, ex);
        }
    }

    private static string Said(WebException ex) => ex.Response is FtpWebResponse { StatusDescription: { Length: > 0 } said } ? said.Trim() : ex.InnerException is { } inner ? $"{ex.Message}\n{inner.Message}" : ex.Message;

    private static ServerTrouble KindOf(WebException ex)
    {
        if (ex.Status is WebExceptionStatus.ConnectFailure or WebExceptionStatus.NameResolutionFailure or WebExceptionStatus.Timeout) return ServerTrouble.NoAnswer;
        if (ex.Response is not FtpWebResponse r || r.StatusCode == FtpStatusCode.Undefined) return ServerTrouble.Lost;
        string said = r.StatusDescription ?? "";
        bool Says(string words) => Regex.IsMatch(said, words, RegexOptions.IgnoreCase);
        return r.StatusCode switch
        {
            FtpStatusCode.NotLoggedIn => ServerTrouble.WrongLogin,
            FtpStatusCode.ServiceNotAvailable or FtpStatusCode.ConnectionClosed or FtpStatusCode.CantOpenData => ServerTrouble.Lost,
            FtpStatusCode.CommandNotImplemented or FtpStatusCode.CommandSyntaxError or FtpStatusCode.ArgumentSyntaxError => ServerTrouble.Unsupported,
            _ when Says("denied|permission|not permitted|forbidden") => ServerTrouble.Denied,
            _ when Says("not empty") => ServerTrouble.NotEmpty,
            _ when Says("already exists|file exists") => ServerTrouble.Taken,
            _ when Says("no such|not found|can't find|cannot find|doesn't exist|does not exist") => ServerTrouble.Missing,
            _ => ServerTrouble.Failed
        };
    }

    private FtpWebResponse Answer(FtpWebRequest request, CancellationToken cancel = default) => Try(() =>
    {
        using (cancel.Register(request.Abort)) return (FtpWebResponse)request.GetResponse();
    }, cancel);

    private void Run(string method, string path) { using (Answer(Request(method, path))) { } }

    private void Name(string from, string to)
    {
        var request = Request(WebRequestMethods.Ftp.Rename, from);
        request.RenameTo = to;
        using (Answer(request)) { }
    }

    // ── Folders ──

    public string FullPath(string path, CancellationToken cancel = default)
    {
        if (path.Length > 0) return path;
        // Also the question that tells whether the user name and the password are right
        using var response = Answer(Request(WebRequestMethods.Ftp.PrintWorkingDirectory, "/"), cancel);
        return "/";
    }

    public string RealPath(string path, CancellationToken cancel = default)
    {
        for (int i = 0; i < 8; i++)
        {
            int slash = path.LastIndexOf('/');
            string folder = path.Substring(0, slash + 1);
            if (Read(folder, cancel).Find(e => e.Entry.Name == path.Substring(slash + 1)).Target is not { Length: > 0 } target) break;
            var parts = new List<string>();
            foreach (string part in (target[0] == '/' ? target : folder + target).Split('/'))
                if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
                else if (part.Length > 0 && part != ".") parts.Add(part);
            path = "/" + string.Join("/", parts);
        }
        return path;
    }

    public string PlaceOf(string folder, CancellationToken cancel = default) => _control.PlaceOf(folder) ?? throw new ServerException(ServerTrouble.Unsupported);

    public List<ServerEntry> List(string folder, CancellationToken cancel = default)
    {
        var all = Read(folder, cancel).ConvertAll(e => e.Entry);
        // The list does not say where a link leads. Without an answer it stays what most of them are, a folder
        foreach (var link in all.Where(e => e.IsLink))
        {
            cancel.ThrowIfCancellationRequested();
            string path = folder.TrimEnd('/') + "/" + link.Name;
            if (_control.IsFolder(path) != false) continue;
            link.IsFolder = false;
            if (SizeOf(path) is >= 0 and var size) link.Size = size; else link.IsBroken = true;
        }
        return all;
    }

    private List<(ServerEntry Entry, string Target)> Read(string folder, CancellationToken cancel)
    {
        var request = Request(WebRequestMethods.Ftp.ListDirectoryDetails, folder.TrimEnd('/') + "/");
        using var response = Answer(request, cancel);
        return Try(() =>
        {
            using var stop = cancel.Register(request.Abort);
            using var reader = new StreamReader(response.GetResponseStream()!, new UTF8Encoding(false));
            var all = new List<(ServerEntry, string)>();
            while (reader.ReadLine() is { } line) if (Parse(line) is { } entry) all.Add(entry);
            return all;
        }, cancel);
    }

    private static readonly Regex Unix = new(@"^([-dl])([-rwxsStT]{9})[.+@]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\w{3}\s+\d{1,2}\s+[\d:]{4,5})\s(.+)$", RegexOptions.Compiled);
    private static readonly Regex Dos = new(@"^(\d\d-\d\d-\d{2,4}\s+\d\d:\d\d\s*(?:AM|PM)?)\s+(<DIR>|\d+)\s+(.+)$", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    /// <summary>One line of a list, and where a link leads.</summary>
    internal static (ServerEntry Entry, string Target)? Parse(string line)
    {
        var entry = new ServerEntry();
        string target = "";
        if (Unix.Match(line) is { Success: true } u)
        {
            entry.IsLink = u.Groups[1].Value == "l";
            entry.IsFolder = u.Groups[1].Value == "d" || entry.IsLink;
            entry.Rights = RightsOf(u.Groups[2].Value);
            entry.Size = entry.IsFolder ? 0 : long.Parse(u.Groups[3].Value, CultureInfo.InvariantCulture);
            entry.Name = u.Groups[5].Value;
            if (entry.IsLink && entry.Name.IndexOf(" -> ", StringComparison.Ordinal) is > 0 and var arrow) (entry.Name, target) = (entry.Name.Substring(0, arrow), entry.Name.Substring(arrow + 4));
            string date = Regex.Replace(u.Groups[4].Value, @"\s+", " ");
            if (DateTime.TryParseExact(date, "MMM d H:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out var time))
            {
                // Without a year it is one of the last twelve months
                if (time > DateTime.Now.AddDays(1)) time = time.AddYears(-1);
            }
            else DateTime.TryParseExact(date, "MMM d yyyy", CultureInfo.InvariantCulture, DateTimeStyles.None, out time);
            entry.Modified = time;
        }
        else if (Dos.Match(line) is { Success: true } d)
        {
            entry.IsFolder = d.Groups[2].Value.Equals("<DIR>", StringComparison.OrdinalIgnoreCase);
            entry.Size = entry.IsFolder ? 0 : long.Parse(d.Groups[2].Value, CultureInfo.InvariantCulture);
            entry.Name = d.Groups[3].Value;
            DateTime.TryParse(d.Groups[1].Value, CultureInfo.InvariantCulture, DateTimeStyles.None, out entry.Modified);
        }
        else return null;
        return entry.Name is "." or ".." || entry.Name.IndexOf('/') >= 0 ? null : (entry, target);
    }

    /// <summary>"rwxr-xr-x" as a number.</summary>
    private static int RightsOf(string text)
    {
        int rights = 0;
        for (int i = 0; i < 9; i++) if (text[i] is not ('-' or 'S' or 'T')) rights |= 256 >> i;
        for (int i = 0; i < 3; i++) if (text[i * 3 + 2] is 's' or 'S' or 't' or 'T') rights |= 2048 >> i;
        return rights;
    }

    /// <summary>With the exact size and time of a file, where the server tells them.</summary>
    public ServerEntry? Look(string path, CancellationToken cancel = default)
    {
        int slash = path.LastIndexOf('/');
        ServerEntry? entry;
        try { entry = Read(path.Substring(0, slash + 1), cancel).ConvertAll(e => e.Entry).Find(e => e.Name == path.Substring(slash + 1)); }
        catch (ServerException ex) when (ex.Trouble == ServerTrouble.Missing) { return null; }
        if (entry is not { IsFolder: false }) return entry;
        if (SizeOf(path) is >= 0 and var size) entry.Size = size;
        try
        {
            using var response = Answer(Request(WebRequestMethods.Ftp.GetDateTimestamp, path), cancel);
            entry.Listed = entry.Modified;
            entry.Modified = response.LastModified;
            entry.Exact = DateTime.SpecifyKind(response.LastModified, DateTimeKind.Utc);
        }
        catch (ServerException ex) when (!ex.EndsAll) { }
        return entry;
    }

    public long SizeOf(string path)
    {
        try
        {
            using var response = Answer(Request(WebRequestMethods.Ftp.GetFileSize, path));
            return response.ContentLength;
        }
        catch (ServerException ex) when (!ex.EndsAll) { return -1; }
    }

    // ── Changes ──

    public void NewFolder(string path) => Run(WebRequestMethods.Ftp.MakeDirectory, path);

    public void Rename(string from, string to)
    {
        // Many servers put the file in place of another one without a word
        if (!from.Equals(to, StringComparison.OrdinalIgnoreCase) && (SizeOf(to) >= 0 || _control.IsFolder(to) == true)) throw new ServerException(ServerTrouble.Taken);
        Name(from, to);
    }

    public void DeleteFile(string path) => Run(WebRequestMethods.Ftp.DeleteFile, path);

    public void DeleteFolder(string path)
    {
        try { Run(WebRequestMethods.Ftp.RemoveDirectory, path); }
        catch (ServerException ex) when (ex.Trouble is ServerTrouble.Failed or ServerTrouble.Denied && Read(path, default).Count > 0) { throw new ServerException(ServerTrouble.NotEmpty, ex.Said, ex); }
    }

    public bool Replace(string from, string to)
    {
        try { Name(from, to); return true; }
        catch (ServerException ex) when (!ex.EndsAll) { } // some servers do not put one file in place of another
        string old = from + ".old";
        Name(to, old);
        try { Name(from, to); }
        catch (ServerException)
        {
            try { Name(old, to); }
            catch (ServerException ex) { throw new IOException(T("The old file is on the server under the name {0}.", old), ex); }
            throw;
        }
        try { DeleteFile(old); }
        catch (ServerException ex) when (!ex.EndsAll) { }
        return true;
    }

    /// <summary>
    /// The rights are also right when the server cannot change them but gives every new file the same ones. For the time
    /// there is a command that many servers know, and the others keep the time of the copy.
    /// </summary>
    public bool SetAbout(string path, int rights, DateTime modified)
    {
        if (modified > DateTime.MinValue) _control.SetTime(path, modified.ToUniversalTime());
        if (rights < 0 || _control.SetRights(path, rights)) return true;
        _givenRights ??= Look(path)?.Rights ?? -1;
        return _givenRights == rights;
    }

    public bool SetRights(string path, int rights) => _control.SetRights(path, rights);

    // ── Exactly ──

    private bool _isRough;

    public List<ServerEntry> ListExactly(string folder, CancellationToken cancel = default)
    {
        if (!_isRough)
            try
            {
                using var stop = cancel.Register(_control.Dispose);
                if (Try(() => _control.List(folder), cancel) is { } lines) return lines.Select(ParseExact).Where(e => e != null).ToList()!;
                _isRough = true;
            }
            catch (ServerException ex) when (ex.Trouble != ServerTrouble.Missing)
            {
                cancel.ThrowIfCancellationRequested();
                _isRough = true; // the server knows the command, but its lists do not come through
            }
        return List(folder, cancel);
    }

    public ServerEntry? LookExactly(string path, CancellationToken cancel = default)
    {
        if (_isRough || !_control.Can("MLST")) return Look(path, cancel);
        // Some servers write the whole path here
        return _control.Look(path) is { } line && line.IndexOf(' ') is > 0 and var end ? ParseExact(line.Substring(0, end + 1) + path.Substring(path.LastIndexOf('/') + 1)) : null;
    }

    /// <summary>"type=file;size=12;modify=20261230101500;UNIX.mode=0644; page.html"</summary>
    internal static ServerEntry? ParseExact(string line)
    {
        int end = line.IndexOf(' ');
        if (end < 0) return null;
        var entry = new ServerEntry { Name = line.Substring(end + 1) };
        foreach (string fact in line.Substring(0, end).Split(';'))
        {
            int at = fact.IndexOf('=');
            if (at < 0) continue;
            string value = fact.Substring(at + 1);
            switch (fact.Substring(0, at).ToLowerInvariant())
            {
                case "type":
                    string type = value.ToLowerInvariant();
                    if (type is "cdir" or "pdir") return null;
                    entry.IsLink = type.IndexOf("link", StringComparison.Ordinal) >= 0;
                    entry.IsFolder = type == "dir" || entry.IsLink;
                    break;
                case "size": long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out entry.Size); break;
                case "modify":
                    if (value.Length >= 14 && DateTime.TryParseExact(value.Substring(0, 14), "yyyyMMddHHmmss", CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var time))
                        (entry.Exact, entry.Modified) = (time, time.ToLocalTime());
                    break;
                case "unix.mode":
                    try { entry.Rights = Convert.ToInt32(value, 8) & 0xFFF; } catch (FormatException) { }
                    break;
            }
        }
        if (entry.IsFolder) entry.Size = 0;
        return entry.Name is "" or "." or ".." || entry.Name.IndexOf('/') >= 0 ? null : entry;
    }

    public void WriteOver(string path, Stream from, Action<int> sent, CancellationToken cancel) => Write(path, from, 0, sent, cancel); // a server empties the file first

    public bool CopyInside(string from, string to, CancellationToken cancel) => false;
    public long FreeSpace(string folder) => -1;

    // ── Files ──

    public void Read(string path, long from, long size, Stream to, Action<int> got, CancellationToken cancel)
    {
        var request = Request(WebRequestMethods.Ftp.DownloadFile, path);
        request.ContentOffset = from;
        using var stop = cancel.Register(request.Abort);
        var response = Answer(request, cancel);
        bool isWhole = false;
        try
        {
            using var stream = Try(response.GetResponseStream, cancel)!;
            var buffer = new byte[1 << 17];
            for (int n; (n = Try(() => stream.Read(buffer, 0, buffer.Length), cancel)) > 0;)
            {
                to.Write(buffer, 0, n);
                got(n);
            }
            isWhole = true;
        }
        finally { Close(request, isWhole, response); }
    }

    public void Write(string path, Stream from, long at, Action<int> sent, CancellationToken cancel)
    {
        var request = Request(at > 0 ? WebRequestMethods.Ftp.AppendFile : WebRequestMethods.Ftp.UploadFile, path);
        using var stop = cancel.Register(request.Abort);
        bool isWhole = false;
        try
        {
            using (var stream = Try(request.GetRequestStream, cancel))
            {
                var buffer = new byte[1 << 17];
                for (int n; (n = from.Read(buffer, 0, buffer.Length)) > 0;)
                {
                    Try(() => { stream.Write(buffer, 0, n); return true; }, cancel);
                    sent(n);
                }
                isWhole = true;
            }
            using (Answer(request, cancel)) { }
        }
        finally { Close(request, isWhole, null); }
    }

    /// <summary>What was stopped in the middle must not wait for the rest of the file.</summary>
    private static void Close(FtpWebRequest request, bool isWhole, FtpWebResponse? response)
    {
        if (!isWhole) request.Abort();
        try { response?.Dispose(); } catch (WebException) { }
    }
}
