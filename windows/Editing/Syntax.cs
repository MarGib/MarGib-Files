using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace MarGibFiles.Editing;

public enum Role : byte { None, Comment, Keyword, String, Number, Type, Function, Error }

/// <summary>A part of a line with one color.</summary>
public readonly struct Piece
{
    public Piece(int start, int length, Role role) { Start = start; Length = length; Role = role; }
    public int Start { get; }
    public int Length { get; }
    public Role Role { get; }
}

/// <summary>What is still open at the end of a line: a comment, a string, a tag… Two states that mean the same are equal.</summary>
public sealed class SyntaxState : IEquatable<SyntaxState>
{
    public SyntaxState(string kind, int number = 0, int depth = 0, string name = "", string quote = "", SyntaxState? inner = null)
    {
        (Kind, Number, Depth, Name, Quote, Inner) = (kind, number, depth, name, quote, inner);
    }
    public string Kind { get; }
    public int Number { get; }
    public int Depth { get; }
    public string Name { get; }
    public string Quote { get; }
    public SyntaxState? Inner { get; }
    public bool Equals(SyntaxState? o) => o is not null && Kind == o.Kind && Number == o.Number && Depth == o.Depth && Name == o.Name && Quote == o.Quote && Equals(Inner, o.Inner);
    public override bool Equals(object? obj) => Equals(obj as SyntaxState);
    public override int GetHashCode() => (Kind, Number, Depth, Name).GetHashCode();
}

/// <summary>
/// One language of shared/syntax.json, which macOS, Windows and Ubuntu have in common. The meaning of every field
/// is described in shared/README.md, and Tests/Editor goes through the examples that all three systems have to pass.
/// </summary>
public sealed class Syntax
{
    private sealed class Rule { public Regex Match = null!; public Role[] Roles = Array.Empty<Role>(); public string First = ""; public bool AtWord; }
    private sealed class Quoted { public string Open = "", Close = "", Escape = ""; public bool IsMultiline, IsChar, AtLineStart; }
    private sealed class Block { public string Open = "", Close = ""; public bool AtLineStart; }

    private const RegexOptions Ascii = RegexOptions.ECMAScript;
    private static readonly TimeSpan Limit = TimeSpan.FromMilliseconds(200);
    private static List<Syntax>? _all;
    private static Regex _number = null!;

    public string Id { get; private set; } = "";
    public string Name { get; private set; } = "";
    public string IndentAfter { get; private set; } = "";
    public bool UsesTabs { get; private set; }
    /// <summary>The marks of a comment; the second one is empty when the comment ends with the line.</summary>
    public (string Open, string Close) Comment { get; private set; }

    private string[] _extensions = Array.Empty<string>(), _files = Array.Empty<string>(), _programs = Array.Empty<string>(), _lineComments = Array.Empty<string>();
    private Rule[] _lineRules = Array.Empty<Rule>(), _inline = Array.Empty<Rule>();
    private Quoted[] _strings = Array.Empty<Quoted>();
    private Block[] _blocks = Array.Empty<Block>();
    private (string Mark, Role Role)[] _prefixes = Array.Empty<(string, Role)>();
    private HashSet<string> _keywords = new(), _types = new(), _constants = new();
    private Dictionary<string, string> _embedded = new();
    private Regex? _heredoc;
    private string _wordChars = "", _wordEnd = "", _key = "";
    private bool _isMarkup, _isPlain, _nested, _commentAtStart, _commentNeedsSpace, _prefixPlain, _functions, _capitalTypes;

    public static IReadOnlyList<Syntax> All => _all ?? throw new InvalidOperationException("The table of languages is not loaded");

    // ── The table ──

    public static void Load(string json)
    {
        var root = (Dictionary<string, object>)new JavaScriptSerializer { MaxJsonLength = 1 << 24 }.DeserializeObject(json);
        _number = Pattern((string)root["number"], false, atPlace: true);
        _all = ((IEnumerable)root["languages"]).Cast<Dictionary<string, object>>().Select(Read).ToList();
    }

    /// <summary>In the table \w, \d and \s mean ASCII, and \b goes with them.</summary>
    private static Regex Pattern(string pattern, bool ignoreCase, bool atPlace)
    {
        // The strict ASCII mode of .NET knows neither (?<=…) nor inline options, so the classes are written out
        string ascii = Regex.Replace(pattern, @"\\(.)|\[|\]", new ClassWriter().Write);
        return new Regex((atPlace ? @"\G" : "") + (atPlace ? "(?:" + ascii + ")" : ascii), (ignoreCase ? RegexOptions.IgnoreCase : RegexOptions.None) | RegexOptions.CultureInvariant, Limit);
    }

    private sealed class ClassWriter
    {
        private bool _inside;
        public string Write(Match m)
        {
            switch (m.Value)
            {
                case "[": _inside = true; return "[";
                case "]": _inside = false; return "]";
                case @"\w": return _inside ? "a-zA-Z0-9_" : "[a-zA-Z0-9_]";
                case @"\d": return _inside ? "0-9" : "[0-9]";
                case @"\s": return _inside ? @" \t\n\r\f\v" : @"[ \t\n\r\f\v]";
                case @"\S": return _inside ? m.Value : @"[^ \t\n\r\f\v]";
                case @"\W": return _inside ? m.Value : "[^a-zA-Z0-9_]";
                case @"\b": return "(?:(?<=[a-zA-Z0-9_])(?![a-zA-Z0-9_])|(?<![a-zA-Z0-9_])(?=[a-zA-Z0-9_]))";
                default: return m.Value;
            }
        }
    }

    private static Syntax Read(Dictionary<string, object> t)
    {
        string Text(Dictionary<string, object> from, string key) => from.TryGetValue(key, out var v) ? v as string ?? "" : "";
        bool Flag(Dictionary<string, object> from, string key) => from.TryGetValue(key, out var v) && v is true;
        string[] List(string key) => t.TryGetValue(key, out var v) ? ((IEnumerable)v).Cast<object>().OfType<string>().ToArray() : Array.Empty<string>();
        Dictionary<string, object>[] Items(string key) => t.TryGetValue(key, out var v) ? ((IEnumerable)v).Cast<Dictionary<string, object>>().ToArray() : Array.Empty<Dictionary<string, object>>();
        bool ignoreCase = Flag(t, "caseInsensitive");
        var words = ignoreCase ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;

        var s = new Syntax
        {
            Id = Text(t, "id"), Name = Text(t, "name"), IndentAfter = Text(t, "indentAfter"), UsesTabs = Flag(t, "useTabs"),
            _extensions = List("ext"), _files = List("files"), _programs = List("shebang"), _lineComments = List("lineComment"),
            _wordChars = Text(t, "wordChars"), _wordEnd = Text(t, "wordEnd"), _key = Text(t, "key"),
            _isMarkup = Flag(t, "markup"), _isPlain = Flag(t, "plain"), _nested = Flag(t, "nestedComments"),
            _commentAtStart = Flag(t, "commentAtStart"), _commentNeedsSpace = Flag(t, "commentNeedsSpace"), _prefixPlain = Flag(t, "prefixPlain"),
            _functions = Flag(t, "functions"), _capitalTypes = Flag(t, "capitalTypes"),
            _keywords = new(List("keywords"), words), _types = new(List("types"), words), _constants = new(List("constants"), words),
            _blocks = Items("blockComment").Select(b => new Block { Open = Text(b, "open"), Close = Text(b, "close"), AtLineStart = Flag(b, "lineStart") }).ToArray(),
            _strings = Items("strings").Select(b => new Quoted { Open = Text(b, "open"), Close = Text(b, "close"), Escape = Text(b, "escape"), IsMultiline = Flag(b, "multiline"), IsChar = Flag(b, "char"), AtLineStart = Flag(b, "lineStart") }).ToArray(),
            _lineRules = Items("lineRules").Select(r => new Rule { Match = Pattern(Text(r, "match"), ignoreCase, false), Roles = ((IEnumerable)r["roles"]).Cast<object>().Select(x => RoleOf(x as string)).ToArray() }).ToArray(),
            _inline = Items("inline").Select(r => new Rule { Match = Pattern(Text(r, "match"), ignoreCase, true), Roles = new[] { RoleOf(Text(r, "role")) }, First = Text(r, "first"), AtWord = Flag(r, "atWord") }).ToArray()
        };
        if (t.TryGetValue("prefixes", out var p)) s._prefixes = ((Dictionary<string, object>)p).Select(x => (x.Key, RoleOf(x.Value as string))).OrderByDescending(x => x.Key.Length).ToArray();
        if (t.TryGetValue("embed", out var e)) s._embedded = ((Dictionary<string, object>)e).ToDictionary(x => x.Key, x => (string)x.Value);
        if (Text(t, "heredoc") is { Length: > 0 } h) s._heredoc = Pattern(h, false, true);
        string own = Text(t, "commentWith");
        s.Comment = own.Length > 0 ? (own, "") : s._lineComments.Length > 0 ? (s._lineComments[0], "") : s._blocks.Length > 0 && !s._blocks[0].AtLineStart ? (s._blocks[0].Open, s._blocks[0].Close) : ("", "");
        return s;
    }

    private static Role RoleOf(string? name) => name switch
    {
        "comment" => Role.Comment, "keyword" => Role.Keyword, "string" => Role.String, "number" => Role.Number,
        "type" => Role.Type, "function" => Role.Function, "error" => Role.Error, _ => Role.None
    };

    // ── Which language ──

    public static Syntax? Detect(string fileName, string firstLine)
    {
        if (All.FirstOrDefault(l => l._files.Contains(fileName)) is { } byName) return byName;
        int dot = fileName.LastIndexOf('.');
        string extension = dot > 0 ? fileName.Substring(dot + 1).ToLowerInvariant() : "";
        if (extension.Length > 0 && All.FirstOrDefault(l => l._extensions.Contains(extension)) is { } byExtension) return byExtension;
        if (firstLine.StartsWith("#!", StringComparison.Ordinal))
        {
            string? program = firstLine.Substring(2).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Select(w => w.Substring(w.LastIndexOf('/') + 1)).FirstOrDefault(w => w != "env" && !w.StartsWith("-", StringComparison.Ordinal));
            if (program != null)
            {
                program = program.TrimEnd('0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '.');
                if (All.FirstOrDefault(l => l._programs.Contains(program)) is { } byProgram) return byProgram;
            }
        }
        return firstLine.StartsWith("<?xml", StringComparison.Ordinal) ? Find("xml") : null;
    }

    public static Syntax? Find(string id) => All.FirstOrDefault(l => l.Id == id);

    // ── Reading a line ──

    /// <summary>The parts of a line, and what is open at its end.</summary>
    public List<Piece> Scan(string line, SyntaxState? before, out SyntaxState? after)
    {
        var pieces = new List<Piece>();
        try { after = _isMarkup ? ScanMarkup(line, before, pieces) : ScanCode(line, before, pieces); }
        catch (RegexMatchTimeoutException) { after = null; } // a line made to be slow stays without colors
        return pieces;
    }

    private static bool Starts(string line, string what, int i) => what.Length > 0 && string.CompareOrdinal(line, i, what, 0, what.Length) == 0;
    private static bool IsWord(char c, string extra = "") => c == '_' || char.IsLetterOrDigit(c) || extra.IndexOf(c) >= 0;
    private static bool IsBlank(string line, int count) { for (int i = 0; i < count; i++) if (!char.IsWhiteSpace(line[i])) return false; return true; }

    private static void Put(List<Piece> pieces, int from, int to, Role role) { if (role != Role.None && to > from) pieces.Add(new Piece(from, to - from, role)); }

    private static int StringEnd(string line, int i, Quoted s, out bool isClosed)
    {
        while (i < line.Length)
        {
            if (s.Escape.Length == 2 && Starts(line, s.Escape, i)) { i += 2; continue; }
            if (s.Escape.Length == 1 && line[i] == s.Escape[0]) { i += 2; continue; }
            if (Starts(line, s.Close, i)) { isClosed = true; return i + s.Close.Length; }
            i++;
        }
        isClosed = false;
        return line.Length;
    }

    private static int CommentEnd(string line, int i, Block c, ref int depth, bool nested)
    {
        while (i < line.Length)
        {
            if (Starts(line, c.Close, i) && !(c.AtLineStart && i > 0))
            {
                depth--;
                i += c.Close.Length;
                if (depth == 0) return c.AtLineStart ? line.Length : i;
            }
            else if (nested && Starts(line, c.Open, i)) { depth++; i += c.Open.Length; }
            else i++;
        }
        return line.Length;
    }

    private bool KeyFollows(string line, int i)
    {
        if (_key.Length == 0) return false;
        while (i < line.Length && char.IsWhiteSpace(line[i])) i++;
        return Starts(line, _key, i);
    }

    private static readonly Regex Letter = new(@"\G'(?:\\(?:u\{[^}]*\}|x..|.)|[^'\\])'", RegexOptions.CultureInvariant, Limit);

    private SyntaxState? ScanCode(string line, SyntaxState? state, List<Piece> pieces)
    {
        int i = 0, n = line.Length;
        SyntaxState? heredoc = null;
        switch (state?.Kind)
        {
            case "heredoc":
                Put(pieces, 0, n, Role.String);
                string trimmed = line.Trim();
                return trimmed == state.Name || trimmed.TrimEnd(';') == state.Name ? null : state;
            case "comment":
                int open = state.Depth;
                i = CommentEnd(line, 0, _blocks[state.Number], ref open, _nested);
                Put(pieces, 0, i, Role.Comment);
                if (open > 0) return new SyntaxState("comment", state.Number, open);
                break;
            case "string":
                i = StringEnd(line, 0, _strings[state.Number], out bool ended);
                i = Math.Min(i, n);
                Put(pieces, 0, i, Role.String);
                if (!ended) return state;
                break;
        }

        List<(int From, int To, Role Role)>? ready = null; // what a line rule has colored already
        if (state == null)
            foreach (var r in _lineRules)
            {
                var m = r.Match.Match(line);
                if (!m.Success) continue;
                ready = new();
                for (int g = 0; g < r.Roles.Length; g++)
                    if (m.Groups[g + 1] is { Success: true, Length: > 0 } part) ready.Add((part.Index, part.Index + part.Length, r.Roles[g]));
                break;
            }

        while (i < n)
        {
            if (ready != null && ready.FindIndex(r => r.From == i) is var known && known >= 0)
            {
                Put(pieces, i, ready[known].To, ready[known].Role);
                i = ready[known].To;
                continue;
            }
            char c = line[i], previous = i > 0 ? line[i - 1] : '\0';

            bool found = false;
            foreach (var r in _inline)
            {
                if (r.First.IndexOf(c) < 0 || (r.AtWord && i > 0 && IsWord(previous))) continue;
                var m = r.Match.Match(line, i);
                if (!m.Success) continue;
                Put(pieces, i, i + m.Length, r.Roles[0]);
                i += m.Length;
                found = true;
                break;
            }
            if (found) continue;

            int k = Array.FindIndex(_blocks, b => Starts(line, b.Open, i) && !(b.AtLineStart && i > 0));
            if (k >= 0)
            {
                int depth = 1, end = CommentEnd(line, i + _blocks[k].Open.Length, _blocks[k], ref depth, _nested);
                Put(pieces, i, end, Role.Comment);
                i = end;
                if (depth > 0) return new SyntaxState("comment", k, depth);
                continue;
            }
            if (Array.Exists(_lineComments, x => Starts(line, x, i)) && !(_commentAtStart && !IsBlank(line, i)) && !(_commentNeedsSpace && i > 0 && !char.IsWhiteSpace(previous)))
            {
                Put(pieces, i, n, Role.Comment);
                break;
            }
            if (_heredoc != null && _heredoc.Match(line, i) is { Success: true } here)
            {
                heredoc = new SyntaxState("heredoc", name: here.Groups[1].Value);
                Put(pieces, i, i + here.Length, Role.String);
                i += here.Length;
                continue;
            }
            k = Array.FindIndex(_strings, s => Starts(line, s.Open, i) && !(s.AtLineStart && !IsBlank(line, i)) && !(s.IsChar && !Letter.IsMatch(line, i)));
            if (k >= 0)
            {
                int end = Math.Min(n, StringEnd(line, i + _strings[k].Open.Length, _strings[k], out bool isClosed));
                Put(pieces, i, end, isClosed && KeyFollows(line, end) ? Role.Function : Role.String);
                i = end;
                if (!isClosed && _strings[k].IsMultiline) return new SyntaxState("string", k);
                continue;
            }
            if (_isPlain) { i++; continue; }

            if (c is >= '0' and <= '9' && !(i > 0 && IsWord(previous, _wordChars)))
            {
                var m = _number.Match(line, i);
                int end = i + Math.Max(1, m.Length);
                Put(pieces, i, end, Role.Number);
                i = end;
                continue;
            }
            int mark = Array.FindIndex(_prefixes, x => Starts(line, x.Mark, i));
            if (mark >= 0 && !(i > 0 && previous == _prefixes[mark].Mark[_prefixes[mark].Mark.Length - 1]))
            {
                string prefix = _prefixes[mark].Mark, allowed = _prefixPlain ? "" : _wordChars;
                int j = i + prefix.Length;
                if (j < n && IsWord(line[j]) && !(prefix == "." && char.IsDigit(line[j])))
                {
                    while (j < n && IsWord(line[j], allowed)) j++;
                    Put(pieces, i, j, _constants.Contains(line.Substring(i, j - i)) ? Role.Number : _prefixes[mark].Role);
                    i = j;
                    continue;
                }
            }
            if (c == '_' || char.IsLetter(c) || (c != '-' && _wordChars.IndexOf(c) >= 0))
            {
                int j = i + 1;
                while (j < n && IsWord(line[j], _wordChars)) j++;
                if (j < n && _wordEnd.IndexOf(line[j]) >= 0 && !(j + 1 < n && line[j + 1] == '=')) j++;
                string word = line.Substring(i, j - i);
                var role = _constants.Contains(word) ? Role.Number : _keywords.Contains(word) ? Role.Keyword : _types.Contains(word) ? Role.Type : Role.None;
                if (KeyFollows(line, j)) role = Role.Function;
                if (role == Role.None && _functions && j < n && line[j] == '(') role = Role.Function;
                if (role == Role.None && _capitalTypes && char.IsUpper(word[0]) && word.Any(char.IsLower)) role = Role.Type;
                Put(pieces, i, j, role);
                i = j;
                continue;
            }
            i++;
        }
        return heredoc;
    }

    // ── XML and HTML ──

    private static readonly Regex Tag = new(@"\G</?[A-Za-z_?!][a-zA-Z0-9_:.-]*", RegexOptions.CultureInvariant, Limit);
    private static readonly Regex Entity = new(@"\G&#?[a-zA-Z0-9_]+;", RegexOptions.CultureInvariant, Limit);

    private SyntaxState? ScanMarkup(string line, SyntaxState? state, List<Piece> pieces)
    {
        int i = 0, n = line.Length;
        var comment = _blocks[0];
        while (i < n || state?.Kind == "embed")
        {
            int at, end;
            switch (state?.Kind)
            {
                case "embed":
                    at = ClosingTag(line, state.Name, i);
                    end = at < 0 ? n : at;
                    if (Find(_embedded[state.Name]) is not { } language) { state = null; continue; }
                    var inside = language.Scan(line.Substring(i, end - i), state.Inner, out var inner);
                    foreach (var p in inside) pieces.Add(new Piece(p.Start + i, p.Length, p.Role));
                    if (at < 0) return new SyntaxState("embed", name: state.Name, inner: inner);
                    (i, state) = (end, null);
                    continue;
                case "comment":
                    int depth = 1;
                    end = CommentEnd(line, i, comment, ref depth, false);
                    Put(pieces, i, end, Role.Comment);
                    i = end;
                    if (depth == 0) state = null;
                    continue;
                case "cdata":
                    at = line.IndexOf("]]>", i, StringComparison.Ordinal);
                    end = at < 0 ? n : at + 3;
                    Put(pieces, i, end, Role.String);
                    i = end;
                    if (at >= 0) state = null;
                    continue;
                case "tagstring":
                    at = line.IndexOf(state.Quote, i, StringComparison.Ordinal);
                    end = at < 0 ? n : at + 1;
                    Put(pieces, i, end, Role.String);
                    i = end;
                    if (at >= 0) state = new SyntaxState("tag", name: state.Name);
                    continue;
                case "tag":
                    char c = line[i];
                    if (c == '>' || Starts(line, "/>", i) || Starts(line, "?>", i))
                    {
                        end = i + (c == '>' ? 1 : 2);
                        Put(pieces, i, end, Role.Type);
                        i = end;
                        state = c == '>' && _embedded.ContainsKey(state.Name) ? new SyntaxState("embed", name: state.Name) : null;
                    }
                    else if (c is '"' or '\'')
                    {
                        at = line.IndexOf(c, i + 1);
                        end = at < 0 ? n : at + 1;
                        Put(pieces, i, end, Role.String);
                        i = end;
                        if (at < 0) state = new SyntaxState("tagstring", name: state.Name, quote: c.ToString());
                    }
                    else if (IsWord(c, ":@"))
                    {
                        int j = i;
                        while (j < n && IsWord(line[j], ":.@-")) j++;
                        Put(pieces, i, j, Role.Function);
                        i = j;
                    }
                    else i++;
                    continue;
            }
            if (Starts(line, comment.Open, i))
            {
                int depth = 1;
                end = CommentEnd(line, i + comment.Open.Length, comment, ref depth, false);
                Put(pieces, i, end, Role.Comment);
                i = end;
                if (depth > 0) state = new SyntaxState("comment", 0, 1);
            }
            else if (Starts(line, "<![CDATA[", i)) state = new SyntaxState("cdata");
            else if (line[i] == '<' && Tag.Match(line, i) is { Success: true } tag)
            {
                Put(pieces, i, i + tag.Length, Role.Type);
                i += tag.Length;
                state = new SyntaxState("tag", name: tag.Value.TrimStart('<').ToLowerInvariant());
            }
            else if (line[i] == '&' && Entity.Match(line, i) is { Success: true } entity)
            {
                Put(pieces, i, i + entity.Length, Role.Number);
                i += entity.Length;
            }
            else i++;
        }
        return state;
    }

    private static int ClosingTag(string line, string name, int i)
    {
        while ((i = line.IndexOf("</" + name, i, StringComparison.OrdinalIgnoreCase)) >= 0)
        {
            int after = i + 2 + name.Length;
            if (after >= line.Length || !(line[after] < 128 && IsWord(line[after]))) return i;
            i = after;
        }
        return -1;
    }
}
