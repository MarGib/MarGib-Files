using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>The voices and the subtitles inside a film: MKV, WebM, MP4, MOV. Only the headers are read to know them.</summary>
internal sealed class FilmTracks
{
    public sealed class Track
    {
        public string Language = "", Name = "";
        internal string Codec = "";
        internal int Number, Kind;
        internal bool IsDeflated, IsUnreadable;
        internal byte[] Stripped = Array.Empty<byte>(); // left out at the start of every sample
        internal byte[] Table = Array.Empty<byte>();    // in MP4: where the samples lie
        internal double Scale = 1;

        internal bool IsRich => Codec is "S_TEXT/ASS" or "S_TEXT/SSA" or "S_ASS" or "S_SSA";
        internal bool IsText => !IsUnreadable && (IsRich || Codec is "S_TEXT/UTF8" or "S_TEXT/ASCII" or "S_TEXT/WEBVTT" or "tx3g" or "text");

        public bool IsIn(string language) => Culture(Language)?.TwoLetterISOLanguageName == language;

        public string Title(int number)
        {
            string name = Culture(Language) is { } c ? c.TextInfo.ToTitleCase(c.NativeName) : Language is "" or "und" ? $"{number}" : Language.ToUpperInvariant();
            return Name.Length > 0 ? $"{name}: {Name}" : name;
        }
    }

    private const int Sound = 2, Words = 17;
    private string _path;
    private readonly bool _isMatroska;
    private long _from, _end;
    private double _tick = 1e-3;

    public List<Track> Voices { get; } = new();
    public List<Track> Texts { get; } = new();

    /// <summary>The place of a voice among those of Windows, which counts them backwards in MP4 and MOV.</summary>
    public int StreamOf(int voice) => _isMatroska ? voice : Voices.Count - 1 - voice;

    /// <summary>There are subtitles, but as pictures, like on discs.</summary>
    public bool HasPictures { get; private set; }

    /// <summary>The film has another name now.</summary>
    public void Follow(string path) => _path = path;

    private FilmTracks(string path, bool isMatroska) => (_path, _isMatroska) = (path, isMatroska);

    /// <summary>Null for files that hold something else or are damaged.</summary>
    public static FilmTracks? Read(string path)
    {
        try
        {
            using var film = new Reader(path);
            var head = film.Peek(0, 8);
            if (head.Count < 8) return null;
            var tracks = new FilmTracks(path, Number(head, 0, 4) == 0x1A45DFA3);
            foreach (var t in tracks._isMatroska ? tracks.OfMatroska(film) : tracks.OfMovie(film))
                if (t.Kind == Sound) tracks.Voices.Add(t);
                else if (t.Kind == Words && t.IsText) tracks.Texts.Add(t);
                else if (t.Kind == Words && t.Codec is "S_HDMV/PGS" or "S_VOBSUB" or "S_DVBSUB" or "mp4s") tracks.HasPictures = true;
            return tracks;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or IndexOutOfRangeException or OverflowException) { return null; }
    }

    /// <summary>
    /// The subtitles of a track. In MKV they lie between the pictures of the whole film, so they come one after the other,
    /// first those of the place that is being shown.
    /// </summary>
    public Subtitles Load(Track track, double part, CancellationToken cancel)
    {
        var found = new Subtitles(track);
        Task.Run(() =>
        {
            try
            {
                using var film = new Reader(_path);
                if (_isMatroska) ReadClusters(film, track, part, found, cancel); else ReadSamples(film, track, found);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or InvalidDataException or IndexOutOfRangeException or OverflowException) { }
        });
        return found;
    }

    private static CultureInfo? Culture(string code)
    {
        // Films use the older of two codes for some languages
        const string older = "alb=sqi arm=hye baq=eus chi=zho cze=ces dut=nld fre=fra geo=kat ger=deu gre=ell ice=isl mac=mkd may=msa per=fas rum=ron slo=slk wel=cym";
        code = code.Split('-')[0].ToLowerInvariant();
        if (code.Length is < 2 or > 3 || code == "und") return null;
        if (code.Length == 3 && older.IndexOf(code + "=", StringComparison.Ordinal) is >= 0 and var at) code = older.Substring(at + 4, 3);
        return CultureInfo.GetCultures(CultureTypes.NeutralCultures).FirstOrDefault(c => (code.Length == 2 ? c.TwoLetterISOLanguageName : c.ThreeLetterISOLanguageName) == code && c.Name.Length == 2);
    }

    // ── Reading ──

    /// <summary>Reads through a small window, so that going from header to header costs one short read each.</summary>
    private sealed class Reader : IDisposable
    {
        private readonly FileStream _file;
        private readonly byte[] _window = new byte[4096];
        private long _at;
        private int _got;

        public Reader(string path) => _file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1);
        public long Length => _file.Length;

        /// <summary>Up to <paramref name="length"/> bytes, fewer at the end of the file.</summary>
        public ArraySegment<byte> Peek(long at, int length)
        {
            if (at < _at || at + length > _at + _got)
            {
                _file.Position = _at = at;
                _got = 0;
                for (int n; _got < _window.Length && (n = _file.Read(_window, _got, _window.Length - _got)) > 0;) _got += n;
            }
            return new(_window, (int)(at - _at), (int)Math.Min(length, _at + _got - at));
        }

        public byte[] Bytes(long at, long length)
        {
            if (length < 0 || length > 64 << 20 || at + length > Length) throw new InvalidDataException();
            var bytes = new byte[length];
            _file.Position = at;
            for (int n, got = 0; got < length && (n = _file.Read(bytes, got, (int)length - got)) > 0;) got += n;
            return bytes;
        }

        public void Dispose() => _file.Dispose();
    }

    private static long Number(IList<byte> b, int at, int length)
    {
        long n = 0;
        for (int i = 0; i < length; i++) n = n << 8 | b[at + i];
        return n;
    }

    private static string Text(byte[] b) => Encoding.UTF8.GetString(b).TrimEnd('\0');

    // ── Matroska ──

    private const uint Cluster = 0x1F43B675, Segment = 0x18538067;
    private readonly struct Element
    {
        public Element(uint id, long body, long size) => (Id, Body, Size) = (id, body, size);
        public readonly uint Id;
        public readonly long Body, Size; // the size is -1 when the file does not tell it
        public long End => Body + Size;
    }

    /// <summary>A number that says its own length by the zeros it begins with; -1 stands for "unknown".</summary>
    private static int Vint(IList<byte> b, int at, out long value)
    {
        value = 0;
        if (at >= b.Count || b[at] == 0) return 0;
        int length = 1;
        while ((b[at] & 0x80 >> length - 1) == 0) length++;
        if (at + length > b.Count) return 0;
        value = Number(b, at, length) & (1L << 7 * length) - 1;
        if (value == (1L << 7 * length) - 1) value = -1;
        return length;
    }

    private static bool Next(Reader film, long at, long end, out Element e)
    {
        e = default;
        if (at >= end) return false;
        var b = film.Peek(at, 12);
        if (b.Count < 2 || ((IList<byte>)b)[0] < 0x10) return false;
        int id = Vint(b, 0, out _), more = Vint(b, id, out long size);
        if (more == 0) return false;
        long body = at + id + more;
        e = new((uint)Number(b, 0, id), body, size < 0 ? -1 : Math.Min(size, end - body));
        return true;
    }

    private static IEnumerable<Element> Parts(Reader film, Element whole)
    {
        for (long at = whole.Body; Next(film, at, whole.End, out var e) && e.Size >= 0; at = e.End) yield return e;
    }

    private static long Int(Reader film, Element e) => e.Size is > 0 and <= 8 ? Number(film.Peek(e.Body, (int)e.Size), 0, (int)e.Size) : 0;

    private List<Track> OfMatroska(Reader film)
    {
        var tracks = new List<Track>();
        Element segment = default;
        for (long at = 0; segment.Id != Segment && Next(film, at, film.Length, out var e) && (e.Id == Segment || e.Size >= 0); at = e.End) segment = e;
        if (segment.Id != Segment) return tracks;
        _from = segment.Body;
        _end = segment.Size < 0 ? film.Length : segment.End;
        for (long at = _from; Next(film, at, _end, out var e) && e.Id != Cluster && e.Size >= 0; at = e.End)
        {
            if (e.Id == 0x1549A966)
                foreach (var i in Parts(film, e)) if (i.Id == 0x2AD7B1) _tick = Int(film, i) / 1e9;
            if (e.Id == 0x1654AE6B)
                foreach (var t in Parts(film, e)) if (t.Id == 0xAE) tracks.Add(OfEntry(film, t));
        }
        return tracks;
    }

    private static Track OfEntry(Reader film, Element entry)
    {
        var t = new Track { Language = "eng" };
        foreach (var e in Parts(film, entry))
            switch (e.Id)
            {
                case 0xD7: t.Number = (int)Int(film, e); break;
                case 0x83: t.Kind = (int)Int(film, e); break;
                case 0x536E: t.Name = Text(film.Bytes(e.Body, e.Size)); break;
                case 0x22B59C or 0x22B59D: t.Language = Text(film.Bytes(e.Body, e.Size)); break;
                case 0x86: t.Codec = Text(film.Bytes(e.Body, e.Size)); break;
                case 0x6D80:
                    foreach (var c in Parts(film, e).SelectMany(x => Parts(film, x).ToList()).ToList())
                    {
                        if (c.Id == 0x5035) t.IsUnreadable = true; // encrypted
                        if (c.Id != 0x5034) continue;
                        long how = 0;
                        foreach (var s in Parts(film, c))
                            if (s.Id == 0x4254) how = Int(film, s); else if (s.Id == 0x4255) t.Stripped = film.Bytes(s.Body, s.Size);
                        t.IsDeflated |= how == 0;
                        t.IsUnreadable |= how is not (0 or 3);
                    }
                    break;
            }
        return t;
    }

    private void ReadClusters(Reader film, Track track, double part, Subtitles found, CancellationToken cancel)
    {
        var clusters = new List<Element>();
        for (long at = _from; !cancel.IsCancellationRequested && Next(film, at, _end, out var e);)
        {
            if (e.Id == Cluster && e.Size < 0) { at = ReadCluster(film, e, track, found); continue; } // made while recording
            if (e.Size < 0) break;
            if (e.Id == Cluster) clusters.Add(e);
            at = e.End;
        }
        int first = Math.Max(0, (int)(clusters.Count * part) - 3);
        for (int i = 0; i < clusters.Count && !cancel.IsCancellationRequested; i++) ReadCluster(film, clusters[(first + i) % clusters.Count], track, found);
        found.Finish();
    }

    private long ReadCluster(Reader film, Element cluster, Track track, Subtitles found)
    {
        long time = 0, at = cluster.Body, end = cluster.Size < 0 ? _end : cluster.End;
        for (; Next(film, at, end, out var e) && e.Size >= 0 && e.Id < 0x10000000; at = e.End)
            if (e.Id == 0xE7) time = Int(film, e);
            else if (e.Id == 0xA3) ReadBlock(film, e, time, 0, track, found);
            else if (e.Id == 0xA0 && BelongsTo(film, e, track))
            {
                Element block = default;
                long length = 0;
                foreach (var g in Parts(film, e)) if (g.Id == 0xA1) block = g; else if (g.Id == 0x9B) length = Int(film, g);
                ReadBlock(film, block, time, length, track, found);
            }
        return Math.Max(at, cluster.Body);
    }

    /// <summary>The block comes first in its group, so most groups need no second look.</summary>
    private static bool BelongsTo(Reader film, Element group, Track track) =>
        !Next(film, group.Body, group.End, out var e) || e.Id != 0xA1 || Vint(film.Peek(e.Body, 8), 0, out long number) == 0 || number == track.Number;

    private void ReadBlock(Reader film, Element block, long cluster, long length, Track track, Subtitles found)
    {
        var b = film.Peek(block.Body, (int)Math.Min(12, block.Size));
        int n = Vint(b, 0, out long number);
        if (n == 0 || number != track.Number || block.Size <= n + 3 || block.Size > 1 << 20) return;
        double start = (cluster + (short)Number(b, n, 2)) * _tick;
        var bytes = film.Bytes(block.Body + n + 3, block.Size - n - 3);
        if (track.Stripped.Length > 0) bytes = track.Stripped.Concat(bytes).ToArray();
        if (track.IsDeflated && bytes.Length > 2)
        {
            using var plain = new MemoryStream();
            using (var packed = new DeflateStream(new MemoryStream(bytes, 2, bytes.Length - 2), CompressionMode.Decompress)) packed.CopyTo(plain); // two bytes of zlib go first
            bytes = plain.ToArray();
        }
        string text = Text(bytes);
        if (track.IsRich) text = text.Split(new[] { ',' }, 9) is { Length: 9 } parts ? Subtitles.LinesOfAss(parts[8]) : ""; // order, layer, style, name, three margins, effect, text
        found.Put(start, start + (length > 0 ? length * _tick : 4), text);
    }

    // ── MP4 and MOV ──

    private static IEnumerable<(string Name, int Body, int End)> Atoms(byte[] b, int at, int end)
    {
        while (at + 8 <= end)
        {
            long size = Number(b, at, 4);
            if (size == 0) size = end - at;
            if (size < 8 || at + size > end) yield break;
            yield return (Encoding.ASCII.GetString(b, at + 4, 4), at + 8, (int)(at + size));
            at += (int)size;
        }
    }

    private static (int Body, int End)? Find(byte[] b, int at, int end, params string[] path)
    {
        foreach (string name in path)
        {
            var found = Atoms(b, at, end).FirstOrDefault(a => a.Name == name);
            if (found.Name == null) return null;
            (_, at, end) = found;
        }
        return (at, end);
    }

    private IEnumerable<Track> OfMovie(Reader film)
    {
        for (long at = 0; at + 16 <= film.Length;)
        {
            var head = film.Peek(at, 16);
            long size = Number(head, 0, 4), name = Number(head, 4, 4);
            if (size == 1) size = Number(head, 8, 8); else if (size == 0) size = film.Length - at;
            if (size < 8 || at == 0 && name is not (0x66747970 or 0x6D6F6F76 or 0x6D646174 or 0x77696465 or 0x66726565 or 0x736B6970)) break; // ftyp, moov, mdat, wide, free, skip
            if (name == 0x6D6F6F76)
            {
                var movie = film.Bytes(at + 8, size - 8);
                foreach (var (part, body, end) in Atoms(movie, 0, movie.Length)) if (part == "trak" && OfTrak(movie, body, end) is { } t) yield return t;
                break;
            }
            at += size;
        }
    }

    private static Track? OfTrak(byte[] b, int at, int end)
    {
        if (Find(b, at, end, "mdia") is not { } media || Find(b, media.Body, media.End, "hdlr") is not { } handler || Find(b, media.Body, media.End, "mdhd") is not { } head
            || Find(b, media.Body, media.End, "minf", "stbl") is not { } table || Find(b, table.Body, table.End, "stsd") is not { } kind || kind.Body + 16 > kind.End) return null;
        int wide = b[head.Body] == 1 ? 12 : 0, language = (int)Number(b, head.Body + 20 + wide, 2);
        var t = new Track
        {
            Kind = Encoding.ASCII.GetString(b, handler.Body + 8, 4) switch { "soun" => Sound, "sbtl" or "text" or "subt" or "subp" => Words, _ => 0 },
            Codec = Encoding.ASCII.GetString(b, kind.Body + 12, 4),
            Scale = Math.Max(1, Number(b, head.Body + (wide > 0 ? 20 : 12), 4)),
            Language = language >= 0x400 && language != 0x7FFF ? new string(new[] { 10, 5, 0 }.Select(s => (char)(0x60 + (language >> s & 31))).ToArray()) : ""
        };
        if (Find(b, at, end, "udta", "name") is { } name) t.Name = Encoding.UTF8.GetString(b, name.Body, name.End - name.Body).Trim('\0');
        if (t.Kind == Words) t.Table = b.Skip(table.Body).Take(table.End - table.Body).ToArray();
        return t;
    }

    private static void ReadSamples(Reader film, Track track, Subtitles found)
    {
        var b = track.Table;
        (int Body, int End) Part(string name) => Find(b, 0, b.Length, name) ?? throw new InvalidDataException();
        int sizes = Part("stsz").Body, runs = Part("stsc").Body, times = Part("stts").Body;
        var far = Find(b, 0, b.Length, "co64");
        int places = far?.Body ?? Part("stco").Body, wide = far != null ? 8 : 4;
        long same = Number(b, sizes + 4, 4), count = Number(b, sizes + 8, 4), time = 0;
        int run = 0, left = 0, timeRun = -1, chunks = (int)Number(b, places + 4, 4), lastRun = (int)Number(b, runs + 4, 4) - 1;
        for (int chunk = 0, i = 0; chunk < chunks && i < count; chunk++)
        {
            long at = Number(b, places + 8 + wide * chunk, wide);
            if (run < lastRun && Number(b, runs + 8 + 12 * (run + 1), 4) == chunk + 1) run++;
            for (long n = Number(b, runs + 12 + 12 * run, 4); n > 0 && i < count; n--, i++)
            {
                while (left == 0) left = (int)Number(b, times + 8 + 8 * ++timeRun, 4);
                left--;
                long size = same > 0 ? same : Number(b, sizes + 12 + 4 * i, 4), length = Number(b, times + 12 + 8 * timeRun, 4);
                if (size > 2 && size < 1 << 16)
                {
                    var words = film.Bytes(at, size);
                    int letters = Math.Min((int)Number(words, 0, 2), words.Length - 2);
                    bool isWide = letters > 2 && words[2] == 0xFE && words[3] == 0xFF;
                    found.Put(time / track.Scale, (time + length) / track.Scale, isWide ? Encoding.BigEndianUnicode.GetString(words, 4, letters - 2) : Encoding.UTF8.GetString(words, 2, letters));
                }
                (at, time) = (at + size, time + length);
            }
        }
        found.Finish();
    }
}
