using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Threading;

namespace MarGibFiles.Editing;

public readonly struct Hit
{
    public Hit(int line, int column, int length) { Line = line; Column = column; Length = length; }
    public int Line { get; }
    public int Column { get; }
    public int Length { get; }
    public Place From => new(Line, Column);
    public Place To => new(Line, Column + Length);
}

/// <summary>What is looked for. Searching goes line by line, so a phrase never spans two lines.</summary>
public sealed class TextSearch
{
    private readonly Regex _regex;
    private readonly bool _isPattern;

    /// <exception cref="ArgumentException">The regular expression is not correct.</exception>
    public TextSearch(string what, bool matchCase, bool wholeWords, bool isPattern)
    {
        _isPattern = isPattern;
        string pattern = isPattern ? what : Regex.Escape(what);
        if (wholeWords) pattern = @"(?<!\w)(?:" + pattern + @")(?!\w)";
        // An expression can be written so that it takes for ever; two seconds for one line are more than enough
        _regex = new Regex(pattern, matchCase ? RegexOptions.None : RegexOptions.IgnoreCase, TimeSpan.FromSeconds(2));
    }

    /// <exception cref="RegexMatchTimeoutException">The expression is too slow.</exception>
    public List<Hit> FindAll(IReadOnlyList<string> lines, CancellationToken stop = default)
    {
        var hits = new List<Hit>();
        for (int i = 0; i < lines.Count; i++)
        {
            if ((i & 1023) == 0) stop.ThrowIfCancellationRequested();
            for (var m = _regex.Match(lines[i]); m.Success; m = m.NextMatch())
                if (m.Length > 0) hits.Add(new Hit(i, m.Index, m.Length));
        }
        return hits;
    }

    /// <summary>The text that comes in place of a hit, or null when there is no longer a hit in this place.</summary>
    public string? ReplacementFor(string line, Hit hit, string with)
    {
        for (var m = _regex.Match(line); m.Success && m.Index <= hit.Column; m = m.NextMatch())
            if (m.Index == hit.Column && m.Length == hit.Length) return Result(m, with);
        return null;
    }

    private string Result(Match m, string with) => _isPattern ? m.Result(Unescape(with)) : with;

    /// <summary>\n and \t can be written in the new text, as in the expression itself.</summary>
    private static string Unescape(string s) => s.IndexOf('\\') < 0 ? s
        : Regex.Replace(s, @"\\([nrt\\])", m => m.Groups[1].Value switch { "n" => "\n", "r" => "", "t" => "\t", _ => "\\" });

    /// <summary>Changes all hits between two places by one step of undo, and says how many there were.</summary>
    public int ReplaceAll(TextDocument document, Place from, Place to, string with)
    {
        int done = 0, first = -1, last = -1, firstRow = 0, lastRow = 0;
        var lines = new List<string>(to.Line - from.Line + 1);
        for (int i = from.Line; i <= to.Line; i++)
        {
            string line = document[i];
            int left = i == from.Line ? from.Column : 0, right = i == to.Line ? to.Column : line.Length, before = done, row = lines.Count;
            string changed = _regex.Replace(line, m =>
            {
                if (m.Length == 0 || m.Index < left || m.Index + m.Length > right) return m.Value;
                done++;
                return Result(m, with);
            });
            if (done == before) { lines.Add(line); continue; }
            lines.AddRange(changed.Split('\n'));
            if (first < 0) (first, firstRow) = (i, row);
            (last, lastRow) = (i, lines.Count - 1);
        }
        if (done == 0) return 0;
        var caret = document.Caret;
        document.Do(() =>
        {
            // Only the part in which something has changed
            document.ReplaceLines(first, last - first + 1, lines.GetRange(firstRow, lastRow - firstRow + 1));
            document.MoveTo(caret);
        });
        return done;
    }
}
