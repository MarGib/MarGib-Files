using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Books;

/// <summary>
/// Where the reader has stopped in each book, and the bookmarks. A book is known by what is in it, so its place stays when
/// the file gets another name or another folder.
/// </summary>
internal static class BookPlaces
{
    private const string FileName = "books.ini";
    private const int MostBooks = 500;

    internal sealed class Kept
    {
        public Place? Place;
        public List<Place> Marks = new();
        public bool IsEmpty => Place == null && Marks.Count == 0;
    }

    /// <summary>From the names in the book and the size of its file, without telling what they are.</summary>
    public static string KeyOf(Book book, long size)
    {
        using var sha = SHA256.Create();
        string all = string.Join("\0", book.Title, book.Authors, book.Language, book.Publisher, book.Year, size.ToString(CultureInfo.InvariantCulture));
        return string.Concat(sha.ComputeHash(Encoding.UTF8.GetBytes(all)).Take(12).Select(b => b.ToString("X2")));
    }

    private static string Write(Place place) => $"{place.Block}:{place.Offset}";

    private static Place? Read(string text) => text.Split(':') is { Length: 2 } parts && int.TryParse(parts[0], out int block) && int.TryParse(parts[1], out int offset) && block >= 0 && offset >= 0 ? new Place(block, offset) : null;

    public static Kept Get(string key)
    {
        if (OwnFiles.Read(FileName).FirstOrDefault(l => l.StartsWith(key + "=", StringComparison.Ordinal)) is not { } line) return new Kept();
        var parts = line.Substring(key.Length + 1).Split(';').Select(Read).ToList();
        return new Kept { Place = parts[0], Marks = parts.Skip(1).OfType<Place>().ToList() };
    }

    /// <summary>The book goes to the top of the list. One without a place and marks leaves it.</summary>
    public static void Set(string key, Kept kept)
    {
        var lines = OwnFiles.Read(FileName).ToList();
        int removed = lines.RemoveAll(l => l.StartsWith(key + "=", StringComparison.Ordinal));
        if (!kept.IsEmpty) lines.Insert(0, $"{key}={string.Join(";", new[] { kept.Place is { } place ? Write(place) : "" }.Concat(kept.Marks.Select(Write)))}");
        else if (removed == 0) return;
        OwnFiles.Write(FileName, lines.Take(MostBooks));
    }

    public static bool HasAny => OwnFiles.Read(FileName).Length > 0;

    /// <summary>Forgets all books.</summary>
    public static void Clear() => OwnFiles.Write(FileName, Array.Empty<string>());
}
