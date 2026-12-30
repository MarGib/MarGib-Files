using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>What the Tab key adds to a path.</summary>
internal static class PathCompletion
{
    /// <summary>A path begins with a disk, a server of the network or the home folder; other text is looked for.</summary>
    public static bool IsPath(string text) => Regex.IsMatch(text, @"^([A-Za-z]:[\\/]|\\\\|~|/)");

    /// <summary>As much as all folders that fit have in common, with the letters from the disk; and those folders.</summary>
    /// <param name="typed">The last part of the path.</param>
    public static (string Text, List<string> Fitting) Complete(string typed, IEnumerable<string> folders)
    {
        var fit = folders.Where(f => f.StartsWith(typed, StringComparison.OrdinalIgnoreCase) && (typed.StartsWith(".", StringComparison.Ordinal) || !f.StartsWith(".", StringComparison.Ordinal)))
            .OrderBy(f => f, StringComparer.OrdinalIgnoreCase).ToList();
        if (fit.Count < 2) return (fit.Count == 1 ? fit[0] : typed, fit);
        int same = 0;
        while (fit.TrueForAll(f => f.Length > same && char.ToUpperInvariant(f[same]) == char.ToUpperInvariant(fit[0][same]))) same++;
        return (same > typed.Length ? fit[0].Substring(0, same) : typed, fit);
    }
}
