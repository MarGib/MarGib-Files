using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>
/// The copy of a photo without what nobody has to know. Only what is listed here goes into it, everything else stays
/// behind, and the picture itself is not touched:
///   JPEG: picture data, color profile, orientation, date taken
///   PNG and WebP: picture data, color, transparency, animation
/// </summary>
internal static class CleanCopy
{
    private const int Orientation = 0x0112, More = 0x8769, Taken = 0x9003, TimeZone = 0x9011, Position = 0x8825;
    private static readonly byte[] Exif = Encoding.ASCII.GetBytes("Exif\0\0");

    /// <summary>Null when the file cannot be read safely. Then it must not be sent.</summary>
    public static byte[]? Of(byte[] bytes)
    {
        try { return IsJpeg(bytes) ? Jpeg(bytes) : IsPng(bytes) ? Png(bytes) : IsWebp(bytes) ? Webp(bytes) : null; }
        catch (Exception ex) when (ex is ArgumentException or IndexOutOfRangeException or OverflowException) { return null; }
    }

    public static bool IsJpeg(byte[] b) => Has(b, 0, "\xFF\xD8\xFF");
    public static bool IsPng(byte[] b) => Has(b, 0, "\x89PNG\r\n\x1A\n");
    public static bool IsGif(byte[] b) => Has(b, 0, "GIF8");
    private static bool IsWebp(byte[] b) => Has(b, 0, "RIFF") && Has(b, 8, "WEBP");

    /// <summary>A picture that moves cannot be made smaller here.</summary>
    public static bool IsMoving(byte[] b) =>
        IsGif(b) || IsPng(b) && Chunks(b).Any(c => c.Name == "acTL") || IsWebp(b) && Has(b, 12, "VP8X") && b.Length > 20 && (b[20] & 2) != 0;

    private static bool Has(byte[] b, int at, string text)
    {
        if (at < 0 || at + text.Length > b.Length) return false;
        for (int i = 0; i < text.Length; i++) if (b[at + i] != text[i]) return false;
        return true;
    }

    private static long Big(byte[] b, int at, int size)
    {
        long n = 0;
        for (int i = 0; i < size; i++) n = n << 8 | b[at + i];
        return n;
    }

    private static byte[] Cut(byte[] b, int from, int to)
    {
        var part = new byte[to - from];
        Buffer.BlockCopy(b, from, part, 0, part.Length);
        return part;
    }

    // ── The table in which cameras write their data ──

    private sealed class Tiff
    {
        public readonly byte[] Bytes;
        private readonly bool _isBigFirst;

        public Tiff(byte[] bytes) => (Bytes, _isBigFirst) = (bytes, Has(bytes, 0, "MM"));
        public static Tiff? Of(byte[] b) => Has(b, 0, "II*\0") || Has(b, 0, "MM\0*") ? new Tiff(b) : null;

        /// <summary>-1 where there is nothing.</summary>
        public long Number(long at, int size)
        {
            if (at < 0 || at + size > Bytes.Length) return -1;
            long n = 0;
            for (int i = 0; i < size; i++) n |= (long)Bytes[at + i] << 8 * (_isBigFirst ? size - 1 - i : i);
            return n;
        }

        public IEnumerable<(int Id, long At)> Entries(long table)
        {
            long count = Number(table, 2);
            for (long i = 0; i < count; i++)
            {
                long at = table + 2 + 12 * i;
                if (Number(at + 11, 1) < 0) yield break;
                yield return ((int)Number(at, 2), at);
            }
        }

        public long First => Number(4, 4);
        public void Put(long at, ushort value) => (Bytes[at], Bytes[at + 1]) = _isBigFirst ? ((byte)(value >> 8), (byte)value) : ((byte)value, (byte)(value >> 8));
    }

    /// <summary>The two texts and the orientation that may stay. Anything odd counts as missing.</summary>
    private sealed class Kept
    {
        public readonly int Turned;
        private readonly byte[]? _taken, _zone;

        public Kept(byte[] data, bool withTurn = true)
        {
            if (Tiff.Of(data) is not { } tiff) return;
            foreach (var (id, at) in tiff.Entries(tiff.First))
            {
                long kind = tiff.Number(at + 2, 2);
                if (id == Orientation && kind == 3 && withTurn) Turned = tiff.Number(at + 8, 2) is >= 2 and <= 8 and var v ? (int)v : 0;
                if (id != More || kind != 4) continue;
                foreach (var (inner, place) in tiff.Entries(tiff.Number(at + 8, 4)))
                {
                    if (inner == Taken) _taken = Text(tiff, place, 20);
                    if (inner == TimeZone) _zone = Text(tiff, place, 7);
                }
            }
        }

        private static byte[]? Text(Tiff tiff, long entry, int size)
        {
            long at = tiff.Number(entry + 8, 4);
            if (tiff.Number(entry + 2, 2) != 2 || tiff.Number(entry + 4, 4) != size || at < 0 || at + size > tiff.Bytes.Length) return null;
            var text = Cut(tiff.Bytes, (int)at, (int)at + size);
            return text.All(c => "0123456789: +-\0".IndexOf((char)c) >= 0) ? text : null;
        }

        /// <summary>A new, small table with nothing but these fields.</summary>
        public byte[] Table()
        {
            var texts = new List<(int Id, byte[] Text)>();
            if (_taken != null) texts.Add((Taken, _taken));
            if (_zone != null) texts.Add((TimeZone, _zone));
            int count = (Turned > 0 ? 1 : 0) + (texts.Count > 0 ? 1 : 0);
            if (count == 0) return Array.Empty<byte>();

            var made = new MemoryStream();
            void Put(long n, int size) { for (int i = size - 1; i >= 0; i--) made.WriteByte((byte)(n >> 8 * i)); }
            void Entry(int id, int kind, int length, long value) { Put(id, 2); Put(kind, 2); Put(length, 4); Put(value, 4); }
            made.Write(Encoding.ASCII.GetBytes("MM\0*"), 0, 4);
            Put(8, 4);
            Put(count, 2);
            int second = 8 + 2 + 12 * count + 4, data = second + 2 + 12 * texts.Count + 4;
            if (Turned > 0) Entry(Orientation, 3, 1, (long)Turned << 16);
            if (texts.Count > 0) Entry(More, 4, 1, second);
            Put(0, 4);
            if (texts.Count == 0) return made.ToArray();
            Put(texts.Count, 2);
            foreach (var (id, text) in texts) { Entry(id, 2, text.Length, data); data += text.Length + text.Length % 2; }
            Put(0, 4);
            foreach (var (_, text) in texts) { made.Write(text, 0, text.Length); if (text.Length % 2 > 0) made.WriteByte(0); }
            return made.ToArray();
        }
    }

    /// <summary>What the camera wrote, wherever it lies in the file. Null when there is nothing.</summary>
    public static byte[]? DataOf(byte[] b)
    {
        if (IsJpeg(b))
        {
            var part = Segments(b)?.FirstOrDefault(s => s.Mark == 0xE1 && Has(b, s.From + 4, "Exif\0\0"));
            return part is { To: > 0 } p ? Cut(b, p.From + 10, p.To) : null;
        }
        if (IsPng(b)) return Chunks(b).FirstOrDefault(c => c.Name == "eXIf") is { To: > 0 } c ? Cut(b, c.From + 8, c.To - 4) : null;
        if (Tiff.Of(b) != null) return b;
        // HEIC, AVIF and WebP: the same words stand before it
        for (int at = Array.IndexOf(b, (byte)'E'); at >= 0 && at + 10 < b.Length; at = Array.IndexOf(b, (byte)'E', at + 1))
            if (Has(b, at, "Exif\0\0II*\0") || Has(b, at, "Exif\0\0MM\0*")) return Cut(b, at + 6, Math.Min(b.Length, at + 6 + 65_000));
        return null;
    }

    /// <summary>Whether a place on the earth is written in what <see cref="DataOf"/> has found.</summary>
    public static bool HasPlace(byte[]? data) =>
        data != null && Tiff.Of(data) is { } tiff && tiff.Entries(tiff.First).Any(e => e.Id == Position && tiff.Entries(tiff.Number(e.At + 8, 4)).Any(p => p.Id is 2 or 4));

    // ── JPEG ──

    /// <summary>The segments up to the end mark. Behind that, phones add films, second pictures and their own data. Mark 0 is the picture itself.</summary>
    private static List<(byte Mark, int From, int To)>? Segments(byte[] b)
    {
        var list = new List<(byte, int, int)>();
        for (int at = 2; ;)
        {
            while (at + 1 < b.Length && b[at] == 0xFF && b[at + 1] == 0xFF) at++;
            if (at + 4 > b.Length || b[at] != 0xFF) return null;
            byte mark = b[at + 1];
            int size = (int)Big(b, at + 2, 2);
            if (size < 2 || mark == 0xD9 || at + 2 + size > b.Length) return null;
            list.Add((mark, at, at + 2 + size));
            at += 2 + size;
            if (mark != 0xDA) continue;
            int start = at;
            while (true)
            {
                at = Array.IndexOf(b, (byte)0xFF, at);
                if (at < 0 || at + 1 >= b.Length) return null;
                byte next = b[at + 1];
                if (next == 0 || next is >= 0xD0 and <= 0xD7) at += 2;
                else if (next == 0xFF) at++;
                else break;
            }
            list.Add((0, start, at));
            if (b[at + 1] == 0xD9) return list;
        }
    }

    private static byte[]? Jpeg(byte[] b)
    {
        if (Segments(b) is not { } parts) return null;
        byte[] head = Array.Empty<byte>();
        Kept? kept = null;
        var body = new MemoryStream(b.Length);
        foreach (var (mark, from, to) in parts)
        {
            bool isKept = false;
            if (mark == 0xE1 && Has(b, from + 4, "Exif\0\0")) kept ??= new Kept(Cut(b, from + 10, to));
            else if (mark == 0xE0 && to - from >= 16 && Has(b, from + 4, "JFIF\0") && head.Length == 0)
            {
                // Without the small picture inside
                head = Cut(b, from, from + 18 <= to ? from + 18 : to);
                (head[2], head[3]) = (0, 16);
                if (head.Length < 18) return null;
                (head[16], head[17]) = (0, 0);
            }
            else isKept = mark switch
            {
                0xE2 => Has(b, from + 4, "ICC_PROFILE\0"),
                0xEE => Has(b, from + 4, "Adobe"),
                _ => mark is 0 or >= 0xC0 and <= 0xCF or >= 0xDA and <= 0xDF // tables, sizes and the picture data
            };
            if (isKept) body.Write(b, from, to - from);
        }
        return Join(new byte[] { 0xFF, 0xD8 }, head, SegmentOf(kept?.Table()), body.ToArray(), new byte[] { 0xFF, 0xD9 });
    }

    private static byte[] Join(params byte[][] parts)
    {
        var all = new byte[parts.Sum(p => p.Length)];
        int at = 0;
        foreach (var p in parts) { Buffer.BlockCopy(p, 0, all, at, p.Length); at += p.Length; }
        return all;
    }

    private static byte[] SegmentOf(byte[]? tiff)
    {
        if (tiff is not { Length: > 0 }) return Array.Empty<byte>();
        int size = tiff.Length + Exif.Length + 2;
        return Join(new byte[] { 0xFF, 0xE1, (byte)(size >> 8), (byte)size }, Exif, tiff);
    }

    /// <summary>Gives a JPEG that was just made what the photo told about itself: either what may stay, or everything.</summary>
    public static byte[] WithData(byte[] jpeg, byte[]? data, bool isAll)
    {
        if (data == null || Tiff.Of(data) == null) return jpeg;
        // A large table is the whole file of a camera, and only its two dates fit in here
        if (isAll && data.Length <= 65_000)
        {
            data = (byte[])data.Clone();
            var tiff = Tiff.Of(data)!;
            // The picture was turned already
            foreach (var (id, at) in tiff.Entries(tiff.First).ToList()) if (id == Orientation) tiff.Put(at + 8, 1);
        }
        else data = new Kept(data, withTurn: false).Table();
        int head = jpeg[2] == 0xFF && jpeg[3] == 0xE0 ? 4 + (int)Big(jpeg, 4, 2) : 2;
        return Join(Cut(jpeg, 0, head), SegmentOf(data), Cut(jpeg, head, jpeg.Length));
    }

    // ── PNG and WebP ──

    /// <summary>The pieces of a PNG. The last one has no name when the file is damaged.</summary>
    private static IEnumerable<(string Name, int From, int To)> Chunks(byte[] b)
    {
        for (int at = 8; ;)
        {
            long size = at + 8 <= b.Length ? Big(b, at, 4) : long.MaxValue;
            if (size > b.Length - at - 12) { yield return ("", at, at); yield break; }
            string name = Encoding.ASCII.GetString(b, at + 4, 4);
            yield return (name, at, at + 12 + (int)size);
            if (name == "IEND") yield break;
            at += 12 + (int)size;
        }
    }

    private static readonly HashSet<string> KeptChunks = new() { "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "sBIT", "pHYs", "acTL", "fcTL", "fdAT" };

    private static byte[]? Png(byte[] b)
    {
        var made = new MemoryStream(b.Length);
        made.Write(b, 0, 8);
        foreach (var (name, from, to) in Chunks(b))
        {
            if (name.Length == 0) return null;
            if (KeptChunks.Contains(name)) made.Write(b, from, to - from);
            // The picture would lie on its side without it, so it has to be made anew
            else if (name == "eXIf" && new Kept(Cut(b, from + 8, to - 4)).Turned > 0) return null;
        }
        return made.ToArray();
    }

    private static byte[]? Webp(byte[] b)
    {
        var made = new MemoryStream(b.Length);
        made.Write(b, 0, 12);
        long end = 8 + (long)BitConverter.ToUInt32(b, 4);
        for (int at = 12; at < end;)
        {
            if (at + 8 > b.Length) return null;
            long size = BitConverter.ToUInt32(b, at + 4), whole = 8 + size + size % 2;
            if (whole > b.Length - at) return null;
            string name = Encoding.ASCII.GetString(b, at, 4);
            if (name is "VP8X" or "VP8 " or "VP8L" or "ALPH" or "ICCP" or "ANIM" or "ANMF")
            {
                var chunk = Cut(b, at, at + (int)whole);
                // It says which of the other pieces are there
                if (name == "VP8X") { if (chunk.Length < 9) return null; chunk[8] &= 0xF3; }
                made.Write(chunk, 0, chunk.Length);
            }
            at += (int)whole;
        }
        var all = made.ToArray();
        Buffer.BlockCopy(BitConverter.GetBytes(all.Length - 8), 0, all, 4, 4);
        return all;
    }
}
