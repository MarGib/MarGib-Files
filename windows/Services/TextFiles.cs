using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>Reads text in the encoding it was written in, and writes it back in the same one.</summary>
public static class TextFiles
{
    public static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false);
    private static readonly UTF8Encoding Utf8WithMark = new(encoderShouldEmitUTF8Identifier: true);
    private static readonly UTF8Encoding StrictUtf8 = new(false, throwOnInvalidBytes: true);

    /// <summary>Encodings that a text can be changed to.</summary>
    public static IReadOnlyList<Encoding> Choices { get; } = new[] { Utf8, Utf8WithMark, Encoding.Unicode, Encoding.GetEncoding(1250), Encoding.GetEncoding(28592) };

    /// <summary>Unicode when the bytes say so, otherwise the code page of this Windows.</summary>
    public static (string Text, Encoding Encoding) Decode(byte[] bytes, int count, bool isCut = false)
    {
        if (count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return (Encoding.Unicode.GetString(bytes, 2, (count - 2) & ~1), Encoding.Unicode);
        if (count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return (Encoding.BigEndianUnicode.GetString(bytes, 2, (count - 2) & ~1), Encoding.BigEndianUnicode);
        bool mark = count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
        int start = mark ? 3 : 0, end = count;
        if (isCut)
        {
            // The end may fall in the middle of a character
            int back = 1;
            while (back <= 3 && end - back > start && (bytes[end - back] & 0xC0) == 0x80) back++;
            if (end - back >= start && (bytes[end - back] & 0xC0) == 0xC0) end -= back;
        }
        try { return (StrictUtf8.GetString(bytes, start, end - start), mark ? Utf8WithMark : Utf8); }
        catch (DecoderFallbackException)
        {
            var old = Encoding.Default.CodePage == 1250 && IsLatin2(bytes, count) ? Encoding.GetEncoding(28592) : Encoding.Default;
            return (old.GetString(bytes, 0, count), old);
        }
    }

    /// <summary>
    /// Both old encodings of Polish and Czech have the same letters except for ą, ś, ź, š, ť, ž. In ISO-8859-2 they are
    /// where Windows-1250 has signs such as ± and ¶, and the places 80 to 9F stay empty.
    /// </summary>
    private static bool IsLatin2(byte[] bytes, int count)
    {
        int iso = 0;
        for (int i = 0; i < count; i++)
        {
            byte b = bytes[i];
            if (b is (>= 0x80 and <= 0x9F) or 0xB9 or 0xA5) return false;
            if (b is 0xB1 or 0xB6 or 0xBC or 0xA1 or 0xA6 or 0xAC or 0xBB or 0xAB) iso++;
        }
        return iso > 0;
    }

    /// <summary>The first character that an encoding does not have, or -1. Half of a surrogate pair does not count as one.</summary>
    public static int FirstLost(string text, Encoding encoding)
    {
        if (encoding.CodePage is 65001 or 1200 or 1201) return -1;
        var strict = Encoding.GetEncoding(encoding.CodePage, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback);
        try { strict.GetByteCount(text); return -1; }
        catch (EncoderFallbackException ex) { return Math.Max(0, ex.Index); }
    }

    /// <summary>
    /// Saves next to the file first and swaps the two at the end, so a full disk or a power cut
    /// leaves the old text. Rights and dates of creation stay with the file.
    /// </summary>
    public static void Save(string path, string text, Encoding encoding)
    {
        string fresh = path + ".saving";
        try
        {
            File.WriteAllText(fresh, text, encoding);
            if (File.Exists(path)) File.Replace(fresh, path, null, ignoreMetadataErrors: true);
            else File.Move(fresh, path);
        }
        finally
        {
            if (File.Exists(fresh)) File.Delete(fresh);
        }
    }

    public static string NameOf(Encoding encoding) => encoding.CodePage switch
    {
        65001 => encoding.GetPreamble().Any() ? "UTF-8 BOM" : "UTF-8",
        1200 => "UTF-16",
        1201 => "UTF-16 BE",
        28592 => "ISO-8859-2",
        _ => $"Windows-{encoding.CodePage}"
    };
}
