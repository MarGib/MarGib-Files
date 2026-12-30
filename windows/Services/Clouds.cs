using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;
using Microsoft.Win32;
using MarGibFiles.Comfort;

namespace MarGibFiles.Services;

/// <summary>
/// Finds the folders of clouds where Windows and the programs of the clouds say they are. Only the registry and files
/// with settings are read, never what a program keeps about its login. Windows tells the free space of a cloud wrongly:
/// it is the one of this computer, so no number is shown.
/// </summary>
internal static class Clouds
{
    private const string FileName = "clouds.ini";
    private const int LargestSettings = 1 << 20;

    private static List<(string Service, string Path)>? _own;
    private static HashSet<string> _hidden = new(StringComparer.OrdinalIgnoreCase);
    private static volatile List<Cloud> _all = new();

    /// <summary>What was found last, also the hidden ones.</summary>
    public static IReadOnlyList<Cloud> All => _all;
    public static IEnumerable<Cloud> Shown => _all.Where(c => !IsHidden(c));

    /// <summary>The cloud that a path lies in, or null.</summary>
    public static Cloud? Of(string path) => _all.Find(c => DirectoryReader.Slashed(path).StartsWith(DirectoryReader.Slashed(c.Path), StringComparison.OrdinalIgnoreCase));

    // ── What the user has chosen ──

    private static List<(string Service, string Path)> Own
    {
        get
        {
            if (_own != null) return _own;
            var lines = OwnFiles.Read(FileName).Select(l => l.Split(new[] { '|' }, 3)).ToList();
            _hidden = new(lines.Where(p => p[0] == "hidden" && p.Length > 1).Select(p => string.Join("|", p.Skip(1))), StringComparer.OrdinalIgnoreCase);
            return _own = lines.Where(p => p[0] == "own" && p.Length == 3).Select(p => (p[1], p[2])).ToList();
        }
    }

    private static void Save() => OwnFiles.Write(FileName, Own.Select(o => $"own|{o.Service}|{o.Path}").Concat(_hidden.Select(h => "hidden|" + h)));

    private static string KeyOf(Cloud cloud) => cloud.Service + "|" + cloud.Path;
    public static bool IsHidden(Cloud cloud) => Own != null && _hidden.Contains(KeyOf(cloud));

    public static void Hide(Cloud cloud, bool isHidden)
    {
        if (isHidden ? !_hidden.Add(KeyOf(cloud)) : !_hidden.Remove(KeyOf(cloud))) return;
        Save();
    }

    public static void Add(string service, string path)
    {
        Remove(path);
        Own.Add((service.Replace('|', ' '), path));
        Save();
    }

    public static void Remove(string path)
    {
        if (Own.RemoveAll(o => o.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) > 0) Save();
    }

    // ── Looking ──

    /// <returns>Whether the list is different now.</returns>
    public static async Task<bool> LookAsync()
    {
        Phone.PhoneDisk.IsKnownCloud = path => Of(path) != null;
        var own = Own.ToList();
        var looking = Task.Run(() => Find(own));
        // A network folder can sleep. Its cloud comes with the next look
        if (await Task.WhenAny(looking, Task.Delay(3000)) != looking) return false;
        var found = await looking;
        bool isSame = found.Select(c => (c.Name, c.Path, c.IsOwn)).SequenceEqual(_all.Select(c => (c.Name, c.Path, c.IsOwn)));
        _all = found;
        return !isSame;
    }

    private static List<Cloud> Find(List<(string Service, string Path)> own)
    {
        var found = new List<Cloud>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        void Add(Cloud cloud)
        {
            try
            {
                if (!Path.IsPathRooted(cloud.Path) || !Directory.Exists(cloud.Path)) return;
                // One folder can be known in many ways
                if (!found.Exists(c => c.Path.Equals(cloud.Path, StringComparison.OrdinalIgnoreCase)) && seen.Add(Git.GitPlace.Canonical(cloud.Path) ?? cloud.Path)) found.Add(cloud);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        }
        foreach (var source in new Func<IEnumerable<Cloud>>[] { () => own.Select(o => new Cloud(o.Service, o.Path) { IsOwn = true }), Registered, OneDrives, () => CloudSettings.FromDropbox(Settings(@"Dropbox\info.json")), () => CloudSettings.FromNextcloud("Nextcloud", Settings(@"Nextcloud\nextcloud.cfg")), () => CloudSettings.FromNextcloud("ownCloud", Settings(@"ownCloud\owncloud.cfg")), Disks, InHome })
            try { foreach (var cloud in source()) Add(new Cloud(cloud.Service, cloud.Path.Length > 3 ? cloud.Path.TrimEnd('\\') : cloud.Path, cloud.Account, cloud.Address) { IsOwn = cloud.IsOwn }); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException or ArgumentException) { }
        return CloudSettings.Named(found);
    }

    /// <summary>The list that Windows itself keeps, so also clouds that this program does not know.</summary>
    private static IEnumerable<Cloud> Registered()
    {
        using var roots = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\SyncRootManager");
        string user = WindowsIdentity.GetCurrent().User?.Value ?? "";
        if (roots == null || user.Length == 0) yield break;
        foreach (string name in roots.GetSubKeyNames())
        {
            string[] id = name.Split('!');
            // A phone that is connected with Windows is there as well
            if (id.Length < 2 || id[1] != user || id[0].StartsWith("CrossDevice", StringComparison.OrdinalIgnoreCase)) continue;
            using var root = roots.OpenSubKey(name);
            using var folders = root?.OpenSubKey("UserSyncRoots");
            if (folders?.GetValue(user) is not string { Length: > 0 } path) continue;
            string title = Text(root!.GetValue("DisplayNameResource") as string ?? ""), service = CloudSettings.ServiceOf(id[0]) ?? CloudSettings.ServiceOf(title) ?? (title.Length > 0 ? title : id[0]);
            // "OneDrive - Company"
            bool isBusiness = service == "OneDrive" && id.Length > 2 && id[2].StartsWith("Business", StringComparison.OrdinalIgnoreCase);
            yield return new Cloud(service, path, isBusiness ? CloudSettings.CompanyOf(path) : "");
        }
    }

    private static IEnumerable<Cloud> OneDrives()
    {
        using (var accounts = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\OneDrive\Accounts"))
            foreach (string name in accounts?.GetSubKeyNames() ?? Array.Empty<string>())
            {
                using var account = accounts!.OpenSubKey(name);
                if (account?.GetValue("UserFolder") is string { Length: > 0 } path) yield return new Cloud("OneDrive", path, name == "Personal" ? "" : CloudSettings.CompanyOf(path));
            }
        foreach (string name in new[] { "OneDriveConsumer", "OneDriveCommercial" })
            if (Environment.GetEnvironmentVariable(name) is { Length: > 0 } path) yield return new Cloud("OneDrive", path, name == "OneDriveConsumer" ? "" : CloudSettings.CompanyOf(path));
    }

    /// <summary>Virtual disks. Google can also show a folder instead of a letter.</summary>
    private static IEnumerable<Cloud> Disks()
    {
        foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
        {
            using var google = hive.OpenSubKey(@"Software\Google\DriveFS");
            // Other values there belong to the login and are not read
            if (google?.GetValue("DefaultMountPoint") is string { Length: > 2 } path) yield return new Cloud("Google Drive", path);
        }
        foreach (var d in DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Fixed && d.Name != Path.GetPathRoot(Environment.SystemDirectory)))
        {
            string label;
            try { label = d.IsReady ? d.VolumeLabel : ""; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { continue; }
            if (label is "Google Drive" or "pCloud Drive") yield return new Cloud(CloudSettings.ServiceOf(label)!, d.Name);
        }
    }

    private static IEnumerable<Cloud> InHome()
    {
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        return new[] { ("iCloud Drive", "iCloudDrive"), ("Google Drive", "Google Drive"), ("OneDrive", "OneDrive"), ("Dropbox", "Dropbox"), ("Box", "Box"), ("MEGA", "MEGA"), ("Nextcloud", "Nextcloud"), ("Proton Drive", "Proton Drive") }
            .Select(c => new Cloud(c.Item1, Path.Combine(home, c.Item2)));
    }

    // ── Settings of the programs ──

    private static string Settings(string file)
    {
        foreach (var folder in new[] { Environment.SpecialFolder.ApplicationData, Environment.SpecialFolder.LocalApplicationData })
            if (new FileInfo(Path.Combine(Environment.GetFolderPath(folder), file)) is { Exists: true, Length: <= LargestSettings } found)
            {
                using var stream = new FileStream(found.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                return new StreamReader(stream, Encoding.UTF8).ReadToEnd();
            }
        return "";
    }

    private static string Text(string resource)
    {
        if (!resource.StartsWith("@", StringComparison.Ordinal)) return resource;
        var text = new StringBuilder(260);
        return SHLoadIndirectString(resource, text, text.Capacity, IntPtr.Zero) == 0 ? text.ToString() : "";
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] private static extern int SHLoadIndirectString(string source, StringBuilder text, int size, IntPtr reserved);
}
