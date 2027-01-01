using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles.Services;

/// <summary>New names from the preview: a file together with those that belong to it, and ideas for a name.</summary>
internal static class Naming
{
    private static readonly string[] Raw = { ".dng", ".cr2", ".cr3", ".nef", ".arw", ".orf", ".rw2", ".raf", ".raw", ".srw" }, Photo = { ".jpg", ".jpeg", ".heic", ".heif" };

    /// <summary>What programs and phones write next to a photo about it.</summary>
    private static readonly string[] Notes = { ".aae", ".xmp" };

    /// <summary>
    /// Files that belong to this one and lose their meaning when only it gets another name: subtitles of a film, changes
    /// made on a phone, the photo from the same shot as a raw one, and the film of a live photo.
    /// </summary>
    public static List<string> Companions(string path)
    {
        string ending = EndingOf(path), stem = Path.GetFileNameWithoutExtension(path), folder = Path.GetDirectoryName(path) ?? "";
        string kind = Models.FileEntryItem.KindOf(ending);
        var found = kind == "video" ? Subtitles.Beside(path) : new List<string>();
        IEnumerable<string> wanted;
        if (ending == ".mov") wanted = Photo.Concat(Notes);
        else if (Raw.Contains(ending)) wanted = Photo.Concat(Notes);
        else if (Photo.Contains(ending)) wanted = Raw.Concat(Notes).Append(".mov");
        else if (kind == "img") wanted = Notes;
        else return found;
        var others = DirectoryReader.TryRead(folder).Where(e => !e.IsDirectory && wanted.Contains(EndingOf(e.Name)) && Path.GetFileNameWithoutExtension(e.Name).Equals(stem, StringComparison.OrdinalIgnoreCase))
            .Select(e => Path.Combine(folder, e.Name)).OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
        // A film without a photo next to it has no notes either
        if (ending != ".mov" || others.Exists(p => Photo.Contains(EndingOf(p)))) found.AddRange(others);
        return found;
    }

    private static string EndingOf(string path) => Path.GetExtension(path).ToLowerInvariant();

    /// <summary>The same file under another stem. What follows the old stem stays, such as ".pl.srt".</summary>
    private static string WithStem(string path, string oldStem, string stem) => Path.Combine(Path.GetDirectoryName(path)!, stem + Path.GetFileName(path).Substring(oldStem.Length));

    /// <summary>What is typed, without spaces around it, dots at the end, and the ending that stands beside the field.</summary>
    public static string Clean(string typed, string ending)
    {
        typed = typed.Trim();
        if (ending.Length > 1 && typed.Length > ending.Length && typed.EndsWith(ending, StringComparison.OrdinalIgnoreCase)) typed = typed.Substring(0, typed.Length - ending.Length);
        return typed.TrimEnd('.', ' ');
    }

    /// <summary>Why Windows does not take this name; null when it does.</summary>
    public static string? ProblemOf(string stem, string ending)
    {
        if (stem.Length == 0) return T("Type a name.");
        if (stem.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) return T("A name cannot contain \\ / : * ? \" < > | or end with a dot.");
        // Names of devices, also with an ending
        string first = stem.Split('.')[0].TrimEnd().ToUpperInvariant();
        bool isDevice = first is "CON" or "PRN" or "AUX" or "NUL" || first.Length == 4 && (first.StartsWith("COM", StringComparison.Ordinal) || first.StartsWith("LPT", StringComparison.Ordinal)) && first[3] is >= '1' and <= '9' or '¹' or '²' or '³';
        return isDevice || (stem + ending).Length > 255 ? new Win32Exception(123).Message : null;
    }

    /// <summary>Gives a file and its companions another stem in one step of undo. When one name is taken, nothing changes.</summary>
    /// <returns>The new path of the file.</returns>
    public static string Rename(string path, string stem, IReadOnlyCollection<string> companions)
    {
        string name = Path.GetFileName(path), old = Path.GetFileNameWithoutExtension(path);
        var plan = new[] { path }.Concat(companions).Select(p => (From: p, To: WithStem(p, old, stem))).ToList();
        if (plan.Exists(p => !p.From.Equals(p.To, StringComparison.OrdinalIgnoreCase) && Exists(p.To))) throw new NameTakenException();
        var action = new UndoAction { Title = $"{T("Rename")}: {name} → {Path.GetFileName(plan[0].To)}" };
        foreach (var (from, to) in plan)
        {
            // The system itself refuses a name that was taken in this very moment
            if (!MoveFileExW(SafeCopy.Long(from), SafeCopy.Long(to), 0))
            {
                int error = Marshal.GetLastWin32Error();
                foreach (var step in Enumerable.Reverse(action.Steps)) MoveFileExW(SafeCopy.Long(step.To), SafeCopy.Long(step.From), 0);
                throw error is 80 or 183 ? new NameTakenException() : new IOException(new Win32Exception(error).Message, unchecked((int)0x80070000) | error);
            }
            action.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to });
        }
        HistoryService.Record(action);
        foreach (var step in action.Steps) Moved(step.From, step.To);
        return plan[0].To;
    }

    private static bool Exists(string path) => File.Exists(SafeCopy.Long(path)) || Directory.Exists(SafeCopy.Long(path));

    /// <summary>What the program remembers by the path follows the file.</summary>
    public static void Moved(string from, string to)
    {
        PlaybackPositions.Move(from, to);
        ProToolsService.MoveTag(from, to);
    }

    /// <summary>A program holds the file open.</summary>
    public static bool IsInUse(IOException e) => (e.HResult & 0xFFFF) is 32 or 33;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool MoveFileExW(string from, string to, int flags);

    // ── Ideas ──

    /// <summary>At most three ideas.</summary>
    /// <param name="before">The name that was given last.</param>
    /// <param name="day">Such as "2026-07-14".</param>
    public static List<string> Ideas(bool hasAuthor, string title, string artist, int track, string day, string before, string now)
    {
        var list = new List<string>();
        if (hasAuthor)
        {
            if (title.Length > 0 && artist.Length > 0) list.Add($"{artist} - {title}");
            if (title.Length > 0 && track > 0) list.Add($"{track:00} {title}");
        }
        else
        {
            if (before.Length > 0) list.Add(Following(before));
            list.Add(day);
        }
        return list.Select(Safe).Where(n => n.Length > 0 && n != now).Distinct().Take(3).ToList();
    }

    /// <summary>"Kreta 01" after "Kreta", and "Kreta 02" after "Kreta 01". The number keeps its zeros.</summary>
    public static string Following(string name)
    {
        int digits = name.Reverse().TakeWhile(c => c is >= '0' and <= '9').Count();
        return digits is 0 or > 9 ? name + " 01" : name.Substring(0, name.Length - digits) + (long.Parse(name.Substring(name.Length - digits)) + 1).ToString("D" + digits);
    }

    /// <summary>Signs that disks do not take become a dash.</summary>
    private static string Safe(string name)
    {
        var bad = Path.GetInvalidFileNameChars();
        string safe = new string(name.Select(c => bad.Contains(c) ? '-' : c).ToArray()).Trim(' ', '.');
        return safe.Length > 120 ? safe.Substring(0, 120) : safe;
    }

    /// <summary>A free name that begins like the wanted one: "Kreta 2".</summary>
    public static string FreeStem(string path, string stem, IReadOnlyCollection<string> companions)
    {
        string old = Path.GetFileNameWithoutExtension(path);
        return Enumerable.Range(2, 10_000).Select(n => $"{stem} {n}").FirstOrDefault(s => companions.Append(path).All(p => !Exists(WithStem(p, old, s)))) ?? stem;
    }
}

internal sealed class NameTakenException : IOException
{
    public NameTakenException() : base(T("A file with this name is already here.")) { }
}
