using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>Names for copied files: [C] counts, [N] is the old name without its ending.</summary>
internal static class NewNames
{
    /// <summary>For one file the text is the whole name, for more only the part before the ending, which stays.</summary>
    /// <returns>Null when several files would get one name, as neither [C] nor [N] is there.</returns>
    public static List<string>? Of(string template, IReadOnlyList<string> names) => Of(template, names, null, names.Count == 1);

    /// <param name="areFolders">Folders have no ending.</param>
    /// <param name="isOne">Only one was chosen, so the text is its whole name.</param>
    public static List<string>? Of(string template, IReadOnlyList<string> names, IReadOnlyList<bool>? areFolders, bool isOne)
    {
        if (template.Trim().Length == 0) return names.ToList();
        if (!isOne && !template.Contains("[C]") && !template.Contains("[N]")) return null;
        int digits = Math.Max(2, names.Count.ToString(CultureInfo.InvariantCulture).Length);
        return names.Select((name, i) =>
        {
            var (stem, ending) = areFolders?[i] == true ? (name, "") : Parts(name);
            string text = !isOne && ending.Length > 0 && template.EndsWith(ending, StringComparison.OrdinalIgnoreCase) ? template.Substring(0, template.Length - ending.Length) : template;
            // In one pass, so marks inside an old name stay as they are
            return Regex.Replace(text, @"\[[CN]\]", m => m.Value == "[C]" ? (i + 1).ToString(CultureInfo.InvariantCulture).PadLeft(digits, '0') : stem) + (isOne ? "" : ending);
        }).ToList();
    }

    /// <summary>A dot at the front is no ending, and "photos.tar.gz" has a double one.</summary>
    public static (string Stem, string Ending) Parts(string name)
    {
        int dot = name.LastIndexOf('.');
        if (dot > 4 && name.Substring(0, dot).EndsWith(".tar", StringComparison.Ordinal)) dot -= 4;
        return dot > 0 ? (name.Substring(0, dot), name.Substring(dot)) : (name, "");
    }
}
