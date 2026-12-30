using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>A folder that the program of a cloud keeps the same on this computer and in an account.</summary>
internal sealed class Cloud
{
    public Cloud(string service, string path, string account = "", string address = "") => (Service, Path, Account, Address, Name) = (service, path, account, address, service);

    public string Service { get; }
    public string Path { get; }

    /// <summary>A company, when it is not the private account.</summary>
    public string Account { get; }

    /// <summary>Who it belongs to. Only the tooltip says it, so that it does not come into pictures of the screen.</summary>
    public string Address { get; }

    /// <summary>What the sidebar shows, different for every cloud.</summary>
    public string Name { get; set; }

    /// <summary>The user has added the folder.</summary>
    public bool IsOwn { get; set; }
}

/// <summary>What clouds are called, and what files with settings of their programs say.</summary>
internal static class CloudSettings
{
    public static readonly string[] Services = { "iCloud Drive", "Google Drive", "OneDrive", "Dropbox", "Box", "MEGA", "Nextcloud", "ownCloud", "pCloud", "Proton Drive" };

    /// <summary>In an order that stays, and with names that differ.</summary>
    public static List<Cloud> Named(IEnumerable<Cloud> clouds)
    {
        static int Rank(string service) => Array.IndexOf(Services, service) is >= 0 and < 4 and var rank ? rank : 4;
        var all = clouds.OrderBy(c => Rank(c.Service)).ThenBy(c => c.Service, StringComparer.OrdinalIgnoreCase).ThenBy(c => c.Account, StringComparer.OrdinalIgnoreCase).ThenBy(c => c.Path, StringComparer.OrdinalIgnoreCase).ToList();
        foreach (var c in all) c.Name = c.Path.Length == 3 ? $"{c.Service} ({c.Path.Substring(0, 2)})" : c.Account.Length > 0 ? $"{c.Service}, {c.Account}" : c.Service;
        foreach (var same in all.GroupBy(c => c.Name).Where(g => g.Count() > 1))
            foreach (var c in same) if (Path.GetFileName(c.Path) is { Length: > 0 } folder && !folder.Equals(c.Service, StringComparison.OrdinalIgnoreCase)) c.Name = $"{c.Service}, {folder}";
        return all;
    }

    public static string? ServiceOf(string name) => Services.FirstOrDefault(s => name.Replace(" ", "").StartsWith(s.Replace(" ", ""), StringComparison.OrdinalIgnoreCase));

    /// <summary>The cloud whose program Windows has in its list of programs, only for those that may not tell where their folder is.</summary>
    public static string? ProgramOf(string title) => Regex.IsMatch(title, @"^MEGA ?sync\b", RegexOptions.IgnoreCase) ? "MEGA" : Regex.IsMatch(title, @"^pCloud Drive\b", RegexOptions.IgnoreCase) ? "pCloud" : null;

    public static string CompanyOf(string path) => Path.GetFileName(path.TrimEnd('\\')) is var name && name.IndexOf(" - ", StringComparison.Ordinal) is > 0 and var at ? name.Substring(at + 3) : "";

    /// <summary>"info.json", which Dropbox has described for other programs.</summary>
    public static IEnumerable<Cloud> FromDropbox(string json)
    {
        foreach (Match m in Regex.Matches(json, "\"(personal|business)\"\\s*:\\s*\\{[^{}]*?\"path\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\""))
        {
            string path;
            try { path = Regex.Unescape(m.Groups[2].Value); }
            catch (ArgumentException) { continue; }
            yield return new Cloud("Dropbox", path, m.Groups[1].Value == "business" && Regex.Match(Path.GetFileName(path), @"\((.+)\)") is { Success: true } company ? company.Groups[1].Value : "");
        }
    }

    /// <summary>Only the folders and the addresses of the servers are taken.</summary>
    public static IEnumerable<Cloud> FromNextcloud(string service, string settings)
    {
        var lines = settings.Split('\n').Select(l => l.Trim()).SkipWhile(l => !l.Equals("[Accounts]", StringComparison.OrdinalIgnoreCase)).Skip(1).TakeWhile(l => !l.StartsWith("[", StringComparison.Ordinal)).ToList();
        foreach (string line in lines)
        {
            if (Regex.Match(line, @"^(\d+)\\Folders[^=]*\\localPath=(.+)$") is not { Success: true } m) continue;
            string start = m.Groups[1].Value + "\\url=", url = lines.Find(l => l.StartsWith(start, StringComparison.Ordinal)) is { } its ? its.Substring(start.Length).Trim('"') : "";
            yield return new Cloud(service, Plain(m.Groups[2].Value).Replace('/', '\\'), "", Uri.TryCreate(url, UriKind.Absolute, out var server) ? server.Host : "");
        }
    }

    /// <summary>The way in which Qt writes letters that are not in ASCII.</summary>
    private static string Plain(string value) => Regex.Replace(value.Trim('"'), @"\\x([0-9a-fA-F]{1,4})|\\(.)", m => m.Groups[1].Success ? ((char)Convert.ToInt32(m.Groups[1].Value, 16)).ToString() : m.Groups[2].Value);
}
