using System.Web.Script.Serialization;
using MarGibFiles.Editing;

namespace MarGibFiles.Tests;

/// <summary>The text model of the editor: ends of lines, undo, moving by words.</summary>
internal static class DocumentChecks
{
    private static TextDocument Typed(string text, string typed)
    {
        var d = new TextDocument(text);
        d.MoveTo(d.End);
        foreach (char c in typed) d.ReplaceSelection(c.ToString(), 't');
        return d;
    }

    public static void KeepsEveryEndOfLine()
    {
        foreach (string s in new[] { "", "a", "a\n", "a\r\nb\nc\rd", "\r\n\r\n", "\n\r", "a\r\n" }) Check.Same(s, new TextDocument(s).GetText());
        Check.Same(LineEnd.Lf, new TextDocument("a\nb\nc\r\n").NewLine);
        Check.True(new TextDocument("a\nb\r\n").HasMixedEnds, "mixed ends are not seen");
    }

    public static void EditsAnywhere()
    {
        var d = new TextDocument("one\ntwo\nthree");
        d.Replace(new Place(0, 1), new Place(2, 2), "X\r\nY");
        Check.Same("oX\nYree", d.GetText());
        Check.Same(new Place(1, 1), d.Caret);
        d.Undo();
        Check.Same("one\ntwo\nthree", d.GetText());
        d.Redo();
        Check.Same("oX\nYree", d.GetText());
    }

    public static void TypingIsUndoneByWords()
    {
        var d = Typed("", "one two three");
        d.Undo(); Check.Same("one two ", d.GetText());
        d.Undo(); Check.Same("one ", d.GetText());
        d.Undo(); Check.Same("", d.GetText());
        Check.True(!d.Undo(), "more to undo than was done");
        d.Redo(); d.Redo(); d.Redo(); Check.Same("one two three", d.GetText());
    }

    public static void KnowsWhetherSaved()
    {
        var d = Typed("a", "b");
        Check.True(d.IsChanged, "a typed letter is not a change");
        d.MarkSaved();
        d.ReplaceSelection("c", 't');
        Check.True(d.IsChanged, "typing after saving is not a change");
        d.Undo();
        Check.Same("ab", d.GetText());
        Check.True(!d.IsChanged, "undoing to the saved text still counts as a change");
        d.Undo();
        Check.True(d.IsChanged, "undoing past the saved text is a change");
    }

    public static void RandomChangesAreUndoneExactly()
    {
        var random = new Random(5);
        var d = new TextDocument("alpha\r\nbeta\ngamma\n\ndelta");
        var texts = new List<string> { d.GetText() };
        string[] pieces = { "", "x", "\n", "one\r\ntwo", "\n\n", "long text with words" };
        for (int i = 0; i < 400; i++)
        {
            Place Any() { int line = random.Next(d.Count); return new Place(line, random.Next(d[line].Length + 1)); }
            var (a, b) = (Any(), Any());
            d.Select(a, b);
            switch (random.Next(9))
            {
                case 0: EditCommands.Duplicate(d); break;
                case 1: EditCommands.DeleteLines(d); break;
                case 2: EditCommands.MoveLines(d, 1); break;
                case 3: EditCommands.MoveLines(d, -1); break;
                case 4: EditCommands.Indent(d, "  "); break;
                case 5: EditCommands.ToggleComment(d, "//"); break;
                case 6: EditCommands.NewLine(d, "\t"); break;
                default: d.Replace(d.From, d.To, pieces[random.Next(pieces.Length)]); break;
            }
            string now = d.GetText();
            if (now != texts[texts.Count - 1]) texts.Add(now);
            Check.Same(now, new TextDocument(now).GetText());
        }
        for (int i = texts.Count - 1; i > 0;)
        {
            Check.True(d.Undo(), "nothing to undo too early");
            string now = d.GetText();
            if (now == texts[i]) continue; // a change that left the text the same
            i--;
            Check.Same(texts[i], now, $"step {i}");
        }
        while (d.Redo()) { }
        Check.Same(texts[texts.Count - 1], d.GetText());
    }

    public static void MovesByCharactersAndWords()
    {
        var d = new TextDocument("a👍🏽é e\u0301x foo_bar(baz)");
        var p = new Place(0, 0);
        var stops = new List<int>();
        while (p != d.End && stops.Count < 40) { p = d.Next(p); stops.Add(p.Column); }
        Check.Same("1,5,6,7,9,10", string.Join(",", stops.Take(6)));
        var back = new List<int>();
        while (p.Column > 0) { back.Add(p.Column); p = d.Previous(p); }
        back.Reverse();
        Check.Same(string.Join(",", stops), string.Join(",", back));
        Check.Same("foo_bar", d.GetText(d.WordAt(new Place(0, 13)).From, d.WordAt(new Place(0, 13)).To));
        Check.Same(new Place(0, 18), d.NextWord(new Place(0, 11)));
    }

    public static void ChangesEnds()
    {
        var d = new TextDocument("a\nb\r\nc");
        d.SetNewLine(LineEnd.CrLf);
        Check.Same("a\r\nb\r\nc", d.GetText());
        d.Undo();
        Check.Same("a\nb\r\nc", d.GetText());
    }
}

internal static class CommandChecks
{
    private static string After(string text, Place anchor, Place caret, Action<TextDocument> command, out TextDocument d)
    {
        d = new TextDocument(text);
        d.Select(anchor, caret);
        command(d);
        return d.GetText();
    }
    private static Place P(int line, int column) => new(line, column);

    public static void Lines()
    {
        Check.Same("a\na\nb", After("a\nb", P(0, 1), P(0, 1), EditCommands.Duplicate, out var d));
        Check.Same(P(1, 1), d.Caret);
        Check.Same("a\nb\nb", After("a\nb", P(1, 0), P(1, 0), EditCommands.Duplicate, out _));
        Check.Same("ababc", After("abc", P(0, 0), P(0, 2), EditCommands.Duplicate, out d));
        Check.Same("ab", d.SelectedText);
        Check.Same("b", After("a\nb", P(0, 0), P(0, 0), EditCommands.DeleteLines, out _));
        Check.Same("a", After("a\nb", P(1, 1), P(1, 1), EditCommands.DeleteLines, out _));
        Check.Same("", After("a", P(0, 1), P(0, 1), EditCommands.DeleteLines, out _));
        Check.Same("b\r\na", After("a\r\nb", P(1, 0), P(1, 0), x => EditCommands.MoveLines(x, -1), out d));
        Check.Same(P(0, 0), d.Caret);
        Check.Same("c\na\nb", After("a\nb\nc", P(0, 0), P(1, 1), x => EditCommands.MoveLines(x, 1), out d));
        Check.Same("a\r\nb", d.SelectedText);
    }

    public static void Indents()
    {
        Check.Same("  a\n  b\nc", After("a\nb\nc", P(0, 0), P(2, 0), x => EditCommands.Indent(x, "  "), out var d));
        Check.Same(P(2, 0), d.Caret);
        Check.Same("a   b", After("ab", P(0, 1), P(0, 1), x => EditCommands.Indent(x, "    "), out _));
        Check.Same("a\nb", After("\ta\n  b", P(0, 0), P(1, 3), x => EditCommands.Outdent(x, "    "), out _));
        Check.Same("if {\r\n  \r\n}", After("if {}", P(0, 4), P(0, 4), x => EditCommands.NewLine(x, "  "), out d));
        Check.Same(P(1, 2), d.Caret);
        Check.Same("  a\r\n  b", After("  ab", P(0, 3), P(0, 3), x => EditCommands.NewLine(x, "    "), out _));
        Check.Same("def f():\r\n  ", After("def f():", P(0, 8), P(0, 8), x => EditCommands.NewLine(x, "  ", ":([{"), out _));
        Check.Same("  ", EditCommands.IndentOf(new TextDocument("a\n  b\n    c\n  d")));
        Check.Same("\t", EditCommands.IndentOf(new TextDocument("a\n\tb\n\t\tc")));
    }

    public static void Comments()
    {
        Check.Same("  // a\n\n  //   b", After("  a\n\n    b", P(0, 0), P(2, 5), x => EditCommands.ToggleComment(x, "//"), out var d));
        EditCommands.ToggleComment(d, "//");
        Check.Same("  a\n\n    b", d.GetText());
        Check.Same("<!-- <b> -->", After("<b>", P(0, 1), P(0, 1), x => EditCommands.ToggleComment(x, "<!--", "-->"), out d));
        Check.Same(P(0, 6), d.Caret);
        EditCommands.ToggleComment(d, "<!--", "-->");
        Check.Same("<b>", d.GetText());
        Check.Same("#a", After("# #a", P(0, 0), P(0, 0), x => EditCommands.ToggleComment(x, "#"), out _));
    }

    public static void Brackets()
    {
        var d = new TextDocument("f(a[1],\n \")\" )x");
        Check.Same((P(0, 1), P(1, 5)), EditCommands.MatchingBracket(d, P(0, 2), p => !(p.Line == 1 && p.Column == 2))!.Value);
        Check.Same((P(1, 5), P(0, 1)), EditCommands.MatchingBracket(d, P(1, 6), p => !(p.Line == 1 && p.Column == 2))!.Value);
        Check.True(EditCommands.MatchingBracket(new TextDocument("((a)"), P(0, 1)) == null, "a lonely bracket has a pair");
    }
}

internal static class SearchChecks
{
    private static int Find(string text, string what, bool matchCase = false, bool words = false, bool pattern = false)
    {
        var d = new TextDocument(text);
        return new TextSearch(what, matchCase, words, pattern).FindAll(d.Lines(0, d.Count)).Count;
    }

    private static string Replace(string text, string what, string with, bool pattern = false, bool words = false, Place? from = null, Place? to = null)
    {
        var d = new TextDocument(text);
        new TextSearch(what, false, words, pattern).ReplaceAll(d, from ?? new Place(0, 0), to ?? d.End, with);
        string result = d.GetText();
        d.Undo();
        Check.Same(text, d.GetText(), "undo after replacing");
        return result;
    }

    public static void Finds()
    {
        Check.Same(3, Find("Ab ab\nxab", "ab"));
        Check.Same(2, Find("Ab ab\nxab", "ab", matchCase: true));
        Check.Same(2, Find("Ab ab\nxab", "ab", words: true));
        Check.Same(1, Find("a.b axb", "a.b"));
        Check.Same(2, Find("a.b axb", "a.b", pattern: true));
        Check.Same(1, Find("Zażółć GĘŚLĄ jaźń", "gęślą"));
        Check.Same(0, Find("abc", "x*", pattern: true));
        Check.Throws<ArgumentException>(() => Find("a", "(", pattern: true));
        Check.Throws<System.Text.RegularExpressions.RegexMatchTimeoutException>(() => Find(new string('a', 40) + "!", "(a+)+$", pattern: true));
    }

    public static void Replaces()
    {
        Check.Same("x x\r\ny\nx", Replace("a A\r\ny\na", "a", "x"));
        Check.Same("b=a\nd=c", Replace("a=b\nc=d", @"(\w)=(\w)", "$2=$1", pattern: true));
        Check.Same("$1", Replace("a", "a", "$1"));
        Check.Same("a\r\nb\r\nc", Replace("a,b\r\nc", ",", @"\n", pattern: true));
        Check.Same("a x x a", Replace("a a a a", "a", "x", from: new Place(0, 1), to: new Place(0, 6)));
        Check.Same("aa", Replace("a.a.", @"\.", "", pattern: true));
    }

    public static void ReplacesOne()
    {
        var s = new TextSearch(@"(\w+)!", false, false, true);
        Check.Same("<ab>", s.ReplacementFor("x ab!", new Hit(0, 2, 3), "<$1>"));
        Check.True(s.ReplacementFor("x ab?", new Hit(0, 2, 3), "") == null, "a hit that is gone is still replaced");
    }
}

internal static class ToolChecks
{
    public static void Lines()
    {
        Check.Same("a,B,c", string.Join(",", TextTools.Sort(new[] { "c", "B", "a" }, false)));
        Check.Same("c,B,a", string.Join(",", TextTools.Sort(new[] { "c", "B", "a" }, true)));
        Check.Same("a,b", string.Join(",", TextTools.RemoveRepeated(new[] { "a", "b", "a" })));
        Check.Same("a,b", string.Join(",", TextTools.RemoveEmpty(new[] { "a", " ", "", "b" })));
        Check.Same("  a b c", TextTools.Join(new[] { "  a ", " b", "", "c" })[0]);
        Check.Same("a   b", TextTools.TabsToSpaces("a\tb", 4));
        Check.Same("\t  a  b", TextTools.SpacesToTabs("      a  b", 4));
        Check.Same("Don't Żuraw 2nd", TextTools.Title("DON'T żuraw 2ND"));
    }

    public static void Counts()
    {
        var d = new TextDocument("One two\n👍 x\n");
        Check.Same((10, 4, 2), TextTools.Count(d, new Place(0, 0), d.End));
    }

    public static void Json()
    {
        const string s = "{\"b\":1.0,\"a\":[1,{\"x\":null}],\"e\":{},\"t\":\"\\u0041\\n\"}";
        string nice = TextTools.Json(s, "  ");
        Check.Same("{\n  \"b\": 1.0,\n  \"a\": [\n    1,\n    {\n      \"x\": null\n    }\n  ],\n  \"e\": {},\n  \"t\": \"\\u0041\\n\"\n}", nice);
        Check.Same(s, TextTools.Json(nice, null));
        Check.Same(new Place(1, 5), Check.Throws<TextTools.MistakeException>(() => TextTools.Json("{\n\"a\": }", "  ")).At);
        foreach (string bad in new[] { "", "{", "[1,]", "{\"a\" 1}", "01", "\"\\x\"", "[1] 2", "tru" }) Check.Throws<TextTools.MistakeException>(() => TextTools.Json(bad, null));
    }

    public static void Xml()
    {
        const string s = "<?xml version=\"1.0\" encoding=\"utf-8\"?><a x=\"1\"><!-- c --><b>text</b><c /></a>";
        string nice = TextTools.Xml(s, "  ");
        Check.Same("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<a x=\"1\">\n  <!-- c -->\n  <b>text</b>\n  <c />\n</a>", nice);
        Check.Same(s, TextTools.Xml(nice, null));
        Check.Same(1, Check.Throws<TextTools.MistakeException>(() => TextTools.Xml("<a>\n<b></a>", "  ")).At.Line);
        Check.True(TextTools.Xml("<!DOCTYPE a [<!ENTITY e \"x\">]><a>&e;</a>", null).Contains("&e;"), "an entity was unfolded");
    }
}

/// <summary>The examples that macOS, Windows and Ubuntu have in common.</summary>
internal static class SyntaxChecks
{
    private static readonly string Folder = AppDomain.CurrentDomain.BaseDirectory + "shared\\";
    static SyntaxChecks() => Syntax.Load(File.ReadAllText(Folder + "syntax.json"));

    public static void SharedExamples()
    {
        var examples = (object[])new JavaScriptSerializer().DeserializeObject(File.ReadAllText(Folder + "syntax-tests.json"));
        var wrong = new List<string>();
        int lines = 0;
        foreach (Dictionary<string, object> example in examples)
        {
            var language = Syntax.Find((string)example["language"])!;
            SyntaxState? state = null;
            foreach (object[] line in (object[])example["lines"])
            {
                lines++;
                string expected = string.Join(" ", line.Skip(1)), got = string.Join(" ", language.Scan((string)line[0], state, out state).Select(p => $"{p.Start},{p.Length},{p.Role.ToString().ToLowerInvariant()}"));
                if (got != expected) wrong.Add($"{language.Id}: {line[0]}\n      expected {expected}\n      got      {got}");
            }
        }
        Check.True(lines > 100, $"only {lines} lines");
        Check.True(wrong.Count == 0, $"{wrong.Count} of {lines} lines differ\n    " + string.Join("\n    ", wrong));
    }

    public static void Detects()
    {
        string Id(string name, string first = "") => Syntax.Detect(name, first)?.Id ?? "none";
        Check.Same("csharp json dockerfile", $"{Id("A.CS")} {Id(".prettierrc")} {Id("Dockerfile")}");
        Check.Same("python bash xml none", $"{Id("tool", "#!/usr/bin/env python3.11")} {Id("run", "#!/bin/bash -e")} {Id("x", "<?xml version=\"1.0\"?>")} {Id("notes.txt")}");
    }

    public static void EveryLanguageReadsAnything()
    {
        var random = new Random(3);
        const string signs = "ab1 \"'`/*#<>-=(){}[]\\@$%&!?:;.,|~_\tżĄ";
        foreach (var language in Syntax.All)
        {
            SyntaxState? state = null;
            for (int i = 0; i < 300; i++)
            {
                string line = new(Enumerable.Range(0, random.Next(60)).Select(_ => signs[random.Next(signs.Length)]).ToArray());
                int end = 0;
                foreach (var p in language.Scan(line, state, out state))
                {
                    Check.True(p.Start >= end && p.Length > 0 && p.Start + p.Length <= line.Length, $"{language.Id}: parts of <{line}> overlap");
                    end = p.Start + p.Length;
                }
            }
        }
    }
}

internal static class EncodingChecks
{
    public static void OldEncodingsStay()
    {
        const string text = "Zażółć gęślą jaźń, ŚWIĄTEK źdźbło\r\n";
        foreach (var e in Services.TextFiles.Choices)
        {
            var bytes = e.GetPreamble().Concat(e.GetBytes(text)).ToArray();
            var (read, found) = Services.TextFiles.Decode(bytes, bytes.Length);
            if (e.CodePage is not (1250 or 28592) || System.Text.Encoding.Default.CodePage == 1250)
                Check.Same(Services.TextFiles.NameOf(e) + text, Services.TextFiles.NameOf(found) + read);
        }
    }

    public static void NoticesLostLetters()
    {
        Check.Same(3, Services.TextFiles.FirstLost("aąb中", System.Text.Encoding.GetEncoding(1250)));
        Check.Same(-1, Services.TextFiles.FirstLost("aąb", System.Text.Encoding.GetEncoding(28592)));
        Check.Same(-1, Services.TextFiles.FirstLost("中👍", Services.TextFiles.Utf8));
    }

    public static void SavesSafely()
    {
        string path = Path.GetTempFileName();
        try
        {
            File.WriteAllText(path, "old");
            Services.TextFiles.Save(path, "nowy ą", Services.TextFiles.Utf8);
            Check.Same("nowy ą", File.ReadAllText(path));
            Check.True(!File.Exists(path + ".saving"), "the temporary file stays");
            using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.None))
                Check.Throws<IOException>(() => Services.TextFiles.Save(path, "x", Services.TextFiles.Utf8));
            Check.Same("nowy ą", File.ReadAllText(path));
        }
        finally { File.Delete(path); }
    }
}
