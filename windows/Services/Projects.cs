using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using MarGibFiles.Backups;
using MarGibFiles.Phone;
using MarGibFiles.Websites;

namespace MarGibFiles.Services;

/// <summary>The list of the user's projects in the sidebar. An entry of a kind that this version does not know stays in the file.</summary>
public sealed class Projects
{
    private const string Git = "git";
    private readonly string _file;
    private readonly List<(string Line, string? Path, string Name, object? Own)> _entries = new();

    /// <param name="file">A list in JSON with one entry in each line.</param>
    public Projects(string file)
    {
        _file = file;
        try
        {
            if (!File.Exists(file)) return;
            foreach (string line in File.ReadAllLines(file).Select(l => l.Trim().TrimEnd(',')).Where(l => l.StartsWith("{", StringComparison.Ordinal))) _entries.Add(Read(line));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    private static (string, string?, string, object?) Read(string line)
    {
        if (Website.FromLine(line) is { } site) return (line, null, "", site);
        if (Backup.FromLine(line) is { } backup) return (line, null, "", backup);
        var fields = JsonLine.Read(line);
        string? Word(string key) => fields != null && fields.TryGetValue(key, out var value) && value is string { Length: > 0 } word ? word : null;
        return Word("kind") == Git && Word("path") is { Length: > 2 } path && (path[1] == ':' || path.StartsWith(@"\\", StringComparison.Ordinal)) ? (line, path, Word("name") ?? NameOf(path), null) : (line, null, "", null);
    }

    private static string NameOf(string path) => Path.GetFileName(path.TrimEnd('\\')) is { Length: > 0 } name ? name : path;

    /// <summary>Repositories, in the order in which they came.</summary>
    public List<(string Path, string Name)> List => _entries.Where(e => e.Path != null).Select(e => (e.Path!, e.Name)).ToList();

    private static bool Same(string? a, string b) => a != null && a.TrimEnd('\\').Equals(b.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
    public bool Has(string path) => _entries.Any(e => Same(e.Path, path));

    /// <returns>Whether it was not there yet.</returns>
    public bool Add(string path)
    {
        if (Has(path)) return false;
        _entries.Add((JsonLine.Write(("kind", Git), ("path", path), ("name", NameOf(path))), path, NameOf(path), null));
        Save();
        return true;
    }

    /// <summary>Only from the list; the files stay.</summary>
    public void Remove(string path)
    {
        if (_entries.RemoveAll(e => Same(e.Path, path)) > 0) Save();
    }

    // ── Websites ──

    public List<Website> Websites => _entries.Select(e => e.Own).OfType<Website>().ToList();

    /// <summary>A new one goes to the end, and a known one is replaced.</summary>
    public void Put(Website site)
    {
        int at = _entries.FindIndex(e => (e.Own as Website)?.Id == site.Id);
        if (at < 0) _entries.Add((site.Write(), null, "", site)); else _entries[at] = (site.Write(), null, "", site);
        Save();
    }

    public void Remove(Website site) { if (_entries.RemoveAll(e => (e.Own as Website)?.Id == site.Id) > 0) Save(); }

    // ── Backups ──

    public List<Backup> Backups => _entries.Select(e => e.Own).OfType<Backup>().ToList();

    public void Put(Backup backup)
    {
        int at = _entries.FindIndex(e => (e.Own as Backup)?.Id == backup.Id);
        if (at < 0) _entries.Add((backup.Write(), null, "", backup)); else _entries[at] = (backup.Write(), null, "", backup);
        Save();
    }

    public void Remove(Backup backup) { if (_entries.RemoveAll(e => (e.Own as Backup)?.Id == backup.Id) > 0) Save(); }

    private void Save()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
            string part = _file + ".new";
            File.WriteAllText(part, "[\n" + string.Join(",\n", _entries.Select(e => e.Line)) + "\n]\n", new UTF8Encoding(false));
            if (File.Exists(_file)) File.Replace(part, _file, null); else File.Move(part, _file);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it stays until the end of the program
    }
}
