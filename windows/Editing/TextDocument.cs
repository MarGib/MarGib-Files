using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace MarGibFiles.Editing;

/// <summary>A place between two characters: line and column, both counted from 0.</summary>
public readonly struct Place : IComparable<Place>, IEquatable<Place>
{
    public Place(int line, int column) { Line = line; Column = column; }
    public int Line { get; }
    public int Column { get; }
    public int CompareTo(Place other) => Line != other.Line ? Line.CompareTo(other.Line) : Column.CompareTo(other.Column);
    public bool Equals(Place other) => Line == other.Line && Column == other.Column;
    public override bool Equals(object? obj) => obj is Place p && Equals(p);
    public override int GetHashCode() => Line * 397 ^ Column;
    public static bool operator ==(Place a, Place b) => a.Equals(b);
    public static bool operator !=(Place a, Place b) => !a.Equals(b);
    public static bool operator <(Place a, Place b) => a.CompareTo(b) < 0;
    public static bool operator >(Place a, Place b) => a.CompareTo(b) > 0;
    public static bool operator <=(Place a, Place b) => a.CompareTo(b) <= 0;
    public static bool operator >=(Place a, Place b) => a.CompareTo(b) >= 0;
    public override string ToString() => $"{Line}:{Column}";
}

public enum LineEnd : byte { None, CrLf, Lf, Cr }

/// <summary>
/// The text as a list of lines, with its selection and with undo. Every change replaces some lines by others and
/// keeps both, so undoing is always exact and even a change of the whole file costs little: unchanged lines are shared.
/// Each line remembers its own end, so a file with mixed ends is saved as it was.
/// </summary>
public sealed class TextDocument
{
    private readonly struct Row
    {
        public Row(string text, LineEnd end) { Text = text; End = end; }
        public string Text { get; }
        public LineEnd End { get; }
    }

    private sealed class Edit
    {
        public int First, Group;
        public Row[] Old = Array.Empty<Row>(), New = Array.Empty<Row>();
        public (Place Anchor, Place Caret) Before, After;
        public LineEnd EndBefore, EndAfter;
        public char Typing; // 't' typed, 'b' erased, 0 anything else
    }

    private readonly List<Row> _rows = new();
    private readonly List<Edit> _undo = new(), _redo = new();
    private int _group, _depth, _savedGroup;

    public TextDocument(string text = "")
    {
        int start = 0;
        int[] kinds = new int[4];
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c != '\n' && c != '\r') continue;
            var end = c == '\n' ? LineEnd.Lf : i + 1 < text.Length && text[i + 1] == '\n' ? LineEnd.CrLf : LineEnd.Cr;
            _rows.Add(new Row(text.Substring(start, i - start), end));
            kinds[(int)end]++;
            if (end == LineEnd.CrLf) i++;
            start = i + 1;
        }
        _rows.Add(new Row(start == 0 ? text : text.Substring(start), LineEnd.None));
        NewLine = kinds.Max() == 0 ? LineEnd.CrLf : (LineEnd)Array.IndexOf(kinds, kinds.Max());
        HasMixedEnds = kinds.Count(k => k > 0) > 1;
    }

    public int Count => _rows.Count;
    public string this[int line] => _rows[line].Text;
    public Place End => new(Count - 1, _rows[Count - 1].Text.Length);

    /// <summary>The end that new lines get.</summary>
    public LineEnd NewLine { get; private set; }
    public bool HasMixedEnds { get; private set; }

    public Place Anchor { get; private set; }
    public Place Caret { get; private set; }
    public Place From => Anchor < Caret ? Anchor : Caret;
    public Place To => Anchor < Caret ? Caret : Anchor;
    public bool HasSelection => Anchor != Caret;

    /// <summary>First changed line, how many were there, and how many are there now.</summary>
    public event Action<int, int, int>? Changed;
    public int Version { get; private set; }

    public void Select(Place anchor, Place caret) => (Anchor, Caret) = (Fit(anchor), Fit(caret));
    public void MoveTo(Place caret) => Select(caret, caret);

    public Place Fit(Place p)
    {
        int line = Math.Max(0, Math.Min(Count - 1, p.Line));
        return new Place(line, Math.Max(0, Math.Min(_rows[line].Text.Length, p.Column)));
    }

    // ── Reading ──

    /// <summary>The whole text with the ends that its lines have.</summary>
    public string GetText()
    {
        long length = 0;
        foreach (var r in _rows) length += r.Text.Length + 2;
        var sb = new StringBuilder((int)Math.Min(int.MaxValue / 2, length));
        foreach (var r in _rows) sb.Append(r.Text).Append(Text(r.End));
        return sb.ToString();
    }

    public string GetText(Place from, Place to, string newLine = "\r\n")
    {
        if (from.Line == to.Line) return this[from.Line].Substring(from.Column, to.Column - from.Column);
        var sb = new StringBuilder();
        sb.Append(this[from.Line], from.Column, this[from.Line].Length - from.Column);
        for (int i = from.Line + 1; i < to.Line; i++) sb.Append(newLine).Append(this[i]);
        return sb.Append(newLine).Append(this[to.Line], 0, to.Column).ToString();
    }

    public string SelectedText => GetText(From, To);
    public string[] Lines(int first, int count) => _rows.GetRange(first, count).Select(r => r.Text).ToArray();

    public static string Text(LineEnd end) => end switch { LineEnd.CrLf => "\r\n", LineEnd.Lf => "\n", LineEnd.Cr => "\r", _ => "" };

    /// <summary>The lines of the selection. A selection that ends before the first letter of a line does not include that line.</summary>
    public (int First, int Last) SelectedLines()
    {
        int last = To.Line;
        if (last > From.Line && To.Column == 0) last--;
        return (From.Line, last);
    }

    // ── Changing ──

    /// <summary>Everything done inside is undone by one step.</summary>
    public void Do(Action change)
    {
        if (_depth++ == 0) _group++;
        try { change(); }
        finally
        {
            if (--_depth == 0 && _undo.Count > 0 && _undo[_undo.Count - 1].Group == _group) _undo[_undo.Count - 1].After = (Anchor, Caret);
        }
    }

    /// <summary>Puts a text in place of another and leaves the caret behind it.</summary>
    public void Replace(Place from, Place to, string text, char typing = '\0')
    {
        if (from == to && text.Length == 0) return;
        string head = this[from.Line].Substring(0, from.Column), tail = this[to.Line].Substring(to.Column);
        var parts = Split(text);
        var end = _rows[to.Line].End;
        var rows = new Row[parts.Length];
        for (int i = 0; i < parts.Length; i++)
        {
            bool isLast = i == parts.Length - 1;
            rows[i] = new Row((i == 0 ? head : "") + parts[i] + (isLast ? tail : ""), isLast ? end : NewLine);
        }
        var caret = new Place(from.Line + parts.Length - 1, (parts.Length == 1 ? from.Column : 0) + parts[parts.Length - 1].Length);
        Apply(from.Line, to.Line - from.Line + 1, rows, caret, typing);
    }

    public void ReplaceSelection(string text, char typing = '\0') => Replace(From, To, text, typing);

    /// <summary>Whole lines in place of others. At least one line always stays.</summary>
    public void ReplaceLines(int first, int count, IReadOnlyList<string> lines)
    {
        bool toEnd = first + count == Count;
        if (lines.Count == 0 && count == Count) lines = new[] { "" };
        var rows = new Row[lines.Count];
        for (int i = 0; i < rows.Length; i++)
        {
            var end = i < count ? _rows[first + i].End : LineEnd.None;
            rows[i] = new Row(lines[i], end == LineEnd.None ? NewLine : end);
        }
        if (toEnd && rows.Length > 0) rows[rows.Length - 1] = new Row(rows[rows.Length - 1].Text, LineEnd.None);
        if (toEnd && rows.Length == 0)
        {
            // The line before becomes the last one, and the last one has no end
            first--;
            count++;
            rows = new[] { new Row(_rows[first].Text, LineEnd.None) };
        }
        Apply(first, count, rows, Caret, '\0');
    }

    /// <summary>All lines get the same end.</summary>
    public void SetNewLine(LineEnd end)
    {
        if (NewLine == end && !HasMixedEnds) return;
        var rows = _rows.Select((r, i) => new Row(r.Text, i == Count - 1 ? LineEnd.None : end)).ToArray();
        var (anchor, caret) = (Anchor, Caret);
        HasMixedEnds = false;
        Do(() =>
        {
            Apply(0, Count, rows, caret, '\0', end);
            Select(anchor, caret);
        });
    }

    private static string[] Split(string text) =>
        text.IndexOf('\n') < 0 && text.IndexOf('\r') < 0 ? new[] { text } : text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');

    private void Apply(int first, int count, Row[] rows, Place caret, char typing, LineEnd? newLine = null)
    {
        bool alone = _depth == 0;
        if (alone) _group++;
        var old = new Row[count];
        _rows.CopyTo(first, old, 0, count);
        var last = _undo.Count > 0 ? _undo[_undo.Count - 1] : null;
        // Letters typed one after another are undone together, word by word
        if (alone && typing != '\0' && last != null && last.Typing == typing && last.Group != _savedGroup && _redo.Count == 0
            && last.First == first && last.New.Length == 1 && count == 1 && rows.Length == 1
            && last.After == (Anchor, Caret) && !HasSelection && !(typing == 't' && StartsWord(rows[0].Text, caret.Column)))
        {
            last.New = rows;
        }
        else
        {
            last = new Edit { First = first, Group = _group, Old = old, New = rows, Before = (Anchor, Caret), Typing = alone ? typing : '\0', EndBefore = NewLine, EndAfter = newLine ?? NewLine };
            _undo.Add(last);
        }
        _redo.Clear();
        Swap(first, count, rows);
        NewLine = newLine ?? NewLine;
        Anchor = Caret = Fit(caret);
        last.After = (Anchor, Caret);
        Version++;
        Changed?.Invoke(first, count, rows.Length);
    }

    private static bool StartsWord(string text, int column) =>
        column >= 2 && column <= text.Length && !char.IsWhiteSpace(text[column - 1]) && char.IsWhiteSpace(text[column - 2]);

    private void Swap(int first, int count, Row[] rows)
    {
        int same = Math.Min(count, rows.Length);
        for (int i = 0; i < same; i++) _rows[first + i] = rows[i];
        if (count > same) _rows.RemoveRange(first + same, count - same);
        else if (rows.Length > same) _rows.InsertRange(first + same, new ArraySegment<Row>(rows, same, rows.Length - same));
    }

    /// <summary>Adds lines to a text that only grows, such as an output. There is no way back.</summary>
    /// <param name="isFirst">Nothing is there yet.</param>
    public void Grow(IReadOnlyList<string> lines, bool isFirst)
    {
        int first = isFirst ? 0 : Count, removed = isFirst ? 1 : 0;
        if (isFirst) _rows.Clear();
        else _rows[Count - 1] = new Row(_rows[Count - 1].Text, LineEnd.CrLf);
        for (int i = 0; i < lines.Count; i++) _rows.Add(new Row(lines[i], i < lines.Count - 1 ? LineEnd.CrLf : LineEnd.None));
        Version++;
        Changed?.Invoke(first, removed, lines.Count);
    }

    /// <summary>Takes the first lines away. There is no way back.</summary>
    public void Shrink(int count)
    {
        _rows.RemoveRange(0, count);
        Select(new Place(Math.Max(0, Anchor.Line - count), Anchor.Line < count ? 0 : Anchor.Column), new Place(Math.Max(0, Caret.Line - count), Caret.Line < count ? 0 : Caret.Column));
        Version++;
        Changed?.Invoke(0, count, 0);
    }

    // ── Undo ──

    public bool CanUndo => _undo.Count > 0;
    public bool CanRedo => _redo.Count > 0;

    /// <summary>The last change that was not undone. The same one stands for the same text, except while letters are typed.</summary>
    internal object? LastChange => _undo.Count > 0 ? _undo[_undo.Count - 1] : null;
    public bool IsChanged => (_undo.Count > 0 ? _undo[_undo.Count - 1].Group : 0) != _savedGroup;
    public void MarkSaved() => _savedGroup = _undo.Count > 0 ? _undo[_undo.Count - 1].Group : 0;

    /// <summary>The file on the disk is not this text, whatever is undone.</summary>
    public void MarkUnsaved() => _savedGroup = -1;

    public bool Undo() => Step(_undo, _redo, true);
    public bool Redo() => Step(_redo, _undo, false);

    private bool Step(List<Edit> from, List<Edit> to, bool back)
    {
        if (from.Count == 0) return false;
        int group = from[from.Count - 1].Group;
        while (from.Count > 0 && from[from.Count - 1].Group == group)
        {
            var e = from[from.Count - 1];
            from.RemoveAt(from.Count - 1);
            to.Add(e);
            var (there, here) = back ? (e.New, e.Old) : (e.Old, e.New);
            Swap(e.First, there.Length, here);
            NewLine = back ? e.EndBefore : e.EndAfter;
            (Anchor, Caret) = back ? e.Before : e.After;
            Version++;
            Changed?.Invoke(e.First, there.Length, here.Length);
        }
        HasMixedEnds = false;
        for (int i = 0; i < Count - 1 && !HasMixedEnds; i++) HasMixedEnds = _rows[i].End != NewLine;
        return true;
    }

    // ── Moving by characters and words ──

    public Place Next(Place p)
    {
        string s = this[p.Line];
        if (p.Column >= s.Length) return p.Line + 1 < Count ? new Place(p.Line + 1, 0) : p;
        int i = p.Column + Width(s, p.Column);
        while (i < s.Length && IsAttached(s, i)) i += Width(s, i);
        return new Place(p.Line, i);
    }

    public Place Previous(Place p)
    {
        if (p.Column == 0) return p.Line > 0 ? new Place(p.Line - 1, this[p.Line - 1].Length) : p;
        string s = this[p.Line];
        int i = p.Column;
        do i -= i >= 2 && char.IsSurrogatePair(s[i - 2], s[i - 1]) ? 2 : 1;
        while (i > 0 && IsAttached(s, i));
        return new Place(p.Line, i);
    }

    private static int Width(string s, int i) => i + 1 < s.Length && char.IsSurrogatePair(s[i], s[i + 1]) ? 2 : 1;

    /// <summary>Accents, joiners, colors of skin and what follows a joiner belong to the character before them.</summary>
    public static bool IsAttached(string s, int i)
    {
        char c = s[i];
        if (i > 0 && s[i - 1] == '‍') return true;
        if (c < 0x300) return false;
        if (c is '‍' or '️') return true;
        if (Width(s, i) == 2) return char.ConvertToUtf32(c, s[i + 1]) is >= 0x1F3FB and <= 0x1F3FF;
        return CharUnicodeInfo.GetUnicodeCategory(c) is UnicodeCategory.NonSpacingMark or UnicodeCategory.EnclosingMark;
    }

    private static int Kind(char c) => char.IsWhiteSpace(c) ? 0 : IsWord(c) ? 1 : 2;
    public static bool IsWord(char c) => char.IsLetterOrDigit(c) || c == '_' || char.IsSurrogate(c);

    public Place NextWord(Place p)
    {
        string s = this[p.Line];
        if (p.Column >= s.Length) return Next(p);
        int i = p.Column, kind = Kind(s[i]);
        while (i < s.Length && Kind(s[i]) == kind) i++;
        while (i < s.Length && Kind(s[i]) == 0) i++;
        return new Place(p.Line, i);
    }

    public Place PreviousWord(Place p)
    {
        if (p.Column == 0) return Previous(p);
        string s = this[p.Line];
        int i = p.Column;
        while (i > 0 && Kind(s[i - 1]) == 0) i--;
        if (i == 0) return new Place(p.Line, 0);
        int kind = Kind(s[i - 1]);
        while (i > 0 && Kind(s[i - 1]) == kind) i--;
        return new Place(p.Line, i);
    }

    /// <summary>The word, the space or the signs at a place.</summary>
    public (Place From, Place To) WordAt(Place p)
    {
        string s = this[p.Line];
        if (s.Length == 0) return (p, p);
        int at = Math.Min(p.Column, s.Length - 1);
        if (p.Column > 0 && Kind(s[at]) != 1 && Kind(s[p.Column - 1]) == 1) at = p.Column - 1;
        int kind = Kind(s[at]), from = at, to = at + 1;
        while (from > 0 && Kind(s[from - 1]) == kind) from--;
        while (to < s.Length && Kind(s[to]) == kind) to++;
        return (new Place(p.Line, from), new Place(p.Line, to));
    }
}
