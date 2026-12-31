using System;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;

namespace MarGibFiles.Archives;

/// <summary>
/// The program that reads archives lies packed inside this one. It is written to a folder of its own that is named after
/// its sum, and the sum is compared each time before it starts. In the package of the Microsoft Store it lies beside this program.
/// </summary>
internal static class ArchiveEngine
{
    private const string Resource = "read-archive.gz";

    /// <summary>Another place than the usual one, for the checks.</summary>
    internal static string? Other { get; set; }

    private static readonly Lazy<(byte[] Program, string Path)?> Own = new(() =>
    {
        using var packed = Assembly.GetExecutingAssembly().GetManifestResourceStream(Resource);
        if (packed == null) return null;
        using var unpacked = new GZipStream(packed, CompressionMode.Decompress);
        using var program = new MemoryStream();
        unpacked.CopyTo(program);
        var bytes = program.ToArray();
        string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarGibFiles", "engine");
        return (bytes, Path.Combine(folder, string.Concat(Sum(new MemoryStream(bytes)).Select(b => b.ToString("x2"))), "read-archive.exe"));
    });

    private static byte[] Sum(Stream of)
    {
        using var sha = SHA256.Create();
        return sha.ComputeHash(of);
    }

    /// <summary>The program, checked and held open, so that nobody can change it before it has started.</summary>
    public static FileStream Open()
    {
        static FileStream Hold(string path) => new(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (Other != null) return Hold(Other);
            // Older ones have no names in UTF-8 for programs written in C
            if (Environment.OSVersion.Version is { Major: 10, Build: < 17134 }) throw new ArchiveException(ArchiveTrouble.OldWindows);
            if (Services.StorePackage.Beside("read-archive.exe") is { } beside) return Hold(beside); // Windows itself guards the files of a package
            if (Own.Value is not { } own) throw new ArchiveException(ArchiveTrouble.NoReader);
            for (int i = 0; i < 2; i++)
            {
                if (File.Exists(own.Path))
                {
                    var file = Hold(own.Path);
                    if (file.Length == own.Program.Length && Sum(file).SequenceEqual(Sum(new MemoryStream(own.Program)))) return file;
                    file.Dispose();
                    File.Delete(own.Path);
                }
                Directory.CreateDirectory(Path.GetDirectoryName(own.Path)!);
                string part = $"{own.Path}.{Guid.NewGuid():N}";
                File.WriteAllBytes(part, own.Program);
                try { File.Move(part, own.Path); }
                catch (IOException) when (File.Exists(own.Path)) { File.Delete(part); } // another window was quicker
            }
        }
        catch (Exception ex) when (ex is not ArchiveException && ex is IOException or UnauthorizedAccessException) { throw new ArchiveException(ArchiveTrouble.NoReader, ex.Message); }
        throw new ArchiveException(ArchiveTrouble.NoReader);
    }
}
