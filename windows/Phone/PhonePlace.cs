using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

namespace MarGibFiles.Phone;

/// <summary>Where a copy goes.</summary>
public static class PhonePlace
{
    private static readonly string[] Reserved = { "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9" };

    /// <summary>A name from a phone is only a name: it can never lead to another folder, and Windows has to accept it.</summary>
    public static string SafeName(string name)
    {
        var safe = new StringBuilder();
        foreach (char c in name) safe.Append(c < ' ' || "<>:\"/\\|?*".IndexOf(c) >= 0 ? '_' : c);
        string text = safe.ToString();
        try { text = text.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { text = new string(text.Select(c => char.IsSurrogate(c) ? '_' : c).ToArray()); }
        text = text.TrimEnd(' ', '.');
        if (text.Trim('.', ' ').Length == 0) return "_";
        if (text.Length > 200) text = text.Substring(0, 180) + (Path.GetExtension(text) is { Length: < 20 } end ? end : "");
        string stem = text.Split('.')[0].TrimEnd();
        return Reserved.Contains(stem, StringComparer.OrdinalIgnoreCase) ? "_" + text : text;
    }

    /// <summary>The folder for videos: one that another computer or an older version has already made there, so that there are never two.</summary>
    public static string VideosFolderIn(string target, string name) =>
        new[] { name, "Filmy", "Videos", "Wideo", "Films" }.FirstOrDefault(n => Directory.Exists(Path.Combine(target, n))) ?? name;

    /// <summary>The folder, from the target one, without the name.</summary>
    public static string FolderOf(PhoneJob job, PhoneFile file, DateTime taken)
    {
        string kind = file.IsFilm ? job.VideosFolder : job.PhotosFolder;
        string date = job.Layout switch
        {
            PhoneLayout.YearAndMonth or PhoneLayout.Month or PhoneLayout.Year when taken == DateTime.MinValue => SafeName(job.NoDateFolder),
            PhoneLayout.YearAndMonth => taken.ToString(@"yyyy\\yyyy-MM", CultureInfo.InvariantCulture),
            PhoneLayout.Month => taken.ToString("yyyy-MM", CultureInfo.InvariantCulture),
            PhoneLayout.Year => taken.ToString("yyyy", CultureInfo.InvariantCulture),
            PhoneLayout.AsOnPhone => string.Join("\\", file.Folder.Split('/').Where(p => p.Length > 0).Select(SafeName)),
            PhoneLayout.FromPanel => string.Join("\\", file.Folder.Substring(Math.Min(file.Folder.Length, job.BaseFolder?.Length ?? 0)).Split('/').Where(p => p.Length > 0).Select(SafeName)),
            _ => ""
        };
        return kind.Length == 0 ? date : date.Length == 0 ? SafeName(kind) : SafeName(kind) + "\\" + date;
    }

    public static string Numbered(string folder, string name, int n)
    {
        string end = Path.GetExtension(name), stem = Path.GetFileNameWithoutExtension(name);
        string full = n == 0 ? name : $"{stem} ({n}){end}";
        return folder.Length == 0 ? full : folder + "\\" + full;
    }

    /// <summary>For comparing names: without a number that this program added, and without the difference of capital letters.</summary>
    public static string KeyOf(string name)
    {
        string end = Path.GetExtension(name), stem = Path.GetFileNameWithoutExtension(name);
        try { return (stem + end).Normalize(NormalizationForm.FormC).ToUpperInvariant(); }
        catch (ArgumentException) { return (stem + end).ToUpperInvariant(); }
    }

    public static string? KeyWithoutNumber(string name)
    {
        string end = Path.GetExtension(name), stem = Path.GetFileNameWithoutExtension(name);
        int at = stem.LastIndexOf(" (", StringComparison.Ordinal);
        return at > 0 && stem.EndsWith(")", StringComparison.Ordinal) && int.TryParse(stem.Substring(at + 2, stem.Length - at - 3), NumberStyles.None, CultureInfo.InvariantCulture, out _) ? KeyOf(stem.Substring(0, at) + end) : null;
    }
}
