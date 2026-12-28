using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Authentication;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>FTP and FTPS servers: the list of saved ones, reading folders, and copying files and whole folders.</summary>
public static class RemoteClientService
{
    // ── Saved sites ──

    private static string SitesPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MarGibFiles", "sites.ini");

    public static List<RemoteSite> LoadSites()
    {
        var list = new List<RemoteSite>();
        try
        {
            if (!File.Exists(SitesPath)) return list;
            foreach (string raw in File.ReadAllLines(SitesPath, Encoding.UTF8))
            {
                var p = raw.Split('|');
                if (p.Length < 5 || p[2].Trim().Length == 0) continue;
                list.Add(new RemoteSite
                {
                    Name = p[0], Protocol = p[1], Host = p[2],
                    Port = int.TryParse(p[3], out int port) ? port : 21,
                    Username = p[4],
                    RemotePath = p.Length > 5 && p[5].Length > 0 ? p[5] : "/",
                    PassiveMode = p.Length <= 6 || p[6] != "0"
                });
            }
        }
        catch (IOException) { }
        return list;
    }

    public static void SaveSites(List<RemoteSite> sites)
    {
        static string Clean(string s) => s.Replace("|", "/").Replace("\r", "").Replace("\n", "");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SitesPath)!);
            File.WriteAllLines(SitesPath, sites.Select(s => string.Join("|", Clean(s.Name), s.Protocol, Clean(s.Host), s.Port, Clean(s.Username), Clean(s.RemotePath), s.PassiveMode ? "1" : "0")), Encoding.UTF8);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    // ── Requests ──

    /// <summary>One login used for many requests. Windows keeps its connection open between them.</summary>
    private sealed class Session
    {
        private readonly RemoteSite _site;
        private readonly NetworkCredential _login;
        private readonly string _group = Guid.NewGuid().ToString("N");

        public Session(RemoteSite site, string? password)
        {
            _site = site;
            _login = new NetworkCredential(site.Username, password ?? "");
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            Certificates.Watch();
        }

        public FtpWebRequest Request(string method, string path)
        {
            string escaped = string.Join("/", path.Split('/').Select(Uri.EscapeDataString));
            var r = (FtpWebRequest)WebRequest.Create(new Uri($"ftp://{_site.Host}:{_site.Port}{escaped}"));
            r.Method = method;
            r.Credentials = _login;
            r.UsePassive = _site.PassiveMode;
            r.UseBinary = true;
            r.EnableSsl = _site.Protocol == "FTPS";
            r.KeepAlive = true;
            r.ConnectionGroupName = _group;
            r.Timeout = 20_000;
            r.ReadWriteTimeout = 30_000;
            r.Proxy = null;
            return r;
        }

        public FtpWebResponse Answer(FtpWebRequest request) => Connect(() => (FtpWebResponse)request.GetResponse());

        /// <summary>A refused certificate comes out of .NET as another kind of error than all other troubles with a server.</summary>
        public T Connect<T>(Func<T> open)
        {
            try { return open(); }
            catch (AuthenticationException ex)
            {
                var refused = Certificates.TakeRefused(_site.Host, _site.Port);
                throw new WebException(refused?.Message ?? ex.Message, (Exception?)refused ?? ex, WebExceptionStatus.TrustFailure, null);
            }
        }

        public void Run(string method, string path)
        {
            using var response = Answer(Request(method, path));
        }

        public List<FileEntryItem> List(string folder)
        {
            string path = folder.EndsWith("/", StringComparison.Ordinal) ? folder : folder + "/";
            using var response = Answer(Request(WebRequestMethods.Ftp.ListDirectoryDetails, path));
            using var reader = new StreamReader(response.GetResponseStream()!, new UTF8Encoding(false));
            var result = new List<FileEntryItem>();
            while (reader.ReadLine() is { } line)
                if (ParseLine(line, path) is { } entry) result.Add(entry);
            return result;
        }
    }

    public static Task<List<FileEntryItem>> ListFtpAsync(RemoteSite site, string folder, string? password) => Task.Run(() =>
    {
        folder = "/" + folder.Trim('/', ' ');
        var items = new List<FileEntryItem>();
        if (folder != "/")
        {
            int slash = folder.LastIndexOf('/');
            items.Add(new FileEntryItem { Name = "..", FullPath = slash == 0 ? "/" : folder.Substring(0, slash), IsDirectory = true, IsParentEntry = true, IsRemote = true });
        }
        try { items.AddRange(new Session(site, password).List(folder)); }
        catch (WebException ex)
        {
            if (ex.InnerException is UnknownCertificateException refused) throw refused;
            throw new IOException(Explain(ex), ex);
        }
        return items;
    });

    private static readonly Regex Unix = new(@"^([-dl])[-rwxsStT]{9}[.+@]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\w{3}\s+\d{1,2}\s+[\d:]{4,5})\s(.+)$", RegexOptions.Compiled);
    private static readonly Regex Dos = new(@"^(\d\d-\d\d-\d{2,4}\s+\d\d:\d\d\s*(?:AM|PM)?)\s+(<DIR>|\d+)\s+(.+)$", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    internal static FileEntryItem? ParseLine(string line, string folder)
    {
        string name;
        bool isFolder, isLink = false;
        long size;
        DateTime time;
        if (Unix.Match(line) is { Success: true } u)
        {
            isLink = u.Groups[1].Value == "l";
            isFolder = u.Groups[1].Value == "d" || isLink;
            size = isFolder ? 0 : long.Parse(u.Groups[2].Value, CultureInfo.InvariantCulture);
            name = u.Groups[4].Value;
            if (isLink && name.IndexOf(" -> ", StringComparison.Ordinal) is var arrow && arrow > 0) name = name.Substring(0, arrow);
            string date = Regex.Replace(u.Groups[3].Value, @"\s+", " ");
            if (DateTime.TryParseExact(date, "MMM d H:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out time))
            {
                // Without a year it is one of the last twelve months
                if (time > DateTime.Now.AddDays(1)) time = time.AddYears(-1);
            }
            else DateTime.TryParseExact(date, "MMM d yyyy", CultureInfo.InvariantCulture, DateTimeStyles.None, out time);
        }
        else if (Dos.Match(line) is { Success: true } d)
        {
            isFolder = d.Groups[2].Value.Equals("<DIR>", StringComparison.OrdinalIgnoreCase);
            size = isFolder ? 0 : long.Parse(d.Groups[2].Value, CultureInfo.InvariantCulture);
            name = d.Groups[3].Value;
            DateTime.TryParse(d.Groups[1].Value, CultureInfo.InvariantCulture, DateTimeStyles.None, out time);
        }
        else return null;

        if (name is "." or ".." || name.IndexOf('/') >= 0) return null;
        return new FileEntryItem
        {
            Name = name, FullPath = folder.TrimEnd('/') + "/" + name, IsRemote = true, IsDirectory = isFolder, SizeBytes = size, Modified = time,
            Extension = isFolder ? "" : Path.GetExtension(SafeName(name)).TrimStart('.').ToUpperInvariant(),
            AttributesText = isLink ? "→" : ""
        };
    }

    /// <summary>A name from a server may hold characters that Windows does not allow, or try to point to another folder.</summary>
    internal static string SafeName(string name)
    {
        var bad = Path.GetInvalidFileNameChars();
        string clean = new string(name.Select(c => Array.IndexOf(bad, c) >= 0 ? '_' : c).ToArray()).TrimEnd('.', ' ');
        return clean.Length == 0 ? "_" : clean;
    }

    private static string Explain(WebException ex)
    {
        if (ex.Response is FtpWebResponse r)
        {
            string server = (r.StatusDescription ?? "").Trim();
            return r.StatusCode == FtpStatusCode.NotLoggedIn ? T("The server refused the user name or the password.") + "\n" + server : server.Length > 0 ? server : ex.Message;
        }
        return ex.InnerException is { } inner and not UnknownCertificateException ? $"{ex.Message}\n{inner.Message}" : ex.Message;
    }

    /// <summary>With these errors every further file would fail as well.</summary>
    private static bool EndsJob(WebException ex) =>
        ex.Status is WebExceptionStatus.ConnectFailure or WebExceptionStatus.NameResolutionFailure or WebExceptionStatus.Timeout or WebExceptionStatus.TrustFailure
            or WebExceptionStatus.SecureChannelFailure or WebExceptionStatus.ConnectionClosed or WebExceptionStatus.ReceiveFailure or WebExceptionStatus.SendFailure
        || ex.Response is FtpWebResponse { StatusCode: FtpStatusCode.NotLoggedIn or FtpStatusCode.ServiceNotAvailable };

    // ── Copying files and whole folders ──

    private sealed class Step
    {
        public string From = "", To = "";
        public long Size;
        public bool IsFolder;
        public DateTime Modified;
    }

    /// <summary>
    /// Copies from a server (<paramref name="download"/>) or to it. A file that fails does not stop the others;
    /// a lost connection or a wrong password does.
    /// </summary>
    /// <param name="mayReplace">Asked once with the names that exist on the server; false leaves them alone.</param>
    public static Task CopyAsync(RemoteSite site, string? password, bool download, List<FileEntryItem> items, string target, TransferJob job, Func<List<string>, bool?> mayReplace) => Task.Factory.StartNew(() =>
    {
        try
        {
            var session = new Session(site, password);
            var steps = new List<Step>();
            if (download) PlanDownload(session, items, target, steps, job); else PlanUpload(session, items, target, steps, job, mayReplace);
            Run(session, download, steps, job);
        }
        catch (OperationCanceledException)
        {
            job.DetailText = T("Cancelled");
            job.IsFailed = true;
        }
        catch (Exception ex) when (ex is WebException or IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            string text = ex is WebException web ? Explain(web) : ex.Message;
            job.Errors.Add(text);
            job.DetailText = text.Replace('\n', ' ');
            job.IsFailed = true;
        }
    }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);

    private static void PlanDownload(Session session, List<FileEntryItem> items, string target, List<Step> steps, TransferJob job)
    {
        var stack = new Stack<(FileEntryItem Item, string To)>();
        foreach (var it in Enumerable.Reverse(items))
        {
            // What is already here is never replaced: the arriving file or folder gets a new name beside it
            string to = Path.Combine(target, SafeName(it.Name));
            stack.Push((it, File.Exists(to) || Directory.Exists(to) ? TransferService.FreeName(to) : to));
        }
        while (stack.Count > 0)
        {
            job.Cts.Token.ThrowIfCancellationRequested();
            var (it, to) = stack.Pop();
            if (!it.IsDirectory) { steps.Add(new Step { From = it.FullPath, To = to, Size = it.SizeBytes, Modified = it.Modified }); continue; }
            if (it.AttributesText == "→") { job.Errors.Add(T("{0} is a link to a folder and was skipped.", it.FullPath)); continue; }
            steps.Add(new Step { From = it.FullPath, To = to, IsFolder = true });
            try
            {
                foreach (var child in session.List(it.FullPath)) stack.Push((child, Path.Combine(to, SafeName(child.Name))));
            }
            catch (WebException ex) when (!EndsJob(ex)) { job.Errors.Add($"{it.FullPath}\n{Explain(ex)}"); }
        }
        long needed = steps.Sum(s => s.Size);
        string root = Path.GetPathRoot(target) ?? "";
        if (!root.StartsWith(@"\\", StringComparison.Ordinal) && new DriveInfo(root).AvailableFreeSpace is var free && free < needed)
            throw new IOException(T("Not enough space: {0} needed, {1} free.", FileEntryItem.FormatBytes(needed), FileEntryItem.FormatBytes(free)));
    }

    private static void PlanUpload(Session session, List<FileEntryItem> items, string target, List<Step> steps, TransferJob job, Func<List<string>, bool?> mayReplace)
    {
        string root = target.TrimEnd('/');
        var existing = new Dictionary<string, HashSet<string>>();
        HashSet<string> NamesIn(string folder)
        {
            if (existing.TryGetValue(folder, out var names)) return names;
            try { names = new HashSet<string>(session.List(folder.Length == 0 ? "/" : folder).Select(x => x.Name)); }
            catch (WebException ex) when (!EndsJob(ex)) { names = new HashSet<string>(); } // the folder is not there yet
            return existing[folder] = names;
        }

        var replaced = new List<string>();
        var stack = new Stack<(string From, bool IsFolder, long Size, string Folder)>();
        foreach (var it in Enumerable.Reverse(items)) stack.Push((it.FullPath, it.IsDirectory, it.SizeBytes, root));
        while (stack.Count > 0)
        {
            job.Cts.Token.ThrowIfCancellationRequested();
            var (from, isFolder, size, folder) = stack.Pop();
            string name = Path.GetFileName(from.TrimEnd('\\')), to = folder + "/" + name;
            bool there = NamesIn(folder).Contains(name);
            if (!isFolder)
            {
                if (there) replaced.Add(to);
                steps.Add(new Step { From = from, To = to, Size = size });
                continue;
            }
            if (there) NamesIn(to); else { steps.Add(new Step { From = from, To = to, IsFolder = true }); existing[to] = new HashSet<string>(); }
            foreach (var e in DirectoryReader.Read(from))
            {
                string child = Path.Combine(from, e.Name);
                if (e.IsLink && e.IsDirectory) job.Errors.Add(T("{0} is a link to a folder and was skipped.", child));
                else stack.Push((child, e.IsDirectory, e.Size, to));
            }
        }
        if (replaced.Count == 0) return;
        switch (mayReplace(replaced))
        {
            case null: throw new OperationCanceledException();
            case false:
                var keep = new HashSet<string>(replaced);
                steps.RemoveAll(s => !s.IsFolder && keep.Contains(s.To));
                break;
        }
    }

    private static void Run(Session session, bool download, List<Step> steps, TransferJob job)
    {
        long total = Math.Max(1, steps.Sum(s => s.Size)), done = 0, lastReport = -1000;
        int files = steps.Count(s => !s.IsFolder), finished = 0;
        var clock = Stopwatch.StartNew();
        var undo = new UndoAction { Title = job.Title };
        var buffer = new byte[1 << 17];

        void Report(string name)
        {
            if (clock.ElapsedMilliseconds - lastReport < 100) return;
            lastReport = clock.ElapsedMilliseconds;
            job.Percent = Math.Min(100, done * 100.0 / total);
            job.SpeedText = $"{done / Math.Max(0.1, clock.Elapsed.TotalSeconds) / 1048576:0.0} MB/s";
            job.DetailText = $"{finished}/{files} • {FileEntryItem.FormatBytes(done)} / {FileEntryItem.FormatBytes(total)} • {name}";
        }

        void Pump(Stream from, Stream to, string name)
        {
            int n;
            while ((n = from.Read(buffer, 0, buffer.Length)) > 0)
            {
                job.PauseEvent.Wait(job.Cts.Token);
                job.Cts.Token.ThrowIfCancellationRequested();
                to.Write(buffer, 0, n);
                done += n;
                Report(name);
            }
        }

        foreach (var s in steps)
        {
            job.Cts.Token.ThrowIfCancellationRequested();
            long before = done;
            try
            {
                if (download && s.IsFolder)
                {
                    Directory.CreateDirectory(SafeCopy.Long(s.To));
                    undo.Steps.Add(new UndoStep { Kind = UndoStepKind.CreatedFolder, To = s.To, IsDirectory = true });
                }
                else if (download) Download(session, s, stream => Pump(stream.From, stream.To, Path.GetFileName(s.To)), undo);
                else if (s.IsFolder) session.Run(WebRequestMethods.Ftp.MakeDirectory, s.To);
                else Upload(session, s, stream => Pump(stream.From, stream.To, Path.GetFileName(s.From)));
                if (!s.IsFolder) finished++;
            }
            catch (WebException ex) when (!EndsJob(ex)) { done = before + s.Size; job.Errors.Add($"{s.From}\n{Explain(ex)}"); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException && ex.InnerException is not System.Net.Sockets.SocketException) { done = before + s.Size; job.Errors.Add($"{s.From}\n{ex.Message}"); }
        }
        if (undo.Steps.Count > 0) HistoryService.Record(undo);
        job.Percent = 100;
        job.SpeedText = "";
        string count = $"{finished}/{files} • {FileEntryItem.FormatBytes(done)}";
        job.DetailText = job.Errors.Count == 0 ? $"{T("Done")} • {count}" : T("Errors: {0}. {1}", job.Errors.Count, count);
        job.IsDone = true;
    }

    private static void Download(Session session, Step s, Action<(Stream From, Stream To)> pump, UndoAction undo)
    {
        string part = s.To + SafeCopy.PartSuffix;
        try
        {
            var request = session.Request(WebRequestMethods.Ftp.DownloadFile, s.From);
            using (var response = session.Answer(request))
            using (var from = response.GetResponseStream()!)
            using (var to = new FileStream(SafeCopy.Long(part), FileMode.Create, FileAccess.Write))
            {
                try { pump((from, to)); }
                catch (OperationCanceledException) { request.Abort(); throw; }
            }
            if (s.Size > 0 && new FileInfo(SafeCopy.Long(part)).Length != s.Size) throw new IOException(T("The connection ended before the whole file arrived."));
            if (s.Modified > DateTime.MinValue) File.SetLastWriteTime(SafeCopy.Long(part), s.Modified);
            SafeCopy.Rename(part, s.To);
            undo.Steps.Add(new UndoStep { Kind = UndoStepKind.Created, To = s.To });
        }
        catch
        {
            try { File.Delete(SafeCopy.Long(part)); } catch (IOException) { }
            throw;
        }
    }

    private static void Upload(Session session, Step s, Action<(Stream From, Stream To)> pump)
    {
        using var from = new FileStream(SafeCopy.Long(s.From), FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, FileOptions.SequentialScan);
        var request = session.Request(WebRequestMethods.Ftp.UploadFile, s.To);
        request.ContentLength = from.Length;
        try
        {
            using (var to = session.Connect(request.GetRequestStream))
            {
                try { pump((from, to)); }
                catch (OperationCanceledException) { request.Abort(); throw; }
            }
            using var response = session.Answer(request);
        }
        catch (OperationCanceledException)
        {
            // Half a file on the server would look like a whole one
            for (int attempt = 0; attempt < 6; attempt++)
            {
                // The server may still be busy with the file
                try { session.Run(WebRequestMethods.Ftp.DeleteFile, s.To); break; }
                catch (WebException) { Thread.Sleep(700); }
            }
            throw;
        }
    }

    // ── SFTP ──

    /// <summary>Opens the SFTP program of Windows in a console, where it asks for the password itself.</summary>
    public static void LaunchBuiltInSftp(RemoteSite site)
    {
        string sftp = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "OpenSSH", "sftp.exe");
        if (!File.Exists(sftp)) sftp = "sftp.exe";
        static string Clean(string s) => s.Replace("\"", "").Replace("%", "");
        string target = $"{Clean(site.Username)}@{Clean(site.Host)}:{Clean(site.RemotePath)}";
        Process.Start(new ProcessStartInfo("cmd.exe", $"/k \"\"{sftp}\" -P {site.Port} \"{target}\"\"") { UseShellExecute = true });
    }
}
