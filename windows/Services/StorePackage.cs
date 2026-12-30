using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace MarGibFiles.Services;

/// <summary>
/// The same program is also in the Microsoft Store. There Windows installs it from a package, keeps its files closed to changes
/// and brings new versions itself, so the program must not replace its own file.
/// </summary>
internal static class StorePackage
{
    private const int NoPackage = 15700; // APPMODEL_ERROR_NO_PACKAGE

    /// <summary>The program was started from a package.</summary>
    public static readonly bool IsUsed = HasPackage();

    /// <summary>A program that lies in the package beside this one; null outside of a package.</summary>
    public static string? Beside(string name) => IsUsed ? Path.Combine(AppDomain.CurrentDomain.BaseDirectory, name) : null;

    /// <summary>The page of the Store with new versions of all installed programs.</summary>
    /// <exception cref="System.ComponentModel.Win32Exception">The Store is turned off on this computer.</exception>
    public static void ShowUpdates() => Process.Start(new ProcessStartInfo("ms-windows-store://downloadsandupdates") { UseShellExecute = true })?.Dispose();

    private static bool HasPackage()
    {
        int length = 0;
        return GetCurrentPackageFullName(ref length, null) != NoPackage;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetCurrentPackageFullName(ref int length, StringBuilder? name);
}
