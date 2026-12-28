using System.Windows;

namespace MarGibFiles;

public partial class App : System.Windows.Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        Services.ThemeService.Start();
        Services.ThemeService.Apply("ocean");
        base.OnStartup(e);
    }
}
