using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;

namespace MarGibFiles.Archives;

/// <summary>One entry of a ZIP file, as it lies there, still packed.</summary>
internal sealed class ZipPart
{
    /// <summary>In the extra fields: large numbers, and the name in Unicode beside an old one.</summary>
    private const int Large = 1, OtherName = 0x7075;
    internal const uint Local = 0x04034b50, Central = 0x02014b50;
    private const int IsUnicode = 1 << 11;

    /// <summary>Its line in the list at the end, up to the name.</summary>
    private byte[] _head = new byte[46];
    private byte[] _extra = Array.Empty<byte>(), _comment = Array.Empty<byte>();

    public byte[] Name { get; private set; } = Array.Empty<byte>();
    public long Size, Packed, Start;
    public uint Crc => Bytes.Four(_head, 16);
    public bool IsEncrypted => (Bytes.Two(_head, 8) & 1) != 0;
    public bool IsFolder => Name.Length > 0 && Name[Name.Length - 1] is (byte)'/' or (byte)'\\'; // old programs of Windows write it the other way

    /// <summary>The name, or null when it is written in an old alphabet.</summary>
    public string? Text => Archive.Unicode(Name);

    /// <summary>Reads one line of the list.</summary>
    public static ZipPart Read(byte[] list, ref int at)
    {
        if (list.Length - at < 46 || Bytes.Four(list, at) != Central) throw new UnusualZipException();
        var part = new ZipPart();
        Buffer.BlockCopy(list, at, part._head, 0, 46);
        int name = Bytes.Two(list, at + 28), extra = Bytes.Two(list, at + 30), comment = Bytes.Two(list, at + 32), from = at + 46;
        if (list.Length - from < name + extra + comment) throw new UnusualZipException();
        part.Name = Bytes.Slice(list, from, name);
        var fields = Bytes.Slice(list, from + name, extra);
        part._comment = Bytes.Slice(list, from + name + extra, comment);
        part._extra = Without(fields, Large);
        // Large numbers stand in a field of their own, but only those that did not fit
        var large = Fields(fields).FirstOrDefault(f => f.Kind == Large).Body ?? Array.Empty<byte>();
        int next = 4;
        long Number(int place)
        {
            uint small = Bytes.Four(part._head, place);
            if (small != uint.MaxValue) return small;
            if (large.Length - next < 8) throw new UnusualZipException();
            next += 8;
            return BitConverter.ToInt64(large, next - 8);
        }
        (part.Size, part.Packed, part.Start) = (Number(24), Number(20), Number(42));
        // On another disk, or with a list that is encrypted itself. The limit keeps sums of them from running over
        if (Bytes.Two(part._head, 34) != 0 || (Bytes.Two(part._head, 8) & 1 << 13) != 0 || part.Packed is < 0 or > 1L << 60 || part.Start is < 0 or > 1L << 60) throw new UnusualZipException();
        at = from + name + extra + comment;
        return part;
    }

    /// <summary>A folder has no contents, so it is made here.</summary>
    public static ZipPart Folder(string name, DateTime now)
    {
        var part = new ZipPart { Name = Encoding.UTF8.GetBytes(name + "/") };
        Bytes.Put(part._head, 0, Central);
        // Made on Unix, which gives the rights, as in the program that packs files
        Bytes.Put(part._head, 4, (ushort)(3 << 8 | 20));
        Bytes.Put(part._head, 6, (ushort)20);
        if (part.Name.Length > name.Length + 1) Bytes.Put(part._head, 8, (ushort)IsUnicode);
        if (now.Year < 1980) now = new DateTime(1980, 1, 1);
        Bytes.Put(part._head, 12, (ushort)(now.Hour << 11 | now.Minute << 5 | now.Second / 2));
        Bytes.Put(part._head, 14, (ushort)(now.Year - 1980 << 9 | now.Month << 5 | now.Day));
        Bytes.Put(part._head, 38, 0x41ED0010u); // rwxr-xr-x, and the sign of a folder for DOS
        return part;
    }

    /// <summary>The same entry with a new name, which is Unicode, whatever the old one was.</summary>
    public ZipPart Renamed(string name)
    {
        var part = (ZipPart)MemberwiseClone();
        part._head = (byte[])_head.Clone();
        part.Name = Encoding.UTF8.GetBytes(name + (IsFolder ? "/" : ""));
        part._extra = Without(_extra, OtherName);
        if (part.Name.Any(b => b > 127)) Bytes.Put(part._head, 8, (ushort)(Bytes.Two(_head, 8) | IsUnicode));
        return part;
    }

    /// <summary>What stands before the contents of a folder that was made here.</summary>
    public byte[] FrontOfFolder()
    {
        var front = new byte[30];
        Bytes.Put(front, 0, Local);
        Buffer.BlockCopy(_head, 6, front, 4, 22);
        Bytes.Put(front, 26, (ushort)Name.Length);
        return front.Concat(Name).ToArray();
    }

    /// <summary>What stands before the contents, with the name of now, and how long it was with the old one.</summary>
    public (byte[] Front, long Old) Front(FileStream file)
    {
        var head = Bytes.Read(file, Start, 30);
        int name = Bytes.Two(head, 26), size = Bytes.Two(head, 28);
        var extra = Without(Bytes.Read(file, Start + 30 + name, size), OtherName);
        Bytes.Put(head, 6, (ushort)(Bytes.Two(head, 6) | Bytes.Two(_head, 8) & IsUnicode));
        Bytes.Put(head, 26, (ushort)Name.Length);
        Bytes.Put(head, 28, (ushort)extra.Length);
        return (head.Concat(Name).Concat(extra).ToArray(), 30L + name + size);
    }

    /// <summary>Its line in the list at the end.</summary>
    public byte[] Line(long start)
    {
        var head = (byte[])_head.Clone();
        var large = new List<byte>();
        foreach (var (at, number) in new[] { (24, Size), (20, Packed), (42, start) })
        {
            Bytes.Put(head, at, (uint)Math.Min(number, uint.MaxValue));
            if (number >= uint.MaxValue) large.AddRange(BitConverter.GetBytes(number));
        }
        var extra = _extra;
        if (large.Count > 0)
        {
            Bytes.Put(head, 6, Math.Max(Bytes.Two(head, 6), (ushort)45));
            extra = new byte[] { Large, 0, (byte)large.Count, 0 }.Concat(large).Concat(extra).ToArray();
        }
        Bytes.Put(head, 28, (ushort)Name.Length);
        Bytes.Put(head, 30, (ushort)extra.Length);
        Bytes.Put(head, 32, (ushort)_comment.Length);
        return head.Concat(Name).Concat(extra).Concat(_comment).ToArray();
    }

    /// <summary>The extra fields with their kinds. Whatever cannot be divided stays in one piece of no kind.</summary>
    private static IEnumerable<(int Kind, byte[] Body)> Fields(byte[] extra)
    {
        for (int at = 0; at < extra.Length;)
        {
            int size = extra.Length - at < 4 ? int.MaxValue : 4 + Bytes.Two(extra, at + 2);
            if (size > extra.Length - at) { yield return (-1, Bytes.Slice(extra, at, extra.Length - at)); yield break; }
            yield return (Bytes.Two(extra, at), Bytes.Slice(extra, at, size));
            at += size;
        }
    }

    private static byte[] Without(byte[] extra, int kind) => extra.Length == 0 ? extra : Fields(extra).Where(f => f.Kind != kind).SelectMany(f => f.Body).ToArray();
}

/// <summary>The ZIP is not quite ordinary: it can be read, but not changed.</summary>
internal sealed class UnusualZipException : IOException { }

/// <summary>Numbers as ZIP writes them.</summary>
internal static class Bytes
{
    public static ushort Two(byte[] from, int at) => BitConverter.ToUInt16(from, at);
    public static uint Four(byte[] from, int at) => BitConverter.ToUInt32(from, at);
    public static void Put(byte[] to, int at, ushort value) => Buffer.BlockCopy(BitConverter.GetBytes(value), 0, to, at, 2);
    public static void Put(byte[] to, int at, uint value) => Buffer.BlockCopy(BitConverter.GetBytes(value), 0, to, at, 4);
    public static void Put(byte[] to, int at, long value) => Buffer.BlockCopy(BitConverter.GetBytes(value), 0, to, at, 8);

    public static byte[] Slice(byte[] from, int at, int size)
    {
        if (size == 0) return Array.Empty<byte>();
        var part = new byte[size];
        Buffer.BlockCopy(from, at, part, 0, size);
        return part;
    }

    public static byte[] Read(FileStream file, long at, int size)
    {
        var bytes = new byte[size];
        file.Position = at;
        for (int done = 0, read; done < size; done += read)
            if ((read = file.Read(bytes, done, size - done)) == 0) throw new ArchiveException(ArchiveTrouble.Damaged);
        return bytes;
    }
}

/// <summary>The parts of a ZIP file, so that a new one can be made of them without packing anything again. Contents are left to the program that reads archives.</summary>
internal sealed class ZipFileParts
{
    private const uint End = 0x06054b50, End64 = 0x06064b50, WayToEnd64 = 0x07064b50, Descriptor = 0x08074b50;

    /// <summary>The same limit as in the program that reads.</summary>
    private const long LongestList = 256L << 20;

    private readonly FileStream _file;
    private readonly long _listStart;

    /// <summary>In the order in which they lie in the file, which is also how the program that reads them counts.</summary>
    public List<ZipPart> Parts { get; } = new();
    public byte[] Comment { get; }

    /// <exception cref="UnusualZipException">It can only be read.</exception>
    public ZipFileParts(FileStream file)
    {
        _file = file;
        var tail = Bytes.Read(file, Math.Max(0, file.Length - 22 - 65535), (int)Math.Min(file.Length, 22 + 65535));
        long tailStart = file.Length - tail.Length;
        int end = tail.Length - 22;
        while (end >= 0 && !(Bytes.Four(tail, end) == End && end + 22 + Bytes.Two(tail, end + 20) == tail.Length)) end--;
        // Without an end, or in several parts
        if (end < 0 || (Bytes.Two(tail, end + 4) | Bytes.Two(tail, end + 6)) != 0) throw new UnusualZipException();
        long count = Bytes.Two(tail, end + 10), size = Bytes.Four(tail, end + 12), start = Bytes.Four(tail, end + 16), listEnd = tailStart + end;
        if (end >= 20 && Bytes.Four(tail, end - 20) == WayToEnd64)
        {
            long at = BitConverter.ToInt64(tail, end - 12);
            if (at < 0 || at > listEnd - 76) throw new UnusualZipException();
            var record = Bytes.Read(file, at, 56);
            if (Bytes.Four(record, 0) != End64 || Bytes.Four(record, 16) != 0 || Bytes.Four(record, 20) != 0) throw new UnusualZipException();
            (count, size, start, listEnd) = (BitConverter.ToInt64(record, 32), BitConverter.ToInt64(record, 40), BitConverter.ToInt64(record, 48), at);
        }
        // Otherwise something lies before the beginning, or a signature behind the list
        if (size is < 0 or > LongestList || start < 0 || start != listEnd - size) throw new UnusualZipException();
        var list = Bytes.Read(file, start, (int)size);
        for (int at = 0; at < list.Length;) Parts.Add(ZipPart.Read(list, ref at));
        var sorted = Parts.OrderBy(p => p.Start).ToList(); // keeps the order of equals, which List.Sort does not
        Parts.Clear();
        Parts.AddRange(sorted);
        _listStart = start;
        if (Parts.Count != count || (Parts.Count > 0 ? Parts[0].Start : start) != 0) throw new UnusualZipException();
        for (int i = 0; i < Parts.Count; i++) if (Parts[i].Start + 30 + Parts[i].Packed > After(i)) throw new UnusualZipException();
        Comment = Bytes.Slice(tail, end + 22, tail.Length - end - 22);
    }

    private long After(int n) => n + 1 < Parts.Count ? Parts[n + 1].Start : _listStart;

    /// <summary>Whether a change would break a digital signature: of a program, of a document, or of Android.</summary>
    public bool IsSigned
    {
        get
        {
            static bool IsSignature(ZipPart part)
            {
                string name = Encoding.ASCII.GetString(part.Name).ToUpperInvariant();
                return name.StartsWith("_XMLSIGNATURES/", StringComparison.Ordinal) || name is "META-INF/DOCUMENTSIGNATURES.XML" or "META-INF/SIGNATURES.XML"
                    || name.StartsWith("META-INF/", StringComparison.Ordinal) && (name.EndsWith(".RSA", StringComparison.Ordinal) || name.EndsWith(".DSA", StringComparison.Ordinal) || name.EndsWith(".EC", StringComparison.Ordinal) || name.EndsWith(".SF", StringComparison.Ordinal));
            }
            return _listStart >= 16 && Encoding.ASCII.GetString(Bytes.Read(_file, _listStart - 16, 16)) == "APK Sig Block 42" || Parts.Exists(IsSignature);
        }
    }

    /// <summary>How many bytes of the file belong to a part, with its header and what follows it.</summary>
    private long Whole(int n)
    {
        var part = Parts[n];
        var head = Bytes.Read(_file, part.Start, 30);
        long end = part.Start + 30 + Bytes.Two(head, 26) + Bytes.Two(head, 28) + part.Packed, gap = After(n) - end, behind = 0;
        if (Bytes.Four(head, 0) != ZipPart.Local || gap < 0) throw new ArchiveException(ArchiveTrouble.Damaged);
        // Sizes and sums stand behind the contents when the archive was made on the way
        if ((Bytes.Two(head, 6) & 8) != 0)
            behind = gap is 0 or 12 or 16 or 20 or 24 || gap < 4 ? gap : (Bytes.Four(Bytes.Read(_file, end, 4), 0) == Descriptor ? 4 : 0) + (Math.Max(part.Size, part.Packed) >= uint.MaxValue ? 20 : 12);
        return end + Math.Min(behind, gap) - part.Start;
    }

    /// <summary>Writes a new ZIP of parts of others.</summary>
    internal sealed class Writer
    {
        private readonly Stream _to;
        private readonly Action<long> _copied;
        private readonly CancellationToken _cancel;
        private readonly MemoryStream _list = new();
        private readonly byte[] _block = new byte[1 << 20];
        private long _at, _count;

        /// <param name="copied">Gets the bytes of each step.</param>
        public Writer(Stream to, Action<long> copied, CancellationToken cancel) => (_to, _copied, _cancel) = (to, copied, cancel);

        /// <summary>Copies the parts for which <paramref name="become"/> gives something: the same one, or one with a new name.</summary>
        public void Copy(ZipFileParts zip, Func<int, ZipPart, ZipPart?> become)
        {
            // Neighbours are copied together
            long from = 0, end = 0;
            for (int n = 0; n < zip.Parts.Count; n++)
            {
                var old = zip.Parts[n];
                if (become(n, old) is not { } part) continue;
                long whole = old.Start + zip.Whole(n);
                if (part != old || end != old.Start)
                {
                    Range(zip._file, from, end);
                    from = end = old.Start;
                }
                long start = _at + (end - from);
                if (part != old)
                {
                    var (front, before) = part.Front(zip._file);
                    Write(front);
                    from = old.Start + before;
                }
                end = whole;
                Add(part.Line(start));
            }
            Range(zip._file, from, end);
        }

        public void Folder(string name, DateTime now)
        {
            var part = ZipPart.Folder(name, now);
            Add(part.Line(_at));
            Write(part.FrontOfFolder());
        }

        private void Add(byte[] line) { _list.Write(line, 0, line.Length); _count++; }
        private void Write(byte[] bytes) { _to.Write(bytes, 0, bytes.Length); _at += bytes.Length; }

        private void Range(FileStream file, long from, long end)
        {
            file.Position = from;
            for (long left = end - from; left > 0;)
            {
                _cancel.ThrowIfCancellationRequested();
                int read = file.Read(_block, 0, (int)Math.Min(left, _block.Length));
                if (read == 0) throw new ArchiveException(ArchiveTrouble.Damaged);
                _to.Write(_block, 0, read);
                left -= read;
                _at += read;
                _copied(read);
            }
        }

        /// <summary>Writes the list.</summary>
        public void Finish(byte[] comment)
        {
            long start = _at, size = _list.Length;
            _list.Position = 0;
            _list.CopyTo(_to);
            if (_count >= 0xffff || start >= uint.MaxValue || size >= uint.MaxValue)
            {
                var record = new byte[76];
                Bytes.Put(record, 0, End64);
                Bytes.Put(record, 4, 44L);
                Bytes.Put(record, 12, (ushort)(3 << 8 | 45));
                Bytes.Put(record, 14, (ushort)45);
                Bytes.Put(record, 24, _count);
                Bytes.Put(record, 32, _count);
                Bytes.Put(record, 40, size);
                Bytes.Put(record, 48, start);
                Bytes.Put(record, 56, WayToEnd64);
                Bytes.Put(record, 64, start + size);
                Bytes.Put(record, 72, 1u);
                _to.Write(record, 0, record.Length);
            }
            var end = new byte[22];
            Bytes.Put(end, 0, End);
            Bytes.Put(end, 8, (ushort)Math.Min(_count, 0xffff));
            Bytes.Put(end, 10, (ushort)Math.Min(_count, 0xffff));
            Bytes.Put(end, 12, (uint)Math.Min(size, uint.MaxValue));
            Bytes.Put(end, 16, (uint)Math.Min(start, uint.MaxValue));
            Bytes.Put(end, 20, (ushort)comment.Length);
            _to.Write(end, 0, end.Length);
            _to.Write(comment, 0, comment.Length);
        }
    }
}
