using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using FileTime = System.Runtime.InteropServices.ComTypes.FILETIME;

namespace MarGibFiles.Services;

/// <summary>What a photo, a film or a track tells about itself. Reads the disk, so it belongs in the background.</summary>
internal sealed class FileFacts
{
    /// <summary>For one line, without what is not known.</summary>
    public string Line { get; private set; } = "";
    public List<(string Name, string Value)> Rows { get; } = new();

    /// <summary>The same for every kind of file.</summary>
    public List<(string Name, string Value)> File { get; } = new();

    /// <summary>Where it was made. Shown only when somebody asks for it: others may see the screen too.</summary>
    public (double North, double East)? Place { get; private set; }

    // What a new name can be made of
    public string Title { get; private set; } = "";
    public string Artist { get; private set; } = "";
    public int Track { get; private set; }

    /// <summary>"2026-07-14"</summary>
    public string Day { get; private set; } = "";

    private readonly string _path, _ending, _changed = "";
    private readonly long _size;

    /// <param name="kind">"img", "video", "audio" or another one, of which only the file itself is told.</param>
    /// <param name="folder">Where it really is, when it was fetched from somewhere.</param>
    /// <param name="book">What an open book has told already.</param>
    public static FileFacts Read(string path, string kind, string? folder = null, (string Title, string Authors, int Pages) book = default)
    {
        var facts = new FileFacts(path, folder);
        try
        {
            if (kind == "img") facts.ReadPhoto();
            else if (kind is "video" or "audio") facts.ReadMedia(kind == "audio");
            else if (kind is "book" or "pdf") facts.PutBook(book.Title, book.Authors, book.Pages);
        }
        catch (Exception ex) when (ex is NotSupportedException or IOException or UnauthorizedAccessException or FileFormatException or ArgumentException or OverflowException or InvalidOperationException or COMException) { } // damaged, or no codec
        return facts;
    }

    private FileFacts(string path, string? folder)
    {
        (_path, _ending) = (path, Path.GetExtension(path).TrimStart('.').ToUpperInvariant());
        var file = new FileInfo(SafeCopy.Long(path));
        if (!file.Exists) return;
        _size = file.Length;
        _changed = T("modified {0}", file.LastWriteTime.ToString("yyyy-MM-dd HH:mm"));
        Line = Join("  •  ", _ending, FileEntryItem.FormatBytes(_size), _changed);
        File.Add((T("Size"), $"{FileEntryItem.FormatBytes(_size)} ({_size:N0} B)"));
        File.Add((T("Created"), file.CreationTime.ToString("yyyy-MM-dd HH:mm:ss")));
        File.Add((T("Modified"), file.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")));
        File.Add((T("Attr"), file.Attributes.ToString()));
        if (ProToolsService.LoadTags().TryGetValue(path, out string? tag)) File.Add((T("Color tag"), T(tag)));
        File.Add((T("Folder"), folder ?? Path.GetDirectoryName(path) ?? ""));
    }

    private void PutBook(string? title, string? authors, int pages)
    {
        (Title, Artist) = (Clean(title), Clean(authors));
        Put("Title", title);
        Put("Author", authors);
        if (pages > 0) Put("Pages|count", pages.ToString("N0"));
    }

    private void Put(string name, string? value)
    {
        if (Clean(value) is { Length: > 0 } text) Rows.Add((T(name), text));
    }

    /// <summary>Text from a file is written by strangers: no control characters, and not without an end.</summary>
    private static string Clean(string? text) => text == null ? "" : new string(text.Where(c => !char.IsControl(c)).Take(500).ToArray()).Trim();

    private static string Join(string between, params string[] parts) => string.Join(between, parts.Where(p => p.Length > 0));

    public static string PlaceText((double North, double East) place) => string.Format(CultureInfo.InvariantCulture, "{0:0.000000}, {1:0.000000}", place.North, place.East);

    // ── Photos ──

    private void ReadPhoto()
    {
        using var stream = new FileStream(SafeCopy.Long(_path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None);
        var data = frame.Metadata as BitmapMetadata;
        var (width, height) = Pictures.Turn(frame) % 180 == 0 ? (frame.PixelWidth, frame.PixelHeight) : (frame.PixelHeight, frame.PixelWidth);
        string size = $"{width} × {height}";
        double millions = Math.Round(width / 1e3 * height / 1e3, 1);
        Put("Dimensions", $"{size}{(millions > 0 ? $", {millions} MP" : "")}, {frame.DpiX:0} dpi");
        string taken = "";
        if (data != null)
        {
            taken = Regex.Replace(Clean(Tag(data, "exif", 0x9003) as string), @"^(\d{4}):(\d\d):(\d\d)", "$1-$2-$3");
            if (taken.StartsWith("0000", StringComparison.Ordinal)) taken = "";
            Put("Date taken", taken);
            Put("Camera make", Tag(data, "", 0x010F) as string);
            Put("Camera model", Tag(data, "", 0x0110) as string);
            Put("Lens", Tag(data, "exif", 0xA434) as string);
            if (Ratio(Tag(data, "exif", 0x829A)) is { } time and > 0) Put("Exposure", time < 1 ? $"1/{1 / time:0} s" : $"{time:0.#} s");
            if (Ratio(Tag(data, "exif", 0x829D)) is { } f and > 0) Put("Aperture", $"f/{f:0.0}");
            if (Tag(data, "exif", 0x8827) is ushort iso) Put("ISO", iso.ToString());
            if (Ratio(Tag(data, "exif", 0x920A)) is { } mm and > 0) Put("Focal length", $"{mm:0.#} mm");
            Put("Keywords", Try(() => data.Keywords is { } words ? string.Join(", ", words) : null));
            Put("Description", Try(() => data.Title) ?? Try(() => data.Comment));
            if (Angle(data, 2, 1, "S") is { } north && Angle(data, 4, 3, "W") is { } east && (north, east) != (0, 0)) Place = (north, east);
        }
        Day = taken.Length >= 10 ? taken.Substring(0, 10) : "";
        Line = Join("  •  ", size, _ending, FileEntryItem.FormatBytes(_size), taken.Length > 0 ? T("taken {0}", taken.Length > 16 ? taken.Substring(0, 16) : taken) : _changed);
    }

    private static T? Try<T>(Func<T?> ask) where T : class
    {
        try { return ask(); }
        catch (Exception ex) when (ex is NotSupportedException or InvalidOperationException or ArgumentException or IOException or COMException) { return null; }
    }

    private static object? Tag(BitmapMetadata data, string part, int id)
    {
        foreach (string root in new[] { "/app1/ifd/", "/ifd/" })
            if (Try(() => data.GetQuery($"{root}{(part.Length > 0 ? part + "/" : "")}{{ushort={id}}}")) is { } value) return value;
        return null;
    }

    private static double? Ratio(object? v) => v is ulong u && (u >> 32) != 0 ? (double)(u & 0xFFFFFFFF) / (u >> 32) : v as double?;

    /// <summary>Degrees, minutes and seconds as one number.</summary>
    private static double? Angle(BitmapMetadata data, int id, int side, string below)
    {
        if (Tag(data, "gps", id) is not ulong[] { Length: 3 } parts || Ratio(parts[0]) is not { } degrees) return null;
        double angle = degrees + (Ratio(parts[1]) ?? 0) / 60 + (Ratio(parts[2]) ?? 0) / 3600;
        return Clean(Tag(data, "gps", side) as string) == below ? -angle : angle;
    }

    // ── Films and music, as the property system of Windows knows them ──

    private void ReadMedia(bool isAudio)
    {
        var id = typeof(IPropertyStore).GUID;
        IPropertyStore? store = SHGetPropertyStoreFromParsingName(_path, IntPtr.Zero, 0, ref id, out var found) == 0 ? found : null;
        string Text(string name) => store == null ? "" : Clean(Ask(store, name, (ref Variant v) => PropVariantToStringAlloc(ref v, out string? text) == 0 ? text : null) as string);
        double Number(string name) => store == null ? 0 : Ask(store, name, (ref Variant v) => PropVariantToDouble(ref v, out double n) == 0 ? (object)n : null) as double? ?? 0;

        double seconds = Number("System.Media.Duration") / 1e7, flow = Number(isAudio ? "System.Audio.EncodingBitrate" : "System.Video.TotalBitrate");
        if (flow <= 0 && seconds > 0) flow = _size * 8 / seconds;
        string length = seconds > 0 ? PlayerView.Clock(seconds) : "", hertz = Number("System.Audio.SampleRate") is > 0 and var h ? $"{h / 1000:0.##} kHz" : "";
        string rate = flow <= 0 ? "" : flow >= 1e6 ? $"{flow / 1e6:0.0} Mb/s" : $"{flow / 1e3:0} kb/s", bytes = FileEntryItem.FormatBytes(_size);
        (Title, Artist) = (Text("System.Title"), Text("System.Music.Artist"));
        if (isAudio)
        {
            Track = (int)Number("System.Music.TrackNumber");
            string quality = Join(", ", SoundOf(Text("System.Audio.Format")) is { Length: > 0 } sound ? sound : _ending, rate);
            Put("Title", Title);
            Put("Artist", Artist);
            Put("Album", Text("System.Music.AlbumTitle"));
            Put("Year", Number("System.Media.Year") is > 0 and var year ? year.ToString("0") : "");
            Put("Track", Track > 0 ? Track.ToString() : "");
            Put("Genre", Text("System.Music.Genre"));
            Put("Length", length);
            Put("Quality", quality);
            Put("Frequency", hertz);
            Line = Join("  •  ", Join(" – ", Artist, Title), length, quality, bytes);
        }
        else
        {
            double width = Number("System.Video.FrameWidth"), height = Number("System.Video.FrameHeight"), frames = Number("System.Video.FrameRate") / 1000;
            if (Number("System.Video.Orientation") is 90 or 270) (width, height) = (height, width);
            string size = width > 0 && height > 0 ? $"{width:0} × {height:0}" : "", codec = PictureOf(Text("System.Video.Compression"));
            var (place, device, recorded) = OfMovie();
            if (recorded.Length == 0 && store != null && Ask(store, "System.Media.DateEncoded", (ref Variant v) => PropVariantToFileTime(ref v, 1, out var time) == 0 ? (object)time : null) is FileTime when)
                recorded = DateTime.FromFileTimeUtc((long)when.dwHighDateTime << 32 | (uint)when.dwLowDateTime).ToString("yyyy-MM-dd HH:mm");
            // Cameras without a clock write the beginning of their time
            if (recorded.Length > 0 && string.CompareOrdinal(recorded, "1980") < 0) recorded = "";
            Place = place;
            var tracks = FilmTracks.Read(_path);
            Put("Title", Title);
            Put("Dimensions", size);
            Put("Length", length);
            Put("Frames", frames > 0 ? T("{0} per second", frames.ToString("0.##")) : "");
            Put("Video codec", codec);
            Put("Sound", Join(", ", SoundOf(Text("System.Audio.Format")), hertz));
            Put("Data rate", rate);
            Put("Recorded", recorded);
            Put("Camera or phone", device);
            string Languages(List<FilmTracks.Track> list) => string.Join(", ", list.Where(t => t.Language is not ("" or "und")).Select((t, i) => t.Title(i + 1)).Distinct());
            if (tracks != null)
            {
                Put("Languages of the sound", Languages(tracks.Voices));
                Put("Subtitles inside", Languages(tracks.Texts));
            }
            Day = recorded.Length >= 10 ? recorded.Substring(0, 10) : "";
            Line = Join("  •  ", size, length, Join(" ", _ending, codec), bytes, recorded.Length > 0 ? T("recorded {0}", recorded) : _changed);
        }
        if (store != null) Marshal.ReleaseComObject(store);
    }

    private static string PictureOf(string type) => CodeOf(type) switch
    {
        "H264" or "avc1" or "AVC1" or "h264" or "X264" => "H.264", "HEVC" or "HVC1" or "hvc1" or "hev1" or "H265" => "HEVC", "AV01" or "av01" => "AV1", "VP90" => "VP9", "VP80" => "VP8",
        "MP4V" or "mp4v" or "XVID" or "xvid" or "DIVX" or "DX50" or "M4S2" => "MPEG-4", "MJPG" => "MJPEG", "WMV3" or "WVC1" or "WMV2" or "WMV1" => "WMV", "MPG1" or "MPG2" => "MPEG-2",
        var code => Regex.IsMatch(code, "^[A-Za-z0-9]{3,4}$") ? code.ToUpperInvariant() : type.StartsWith("{E06D8026", StringComparison.OrdinalIgnoreCase) ? "MPEG-2" : ""
    };

    /// <summary>The four signs at the beginning of the number of a format.</summary>
    private static string CodeOf(string type) => Guid.TryParse(type, out var id) ? Encoding.ASCII.GetString(id.ToByteArray(), 0, 4).TrimEnd('\0', ' ') : "";

    private static string SoundOf(string type) => Guid.TryParse(type, out var id) ? BitConverter.ToUInt32(id.ToByteArray(), 0) switch
    {
        0x1 or 0x3 or 0xFFFE => "PCM", 0x55 => "MP3", 0x50 => "MP2", 0xFF or 0x1600 or 0x1610 => "AAC", 0x2000 or 0xE06D802C => "AC-3", 0xA7FB87AF => "E-AC-3", 0x2001 or 0x8 => "DTS",
        0xF1AC => "FLAC", 0x704F => "Opus", 0x6C61 => "ALAC", 0x674F or 0x566F or 0x8D2FD10B => "Vorbis", 0x161 or 0x162 or 0x163 => "WMA", _ => ""
    } : "";

    /// <summary>Where a phone made a film, with what, and when by the clock on its wall. These lie in the header of MP4 and MOV.</summary>
    private ((double, double)? Place, string Device, string Recorded) OfMovie()
    {
        if (_ending is not ("MP4" or "MOV" or "M4V" or "3GP")) return default;
        string text = Encoding.UTF8.GetString(Codecs.HeaderOf(_path));
        (double, double)? place = null;
        if (Regex.Match(text, @"([+-]\d{2}\.\d{2,})([+-]\d{3}\.\d{2,})(?:[+-][\d.]+)?(?:CRS\w+)?/") is { Success: true } at)
            place = (double.Parse(at.Groups[1].Value, CultureInfo.InvariantCulture), double.Parse(at.Groups[2].Value, CultureInfo.InvariantCulture));
        string recorded = Regex.Match(text, @"\b(\d{4}-\d\d-\d\d)T(\d\d:\d\d):\d\d[+-]\d\d:?\d\d") is { Success: true } time ? $"{time.Groups[1].Value} {time.Groups[2].Value}" : "";
        string device = Regex.Match(text, @"\b(iPhone|iPad)( [\w ()+]{1,40})?\0") is { Success: true } phone ? phone.Value.TrimEnd('\0') : "";
        return (place, device, recorded);
    }

    // ── Windows ──

    private delegate object? Reading(ref Variant value);

    private static object? Ask(IPropertyStore store, string name, Reading read)
    {
        if (PSGetPropertyKeyFromName(name, out var key) != 0 || store.GetValue(ref key, out var value) != 0) return null;
        try { return value.Type == 0 ? null : read(ref value); }
        finally { PropVariantClear(ref value); }
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct Key { public Guid Group; public int Number; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Variant { public ushort Type, A, B, C; public IntPtr First, Second; }

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        void GetCount();
        void GetAt();
        [PreserveSig] int GetValue(ref Key key, out Variant value);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHGetPropertyStoreFromParsingName(string path, IntPtr context, int flags, ref Guid id, out IPropertyStore store);
    [DllImport("propsys.dll", CharSet = CharSet.Unicode)]
    private static extern int PSGetPropertyKeyFromName(string name, out Key key);
    [DllImport("propsys.dll", CharSet = CharSet.Unicode)]
    private static extern int PropVariantToStringAlloc(ref Variant value, [MarshalAs(UnmanagedType.LPWStr)] out string? text);
    [DllImport("propsys.dll")]
    private static extern int PropVariantToDouble(ref Variant value, out double number);
    [DllImport("propsys.dll")]
    private static extern int PropVariantToFileTime(ref Variant value, int zone, out FileTime time);
    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref Variant value);
}
