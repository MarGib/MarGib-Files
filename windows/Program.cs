using System;
using System.IO;
using System.Runtime;
using System.Runtime.CompilerServices;

namespace MarGibFiles;

internal static class Program
{
    /// <summary>ssh starts this program too, to ask for a password. Then nothing of the windows is even loaded.</summary>
    [STAThread]
    private static int Main(string[] arguments) => Services.Ssh.AnswerSsh(arguments) ?? Show();

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static int Show()
    {
        // Otherwise work begun before the language changed would go on writing numbers as in the old one
        AppContext.SetSwitch("Switch.System.Globalization.NoAsyncCurrentCulture", true);
        Quicken();
        var app = new App();
        app.InitializeComponent();
        return app.Run();
    }

    /// <summary>Windows remembers which parts of the program the start needs, and next time prepares them on another processor meanwhile.</summary>
    private static void Quicken()
    {
        try
        {
            ProfileOptimization.SetProfileRoot(Directory.CreateDirectory(Services.OwnFiles.Folder).FullName);
            ProfileOptimization.StartProfile("start.profile");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The list is written; what comes later has its own time.</summary>
    internal static void EndOfStart() => ProfileOptimization.StartProfile(null);
}
