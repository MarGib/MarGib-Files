using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Services;

public sealed class LanguageOption
{
    public LanguageOption(string code, string displayName) { Code = code; DisplayName = displayName; }
    public string Code { get; }
    public string DisplayName { get; }
    public override string ToString() => DisplayName;
}

/// <summary>
/// Texts of the program. Each language is one file in the Languages folder of the source, in the same
/// format and with the same keys as on macOS; the key is also the English text. A file "lang\sv.strings"
/// next to the program adds a language or changes single texts without building anything.
/// </summary>
public static class LocalizationService
{
    public static IReadOnlyList<LanguageOption> SupportedLanguages => Languages;

    private static readonly List<LanguageOption> Languages = new()
    {
        new("en", "English"), new("pl", "Polski"), new("de", "Deutsch"), new("fr", "Français"), new("it", "Italiano"),
        new("es", "Español"), new("nl", "Nederlands"), new("pt", "Português (Brasil)"), new("cs", "Čeština"), new("uk", "Українська"),
        new("ja", "日本語"), new("zh-Hans", "简体中文"), new("ko", "한국어")
    };

    private static string LangFolder => Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "lang");
    private static Dictionary<string, string> _texts = new();
    private static readonly CultureInfo OfWindows = CultureInfo.CurrentCulture;

    public static string CurrentCode { get; private set; } = "en";
    public static event Action? LanguageChanged;

    static LocalizationService()
    {
        if (Directory.Exists(LangFolder))
            foreach (string file in Directory.GetFiles(LangFolder, "*.strings"))
            {
                string code = Path.GetFileNameWithoutExtension(file).ToLowerInvariant();
                if (Languages.All(l => l.Code != code)) Languages.Add(new LanguageOption(code, NameOf(code)));
            }
        Load(CodeOf(CultureInfo.CurrentUICulture));
    }

    /// <summary>The language of the program for a language of Windows. Traditional Chinese is not the simplified one.</summary>
    internal static string CodeOf(CultureInfo culture)
    {
        for (var c = culture; c.Name.Length > 0; c = c.Parent)
            if (Languages.Find(l => l.Code.Equals(c.Name, StringComparison.OrdinalIgnoreCase)) is { } known) return known.Code;
        return "en";
    }

    /// <summary>For names of months, and for the forms of signs that Japanese and Chinese write differently.</summary>
    public static CultureInfo Culture { get; private set; } = CultureInfo.InvariantCulture;

    /// <summary>A label without its colon.</summary>
    public static string Bare(string label) => label.TrimEnd(':', '：', '…', ' ', '\u00A0');

    private static string NameOf(string code)
    {
        try { return CultureInfo.GetCultureInfo(code).NativeName; }
        catch (CultureNotFoundException) { return code; }
    }

    public static void SetLanguage(string? code)
    {
        code = Languages.FirstOrDefault(l => l.Code.Equals(code, StringComparison.OrdinalIgnoreCase))?.Code ?? "en";
        if (CurrentCode == code) return;
        Load(code);
        LanguageChanged?.Invoke();
    }

    /// <summary>
    /// The text in the current language. A word after "|" in the key only tells where the text is used.
    /// Values go in place of {0}, {1}…
    /// </summary>
    public static string T(string key, params object[] values)
    {
        if (!_texts.TryGetValue(key, out string? text))
        {
            int note = key.IndexOf('|');
            text = note > 0 ? key.Substring(0, note) : key;
        }
        return values.Length == 0 ? text : string.Format(CultureInfo.CurrentCulture, text, values);
    }

    private static void Load(string code)
    {
        CurrentCode = code;
        try { Culture = CultureInfo.GetCultureInfo(code); }
        catch (CultureNotFoundException) { Culture = CultureInfo.InvariantCulture; }
        var texts = new Dictionary<string, string>(StringComparer.Ordinal);
        // Built in are only the texts, a line each, in the order of the keys, which all languages share
        if (ReadPacked(code) is { } packed)
        {
            string[] keys = ReadPacked("keys")!.Split('\n'), lines = packed.Split('\n');
            for (int i = 0; i < keys.Length; i++) texts[Unescape(keys[i])] = Unescape(lines[i]);
        }
        string own = Path.Combine(LangFolder, code + ".strings");
        try { if (File.Exists(own)) Parse(File.ReadAllText(own, Encoding.UTF8), texts); }
        catch (IOException) { }
        _texts = texts;

        // Numbers are written as in the language of the program, dates and sorting stay as set in Windows
        var culture = (CultureInfo)OfWindows.Clone();
        try { culture.NumberFormat = CultureInfo.GetCultureInfo(code).NumberFormat; }
        catch (CultureNotFoundException) { } // a language of one's own
        CultureInfo.CurrentCulture = CultureInfo.DefaultThreadCurrentCulture = culture;
    }

    /// <summary>Reads a text file from the archive with languages and manuals that is built into the program.</summary>
    public static string? ReadPacked(string name)
    {
        using var stream = typeof(LocalizationService).Assembly.GetManifestResourceStream("texts.zip");
        if (stream == null) return null;
        using var zip = new ZipArchive(stream, ZipArchiveMode.Read);
        var entry = zip.GetEntry(name);
        if (entry == null) return null;
        using var reader = new StreamReader(entry.Open(), Encoding.UTF8);
        return reader.ReadToEnd();
    }

    private static readonly Regex Line = new("^\\s*\"((?:[^\"\\\\]|\\\\.)*)\"\\s*=\\s*\"((?:[^\"\\\\]|\\\\.)*)\"\\s*;", RegexOptions.Multiline);

    private static void Parse(string source, Dictionary<string, string> texts)
    {
        foreach (Match m in Line.Matches(source)) texts[Unescape(m.Groups[1].Value)] = Unescape(m.Groups[2].Value);
    }

    private static string Unescape(string s) =>
        s.IndexOf('\\') < 0 ? s : Regex.Replace(s, @"\\(.)", m => m.Groups[1].Value == "n" ? "\n" : m.Groups[1].Value);
}
