using System;
using System.Collections.Generic;
using System.Linq;

namespace MarGibFiles.Books;

/// <summary>Where something is in a book: a block, and a letter of its text. Stays the same with every size of letters.</summary>
internal readonly struct Place : IEquatable<Place>, IComparable<Place>
{
    public readonly int Block, Offset;
    public Place(int block, int offset) => (Block, Offset) = (block, offset);

    public int CompareTo(Place other) => Block != other.Block ? Block.CompareTo(other.Block) : Offset.CompareTo(other.Offset);
    public bool Equals(Place other) => CompareTo(other) == 0;
    public override bool Equals(object? other) => other is Place place && Equals(place);
    public override int GetHashCode() => Block * 397 ^ Offset;
    public static bool operator <=(Place a, Place b) => a.CompareTo(b) <= 0;
    public static bool operator >=(Place a, Place b) => a.CompareTo(b) >= 0;
    public static bool operator <(Place a, Place b) => a.CompareTo(b) < 0;
    public static bool operator >(Place a, Place b) => a.CompareTo(b) > 0;
    public static bool operator ==(Place a, Place b) => a.Equals(b);
    public static bool operator !=(Place a, Place b) => !a.Equals(b);
}

internal enum BlockKind : byte { Paragraph, Heading, Item, Quote, Code, Cell, Caption, Picture, Rule }

/// <summary>Own is as the reader likes.</summary>
internal enum BlockAlign : byte { Own, Left, Middle, Right }

/// <summary>What is said about a block besides its kind. A very long block is cut into pieces, and GoesOn is not the first of them.</summary>
[Flags]
internal enum BlockFacts : byte { None, NewPage = 1, SpaceBefore = 2, RowStart = 4, HeadCell = 8, TableStart = 16, GoesOn = 128 }

/// <summary>Looks of letters, which add up.</summary>
[Flags]
internal enum LetterLook : byte { Plain, Bold = 1, Italic = 2, Underlined = 4, Struck = 8, Raised = 16, Lowered = 32, Typed = 64, Picture = 128 }

/// <summary>Letters of one look. It ends where the next one starts.</summary>
internal readonly struct Run
{
    public readonly int Start, Number;
    public readonly LetterLook Look;

    /// <param name="number">Of a link, from 1; or of a picture.</param>
    public Run(int start, LetterLook look, int number) => (Start, Look, Number) = (start, look, number);
    public bool Has(LetterLook look) => (Look & look) != 0;
    public bool IsPicture => Has(LetterLook.Picture);
}

internal sealed class Block
{
    /// <summary>What stands in the text for a picture.</summary>
    public const char Object = '\uFFFC';

    public BlockKind Kind;

    /// <summary>Of a heading from 1 to 6, of an item and a quotation from 1.</summary>
    public byte Level = 1;

    /// <summary>Of an item: 0 for a bullet, below zero when it only goes on.</summary>
    public int Number = -1;

    /// <summary>What a cell takes.</summary>
    public ushort Columns = 1, Rows = 1;
    public BlockAlign Align;
    public BlockFacts Facts;
    public string Text = "";
    public Run[] Runs = Array.Empty<Run>();

    public bool Has(BlockFacts fact) => (Facts & fact) != 0;

    /// <summary>The run in which a letter is, or below zero.</summary>
    public int RunAt(int offset)
    {
        int low = 0, high = Runs.Length;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (Runs[middle].Start <= offset) low = middle + 1; else high = middle;
        }
        return low - 1;
    }

    public IEnumerable<int> Pictures => Runs.Where(r => r.IsPicture).Select(r => r.Number);
}

/// <summary>A line of the contents.</summary>
internal sealed class Chapter
{
    public string Title = "";
    public int Level = 1;
    public Place Place;
}

/// <summary>Where a link leads: to a place in the book, or to an address. Some lead nowhere.</summary>
internal sealed class LinkTarget
{
    public Place? Place;
    public string Address = "";
}

/// <summary>A book as the program for archives gives it. Nothing here knows about windows.</summary>
internal sealed class Book
{
    public string Title = "", Authors = "", Language = "", Publisher = "", Year = "";

    /// <summary>Sold in a way that only the program of the shop opens.</summary>
    public bool IsLocked;

    /// <summary>Every page was made for one look, which does not come out here.</summary>
    public bool IsFixed;
    public byte[]? Cover;
    public readonly List<Block> Blocks = new();
    public List<Chapter> Chapters = new();

    /// <summary>By their numbers, from 1.</summary>
    public readonly List<LinkTarget> Links = new();

    /// <summary>The sizes of pictures, by their numbers.</summary>
    public readonly Dictionary<int, (int Width, int Height)> Pictures = new();

    /// <summary>A book without contents gets them from its headings.</summary>
    public void Complete()
    {
        if (Chapters.Count == 0)
            for (int n = 0; n < Blocks.Count; n++)
                if (Blocks[n] is { Kind: BlockKind.Heading, Level: <= 3 } block && block.Text.Trim(Block.Object, ' ', '\n').Length > 0)
                    Chapters.Add(new Chapter { Title = block.Text.Replace('\n', ' '), Level = block.Level, Place = new Place(n, 0) });
        Chapters = Chapters.OrderBy(c => c.Place).ToList();
    }
}
