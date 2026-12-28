using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Xml;

namespace MarGibFiles.Editing;

/// <summary>Tidying of texts: each tool takes lines and gives lines.</summary>
public static class TextTools
{
    public const int TabWidth = 4;

    /// <summary>A text that cannot be tidied because of a mistake in it, and where the mistake is.</summary>
    public sealed class MistakeException : Exception
    {
        /// <param name="expected">What should stand there, or an empty text when only the place is known.</param>
        public MistakeException(Place at, string expected) : base(expected) => At = at;
        public Place At { get; }
    }

    /// <summary>Width of the beginning of a line in letters; a tab reaches to the next stop.</summary>
    public static int Cells(string s, int count, int tab = TabWidth)
    {
        int cells = 0;
        for (int i = 0; i < count; i++) cells += s[i] == '\t' ? tab - cells % tab : 1;
        return cells;
    }

    public static string[] Sort(string[] lines, bool down)
    {
        var order = StringComparer.Create(CultureInfo.CurrentCulture, true);
        var sorted = (string[])lines.Clone();
        Array.Sort(sorted, (a, b) => order.Compare(a, b) is var c && c != 0 ? c : string.CompareOrdinal(a, b));
        if (down) Array.Reverse(sorted);
        return sorted;
    }

    public static string[] RemoveRepeated(string[] lines)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        return lines.Where(seen.Add).ToArray();
    }

    public static string[] RemoveEmpty(string[] lines) => lines.Where(s => s.Trim().Length > 0).ToArray();
    public static string[] TrimEnds(string[] lines) => lines.Select(s => s.TrimEnd()).ToArray();
    public static string[] Join(string[] lines) => new[] { string.Join(" ", lines.Select((s, i) => i == 0 ? s.TrimEnd() : s.Trim()).Where(s => s.Length > 0)) };

    public static string TabsToSpaces(string s, int tab)
    {
        if (s.IndexOf('\t') < 0) return s;
        var sb = new StringBuilder(s.Length + 16);
        foreach (char c in s)
            if (c == '\t') sb.Append(' ', tab - sb.Length % tab); else sb.Append(c);
        return sb.ToString();
    }

    /// <summary>Only at the beginning of a line: spaces inside it may belong to a string.</summary>
    public static string SpacesToTabs(string s, int tab)
    {
        int lead = 0;
        while (lead < s.Length && s[lead] is ' ' or '\t') lead++;
        int cells = Cells(s, lead, tab);
        return new string('\t', cells / tab) + new string(' ', cells % tab) + s.Substring(lead);
    }

    public static string Upper(string s) => s.ToUpper(CultureInfo.CurrentCulture);
    public static string Lower(string s) => s.ToLower(CultureInfo.CurrentCulture);

    public static string Title(string s)
    {
        var sb = new StringBuilder(s.Length);
        bool inside = false;
        foreach (char c in s)
        {
            sb.Append(inside ? char.ToLower(c, CultureInfo.CurrentCulture) : char.ToUpper(c, CultureInfo.CurrentCulture));
            inside = char.IsLetterOrDigit(c) || (inside && c is '\'' or '’');
        }
        return sb.ToString();
    }

    public static (int Characters, int Words, int Lines) Count(TextDocument d, Place from, Place to)
    {
        int characters = 0, words = 0;
        for (int i = from.Line; i <= to.Line; i++)
        {
            string s = d[i];
            int left = i == from.Line ? from.Column : 0, right = i == to.Line ? to.Column : s.Length;
            bool inside = false;
            for (int k = left; k < right; k++)
            {
                char c = s[k];
                if (!char.IsLowSurrogate(c)) characters++;
                bool space = char.IsWhiteSpace(c);
                if (!space && !inside) words++;
                inside = !space;
            }
        }
        int lines = to.Line - from.Line + 1;
        if (lines > 1 && to.Column == 0) lines--; // the end of the last line does not begin another one
        return (characters, words, lines);
    }

    // ── JSON ──

    /// <summary>Lays JSON out, or puts it in one line without an indent. Names, numbers and their order stay exactly as they were written.</summary>
    public static string Json(string text, string? indent) => new JsonReader(text, indent).Read();

    private sealed class JsonReader
    {
        private readonly string _s;
        private readonly string? _indent;
        private readonly StringBuilder _out = new();
        private int _i;

        public JsonReader(string s, string? indent) { _s = s; _indent = indent; }

        public string Read()
        {
            Space();
            Value(0);
            Space();
            if (_i < _s.Length) throw Mistake("");
            return _out.ToString();
        }

        private MistakeException Mistake(string expected)
        {
            int line = 0, start = 0, at = Math.Min(_i, _s.Length);
            for (int k = 0; k < at; k++) if (_s[k] == '\n') { line++; start = k + 1; }
            return new MistakeException(new Place(line, at - start), expected);
        }

        private char Now => _i < _s.Length ? _s[_i] : '\0';
        private void Space() { while (_i < _s.Length && _s[_i] is ' ' or '\t' or '\n' or '\r') _i++; }

        private void Break(int depth)
        {
            if (_indent == null) return;
            _out.Append('\n');
            for (int k = 0; k < depth; k++) _out.Append(_indent);
        }

        private void Value(int depth)
        {
            if (depth > 500) throw Mistake("");
            switch (Now)
            {
                case '{': Group('}', depth); break;
                case '[': Group(']', depth); break;
                case '"': Text(); break;
                case 't': Word("true"); break;
                case 'f': Word("false"); break;
                case 'n': Word("null"); break;
                default: Number(); break;
            }
        }

        private void Group(char close, int depth)
        {
            _out.Append(Now);
            _i++;
            Space();
            if (Now == close) { _out.Append(close); _i++; return; }
            while (true)
            {
                Break(depth + 1);
                if (close == '}')
                {
                    if (Now != '"') throw Mistake("\"");
                    Text();
                    Space();
                    if (Now != ':') throw Mistake(":");
                    _i++;
                    _out.Append(_indent == null ? ":" : ": ");
                    Space();
                }
                Value(depth + 1);
                Space();
                if (Now == ',') { _i++; _out.Append(','); Space(); continue; }
                if (Now != close) throw Mistake(", " + close);
                _i++;
                Break(depth);
                _out.Append(close);
                return;
            }
        }

        private void Text()
        {
            int start = _i++;
            while (true)
            {
                if (_i >= _s.Length || _s[_i] < ' ') throw Mistake("\"");
                if (_s[_i] == '"') break;
                if (_s[_i] == '\\')
                {
                    _i++;
                    if (Now == 'u')
                    {
                        for (int k = 0; k < 4; k++) { _i++; if (!Uri.IsHexDigit(Now)) throw Mistake("0-9 A-F"); }
                    }
                    else if (Now == '\0' || "\"\\/bfnrt".IndexOf(Now) < 0) throw Mistake("\\\" \\\\ \\/ \\b \\f \\n \\r \\t \\u");
                }
                _i++;
            }
            _i++;
            _out.Append(_s, start, _i - start);
        }

        private void Word(string word)
        {
            if (string.CompareOrdinal(_s, _i, word, 0, word.Length) != 0) throw Mistake(word);
            _i += word.Length;
            _out.Append(word);
        }

        private void Number()
        {
            int start = _i;
            bool Digits() { int from = _i; while (Now is >= '0' and <= '9') _i++; return _i > from; }
            if (Now == '-') _i++;
            if (Now == '0') _i++; else if (!Digits()) throw Mistake("{ [ \" 0-9 true false null");
            if (Now == '.') { _i++; if (!Digits()) throw Mistake("0-9"); }
            if (Now is 'e' or 'E') { _i++; if (Now is '+' or '-') _i++; if (!Digits()) throw Mistake("0-9"); }
            _out.Append(_s, start, _i - start);
        }
    }

    // ── XML ──

    /// <summary>Lays XML out, or removes the space between its elements. Nothing from outside the file is ever loaded.</summary>
    public static string Xml(string text, string? indent)
    {
        try
        {
            var document = new XmlDocument { PreserveWhitespace = false, XmlResolver = null };
            // A document type stays in the text, but it is neither loaded nor unfolded
            using (var reader = new XmlTextReader(new StringReader(text)) { DtdProcessing = DtdProcessing.Parse, XmlResolver = null, EntityHandling = EntityHandling.ExpandCharEntities, WhitespaceHandling = WhitespaceHandling.Significant })
                document.Load(reader);
            string head = "";
            if (document.FirstChild is XmlDeclaration declaration)
            {
                head = declaration.OuterXml + (indent != null ? "\n" : "");
                document.RemoveChild(declaration);
            }
            var sb = new StringBuilder(text.Length + 256);
            var settings = new XmlWriterSettings { Indent = indent != null, IndentChars = indent ?? "", NewLineChars = "\n", OmitXmlDeclaration = true, NewLineHandling = NewLineHandling.None };
            using (var writer = XmlWriter.Create(sb, settings)) document.WriteTo(writer);
            return head + sb;
        }
        catch (XmlException ex)
        {
            throw new MistakeException(new Place(Math.Max(0, ex.LineNumber - 1), Math.Max(0, ex.LinePosition - 1)), "");
        }
    }
}
