using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using MarGibFiles.Phone;

namespace MarGibFiles.Services;

/// <summary>What was chosen for a phone the last time.</summary>
internal sealed class PhoneSettings
{
    public WantedKind Kind;
    public PhoneLayout Layout;
    public bool IsSplit;
    public string Target = "";
    public List<string> Folders = new();

    private static string NamesFile => Path.Combine(PhoneTasks.Folder, "names.choice");

    /// <summary>How a phone is called, also when it is not connected.</summary>
    public static string NameOf(string serial)
    {
        try { return File.Exists(NamesFile) && JsonLine.Read(File.ReadAllText(NamesFile)) is { } names && names.TryGetValue(serial, out var name) ? name as string ?? "" : ""; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ""; }
    }

    public static void SaveName(string serial, string name)
    {
        if (NameOf(serial) == name) return;
        try
        {
            Directory.CreateDirectory(PhoneTasks.Folder);
            var names = File.Exists(NamesFile) ? JsonLine.Read(File.ReadAllText(NamesFile)) ?? new() : new Dictionary<string, object>();
            names[serial] = name;
            File.WriteAllText(NamesFile, JsonLine.Write(names.Select(n => (n.Key, (object?)n.Value)).ToArray()));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    private static string FileOf(string serial) => Path.Combine(PhoneTasks.Folder, PhoneJournal.SumOf(serial).Substring(0, 16) + ".choice");

    public static PhoneSettings Load(string serial)
    {
        try
        {
            if (File.Exists(FileOf(serial)) && JsonLine.Read(File.ReadAllText(FileOf(serial))) is { } line)
            {
                string Text(string key) => line.TryGetValue(key, out var v) && v is string s ? s : "";
                return new PhoneSettings
                {
                    Kind = Enum.TryParse(Text("kind"), out WantedKind kind) ? kind : WantedKind.All, Layout = Enum.TryParse(Text("layout"), out PhoneLayout layout) ? layout : PhoneLayout.YearAndMonth,
                    IsSplit = line.TryGetValue("split", out var split) && split is true, Target = Text("target"), Folders = Text("folders").Split('\n').Where(f => f.Length > 0).ToList()
                };
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return new PhoneSettings();
    }

    public static void Save(string serial, PhoneSettings s)
    {
        try
        {
            Directory.CreateDirectory(PhoneTasks.Folder);
            File.WriteAllText(FileOf(serial), JsonLine.Write(("kind", s.Kind.ToString()), ("layout", s.Layout.ToString()), ("split", s.IsSplit), ("target", s.Target), ("folders", string.Join("\n", s.Folders))));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}
