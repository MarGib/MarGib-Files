using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using Color = System.Windows.Media.Color;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using ListBox = System.Windows.Controls.ListBox;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Services;

/// <summary>Questions, messages, settings and the windows for servers, names and conflicts.</summary>
public static class DialogsService
{
    // ── Questions and messages ──

    /// <summary>Asks for a line of text; null when cancelled. In a file name only the part before the extension is selected.</summary>
    public static string? PromptText(Window owner, string title, string label, string initial = "")
    {
        var win = Ui.Dialog(owner, title.TrimEnd('…'), 460);
        var box = Ui.Input(initial);
        string? result = null;
        var ok = Ui.Button(win, "OK", () => { result = box.Text; win.DialogResult = true; }, main: true);
        win.Content = Ui.Rows(null, Ui.Field(label, box, 0), Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) =>
        {
            box.Focus();
            int dot = initial.LastIndexOf('.');
            if (dot > 0 && initial.IndexOfAny(new[] { '\\', '/', '*' }) < 0) box.Select(0, dot); else box.SelectAll();
        };
        win.ShowDialog();
        return result;
    }

    public static string? PromptPassword(Window owner, string title, string label)
    {
        var win = Ui.Dialog(owner, title, 460);
        var box = new PasswordBox { MinHeight = 28 };
        string? result = null;
        var ok = Ui.Button(win, "OK", () => { result = box.Password; win.DialogResult = true; }, main: true);
        win.Content = Ui.Rows(null, Ui.Field(label, box, 0), Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) => box.Focus();
        win.ShowDialog();
        return result;
    }

    /// <param name="yes">The text of the main button says what will happen.</param>
    public static bool ShowConfirm(Window owner, string title, string message, bool isDanger = false, string? yes = null)
    {
        bool result = false;
        var win = Ui.Dialog(owner, title.TrimEnd('…'), 480);
        var main = Ui.Button(win, yes ?? T(isDanger ? "Delete" : "Continue"), () => { result = true; win.Close(); }, main: true);
        if (isDanger)
        {
            main.Background = main.BorderBrush = new SolidColorBrush(Color.FromRgb(0xC8, 0x1E, 0x1E));
            main.Foreground = System.Windows.Media.Brushes.White;
        }
        win.Content = Ui.Rows(null, MessageRow(win, isDanger ? "!" : "?", isDanger ? "AccentRed" : "AccentBlue", message), Ui.Bottom(null, Ui.Cancel(win), main));
        win.ShowDialog();
        return result;
    }

    /// <summary>Whether to save changes before closing: yes, no, or null to stay.</summary>
    public static bool? AskToSave(Window owner, string question)
    {
        bool? result = null;
        var win = Ui.Dialog(owner, T("Edit Text"), 500);
        var discard = Ui.Button(win, T("Don’t save"), () => { result = false; win.Close(); });
        var save = Ui.Button(win, T("Save"), () => { result = true; win.Close(); }, main: true);
        win.Content = Ui.Rows(null, MessageRow(win, "?", "AccentBlue", question), Ui.Bottom(null, discard, Ui.Cancel(win), save));
        win.ShowDialog();
        return result;
    }

    /// <summary>Shows the certificate of a server that Windows cannot verify. Enter does not accept it.</summary>
    public static bool AskToTrust(Window owner, UnknownCertificateException certificate)
    {
        bool result = false;
        var win = Ui.Dialog(owner, T("Unknown certificate"), 600);
        var details = Ui.Text($"{T("Issued to")}: {certificate.Subject}\n{T("Valid until")}: {certificate.Expires:d}\nSHA-256:\n{certificate.Fingerprint}");
        details.FontFamily = new System.Windows.Media.FontFamily("Consolas");
        details.Margin = new Thickness(48, 12, 0, 0);
        var trust = Ui.Button(win, T("Trust this certificate"), () => { result = true; win.Close(); });
        var cancel = Ui.Cancel(win);
        cancel.IsDefault = true;
        win.Content = Ui.Rows(null,
            MessageRow(win, "!", certificate.HasChanged ? "AccentRed" : "AccentAmber",
                (certificate.HasChanged ? T("The certificate of {0} is not the one you accepted before.", certificate.Server) : T("Windows cannot verify the certificate of {0}.", certificate.Server))
                + "\n\n" + T("Another computer could be pretending to be this server. Continue only when the fingerprint is the same as the one from the owner of the server.")),
            details, Ui.Bottom(null, trust, cancel));
        win.ShowDialog();
        return result;
    }

    /// <param name="accentHex">The usual color of the meaning; the theme decides the exact, readable shade.</param>
    public static void ShowInfo(Window owner, string title, string message, string glyph = "i", string accentHex = "#38BDF8")
    {
        var win = Ui.Dialog(owner, title.TrimEnd('…'), 520);
        string color = accentHex switch { "#EF4444" => "AccentRed", "#F59E0B" => "AccentAmber", "#22C55E" => "AccentGreen", _ => "AccentBlue" };
        win.Content = Ui.Rows(null, MessageRow(win, glyph is "⚠" or "✕" ? "!" : glyph == "ℹ" ? "i" : glyph, color, message), Ui.Bottom(null, Ui.Button(win, "OK", win.Close, main: true)));
        win.ShowDialog();
    }

    private static UIElement MessageRow(Window win, string glyph, string color, string message)
    {
        var accent = (SolidColorBrush)win.FindResource(color);
        var badge = new Border
        {
            Width = 34, Height = 34, CornerRadius = new CornerRadius(17), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 0, 14, 0),
            Background = new SolidColorBrush(Color.FromArgb(38, accent.Color.R, accent.Color.G, accent.Color.B)),
            Child = new TextBlock { Text = glyph, FontSize = 17, FontWeight = FontWeights.Bold, Foreground = accent, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
        };
        var row = new DockPanel();
        row.Children.Add(badge);
        var text = Ui.Text(message, size: 13);
        text.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(new ScrollViewer { Content = text, MaxHeight = 420, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        return row;
    }

    // ── A file that already exists ──

    public enum ConflictResolution { Replace, KeepBoth, ReplaceOlder, Skip, Cancel }

    public static (ConflictResolution Action, bool ApplyAll) ShowConflictDialog(Window owner, string sourcePath, string targetPath)
    {
        var source = new FileInfo(SafeCopy.Long(sourcePath));
        var target = new FileInfo(SafeCopy.Long(targetPath));
        double difference = (source.LastWriteTimeUtc - target.LastWriteTimeUtc).TotalSeconds;
        var win = Ui.Dialog(owner, T("Copy"), 680);

        Border Card(string label, FileInfo file, string path, bool newer)
        {
            var s = new StackPanel();
            s.Children.Add(Ui.Text(label + (newer ? " · " + T("Newer") : Math.Abs(difference) <= 2 ? " · " + T("same date") : ""), newer ? "AccentGreen" : "TextSecondary", 12, bold: true));
            var size = Ui.Text(FileEntryItem.FormatBytes(file.Length), size: 15, bold: true);
            size.Margin = new Thickness(0, 6, 0, 2);
            s.Children.Add(size);
            s.Children.Add(Ui.Note(file.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")));
            var folder = Ui.Note(Path.GetDirectoryName(path) ?? "");
            folder.TextWrapping = TextWrapping.NoWrap;
            folder.TextTrimming = TextTrimming.CharacterEllipsis;
            folder.ToolTip = folder.Text;
            folder.Margin = new Thickness(0, 6, 0, 0);
            s.Children.Add(folder);
            var card = new Border { Child = s, CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 12, 14, 12), BorderThickness = new Thickness(newer ? 2 : 1) };
            card.SetResourceReference(Border.BackgroundProperty, "BgSurface");
            card.SetResourceReference(Border.BorderBrushProperty, newer ? "AccentGreen" : "BorderSubtle");
            return card;
        }

        var cards = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2, Margin = new Thickness(-5, 14, -5, 0) };
        foreach (var card in new[] { Card(T("Arriving"), source, sourcePath, difference > 2), Card(T("Already there"), target, targetPath, difference < -2) })
        {
            card.Margin = new Thickness(5, 0, 5, 0);
            cards.Children.Add(card);
        }

        var all = Ui.Check(T("Do the same with all other files"), false);
        all.Margin = new Thickness(0, 14, 0, 0);
        var note = Ui.Note(T("Replaced files go to the Recycle Bin, and Ctrl+Z brings them back."));
        note.Margin = new Thickness(0, 10, 0, 0);
        if (!FileSystemService.HasRecycleBin(targetPath)) note.Text = T("This disk has no Recycle Bin.");

        var chosen = ConflictResolution.Cancel;
        Button Choose(string text, ConflictResolution r, bool main = false) => Ui.Button(win, text, () => { chosen = r; win.DialogResult = true; }, main);
        win.Content = Ui.Rows(null, Ui.Text(T("“{0}” already exists here.", Path.GetFileName(targetPath)), size: 15, bold: true), cards, all, note,
            Ui.Bottom(null, Ui.Cancel(win), Choose(T("Skip"), ConflictResolution.Skip), Choose(T("Only older"), ConflictResolution.ReplaceOlder), Choose(T("Keep both"), ConflictResolution.KeepBoth), Choose(T("Replace"), ConflictResolution.Replace, main: true)));
        win.ShowDialog();
        return (chosen, all.IsChecked == true);
    }

    /// <returns>True to replace, false to leave out the files that exist, null to cancel.</returns>
    public static bool? ShowReplaceOnServer(Window owner, string names)
    {
        bool? result = null;
        var win = Ui.Dialog(owner, T("Replace files on the server?"), 560);
        win.Content = Ui.Rows(null, MessageRow(win, "?", "AccentAmber", names), Ui.Bottom(null, Ui.Cancel(win),
            Ui.Button(win, T("Skip these"), () => { result = false; win.Close(); }), Ui.Button(win, T("Replace"), () => { result = true; win.Close(); }, main: true)));
        win.ShowDialog();
        return result;
    }

    // ── Servers ──

    public static (RemoteSite? Site, string? Password) ShowSiteManager(Window owner)
    {
        var sites = RemoteClientService.LoadSites();
        RemoteSite? chosen = null;
        string? password = null;
        var win = Ui.Dialog(owner, T("FTP, FTPS and SFTP sites"), 740);

        var list = new ListBox { DisplayMemberPath = "Name", Margin = new Thickness(0, 0, 18, 0), MinHeight = 300 };
        var name = Ui.Input();
        var protocol = Ui.Choice(new[] { ("FTPS", "FTPS"), ("FTP", "FTP"), ("SFTP", "SFTP") }, "FTPS");
        var host = Ui.Input();
        var port = Ui.Input("21");
        var user = Ui.Input();
        var secret = new PasswordBox { MinHeight = 28 };
        var keep = Ui.Check(T("Remember in the Credential Manager of Windows"), false);
        var folder = Ui.Input("/");
        var warning = Ui.Note(T("Plain FTP sends passwords unencrypted."));
        warning.SetResourceReference(TextBlock.ForegroundProperty, "AccentAmber");
        warning.Margin = new Thickness(0, 8, 0, 0);

        void ShowProtocol()
        {
            string p = (string)protocol.SelectedValue;
            bool sftp = p == "SFTP";
            secret.IsEnabled = keep.IsEnabled = !sftp;
            warning.Visibility = p == "FTPS" ? Visibility.Collapsed : Visibility.Visible;
            warning.Text = T(sftp ? "SFTP opens in a terminal, which asks for the password itself." : "Plain FTP sends passwords unencrypted.");
            if (port.Text is "21" or "22" or "") port.Text = sftp ? "22" : "21";
        }
        protocol.SelectionChanged += (_, _) => ShowProtocol();

        void Fill(RemoteSite s)
        {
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
                Username = user.Text.Trim().Length > 0 ? user.Text.Trim() : "anonymous",
                RemotePath = path.StartsWith("/", StringComparison.Ordinal) ? path : "/" + path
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
            RemoteClientService.SaveSites(sites);
            KeepPassword(s);
        }

        void KeepPassword(RemoteSite s)
        {
            if (keep.IsChecked == true && s.Protocol != "SFTP" && secret.Password.Length > 0) CredentialStore.Write(s, secret.Password);
            else CredentialStore.Delete(s);
        }

        void Connect()
        {
            if (Read() is not { } s) return;
            if (sites.Any(x => x.Name.Equals(s.Name, StringComparison.OrdinalIgnoreCase))) Save(s);
            chosen = s;
            password = secret.Password;
            win.DialogResult = true;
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
        form.Children.Add(keep);
        form.Children.Add(Ui.Field(T("Folder:"), folder));
        form.Children.Add(warning);

        var both = new Grid();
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
        var remove = Ui.Button(win, T("Remove"), () =>
        {
            if (list.SelectedItem is not RemoteSite s) return;
            sites.Remove(s);
            CredentialStore.Delete(s);
            RemoteClientService.SaveSites(sites);
            Reload(null);
            ShowEmpty();
        });
        var save = Ui.Button(win, T("Save"), () => { if (Read() is { } s) { Save(s); Reload(s.Name); ShowEmpty(); } });
        win.Content = Ui.Rows(null, both, Ui.Bottom(null, remove, save, Ui.Cancel(win), Ui.Button(win, T("Connect"), Connect, main: true)));
        ShowProtocol();
        Reload(null);
        ShowEmpty();
        win.Loaded += (_, _) => (sites.Count > 0 ? (UIElement)list : host).Focus();
        win.ShowDialog();
        return (chosen, password);
    }

    // ── Names of many files ──

    public static int ShowMultiRenameDialog(Window owner, List<FileEntryItem> items)
    {
        var files = items.Where(i => !i.IsParentEntry && !i.IsRemote).ToList();
        if (files.Count == 0) return 0;
        int renamed = 0;
        var win = Ui.Dialog(owner, T("Rename many files"), 860, 580);

        var find = Ui.Input();
        var replace = Ui.Input();
        var prefix = Ui.Input();
        prefix.ToolTip = T("for example: Trip_[C]_");
        var strip = Ui.Check(T("Remove diacritics (ą → a)"), false);
        var fields = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3, Margin = new Thickness(-5, 0, -5, 0) };
        foreach (var f in new[] { Ui.Field(T("Find:"), find, 0), Ui.Field(T("Replace with:"), replace, 0), Ui.Field(T("Prefix:"), prefix, 0) })
        {
            f.Margin = new Thickness(5, 0, 5, 0);
            fields.Children.Add(f);
        }

        var table = Ui.Table((T("Now"), "Key", 0), (T("After"), "Value", 0));
        var note = Ui.Note("");

        List<(FileEntryItem Item, string NewName)> Plan()
        {
            int number = 1, digits = Math.Max(2, files.Count.ToString().Length);
            return files.Select(it =>
            {
                string old = Path.GetFileName(it.FullPath.TrimEnd('\\'));
                string stem = it.IsDirectory ? old : Path.GetFileNameWithoutExtension(old), ext = it.IsDirectory ? "" : Path.GetExtension(old);
                if (find.Text.Length > 0) stem = stem.Replace(find.Text, replace.Text);
                stem = prefix.Text.Replace("[C]", (number++).ToString(new string('0', digits))) + stem;
                if (strip.IsChecked == true) stem = ProToolsService.StripDiacritics(stem);
                return (it, stem + ext);
            }).ToList();
        }

        var apply = Ui.Button(win, T("Rename|many"), () =>
        {
            var plan = Plan().Where(p => p.NewName != Path.GetFileName(p.Item.FullPath.TrimEnd('\\'))).ToList();
            (renamed, var errors) = RenameAll(plan);
            if (errors.Count > 0) ShowInfo(win, T("Rename many files"), string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
            win.DialogResult = true;
        }, main: true);

        void Refresh()
        {
            var plan = Plan();
            table.ItemsSource = plan.Select(p => new KeyValuePair<string, string>(Path.GetFileName(p.Item.FullPath.TrimEnd('\\')), p.NewName)).ToList();
            var changes = plan.Where(p => p.NewName != Path.GetFileName(p.Item.FullPath.TrimEnd('\\'))).ToList();
            string? problem = FindRenameProblem(changes);
            note.Text = problem ?? T("{0} of {1} names change", changes.Count, plan.Count);
            note.SetResourceReference(TextBlock.ForegroundProperty, problem != null ? "AccentRed" : "TextSecondary");
            apply.IsEnabled = problem == null && changes.Count > 0;
        }
        foreach (var box in new[] { find, replace, prefix }) box.TextChanged += (_, _) => Refresh();
        strip.Click += (_, _) => Refresh();
        Refresh();
        win.Content = Ui.Rows(table, fields, strip, table, Ui.Bottom(note, Ui.Cancel(win), apply));
        win.Loaded += (_, _) => find.Focus();
        win.ShowDialog();
        return renamed;
    }

    /// <summary>Two files with the same new name, a name already taken by another file, or a name that Windows does not accept.</summary>
    private static string? FindRenameProblem(List<(FileEntryItem Item, string NewName)> plan)
    {
        var leaving = new HashSet<string>(plan.Select(p => p.Item.FullPath), StringComparer.OrdinalIgnoreCase);
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (it, name) in plan)
        {
            if (name.Trim().Length == 0 || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) return T("A name cannot contain \\ / : * ? \" < > | or end with a dot.");
            string target = Path.Combine(Path.GetDirectoryName(it.FullPath)!, name);
            if (!taken.Add(target) || (!leaving.Contains(target) && (File.Exists(target) || Directory.Exists(target)))) return T("Two files would be named {0}.", name);
        }
        return null;
    }

    private static (int Renamed, List<string> Errors) RenameAll(List<(FileEntryItem Item, string NewName)> plan)
    {
        var action = new UndoAction { Title = $"{T("Rename")}: {plan.Count}" };
        var errors = new List<string>();
        var second = new List<(string Middle, string Target, FileEntryItem Item)>();
        // Names that swap among the files (a → b, b → a) go through a temporary one
        var leaving = new HashSet<string>(plan.Select(p => p.Item.FullPath), StringComparer.OrdinalIgnoreCase);
        int renamed = 0;

        bool Rename(string from, string to, bool isFolder)
        {
            try
            {
                SafeCopy.Rename(from, to);
                action.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to, IsDirectory = isFolder });
                return true;
            }
            catch (IOException ex) { errors.Add($"{from}\n{ex.Message}"); return false; }
        }

        foreach (var (it, name) in plan)
        {
            string target = Path.Combine(Path.GetDirectoryName(it.FullPath)!, name);
            if (!leaving.Contains(target) || target.Equals(it.FullPath, StringComparison.OrdinalIgnoreCase))
            {
                if (Rename(it.FullPath, target, it.IsDirectory)) renamed++;
                continue;
            }
            string middle = it.FullPath + "." + Guid.NewGuid().ToString("N").Substring(0, 8);
            if (Rename(it.FullPath, middle, it.IsDirectory)) second.Add((middle, target, it));
        }
        foreach (var (middle, target, it) in second)
        {
            if (Rename(middle, target, it.IsDirectory)) renamed++;
            else Rename(middle, it.FullPath, it.IsDirectory);
        }
        HistoryService.Record(action);
        return (renamed, errors);
    }

    // ── Checksums ──

    public static void ShowHashesDialog(Window owner, string fileName, string sha256, string md5)
    {
        var win = Ui.Dialog(owner, $"{T("Checksums")} — {fileName}", 640);
        TextBox Line(string value) => new() { Text = value, IsReadOnly = true, FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12.5, Padding = new Thickness(6, 5, 6, 5) };
        var sha = Line(sha256);
        var expected = Ui.Input();
        var result = Ui.Note("");
        result.Margin = new Thickness(1, 6, 0, 0);
        expected.TextChanged += (_, _) =>
        {
            string e = expected.Text.Trim();
            bool same = e.Equals(sha256, StringComparison.OrdinalIgnoreCase) || e.Equals(md5, StringComparison.OrdinalIgnoreCase);
            result.Text = e.Length == 0 ? "" : T(same ? "The checksums match." : "The checksums differ.");
            result.SetResourceReference(TextBlock.ForegroundProperty, same ? "AccentGreen" : "AccentRed");
        };
        win.Content = Ui.Rows(null, Ui.Field("SHA-256", sha, 0), Ui.Field("MD5", Line(md5)), Ui.Field(T("Paste a checksum to compare:"), expected), result,
            Ui.Bottom(null, Ui.Button(win, T("Copy") + " SHA-256", () => { try { System.Windows.Clipboard.SetText(sha256); } catch (System.Runtime.InteropServices.ExternalException) { } }), Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
    }

    // ── Settings ──

    public sealed class AppSetup
    {
        public string Theme = "system", Language = "en", Icons = "color", DefaultSort = "date_desc";
        public bool ShowHidden, ConfirmDelete = true, FoldersFirst, TypingFilters = true, AutoSizes = true, CheckUpdates = true;
        public double SpeedLimit, FontSize = 12;
        public int TooltipDelayMs = 1800;
    }

    public static bool ShowSetupDialog(Window owner, AppSetup cfg, IEnumerable<(string Id, string Title)> icons)
    {
        var win = Ui.Dialog(owner, T("MarGib Files Settings"), 720);
        var theme = Ui.Choice(ThemeService.Ids.Select(x => (x, ThemeService.Title(x))), cfg.Theme);
        var language = Ui.Choice(SupportedLanguages.Select(l => (l.Code, l.DisplayName)), cfg.Language);
        var icon = Ui.Choice(icons, cfg.Icons);
        var size = Ui.Choice(new[] { 10, 11, 11.5, 12, 13, 14, 15, 16, 18 }.Select(x => (x, x.ToString("0.#"))), cfg.FontSize);
        var sort = Ui.Choice(new[] { ("date_desc", T("Date, newest first")), ("date_asc", T("Date, oldest first")), ("name_asc", T("Name")), ("size_desc", T("Size")), ("ext_asc", T("Kind")) }, cfg.DefaultSort);
        var delay = Ui.Choice(new[] { 400, 800, 1800, 3000 }.Select(x => (x, $"{x / 1000.0:0.0} s")), cfg.TooltipDelayMs);
        var limit = Ui.Choice(new double[] { 0, 1, 5, 10, 25, 50, 100, 200 }.Select(x => (x, x == 0 ? T("No limit") : $"{x:0} MB/s")), cfg.SpeedLimit);
        var hidden = Ui.Check(T("Show hidden files"), cfg.ShowHidden);
        var first = Ui.Check(T("Folders before files"), cfg.FoldersFirst);
        var typing = Ui.Check(T("Typing filters the list"), cfg.TypingFilters);
        var sizes = Ui.Check(T("Calculate folder sizes automatically"), cfg.AutoSizes);
        var ask = Ui.Check(T("Ask before moving to Recycle Bin"), cfg.ConfirmDelete);
        var updates = Ui.Check(T("Look for new versions by itself"), cfg.CheckUpdates);

        StackPanel Section(string title, params UIElement[] parts)
        {
            var s = new StackPanel();
            s.Children.Add(Ui.Text(title, "AccentBlue", 13, bold: true));
            foreach (var p in parts) s.Children.Add(p);
            return s;
        }
        var columns = new Grid();
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        var left = Section(T("Appearance"), Ui.Field(T("Theme:"), theme), Ui.Field(T("Language:"), language), Ui.Field(T("Toolbar icons:"), icon), Ui.Field(T("Text size:"), size), Ui.Field(T("Tooltip delay:"), delay));
        var right = Section(T("File list"), Ui.Field(T("Sort new folders by:"), sort), hidden, first, typing, sizes);
        var work = Section(T("Operations"), Ui.Field(T("Copying speed limit:"), limit), ask, updates);
        work.Margin = new Thickness(0, 20, 0, 0);
        right.Children.Add(work);
        Grid.SetColumn(right, 2);
        columns.Children.Add(left);
        columns.Children.Add(right);

        bool saved = false;
        var ok = Ui.Button(win, T("Save"), () =>
        {
            cfg.Theme = (string)theme.SelectedValue;
            cfg.Language = (string)language.SelectedValue;
            cfg.Icons = (string)icon.SelectedValue;
            if (size.SelectedValue is double s) cfg.FontSize = s;
            cfg.DefaultSort = (string)sort.SelectedValue;
            if (delay.SelectedValue is int d) cfg.TooltipDelayMs = d;
            if (limit.SelectedValue is double l) cfg.SpeedLimit = l;
            cfg.ShowHidden = hidden.IsChecked == true;
            cfg.FoldersFirst = first.IsChecked == true;
            cfg.TypingFilters = typing.IsChecked == true;
            cfg.AutoSizes = sizes.IsChecked == true;
            cfg.ConfirmDelete = ask.IsChecked == true;
            cfg.CheckUpdates = updates.IsChecked == true;
            saved = true;
            win.Close();
        }, main: true);
        win.Content = Ui.Rows(null, columns, Ui.Bottom(null, Ui.Cancel(win), ok));
        win.ShowDialog();
        return saved;
    }
}
