using System.ComponentModel;
using System.IO;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Backups;

/// <summary>What stands in the way of a file or of a whole cloud.</summary>
public enum BackupStop { None, ChangedThere, ChangedHere, Busy, Denied, Full, NoCloud, Emptied, OtherPassword, BadName, Gone, OnlyInCloud, Other }

/// <summary>One file in one cloud.</summary>
public sealed class BackupCell
{
    public WebState State;

    /// <summary>With the size that the file has there, so after it was encrypted.</summary>
    public There? There;

    /// <summary>The content is not on this computer, so it is not read without a wish of the user.</summary>
    public bool IsFar;

    /// <summary>Only the time is another one, and the content was not looked at.</summary>
    public bool IsMaybe;

    /// <summary>The cloud does not take such a name.</summary>
    public bool IsRefused;

    public bool IsToCopy => !IsRefused && State is WebState.New or WebState.Changed;
    public bool NeedsDecision => State is WebState.Newer or WebState.Both or WebState.DeletedThere or WebState.DeletedThereChangedHere or WebState.DeletedHereChangedThere or WebState.Differs;
}

public enum BackupGroup { ToCopy, ChangedThere, DeletedHere, OnlyThere, Same }

/// <summary>A file, and how it is in every cloud.</summary>
public sealed class BackupRow
{
    /// <summary>The name of a source and the path in it, with slashes.</summary>
    public string Path = "";
    public (long Size, DateTime Time)? Here;

    /// <summary>In the order of the clouds; null for a cloud that could not be looked into.</summary>
    public BackupCell?[] Cells = Array.Empty<BackupCell?>();

    /// <summary>What needs the user comes first.</summary>
    public BackupGroup Group => Cells.Any(c => c?.NeedsDecision == true) ? BackupGroup.ChangedThere
        : Cells.Any(c => c?.IsToCopy == true) ? BackupGroup.ToCopy
        : Cells.Any(c => c?.State == WebState.DeletedHere) ? BackupGroup.DeletedHere
        : Cells.Any(c => c?.State == WebState.OnlyThere) ? BackupGroup.OnlyThere : BackupGroup.Same;
}

/// <summary>What a look has found in all folders and clouds.</summary>
public sealed class BackupSurvey
{
    /// <summary>Only files that are not the same everywhere.</summary>
    public readonly List<BackupRow> Rows = new();
    public int Files, Same;
    public long Size;

    /// <summary>Why a cloud is left out this time, in the order of the clouds.</summary>
    public BackupStop[] Clouds = Array.Empty<BackupStop>();

    /// <summary>Files of this computer that are not in a cloud as they are here, for any reason, in the order of the clouds.</summary>
    public int[] Missing = Array.Empty<int>();

    /// <summary>Sources that are not there, or that are empty all at once. Nothing is said about their files.</summary>
    public readonly List<BackupSource> Away = new();
    public readonly List<string> Skipped = new(), Links = new(), Closed = new(), Secrets = new(), OnlyInCloud = new(), Refused = new();

    /// <summary>So many files are different at once that the user should look first.</summary>
    public BackupAlarm? Alarm;
    public DateTime At = DateTime.Now;

    /// <summary>All folders and all clouds were there.</summary>
    public bool IsWhole => Away.Count == 0 && Clouds.All(c => c == BackupStop.None);

    /// <summary>And every cloud has every file.</summary>
    public bool IsCopied => IsWhole && Missing.All(n => n == 0);

    public int ToCopy => Rows.Sum(r => r.Cells.Count(c => c?.IsToCopy == true));
    public int ToDecide => Rows.Count(r => r.Group == BackupGroup.ChangedThere);
    public long SizeToCopy(int cloud) => Rows.Where(r => r.Cells[cloud]?.IsToCopy == true).Sum(r => r.Here!.Value.Size);
}

/// <param name="ending">A new ending of the names, or empty when the files were only changed.</param>
public sealed class BackupAlarm
{
    public BackupAlarm(int files, int of, string ending) => (Files, Of, Ending) = (files, of, ending);
    public readonly int Files, Of;
    public readonly string Ending;
}

/// <summary>Compares the folders with their copies. The record of the last copy tells on which side a file was changed.</summary>
public static class BackupLook
{
    private const int Many = 20;

    /// <summary>Some disks and clouds keep the time only to two seconds.</summary>
    public static bool IsNear(DateTime a, DateTime b) => Math.Abs((a - b).Ticks) <= 2 * TimeSpan.TicksPerSecond;

    private readonly struct Found
    {
        public Found(string path, DirectoryEntry e) => (Path, Size, Time, IsFar) = (path, e.Size, e.ModifiedUtc, e.IsCloudOnly);
        public readonly string Path;
        public readonly long Size;
        public readonly DateTime Time;
        public readonly bool IsFar;
    }

    /// <summary>Two different records can only differ in capital letters after a file got another name; the later one counts.</summary>
    private static Dictionary<string, Sent> RecordOf(WebBooks books)
    {
        var all = new Dictionary<string, Sent>(StringComparer.OrdinalIgnoreCase);
        foreach (var s in books.AllSent) if (!all.TryGetValue(s.Key, out var other) || other.At < s.Value.At) all[s.Key] = s.Value;
        return all;
    }

    /// <param name="progress">Gets the number of files so far.</param>
    public static BackupSurvey Survey(Backup backup, IReadOnlyList<WebBooks> books, Action<int>? progress = null, CancellationToken cancel = default)
    {
        var survey = new BackupSurvey { Clouds = new BackupStop[backup.Targets.Count], Missing = new int[backup.Targets.Count] };
        var records = books.Select(RecordOf).ToList();
        var mine = LookHere(backup, survey, records, progress, cancel);
        survey.Files = mine.Count;
        survey.Size = mine.Values.Sum(f => f.Size);
        var theirs = new Dictionary<string, Found>?[backup.Targets.Count];
        for (int i = 0; i < theirs.Length; i++) theirs[i] = LookThere(backup, i, survey, records[i], progress, cancel);

        var hidden = new HashSet<string>(survey.Closed.Concat(survey.Links).Concat(survey.OnlyInCloud).Concat(survey.Away.Select(s => s.Name)).Select(WebNames.KeyOf), StringComparer.OrdinalIgnoreCase);
        var keys = new HashSet<string>(mine.Keys, StringComparer.OrdinalIgnoreCase);
        foreach (var there in theirs) if (there != null) keys.UnionWith(there.Keys);
        for (int i = 0; i < theirs.Length; i++) if (theirs[i] != null) keys.UnionWith(records[i].Keys);
        var refreshed = theirs.Select(_ => new List<Sent>()).ToList();
        foreach (string key in keys)
        {
            cancel.ThrowIfCancellationRequested();
            if (IsHidden(key)) continue;
            Found? here = mine.TryGetValue(key, out var m) ? m : null;
            var row = new BackupRow { Path = here?.Path ?? "", Here = here is { } h ? (h.Size, h.Time) : null, Cells = new BackupCell?[theirs.Length] };
            string sum = "";
            for (int i = 0; i < theirs.Length; i++)
            {
                if (theirs[i] == null) continue;
                Found? its = theirs[i]!.TryGetValue(key, out var t) ? t : null;
                var last = records[i].TryGetValue(key, out var s) ? s : null;
                if (here == null && its == null) { if (last != null) books[i].Forget(WebNames.KeyOf(last.PathHere)); continue; }
                if (row.Path.Length == 0) row.Path = its?.Path ?? last?.PathHere ?? key;
                row.Cells[i] = CellOf(backup, i, here, its, last, ref sum, refreshed[i], cancel);
                if (row.Cells[i]!.IsToCopy && !Takes(backup.Targets[i].Service, backup.Folder + "/" + row.Path + (backup.IsEncrypted ? Encryption.Extension : "")))
                {
                    row.Cells[i]!.IsRefused = true;
                    survey.Refused.Add(row.Path + "\t" + backup.Targets[i].Name);
                }
                if (here != null && row.Cells[i]!.State != WebState.Same) survey.Missing[i]++;
            }
            if (row.Group != BackupGroup.Same) survey.Rows.Add(row); else if (here != null && !row.Cells.Any(c => c?.IsRefused == true)) survey.Same++;
        }
        for (int i = 0; i < refreshed.Count; i++) books[i].Remember(refreshed[i]);
        survey.Rows.Sort((a, b) => StringComparer.CurrentCultureIgnoreCase.Compare(a.Path, b.Path));
        survey.Alarm = AlarmOf(survey, records);
        return survey;

        bool IsHidden(string key)
        {
            if (hidden.Count == 0) return false;
            for (string at = key; at.Length > 0; at = WebNames.FolderOf(at)) if (hidden.Contains(at)) return true;
            return false;
        }
    }

    // ── Here ──

    private static Dictionary<string, Found> LookHere(Backup backup, BackupSurvey survey, List<Dictionary<string, Sent>> records, Action<int>? progress, CancellationToken cancel)
    {
        var all = new Dictionary<string, Found>(StringComparer.OrdinalIgnoreCase);
        foreach (var source in backup.Sources)
        {
            int before = all.Count;
            if (!Directory.Exists(SafeCopy.Long(source.Path))) { survey.Away.Add(source); continue; }
            var left = new Stack<string>();
            left.Push("");
            while (left.Count > 0)
            {
                cancel.ThrowIfCancellationRequested();
                string folder = left.Pop();
                List<DirectoryEntry> entries;
                try { entries = DirectoryReader.Read(Path.Combine(source.Path, folder.Replace('/', '\\'))); }
                catch (Win32Exception) { survey.Closed.Add(WebNames.Join(source.Name, folder)); continue; }
                foreach (var e in entries)
                {
                    string path = WebNames.Join(folder, e.Name), shown = source.Name + "/" + path, key = WebNames.KeyOf(shown);
                    if (backup.Skip.Has(path)) survey.Skipped.Add(shown);
                    else if (Skip.HoldsPasswords(path)) { survey.Secrets.Add(shown); if (backup.CopiesSecrets != true) survey.Closed.Add(shown); else if (e.IsDirectory) left.Push(path); else all[key] = new Found(shown, e); }
                    else if (e.IsLink) survey.Links.Add(shown);
                    else if (e.IsDirectory) left.Push(path);
                    else if (e.IsCloudOnly) survey.OnlyInCloud.Add(shown);
                    else all[key] = new Found(shown, e);
                }
                progress?.Invoke(all.Count);
            }
            // A disk that was taken away can leave an empty folder behind
            if (all.Count == before && records.Exists(r => r.Keys.Any(k => k.StartsWith(source.Name + "/", StringComparison.OrdinalIgnoreCase)))) survey.Away.Add(source);
        }
        return all;
    }

    // ── There ──

    private static Dictionary<string, Found>? LookThere(Backup backup, int which, BackupSurvey survey, Dictionary<string, Sent> record, Action<int>? progress, CancellationToken cancel)
    {
        var target = backup.Targets[which];
        string top = backup.BaseOf(target);
        // Reading from an account over the net takes long, so a few files have to do there
        int asked = 0, most = target.IsDisk ? 3 : int.MaxValue;
        var all = new Dictionary<string, Found>(StringComparer.OrdinalIgnoreCase);
        var left = new Stack<string>();
        if (!Directory.Exists(SafeCopy.Long(target.Path))) { survey.Clouds[which] = BackupStop.NoCloud; return null; }
        if (Directory.Exists(SafeCopy.Long(top))) left.Push("");
        while (left.Count > 0)
        {
            cancel.ThrowIfCancellationRequested();
            string folder = left.Pop();
            List<DirectoryEntry> entries;
            try { entries = DirectoryReader.Read(Path.Combine(top, folder.Replace('/', '\\'))); }
            // Nothing is known about what lies there, so nothing is done with this cloud
            catch (Win32Exception) { survey.Clouds[which] = Directory.Exists(SafeCopy.Long(target.Path)) ? BackupStop.Denied : BackupStop.NoCloud; return null; }
            foreach (var e in entries)
            {
                string path = WebNames.Join(folder, e.Name);
                if (folder.Length == 0 && (!e.IsDirectory || e.Name.Equals(backup.Earlier, StringComparison.OrdinalIgnoreCase))) continue;
                if (e.IsDirectory) { if (!e.IsLink) left.Push(path); continue; }
                if (e.Name.EndsWith(SafeCopy.PartSuffix, StringComparison.OrdinalIgnoreCase) || e.Name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                if (backup.IsEncrypted)
                {
                    if (!path.EndsWith(Encryption.Extension, StringComparison.OrdinalIgnoreCase)) continue;
                    string sealedFile = Path.Combine(top, path.Replace('/', '\\'));
                    path = path.Substring(0, path.Length - Encryption.Extension.Length);
                    if (!e.IsCloudOnly && !record.ContainsKey(WebNames.KeyOf(path)) && asked++ < most)
                        try { if (Encryption.SaltOf(sealedFile) is { } salt && salt != backup.Salt) { survey.Clouds[which] = BackupStop.OtherPassword; return null; } }
                        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } // it will be told when it is to be replaced
                }
                all[WebNames.KeyOf(path)] = new Found(path, e);
            }
            progress?.Invoke(all.Count);
        }
        // An account that was emptied, or a folder that its program has not filled yet
        if (all.Count == 0 && record.Values.Any(s => s.There.Size >= 0)) { survey.Clouds[which] = BackupStop.Emptied; return null; }
        // What is not to be copied any more is not looked at there either
        foreach (string key in all.Keys.Where(k => k.IndexOf('/') is > 0 and var at && IsLeftOut(backup, k.Substring(at + 1))).ToList()) all.Remove(key);
        foreach (string key in record.Keys.Where(k => k.IndexOf('/') is > 0 and var at && (IsLeftOut(backup, k.Substring(at + 1)) || backup.PathHere(k) == null)).ToList()) record.Remove(key);
        return all;
    }

    private static bool IsLeftOut(Backup backup, string path) => backup.Skip.HasWithin(path) || backup.CopiesSecrets != true && Skip.HoldsPasswords(path);

    // ── Both ──

    private static BackupCell CellOf(Backup backup, int which, Found? here, Found? its, Sent? last, ref string sum, List<Sent> refreshed, CancellationToken cancel)
    {
        var target = backup.Targets[which];
        var cell = new BackupCell { There = its is { } i ? new There(i.Size, i.Time, i.Time, 0) : null, IsFar = its?.IsFar == true || target.IsDisk };
        bool isEqual = here is { } a && its is { } b && b.Size == (backup.IsEncrypted ? Encryption.SizeOf(a.Size) : a.Size) && IsNear(a.Time, b.Time);
        if (last == null)
        {
            cell.State = here == null ? WebState.OnlyThere : its == null ? WebState.New : isEqual ? WebState.Same : WebState.Differs;
            // Copied before by another computer, or before this one was installed anew
            if (isEqual) Refresh("");
            return cell;
        }
        bool isMine = here == null ? last.Size >= 0 : last.Size != here.Value.Size || !IsNear(here.Value.Time, last.Time) && !HasSameContent(ref sum);
        bool isTheirs = its == null ? last.There.Size >= 0 : last.There.Size != its.Value.Size || !IsNear(its.Value.Time, last.There.Time) && !IsSameThere();
        cell.State = (isMine, isTheirs) switch
        {
            (false, false) => WebState.Same,
            (true, false) => here == null ? WebState.DeletedHere : its == null ? WebState.New : WebState.Changed,
            (false, true) => its == null ? WebState.DeletedThere : here == null ? WebState.OnlyThere : WebState.Newer,
            _ => here == null ? WebState.DeletedHereChangedThere : its == null ? WebState.DeletedThereChangedHere : isEqual ? WebState.Same : WebState.Both
        };
        if (cell.State == WebState.Same && here != null && its != null && !last.IsBack && (!IsNear(here.Value.Time, last.Time) || !IsNear(its.Value.Time, last.There.Time) || isMine)) Refresh(isMine ? "" : last.Sum);
        return cell;

        // Often only the time is another one, as after unpacking or after Git
        bool HasSameContent(ref string known)
        {
            if (last.Sum.Length == 0) return false;
            try
            {
                if (known.Length == 0) known = WebCompare.SumOf(backup.PathHere(here!.Value.Path)!, cancel);
                return known == last.Sum.Split(':')[0];
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
        }

        bool IsSameThere()
        {
            if (last.Sum.Length == 0 || cell.IsFar) { cell.IsMaybe = true; return false; }
            try { return last.Sum == (backup.IsEncrypted ? last.Sum.Split(':')[0] + ":" + EndOf(backup.PathThere(target, its!.Value.Path)) : WebCompare.SumOf(backup.PathThere(target, its!.Value.Path), cancel)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
        }

        void Refresh(string content) => refreshed.Add(new Sent { PathHere = last?.PathHere ?? here!.Value.Path, PathThere = its!.Value.Path, Size = here!.Value.Size, Time = here.Value.Time, Sum = content, There = cell.There!.Value, At = last?.At ?? DateTime.MinValue });
    }

    /// <summary>An encrypted file ends with a signature of its whole content.</summary>
    private static string EndOf(string file)
    {
        using var from = new FileStream(SafeCopy.Long(file), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var end = new byte[32];
        if (from.Length < end.Length) return "";
        from.Seek(-end.Length, SeekOrigin.End);
        return from.Read(end, 0, end.Length) == end.Length ? WebCompare.Hex(end) : "";
    }

    // ── Names ──

    private static readonly HashSet<string> Devices = new(new[] { "CON", "PRN", "AUX", "NUL", ".lock" }.Concat(Enumerable.Range(0, 10).SelectMany(n => new[] { "COM" + n, "LPT" + n })), StringComparer.OrdinalIgnoreCase);

    /// <param name="path">From the folder of the cloud on.</param>
    public static bool Takes(string service, string path)
    {
        var parts = path.Split('/', '\\');
        if (parts.Any(p => p.Length > 255)) return false;
        if (service != "OneDrive") return true;
        return path.Length <= 400 && !parts.Any(p => p.StartsWith(" ", StringComparison.Ordinal) || p.EndsWith(" ", StringComparison.Ordinal) || p.EndsWith(".", StringComparison.Ordinal) || p.StartsWith("~$", StringComparison.Ordinal)
            || p.IndexOf("_vti_", StringComparison.OrdinalIgnoreCase) >= 0 || p.IndexOfAny(new[] { '"', '*', ':', '<', '>', '?', '|' }) >= 0 || Devices.Contains(p) || Devices.Contains(Path.GetFileNameWithoutExtension(p)) && !p.StartsWith(".", StringComparison.Ordinal));
    }

    // ── Something is wrong with this computer ──

    private static BackupAlarm? AlarmOf(BackupSurvey survey, List<Dictionary<string, Sent>> records)
    {
        int known = records.Count == 0 ? 0 : records.Max(r => r.Count);
        if (known <= Many) return null;
        var gone = new HashSet<string>(survey.Rows.Where(r => r.Here == null && Has(r, WebState.DeletedHere)).Select(r => WebNames.KeyOf(r.Path)), StringComparer.OrdinalIgnoreCase);
        if (gone.Count > Many)
        {
            // "Letter.docx" has become "Letter.docx.locked" or "Letter.locked"
            var stems = new HashSet<string>(gone.Select(StemOf), StringComparer.OrdinalIgnoreCase);
            var most = survey.Rows.Where(r => r.Here != null && Has(r, WebState.New) && EndingOf(r.Path).Length > 0 && (gone.Contains(StemOf(WebNames.KeyOf(r.Path))) || stems.Contains(StemOf(WebNames.KeyOf(r.Path)))))
                .GroupBy(r => EndingOf(r.Path), StringComparer.OrdinalIgnoreCase).OrderByDescending(g => g.Count()).FirstOrDefault();
            if (most != null && most.Count() > Many && !records.Exists(r => r.Keys.Any(k => EndingOf(k).Equals(most.Key, StringComparison.OrdinalIgnoreCase)))) return new BackupAlarm(most.Count(), known, most.Key);
        }
        int changed = survey.Rows.Count(r => Has(r, WebState.Changed) || Has(r, WebState.DeletedHere) || Has(r, WebState.Both));
        return changed > Many && changed * 10L > known * 3L ? new BackupAlarm(changed, known, "") : null;

        static bool Has(BackupRow row, WebState state) => row.Cells.Any(c => c?.State == state);
        static string EndingOf(string path) => path.LastIndexOf('.') is var dot && dot > path.LastIndexOf('/') + 1 ? path.Substring(dot) : "";
        static string StemOf(string path) => path.Substring(0, path.Length - EndingOf(path).Length);
    }
}
