using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using MarGibFiles.Websites;

namespace MarGibFiles.Backups;

/// <summary>What became of the last copies into one cloud. Times are in UTC.</summary>
public sealed class BackupPage
{
    /// <summary>The last time when everything was copied.</summary>
    public DateTime Done;

    /// <summary>Since when it does not work, and why.</summary>
    public DateTime Failing;
    public string Why = "";

    /// <summary>The program of the cloud has said that everything is in the account.</summary>
    public bool IsSent;
}

/// <summary>When each cloud got its last copy. It stays between two runs of the program.</summary>
public sealed class BackupDiary
{
    private readonly string _file;
    private readonly Dictionary<string, BackupPage> _pages = new(StringComparer.Ordinal);
    private DateTime _told;

    public BackupDiary(string folder)
    {
        _file = Path.Combine(folder, "diary.txt");
        if (!File.Exists(_file)) return;
        foreach (string line in File.ReadAllLines(_file))
        {
            var f = line.Split(new[] { '\t' }, 5);
            if (f.Length < 2 || !long.TryParse(f[1], out long done)) continue;
            if (f[0] == "told") _told = new DateTime(done, DateTimeKind.Utc);
            else if (f.Length == 5 && long.TryParse(f[2], out long failing)) _pages[f[0]] = new BackupPage { Done = new DateTime(done, DateTimeKind.Utc), Failing = new DateTime(failing, DateTimeKind.Utc), IsSent = f[3] == "1", Why = f[4].Replace("\\n", "\n") };
        }
    }

    public BackupPage Of(BackupTarget target) => _pages.TryGetValue(target.Id, out var page) ? page : _pages[target.Id] = new BackupPage();

    /// <summary>Of all clouds, in the time of this computer; <see cref="DateTime.MinValue"/> before the first copy.</summary>
    public DateTime Last(Backup backup) => backup.Targets.Select(t => Of(t).Done).DefaultIfEmpty().Max() is { Ticks: > 0 } last ? last.ToLocalTime() : DateTime.MinValue;

    /// <param name="why">Empty when all went well.</param>
    public void Write(BackupTarget target, string why, DateTime now)
    {
        var page = Of(target);
        page.Why = why;
        if (why.Length == 0) (page.Done, page.Failing) = (now, default);
        else if (page.Failing == default) page.Failing = now;
        Save();
    }

    /// <summary>The user hears of it once a day at most: after three days without a copy, or when only a decision is missing.</summary>
    public bool IsWorthTelling(Backup backup, bool needsUser, DateTime now)
    {
        bool isLong = backup.Targets.Any(t => Of(t).Failing is { Ticks: > 0 } since && now - since >= TimeSpan.FromDays(3));
        if (!isLong && !needsUser || now - _told < TimeSpan.FromDays(1)) return false;
        _told = now;
        Save();
        return true;
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
        string part = _file + ".new";
        File.WriteAllLines(part, _pages.Select(p => string.Join("\t", p.Key, p.Value.Done.Ticks.ToString(CultureInfo.InvariantCulture), p.Value.Failing.Ticks.ToString(CultureInfo.InvariantCulture), p.Value.IsSent ? "1" : "0", p.Value.Why.Replace("\r", "").Replace("\n", "\\n")))
            .Append("told\t" + _told.Ticks.ToString(CultureInfo.InvariantCulture)), new UTF8Encoding(false));
        if (File.Exists(_file)) File.Replace(part, _file, null); else File.Move(part, _file);
    }
}

/// <summary>When a copy is due. The computer and its user come first.</summary>
public static class BackupTime
{
    public static readonly TimeSpan AfterStart = TimeSpan.FromMinutes(2), Quiet = TimeSpan.FromMinutes(10), Again = TimeSpan.FromHours(1);

    /// <param name="start">Of the program.</param>
    /// <param name="tried">When the last look by itself began.</param>
    /// <param name="changed">The last change in the folders; <see cref="DateTime.MinValue"/> when none was seen.</param>
    public static bool IsDue(Backup backup, BackupDiary diary, DateTime start, DateTime tried, DateTime changed, DateTime now)
    {
        if (!backup.IsApproved || backup.IsPaused || backup.When == BackupWhen.ByHand || backup.Targets.Count == 0 || now - start < AfterStart) return false;
        if (tried != default && now - tried < Again && !(backup.When == BackupWhen.AfterChanges && changed > tried)) return false;
        if (backup.When == BackupWhen.Daily) return backup.Targets.Any(t => diary.Of(t).Done.ToLocalTime().Date < now.ToLocalTime().Date);
        // What was changed while the program was closed is found by the first look
        if (tried < start) return true;
        return changed > tried ? now - changed >= Quiet : backup.Targets.Any(t => diary.Of(t).Failing != default);
    }

    public static bool IsBatteryLow => System.Windows.Forms.SystemInformation.PowerStatus is { PowerLineStatus: System.Windows.Forms.PowerLineStatus.Offline } power && power.BatteryLifePercent < 0.2;

    /// <summary>Every megabyte of this connection costs, as with a phone.</summary>
    public static bool IsMetered
    {
        get
        {
            const uint unlimited = 1;
            object? manager = null;
            try
            {
                manager = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"))!);
                ((INetworkCostManager)manager!).GetCost(out uint cost, IntPtr.Zero);
                return cost != 0 && (cost & unlimited) == 0;
            }
            catch (Exception ex) when (ex is COMException or InvalidCastException) { return false; }
            finally { if (manager != null) Marshal.ReleaseComObject(manager); }
        }
    }

    [ComImport, Guid("DCB00008-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface INetworkCostManager { void GetCost(out uint cost, IntPtr address); }
}

/// <summary>Sees that something was changed in the folders of a backup.</summary>
public sealed class BackupEyes : IDisposable
{
    private readonly List<FileSystemWatcher> _all = new();
    private long _last;

    public BackupEyes(Backup backup)
    {
        foreach (var source in backup.Sources)
        {
            try
            {
                var eye = new FileSystemWatcher(source.Path) { IncludeSubdirectories = true, InternalBufferSize = 1 << 16, NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size };
                void See(object sender, FileSystemEventArgs e)
                {
                    if (e.Name != null && !backup.Skip.HasWithin(e.Name.Replace('\\', '/'))) Interlocked.Exchange(ref _last, DateTime.UtcNow.Ticks);
                }
                eye.Changed += See;
                eye.Created += See;
                eye.Deleted += See;
                eye.Renamed += (s, e) => See(s, e);
                // Too much at once, so certainly something
                eye.Error += (_, _) => Interlocked.Exchange(ref _last, DateTime.UtcNow.Ticks);
                eye.EnableRaisingEvents = true;
                _all.Add(eye);
            }
            catch (Exception ex) when (ex is IOException or ArgumentException) { } // not there now; a look comes every day anyway
        }
    }

    public DateTime LastChange => new(Interlocked.Read(ref _last), DateTimeKind.Utc);
    public void Dispose() { foreach (var eye in _all) eye.Dispose(); }
}
