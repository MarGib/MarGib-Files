using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>
/// Small lists that the program keeps for itself. They are written beside the window, as a busy disk can hold a write for a second,
/// and through a second file, so a power cut leaves the old list or the new one.
/// </summary>
internal static class OwnFiles
{
    internal static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles");

    /// <summary>What still waits for the disk; null is a file that is to go.</summary>
    private static readonly Dictionary<string, string[]?> Waiting = new();
    private static readonly object Writing = new();

    public static string[] Read(string name)
    {
        lock (Waiting) if (Waiting.TryGetValue(name, out var lines)) return lines ?? Array.Empty<string>();
        try { return File.ReadAllLines(Path.Combine(Folder, name)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return Array.Empty<string>(); }
    }

    /// <summary>An empty list removes the file.</summary>
    public static void Write(string name, IEnumerable<string> lines)
    {
        string[] all = lines.ToArray();
        lock (Waiting) Waiting[name] = all.Length == 0 ? null : all;
        _ = Task.Run(Flush);
    }

    /// <summary>Returns when all is on the disk.</summary>
    public static void Flush()
    {
        lock (Writing)
            while (true)
            {
                KeyValuePair<string, string[]?> next;
                lock (Waiting)
                {
                    if (Waiting.Count == 0) return;
                    next = Waiting.First();
                }
                string path = Path.Combine(Folder, next.Key);
                try
                {
                    if (next.Value == null) File.Delete(path);
                    else
                    {
                        Directory.CreateDirectory(Folder);
                        File.WriteAllLines(path + ".new", next.Value, new UTF8Encoding(false));
                        if (File.Exists(path)) File.Replace(path + ".new", path, null); else File.Move(path + ".new", path);
                    }
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                lock (Waiting) if (Waiting.TryGetValue(next.Key, out var now) && ReferenceEquals(now, next.Value)) Waiting.Remove(next.Key);
            }
    }
}
