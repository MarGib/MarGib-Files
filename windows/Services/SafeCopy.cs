using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.VisualBasic.FileIO;

namespace MarGibFiles.Services;

/// <summary>
/// Copies one file so that no interruption can lose data. The copy grows under a temporary name next to
/// its destination; an existing file is replaced only when the new one is complete, and the source of
/// a move is deleted only after the copy was written to the disk and compared with it.
/// Windows does the copying itself, so dates, attributes and additional streams are kept.
/// </summary>
public static class SafeCopy
{
    public const string PartSuffix = ".mgpart";

    private delegate uint ProgressRoutine(long total, long done, long streamSize, long streamDone, uint stream, uint reason, IntPtr source, IntPtr target, IntPtr data);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CopyFileExW(string source, string target, ProgressRoutine? progress, IntPtr data, ref int cancel, int flags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool MoveFileExW(string source, string target, int flags);

    private const int CopyAllowDecryptedDestination = 0x8, MoveReplaceExisting = 0x1, MoveWriteThrough = 0x8;
    private const uint ProgressContinue = 0, ProgressCancel = 1;
    private const int ErrorRequestAborted = 1235;

    /// <param name="onProgress">Gets the number of bytes copied so far; may block to pause or slow down the copying.</param>
    /// <param name="replace">An existing target goes to the Recycle Bin where the disk has one.</param>
    public static void Copy(string source, string target, bool replace, bool verify, Action<long>? onProgress, CancellationToken cancel)
    {
        string part = target + PartSuffix;
        int stop = 0;
        try
        {
            uint Report(long total, long done, long a, long b, uint c, uint d, IntPtr e, IntPtr f, IntPtr g)
            {
                try { onProgress?.Invoke(done); }
                catch (OperationCanceledException) { return ProgressCancel; }
                return cancel.IsCancellationRequested ? ProgressCancel : ProgressContinue;
            }
            ProgressRoutine routine = Report;
            bool ok = CopyFileExW(Long(source), Long(part), routine, IntPtr.Zero, ref stop, CopyAllowDecryptedDestination);
            int error = Marshal.GetLastWin32Error();
            GC.KeepAlive(routine);
            cancel.ThrowIfCancellationRequested();
            if (!ok) throw error == ErrorRequestAborted ? new OperationCanceledException() : new IOException(new Win32Exception(error).Message);

            long size = new FileInfo(Long(source)).Length;
            if (new FileInfo(Long(part)).Length != size) throw new IOException(UiStrings.Pick(
                "The copy has a different size than the original.", "Kopia ma inny rozmiar niż oryginał.", "Die Kopie hat eine andere Größe als das Original.", "La copie n’a pas la même taille que l’original.", "La copia ha una dimensione diversa dall’originale.", "La copia tiene un tamaño distinto del original.", "De kopie heeft een andere grootte dan het origineel.", "A cópia tem um tamanho diferente do original.", "Kopie má jinou velikost než originál.", "Копія має інший розмір, ніж оригінал."));
            if (verify) Verify(source, part, cancel);

            if (File.Exists(Long(target)))
            {
                if (!replace) throw new IOException(UiStrings.Pick(
                    "A file with this name has appeared in the meantime.", "W międzyczasie pojawił się plik o tej nazwie.", "Inzwischen gibt es eine Datei mit diesem Namen.", "Un fichier de ce nom est apparu entre-temps.", "Nel frattempo è comparso un file con questo nome.", "Mientras tanto ha aparecido un archivo con este nombre.", "Er is intussen een bestand met deze naam verschenen.", "Entretanto apareceu um ficheiro com este nome.", "Mezitím se objevil soubor s tímto názvem.", "Тим часом з’явився файл із цією назвою."));
                MoveToRecycleBin(target);
            }
            if (!MoveFileExW(Long(part), Long(target), (replace ? MoveReplaceExisting : 0) | MoveWriteThrough))
                throw new IOException(new Win32Exception(Marshal.GetLastWin32Error()).Message);
        }
        catch
        {
            TryDelete(part);
            throw;
        }
    }

    /// <summary>Copies to another disk, checks the copy and only then deletes the original.</summary>
    public static void Move(string source, string target, bool replace, Action<long>? onProgress, CancellationToken cancel)
    {
        Copy(source, target, replace, verify: true, onProgress, cancel);
        var attributes = File.GetAttributes(Long(source));
        if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(Long(source), attributes & ~FileAttributes.ReadOnly);
        File.Delete(Long(source));
    }

    /// <summary>A new name on the same disk. Nothing is copied, so nothing can be interrupted.</summary>
    public static void Rename(string source, string target)
    {
        if (!MoveFileExW(Long(source), Long(target), 0)) throw new IOException(new Win32Exception(Marshal.GetLastWin32Error()).Message);
    }

    private static void Verify(string source, string copy, CancellationToken cancel)
    {
        using (var flush = new FileStream(Long(copy), FileMode.Open, FileAccess.ReadWrite, FileShare.Read)) flush.Flush(flushToDisk: true);
        using var a = new FileStream(Long(source), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
        using var b = new FileStream(Long(copy), FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan);
        byte[] x = new byte[1 << 20], y = new byte[1 << 20];
        while (true)
        {
            cancel.ThrowIfCancellationRequested();
            int n = Fill(a, x), m = Fill(b, y);
            if (n != m || memcmp(x, y, (UIntPtr)n) != 0) throw new IOException(UiStrings.Pick(
                "The copy differs from the original. The original was kept.", "Kopia różni się od oryginału. Oryginał został zachowany.", "Die Kopie weicht vom Original ab. Das Original wurde behalten.", "La copie diffère de l’original. L’original a été conservé.", "La copia è diversa dall’originale. L’originale è stato conservato.", "La copia difiere del original. Se ha conservado el original.", "De kopie wijkt af van het origineel. Het origineel is bewaard.", "A cópia difere do original. O original foi mantido.", "Kopie se liší od originálu. Originál zůstal zachován.", "Копія відрізняється від оригіналу. Оригінал збережено."));
            if (n == 0) return;
        }

        static int Fill(Stream s, byte[] buffer)
        {
            int total = 0, read;
            while (total < buffer.Length && (read = s.Read(buffer, total, buffer.Length - total)) > 0) total += read;
            return total;
        }
    }

    [DllImport("msvcrt.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int memcmp(byte[] a, byte[] b, UIntPtr count);

    /// <summary>Moves a file to the Recycle Bin when its disk has one. Otherwise it stays, to be replaced in one step.</summary>
    public static void MoveToRecycleBin(string path)
    {
        try
        {
            string root = Path.GetPathRoot(path) ?? "";
            if (path.Length >= 248 || root.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(root).DriveType != DriveType.Fixed) return;
            FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException or ArgumentException) { }
    }

    private static void TryDelete(string path)
    {
        try { File.Delete(Long(path)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The form of a path that Windows accepts beyond 260 characters.</summary>
    public static string Long(string path)
    {
        if (path.Length < 240 || path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
        return path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
    }
}
