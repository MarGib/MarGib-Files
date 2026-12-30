using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using MarGibFiles.Services;

namespace MarGibFiles.Archives;

/// <summary>Tells whether a file in an archive and another one are the same, without unpacking: ZIP, 7z and RAR keep a sum of the contents.</summary>
internal static class ArchiveLikeness
{
    /// <summary>A file in an archive or on a disk. A size below zero and a time without a year are not known.</summary>
    internal struct Side
    {
        public long Size;
        public DateTime Time;

        /// <summary>From the list of the archive; null when it has none.</summary>
        public uint? Sum;

        /// <summary>For a file that can be read at once.</summary>
        public string? File;
    }

    /// <param name="isGuess">Only sizes and times could be compared.</param>
    public static bool IsSame(in Side a, in Side b, CancellationToken cancel, out bool isGuess)
    {
        isGuess = false;
        if (a.Size >= 0 && b.Size >= 0 && a.Size != b.Size) return false;
        if ((a.Sum != null || b.Sum != null) && (a.Sum ?? SumOf(a, cancel)) is { } x && (b.Sum ?? SumOf(b, cancel)) is { } y) return x == y;
        isGuess = true;
        return IsSameTime(a.Time, b.Time);
    }

    /// <summary>ZIP keeps the time in steps of 2 seconds and says nothing about summer time.</summary>
    public static bool IsSameTime(DateTime a, DateTime b)
    {
        if (a.Year < 2 || b.Year < 2) return true;
        double apart = Math.Abs((a - b).TotalSeconds);
        return apart <= 2 || Math.Abs(apart - 3600) <= 2;
    }

    // ── Sums of files on a disk ──

    /// <summary>The panels are compared again after every change, and most files are still the same then.</summary>
    private static readonly Dictionary<string, uint> Known = new(StringComparer.OrdinalIgnoreCase);

    private static uint? SumOf(in Side side, CancellationToken cancel)
    {
        if (side.File is not { } path) return null;
        string key = $"{path}|{side.Size}|{side.Time.Ticks}";
        lock (Known) if (Known.TryGetValue(key, out uint known)) return known;
        uint sum = 0;
        using (var file = new FileStream(DirectoryReader.LongPath(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1, FileOptions.SequentialScan))
        {
            var block = new byte[1 << 20];
            for (int size; (size = file.Read(block, 0, block.Length)) > 0;)
            {
                cancel.ThrowIfCancellationRequested();
                sum = RtlComputeCrc32(sum, block, size);
            }
        }
        lock (Known)
        {
            if (Known.Count > 20_000) Known.Clear();
            Known[key] = sum;
        }
        return sum;
    }

    [DllImport("ntdll.dll")] private static extern uint RtlComputeCrc32(uint before, byte[] data, int size);
}
