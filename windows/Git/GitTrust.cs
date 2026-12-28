using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace MarGibFiles.Git;

/// <summary>A program that Git would run, or a setting that the program does not know as harmless.</summary>
public sealed class GitFound
{
    /// <summary>A line of the settings, or the name of a hook.</summary>
    public string What = "";
    public string? Hook;

    /// <summary>The folder of another repository that has it.</summary>
    public string? Within;
}

/// <summary>
/// Git runs programs that are named in the settings of a repository, some of them for as little as a look at what has
/// changed. A folder from a ZIP file or a USB stick can bring such settings along. So Git is started without a
/// question only where all settings are known as harmless; elsewhere the user is shown what was found and asked once.
/// </summary>
public static class GitTrust
{
    /// <summary>Unusual settings. Only Git knows if they are of any use, so all of them are found.</summary>
    public static List<GitFound> Look(GitPlace place)
    {
        var shared = place.Config;
        var unusual = new List<string>(shared.Unusual);
        if (shared.Worktree is { } folder && !IsHere(place, folder)) unusual.Add("core.worktree = " + folder);
        if (shared.IsBare && place.Own != place.Root) unusual.Add("core.bare = true");
        string own = Path.Combine(place.Own, "config.worktree");
        if (File.Exists(own) || Directory.Exists(own))
        {
            var config = GitConfig.Parse(GitPlace.Read(own));
            if (config.Worktree != null) unusual.Add("core.worktree = " + config.Worktree);
            unusual.AddRange(config.Unusual);
        }
        return unusual.Select(what => new GitFound { What = what }).ToList();
    }

    private static bool IsHere(GitPlace place, string folder)
    {
        try { return GitPlace.Canonical(Path.GetFullPath(Path.Combine(place.Own, folder))) is { } path && path.Equals(GitPlace.Canonical(place.Root), StringComparison.OrdinalIgnoreCase); }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return false; }
    }

    /// <summary>Programs that Git runs before or after its work.</summary>
    public static List<GitFound> Hooks(GitPlace place)
    {
        string folder = Path.Combine(place.Common, "hooks");
        if (!Directory.Exists(folder)) return new();
        return Directory.GetFiles(folder).Where(f => !f.EndsWith(".sample", StringComparison.OrdinalIgnoreCase)).OrderBy(f => f, StringComparer.Ordinal)
            .Select(f => new GitFound { What = Path.GetFileName(f), Hook = f }).ToList();
    }

    /// <summary>Both for another repository that Git may enter on its way.</summary>
    internal static List<GitFound> LookNear(GitPlace place)
    {
        var found = Look(place);
        found.AddRange(Hooks(place));
        found.ForEach(f => f.Within = place.Root);
        return found;
    }
}

/// <summary>Repositories that the user trusts, with what was found in them at that time. Something new means a new question.</summary>
public sealed class GitTrusted
{
    private readonly string? _file;
    private readonly List<(string Sum, string Folder)> _list = new();

    /// <param name="file">Where the list is kept; null for a list that ends with the program.</param>
    public GitTrusted(string? file = null)
    {
        _file = file;
        try
        {
            if (file == null || !File.Exists(file)) return;
            foreach (string line in File.ReadAllLines(file))
                if (line.IndexOf('\t') is > 0 and var tab) _list.Add((line.Substring(0, tab), line.Substring(tab + 1)));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    public bool Has(GitPlace place, List<GitFound> found)
    {
        lock (_list)
            if (_list.Count == 0) return false;
        try
        {
            string sum = Sum(place, found);
            lock (_list) return _list.Any(x => x.Sum == sum);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    public void Add(GitPlace place, List<GitFound> found)
    {
        var entry = (Sum(place, found), place.Root);
        lock (_list)
        {
            if (!_list.Contains(entry)) _list.Add(entry);
            Save();
        }
    }

    /// <summary>For the list in the settings.</summary>
    public List<string> Folders
    {
        get { lock (_list) return _list.Select(x => x.Folder).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(x => x, StringComparer.CurrentCultureIgnoreCase).ToList(); }
    }

    public void Remove(string folder)
    {
        lock (_list)
        {
            _list.RemoveAll(x => x.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase));
            Save();
        }
    }

    private void Save()
    {
        if (_file == null) return;
        Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
        File.WriteAllLines(_file, _list.Select(x => x.Sum + "\t" + x.Folder));
    }

    /// <summary>Stands for the place, for the settings and for the contents of the hooks.</summary>
    private static string Sum(GitPlace place, List<GitFound> found)
    {
        using var sum = SHA256.Create();
        void Add(byte[] bytes)
        {
            sum.TransformBlock(BitConverter.GetBytes((long)bytes.Length), 0, 8, null, 0);
            sum.TransformBlock(bytes, 0, bytes.Length, null, 0);
        }
        void AddText(string text) => Add(Encoding.UTF8.GetBytes(text));

        AddText(place.Root.ToUpperInvariant());
        AddText(place.Common.ToUpperInvariant());
        foreach (var one in found)
        {
            AddText((one.Within ?? "").ToUpperInvariant());
            AddText(one.What);
            if (one.Hook != null) Add(File.ReadAllBytes(one.Hook));
        }
        sum.TransformFinalBlock(new byte[0], 0, 0);
        return BitConverter.ToString(sum.Hash!).Replace("-", "").ToLowerInvariant();
    }
}
