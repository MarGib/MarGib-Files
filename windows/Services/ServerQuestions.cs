using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;
using HorizontalAlignment = System.Windows.HorizontalAlignment;

namespace MarGibFiles.Services;

/// <summary>What a server or the ssh program asks while it connects, as windows. The questions come on other threads.</summary>
internal static class ServerQuestions
{
    public static void Listen()
    {
        Server.Ask = (server, kind, question) => OnScreen(owner => Ask(owner, server, kind, question));
        DirectoryReader.ReadServer = ServerPlace.Read;
        ArchivePlace.AskUser = (name, wasWrong) => OnScreen(owner => DialogsService.AskArchivePassword(owner, name, wasWrong));
        Server.Trust = certificate => OnScreen(owner => DialogsService.AskToTrust(owner, certificate));
    }

    private static T OnScreen<T>(Func<Window, T> show)
    {
        var app = System.Windows.Application.Current;
        return app.Dispatcher.Invoke(() => show(app.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive) ?? app.MainWindow));
    }

    private static string? Ask(Window owner, Server server, SshQuestion kind, string question)
    {
        string where = (server.Site.Username.Length > 0 ? server.Site.Username + "@" : "") + server.Site.Host;
        return kind switch
        {
            SshQuestion.HostKey => IsRightKey(owner, server.Site.Host, SshTalk.FingerprintIn(question)) ? "yes" : null,
            SshQuestion.Passphrase => DialogsService.PromptPassword(owner, where, T("Passphrase of the key {0}:", SshTalk.KeyIn(question))),
            SshQuestion.Password => DialogsService.PromptPassword(owner, where, T("Password:")),
            _ => DialogsService.PromptText(owner, where, question.Trim())
        };
    }

    /// <summary>The first connection with a server. Enter pressed without reading does not accept the key.</summary>
    private static bool IsRightKey(Window owner, string host, string fingerprint)
    {
        bool isAccepted = false;
        var win = Ui.Dialog(owner, T("First connection with {0}", host), 560);
        var key = Ui.Input(fingerprint);
        (key.IsReadOnly, key.FontFamily, key.Margin) = (true, new System.Windows.Media.FontFamily("Consolas"), new Thickness(0, 4, 0, 10));
        var cancel = Ui.Cancel(win);
        cancel.IsDefault = true;
        win.Content = Ui.Rows(null, Ui.Text(T("Fingerprint of the key of the server:")), key, Ui.Note(T("Compare it with the one that the owner of the server gives. If it is another one, somebody may be pretending to be this server.")),
            Ui.Bottom(null, cancel, Ui.Button(win, T("Connect"), () => { isAccepted = true; win.Close(); })));
        win.Loaded += (_, _) => cancel.Focus();
        win.ShowDialog();
        return isAccepted;
    }
}
