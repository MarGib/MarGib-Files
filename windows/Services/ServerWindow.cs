using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Servers;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using ListBox = System.Windows.Controls.ListBox;

namespace MarGibFiles.Services;

/// <summary>The window with saved servers, which also connects.</summary>
internal static class ServerWindow
{
    /// <summary>Gives back the folder on the server that the user has connected to, and null without a connection.</summary>
    public static string? Show(Window owner)
    {
        var sites = SavedServers.Load();
        string? opened = null;
        CancellationTokenSource? connecting = null;
        var win = Ui.Dialog(owner, T("FTP, FTPS and SFTP sites"), 740);

        var site = new FrameworkElementFactory(typeof(StackPanel));
        foreach (var (property, size, strength) in new[] { (nameof(RemoteSite.Name), 12.0, 1.0), (nameof(RemoteSite.Address), 11.0, 0.8) })
        {
            var text = new FrameworkElementFactory(typeof(TextBlock));
            text.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding(property));
            text.SetValue(TextBlock.FontSizeProperty, size);
            text.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis);
            text.SetValue(UIElement.OpacityProperty, strength);
            site.AppendChild(text);
        }
        var list = Ui.NamedAsWindow(new ListBox { ItemTemplate = new DataTemplate { VisualTree = site }, Margin = new Thickness(0, 0, 18, 0), MinHeight = 300 });
        var name = Ui.Input();
        var protocol = Ui.Choice(new[] { ("SFTP", "SFTP"), ("FTPS", "FTPS"), ("FTP", "FTP") }, StartValues.Protocol);
        var host = Ui.Input();
        var port = Ui.Input();
        var user = Ui.Input();
        var secret = new PasswordBox { MinHeight = 28 };
        var keep = Ui.Check(T("Remember in the Credential Manager of Windows"), false);
        var folder = Ui.Input();
        var warning = Ui.Note(T("Plain FTP sends passwords unencrypted."));
        warning.SetResourceReference(TextBlock.ForegroundProperty, "AccentAmber");
        warning.Margin = new Thickness(0, 8, 0, 0);
        var keys = Ui.Note(T("Leave it empty when you log in with a key."));
        var status = Ui.Text("");
        status.Margin = new Thickness(0, 12, 0, 0);
        folder.ToolTip = T("Empty: the folder in which the server begins.");

        var both = new Grid();
        Button? remove = null, save = null, connect = null, features = null;

        void ShowProtocol()
        {
            string p = (string)protocol.SelectedValue;
            bool sftp = p == "SFTP";
            keys.Visibility = sftp ? Visibility.Visible : Visibility.Collapsed;
            warning.Visibility = p == "FTP" ? Visibility.Visible : Visibility.Collapsed;
            if (port.Text is "21" or "22" or "") port.Text = sftp ? "22" : "21";
        }
        protocol.SelectionChanged += (_, _) => ShowProtocol();

        void Fill(RemoteSite s)
        {
            Say("");
            name.Text = s.Name; protocol.SelectedValue = s.Protocol; host.Text = s.Host; port.Text = s.Port.ToString(); user.Text = s.Username; folder.Text = s.RemotePath;
            string? saved = CredentialStore.Read(s);
            secret.Password = saved ?? "";
            keep.IsChecked = saved != null;
        }

        void Reload(string? select)
        {
            list.Items.Clear();
            foreach (var s in sites.OrderBy(x => x.Name, StringComparer.CurrentCultureIgnoreCase)) list.Items.Add(s);
            list.SelectedItem = sites.FirstOrDefault(x => x.Name == select);
        }

        RemoteSite? Read()
        {
            string address = host.Text.Trim();
            int slashes = address.IndexOf("://", StringComparison.Ordinal);
            if (slashes >= 0) address = address.Substring(slashes + 3);
            address = address.TrimEnd('/');
            string p = (string)protocol.SelectedValue;
            if (address.Length == 0 || address.IndexOfAny(new[] { ' ', '/', '"', '\\' }) >= 0 || address.StartsWith("-", StringComparison.Ordinal)) { host.Focus(); return null; }
            string path = folder.Text.Trim();
            return new RemoteSite
            {
                Name = name.Text.Trim().Length > 0 ? name.Text.Trim() : address,
                Protocol = p, Host = address,
                Port = int.TryParse(port.Text, out int n) && n is > 0 and < 65536 ? n : p == "SFTP" ? 22 : 21,
                Username = user.Text.Trim().Length > 0 ? user.Text.Trim() : p == "SFTP" ? "" : "anonymous",
                RemotePath = path.Length == 0 && p == "SFTP" || path.StartsWith("/", StringComparison.Ordinal) ? path : "/" + path
            };
        }

        void Save(RemoteSite s)
        {
            foreach (var old in sites.Where(x => x.Name.Equals(s.Name, StringComparison.OrdinalIgnoreCase)).ToList())
            {
                sites.Remove(old);
                CredentialStore.Delete(old);
            }
            sites.Add(s);
            SavedServers.Save(sites);
            KeepPassword(s);
        }

        void KeepPassword(RemoteSite s)
        {
            if (keep.IsChecked == true && secret.Password.Length > 0) CredentialStore.Write(s, secret.Password);
            else CredentialStore.Delete(s);
        }

        void Say(string text, bool isBad = false)
        {
            status.Text = text;
            status.SetResourceReference(TextBlock.ForegroundProperty, isBad ? "AccentRed" : "TextSecondary");
        }

        // The window stays open until the connection stands, with everything that was typed
        async void Connect()
        {
            if (connecting != null || Read() is not { } s) return;
            if (sites.Any(x => x.Name.Equals(s.Name, StringComparison.OrdinalIgnoreCase))) Save(s);
            var place = Places.ServerOf(s);
            place.Server.Use(s, secret.Password);
            place.MayConnect();
            var stop = connecting = new CancellationTokenSource();
            foreach (var part in new UIElement[] { both, remove!, save!, connect! }) part.IsEnabled = false;
            Say(T("Connecting…"));
            features!.Visibility = Visibility.Collapsed;
            var late = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(3) };
            late.Tick += (_, _) => { late.Stop(); if (win.OwnedWindows.Count == 0) Say(T("Waiting for the server…")); };
            late.Start();
            try
            {
                string start = await Task.Run(() => place.Server.Do(f =>
                {
                    string path = f.FullPath(s.RemotePath, stop.Token);
                    f.List(path, stop.Token);
                    return path;
                }, stop.Token));
                if (stop.IsCancellationRequested) return;
                opened = place.Home = place.PathOf(start);
                win.Close();
            }
            catch (Exception ex) when (ex is OperationCanceledException or IOException)
            {
                Say(place.Server.Say(ex), isBad: true);
                if (ex is ServerException { Trouble: ServerTrouble.NoSsh }) features.Visibility = Visibility.Visible;
            }
            finally
            {
                late.Stop();
                connecting = null;
                foreach (var part in new UIElement[] { both, remove!, save!, connect! }) part.IsEnabled = true;
            }
        }

        list.SelectionChanged += (_, _) => { if (list.SelectedItem is RemoteSite s) Fill(s); };
        list.MouseDoubleClick += (_, _) => { if (list.SelectedItem != null) Connect(); };

        var form = new StackPanel();
        form.Children.Add(Ui.Field(T("Name:"), name, 0));
        var line = new Grid();
        foreach (double w in new[] { 1.1, 2.4, 0.9 }) line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(w, GridUnitType.Star) });
        int column = 0;
        foreach (var part in new[] { Ui.Field(T("Protocol:"), protocol), Ui.Field(T("Server:"), host), Ui.Field(T("Port:"), port) })
        {
            if (column > 0) part.Margin = new Thickness(10, 10, 0, 0);
            Grid.SetColumn(part, column++);
            line.Children.Add(part);
        }
        form.Children.Add(line);
        form.Children.Add(Ui.Field(T("User:"), user));
        form.Children.Add(Ui.Field(T("Password:"), secret));
        form.Children.Add(keys);
        form.Children.Add(keep);
        form.Children.Add(Ui.Field(T("Folder:"), folder));
        form.Children.Add(warning);

        both.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
        both.ColumnDefinitions.Add(new ColumnDefinition());
        both.Children.Add(list);
        Grid.SetColumn(form, 1);
        both.Children.Add(form);
        var none = Ui.Note(T("No saved sites yet"));
        none.HorizontalAlignment = HorizontalAlignment.Center;
        none.VerticalAlignment = VerticalAlignment.Center;
        none.IsHitTestVisible = false;
        none.TextAlignment = TextAlignment.Center;
        none.MaxWidth = 170;
        none.Margin = new Thickness(0, 0, 18, 0);
        both.Children.Add(none);

        void ShowEmpty() => none.Visibility = sites.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        remove = Ui.Button(win, T("Remove"), () =>
        {
            if (list.SelectedItem is not RemoteSite s) return;
            sites.Remove(s);
            CredentialStore.Delete(s);
            SavedServers.Save(sites);
            Reload(null);
            ShowEmpty();
        });
        save = Ui.Button(win, T("Save"), () => { if (Read() is { } s) { Save(s); Reload(s.Name); ShowEmpty(); } });
        connect = Ui.Button(win, T("Connect"), Connect, main: true);
        features = Ui.Button(win, T("Open the optional features of Windows"), () => Process.Start(new ProcessStartInfo("ms-settings:optionalfeatures") { UseShellExecute = true }));
        (features.Visibility, features.HorizontalAlignment, features.Margin) = (Visibility.Collapsed, HorizontalAlignment.Left, new Thickness(0, 8, 0, 0));
        win.Content = Ui.Rows(null, both, status, features, Ui.Bottom(null, remove, save, Ui.Cancel(win), connect));
        win.Closed += (_, _) => connecting?.Cancel();
        ShowProtocol();
        Reload(null);
        ShowEmpty();
        win.Loaded += (_, _) => (sites.Count > 0 ? (UIElement)list : host).Focus();
        win.ShowDialog();
        return opened;
    }
}
