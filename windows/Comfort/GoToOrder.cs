using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;

namespace MarGibFiles.Comfort;

internal enum GoToKind { Bookmark, Tab, Folder, Project, Disk, Cloud, Server, Command }

/// <summary>A folder, a server or a command that "Go To…" can find.</summary>
internal sealed class GoToItem
{
    public GoToItem(GoToKind kind, string name, string path = "") => (Kind, Name, Path, PlainName, PlainPath) = (kind, name, path, GoToOrder.Plain(name), GoToOrder.Plain(path));

    public readonly GoToKind Kind;
    public readonly string Name, Path;

    /// <summary>Without marks and in small letters, made once and not with every letter that is typed.</summary>
    internal readonly string PlainName, PlainPath;

    public string Letter = "";
    public int Visits;

    /// <summary>Since the last visit; null without any.</summary>
    public double? Days;

    /// <summary>What is opened or done; anything the window needs.</summary>
    public object? Target;

    internal double Often => Days is not { } days ? 0 : Visits * (days <= 1 ? 4 : days <= 7 ? 2 : days <= 30 ? 1 : 0.5);
}

/// <summary>What fits the typed words, the best first. The rules are the same on all systems.</summary>
internal static class GoToOrder
{
    private const string Bent = "łŁøØđĐı", Straight = "lLoOdDi";

    /// <summary>Marks are dropped only from Latin letters: "й" and "ї" are letters of their own.</summary>
    internal static string Plain(string text)
    {
        if (text.Length == 0) return text;
        var plain = new StringBuilder(text.Length);
        foreach (char c in text.IsNormalized(NormalizationForm.FormC) ? text : text.Normalize(NormalizationForm.FormC))
        {
            if (c is >= '\u0300' and <= '\u036f') continue;
            int bent = c < '\u0080' ? -1 : Bent.IndexOf(c);
            plain.Append(bent >= 0 ? Straight[bent] : c is >= '\u00c0' and <= '\u024f' or >= '\u1e00' and <= '\u1eff' ? c.ToString().Normalize(NormalizationForm.FormD)[0] : c);
        }
        return plain.ToString().ToLowerInvariant();
    }

    /// <summary>0 the whole name, 1 its beginning, 2 the beginning of a word in it, 3 inside it, 4 only the path; null when it does not fit.</summary>
    private static int? Grade(string word, GoToItem item)
    {
        string name = item.PlainName;
        int at = name.IndexOf(word, StringComparison.Ordinal);
        if (at == 0) return name.Length == word.Length ? 0 : 1;
        if (at < 0) return item.PlainPath.IndexOf(word, StringComparison.Ordinal) >= 0 ? 4 : null;
        for (; at > 0; at = name.IndexOf(word, at + 1, StringComparison.Ordinal))
            if (char.IsWhiteSpace(name[at - 1]) || "._-()/\\".IndexOf(name[at - 1]) >= 0) return 2;
        return 3;
    }

    public static List<GoToItem> Find(string text, IReadOnlyList<GoToItem> items)
    {
        string[] words = Plain(text).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var found = new List<(int Worst, int Sum, int Kind, double Often, int Length, int Index)>();
        for (int i = 0; i < items.Count; i++)
        {
            var item = items[i];
            int worst = 0, sum = 0;
            if (words.Length == 1 && item.Letter.Length > 0 && Plain(item.Letter) == words[0]) worst = sum = -1;
            else foreach (string word in words)
            {
                if (Grade(word, item) is not { } grade) { worst = int.MaxValue; break; }
                (worst, sum) = (Math.Max(worst, grade), sum + grade);
            }
            if (worst < int.MaxValue) found.Add((worst, sum, item.Kind switch { GoToKind.Bookmark => 0, GoToKind.Command => 2, _ => 1 }, -item.Often, item.Path.Length, i));
        }
        found.Sort();
        return found.ConvertAll(f => items[f.Index]);
    }

    /// <summary>Where the typed words are in a name, to show them.</summary>
    public static List<(int Start, int Length)> Hits(string text, string name)
    {
        // Every sign of a name in one piece has one plain sign, so the places are the same
        string plain = Plain(name);
        var hits = new List<(int Start, int Length)>();
        if (plain.Length != name.Length) return hits;
        foreach (string word in Plain(text).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).OrderByDescending(w => w.Length))
        {
            int at = plain.IndexOf(word, StringComparison.Ordinal);
            if (at >= 0 && !hits.Exists(h => at < h.Start + h.Length && h.Start < at + word.Length)) hits.Add((at, word.Length));
        }
        hits.Sort();
        return hits;
    }
}
