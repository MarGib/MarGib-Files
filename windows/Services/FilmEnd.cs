using System;
using System.IO;
using System.Linq;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>
/// Tells whether a film is whole. A copy that has not ended, or was stopped, ends too early, or its place on the disk was taken
/// and not filled. Only MP4 and MOV say where they end: they are made of parts, and each begins with its length and its name.
/// </summary>
internal static class FilmEnd
{
    /// <returns>False also for other kinds of films, about which nothing is known.</returns>
    public static bool IsCut(Stream file)
    {
        if (Read(file, 0, 4096).All(b => b == 0)) return true;
        bool hasHeader = false;
        long at = 0;
        for (int i = 0; i < 100_000 && at + 8 <= file.Length; i++)
        {
            var head = Read(file, at, 16);
            string name = Encoding.ASCII.GetString(head, 4, 4);
            if (i == 0 && name is not ("ftyp" or "moov" or "mdat" or "wide" or "free" or "skip")) return false;
            long size = Number(head, 0, 4);
            if (size == 1 && head.Length == 16) size = Number(head, 8, 8);
            else if (size == 0 && name != "\0\0\0\0") size = file.Length - at; // the last part may leave its length out
            if (size < 8) break;
            if (size > file.Length - at) return true;
            hasHeader |= name == "moov";
            at += size;
        }
        return !hasHeader; // without this part no program can show the film
    }

    private static byte[] Read(Stream file, long from, int length)
    {
        file.Position = from;
        var bytes = new byte[Math.Max(0, Math.Min(length, file.Length - from))];
        for (int n, at = 0; at < bytes.Length && (n = file.Read(bytes, at, bytes.Length - at)) > 0;) at += n;
        return bytes;
    }

    private static long Number(byte[] b, int at, int length)
    {
        long n = 0;
        for (int i = 0; i < length; i++) n = n << 8 | b[at + i];
        return n;
    }
}
