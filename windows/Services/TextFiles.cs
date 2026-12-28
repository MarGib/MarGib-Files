using System;
using System.IO;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>Reads text in the encoding it was written in, and writes it back in the same one.</summary>
public static class TextFiles
{
    private static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false);
    private static readonly UTF8Encoding Utf8WithMark = new(encoderShouldEmitUTF8Identifier: true);
    private static readonly UTF8Encoding StrictUtf8 = new(false, throwOnInvalidBytes: true);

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
        catch (DecoderFallbackException) { return (Encoding.Default.GetString(bytes, 0, count), Encoding.Default); }
    }

    /// <summary>
    /// Saves next to the file first and swaps the two at the end, so a full disk or a power cut
    /// leaves the old text. A text that does not fit the old encoding is saved as UTF-8.
    /// </summary>
    public static Encoding Save(string path, string text, Encoding encoding)
    {
        if (encoding.CodePage != Encoding.UTF8.CodePage && encoding.GetString(encoding.GetBytes(text)) != text) encoding = Utf8;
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
        return encoding;
    }

    public static string NameOf(Encoding encoding) => encoding.CodePage == Encoding.UTF8.CodePage ? "UTF-8" : encoding.CodePage is 1200 or 1201 ? "UTF-16" : $"Windows-{encoding.CodePage}";
}
