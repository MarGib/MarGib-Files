using System;
using System.Collections.Generic;
using MarGibFiles.Books;
using MarGibFiles.Controls;

namespace MarGibFiles.Services;

/// <summary>How books and PDF files are read: remembered from one book to the next.</summary>
internal static class ReadingOptions
{
    public const int SmallestLetters = 13, LargestLetters = 32;

    /// <summary>An open book instead of pages one under another; two pages of it beside each other; the same place the next time.</summary>
    public static bool IsOpenBook, HasTwoPages = true, IsJustified = true, RemembersPlaces = true;
    public static int LetterSize = 18, Font;
    public static Fit BookFit, PdfFit;
    public static Turning Turning;

    /// <summary>The color of pages that somebody has chosen. Until then it is white, or night in a dark theme.</summary>
    public static string PaperId = "";

    public static PageLook Look => new(LetterSize, Font, IsJustified);
    public static Paper Paper => Array.Find(Paper.All, p => p.Id == PaperId) ?? (ThemeService.IsDark ? Paper.Night : Paper.White);

    public static event Action? Changed;
    public static void Save() => Changed?.Invoke();

    public static IEnumerable<string> Lines()
    {
        static string Flag(bool on) => on ? "1" : "0";
        return new[]
        {
            $"bookView={Flag(IsOpenBook)}", $"bookTwo={Flag(HasTwoPages)}", $"bookJustify={Flag(IsJustified)}", $"bookPlaces={Flag(RemembersPlaces)}", $"bookSize={LetterSize}", $"bookFont={Font}",
            $"bookZoom={BookFit}", $"pdfZoom={PdfFit}", $"bookTurn={(int)Turning}", $"bookColor={PaperId}"
        };
    }

    public static void Read(IReadOnlyDictionary<string, string> all)
    {
        string Text(string key) => all.TryGetValue(key, out string? text) ? text : "";
        bool Flag(string key, bool otherwise) => Text(key) switch { "1" => true, "0" => false, _ => otherwise };
        int? Number(string key, int most, int least = 0) => int.TryParse(Text(key), out int number) && number >= least && number <= most ? number : null;
        (IsOpenBook, HasTwoPages, IsJustified, RemembersPlaces) = (Flag("bookView", false), Flag("bookTwo", true), Flag("bookJustify", true), Flag("bookPlaces", true));
        (LetterSize, Font) = (Number("bookSize", LargestLetters, SmallestLetters) ?? 18, Number("bookFont", PageLook.Fonts.Length - 1) ?? 0);
        (BookFit, PdfFit) = (Fit.Read(Text("bookZoom")), Fit.Read(Text("pdfZoom")));
        (Turning, PaperId) = ((Turning)(Number("bookTurn", 2) ?? 0), Text("bookColor"));
    }
}
