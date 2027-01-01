using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.TextFormatting;
using Brush = System.Windows.Media.Brush;
using FlowDirection = System.Windows.FlowDirection;
using FontFamily = System.Windows.Media.FontFamily;
using Lines = System.Windows.TextDecorations;

namespace MarGibFiles.Books;

/// <summary>Letters of one look, for Windows.</summary>
internal sealed class LetterProperties : TextRunProperties
{
    private static readonly TextDecorationCollection Under = Joined(Lines.Underline), Through = Joined(Lines.Strikethrough), Both = Joined(Lines.Underline.Concat(Lines.Strikethrough));

    private static TextDecorationCollection Joined(IEnumerable<TextDecoration> lines)
    {
        var all = new TextDecorationCollection(lines);
        all.Freeze();
        return all;
    }

    private readonly LetterLook _look;
    public LetterProperties(Typeface typeface, double size, LetterLook look, Brush brush, CultureInfo culture) => (Typeface, FontRenderingEmSize, _look, ForegroundBrush, CultureInfo) = (typeface, size, look, brush, culture);

    public override Typeface Typeface { get; }
    public override double FontRenderingEmSize { get; }
    public override double FontHintingEmSize => FontRenderingEmSize;
    public override Brush ForegroundBrush { get; }
    public override Brush? BackgroundBrush => null;
    public override CultureInfo CultureInfo { get; }
    public override TextEffectCollection? TextEffects => null;
    public override TextDecorationCollection? TextDecorations => (_look & (LetterLook.Underlined | LetterLook.Struck)) switch { 0 => null, LetterLook.Underlined => Under, LetterLook.Struck => Through, _ => Both };
    public override BaselineAlignment BaselineAlignment => (_look & LetterLook.Raised) != 0 ? BaselineAlignment.TextTop : (_look & LetterLook.Lowered) != 0 ? BaselineAlignment.Subscript : BaselineAlignment.Baseline;
}

/// <summary>A paragraph, for Windows.</summary>
internal sealed class LineProperties : TextParagraphProperties
{
    public LineProperties(TextRunProperties letters, TextAlignment align, double indent, bool isFirst) => (DefaultTextRunProperties, TextAlignment, Indent, FirstLineInParagraph) = (letters, align, indent, isFirst);

    public override FlowDirection FlowDirection => FlowDirection.LeftToRight;
    public override TextAlignment TextAlignment { get; }
    public override double LineHeight => 0;
    public override bool FirstLineInParagraph { get; }
    public override TextRunProperties DefaultTextRunProperties { get; }
    public override TextWrapping TextWrapping => TextWrapping.Wrap;
    public override TextMarkerProperties? TextMarkerProperties => null;
    public override double Indent { get; }
}

/// <summary>A small picture that stands among letters, on their line. It is drawn with the page, here it only takes its place.</summary>
internal sealed class PictureInLine : TextEmbeddedObject
{
    private readonly System.Windows.Size _size;
    private readonly Action<DrawingContext, int, Rect>? _draw;
    private readonly int _number;

    public PictureInLine(int number, System.Windows.Size size, TextRunProperties letters, Action<DrawingContext, int, Rect>? draw) => (_number, _size, Properties, _draw) = (number, size, letters, draw);

    public override CharacterBufferReference CharacterBufferReference => new(Block.Object.ToString(), 0);
    public override int Length => 1;
    public override TextRunProperties Properties { get; }
    public override LineBreakCondition BreakBefore => LineBreakCondition.BreakPossible;
    public override LineBreakCondition BreakAfter => LineBreakCondition.BreakPossible;
    public override bool HasFixedSize => true;
    public override TextEmbeddedObjectMetrics Format(double remaining) => new(_size.Width, _size.Height, _size.Height);
    public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => new(0, -_size.Height, _size.Width, _size.Height);
    public override void Draw(DrawingContext to, System.Windows.Point origin, bool rightToLeft, bool sideways) => _draw?.Invoke(to, _number, new Rect(new System.Windows.Point(origin.X, origin.Y - _size.Height), _size));
}

/// <summary>Lays out the text of blocks. Each thread has its own.</summary>
internal sealed class Press : IDisposable
{
    private const char SoftHyphen = '\u00AD', Joiner = '\u2060';

    private readonly TextFormatter _formatter = TextFormatter.Create(TextFormattingMode.Ideal);
    private readonly Dictionary<(string Font, bool IsStrong, bool IsItalic), Typeface> _typefaces = new();
    private readonly Dictionary<(string, bool, double), (double Up, double Down)> _heights = new();
    private readonly Hyphens? _hyphens;
    private readonly bool _joinsShortWords;
    private readonly CultureInfo _culture;
    private readonly List<int> _added = new();

    public Press(string language, Func<string, string> readHyphens)
    {
        _hyphens = Hyphens.Of(language, readHyphens);
        _joinsShortWords = new[] { "pl", "cs", "sk" }.Any(l => language.StartsWith(l, StringComparison.OrdinalIgnoreCase));
        try { _culture = language.Length > 0 ? CultureInfo.GetCultureInfo(language.Replace('_', '-')) : CultureInfo.InvariantCulture; }
        catch (CultureNotFoundException) { _culture = CultureInfo.InvariantCulture; }
    }

    public void Dispose() => _formatter.Dispose();

    public Typeface Typeface(string font, bool isStrong, bool isItalic = false)
    {
        if (_typefaces.TryGetValue((font, isStrong, isItalic), out var known)) return known;
        return _typefaces[(font, isStrong, isItalic)] = new Typeface(new FontFamily(font), isItalic ? FontStyles.Italic : FontStyles.Normal, isStrong ? FontWeights.Bold : FontWeights.Normal, FontStretches.Normal);
    }

    private static string FontOf(PageLook look, PageForm form) => form.IsTyped ? PageLook.Typed : PageLook.Fonts[look.Font];

    /// <summary>From the top of a line to the line on which letters stand; then the top and the height of letters.</summary>
    public (double Base, double Top, double Height) Base(PageLook look, PageForm form)
    {
        var key = (FontOf(look, form), form.IsStrong, form.Size);
        if (!_heights.TryGetValue(key, out var own))
        {
            var family = Typeface(key.Item1, form.IsStrong).FontFamily;
            _heights[key] = own = (family.Baseline * form.Size, (family.LineSpacing - family.Baseline) * form.Size);
        }
        double top = (form.Step - own.Up - own.Down) / 2;
        return (top + own.Up, top, own.Up + own.Down);
    }

    /// <summary>The text of a block with the signs that help to end its lines well.</summary>
    public BlockText Text(Book book, Block block, PageLook look, PageForm form, Paper? paper = null, Action<DrawingContext, int, Rect>? draw = null)
    {
        _added.Clear();
        string text = block.Text.EndsWith("\n", StringComparison.Ordinal) ? block.Text.TrimEnd('\n') : block.Text;
        if (form.HasHyphens && _hyphens != null && text.IndexOf(SoftHyphen) < 0) _hyphens.Find(text, _added);
        int hyphens = _added.Count;
        // No short word stays alone at the end of a line in these languages
        if (_joinsShortWords && !form.IsTyped)
            for (int n = 0; n + 2 < text.Length; n++)
                if (text[n + 1] == ' ' && "aiouwzAIOUWZ".IndexOf(text[n]) >= 0 && (n == 0 || text[n - 1] is ' ' or '\n' or '(')) _added.Add(n + 2);
        bool hasBoth = hyphens > 0 && _added.Count > hyphens;
        var added = _added.Count == 0 ? Array.Empty<int>() : _added.ToArray();
        if (hasBoth) Array.Sort(added);
        if (added.Length > 0)
        {
            var all = new char[text.Length + added.Length];
            int from = 0;
            for (int n = 0; n < added.Length; n++)
            {
                text.CopyTo(from, all, from + n, added[n] - from);
                all[added[n] + n] = text[added[n] - 1] == ' ' ? Joiner : SoftHyphen;
                from = added[n];
            }
            text.CopyTo(from, all, from + added.Length, text.Length - from);
            text = new string(all);
        }
        string font = FontOf(look, form);
        var ink = block.Kind == BlockKind.Caption ? paper?.Dim : paper?.Text;
        LetterProperties Letters(LetterLook look, bool isLink)
        {
            bool isTyped = (look & LetterLook.Typed) != 0 && !form.IsTyped, isMoved = (look & (LetterLook.Raised | LetterLook.Lowered)) != 0;
            return new(Typeface(isTyped ? PageLook.Typed : font, form.IsStrong || (look & LetterLook.Bold) != 0, (look & LetterLook.Italic) != 0),
                form.Size * (isMoved ? 0.7 : 1) * (isTyped ? 0.92 : 1), look, (isLink ? paper?.Link : ink) ?? System.Windows.Media.Brushes.Black, _culture);
        }
        var plain = Letters(LetterLook.Plain, false);
        var runs = block.Runs.Select(r => r.Look == LetterLook.Plain && r.Number == 0 ? plain : Letters(r.Look & ~LetterLook.Picture, r.Number > 0 && !r.IsPicture)).ToArray();
        return new BlockText(_formatter, book, block, form, text, added, plain, runs, draw);
    }

    /// <summary>A short text in one line, which ends with "…" when there is no room.</summary>
    public FormattedText Line(string text, PageLook look, double size, double width, Brush brush) => new(text, _culture, FlowDirection.LeftToRight, Typeface(PageLook.Fonts[look.Font], false), size, brush, 1)
    {
        MaxTextWidth = width, MaxLineCount = 1, Trimming = TextTrimming.CharacterEllipsis, TextAlignment = TextAlignment.Center
    };
}

/// <summary>The text of a block, ready to be broken into lines. Its own places count the added signs too.</summary>
internal sealed class BlockText : TextSource
{
    /// <summary>Windows looks at the whole run again for every line, so a long one becomes several.</summary>
    private const int LongestRun = 240;

    private readonly TextFormatter _formatter;
    private readonly Book _book;
    private readonly Block _block;
    private readonly PageForm _form;
    private readonly string _text;
    private readonly int[] _added;
    private readonly LetterProperties _plain;
    private readonly LetterProperties[] _runs;
    private readonly Action<DrawingContext, int, Rect>? _draw;
    private readonly LineProperties _first, _next;

    public BlockText(TextFormatter formatter, Book book, Block block, PageForm form, string text, int[] added, LetterProperties plain, LetterProperties[] runs, Action<DrawingContext, int, Rect>? draw)
    {
        (_formatter, _book, _block, _form, _text, _added, _plain, _runs, _draw) = (formatter, book, block, form, text, added, plain, runs, draw);
        (_first, _next) = (new(plain, form.Align, form.Indent, true), new(plain, form.Align, 0, false));
    }

    public int Length => _text.Length;

    /// <summary>A sign that is not in the book.</summary>
    public bool IsAdded(int at) => Array.BinarySearch(_added, Back(at)) is >= 0 and var n && _added[n] + n == at;

    /// <summary>From a place here to one in the block.</summary>
    public int Back(int at)
    {
        int low = 0, high = _added.Length;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (_added[middle] + middle < at) low = middle + 1; else high = middle;
        }
        return at - low;
    }

    private int Inside(int at)
    {
        int n = Array.BinarySearch(_added, at);
        return at + (n >= 0 ? n + 1 : ~n);
    }

    /// <summary>The line that begins at a place.</summary>
    public TextLine Line(int at, double width) => _formatter.FormatLine(this, at, width, at == 0 ? _first : _next, null);

    /// <summary>How wide it is without breaks.</summary>
    public double NaturalWidth => _formatter.FormatMinMaxParagraphWidth(this, 0, _first).MaxWidth;

    /// <summary>The size on a page of a picture that stands among letters.</summary>
    private static System.Windows.Size Small((int Width, int Height) size)
    {
        double wide = Math.Max(1, size.Width), high = Math.Max(1, size.Height), by = Math.Min(1, Math.Min(PageSize.TextWidth / wide, PageSize.TextHeight / 3 / high));
        return new(wide * by, high * by);
    }

    public override TextRun GetTextRun(int at)
    {
        if (at >= _text.Length) return new TextEndOfParagraph(1);
        if (_text[at] == '\n') return new TextEndOfLine(1);
        int run = _block.RunAt(IsAdded(at) ? Back(at) - 1 : Back(at)); // an added sign belongs to the letter before it
        if (run >= 0 && _block.Runs[run].IsPicture) return new PictureInLine(_block.Runs[run].Number, Small(_book.Pictures.TryGetValue(_block.Runs[run].Number, out var size) ? size : (16, 16)), _plain, _draw);
        int end = run + 1 < _block.Runs.Length ? Inside(_block.Runs[run + 1].Start) : _text.Length;
        int line = _text.IndexOf('\n', at, end - at);
        if (line >= 0) end = line;
        if (end - at > LongestRun && _text.LastIndexOf(' ', at + LongestRun, LongestRun) is > 0 and var space && space > at) end = space + 1;
        return new TextCharacters(_text, at, end - at, run < 0 ? _plain : _runs[run]);
    }

    public override TextSpan<CultureSpecificCharacterBufferRange> GetPrecedingText(int limit) => new(0, new CultureSpecificCharacterBufferRange(_plain.CultureInfo, CharacterBufferRange.Empty));

    public override int GetTextEffectCharacterIndexFromTextSourceCharacterIndex(int at) => at;
}
