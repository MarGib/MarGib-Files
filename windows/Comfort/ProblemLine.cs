using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>
/// One line of the problem log: time, kind, area, and fields. The three systems write it in the same way. Addresses lose
/// the user, the password and everything after "?" here, so no caller has to think of it.
/// </summary>
public static class ProblemLine
{
    private const int Longest = 500;
    private static readonly HashSet<string> Quoted = new() { "path", "to", "server", "msg" };

    public static string Of(DateTime time, string kind, string area, IEnumerable<(string Key, string Value)> fields) =>
        string.Join(" ", new[] { time.ToString("yyyy-MM-dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture), kind, area }.Concat(fields.Select(f => f.Key + "=" + (Quoted.Contains(f.Key) ? Quote(f.Value) : Regex.Replace(f.Value, "[^A-Za-z0-9._:+/-]", "_")))));

    public static string Clean(string text) => Regex.Replace(text, @"([A-Za-z][A-Za-z0-9+.-]*://)([^\s""'<>]*)", m =>
    {
        string rest = m.Groups[2].Value.Split('?', '#')[0];
        int slash = rest.IndexOf('/');
        string host = slash < 0 ? rest : rest.Substring(0, slash);
        return m.Groups[1].Value + host.Substring(host.LastIndexOf('@') + 1) + rest.Substring(host.Length);
    });

    private static string Quote(string text)
    {
        text = Clean(text);
        if (text.Length > Longest) text = text.Substring(0, char.IsHighSurrogate(text[Longest - 1]) ? Longest - 1 : Longest) + "…";
        var all = new StringBuilder("\"", text.Length + 8);
        foreach (char c in text)
            all.Append(c switch { '\\' => "\\\\", '"' => "\\\"", '\n' => "\\n", '\t' => "\\t", < ' ' or '\x7f' => " ", _ => c.ToString() });
        return all.Append('"').ToString();
    }

    /// <summary>Names become numbers, and messages go, because systems write names into them.</summary>
    public static string Hide(string text)
    {
        var known = new Dictionary<string, int>();
        string One(Match m)
        {
            string key = m.Groups[1].Value, value = m.Groups[2].Value;
            if (key == "msg") return "";
            if (!known.TryGetValue(value, out int number)) known[value] = number = known.Count + 1;
            var end = Regex.Match(value, @"[^/\\.](\.[A-Za-z0-9]{1,5})\z");
            return $" {key}=\"<{number}>{(key != "server" ? end.Groups[1].Value : "")}\"";
        }
        return string.Join("\n", text.Split('\n').Select(l => l.StartsWith("    ", StringComparison.Ordinal) ? l : Regex.Replace(l, @" (path|to|server|msg)=""((?:[^""\\]|\\.)*)""", One)));
    }

    /// <summary>The kind of a problem in every language. The innermost one that Windows has given a number tells the most.</summary>
    public static string CodeOf(Exception problem)
    {
        string code = "app";
        for (var ex = problem; ex != null; ex = ex.InnerException)
        {
            // Those of the program tell only that something has failed
            if (ex.GetType().Assembly == typeof(ProblemLine).Assembly) { if (WordOf(ex) is { } word) code = word; continue; }
            int number = ex is System.ComponentModel.Win32Exception w ? w.NativeErrorCode : ex.HResult;
            if (number != unchecked((int)0x80131620)) code = $"{ex.GetType().Name}:0x{number:X8}";
        }
        return code;
    }

    private static string? WordOf(Exception ex) => (ex.GetType().GetProperty("Trouble")?.GetValue(ex) ?? ex.GetType().GetProperty("Stop")?.GetValue(ex)) is Enum trouble ? $"{ex.GetType().Name.Replace("Exception", "")}:{trouble}" : null;
}
