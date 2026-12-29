using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace MarGibFiles.Phone;

/// <summary>One flat object of JSON in a line: texts, whole numbers and yes or no.</summary>
internal static class JsonLine
{
    public static string Write(params (string Key, object? Value)[] fields)
    {
        var line = new StringBuilder("{");
        foreach (var (key, value) in fields)
        {
            if (value == null) continue;
            if (line.Length > 1) line.Append(',');
            Text(line, key);
            line.Append(':');
            switch (value)
            {
                case string s: Text(line, s); break;
                case bool b: line.Append(b ? "true" : "false"); break;
                default: line.Append(Convert.ToString(value, CultureInfo.InvariantCulture)); break;
            }
        }
        return line.Append('}').ToString();
    }

    private static void Text(StringBuilder line, string text)
    {
        line.Append('"');
        foreach (char c in text)
            if (c is '"' or '\\') line.Append('\\').Append(c);
            else if (c < ' ' || c is '\u2028' or '\u2029' || char.IsSurrogate(c)) line.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
            else line.Append(c);
        line.Append('"');
    }

    /// <summary>Null when the line is not whole, as after a power cut.</summary>
    public static Dictionary<string, object>? Read(string line)
    {
        var fields = new Dictionary<string, object>(StringComparer.Ordinal);
        int at = 0;
        bool Take(char c) { if (at < line.Length && line[at] == c) { at++; return true; } return false; }
        string? Word()
        {
            if (!Take('"')) return null;
            var text = new StringBuilder();
            while (at < line.Length)
            {
                char c = line[at++];
                if (c == '"') return text.ToString();
                if (c != '\\') { text.Append(c); continue; }
                if (at >= line.Length) return null;
                char next = line[at++];
                if (next != 'u') { text.Append(next switch { 'n' => '\n', 'r' => '\r', 't' => '\t', 'b' => '\b', 'f' => '\f', _ => next }); continue; }
                if (at + 4 > line.Length || !int.TryParse(line.Substring(at, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out int code)) return null;
                text.Append((char)code);
                at += 4;
            }
            return null;
        }
        if (!Take('{')) return null;
        while (!Take('}'))
        {
            if (fields.Count > 0 && !Take(',')) return null;
            if (Word() is not { } key || !Take(':') || at >= line.Length) return null;
            if (line[at] == '"') { if (Word() is not { } text) return null; fields[key] = text; continue; }
            int from = at;
            while (at < line.Length && line[at] is not (',' or '}')) at++;
            string value = line.Substring(from, at - from);
            if (value is "true" or "false") fields[key] = value == "true";
            else if (long.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture, out long number)) fields[key] = number;
            else return null;
        }
        return at == line.Length ? fields : null;
    }
}
