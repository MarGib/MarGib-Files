using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using MarGibFiles.Phone;

namespace MarGibFiles.Services;

/// <summary>The list of the user's projects in the sidebar. An entry of a kind that this version does not know stays in the file.</summary>
public sealed class Projects
{
    private const string Git = "git";
    private readonly string _file;
    private readonly List<(string Line, string? Path, string Name)> _entries = new();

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

    private static (string, string?, string) Read(string line)
    {
        var fields = JsonLine.Read(line);
        string? Word(string key) => fields != null && fields.TryGetValue(key, out var value) && value is string { Length: > 0 } word ? word : null;
        return Word("kind") == Git && Word("path") is { Length: > 2 } path && (path[1] == ':' || path.StartsWith(@"\\", StringComparison.Ordinal)) ? (line, path, Word("name") ?? NameOf(path)) : (line, null, "");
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
        _entries.Add((JsonLine.Write(("kind", Git), ("path", path), ("name", NameOf(path))), path, NameOf(path)));
        Save();
        return true;
    }

    /// <summary>Only from the list; the files stay.</summary>
    public void Remove(string path)
    {
        if (_entries.RemoveAll(e => Same(e.Path, path)) > 0) Save();
    }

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
