using System;
using System.Globalization;
using System.IO;
using System.Text;

namespace MarGibFiles.Phone;

/// <summary>When a photo was taken or a film recorded, as the file itself says.</summary>
public static class MediaDate
{
    public static DateTime? Read(Stream file, string name)
    {
        try
        {
            var date = PhoneMedia.KindOf(name) switch { MediaKind.Photo => OfPhoto(file), MediaKind.Video => OfFilm(file), _ => null };
            return date is { } d && PhoneMedia.IsPossible(d) ? d : null;
        }
        catch (Exception ex) when (ex is IOException or ArgumentException or OverflowException or IndexOutOfRangeException) { return null; }
    }

    private static byte[] Part(Stream file, long from, int length)
    {
        if (from < 0 || from >= file.Length) return Array.Empty<byte>();
        file.Position = from;
        var bytes = new byte[Math.Min(length, file.Length - from)];
        int at = 0;
        for (int n; at < bytes.Length && (n = file.Read(bytes, at, bytes.Length - at)) > 0;) at += n;
        return bytes;
    }

    // ── Photos: EXIF ──

    private static DateTime? OfPhoto(Stream file)
    {
        var b = Part(file, 0, 1 << 20);
        if (b.Length < 16) return null;
        if (b[0] == 0xFF && b[1] == 0xD8)
        {
            for (int at = 2; at + 10 < b.Length && b[at] == 0xFF && b[at + 1] != 0xDA;)
            {
                int length = b[at + 2] << 8 | b[at + 3];
                if (b[at + 1] == 0xE1 && Encoding.ASCII.GetString(b, at + 4, 4) == "Exif") return OfTiff(b, at + 10);
                at += 2 + length;
            }
            return null;
        }
        if (IsTiff(b, 0)) return OfTiff(b, 0);
        // HEIC, AVIF and WebP keep the same data in a part of their own
        for (int i = 0; i + 14 < b.Length; i++)
            if (b[i] == 'E' && ((b[i + 1] == 'x' && b[i + 2] == 'i' && b[i + 3] == 'f') || (b[i + 1] == 'X' && b[i + 2] == 'I' && b[i + 3] == 'F')))
                for (int at = i + 4; at <= i + 10 && at + 8 < b.Length; at++)
                    if (IsTiff(b, at) && OfTiff(b, at) is { } date) return date;
        return null;
    }

    private static bool IsTiff(byte[] b, int at) => b[at] == 'I' && b[at + 1] == 'I' && b[at + 2] is 42 or 0x55 && b[at + 3] == 0 || b[at] == 'M' && b[at + 1] == 'M' && b[at + 2] == 0 && b[at + 3] == 42;

    private static DateTime? OfTiff(byte[] b, int start)
    {
        bool isLittle = b[start] == 'I';
        int Two(int at) => isLittle ? b[at] | b[at + 1] << 8 : b[at] << 8 | b[at + 1];
        int Four(int at) => isLittle ? Two(at) | Two(at + 2) << 16 : Two(at) << 16 | Two(at + 2);
        int Find(int folder, int tag)
        {
            if (folder <= 0 || start + folder + 2 > b.Length) return -1;
            int count = Two(start + folder);
            for (int i = 0; i < count; i++)
            {
                int at = start + folder + 2 + 12 * i;
                if (at + 12 > b.Length) return -1;
                if (Two(at) == tag) return at + 8;
            }
            return -1;
        }
        int first = Four(start + 4), exif = Find(first, 0x8769);
        int text = exif < 0 ? -1 : Find(Four(exif), 0x9003);
        if (text < 0) return null;
        int place = start + Four(text);
        return place > 0 && place + 19 <= b.Length && DateTime.TryParseExact(Encoding.ASCII.GetString(b, place, 19), "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var date) ? date : null;
    }

    // ── Films: QuickTime and MP4 ──

    private static DateTime? OfFilm(Stream file)
    {
        long at = 0;
        for (int i = 0; i < 1000 && at + 16 <= file.Length; i++)
        {
            var head = Part(file, at, 16);
            long size = Big(head, 0, 4);
            if (size == 1) size = Big(head, 8, 8);
            else if (size == 0) size = file.Length - at;
            if (size < 8) return null;
            if (Encoding.ASCII.GetString(head, 4, 4) == "moov") return OfMovie(Part(file, at, (int)Math.Min(size, 4 << 20)));
            at += size;
        }
        return null;
    }

    private static long Big(byte[] b, int at, int length)
    {
        long n = 0;
        for (int i = 0; i < length; i++) n = n << 8 | b[at + i];
        return n;
    }

    private static DateTime? OfMovie(byte[] b)
    {
        for (int i = 4; i + 32 < b.Length; i++)
        {
            if (b[i] != 'm' || b[i + 1] != 'v' || b[i + 2] != 'h' || b[i + 3] != 'd') continue;
            long seconds = b[i + 4] == 1 ? Big(b, i + 8, 8) : Big(b, i + 8, 4);
            // The time is that of Greenwich, counted from 1904
            return seconds <= 0 || seconds > 1L << 33 ? null : new DateTime(1904, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(seconds).ToLocalTime();
        }
        return null;
    }
}
