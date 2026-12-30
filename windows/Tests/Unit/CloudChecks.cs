using MarGibFiles.Comfort;

namespace MarGibFiles.Tests;

/// <summary>What files with settings of clouds say, and how clouds are called.</summary>
internal static class CloudChecks
{
    private static string Show(IEnumerable<Cloud> clouds) => string.Join("; ", clouds.Select(c => $"{c.Name}|{c.Path}|{c.Address}"));

    public static void Dropbox()
    {
        const string both = """{"personal": {"path": "C:\\Users\\Ola\\Dropbox (Osobiste)", "host": 12, "is_team": false}, "business": {"path": "D:\\Zdj\u0119cia\\Dropbox (Firma)", "is_team": true}}""";
        Check.Same(@"Dropbox|C:\Users\Ola\Dropbox (Osobiste)|; Dropbox, Firma|D:\Zdjęcia\Dropbox (Firma)|", Show(CloudSettings.Named(CloudSettings.FromDropbox(both))));
        foreach (string broken in new[] { "", "{", "{\"personal\": {\"path\": 5}}", "[]" }) Check.Same("", Show(CloudSettings.FromDropbox(broken)), broken);
    }

    public static void Nextcloud()
    {
        const string settings = "[General]\nclientVersion=3\n0\\url=https://no.example\n[Accounts]\nversion=2\n0\\url=https://cloud.example.com\n0\\Folders\\1\\localPath=C:/Users/Ola/Nextcloud/\n0\\Folders\\1\\journalPath=.sync.db\n1\\url=https://firma.example\n1\\FoldersWithPlaceholders\\1\\localPath=\"D:/Zdj\\x119\\x63ia/\"\n[Nextcloud]\n2\\Folders\\1\\localPath=C:/no\n";
        Check.Same(@"Nextcloud|C:\Users\Ola\Nextcloud\|cloud.example.com; Nextcloud|D:\Zdjęcia\|firma.example", Show(CloudSettings.FromNextcloud("Nextcloud", settings)));
    }

    public static void Names()
    {
        var clouds = new[]
        {
            new Cloud("MEGA", @"D:\mega-firma"), new Cloud("Dropbox", @"C:\Dropbox"), new Cloud("OneDrive", @"C:\OneDrive - Firma", CloudSettings.CompanyOf(@"C:\OneDrive - Firma")),
            new Cloud("OneDrive", @"C:\OneDrive"), new Cloud("MEGA", @"C:\MEGA"), new Cloud("Google Drive", @"G:\"), new Cloud("iCloud Drive", @"C:\iCloudDrive"), new Cloud("Box", @"C:\Box")
        };
        Check.Same("iCloud Drive, Google Drive (G:), OneDrive, OneDrive, Firma, Dropbox, Box, MEGA, MEGA, mega-firma", string.Join(", ", CloudSettings.Named(clouds).Select(c => c.Name)));
        foreach (var (name, service) in new[] { ("iCloudDrive", "iCloud Drive"), ("onedrive - Firma", "OneDrive"), ("Dropbox (Osobiste)", "Dropbox"), ("MEGASync", "MEGA"), ("pCloud Drive", "pCloud"), ("Zdjęcia", null) }) Check.Same(service ?? "", CloudSettings.ServiceOf(name) ?? "", name);
        foreach (var (title, service) in new[] { ("MEGAsync", "MEGA"), ("pCloud Drive", "pCloud"), ("Mega Codec Pack", null), ("pCloud Pass", null), ("MEGAcmd", null) }) Check.Same(service ?? "", CloudSettings.ProgramOf(title) ?? "", title);
    }
}
