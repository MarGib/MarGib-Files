using System;
using System.Collections.Generic;
using System.Linq;
using MarGibFiles.Backups;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Controls;

/// <summary>A row in the lists of a backup: a file with its state in every cloud, or one of its versions.</summary>
internal sealed class BackupItem
{
    public string Path = "", Note = "";
    public bool HasBox, IsChosen;

    /// <summary>In the order of the clouds: a sign, a word and the color.</summary>
    public (string Sign, string Word, string Color)[] Cells = Array.Empty<(string, string, string)>();
    public BackupRow? Row;
    public BackupPiece? Piece;
    public (int Cloud, BackupStamp Stamp)? Version;

    public override string ToString() => string.Join(", ", new[] { Path, HasBox ? T(IsChosen ? "chosen|Git" : "not chosen|Git") : "", Note }.Concat(Cells.Select(c => c.Word)).Where(t => t.Length > 0));

    public static (string Sign, string Word, string Color) CellOf(BackupSurvey survey, BackupRow row, int n)
    {
        if (row.Cells.ElementAtOrDefault(n) is not { } cell) return n < survey.Clouds.Length && survey.Clouds[n] != BackupStop.None ? ("–", T("waits"), "TextSecondary") : ("–", "", "TextSecondary");
        if (cell.IsRefused) return ("!", T("name not accepted"), "AccentRed");
        return cell.State switch
        {
            WebState.Same => ("✓", T("the same|file"), "AccentGreen"),
            WebState.New => ("↑", T("new|file"), "AccentAmber"),
            WebState.Changed => ("↑", T("changed|file"), "AccentAmber"),
            WebState.DeletedHere => ("×", T("deleted here"), "TextSecondary"),
            WebState.OnlyThere => ("•", T("only there"), "TextSecondary"),
            WebState.Newer => ("!", T(cell.IsMaybe ? "may have changed" : "changed there"), "AccentRed"),
            WebState.DeletedThere or WebState.DeletedThereChangedHere => ("!", T("deleted there"), "AccentRed"),
            WebState.Both or WebState.DeletedHereChangedThere => ("!", T("changed there"), "AccentRed"),
            _ => ("!", T("they differ"), "AccentRed")
        };
    }
}

/// <summary>The names of the clouds over their columns.</summary>
internal sealed class BackupHead
{
    public IReadOnlyList<string> Names = Array.Empty<string>();
    public override string ToString() => string.Join(", ", Names);
}
