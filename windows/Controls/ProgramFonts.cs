using System;
using System.Windows;
using System.Windows.Markup;
using System.Windows.Media;
using MarGibFiles.Services;
using FontFamily = System.Windows.Media.FontFamily;

namespace MarGibFiles.Controls;

/// <summary>
/// The fonts of the program. Those of Windows do not have Japanese, Chinese and Korean signs, and the one that Windows
/// would take instead can have the forms of another of these languages.
/// </summary>
internal static class ProgramFonts
{
    private static TextPainter? _regular, _semibold;
    private static string More => LocalizationService.CurrentCode switch { "ja" => ", Yu Gothic UI, Meiryo UI", "zh-Hans" => ", Microsoft YaHei UI", "ko" => ", Malgun Gothic", _ => "" };

    public static FontFamily Text { get; private set; } = new("Segoe UI");
    public static FontFamily Code { get; private set; } = new("Consolas");

    /// <summary>For lists that draw their rows themselves.</summary>
    public static TextPainter Regular => _regular ??= new TextPainter(Text, FontWeights.Normal);
    public static TextPainter Semibold => _semibold ??= new TextPainter(Text, FontWeights.SemiBold);

    /// <summary>Sets the fonts now and after every change of the language.</summary>
    public static void Start()
    {
        Use();
        LocalizationService.LanguageChanged += Use;
    }

    private static void Use()
    {
        (Text, Code) = (new FontFamily("Segoe UI" + More), new FontFamily("Cascadia Mono, Consolas" + More));
        (_regular, _semibold) = (null, null);
        var app = System.Windows.Application.Current;
        (app.Resources["TextFont"], app.Resources["CodeFont"]) = (Text, Code);
        foreach (Window window in app.Windows) Speak(window);
    }

    /// <summary>Tells a window its language, which also decides about the forms of signs.</summary>
    public static void Speak(Window window)
    {
        try { window.Language = XmlLanguage.GetLanguage(LocalizationService.Culture.IetfLanguageTag); }
        catch (ArgumentException) { }
    }
}
