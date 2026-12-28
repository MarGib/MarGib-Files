using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace MarGibFiles.Services;

/// <summary>Subtitles from a file: SRT, VTT, ASS/SSA, MicroDVD, MPL2 and TMPlayer, in any encoding.</summary>
public sealed class Subtitles
{
    private readonly struct Cue
    {
        public Cue(double start, double end, string text) { Start = start; End = end; Text = text; }
        public readonly double Start, End;
        public readonly string Text;
    }

    public static readonly string[] Extensions = { ".srt", ".vtt", ".ass", ".ssa", ".sub", ".txt" };

    private readonly List<Cue> _cues;
    private Subtitles(string path, List<Cue> cues) { Path = path; _cues = cues; }

    public string Path { get; }

    /// <summary>Files next to the film whose names begin with its name: "Film.srt", "Film.pl.srt".</summary>
    public static List<string> Beside(string film)
    {
        string folder = System.IO.Path.GetDirectoryName(film) ?? "", name = System.IO.Path.GetFileNameWithoutExtension(film);
        return DirectoryReader.TryRead(folder).Where(e => !e.IsDirectory && Extensions.Contains(System.IO.Path.GetExtension(e.Name).ToLowerInvariant()))
            .Select(e => e.Name)
            .Where(n => System.IO.Path.GetFileNameWithoutExtension(n) is var own && (own.Equals(name, StringComparison.OrdinalIgnoreCase) || own.StartsWith(name + ".", StringComparison.OrdinalIgnoreCase)))
            .OrderBy(n => n.Length).ThenBy(n => n, StringComparer.CurrentCultureIgnoreCase)
            .Select(n => System.IO.Path.Combine(folder, n)).ToList();
    }

    /// <summary>Null when the file holds no subtitles.</summary>
    public static Subtitles? Load(string path)
    {
        byte[] bytes;
        try
        {
            if (new FileInfo(path).Length > 8 << 20) return null;
            bytes = File.ReadAllBytes(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
        string text = TextFiles.Decode(bytes, bytes.Length).Text.Replace("\r\n", "\n").Replace('\r', '\n');
        var cues = Blocks(text);
        if (cues.Count == 0) cues = Ass(text);
        if (cues.Count == 0) cues = Lines(text);
        cues.Sort((a, b) => a.Start.CompareTo(b.Start));
        return cues.Count > 0 ? new Subtitles(path, cues) : null;
    }

    public string At(double seconds)
    {
        // The last one that has begun, and those shown together with it
        int low = 0, high = _cues.Count;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (_cues[middle].Start <= seconds) low = middle + 1; else high = middle;
        }
        string shown = "";
        for (int i = low - 1; i >= 0 && i >= low - 4; i--)
            if (_cues[i].End >= seconds) shown = shown.Length == 0 ? _cues[i].Text : _cues[i].Text + "\n" + shown;
        return shown;
    }

    // ── Formats ──

    private static readonly Regex Range = new(@"^[ \t]*((?:\d+:)?\d+:\d+[,.]\d+)[ \t]*-->[ \t]*((?:\d+:)?\d+:\d+[,.]\d+).*\n((?:.*\S.*(?:\n|$))*)", RegexOptions.Compiled | RegexOptions.Multiline);
    private static readonly Regex Dialogue = new(@"^Dialogue:\s*[^,]*,([\d:.]+),([\d:.]+),(?:[^,]*,){6}(.*)$", RegexOptions.Compiled | RegexOptions.Multiline);
    private static readonly Regex MicroDvd = new(@"^\{(\d+)\}\{(\d*)\}(.*)$", RegexOptions.Compiled);
    private static readonly Regex Mpl2 = new(@"^\[(\d+)\]\[(\d*)\](.*)$", RegexOptions.Compiled);
    private static readonly Regex TmPlayer = new(@"^(\d{1,2}):(\d\d):(\d\d)(?:[:=]|,\d+=)(.*)$", RegexOptions.Compiled);
    private static readonly Regex Tags = new(@"<[^>\n]*>|\{\\[^}\n]*\}|\{[a-zA-Z]:[^}\n]*\}", RegexOptions.Compiled);

    private static double Seconds(string time) =>
        time.Replace(',', '.').Split(':').Aggregate(0.0, (sum, part) => sum * 60 + double.Parse(part, CultureInfo.InvariantCulture));

    private static void Add(List<Cue> cues, double start, double end, string text)
    {
        text = Tags.Replace(text, "").Replace("&amp;", "&").Replace("&lt;", "<").Replace("&gt;", ">").Trim();
        if (text.Length > 0) cues.Add(new Cue(start, end, text));
    }

    private static List<Cue> Blocks(string text)
    {
        var cues = new List<Cue>();
        foreach (Match m in Range.Matches(text)) Add(cues, Seconds(m.Groups[1].Value), Seconds(m.Groups[2].Value), m.Groups[3].Value);
        return cues;
    }

    private static List<Cue> Ass(string text)
    {
        var cues = new List<Cue>();
        foreach (Match m in Dialogue.Matches(text)) Add(cues, Seconds(m.Groups[1].Value), Seconds(m.Groups[2].Value), m.Groups[3].Value.Replace("\\N", "\n").Replace("\\n", "\n").Replace("\\h", " "));
        return cues;
    }

    /// <summary>The Polish formats with one line for each text; "|" begins a new line on the screen.</summary>
    private static List<Cue> Lines(string text)
    {
        var found = new List<(double Start, double End, string Text)>();
        double rate = 23.976; // unless the first line says otherwise
        foreach (string line in text.Split('\n'))
        {
            if (MicroDvd.Match(line) is { Success: true } d)
            {
                double start = double.Parse(d.Groups[1].Value), end = d.Groups[2].Length > 0 ? double.Parse(d.Groups[2].Value) : -1;
                if (start <= 1 && double.TryParse(d.Groups[3].Value.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double given) && given > 5) rate = given;
                else found.Add((start / rate, end < 0 ? -1 : end / rate, d.Groups[3].Value));
            }
            else if (Mpl2.Match(line) is { Success: true } m)
                found.Add((double.Parse(m.Groups[1].Value) / 10, m.Groups[2].Length > 0 ? double.Parse(m.Groups[2].Value) / 10 : -1, m.Groups[3].Value));
            else if (TmPlayer.Match(line) is { Success: true } t)
                found.Add((int.Parse(t.Groups[1].Value) * 3600 + int.Parse(t.Groups[2].Value) * 60 + int.Parse(t.Groups[3].Value), -1, t.Groups[4].Value));
        }
        var cues = new List<Cue>();
        for (int i = 0; i < found.Count; i++)
        {
            var (start, end, words) = found[i];
            // Without an end a text stays until the next one, but not longer than it takes to read
            if (end < 0) end = Math.Min(start + 2 + words.Length * 0.07, i + 1 < found.Count ? Math.Max(start + 0.5, found[i + 1].Start) : double.MaxValue);
            Add(cues, start, end, string.Join("\n", words.Split('|').Select(x => x.TrimStart('/'))));
        }
        return cues;
    }
}
