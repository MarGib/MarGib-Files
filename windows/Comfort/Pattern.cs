using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace MarGibFiles.Comfort;

/// <summary>
/// Which files are meant by "*.jpg; *.png; !copy*; &gt;10MB; &lt;7d". One of the names has to fit, and every limit, and no exclusion.
/// The rules are the same on all systems, and shared/comfort-cases.json holds them to it.
/// </summary>
internal sealed class Pattern
{
    private sealed class Rule
    {
        public bool IsExclusion, IsAge, IsOver;

        /// <summary>With stars and question marks; null for a limit.</summary>
        public string? Name;
        public double Limit;
    }

    private static readonly Dictionary<string, double> Sizes = new() { [""] = 1, ["B"] = 1, ["K"] = 1 << 10, ["KB"] = 1 << 10, ["M"] = 1 << 20, ["MB"] = 1 << 20, ["G"] = 1 << 30, ["GB"] = 1 << 30, ["T"] = 1L << 40, ["TB"] = 1L << 40 };
    private static readonly Dictionary<string, double> Ages = new() { ["H"] = 3600, ["D"] = 86400, ["W"] = 7 * 86400, ["Y"] = 365 * 86400 };

    private readonly List<Rule> _rules = new();
    private readonly bool _isFilter, _hasNames;

    /// <summary>The first piece that says nothing, such as "&gt;abc"; null when all is well.</summary>
    public string? Mistake { get; }

    public bool HasSize => _rules.Exists(r => r.Name == null && !r.IsAge);

    /// <param name="isFilter">A part of a name is enough, and a piece that is still being typed is left out.</param>
    public Pattern(string text, bool isFilter = false)
    {
        _isFilter = isFilter;
        foreach (var (isExclusion, isQuoted, piece) in Split(text))
        {
            var rule = Read(piece, isQuoted);
            if (rule == null) { Mistake ??= piece; continue; }
            rule.IsExclusion = isExclusion;
            _hasNames |= rule.Name != null && !isExclusion;
            _rules.Add(rule);
        }
    }

    /// <summary>Quotation marks switch off the meaning of ; ! &lt; &gt; inside them.</summary>
    private static IEnumerable<(bool IsExclusion, bool IsQuoted, string Text)> Split(string text)
    {
        var piece = new StringBuilder();
        bool isInside = false, isQuoted = false, startsQuoted = false;
        for (int i = 0; i <= text.Length; i++)
        {
            char c = i < text.Length ? text[i] : ';';
            if (c == '"')
            {
                startsQuoted |= !isInside && piece.ToString().Trim().Length == 0;
                (isInside, isQuoted) = (!isInside, true);
            }
            else if (i == text.Length || c == ';' && !isInside)
            {
                string whole = piece.ToString().Trim();
                bool isExclusion = !startsQuoted && whole.StartsWith("!", StringComparison.Ordinal);
                if (isExclusion) whole = whole.Substring(1).Trim();
                if (whole.Length > 0) yield return (isExclusion, isQuoted, whole);
                piece.Clear();
                isQuoted = startsQuoted = false;
            }
            else piece.Append(c);
        }
    }

    private Rule? Read(string piece, bool isQuoted)
    {
        if (!isQuoted && (piece[0] is '<' or '>'))
        {
            var m = Regex.Match(piece.Substring(1).Trim(), @"^([0-9]+(?:[.,][0-9]+)?)\s*([A-Za-z]*)\z");
            string unit = m.Groups[2].Value.ToUpperInvariant();
            bool isAge = Ages.TryGetValue(unit, out double one);
            if (!m.Success || !isAge && !Sizes.TryGetValue(unit, out one)) return null;
            double limit = double.Parse(m.Groups[1].Value.Replace(',', '.'), CultureInfo.InvariantCulture) * one;
            return new Rule { IsAge = isAge, IsOver = piece[0] == '>', Limit = isAge ? limit : Math.Floor(limit) };
        }
        string name = Whole(piece);
        if (name == "*.*") name = "*";
        if (_isFilter && name.IndexOfAny(Wild) < 0) name = "*" + name + "*";
        return new Rule { Name = name };
    }

    private static readonly char[] Wild = { '*', '?' };

    /// <summary>A letter and its mark can be kept as two signs, as macOS does.</summary>
    private static string Whole(string name) => name.IsNormalized(NormalizationForm.FormC) ? name : name.Normalize(NormalizationForm.FormC);

    /// <param name="size">Null when it is not known, as of a folder: then it is over no limit and under none.</param>
    /// <param name="age">In seconds.</param>
    public bool Fits(string name, long? size, double? age)
    {
        if (_rules.Count == 0) return _isFilter;
        name = Whole(name);
        bool hasName = !_hasNames;
        foreach (var rule in _rules)
        {
            bool fits = rule.Name != null ? Fits(rule.Name, name) : (rule.IsAge ? age : size) is { } value && (rule.IsOver ? value > rule.Limit : value < rule.Limit);
            if (rule.IsExclusion) { if (fits) return false; }
            else if (rule.Name != null) hasName |= fits;
            else if (!fits) return false;
        }
        return hasName;
    }

    /// <summary>A star is any number of signs, a question mark is one.</summary>
    private static bool Fits(string pattern, string name)
    {
        int p = 0, n = 0, star = -1, from = 0;
        while (n < name.Length)
        {
            if (p < pattern.Length && pattern[p] == '*') (star, from) = (p++, n);
            else if (p < pattern.Length && (pattern[p] == '?' || char.ToUpperInvariant(pattern[p]) == char.ToUpperInvariant(name[n]))) { p++; n++; }
            else if (star >= 0) (p, n) = (star + 1, ++from);
            else return false;
        }
        while (p < pattern.Length && pattern[p] == '*') p++;
        return p == pattern.Length;
    }
}
