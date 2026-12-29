using System;
using System.IO;
using MarGibFiles.Servers;

namespace MarGibFiles.Services;

/// <summary>
/// Whether two ways lead to one folder: a server that is saved under two names, or a disk of the network that is also
/// opened as a server. What is put into a folder is there on every way to it, and no address or number tells it as surely.
/// </summary>
public static class SameFolder
{
    /// <summary>Asks one server, also again after a lost connection.</summary>
    public delegate bool Side(Func<IServerFiles, bool> question);

    /// <param name="a">Null for a disk.</param>
    public static bool Is(Side? a, string folderA, Side? b, string folderB)
    {
        if (a == null && b == null) return SafeCopy.IsOneFolder(folderA, folderB);
        // Windows remembers answers about its own paths, so of a disk and a server the server is asked
        if (a == null) return Is(b, folderB, null, folderA);
        string name = Guid.NewGuid().ToString("N") + SafeCopy.PartSuffix, there = Join(folderA), made = b == null ? Path.Combine(folderB, name) : Join(folderB);
        try
        {
            if (b == null) Directory.CreateDirectory(SafeCopy.Long(made));
            else b(f => { if (f.Look(made) == null) f.NewFolder(made); return true; });
        }
        // Nothing can be moved out of a folder that cannot be changed
        catch (Exception ex) when (ex is UnauthorizedAccessException or ServerException { Trouble: ServerTrouble.Denied }) { return false; }
        try { return a(f => f.Look(there) != null); }
        finally
        {
            if (b == null) Directory.Delete(SafeCopy.Long(made));
            else b(f => { if (f.Look(made) != null) f.DeleteFolder(made); return true; });
        }

        string Join(string folder) => folder.TrimEnd('/') + "/" + name;
    }
}
