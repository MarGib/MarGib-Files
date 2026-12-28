using System;
using System.IO;

namespace MarGibFiles.Services;

/// <summary>
/// Settings from before the program was called MarGib Files. Each file that the present folder does not
/// have yet is copied from the earlier one, which stays as it was.
/// </summary>
public static class EarlierSettings
{
    private const string EarlierFolder = "MarGibFiles"; // the only place where the earlier name is needed
    private static readonly string[] Files = { "settings.ini", "bookmarks.ini", "tags.ini", "macros.ini", "sites.ini" };

    public static void Bring() => Bring(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));

    internal static void Bring(string root)
    {
        string earlier = Path.Combine(root, EarlierFolder), present = Path.Combine(root, "MarGibFiles");
        foreach (string name in Files)
        {
            string from = Path.Combine(earlier, name), to = Path.Combine(present, name);
            try
            {
                if (!File.Exists(from) || File.Exists(to)) continue;
                Directory.CreateDirectory(present);
                File.Copy(from, to);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }
}
