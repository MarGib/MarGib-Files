using System;
using System.Runtime;
using System.Threading.Tasks;

namespace MarGibFiles.Services;

/// <summary>
/// Gives memory back after a window with large pictures. They lie mostly outside of what .NET counts, and a program that waits
/// for the user never asks for memory, so without this hundreds of megabytes would stay until something else is opened.
/// </summary>
internal static class FreeMemory
{
    /// <summary>WPF lets go of a closed window a few seconds later. Then nobody is in the middle of anything either.</summary>
    private static readonly TimeSpan Rest = TimeSpan.FromSeconds(5);
    private static int _asks;

    /// <summary>Once, some time after the last call. Called from the thread of the windows.</summary>
    public static async void Later()
    {
        int ask = ++_asks;
        await Task.Delay(Rest);
        if (ask == _asks) await Task.Run(Collect);
    }

    private static void Collect()
    {
        GC.Collect();
        // Pictures are freed by their finalizers, and what only those held goes after them
        GC.WaitForPendingFinalizers();
        GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect();
    }
}
