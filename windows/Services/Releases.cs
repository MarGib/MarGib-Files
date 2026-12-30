using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Cache;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>Where new versions are published.</summary>
public enum ReleasePlace { Server, GitHub }

public sealed class Release
{
    public ReleasePlace Place;

    /// <summary>Three numbers.</summary>
    public string Version = "";
    public string File = "", Signature = "";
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
    internal static string GitHubList = "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30", GitHubFiles = "https://github.com/MarGib/MarGib-Files/releases/";

    /// <summary>For the tests, which have no certificate and a key of their own.</summary>
    internal static string Scheme = Uri.UriSchemeHttps;
    internal static Func<byte[], byte[], bool> IsSigned = AuthorSignature.IsSigned;

    private const int LargestList = 8 << 20, LargestFile = 100 << 20, LargestSignature = 1 << 10, MostRedirects = 5;
    private static readonly TimeSpan ListTime = TimeSpan.FromSeconds(15);

    // ── Looking ──

    /// <summary>Asks all places at once.</summary>
    /// <returns>The places that have the newest version, the author's own first; and whether any place has answered.</returns>
    public static async Task<(List<Release> Found, bool HasAnswer)> FindAsync(IEnumerable<ReleasePlace> places, string after)
    {
        var answers = await Task.WhenAll(places.Select(place => Task.Run(() =>
        {
            try
            {
                string list = Encoding.UTF8.GetString(Get(place == ReleasePlace.Server ? Server + "/releases.json" : GitHubList, LargestList, ListTime));
                return (HasAnswer: true, Newest: Newest(list, after, place));
            }
            catch (Exception ex) when (IsNoAnswer(ex)) { return (HasAnswer: false, Newest: null); }
        }))).ConfigureAwait(false);
        var found = answers.Select(a => a.Newest).OfType<Release>().ToList();
        return (found.Where(r => found.TrueForAll(other => Compare(other.Version, r.Version) <= 0)).OrderBy(r => r.Place).ToList(), answers.Any(a => a.HasAnswer));
    }

    private static bool IsNoAnswer(Exception ex) => ex is WebException or IOException or FormatException or ProtocolViolationException or NotSupportedException;

    /// <summary>The highest version after the given one that has a file for Windows and its signature; null when there is none.</summary>
    /// <exception cref="FormatException">This is no list, but for example a page of the host.</exception>
    internal static Release? Newest(string list, string after, ReleasePlace place)
    {
        list = list.Trim();
        if (!list.StartsWith("[", StringComparison.Ordinal) || !list.EndsWith("]", StringComparison.Ordinal)) throw new FormatException();
        Release? best = null;
        foreach (string one in Objects(list))
        {
            if (Is(one, "draft") || Is(one, "prerelease") || !Regex.IsMatch(Text(one, "tag_name"), @"^v?[0-9]{1,4}(\.[0-9]{1,4}){2}\z")) continue;
            string version = Text(one, "tag_name").TrimStart('v');
            if (Compare(version, best?.Version ?? after) <= 0) continue;
            var files = Regex.Match(one, "\"assets\"\\s*:\\s*\\[(.*)\\]", RegexOptions.Singleline) is { Success: true } m ? Objects(m.Groups[1].Value) : new List<string>();
            string AddressOf(string name)
            {
                if (files.Find(f => Text(f, "name") == name) is not { } file) return "";
                if (place == ReleasePlace.Server) return $"{Server}/{version}/{name}";
                string address = Text(file, "browser_download_url");
                return address.StartsWith(GitHubFiles, StringComparison.Ordinal) ? address : "";
            }
            var found = new Release { Place = place, Version = version, File = AddressOf(FileName), Signature = AddressOf(FileName + ".sig") };
            if (found.File.Length > 0 && found.Signature.Length > 0) best = found;
        }
        return best;
    }

    /// <summary>By numbers, so 3.10 comes after 3.9.</summary>
    internal static int Compare(string a, string b) => new Version(a).CompareTo(new Version(b));

    // ── Taking ──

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

    // ── The network ──

    /// <summary>Tells nothing about the user, not even the version of the program.</summary>
    private static byte[] Get(string address, int most, TimeSpan time)
    {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        var clock = Stopwatch.StartNew();
        var at = new Uri(address);
        for (int turn = 0; turn <= MostRedirects; turn++)
        {
            if (at.Scheme != Scheme) throw new WebException(at.Scheme);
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
            using var from = answer.GetResponseStream()!;
            var all = new MemoryStream();
            var part = new byte[1 << 16];
            for (int size; (size = from.Read(part, 0, part.Length)) > 0;)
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

    private static string Text(string of, string key) => Regex.Match(of, $"\"{key}\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"") is { Success: true } m ? m.Groups[1].Value.Replace("\\/", "/") : "";
    private static bool Is(string of, string key) => Regex.IsMatch(of, $"\"{key}\"\\s*:\\s*true");
}
