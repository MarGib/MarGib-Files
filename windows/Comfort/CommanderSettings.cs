using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>
/// Reads the settings of Total Commander: favourite folders and FTP servers. They are only read, and a password
/// is dropped with its line, so it reaches neither the settings, nor the screen, nor a message.
/// </summary>
internal static class CommanderSettings
{
    public sealed class Bookmark { public string Name = "", Path = "", Letter = ""; }

    public sealed class Site
    {
        public string Name = "", Protocol = "ftp", Host = "", User = "", Folder = "";
        public int Port;
        public bool IsPassive = true;
    }

    private static readonly Encoding Utf8 = new UTF8Encoding(false, true);

    /// <summary>UTF-16 or UTF-8 when the file says so at its beginning; otherwise single values can be in UTF-8 and the rest is in the code page.</summary>
    public static string TextOf(byte[] raw, Encoding page)
    {
        if (raw.Length >= 2 && raw[0] == 0xff && raw[1] == 0xfe) return Encoding.Unicode.GetString(raw, 2, raw.Length - 2);
        if (raw.Length >= 2 && raw[0] == 0xfe && raw[1] == 0xff) return Encoding.BigEndianUnicode.GetString(raw, 2, raw.Length - 2);
        if (HasMark(raw, 0) && Array.IndexOf(raw, (byte)'\n') >= 0)
            try { return Utf8.GetString(raw, 3, raw.Length - 3); }
            catch (DecoderFallbackException) { }
        var text = new StringBuilder(raw.Length);
        for (int at = 0; at <= raw.Length;)
        {
            int end = Array.IndexOf(raw, (byte)'\n', at);
            if (end < 0) end = raw.Length;
            int stop = end < raw.Length && end > at && raw[end - 1] == '\r' ? end - 1 : end;
            int equals = Array.IndexOf(raw, (byte)'=', at, stop - at);
            if (equals >= 0 && HasMark(raw, equals + 1) && equals + 4 <= stop) text.Append(page.GetString(raw, at, equals + 1 - at)).Append(Encoding.UTF8.GetString(raw, equals + 4, stop - equals - 4));
            else text.Append(page.GetString(raw, at, stop - at));
            if (end < raw.Length) text.Append('\n');
            at = end + 1;
        }
        return text.ToString();
    }

    private static bool HasMark(byte[] raw, int at) => raw.Length >= at + 3 && raw[at] == 0xef && raw[at + 1] == 0xbb && raw[at + 2] == 0xbf;

    private static Dictionary<string, Dictionary<string, string>> Sections(string text)
    {
        var all = new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);
        Dictionary<string, string>? now = null;
        foreach (string raw in text.Split('\n'))
        {
            string line = raw.Trim();
            if (line.StartsWith("[", StringComparison.Ordinal) && line.EndsWith("]", StringComparison.Ordinal))
            {
                string name = line.Substring(1, line.Length - 2);
                if (!all.TryGetValue(name, out now)) all[name] = now = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                continue;
            }
            int equals = line.IndexOf('=');
            if (now == null || equals < 0 || line[0] == ';') continue;
            string key = line.Substring(0, equals).Trim();
            if (!key.Equals("password", StringComparison.OrdinalIgnoreCase) && !now.ContainsKey(key)) now[key] = line.Substring(equals + 1).Trim();
        }
        return all;
    }

    private static string Of(Dictionary<string, string> section, string key) => section.TryGetValue(key, out string? value) ? value : "";

    private static IEnumerable<int> Numbers(Dictionary<string, string> section, string before) => section.Keys
        .Select(k => k.StartsWith(before, StringComparison.OrdinalIgnoreCase) && int.TryParse(k.Substring(before.Length), NumberStyles.None, CultureInfo.InvariantCulture, out int n) ? n : -1).Where(n => n >= 0).OrderBy(n => n);

    /// <summary>The sign after a single "&amp;" is the letter of the entry.</summary>
    private static (string Name, string Letter) Title(string raw)
    {
        var name = new StringBuilder();
        string letter = "";
        for (int i = 0; i < raw.Length; i++)
        {
            if (raw[i] == '&' && i + 1 < raw.Length && raw[++i] != '&' && letter.Length == 0) letter = raw[i].ToString().ToUpperInvariant();
            name.Append(raw[i]);
        }
        return (name.ToString(), letter);
    }

    /// <summary>The menu of favourite folders. What is not a folder is named, so nothing goes missing in silence.</summary>
    /// <param name="variable">The value of a variable of the system, or null.</param>
    /// <returns>The file that has the menu, when it is in another one.</returns>
    public static string? ReadBookmarks(string text, Func<string, string?> variable, List<Bookmark> taken, List<string> skipped)
    {
        if (!Sections(text).TryGetValue("DirMenu", out var menu)) return null;
        if (Of(menu, "RedirectSection") is { Length: > 0 } other) return other;
        var above = new Stack<string>();
        var letters = new HashSet<string>();
        foreach (int n in Numbers(menu, "menu"))
        {
            string raw = Of(menu, "menu" + n);
            if (raw == "-") continue;
            if (raw.StartsWith("--", StringComparison.Ordinal)) { if (above.Count > 0) above.Pop(); continue; }
            if (raw.StartsWith("-", StringComparison.Ordinal)) { above.Push(Title(raw.Substring(1)).Name); continue; }
            var (name, letter) = Title(raw);
            var command = Regex.Match(Of(menu, "cmd" + n), @"^cd\s+(.+)\z", RegexOptions.IgnoreCase);
            string path = Expand(command.Groups[1].Value.Trim().Trim('"'), variable);
            if (!Regex.IsMatch(path, @"^([A-Za-z]:\\|\\\\[^\\])")) { skipped.Add(name); continue; }
            if (path.Length > 3) path = path.TrimEnd('\\');
            if (above.Count > 0 || !letters.Add(letter)) letter = "";
            taken.Add(new Bookmark { Name = string.Join(" › ", above.Reverse().Append(name)), Path = path, Letter = letter });
        }
        return null;
    }

    /// <summary>A variable that is not known stays as it is.</summary>
    public static string Expand(string path, Func<string, string?> variable) => Regex.Replace(path, "%([^%]+)%", m => variable(m.Groups[1].Value) ?? m.Value);

    /// <returns>The file that has the servers, when it is in another one.</returns>
    public static string? ReadSites(string text, List<Site> taken)
    {
        var all = Sections(text);
        if (!all.TryGetValue("connections", out var list)) return null;
        if (Of(list, "RedirectSection") is { Length: > 0 } other) return other;
        foreach (int n in Numbers(list, ""))
        {
            string name = Of(list, n.ToString(CultureInfo.InvariantCulture));
            if (!all.TryGetValue(name, out var its) || Of(its, "host") is not { Length: > 0 } host) continue;
            var site = new Site { Name = name, IsPassive = Of(its, "pasvmode") != "0", User = Of(its, "anonymous") == "1" ? "anonymous" : Of(its, "username") };
            if (Regex.Match(host, "^(ftps?|ftpes|sftp)://", RegexOptions.IgnoreCase) is { Success: true } way)
            {
                site.Protocol = way.Groups[1].Value.ToLowerInvariant() is var p && p == "ftpes" ? "ftps" : p;
                host = host.Substring(way.Length);
            }
            int slash = host.IndexOf('/');
            site.Folder = Of(its, "directory") is { Length: > 0 } folder ? folder : slash >= 0 ? host.Substring(slash) : "";
            if (slash >= 0) host = host.Substring(0, slash);
            var port = Regex.Match(host, @"^(\[[^\]]+\]|[^:]+):([0-9]+)\z");
            site.Port = port.Success && int.TryParse(port.Groups[2].Value, out int number) && number is > 0 and < 65536 ? number : site.Protocol == "sftp" ? 22 : 21;
            site.Host = port.Success ? port.Groups[1].Value : host;
            taken.Add(site);
        }
        return null;
    }
}
