using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>Folders in which the user has been for a while. Only on this computer.</summary>
internal static class RecentFolders
{
    private const string File = "recent-folders.ini";
    private const int Most = 200;

    private sealed class Visits { public int Count; public DateTime Last; }

    private static Dictionary<string, Visits>? _all;
    private static bool _isChanged, _waits;

    /// <summary>Whether the user wants them to be remembered.</summary>
    public static bool IsOn { get; private set; } = true;

    private static Dictionary<string, Visits> All
    {
        get
        {
            if (_all != null) return _all;
            _all = new(StringComparer.OrdinalIgnoreCase);
            foreach (string[] p in OwnFiles.Read(File).Select(l => l.Split(new[] { '\t' }, 3)))
                if (p.Length == 3 && long.TryParse(p[0], out long time) && time is > 0 and < 100_000_000_000 && int.TryParse(p[1], out int count) && count > 0)
                    _all[p[2]] = new Visits { Count = count, Last = DateTimeOffset.FromUnixTimeSeconds(time).LocalDateTime };
            return _all;
        }
    }

    /// <summary>The last one first.</summary>
    public static List<(string Path, int Count, DateTime Last)> List => IsOn ? All.OrderByDescending(v => v.Value.Last).Select(v => (v.Key, v.Value.Count, v.Value.Last)).ToList() : new();

    public static void Visit(string path)
    {
        if (!IsOn || path.IndexOfAny(new[] { '\t', '\n' }) >= 0) return;
        if (!All.TryGetValue(path, out var visits))
        {
            if (All.Count >= Most) All.Remove(All.OrderBy(v => v.Value.Last).First().Key);
            All[path] = visits = new Visits();
        }
        visits.Count++;
        visits.Last = DateTime.Now;
        SaveLater();
    }

    public static void Forget(string path)
    {
        if (All.Remove(path)) SaveLater();
    }

    public static void Clear()
    {
        _all = new(StringComparer.OrdinalIgnoreCase);
        _isChanged = false;
        OwnFiles.Write(File, Array.Empty<string>());
    }

    public static void Switch(bool on)
    {
        if (IsOn && !on) Clear();
        IsOn = on;
    }

    private static async void SaveLater()
    {
        _isChanged = true;
        if (_waits) return;
        _waits = true;
        await Task.Delay(30_000);
        _waits = false;
        Save();
    }

    public static void Save()
    {
        if (!_isChanged) return;
        _isChanged = false;
        OwnFiles.Write(File, All.OrderByDescending(v => v.Value.Last).Select(v => $"{new DateTimeOffset(v.Value.Last).ToUnixTimeSeconds()}\t{v.Value.Count}\t{v.Key}"));
    }
}
