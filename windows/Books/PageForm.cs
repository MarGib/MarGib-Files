using System;
using System.Windows;
using System.Windows.Media;
using Color = System.Windows.Media.Color;

namespace MarGibFiles.Books;

/// <summary>What the reader has chosen about letters.</summary>
internal readonly struct PageLook : IEquatable<PageLook>
{
    /// <summary>With serifs, humanist, without serifs.</summary>
    public static readonly string[] Fonts = { "Georgia, Times New Roman", "Palatino Linotype, Georgia", "Segoe UI" };
    public const string Typed = "Cascadia Mono, Consolas";

    public readonly int Size, Font;
    public readonly bool IsJustified;
    public PageLook(int size, int font, bool isJustified) => (Size, Font, IsJustified) = (size, font, isJustified);
    public bool Equals(PageLook other) => (Size, Font, IsJustified) == (other.Size, other.Font, other.IsJustified);
}

/// <summary>A page always has the same size in its own units, so the numbers of pages do not depend on the window.</summary>
internal static class PageSize
{
    public const double Width = 520, Height = 780, Side = 57, Top = 66, TextWidth = Width - 2 * Side, TextHeight = Height - 2 * Top;
    public const double CellGap = 6;
}

/// <summary>How a kind of block looks.</summary>
internal sealed class PageForm
{
    /// <summary>Of the letters, and from line to line.</summary>
    public readonly double Size, Step;
    public readonly double Left, Right, Indent, Before, After;
    public readonly bool IsTyped, IsStrong, HasHyphens;
    public readonly TextAlignment Align;

    /// <param name="before">The block before this one, if any.</param>
    public PageForm(PageLook look, Block block, Block? before)
    {
        double size = look.Size, step = Math.Round(size * 1.55);
        (Size, Step) = (size, step);
        bool follows(BlockKind kind) => before?.Kind == kind;
        if (block.Has(BlockFacts.SpaceBefore)) Before = step * 0.8;
        Align = block.Align switch { BlockAlign.Middle => TextAlignment.Center, BlockAlign.Right => TextAlignment.Right, BlockAlign.Own when look.IsJustified => TextAlignment.Justify, _ => TextAlignment.Left };
        HasHyphens = look.IsJustified && block.Align is BlockAlign.Own or BlockAlign.Left;
        bool isLeft = false;
        switch (block.Kind)
        {
            case BlockKind.Paragraph:
                if (block.Align == BlockAlign.Own && follows(BlockKind.Paragraph) && !block.Has(BlockFacts.SpaceBefore)) Indent = size * 1.3;
                if (before?.Kind is BlockKind.Code or BlockKind.Quote or BlockKind.Item or BlockKind.Cell) Before = Math.Max(Before, step * 0.5);
                break;
            case BlockKind.Heading:
                Size = size * (block.Level switch { 1 => 1.45, 2 => 1.25, _ => 1.12 });
                Step = Math.Round(Size * 1.28);
                (IsStrong, isLeft) = (true, true);
                // A title in several lines is one title
                Before = step * (follows(BlockKind.Heading) ? 0.2 : block.Level == 1 ? 1.5 : 1);
                After = step * (block.Level == 1 ? 1.1 : 0.5);
                break;
            case BlockKind.Item:
                Left = size * 1.5 * Math.Min((byte)6, block.Level);
                Before += step * (follows(BlockKind.Item) ? 0.12 : 0.37);
                break;
            case BlockKind.Quote:
                Left = size * 1.5 * Math.Min((byte)4, block.Level);
                Right = size * 1.5;
                if (!follows(BlockKind.Quote)) Before = Math.Max(Before, step * 0.5);
                break;
            case BlockKind.Code:
                (Size, Step) = (size * 0.78, Math.Round(size * 1.22));
                (Before, After) = (step * 0.4, step * 0.4);
                (IsTyped, isLeft) = (true, true);
                break;
            case BlockKind.Cell:
                (Size, Step) = (size * 0.84, Math.Round(size * 1.25));
                IsStrong = block.Has(BlockFacts.HeadCell);
                isLeft = true;
                break;
            case BlockKind.Caption:
                (Size, Step) = (size * 0.84, Math.Round(size * 1.25));
                (Before, After) = (step * 0.25, step * 0.6);
                (Align, HasHyphens) = (TextAlignment.Center, false);
                break;
            case BlockKind.Picture: (Before, After) = (step * 0.4, step * 0.4); break;
        }
        if (isLeft)
        {
            HasHyphens = block.Kind == BlockKind.Cell;
            if (Align == TextAlignment.Justify) Align = TextAlignment.Left;
        }
        if (block.Has(BlockFacts.GoesOn)) (Before, Indent) = (0, 0);
    }

    public double Width => PageSize.TextWidth - Left - Right;
}

/// <summary>Colors of a page.</summary>
internal sealed class Paper
{
    /// <summary>White, sepia, gray and night.</summary>
    public static readonly Paper[] All =
    {
        new(0xFFFFFF, 0x14181F, 0x5B6472, 0x0B5C97), new(0xF6EFDF, 0x2B241A, 0x6E6249, 0x8A3F12), new(0x4A4B50, 0xF0F0F2, 0xC4C5CC, 0xAED3FF), new(0x17171A, 0xC9C9CF, 0x8D8D95, 0x7FB4EA)
    };

    /// <summary>Of the page that is drawn when a book has no cover.</summary>
    public static readonly SolidColorBrush Binding = Brush(0x1E3A5F), BindingText = Brush(0xFFFFFF), BindingEdge = Brush(0xFFFFFF, 0.18);

    /// <summary>Dim is for numbers of pages and words below pictures, Faint behind typed text, Line in tables.</summary>
    public readonly SolidColorBrush Back, Text, Dim, Link, Faint, Line;

    private Paper(int back, int text, int dim, int link) => (Back, Text, Dim, Link, Faint, Line) = (Brush(back), Brush(text), Brush(dim), Brush(link), Brush(text, 0.07), Brush(text, 0.2));

    private static SolidColorBrush Brush(int color, double opacity = 1)
    {
        var brush = new SolidColorBrush(Color.FromArgb((byte)Math.Round(opacity * 255), (byte)(color >> 16), (byte)(color >> 8), (byte)color));
        brush.Freeze();
        return brush;
    }
}
