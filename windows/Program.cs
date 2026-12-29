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
        var app = new App();
        app.InitializeComponent();
        return app.Run();
    }
}
