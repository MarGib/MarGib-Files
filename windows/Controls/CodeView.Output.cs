using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows.Media;
using MarGibFiles.Editing;
using MarGibFiles.Git;

namespace MarGibFiles.Controls;

/// <summary>An output that grows, in the colors of the program that prints it.</summary>
internal sealed partial class CodeView
{
    private List<GitPrinted>? _printed;
    private GlyphTypeface? _bold;
    private long _printedSize;

    private GlyphTypeface Bold => _bold ??= new GlyphTypeface(_font.FontUri, StyleSimulations.BoldSimulation);

    /// <summary>So many letters are shown.</summary>
    public long PrintedSize => _printedSize;

    /// <summary>Begins an empty output.</summary>
    public void StartOutput()
    {
        (_printed, _printedSize, ShowsNumbers) = (new(), 0, false);
        Document = new TextDocument();
    }

    /// <summary>Adds lines at the end. The first ones go when there are more letters than allowed, which it tells.</summary>
    public bool Print(List<GitPrinted> lines, int most)
    {
        if (_printed == null || lines.Count == 0) return false;
        bool isFirst = _printed.Count == 0;
        _printed.AddRange(lines);
        _printedSize += lines.Sum(l => (long)l.Text.Length + 1);
        _text.Grow(lines.ConvertAll(l => l.Text), isFirst);
        int extra = 0;
        for (; _printedSize > most && extra < _printed.Count - 1; extra++) _printedSize -= _printed[extra].Text.Length + 1;
        if (extra == 0) return false;
        _printed.RemoveRange(0, extra);
        _text.Shrink(extra);
        _bar.Value -= extra * _row;
        return true;
    }

    public bool IsAtEnd => _bar.Value >= RowCount * _row - ViewHeight - 2;

    public void ScrollToEnd()
    {
        UpdateLayout();
        _bar.Value = Math.Max(0, RowCount * _row - ViewHeight);
    }

    private static string ColorOf(GitLook look) => look.Color switch
    {
        2 => "AccentRed", 3 => "AccentGreen", 4 => "AccentAmber", 5 => "AccentBlue", 6 => "SyntaxKeyword", 7 => "SyntaxType", 1 => "TextSecondary",
        _ => look.IsDim ? "TextSecondary" : "TextPrimary"
    };

    /// <summary>Something that looks like the identifier of a commit.</summary>
    private string? CommitAt(Place at)
    {
        if (_printed == null) return null;
        string s = _text[at.Line];
        static bool IsPart(char c) => c is >= '0' and <= '9' or >= 'a' and <= 'f';
        static bool IsAlone(string s, int i) => i < 0 || i >= s.Length || !char.IsLetterOrDigit(s[i]) && s[i] is not ('-' or '_');
        int from = at.Column, to = at.Column;
        while (from > 0 && IsPart(s[from - 1])) from--;
        while (to < s.Length && IsPart(s[to])) to++;
        string word = s.Substring(from, to - from);
        return word.Length is >= 7 and <= 40 && word.Any(char.IsDigit) && IsAlone(s, from - 1) && IsAlone(s, to) ? word : null;
    }
}
