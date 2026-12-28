using System.Globalization;
using System.IO.Compression;
using System.Text;
using MarGibFiles.Services;

namespace MarGibFiles.Tests;

/// <summary>Names in archives of older programs.</summary>
internal static class ZipChecks
{
    private static string Read(string culture, Encoding? written, params string[] names)
    {
        string path = Path.GetTempFileName();
        var before = CultureInfo.CurrentCulture;
        try
        {
            File.Delete(path);
            using (var zip = written == null ? ZipFile.Open(path, ZipArchiveMode.Create) : ZipFile.Open(path, ZipArchiveMode.Create, written))
                foreach (string name in names) using (var to = zip.CreateEntry(name).Open()) to.WriteByte(1);
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo(culture);
            using var read = ZipNames.OpenRead(path);
            return string.Join(" ", read.Entries.Select(e => e.FullName));
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
            File.Delete(path);
        }
    }

    public static void NamesOfOlderArchives()
    {
        const string all = "zażółć/gęślą jaźń.txt ZAŻÓŁĆ.txt łąka.txt a.txt";
        var names = new[] { "zażółć/gęślą jaźń.txt", "ZAŻÓŁĆ.txt", "łąka.txt", "a.txt" };
        foreach (var encoding in new Encoding?[] { null, Encoding.GetEncoding(852), Encoding.GetEncoding(1250), new UTF8Encoding(false) })
            Check.Same(all, Read("pl-PL", encoding, names), encoding?.WebName ?? "with the sign of UTF-8");
        foreach (string word in new[] { "mąka", "ćma", "Łódź", "róża", "ŚWIĘTA", "zdjęcia" })
            foreach (int page in new[] { 852, 1250 }) Check.Same(word, Read("pl-PL", Encoding.GetEncoding(page), word), page.ToString());
        Check.Same("Příliš žluťoučký kůň", Read("cs-CZ", Encoding.GetEncoding(852), "Příliš žluťoučký kůň"));
        Check.Same("Größe", Read("de-DE", Encoding.GetEncoding(850), "Größe"));
        Check.Same("Größe", Read("de-DE", Encoding.GetEncoding(1252), "Größe"));
        Check.Same("Фото їжака", Read("uk-UA", Encoding.GetEncoding(1251), "Фото їжака"));
        Check.Same("写真 日本", Read("ja-JP", Encoding.GetEncoding(932), "写真 日本"));
        Check.Same("a.txt", Read("pl-PL", null, "a.txt"));
    }

    public static void WhatIsNotAnArchive()
    {
        string path = Path.GetTempFileName();
        try
        {
            foreach (var bytes in new[] { new byte[0], new byte[10], Encoding.ASCII.GetBytes("PK\u0005\u0006" + new string('\u007F', 60)) })
            {
                File.WriteAllBytes(path, bytes);
                Check.Throws<InvalidDataException>(() => ZipNames.OpenRead(path).Dispose());
            }
        }
        finally { File.Delete(path); }
    }
}
