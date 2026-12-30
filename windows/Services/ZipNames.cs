using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>
/// Names in older ZIP archives, which do not say in which encoding they were written. All of them in one archive have the
/// same one, so it is chosen once: the one that gives the most letters of the language of this computer.
/// </summary>
public static class ZipNames
{
    private static readonly Dictionary<string, string> Letters = new()
    {
        ["pl"] = "ąćęłńóśźż", ["cs"] = "áčďéěíňóřšťúůýž", ["sk"] = "áäčďéíĺľňóôŕšťúýž", ["de"] = "äöüß", ["fr"] = "àâæçéèêëîïôœùûüÿ", ["es"] = "áéíñóúü", ["it"] = "àèéìíîòóùú", ["pt"] = "àáâãçéêíóôõúü",
        ["nl"] = "áéëïóöü", ["hu"] = "áéíóöőúüű", ["uk"] = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя", ["ru"] = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    };

    internal static Encoding Choose(IReadOnlyList<byte[]> names, CultureInfo culture)
    {
        var utf8 = new UTF8Encoding(false, true);
        if (names.All(n => IsWhole(utf8, n))) return utf8;
        string own = Letters.TryGetValue(culture.TwoLetterISOLanguageName, out string? letters) ? letters : "";
        // Older programs of Windows used the code page of the command line
        var pages = new[] { culture.TextInfo.OEMCodePage, culture.TextInfo.ANSICodePage, 437 }.Where(p => p is > 1 and not 65001).Distinct().Select(Encoding.GetEncoding).ToList();
        return pages.OrderByDescending(p => names.Sum(n => Value(p.GetString(n), own))).First();
    }

    internal static bool IsWhole(Encoding strict, byte[] bytes)
    {
        try { strict.GetCharCount(bytes); return true; }
        catch (DecoderFallbackException) { return false; }
    }

    private static int Value(string name, string own)
    {
        int value = 0;
        for (int i = 0; i < name.Length; i++)
        {
            char c = name[i];
            if (c < 0x80) continue;
            if (own.IndexOf(char.ToLowerInvariant(c)) >= 0) value += 3;
            else if (char.IsLetter(c)) value++;
            else value -= 2; // frames, signs of money and the like
            // In the middle of a word a large letter is hardly meant
            if (char.IsUpper(c) && i > 0 && char.IsLower(name[i - 1])) value -= 3;
        }
        return value;
    }
}
