using System.Globalization;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Names in archives of older programs.</summary>
internal static class ZipChecks
{
    /// <summary>The names as somebody with this language reads them, when another program has written them in its own way.</summary>
    private static string Read(string culture, Encoding written, params string[] names)
    {
        var raw = names.Select(written.GetBytes).ToList();
        var page = ZipNames.Choose(raw, CultureInfo.GetCultureInfo(culture));
        return string.Join(" ", raw.Select(page.GetString));
    }

    public static void NamesOfOlderArchives()
    {
        const string all = "zażółć/gęślą jaźń.txt ZAŻÓŁĆ.txt łąka.txt a.txt";
        var names = new[] { "zażółć/gęślą jaźń.txt", "ZAŻÓŁĆ.txt", "łąka.txt", "a.txt" };
        foreach (var encoding in new[] { Encoding.GetEncoding(852), Encoding.GetEncoding(1250), new UTF8Encoding(false) })
            Check.Same(all, Read("pl-PL", encoding, names), encoding.WebName);
        foreach (string word in new[] { "mąka", "ćma", "Łódź", "róża", "ŚWIĘTA", "zdjęcia" })
            foreach (int page in new[] { 852, 1250 }) Check.Same(word, Read("pl-PL", Encoding.GetEncoding(page), word), page.ToString());
        Check.Same("Příliš žluťoučký kůň", Read("cs-CZ", Encoding.GetEncoding(852), "Příliš žluťoučký kůň"));
        Check.Same("Größe", Read("de-DE", Encoding.GetEncoding(850), "Größe"));
        Check.Same("Größe", Read("de-DE", Encoding.GetEncoding(1252), "Größe"));
        Check.Same("Фото їжака", Read("uk-UA", Encoding.GetEncoding(1251), "Фото їжака"));
        Check.Same("写真 日本", Read("ja-JP", Encoding.GetEncoding(932), "写真 日本"));
        Check.Same("a.txt", Read("pl-PL", Encoding.ASCII, "a.txt"));
    }
}
