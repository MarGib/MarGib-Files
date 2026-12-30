using System.IO;
using MarGibFiles.Phone;
using MarGibFiles.Services;
using MarGibFiles.Websites;

namespace MarGibFiles.Backups;

public enum BackupWhen { ByHand, Daily, AfterChanges }

/// <summary>A folder that is copied, and the name under which it stands in the copy.</summary>
public sealed class BackupSource
{
    public BackupSource(string name, string path) => (Name, Path) = (name, path);
    public string Name { get; }
    public string Path { get; }
}

/// <summary>A folder that the program of a cloud looks after.</summary>
public sealed class BackupTarget
{
    public BackupTarget(string id, string name, string service, string path, bool isDisk) => (Id, Name, Service, Path, IsDisk) = (id, name, service, path, isDisk);
    public string Id { get; }

    /// <summary>What the sidebar shows, such as "OneDrive, Company".</summary>
    public string Name { get; }
    public string Service { get; }

    /// <summary>Where the folder with all copies is made.</summary>
    public string Path { get; }

    /// <summary>A disk that is only in the account. It does not tell which files are on this computer.</summary>
    public bool IsDisk { get; }
}

/// <summary>Folders of this computer that are copied into the folders of clouds, as the user has described it. A change makes another one.</summary>
public sealed class Backup : IEquatable<Backup>
{
    public const string Kind = "backup";

    /// <summary>As for websites, but files with passwords are asked about, and drafts of Office are left out.</summary>
    public static readonly Skip Usual = new(Skip.Usual.Rules.Where(r => !Skip.IsAboutPasswords(r)).Append("~$*"));

    public string Id { get; private set; } = NewId();
    public string Name { get; private set; } = "";

    /// <summary>Inside of every cloud: the word for copies, this computer and the name. It stays when the computer gets another name.</summary>
    public string Folder { get; private set; } = "";

    /// <summary>The name of the folder with earlier versions, in the language in which the copy was begun.</summary>
    public string Earlier { get; private set; } = "";
    public IReadOnlyList<BackupSource> Sources { get; private set; } = Array.Empty<BackupSource>();
    public IReadOnlyList<BackupTarget> Targets { get; private set; } = Array.Empty<BackupTarget>();
    public BackupWhen When { get; private set; } = BackupWhen.Daily;
    public Skip Skip { get; private set; } = Usual;

    /// <summary>In hexadecimal digits; empty when the files are not encrypted.</summary>
    public string Salt { get; private set; } = "";
    public bool IsEncrypted => Salt.Length > 0;

    /// <summary>The user has seen what is copied.</summary>
    public bool IsApproved { get; private set; }
    public bool IsPaused { get; private set; }

    /// <summary>Whether files that may hold passwords are copied; null before the user was asked.</summary>
    public bool? CopiesSecrets { get; private set; }

    /// <summary>What was sent does not stay on this computer a second time.</summary>
    public bool FreesSpace { get; private set; }

    public static string NewId() => Guid.NewGuid().ToString("N").Substring(0, 16);

    public static Backup Of(string name, string folder, string earlier, IEnumerable<string> folders)
    {
        var all = new Backup { Name = name, Folder = folder, Earlier = earlier };
        foreach (string path in folders) all = all.Add(path) ?? all;
        return all;
    }

    public Backup With(string? name = null, string? folder = null, IEnumerable<BackupSource>? sources = null, IEnumerable<BackupTarget>? targets = null, BackupWhen? when = null, Skip? skip = null, string? salt = null, bool? isApproved = null, bool? isPaused = null, bool? copiesSecrets = null, bool? freesSpace = null)
    {
        var other = (Backup)MemberwiseClone();
        (other.Name, other.Folder, other.Sources, other.Targets) = (name ?? Name, folder ?? Folder, sources?.ToList() ?? Sources, targets?.ToList() ?? Targets);
        (other.When, other.Skip, other.Salt, other.IsApproved, other.IsPaused) = (when ?? When, skip ?? Skip, salt ?? Salt, isApproved ?? IsApproved, isPaused ?? IsPaused);
        (other.CopiesSecrets, other.FreesSpace) = (copiesSecrets ?? CopiesSecrets, freesSpace ?? FreesSpace);
        return other;
    }

    /// <summary>The same folders as another copy, which begins from nothing. What the first one has made stays as it is.</summary>
    public Backup Anew()
    {
        var other = With(isApproved: false, targets: Targets.Select(t => new BackupTarget(NewId(), t.Name, t.Service, t.Path, t.IsDisk)));
        (other.Id, other.CopiesSecrets) = (NewId(), null);
        return other;
    }

    /// <summary>
    /// With a folder in the clouds that no other copy has. Readable and encrypted files, or those with two passwords, never lie
    /// in one: the program would take old files, which the new password does not open, for copied ones.
    /// </summary>
    /// <param name="used">Folders of other copies, also of the one that this one follows.</param>
    /// <param name="ever">With all folders that copies have ever had.</param>
    /// <param name="isOther">It follows another copy, whose files stay where they are.</param>
    public Backup InOwnFolder(IReadOnlyCollection<string> used, IReadOnlyCollection<string> ever, bool isOther)
    {
        string top = Path.GetDirectoryName(Folder)!, own = FolderName(Name), folder = own;
        bool IsTaken(string path) => (isOther || IsEncrypted ? ever : used).Contains(path, StringComparer.OrdinalIgnoreCase) || Targets.Select(t => Path.Combine(t.Path, path)).Any(there => Directory.Exists(there) && (isOther || IsEncrypted || HasEncrypted(there)));
        // Later than all that were there, because a cloud that is away now cannot tell what it has
        int n = 1;
        if (isOther) n = Math.Max(1, ever.Append(Folder).Select(f => Path.GetFileName(f)).Where(f => f.StartsWith(own + " (", StringComparison.OrdinalIgnoreCase) && f.EndsWith(")", StringComparison.Ordinal)).Select(f => int.TryParse(f.Substring(own.Length + 2).TrimEnd(')'), out int known) ? known : 1).DefaultIfEmpty(1).Max());
        if (n > 1) folder = $"{own} ({++n})";
        while (IsTaken(Path.Combine(top, folder))) folder = $"{own} ({++n})";
        return With(folder: Path.Combine(top, folder));

        static bool HasEncrypted(string there)
        {
            try { return Directory.EnumerateFiles(there, "*" + Encryption.Extension, SearchOption.AllDirectories).Any(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return true; } // in doubt another one
        }
    }

    /// <summary>With one more folder; null when it is there already. Two folders of one name are told apart by the one above.</summary>
    public Backup? Add(string path)
    {
        path = Trim(path);
        if (Sources.Any(s => s.Path.Equals(path, StringComparison.OrdinalIgnoreCase))) return null;
        string name = path.Length == 3 ? path.Substring(0, 1) : Path.GetFileName(path), first = name;
        bool IsTaken(string n) => n.Equals(Earlier, StringComparison.OrdinalIgnoreCase) || Sources.Any(s => s.Name.Equals(n, StringComparison.OrdinalIgnoreCase));
        if (IsTaken(name) && Path.GetFileName(Path.GetDirectoryName(path) ?? "") is { Length: > 0 } above) name = $"{first} ({above})";
        for (int n = 2; IsTaken(name); n++) name = $"{first} ({n})";
        return With(sources: Sources.Append(new BackupSource(name, path)));
    }

    private static string Trim(string folder) => folder.Length > 3 ? folder.TrimEnd('\\') : folder;

    /// <summary>A name that every cloud takes as a folder.</summary>
    public static string FolderName(string name)
    {
        string plain = string.Concat(name.Select(c => c < ' ' || "\\/:*?\"<>|".IndexOf(c) >= 0 ? '-' : c)).Trim(' ', '.');
        return plain.Length == 0 ? "MarGib" : plain.Length > 60 ? plain.Substring(0, 60).TrimEnd(' ', '.') : plain;
    }

    // ── In a file ──

    public string Write() => JsonLine.Write(("kind", Kind), ("id", Id), ("name", Name), ("folder", Folder), ("earlier", Earlier),
        ("sources", string.Join("\n", Sources.Select(s => s.Name + "\t" + s.Path))), ("targets", string.Join("\n", Targets.Select(t => string.Join("\t", t.Id, t.IsDisk ? "disk" : "folder", t.Service, t.Name, t.Path)))),
        ("when", When.ToString()), ("skip", string.Join("\n", Skip.Rules)), ("salt", Salt), ("approved", IsApproved), ("paused", IsPaused), ("secrets", CopiesSecrets), ("frees", FreesSpace));

    public static Backup? FromLine(string line)
    {
        if (JsonLine.Read(line) is not { } fields) return null;
        string Word(string key) => fields.TryGetValue(key, out var value) && value is string word ? word : "";
        bool? Is(string key) => fields.TryGetValue(key, out var value) && value is bool yes ? yes : null;
        static bool IsId(string id) => id.Length == 16 && id.All(Uri.IsHexDigit);
        // Folders are made of these words, so none of them may lead anywhere else
        if (Word("kind") != Kind || !IsId(Word("id")) || !IsInside(Word("folder")) || !IsInside(Word("earlier"))) return null;
        var sources = Word("sources").Split('\n').Select(l => l.Split('\t')).Where(p => p.Length == 2 && IsInside(p[0]) && Path.IsPathRooted(p[1])).Select(p => new BackupSource(p[0], p[1]));
        var targets = Word("targets").Split('\n').Select(l => l.Split('\t')).Where(p => p.Length == 5 && IsId(p[0]) && Path.IsPathRooted(p[4])).Select(p => new BackupTarget(p[0], p[3], p[2], p[4], p[1] == "disk"));
        var all = new Backup { Id = Word("id"), Earlier = Word("earlier") }.With(Word("name"), Word("folder"), sources, targets, Enum.TryParse(Word("when"), out BackupWhen when) ? when : BackupWhen.ByHand,
            new Skip(Word("skip").Split('\n')), Word("salt") is { Length: 32 } salt && salt.All(Uri.IsHexDigit) ? salt : "", Is("approved"), Is("paused"), Is("secrets"), Is("frees"));
        // Without its salt the files would go out readable
        return Word("salt").Length > 0 && !all.IsEncrypted ? null : all;
    }

    private static bool IsInside(string path) => path.Length > 0 && !Path.IsPathRooted(path) && !path.Split('\\', '/').Any(p => p is "" or "." or "..");

    public bool Equals(Backup? other) => other != null && other.Write() == Write();
    public override bool Equals(object? obj) => Equals(obj as Backup);
    public override int GetHashCode() => Id.GetHashCode();

    /// <summary>What was found out about one is true for the other.</summary>
    public bool IsSameWork(Backup other) => With(name: other.Name, when: other.When, isApproved: other.IsApproved, isPaused: other.IsPaused, freesSpace: other.FreesSpace).Equals(other);

    // ── Places in it ──

    /// <summary>What the program remembers about it on this computer.</summary>
    public static string Memory => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "backups");
    public string OwnMemory => Path.Combine(Memory, Id);
    public string MemoryOf(BackupTarget target) => Path.Combine(OwnMemory, target.Id);

    public string BaseOf(BackupTarget target) => Path.Combine(target.Path, Folder);
    public string EarlierOf(BackupTarget target) => Path.Combine(BaseOf(target), Earlier);

    /// <param name="shown">The name of a source and the path in it, with slashes.</param>
    public string PathThere(BackupTarget target, string shown) => Path.Combine(BaseOf(target), shown.Replace('/', '\\')) + (IsEncrypted ? Encryption.Extension : "");

    /// <summary>Null when its folder is not copied any more.</summary>
    public string? PathHere(string shown)
    {
        int slash = shown.IndexOf('/');
        return slash > 0 && Sources.FirstOrDefault(s => s.Name.Equals(shown.Substring(0, slash), StringComparison.OrdinalIgnoreCase)) is { } source ? Path.Combine(source.Path, shown.Substring(slash + 1).Replace('/', '\\')) : null;
    }
}
