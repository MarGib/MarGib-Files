using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Cache;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using MarGibFiles.Models;

namespace MarGibFiles.Services;

/// <summary>Where new versions are published. When several have the same one, the first of them gives it.</summary>
public enum ReleasePlace { Own, Server, GitHub }

public sealed class Release
{
    public ReleasePlace Place;

    /// <summary>Three numbers.</summary>
    public string Version = "";
    public string File = "", Signature = "";
}

/// <summary>What a place has said. Without an answer the newest version is null too.</summary>
public sealed class PlaceAnswer
{
    public ReleasePlace Place;
    public bool HasAnswer;
    public Release? Newest;
}

/// <summary>What the user has chosen in the settings; null as long as the start value holds, which a later version may change.</summary>
public static class UpdateOptions
{
    public static bool? Server, GitHub, Own;

    /// <summary>As it was typed.</summary>
    public static string OwnServer = "";

    public static bool Uses(ReleasePlace place) => place switch
    {
        ReleasePlace.Own => Own ?? StartValues.UpdateFromOwnServer,
        ReleasePlace.Server => Server ?? StartValues.UpdateFromServer,
        _ => GitHub ?? StartValues.UpdateFromGitHub
    };

    public static List<ReleasePlace> Places => new[] { ReleasePlace.Own, ReleasePlace.Server, ReleasePlace.GitHub }.Where(Uses).ToList();
}

/// <summary>
/// Finds the newest version, and takes its file. No place is trusted: a file counts only with the signature of the author,
/// and only when it is the version that was announced, so an old one cannot be given out as new.
/// </summary>
public static class Releases
{
    public const string FileName = "MarGibFiles.exe";

    /// <summary>All addresses are made from this one. The list of the server names only versions and files.</summary>
    internal static string Server = "https://files.margib.smallhost.pl";
    internal static string GitHubList = "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30", GitHubFiles = "https://github.com/MarGib/MarGib-Files/releases/download";

    /// <summary>For the tests, which have a key of their own.</summary>
    internal static Func<byte[], byte[], bool> IsSigned = AuthorSignature.IsSigned;

    private const int LargestList = 8 << 20, LargestFile = 100 << 20, LargestSignature = 1 << 10, MostRedirects = 5;
    private static readonly TimeSpan ListTime = TimeSpan.FromSeconds(15);

    // ── Looking ──

    /// <summary>Asks one place, for the newest version that it has, which can also be older than this one.</summary>
    public static Task<PlaceAnswer> AskAsync(ReleasePlace place, string ownServer) => Task.Run(() =>
    {
        try
        {
            string own = place == ReleasePlace.Own ? AddressOf(ownServer)?.TrimEnd('\\') ?? throw new FormatException() : "", slash = IsFolder(own + "\\") ? "\\" : "/";
            string from = place switch { ReleasePlace.Own => own + slash + "releases.json", ReleasePlace.Server => Server + "/releases.json", _ => GitHubList };
            string files = place switch { ReleasePlace.Own => own + slash, ReleasePlace.Server => Server + "/", _ => GitHubFiles + "/v" };
            return new PlaceAnswer { Place = place, HasAnswer = true, Newest = Newest(Encoding.UTF8.GetString(Get(from, LargestList, ListTime)), place, files) };
        }
        catch (Exception ex) when (IsNoAnswer(ex)) { return new PlaceAnswer { Place = place }; }
    });

    /// <summary>What is newer than the given version, the highest first.</summary>
    public static List<Release> After(string installed, IEnumerable<Release?> answers) =>
        answers.OfType<Release>().Where(r => Compare(r.Version, installed) > 0).OrderByDescending(r => new Version(r.Version)).ThenBy(r => r.Place).ToList();

    /// <summary>The chosen one, and the other places with the same version, for when the first fails.</summary>
    public static List<Release> Same(Release chosen, IEnumerable<Release?> answers) =>
        answers.OfType<Release>().Where(r => r != chosen && r.Version == chosen.Version).OrderBy(r => r.Place).Prepend(chosen).ToList();

    /// <summary>A whole path on a disk, or in a folder that another computer shares.</summary>
    private static bool IsFolder(string typed) => Regex.IsMatch(typed, @"^([A-Za-z]:|\\\\[^\\/?.*][^\\/]*[\\/][^\\/]+)([\\/]|\z)");

    /// <summary>The address of a server of the user, or a folder, without what is not needed; null when it is none that may be asked.</summary>
    public static string? AddressOf(string typed)
    {
        typed = typed.Trim();
        if (IsFolder(typed))
        {
            const string File = @"\releases.json";
            string folder = typed.Replace('/', '\\').TrimEnd('\\');
            if (folder.IndexOfAny(new[] { '?', '*', '"', '<', '>', '|' }) >= 0) return null;
            if (folder.EndsWith(File, StringComparison.OrdinalIgnoreCase)) folder = folder.Substring(0, folder.Length - File.Length);
            return folder.Length == 2 ? folder + '\\' : folder;
        }
        if (typed.IndexOfAny(new[] { '?', '#', '@' }) >= 0 || !Uri.TryCreate(typed, UriKind.Absolute, out var address) || !MayAsk(address)) return null;
        string whole = address.AbsoluteUri.TrimEnd('/');
        const string List = "/releases.json";
        return (whole.EndsWith(List, StringComparison.OrdinalIgnoreCase) ? whole.Substring(0, whole.Length - List.Length) : whole).TrimEnd('/');
    }

    /// <summary>Without a safe connection only in a local network. Even there a file has to have the signature.</summary>
    /// <param name="from">The address that has sent the program here.</param>
    internal static bool MayAsk(Uri address, Uri? from = null) => address.Host.Length > 0 && (address.Scheme == Uri.UriSchemeHttps || address.Scheme == Uri.UriSchemeHttp && from?.Scheme != Uri.UriSchemeHttps && IsLocal(address));

    private static bool IsLocal(Uri address)
    {
        string name = address.DnsSafeHost;
        if (!IPAddress.TryParse(name, out var ip)) return name.IndexOf('.') < 0 || new[] { ".local", ".lan", ".internal", ".home.arpa" }.Any(end => name.EndsWith(end, StringComparison.OrdinalIgnoreCase));
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        byte[] b = ip.GetAddressBytes();
        return IPAddress.IsLoopback(ip) || (ip.AddressFamily == AddressFamily.InterNetworkV6 ? ip.IsIPv6LinkLocal || (b[0] & 0xfe) == 0xfc
            : b[0] == 10 || b[0] == 172 && b[1] is >= 16 and < 32 || b[0] == 192 && b[1] == 168 || b[0] == 169 && b[1] == 254);
    }

    private static bool IsNoAnswer(Exception ex) => ex is WebException or IOException or FormatException or ProtocolViolationException or NotSupportedException;

    /// <summary>The highest version that has a file for Windows and its signature; null when there is none.</summary>
    /// <param name="address">What comes before the number of the version. The list does not say where its files are.</param>
    /// <exception cref="FormatException">This is no list, but for example a page of the host.</exception>
    internal static Release? Newest(string list, ReleasePlace place, string address)
    {
        list = list.Trim();
        if (!list.StartsWith("[", StringComparison.Ordinal) || !list.EndsWith("]", StringComparison.Ordinal)) throw new FormatException();
        Release? best = null;
        foreach (string one in Objects(list))
        {
            if (Is(one, "draft") || Is(one, "prerelease") || !Regex.IsMatch(Text(one, "tag_name"), @"^v?[0-9]{1,4}(\.[0-9]{1,4}){2}\z")) continue;
            string version = Text(one, "tag_name").TrimStart('v');
            if (best != null && Compare(version, best.Version) <= 0) continue;
            var files = Regex.Match(one, "\"assets\"\\s*:\\s*\\[(.*)\\]", RegexOptions.Singleline) is { Success: true } m ? Objects(m.Groups[1].Value) : new List<string>();
            string file = address + version + (address.EndsWith("\\", StringComparison.Ordinal) ? '\\' : '/') + FileName;
            if (files.Exists(f => Text(f, "name") == FileName) && files.Exists(f => Text(f, "name") == FileName + ".sig")) best = new Release { Place = place, Version = version, File = file, Signature = file + ".sig" };
        }
        return best;
    }

    /// <summary>By numbers, so 3.10 comes after 3.9.</summary>
    internal static int Compare(string a, string b) => new Version(a).CompareTo(new Version(b));

    // ── Taking ──

    /// <summary>One at a time: a shared folder that has gone can hold a read for minutes, and nothing ends it.</summary>
    private static readonly SemaphoreSlim Reading = new(1);

    /// <summary>A file of a folder, read as a whole, so nobody can change it between the check and the installation.</summary>
    private static byte[] Read(string path, int most)
    {
        if (!Reading.Wait(ListTime)) throw new IOException(path);
        byte[]? all = null;
        Exception? problem = null;
        int steps = 0;
        var end = new ManualResetEventSlim();
        new Thread(() =>
        {
            try
            {
                using var from = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                if (from.Length > most) throw new IOException(path);
                var bytes = new byte[from.Length];
                for (int at = 0, size; at < bytes.Length; at += size)
                {
                    if ((size = from.Read(bytes, at, Math.Min(1 << 20, bytes.Length - at))) == 0) throw new EndOfStreamException(path);
                    Interlocked.Increment(ref steps);
                }
                all = bytes;
            }
            catch (Exception ex) { problem = ex; }
            finally { Reading.Release(); end.Set(); }
        }) { IsBackground = true }.Start();
        for (int seen = -1, now; !end.Wait(ListTime); seen = now)
            if ((now = Volatile.Read(ref steps)) == seen || now == 0) throw new IOException(path);
        return all ?? throw new IOException(path, problem);
    }

    /// <summary>Takes the file from the first place that has a good one, and writes it only then.</summary>
    /// <returns>True when it is there. False when no place could give it; null when what they gave is not from the author.</returns>
    public static bool? Take(IEnumerable<Release> places, string target, string installed)
    {
        bool wasForeign = false;
        foreach (var release in places)
        {
            try
            {
                byte[] file = Get(release.File, LargestFile, TimeSpan.MaxValue), signature = Get(release.Signature, LargestSignature, ListTime);
                if (IsSigned(file, signature))
                {
                    File.WriteAllBytes(target, file);
                    if (IsVersion(target, release.Version) && Compare(release.Version, installed) > 0) return true;
                    File.Delete(target);
                }
                wasForeign = true;
            }
            catch (Exception ex) when (IsNoAnswer(ex) && !File.Exists(target)) { }
        }
        return wasForeign ? null : false;
    }

    /// <summary>An old file with a good signature could be given out under a new number.</summary>
    private static bool IsVersion(string path, string version)
    {
        var info = FileVersionInfo.GetVersionInfo(path);
        return info.ProductName == "MarGib Files" && $"{info.FileMajorPart}.{info.FileMinorPart}.{info.FileBuildPart}" is var inside && Compare(inside, version) == 0;
    }

    // ── The network and folders ──

    /// <summary>Tells nothing about the user, not even the version of the program.</summary>
    private static byte[] Get(string address, int most, TimeSpan time)
    {
        if (IsFolder(address)) return Read(address, most);
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        var clock = Stopwatch.StartNew();
        Uri at = new(address), from = at;
        for (int turn = 0; turn <= MostRedirects; turn++)
        {
            if (!MayAsk(at, from)) throw new WebException(at.Scheme);
            from = at;
            var ask = (HttpWebRequest)WebRequest.Create(at);
            (ask.UserAgent, ask.AllowAutoRedirect, ask.CachePolicy) = ("MarGibFiles", false, new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore));
            ask.Timeout = ask.ReadWriteTimeout = (int)Math.Max(1, Math.Min(30_000, (time - clock.Elapsed).TotalMilliseconds));
            using var answer = (HttpWebResponse)ask.GetResponse();
            if ((int)answer.StatusCode is 301 or 302 or 303 or 307 or 308)
            {
                at = new Uri(at, answer.Headers[HttpResponseHeader.Location] ?? throw new WebException(address));
                continue;
            }
            if (answer.StatusCode != HttpStatusCode.OK || answer.ContentLength > most) throw new WebException(answer.StatusDescription);
            using var stream = answer.GetResponseStream()!;
            var all = new MemoryStream();
            var part = new byte[1 << 16];
            for (int size; (size = stream.Read(part, 0, part.Length)) > 0;)
            {
                all.Write(part, 0, size);
                if (all.Length > most || clock.Elapsed > time) throw new WebException(address);
            }
            // A connection that broke can look like the end
            if (answer.ContentLength >= 0 && all.Length != answer.ContentLength) throw new WebException(address);
            return all.ToArray();
        }
        throw new WebException(address);
    }

    // ── The list ──

    /// <summary>The objects of an array, each as its text.</summary>
    private static List<string> Objects(string array)
    {
        var result = new List<string>();
        bool isText = false;
        int depth = 0, start = 0;
        for (int i = 0; i < array.Length; i++)
        {
            char c = array[i];
            if (isText && c == '\\') i++;
            else if (c == '"') isText = !isText;
            else if (isText) { }
            else if (c == '{' && depth++ == 0) start = i;
            else if (c == '}' && --depth == 0) result.Add(array.Substring(start, i - start + 1));
        }
        return result;
    }

    private static string Text(string of, string key) => Regex.Match(of, $"\"{key}\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"") is { Success: true } m ? m.Groups[1].Value : "";
    private static bool Is(string of, string key) => Regex.IsMatch(of, $"\"{key}\"\\s*:\\s*true");
}
