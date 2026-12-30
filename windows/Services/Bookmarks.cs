using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace MarGibFiles.Services;

/// <summary>
/// Folders that the user has marked. Their own names and letters are in a second file, so that an older version of
/// the program, which knows only the paths, still reads the first one.
/// </summary>
internal static class Bookmarks
{
    private const string PathsFile = "bookmarks.ini", NamesFile = "bookmark-names.ini";
    private static List<string>? _paths;
    private static Dictionary<string, (string Name, string Letter)>? _names;

    /// <summary>A folder on a disk that is away now stays among them.</summary>
    public static IReadOnlyList<string> All => _paths ??= OwnFiles.Read(PathsFile).Where(x => x.Trim().Length > 0).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    private static Dictionary<string, (string Name, string Letter)> Names
    {
        get
        {
            if (_names != null) return _names;
            _names = new(StringComparer.OrdinalIgnoreCase);
            foreach (string[] p in OwnFiles.Read(NamesFile).Select(l => l.Split('\t')).Where(p => p.Length == 3)) _names[p[0]] = (p[1], p[2]);
            return _names;
        }
    }

    public static bool Has(string path) => All.Contains(path, StringComparer.OrdinalIgnoreCase);

    public static void Toggle(string path)
    {
        var list = All.ToList();
        if (list.RemoveAll(x => x.Equals(path, StringComparison.OrdinalIgnoreCase)) == 0) list.Add(path);
        OwnFiles.Write(PathsFile, _paths = list);
    }

    /// <summary>All at once, with a letter only where nobody has it.</summary>
    /// <returns>What puts everything back.</returns>
    public static Action AddAll(IEnumerable<(string Path, string Name, string Letter)> more)
    {
        var (paths, names) = (All.ToList(), new Dictionary<string, (string Name, string Letter)>(Names, StringComparer.OrdinalIgnoreCase));
        void Set(List<string> list, Dictionary<string, (string Name, string Letter)> own)
        {
            OwnFiles.Write(PathsFile, _paths = list);
            OwnFiles.Write(NamesFile, (_names = own).Select(n => $"{n.Key}\t{n.Value.Name}\t{n.Value.Letter}"));
        }
        var (allPaths, allNames) = (paths.ToList(), new Dictionary<string, (string Name, string Letter)>(names, StringComparer.OrdinalIgnoreCase));
        var known = new HashSet<string>(paths, StringComparer.OrdinalIgnoreCase);
        var letters = new HashSet<string>(names.Where(n => known.Contains(n.Key)).Select(n => n.Value.Letter), StringComparer.CurrentCultureIgnoreCase) { "" };
        foreach (var (path, name, letter) in more)
        {
            if (path.IndexOf('\t') >= 0 || !known.Add(path)) continue;
            allPaths.Add(path);
            allNames[path] = (name.Replace('\t', ' ').Trim(), letters.Add(letter) ? letter : "");
        }
        Set(allPaths, allNames);
        return () => Set(paths, names);
    }

    /// <summary>The name that the user gave it, or nothing.</summary>
    public static string OwnName(string path) => Names.TryGetValue(path, out var own) ? own.Name : "";
    public static string LetterOf(string path) => Names.TryGetValue(path, out var own) ? own.Letter : "";
    public static string NameOf(string path) => OwnName(path) is { Length: > 0 } own ? own : FolderName(path);

    public static string FolderName(string path) => Path.GetFileName(ArchivePlace.Shown(path).TrimEnd('\\', '/')) is { Length: > 0 } name ? name : path;

    /// <summary>Another bookmark that has the letter.</summary>
    public static string? OwnerOf(string letter, string except) =>
        letter.Length == 0 ? null : All.FirstOrDefault(p => !p.Equals(except, StringComparison.OrdinalIgnoreCase) && LetterOf(p).Equals(letter, StringComparison.CurrentCultureIgnoreCase));

    /// <summary>The letter is taken from the bookmark that had it.</summary>
    public static void Name(string path, string name, string letter)
    {
        if (path.IndexOf('\t') >= 0) return;
        if (OwnerOf(letter, path) is { } other) Names[other] = (OwnName(other), "");
        Names[path] = (name.Replace('\t', ' ').Trim(), letter.Trim().ToUpper());
        // What has no bookmark any more goes at the next change
        OwnFiles.Write(NamesFile, Names.Where(n => Has(n.Key) && n.Value != ("", "")).Select(n => $"{n.Key}\t{n.Value.Name}\t{n.Value.Letter}"));
    }
}
