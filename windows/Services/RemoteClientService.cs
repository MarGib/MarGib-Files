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
    private sealed class Session : IDisposable
    {
        private readonly RemoteSite _site;
        private readonly NetworkCredential _login;
        private readonly string _group = Guid.NewGuid().ToString("N");
        public readonly FtpControl Control;

        public Session(RemoteSite site, string? password)
        {
            _site = site;
            _login = new NetworkCredential(site.Username, password ?? "");
            Control = new FtpControl(site, password);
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

        public void Rename(string from, string to)
        {
            var request = Request(WebRequestMethods.Ftp.Rename, from);
            request.RenameTo = to;
            using var response = Answer(request);
        }

        /// <summary>Null when the server does not tell it.</summary>
        public long? SizeOf(string path)
        {
            try
            {
                using var response = Answer(Request(WebRequestMethods.Ftp.GetFileSize, path));
                return response.ContentLength;
            }
            catch (WebException ex) when (!EndsJob(ex)) { return null; }
        }

        public void Dispose() => Control.Dispose();

        /// <param name="onEntry">Gets the rights of every file and where a link leads, as the server writes them.</param>
        public List<FileEntryItem> List(string folder, Action<string, string, string>? onEntry = null)
        {
            string path = folder.EndsWith("/", StringComparison.Ordinal) ? folder : folder + "/";
            using var response = Answer(Request(WebRequestMethods.Ftp.ListDirectoryDetails, path));
            using var reader = new StreamReader(response.GetResponseStream()!, new UTF8Encoding(false));
            var result = new List<FileEntryItem>();
            while (reader.ReadLine() is { } line)
                if (ParseLine(line, path) is { } entry)
                {
                    result.Add(entry);
                    if (onEntry == null || Unix.Match(line) is not { Success: true } u) continue;
                    string name = u.Groups[4].Value;
                    onEntry(entry.Name, line.Substring(1, 9), line[0] == 'l' && name.IndexOf(" -> ", StringComparison.Ordinal) is var at and > 0 ? name.Substring(at + 4) : "");
                }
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
        try
        {
            using var session = new Session(site, password);
            items.AddRange(session.List(folder));
        }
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
            Name = name, FullPath = folder.TrimEnd('/') + "/" + name, IsRemote = true, IsDirectory = isFolder, SizeBytes = isFolder ? -1 : size, Modified = time,
            Extension = isFolder ? "" : Path.GetExtension(SafeName(name)).TrimStart('.').ToLowerInvariant(),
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

        /// <summary>There is a file with this name on the server.</summary>
        public bool Replaces;

        /// <summary>Its rights, such as "rwxr-xr-x"; empty when the server does not tell them.</summary>
        public string Rights = "";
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
            using var session = new Session(site, password);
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
        var planned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var it in Enumerable.Reverse(items))
        {
            // What is already here is never replaced: the arriving file or folder gets a new name beside it
            string to = Path.Combine(target, SafeName(it.Name));
            if (planned.Contains(to) || File.Exists(to) || Directory.Exists(to)) to = TransferService.FreeName(to, planned.Contains);
            planned.Add(to);
            stack.Push((it, to));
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
        var about = new Dictionary<string, (string Rights, string Link)>();
        HashSet<string> NamesIn(string folder)
        {
            if (existing.TryGetValue(folder, out var names)) return names;
            try { names = new HashSet<string>(session.List(folder.Length == 0 ? "/" : folder, (name, rights, link) => about[folder + "/" + name] = (rights, link)).Select(x => x.Name)); }
            catch (WebException ex) when (!EndsJob(ex)) { names = new HashSet<string>(); } // the folder is not there yet
            return existing[folder] = names;
        }

        // A new file put in place of a link would leave the real one as it was
        string Real(string path)
        {
            for (int i = 0; i < 8 && about.TryGetValue(path, out var a) && a.Link.Length > 0; i++)
            {
                var parts = new List<string>();
                foreach (string part in (a.Link[0] == '/' ? a.Link : path.Substring(0, path.LastIndexOf('/') + 1) + a.Link).Split('/'))
                    if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
                    else if (part.Length > 0 && part != ".") parts.Add(part);
                path = "/" + string.Join("/", parts);
                NamesIn(path.Substring(0, path.LastIndexOf('/')));
            }
            return path;
        }

        var replaced = new List<string>();
        var planned = new HashSet<string>();
        var stack = new Stack<(string From, bool IsFolder, long Size, string Folder)>();
        foreach (var it in Enumerable.Reverse(items)) stack.Push((it.FullPath, it.IsDirectory, it.SizeBytes, root));
        while (stack.Count > 0)
        {
            job.Cts.Token.ThrowIfCancellationRequested();
            var (from, isFolder, size, folder) = stack.Pop();
            string name = Path.GetFileName(from.TrimEnd('\\')), to = folder + "/" + name;
            bool there = NamesIn(folder).Contains(name);
            if (isFolder && folder == root)
            {
                string plain = name;
                for (int n = 1; planned.Contains(to); n++) if (!NamesIn(folder).Contains(name = $"{plain} ({n})")) (to, there) = (folder + "/" + name, false);
                planned.Add(to);
            }
            if (!isFolder)
            {
                // Files with one name from different folders: none of them may replace another
                for (int n = 1; planned.Contains(to); n++)
                {
                    string numbered = $"{Path.GetFileNameWithoutExtension(name)} ({n}){Path.GetExtension(name)}";
                    if (!NamesIn(folder).Contains(numbered)) (to, there) = (folder + "/" + numbered, false);
                }
                planned.Add(to);
                if (there) to = Real(to);
                if (there) replaced.Add(to);
                steps.Add(new Step { From = from, To = to, Size = size, Replaces = there, Rights = there && about.TryGetValue(to, out var a) ? a.Rights : "" });
                continue;
            }
            if (there) NamesIn(to); else { steps.Add(new Step { From = from, To = to, IsFolder = true }); existing[to] = new HashSet<string>(); NamesIn(folder).Add(name); }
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
                else Upload(session, s, stream => Pump(stream.From, stream.To, Path.GetFileName(s.From)), job);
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

    /// <summary>
    /// Sends a file under another name and gives it the right one when it is whole. Until then the old file stays as it
    /// was, whether the user cancels or the connection breaks.
    /// </summary>
    private static void Upload(Session session, Step s, Action<(Stream From, Stream To)> pump, TransferJob job)
    {
        string folder = s.To.Substring(0, s.To.LastIndexOf('/') + 1), part = $"{folder}.mg-{Guid.NewGuid().ToString("N").Substring(0, 16)}.part";
        try
        {
            using (var from = new FileStream(SafeCopy.Long(s.From), FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, FileOptions.SequentialScan))
            {
                var request = session.Request(WebRequestMethods.Ftp.UploadFile, part);
                request.ContentLength = from.Length;
                using (var to = session.Connect(request.GetRequestStream))
                {
                    try { pump((from, to)); }
                    catch { request.Abort(); throw; }
                }
                using (session.Answer(request)) { }
                if (session.SizeOf(part) is { } size && size != from.Length) throw new IOException(T("The connection ended before the whole file arrived."));
            }
            job.Cts.Token.ThrowIfCancellationRequested();
            bool hasRights = s.Rights.Length == 0 || session.Control.SetRights(part, s.Rights) || HasRights(session, part, s.Rights);
            Replace(session, part, s);
            if (!hasRights) job.Errors.Add($"{s.To}\n{T("The file was replaced, but its permissions on the server may be different now.")}");
        }
        catch (Exception ex) when (ex is OperationCanceledException or WebException or IOException)
        {
            // The server may still be busy with the file. When it cannot be reached at all, the part stays there
            for (int attempt = 0; attempt < 6; attempt++)
                try { session.Run(WebRequestMethods.Ftp.DeleteFile, part); break; }
                catch (WebException lost) when (lost.Status is WebExceptionStatus.ConnectFailure or WebExceptionStatus.NameResolutionFailure or WebExceptionStatus.Timeout) { break; }
                catch (WebException) { Thread.Sleep(700); }
            throw;
        }
    }

    private static bool HasRights(Session session, string path, string rights)
    {
        int slash = path.LastIndexOf('/');
        string found = "";
        session.List(path.Substring(0, slash + 1), (name, r, _) => { if (name == path.Substring(slash + 1)) found = r; });
        return found == rights;
    }

    private static void Replace(Session session, string part, Step s)
    {
        try { session.Rename(part, s.To); return; }
        catch (WebException ex) when (s.Replaces && !EndsJob(ex)) { } // some servers do not put one file in place of another
        string old = part.Substring(0, part.Length - 4) + "old";
        session.Rename(s.To, old);
        try { session.Rename(part, s.To); }
        catch (WebException)
        {
            try { session.Rename(old, s.To); }
            catch (WebException ex) { throw new IOException(T("The old file is on the server under the name {0}.", old), ex); }
            throw;
        }
        try { session.Run(WebRequestMethods.Ftp.DeleteFile, old); }
        catch (WebException ex) when (!EndsJob(ex)) { }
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
