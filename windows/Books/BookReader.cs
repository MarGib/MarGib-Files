using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using MarGibFiles.Archives;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Books;

/// <summary>Its message is a sentence for the user.</summary>
internal sealed class BookException : Exception
{
    public BookException(string message) : base(message) { }
}

/// <summary>
/// Reads books: EPUB, MOBI and AZW3. The same small program does it as for archives; what it sends is described in
/// shared/archives/README.md, "Reading a book".
/// </summary>
internal static class BookReader
{
    /// <summary>A page that holds a part of a block may need all of it, so a block of a megabyte becomes several.</summary>
    private const int Longest = 24_000;

    private static BookException Damaged => new(T("This book is damaged and cannot be read."));

    /// <summary>The numbers and words of a message, one after another.</summary>
    private struct Fields
    {
        private readonly byte[] _body;
        private readonly int _size;
        private int _at;
        public Fields(ArchiveReader reader) => (_body, _size, _at) = (reader.Body, reader.Size, 0);

        public readonly bool IsOver => _at >= _size;

        public int Skip(int count)
        {
            if (count < 0 || count > _size - _at) throw Damaged;
            return (_at += count) - count;
        }

        public byte Byte() => _body[Skip(1)];
        public int Number() => BitConverter.ToInt32(_body, Skip(4));
        public string Letters(int count) => Encoding.UTF8.GetString(_body, Skip(count), count);

        /// <summary>Until a zero.</summary>
        public string Words()
        {
            int end = Array.IndexOf(_body, (byte)0, _at, _size - _at);
            string words = Encoding.UTF8.GetString(_body, _at, (end < 0 ? _size : end) - _at).Trim();
            _at = end < 0 ? _size : end + 1;
            return words;
        }

        public byte[] Rest()
        {
            var rest = new byte[_size - _at];
            Buffer.BlockCopy(_body, _at, rest, 0, rest.Length);
            return rest;
        }
    }

    /// <summary>Name, authors and cover. Few milliseconds also for a large book.</summary>
    public static Book Cover(string path, CancellationToken cancel) => Read("cover", path, cancel);

    /// <summary>The whole book but its pictures.</summary>
    public static Book Read(string path, CancellationToken cancel) => Read("book", path, cancel);

    private static Book Read(string command, string path, CancellationToken cancel)
    {
        var book = new Book();
        var cover = new List<byte[]>();
        // Blocks that were cut shift the numbers of all that come after them
        var firsts = new List<int>();
        Place? PlaceOf(int block) => block >= 0 && block < firsts.Count ? new Place(firsts[block], 0) : null;
        try
        {
            using var reader = new ArchiveReader(command, new[] { path }, null, null, cancel);
            while (reader.Next() is not 'Q')
            {
                var body = new Fields(reader);
                switch (reader.Kind)
                {
                    case 'I':
                        body.Byte();
                        byte about = body.Byte();
                        (book.IsLocked, book.IsFixed) = ((about & 1) != 0, (about & 2) != 0);
                        body.Number();
                        (book.Title, book.Authors, book.Language, book.Publisher, book.Year) = (body.Words(), body.Words(), body.Words(), body.Words(), body.Words());
                        break;
                    case 'M': book.Pictures[body.Number()] = (body.Number(), body.Number()); break;
                    case 'D': cover.Add(body.Rest()); break;
                    case 'Z':
                        body.Number();
                        if (cover.Count > 0 && !body.IsOver && body.Byte() == 0) book.Cover = Join(cover);
                        cover.Clear();
                        break;
                    case 'B':
                        firsts.Add(book.Blocks.Count);
                        AddBlock(book.Blocks, body);
                        break;
                    case 'H':
                        var (at, level) = (PlaceOf(body.Number()), body.Byte());
                        if (at is { } place) book.Chapters.Add(new Chapter { Title = body.Words(), Level = Math.Max((byte)1, level), Place = place });
                        break;
                    case 'L':
                        var (number, target) = (body.Number(), PlaceOf(body.Number()));
                        body.Byte();
                        if (number == book.Links.Count + 1) book.Links.Add(new LinkTarget { Place = target, Address = body.Words() });
                        break;
                    case 'X':
                        byte trouble = body.Byte();
                        if (trouble == 3) { book.IsLocked = true; return book; }
                        throw trouble is 1 or 5 ? new BookException(T("There is no preview for this kind of file.")) : Damaged;
                }
            }
        }
        catch (ArchiveException ex) when (ex.Trouble == ArchiveTrouble.Damaged) { throw Damaged; }
        book.Complete();
        return book;
    }

    private static byte[] Join(List<byte[]> parts)
    {
        if (parts.Count == 1) return parts[0];
        var all = new byte[parts.Sum(p => p.Length)];
        int at = 0;
        foreach (var part in parts)
        {
            Buffer.BlockCopy(part, 0, all, at, part.Length);
            at += part.Length;
        }
        return all;
    }

    private static void AddBlock(List<Block> blocks, Fields body)
    {
        body.Number();
        int value = body.Number();
        var (kind, level, align, facts) = (body.Byte(), body.Byte(), body.Byte(), body.Byte());
        var block = new Block
        {
            Kind = kind <= (byte)BlockKind.Rule ? (BlockKind)kind : BlockKind.Paragraph, Level = Math.Max((byte)1, level),
            Align = align <= (byte)BlockAlign.Right ? (BlockAlign)align : BlockAlign.Own, Facts = (BlockFacts)facts & ~BlockFacts.GoesOn
        };
        if (block.Kind == BlockKind.Heading) block.Level = Math.Min((byte)6, block.Level);
        else if (block.Kind == BlockKind.Item) block.Number = value;
        else if (block.Kind == BlockKind.Cell) (block.Columns, block.Rows) = (Math.Max((ushort)1, (ushort)value), Math.Max((ushort)1, (ushort)(value >> 16)));
        var text = new StringBuilder();
        var runs = new List<Run>();
        while (!body.IsOver)
        {
            var (look, link, size) = ((LetterLook)body.Byte(), body.Number(), body.Number());
            if ((look & LetterLook.Picture) != 0)
            {
                if (size < 4) throw Damaged;
                runs.Add(new Run(text.Length, LetterLook.Picture, body.Number()));
                body.Skip(size - 4);
                text.Append(Block.Object);
            }
            else
            {
                runs.Add(new Run(text.Length, look, link));
                text.Append(body.Letters(size));
            }
        }
        (block.Text, block.Runs) = (text.ToString(), runs.ToArray());
        while (block.Text.Length > Longest && block.Kind != BlockKind.Cell)
        {
            var rest = Cut(block);
            blocks.Add(block);
            block = rest;
        }
        blocks.Add(block);
    }

    /// <summary>Cuts a block after a space and returns what follows.</summary>
    private static Block Cut(Block block)
    {
        int at = block.Text.LastIndexOf(block.Kind == BlockKind.Code ? '\n' : ' ', Longest - 1) + 1;
        if (at == 0) at = char.IsLowSurrogate(block.Text[Longest]) ? Longest - 1 : Longest;
        int last = block.RunAt(at);
        var runs = block.Runs.Skip(last + 1).Select(r => new Run(r.Start - at, r.Look, r.Number)).ToList();
        if (last >= 0) runs.Insert(0, new Run(0, block.Runs[last].Look, block.Runs[last].Number));
        var rest = new Block { Kind = block.Kind, Level = block.Level, Align = block.Align, Facts = BlockFacts.GoesOn, Text = block.Text.Substring(at), Runs = runs.ToArray() };
        (block.Text, block.Runs) = (block.Text.Substring(0, at), block.Runs.Where(r => r.Start < at).ToArray());
        return rest;
    }

    /// <summary>The content of some pictures, by their numbers.</summary>
    public static Dictionary<int, byte[]> Pictures(string path, IEnumerable<int> numbers, CancellationToken cancel)
    {
        var found = new Dictionary<int, byte[]>();
        var picture = new List<byte[]>();
        using var reader = new ArchiveReader("book", new[] { path }, null, numbers, cancel);
        while (reader.Next() is not ('Q' or 'X'))
        {
            var body = new Fields(reader);
            if (reader.Kind == 'D') picture.Add(body.Rest());
            if (reader.Kind != 'Z') continue;
            int number = body.Number();
            if (body.Byte() == 0 && picture.Count > 0) found[number] = Join(picture);
            picture.Clear();
        }
        return found;
    }
}
