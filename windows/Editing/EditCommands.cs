using System;
using System.Linq;

namespace MarGibFiles.Editing;

/// <summary>What the keys of the editor do to lines.</summary>
public static class EditCommands
{
    /// <summary>One step of indentation as this file uses it: a tab, or two to eight spaces.</summary>
    public static string IndentOf(TextDocument d, string otherwise = "    ")
    {
        int tabs = 0, before = 0;
        var steps = new int[9];
        for (int i = 0; i < Math.Min(d.Count, 5000); i++)
        {
            string s = d[i];
            if (s.Length == 0) continue;
            if (s[0] == '\t') { tabs++; continue; }
            int spaces = 0;
            while (spaces < s.Length && s[spaces] == ' ') spaces++;
            if (spaces == s.Length) continue;
            int step = spaces - before;
            if (step is >= 2 and <= 8) steps[step]++;
            before = spaces;
        }
        int most = steps.Max();
        return tabs > most ? "\t" : most == 0 ? otherwise : new string(' ', Array.IndexOf(steps, most));
    }

    private static string Lead(string s) => s.Substring(0, s.Length - s.TrimStart(' ', '\t').Length);

    /// <summary>A new line begins where the one above does, one step further after a sign that opens something.</summary>
    public static void NewLine(TextDocument d, string indent, string openers = "{[(") => d.Do(() =>
    {
        d.ReplaceSelection("");
        string line = d[d.Caret.Line], before = line.Substring(0, d.Caret.Column), lead = Lead(before), left = before.TrimEnd();
        bool opens = left.Length > 0 && openers.IndexOf(left[left.Length - 1]) >= 0;
        char next = line.Substring(d.Caret.Column).TrimStart().FirstOrDefault();
        d.ReplaceSelection("\n" + lead + (opens ? indent : ""));
        if (!opens || !(next is '}' or ']' or ')')) return;
        var here = d.Caret;
        d.ReplaceSelection("\n" + lead);
        d.MoveTo(here);
    });

    public static void Duplicate(TextDocument d)
    {
        if (d.HasSelection && d.From.Line == d.To.Line)
        {
            var (from, to) = (d.From, d.To);
            d.Do(() =>
            {
                d.Replace(to, to, d.GetText(from, to));
                d.Select(to, d.Caret);
            });
            return;
        }
        var (first, last) = d.SelectedLines();
        var (anchor, caret) = (d.Anchor, d.Caret);
        int count = last - first + 1;
        d.Do(() =>
        {
            var lines = d.Lines(first, count);
            d.ReplaceLines(first, count, lines.Concat(lines).ToArray());
            d.Select(new Place(anchor.Line + count, anchor.Column), new Place(caret.Line + count, caret.Column));
        });
    }

    public static void DeleteLines(TextDocument d)
    {
        var (first, last) = d.SelectedLines();
        int column = d.Caret.Column;
        d.Do(() =>
        {
            d.ReplaceLines(first, last - first + 1, Array.Empty<string>());
            d.MoveTo(new Place(first, column));
        });
    }

    public static bool MoveLines(TextDocument d, int by)
    {
        var (first, last) = d.SelectedLines();
        if (by < 0 ? first == 0 : last == d.Count - 1) return false;
        var (anchor, caret) = (d.Anchor, d.Caret);
        d.Do(() =>
        {
            int top = by < 0 ? first - 1 : first, count = last - first + 2;
            var lines = d.Lines(top, count).ToList();
            if (by < 0) { lines.Add(lines[0]); lines.RemoveAt(0); }
            else { lines.Insert(0, lines[count - 1]); lines.RemoveAt(count); }
            d.ReplaceLines(top, count, lines);
            d.Select(new Place(anchor.Line + by, anchor.Column), new Place(caret.Line + by, caret.Column));
        });
        return true;
    }

    /// <summary>Tab: moves the selected lines to the right, or goes to the next stop.</summary>
    public static void Indent(TextDocument d, string indent)
    {
        if (d.From.Line == d.To.Line && !(d.HasSelection && d.From.Column == 0 && d.To.Column == d[d.To.Line].Length))
        {
            int size = indent.Length;
            d.ReplaceSelection(indent == "\t" ? "\t" : new string(' ', size - TextTools.Cells(d[d.From.Line], d.From.Column) % size));
            return;
        }
        ChangeLines(d, s => s.Length == 0 ? s : indent + s);
    }

    public static void Outdent(TextDocument d, string indent)
    {
        int size = indent == "\t" ? TextTools.TabWidth : indent.Length;
        ChangeLines(d, s =>
        {
            if (s.StartsWith("\t", StringComparison.Ordinal)) return s.Substring(1);
            int n = 0;
            while (n < size && n < s.Length && s[n] == ' ') n++;
            return s.Substring(n);
        });
    }

    /// <summary>Puts a comment mark before the selected lines, or takes it away when all of them have it.</summary>
    /// <param name="open">Mark at the beginning, such as // or #.</param>
    /// <param name="close">Mark at the end for languages that have only such comments, otherwise empty.</param>
    public static void ToggleComment(TextDocument d, string open, string close = "")
    {
        if (open.Length == 0) return;
        var (first, last) = d.SelectedLines();
        var full = d.Lines(first, last - first + 1).Where(s => s.Trim().Length > 0).ToArray();
        if (full.Length == 0) return;
        bool Has(string s) => s.Trim() is var t && t.Length >= open.Length + close.Length
            && t.StartsWith(open, StringComparison.OrdinalIgnoreCase) && t.EndsWith(close, StringComparison.Ordinal);
        if (full.All(Has))
        {
            ChangeLines(d, s =>
            {
                if (s.Trim().Length == 0) return s;
                string lead = Lead(s), rest = s.Substring(lead.Length + open.Length);
                if (rest.StartsWith(" ", StringComparison.Ordinal)) rest = rest.Substring(1);
                if (close.Length == 0) return lead + rest;
                rest = rest.TrimEnd();
                rest = rest.Substring(0, rest.Length - close.Length);
                return lead + (rest.EndsWith(" ", StringComparison.Ordinal) ? rest.Substring(0, rest.Length - 1) : rest);
            });
            return;
        }
        // All marks in one column, where the least indented line begins
        int column = full.Min(s => Lead(s).Length);
        ChangeLines(d, s => s.Trim().Length == 0 ? s : s.Substring(0, column) + open + " " + s.Substring(column) + (close.Length > 0 ? " " + close : ""));
    }

    /// <summary>Changes each selected line, and keeps the same text selected.</summary>
    public static void ChangeLines(TextDocument d, Func<string, string> change)
    {
        var (first, last) = d.SelectedLines();
        var old = d.Lines(first, last - first + 1);
        var lines = old.Select(change).ToArray();
        if (lines.SequenceEqual(old)) return;
        bool selects = d.HasSelection;
        Place Move(Place p)
        {
            if (p.Line < first || p.Line > last || (p.Column == 0 && selects)) return p;
            // What stands behind the caret stays behind it
            string was = old[p.Line - first], now = lines[p.Line - first];
            int behind = was.Length - p.Column, same = 0;
            while (same < behind && same < now.Length && was[was.Length - 1 - same] == now[now.Length - 1 - same]) same++;
            if (same == behind) return new Place(p.Line, now.Length - behind);
            int added = now.IndexOf(was, StringComparison.Ordinal), taken = was.IndexOf(now, StringComparison.Ordinal);
            return new Place(p.Line, added >= 0 ? p.Column + added : taken >= 0 ? Math.Max(0, p.Column - taken) : p.Column);
        }
        var (anchor, caret) = (Move(d.Anchor), Move(d.Caret));
        d.Do(() =>
        {
            d.ReplaceLines(first, lines.Length, lines);
            d.Select(anchor, caret);
        });
    }

    // ── Brackets ──

    private const string Openers = "([{", Closers = ")]}";

    /// <summary>The bracket next to a place and the one that belongs to it.</summary>
    /// <param name="counts">Tells whether a character is code; brackets in strings and comments are left out.</param>
    public static (Place A, Place B)? MatchingBracket(TextDocument d, Place p, Func<Place, bool>? counts = null)
    {
        const int Farthest = 5000;
        foreach (int column in new[] { p.Column - 1, p.Column })
        {
            if (column < 0 || column >= d[p.Line].Length) continue;
            char c = d[p.Line][column];
            int open = Openers.IndexOf(c), close = Closers.IndexOf(c);
            if (open < 0 && close < 0) continue;
            var start = new Place(p.Line, column);
            if (counts != null && !counts(start)) continue;
            int step = open >= 0 ? 1 : -1, depth = 0;
            char other = open >= 0 ? Closers[open] : Openers[close];
            for (int line = p.Line; line >= 0 && line < d.Count && Math.Abs(line - p.Line) <= Farthest; line += step)
            {
                string s = d[line];
                if (s.Length > 100_000) return null;
                for (int i = line == p.Line ? column : step > 0 ? 0 : s.Length - 1; i >= 0 && i < s.Length; i += step)
                {
                    if (s[i] != c && s[i] != other) continue;
                    var here = new Place(line, i);
                    if (counts != null && !counts(here)) continue;
                    depth += s[i] == c ? 1 : -1;
                    if (depth == 0) return (start, here);
                }
            }
            return null;
        }
        return null;
    }
}
