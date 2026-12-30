using System;
using System.Runtime.InteropServices;
using System.Windows;

namespace MarGibFiles;

public partial class App : System.Windows.Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        // Also when the user logs off
        AppDomain.CurrentDomain.ProcessExit += (_, _) => { Services.ProblemLog.End(); EndWithoutPdf(); };
        Controls.ProgramFonts.Start();
        Services.ThemeService.Start();
        Services.ThemeService.Apply("ocean");
        base.OnStartup(e);
    }

    /// <summary>
    /// The PDF part of Windows lets go of the graphics card only while the process is ending. Some graphics
    /// drivers then wait for threads that are gone already, and the process would stay and use the processor
    /// for ever. Everything of ours is finished at this point, so the process ends at once instead.
    /// </summary>
    private static void EndWithoutPdf()
    {
        if (GetModuleHandle("Windows.Data.Pdf.dll") != IntPtr.Zero) TerminateProcess(GetCurrentProcess(), (uint)Environment.ExitCode);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")]
    private static extern bool TerminateProcess(IntPtr process, uint code);
}
