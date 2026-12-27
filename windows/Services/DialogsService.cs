using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MarGibFiles.Models;
using Color = System.Windows.Media.Color;
using TextBox = System.Windows.Controls.TextBox;
using ComboBox = System.Windows.Controls.ComboBox;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ListBox = System.Windows.Controls.ListBox;
using MessageBox = System.Windows.MessageBox;

namespace MarGibFiles.Services;

public static class DialogsService
{
    public static string? PromptText(Window owner, string title, string label, string initial = "")
    {
        string? res = null;
        var win = new Window
        {
            Title = title, Width = 430, Height = 175, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup")
        };
        var sp = new StackPanel { Margin = new Thickness(16) };
        sp.Children.Add(new TextBlock { Text = label, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 0, 0, 6), FontSize = 12 });
        var tb = new TextBox { Text = initial, Style = (Style)owner.FindResource("SearchFieldStyle") };
        var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, Margin = new Thickness(0, 14, 0, 0) };
        var ok = new Button { Content = "OK", IsDefault = true, Style = (Style)owner.FindResource("PrimaryButton"), Padding = new Thickness(16, 5, 16, 5), Margin = new Thickness(0, 0, 6, 0) };
        var cancel = new Button { Content = "Cancel", IsCancel = true, Style = (Style)owner.FindResource("ActionButton"), Padding = new Thickness(14, 5, 14, 5) };
        ok.Click += (_, _) => { res = tb.Text; win.DialogResult = true; };
        row.Children.Add(ok); row.Children.Add(cancel);
        sp.Children.Add(tb); sp.Children.Add(row);
        win.Content = sp;
        tb.SelectAll(); tb.Focus();
        return win.ShowDialog() == true ? res : null;
    }

    public static (RemoteSite? Site, string? Password) ShowSiteManager(Window owner)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var sites = RemoteClientService.LoadSites();
        RemoteSite? chosen = null;
        string? chosenPw = null;

        var win = new Window
        {
            Title = pl ? "Menedżer serwerów — FTP / FTPS / SFTP" : "Site Manager — FTP / FTPS / SFTP",
            Width = 700, SizeToContent = SizeToContent.Height, MinHeight = 440,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup")
        };

        var root = new Grid { Margin = new Thickness(14) };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(210) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var lb = new ListBox
        {
            Background = (System.Windows.Media.Brush)owner.FindResource("BgInput"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            BorderBrush = (System.Windows.Media.Brush)owner.FindResource("BorderControl"),
            DisplayMemberPath = "Name",
            Margin = new Thickness(0, 0, 12, 0)
        };
        foreach (var s in sites) lb.Items.Add(s);
        Grid.SetColumn(lb, 0);
        root.Children.Add(lb);

        var form = new StackPanel();
        TextBox Field(string lbl, string val = "")
        {
            form.Children.Add(new TextBlock { Text = lbl, FontSize = 11, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 6, 0, 2) });
            var tb = new TextBox { Text = val, Style = (Style)owner.FindResource("SearchFieldStyle") };
            form.Children.Add(tb);
            return tb;
        }

        var tbName = Field(pl ? "Nazwa połączenia" : "Site Name", "My Server");
        form.Children.Add(new TextBlock { Text = pl ? "Protokół" : "Protocol", FontSize = 11, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 6, 0, 2) });
        var cmbProto = new ComboBox { ItemsSource = new[] { "FTP", "FTPS", "SFTP" }, SelectedIndex = 0, Height = 28 };
        form.Children.Add(cmbProto);
        var tbHost = Field(pl ? "Host / IP" : "Host / IP", "");
        var tbPort = Field(pl ? "Port (21 FTP/FTPS, 22 SFTP)" : "Port (21 FTP/FTPS, 22 SFTP)", "21");
        var tbUser = Field(pl ? "Użytkownik" : "Username", "anonymous");
        form.Children.Add(new TextBlock { Text = pl ? "Hasło (tylko na sesję — nie jest zapisywane)" : "Password (session only — never saved to disk)", FontSize = 11, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 6, 0, 2) });
        var pb = new PasswordBox { Padding = new Thickness(6, 4, 6, 4), Background = (System.Windows.Media.Brush)owner.FindResource("BgInput"), Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary") };
        form.Children.Add(pb);
        var tbPath = Field(pl ? "Ścieżka zdalna" : "Remote Path", "/");

        lb.SelectionChanged += (_, _) =>
        {
            if (lb.SelectedItem is RemoteSite s)
            {
                tbName.Text = s.Name; cmbProto.SelectedItem = s.Protocol; tbHost.Text = s.Host;
                tbPort.Text = s.Port.ToString(); tbUser.Text = s.Username; tbPath.Text = s.RemotePath;
            }
        };
        cmbProto.SelectionChanged += (_, _) =>
        {
            if (cmbProto.SelectedItem is string pr)
                tbPort.Text = pr == "SFTP" ? "22" : "21";
        };

        var btns = new WrapPanel { Margin = new Thickness(0, 14, 0, 0), HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        var bSave = new Button { Content = pl ? "💾 Zapisz" : "💾 Save", Style = (Style)owner.FindResource("ActionButton"), Margin = new Thickness(0, 0, 6, 0) };
        var bDel = new Button { Content = pl ? "🗑 Usuń" : "🗑 Delete", Style = (Style)owner.FindResource("ActionButton"), Margin = new Thickness(0, 0, 6, 0) };
        var bConn = new Button { Content = pl ? "⚡ Połącz" : "⚡ Connect", Style = (Style)owner.FindResource("PrimaryButton") };

        RemoteSite ReadSite()
        {
            int.TryParse(tbPort.Text, out int p);
            string proto = cmbProto.SelectedItem as string ?? "FTP";
            return new RemoteSite
            {
                Name = string.IsNullOrWhiteSpace(tbName.Text) ? tbHost.Text : tbName.Text.Trim(),
                Protocol = proto,
                Host = tbHost.Text.Trim(),
                Port = p > 0 ? p : (proto == "SFTP" ? 22 : 21),
                Username = tbUser.Text.Trim(),
                RemotePath = string.IsNullOrWhiteSpace(tbPath.Text) ? "/" : tbPath.Text.Trim()
            };
        }

        bSave.Click += (_, _) =>
        {
            var s = ReadSite();
            if (string.IsNullOrWhiteSpace(s.Host)) return;
            sites.RemoveAll(x => x.Name.Equals(s.Name, StringComparison.OrdinalIgnoreCase));
            sites.Add(s);
            RemoteClientService.SaveSites(sites);
            lb.Items.Clear(); foreach (var x in sites) lb.Items.Add(x);
        };
        bDel.Click += (_, _) =>
        {
            if (lb.SelectedItem is RemoteSite s) { sites.Remove(s); RemoteClientService.SaveSites(sites); lb.Items.Remove(s); }
        };
        bConn.Click += (_, _) =>
        {
            var s = ReadSite();
            if (string.IsNullOrWhiteSpace(s.Host)) return;
            chosen = s; chosenPw = pb.Password; win.DialogResult = true;
        };

        btns.Children.Add(bSave); btns.Children.Add(bDel); btns.Children.Add(bConn);
        form.Children.Add(btns);
        Grid.SetColumn(form, 1);
        root.Children.Add(form);

        win.Content = root;
        return win.ShowDialog() == true ? (chosen, chosenPw) : (null, null);
    }

    public static int ShowMultiRenameDialog(Window owner, List<FileEntryItem> items)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var files = items.Where(i => !i.IsParentEntry && !i.IsRemote).ToList();
        if (files.Count == 0) return 0;

        int renamed = 0;
        var win = new Window
        {
            Title = pl ? $"Masowa zmiana nazw ({files.Count} elem.)" : $"Multi-Rename Tool ({files.Count} items)",
            Width = 660, Height = 460,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup")
        };

        var root = new Grid { Margin = new Thickness(14) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var inputs = new WrapPanel { Margin = new Thickness(0, 0, 0, 10) };
        inputs.Children.Add(new TextBlock { Text = pl ? "Szukaj: " : "Find: ", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), VerticalAlignment = VerticalAlignment.Center });
        var tbFind = new TextBox { Width = 120, Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 0, 10, 0) };
        inputs.Children.Add(tbFind);
        inputs.Children.Add(new TextBlock { Text = pl ? "Zamień: " : "Replace: ", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), VerticalAlignment = VerticalAlignment.Center });
        var tbRepl = new TextBox { Width = 120, Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 0, 10, 0) };
        inputs.Children.Add(tbRepl);
        inputs.Children.Add(new TextBlock { Text = pl ? "Prefiks: " : "Prefix: ", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), VerticalAlignment = VerticalAlignment.Center });
        var tbPref = new TextBox { Width = 100, Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 0, 12, 0) };
        inputs.Children.Add(tbPref);
        var chkStrip = new System.Windows.Controls.CheckBox
        {
            Content = UiStrings.StripDiacritics,
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            VerticalAlignment = VerticalAlignment.Center
        };
        inputs.Children.Add(chkStrip);
        Grid.SetRow(inputs, 0);
        root.Children.Add(inputs);

        var preview = new TextBox
        {
            IsReadOnly = true, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgInput"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12, Padding = new Thickness(10)
        };
        Grid.SetRow(preview, 1);
        root.Children.Add(preview);

        List<(FileEntryItem Item, string NewName)> BuildPlan()
        {
            var plan = new List<(FileEntryItem, string)>();
            int idx = 1;
            foreach (var it in files)
            {
                string stem = it.IsDirectory ? it.Name : Path.GetFileNameWithoutExtension(it.Name);
                string ext = it.IsDirectory ? "" : Path.GetExtension(it.Name);
                if (!string.IsNullOrEmpty(tbFind.Text))
                    stem = stem.Replace(tbFind.Text, tbRepl.Text);
                string pref = tbPref.Text.Replace("[C]", idx.ToString("000"));
                string outStem = pref + stem;
                if (chkStrip.IsChecked == true) outStem = ProToolsService.StripDiacritics(outStem);
                plan.Add((it, outStem + ext));
                idx++;
            }
            return plan;
        }

        void RefreshPreview()
        {
            var lines = BuildPlan().Select(p => $"{p.Item.Name}   →   {p.NewName}");
            preview.Text = string.Join("\n", lines);
        }

        tbFind.TextChanged += (_, _) => RefreshPreview();
        tbRepl.TextChanged += (_, _) => RefreshPreview();
        tbPref.TextChanged += (_, _) => RefreshPreview();
        chkStrip.Checked += (_, _) => RefreshPreview();
        chkStrip.Unchecked += (_, _) => RefreshPreview();
        RefreshPreview();

        var bApply = new Button { Content = pl ? "✓ Zmień nazwy" : "✓ Apply Rename", Style = (Style)owner.FindResource("PrimaryButton"), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
        bApply.Click += (_, _) =>
        {
            var plan = BuildPlan().Where(p => p.NewName != p.Item.Name).ToList();
            if (plan.Count == 0) { win.DialogResult = false; return; }
            string? problem = FindRenameProblem(plan);
            if (problem != null) { ShowInfo(win, UiStrings.Rename, problem, "⚠", "#F59E0B"); return; }
            (renamed, var errors) = RenameAll(plan);
            if (errors.Count > 0) ShowInfo(win, UiStrings.Rename, string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
            win.DialogResult = true;
        };
        Grid.SetRow(bApply, 2);
        root.Children.Add(bApply);

        win.Content = root;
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
            if (name.Trim().Length == 0 || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
                return $"{it.Name} → {name}\n" + UiStrings.Pick("Windows does not accept this name.", "Windows nie przyjmuje takiej nazwy.", "Windows akzeptiert diesen Namen nicht.", "Windows n’accepte pas ce nom.", "Windows non accetta questo nome.", "Windows no acepta este nombre.", "Windows accepteert deze naam niet.", "O Windows não aceita este nome.", "Windows tento název nepřijímá.", "Windows не приймає цю назву.");
            string target = Path.Combine(Path.GetDirectoryName(it.FullPath)!, name);
            if (!taken.Add(target) || (!leaving.Contains(target) && (File.Exists(target) || Directory.Exists(target))))
                return $"{it.Name} → {name}\n" + UiStrings.Pick("This name would appear twice. Nothing was renamed.", "Ta nazwa wystąpiłaby dwa razy. Niczego nie zmieniono.", "Dieser Name käme doppelt vor. Es wurde nichts umbenannt.", "Ce nom apparaîtrait deux fois. Rien n’a été renommé.", "Questo nome comparirebbe due volte. Nulla è stato rinominato.", "Este nombre aparecería dos veces. No se ha cambiado nada.", "Deze naam zou dubbel voorkomen. Er is niets gewijzigd.", "Este nome apareceria duas vezes. Nada foi alterado.", "Tento název by byl dvakrát. Nic se nepřejmenovalo.", "Ця назва повторилася б. Нічого не перейменовано.");
        }
        return null;
    }

    private static (int Renamed, List<string> Errors) RenameAll(List<(FileEntryItem Item, string NewName)> plan)
    {
        var action = new UndoAction { Title = $"{UiStrings.Rename}: {plan.Count}" };
        var errors = new List<string>();
        var second = new List<(string Middle, string Target, FileEntryItem Item)>();
        // Names that swap among the files (a → b, b → a) go through a temporary one
        var leaving = new HashSet<string>(plan.Select(p => p.Item.FullPath), StringComparer.OrdinalIgnoreCase);
        int renamed = 0;

        void Rename(string from, string to, bool isFolder, bool counts)
        {
            try
            {
                SafeCopy.Rename(from, to);
                action.Steps.Add(new UndoStep { Kind = UndoStepKind.Moved, From = from, To = to, IsDirectory = isFolder });
                if (counts) renamed++;
            }
            catch (IOException ex) { errors.Add($"{from}\n{ex.Message}"); }
        }

        foreach (var (it, name) in plan)
        {
            string target = Path.Combine(Path.GetDirectoryName(it.FullPath)!, name);
            if (!leaving.Contains(target) || target.Equals(it.FullPath, StringComparison.OrdinalIgnoreCase)) { Rename(it.FullPath, target, it.IsDirectory, true); continue; }
            string middle = it.FullPath + "." + Guid.NewGuid().ToString("N").Substring(0, 8);
            int before = errors.Count;
            Rename(it.FullPath, middle, it.IsDirectory, false);
            if (errors.Count == before) second.Add((middle, target, it));
        }
        foreach (var (middle, target, it) in second)
        {
            int before = errors.Count;
            Rename(middle, target, it.IsDirectory, true);
            if (errors.Count > before) Rename(middle, it.FullPath, it.IsDirectory, false);
        }
        HistoryService.Record(action);
        return (renamed, errors);
    }

    public static void ShowHashesDialog(Window owner, string fileName, string sha256, string md5)
    {
        var win = new Window
        {
            Title = $"Checksums — {fileName}", Width = 620, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup")
        };
        var sp = new StackPanel { Margin = new Thickness(16) };
        sp.Children.Add(new TextBlock { Text = "SHA-256", FontWeight = FontWeights.Bold, Foreground = (System.Windows.Media.Brush)owner.FindResource("AccentBlue"), FontSize = 11 });
        sp.Children.Add(new TextBox { Text = sha256, IsReadOnly = true, Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 2, 0, 10), FontFamily = new System.Windows.Media.FontFamily("Consolas") });
        sp.Children.Add(new TextBlock { Text = "MD5", FontWeight = FontWeights.Bold, Foreground = (System.Windows.Media.Brush)owner.FindResource("AccentGreen"), FontSize = 11 });
        sp.Children.Add(new TextBox { Text = md5, IsReadOnly = true, Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 2, 0, 10), FontFamily = new System.Windows.Media.FontFamily("Consolas") });
        var bCopy = new Button { Content = "📋 Copy SHA-256", Style = (Style)owner.FindResource("PrimaryButton"), HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        bCopy.Click += (_, _) => { try { System.Windows.Clipboard.SetText(sha256); } catch { } win.Close(); };
        sp.Children.Add(bCopy);
        win.Content = sp;
        win.ShowDialog();
    }

    public static bool ShowConfirm(Window owner, string title, string message, bool isDanger = false)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        bool result = false;
        var win = BuildStyledDialogWindow(owner, title, isDanger ? "#EF4444" : "#38BDF8", isDanger ? "🗑" : "?", message, out var btnRow);
        var btnYes = new Button
        {
            Content = pl ? (isDanger ? "🗑 Usuń" : "✓ Tak") : (isDanger ? "🗑 Delete" : "✓ Yes"),
            IsDefault = true,
            Style = (Style)owner.FindResource("PrimaryButton"),
            Padding = new Thickness(18, 6, 18, 6),
            Margin = new Thickness(0, 0, 8, 0)
        };
        if (isDanger)
        {
            btnYes.Background = btnYes.BorderBrush = new SolidColorBrush(Color.FromRgb(0xC8, 0x1E, 0x1E));
            btnYes.Foreground = System.Windows.Media.Brushes.White;
        }
        var btnNo = new Button
        {
            Content = pl ? "Nie" : "No",
            IsCancel = true,
            Style = (Style)owner.FindResource("ActionButton"),
            Padding = new Thickness(18, 6, 18, 6)
        };
        btnYes.Click += (_, _) => { result = true; win.Close(); };
        btnNo.Click += (_, _) => { result = false; win.Close(); };
        btnRow.Children.Add(btnYes);
        btnRow.Children.Add(btnNo);
        win.ShowDialog();
        return result;
    }

    public static void ShowInfo(Window owner, string title, string message, string glyph = "ℹ", string accentHex = "#38BDF8")
    {
        var win = BuildStyledDialogWindow(owner, title, accentHex, glyph, message, out var btnRow);
        var btnOk = new Button
        {
            Content = "OK",
            IsDefault = true,
            IsCancel = true,
            Style = (Style)owner.FindResource("PrimaryButton"),
            Padding = new Thickness(24, 6, 24, 6)
        };
        btnOk.Click += (_, _) => win.Close();
        btnRow.Children.Add(btnOk);
        win.ShowDialog();
    }

    private static Window BuildStyledDialogWindow(Window owner, string title, string accentHex, string glyph, string message, out StackPanel btnRow)
    {
        // Callers name the meaning by its usual color; the theme decides the exact, readable shade
        var accent = (SolidColorBrush)owner.FindResource(accentHex switch { "#EF4444" => "AccentRed", "#F59E0B" => "AccentAmber", "#22C55E" => "AccentGreen", _ => "AccentBlue" });
        var win = new Window
        {
            Width = 440, SizeToContent = SizeToContent.Height,
            WindowStyle = WindowStyle.None,
            AllowsTransparency = true,
            Background = System.Windows.Media.Brushes.Transparent,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            ShowInTaskbar = false
        };

        var card = new Border
        {
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup"),
            BorderBrush = (System.Windows.Media.Brush)owner.FindResource("BorderControl"),
            BorderThickness = new Thickness(1.2),
            CornerRadius = new CornerRadius(12),
            Margin = new Thickness(12),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Colors.Black, BlurRadius = 22, ShadowDepth = 6, Opacity = 0.45 }
        };
        var root = new StackPanel { Margin = new Thickness(20, 16, 20, 18) };

        // Draggable header
        var head = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        head.MouseLeftButtonDown += (_, _) => { try { win.DragMove(); } catch { } };
        var bClose = new Button { Content = "✕", Width = 26, Height = 26, Background = System.Windows.Media.Brushes.Transparent, BorderThickness = new Thickness(0), Foreground = (System.Windows.Media.Brush)owner.FindResource("TextMuted"), Cursor = System.Windows.Input.Cursors.Hand };
        bClose.Click += (_, _) => win.Close();
        DockPanel.SetDock(bClose, Dock.Right);
        head.Children.Add(bClose);
        head.Children.Add(new TextBlock { Text = title, FontSize = 13.5, FontWeight = FontWeights.Bold, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"), VerticalAlignment = VerticalAlignment.Center });
        root.Children.Add(head);

        // Icon + Message
        var body = new DockPanel { Margin = new Thickness(0, 0, 0, 18) };
        var iconBadge = new Border
        {
            Width = 38, Height = 38, CornerRadius = new CornerRadius(19),
            Background = new SolidColorBrush(Color.FromArgb(40, accent.Color.R, accent.Color.G, accent.Color.B)),
            BorderBrush = accent, BorderThickness = new Thickness(1.2),
            Margin = new Thickness(0, 0, 14, 0), VerticalAlignment = VerticalAlignment.Top
        };
        iconBadge.Child = new TextBlock { Text = glyph, FontSize = 16, FontWeight = FontWeights.Bold, Foreground = accent, HorizontalAlignment = System.Windows.HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(iconBadge, Dock.Left);
        body.Children.Add(iconBadge);
        body.Children.Add(new TextBlock { Text = message, FontSize = 12.5, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"), TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, LineHeight = 19 });
        root.Children.Add(body);

        // Action Buttons
        btnRow = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        root.Children.Add(btnRow);

        card.Child = root;
        win.Content = card;
        return win;
    }

    public sealed class AppSetup
    {
        public string Theme { get; set; } = "ocean";
        public bool ShowHidden { get; set; }
        public bool ConfirmDelete { get; set; } = true;
        public int TooltipDelayMs { get; set; } = 1800;
        public double SpeedLimit { get; set; }
        public double FontSize { get; set; } = 12;
        public string DefaultSort { get; set; } = "date_desc"; // date_desc, date_asc, name_asc, size_desc, ext_asc
    }

    public static bool ShowSetupDialog(Window owner, AppSetup cfg)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var win = new Window
        {
            Title = pl ? "Konfiguracja — MarGib Files" : "Setup / Options — MarGib Files",
            Width = 440, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup")
        };
        var sp = new StackPanel { Margin = new Thickness(18) };
        sp.Children.Add(new TextBlock { Text = UiStrings.Pick("Theme:", "Motyw:", "Design:", "Thème :", "Tema:", "Tema:", "Thema:", "Tema:", "Motiv:", "Тема:"), Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), FontSize = 11.5, Margin = new Thickness(0, 0, 0, 3) });
        var cmbTheme = new ComboBox { ItemsSource = ThemeService.Ids.Select(x => new { Id = x, Label = ThemeService.Title(x) }).ToList(), DisplayMemberPath = "Label", SelectedValuePath = "Id", SelectedValue = cfg.Theme, Height = 28, Margin = new Thickness(0, 0, 0, 12) };
        sp.Children.Add(cmbTheme);
        var chkHidden = new CheckBox { Content = pl ? "Pokazuj pliki ukryte domyślnie (Ctrl+H)" : "Show hidden files by default (Ctrl+H)", IsChecked = cfg.ShowHidden, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"), Margin = new Thickness(0, 0, 0, 8) };
        var chkConfirm = new CheckBox { Content = pl ? "Pytaj przed przeniesieniem do Kosza" : "Confirm before moving to Recycle Bin", IsChecked = cfg.ConfirmDelete, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"), Margin = new Thickness(0, 0, 0, 12) };

        sp.Children.Add(chkHidden);
        sp.Children.Add(chkConfirm);

        sp.Children.Add(new TextBlock { Text = UiStrings.Pick("Copying speed limit in MB/s (0 = none):", "Limit szybkości kopiowania w MB/s (0 = bez limitu):", "Tempolimit beim Kopieren in MB/s (0 = keines):", "Limite de vitesse de copie en Mo/s (0 = aucune) :", "Limite di velocità di copia in MB/s (0 = nessuno):", "Límite de velocidad de copia en MB/s (0 = ninguno):", "Snelheidslimiet bij kopiëren in MB/s (0 = geen):", "Limite de velocidade de cópia em MB/s (0 = nenhum):", "Limit rychlosti kopírování v MB/s (0 = bez limitu):", "Обмеження швидкості копіювання в МБ/с (0 = немає):"), Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), FontSize = 11.5, Margin = new Thickness(0, 0, 0, 3) });
        var tbLimit = new TextBox { Text = cfg.SpeedLimit.ToString("0.##"), Margin = new Thickness(0, 0, 0, 10) };
        sp.Children.Add(tbLimit);

        sp.Children.Add(new TextBlock { Text = pl ? "Opóźnienie dymka podpowiedzi (ms):" : "Hover tooltip delay (ms):", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), FontSize = 11.5, Margin = new Thickness(0, 0, 0, 3) });
        var tbDelay = new TextBox { Text = cfg.TooltipDelayMs.ToString(), Style = (Style)owner.FindResource("SearchFieldStyle"), Margin = new Thickness(0, 0, 0, 10) };
        sp.Children.Add(tbDelay);

        sp.Children.Add(new TextBlock { Text = pl ? "Rozmiar czcionki listy plików:" : "File list font size:", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), FontSize = 11.5, Margin = new Thickness(0, 0, 0, 3) });
        var cmbFont = new ComboBox { ItemsSource = new double[] { 11, 11.5, 12, 13, 14 }, SelectedItem = cfg.FontSize, Height = 28, Margin = new Thickness(0, 0, 0, 10) };
        sp.Children.Add(cmbFont);

        sp.Children.Add(new TextBlock { Text = pl ? "Domyślne sortowanie nowych katalogów:" : "Default sort for new folders:", Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), FontSize = 11.5, Margin = new Thickness(0, 0, 0, 3) });
        var sortOpts = new[]
        {
            new { Id = "date_desc", Label = pl ? "Data (od najnowszych)" : "Date (newest first)" },
            new { Id = "date_asc", Label = pl ? "Data (od najstarszych)" : "Date (oldest first)" },
            new { Id = "name_asc", Label = pl ? "Nazwa (A → Z)" : "Name (A → Z)" },
            new { Id = "size_desc", Label = pl ? "Rozmiar (od największych)" : "Size (largest first)" },
            new { Id = "ext_asc", Label = pl ? "Rozszerzenie (A → Z)" : "Extension (A → Z)" }
        };
        var cmbSort = new ComboBox { ItemsSource = sortOpts, DisplayMemberPath = "Label", SelectedValuePath = "Id", SelectedValue = cfg.DefaultSort, Height = 28 };
        sp.Children.Add(cmbSort);

        var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
        var ok = new Button { Content = pl ? "✓ Zapisz" : "✓ Save", IsDefault = true, Style = (Style)owner.FindResource("PrimaryButton"), Padding = new Thickness(16, 5, 16, 5), Margin = new Thickness(0, 0, 6, 0) };
        var cancel = new Button { Content = pl ? "Anuluj" : "Cancel", IsCancel = true, Style = (Style)owner.FindResource("ActionButton"), Padding = new Thickness(12, 5, 12, 5) };
        ok.Click += (_, _) =>
        {
            if (cmbTheme.SelectedValue is string theme) cfg.Theme = theme;
            cfg.ShowHidden = chkHidden.IsChecked == true;
            cfg.ConfirmDelete = chkConfirm.IsChecked == true;
            if (double.TryParse(tbLimit.Text, out double limit) && limit >= 0) cfg.SpeedLimit = limit;
            if (int.TryParse(tbDelay.Text, out int ms) && ms >= 200 && ms <= 10000) cfg.TooltipDelayMs = ms;
            if (cmbFont.SelectedItem is double fs) cfg.FontSize = fs;
            if (cmbSort.SelectedValue is string ds) cfg.DefaultSort = ds;
            win.DialogResult = true;
        };
        row.Children.Add(ok); row.Children.Add(cancel);
        sp.Children.Add(row);
        win.Content = sp;
        return win.ShowDialog() == true;
    }

    public enum ConflictResolution { Replace, KeepBoth, ReplaceOlder, Skip, Cancel }

    public static (ConflictResolution Action, bool ApplyAll) ShowConflictDialog(
        Window owner, string srcPath, string dstPath)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var srcInfo = new FileInfo(srcPath);
        var dstInfo = new FileInfo(dstPath);
        bool srcNewer = srcInfo.LastWriteTime > dstInfo.LastWriteTime;
        bool dstNewer = dstInfo.LastWriteTime > srcInfo.LastWriteTime;

        var win = new Window
        {
            Title = pl ? "Konflikt plików — MarGib Files" : "File Conflict — MarGib Files",
            Width = 560, SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new StackPanel { Margin = new Thickness(18) };
        root.Children.Add(new TextBlock
        {
            Text = pl ? $"Plik „{srcInfo.Name}” już istnieje w folderze docelowym" : $"“{srcInfo.Name}” already exists in the destination folder",
            FontSize = 14, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 12)
        });

        var grid = new Grid { Margin = new Thickness(0, 0, 0, 12) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        Border MakeCard(string label, FileInfo fi, bool isNewer)
        {
            var card = new Border
            {
                Background = (System.Windows.Media.Brush)owner.FindResource("BgCard"),
                BorderBrush = isNewer ? (SolidColorBrush)owner.FindResource("AccentGreen") : (System.Windows.Media.Brush)owner.FindResource("BorderSubtle"),
                BorderThickness = new Thickness(isNewer ? 2 : 1),
                CornerRadius = new CornerRadius(8), Padding = new Thickness(12)
            };
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock { Text = label + (isNewer ? (pl ? "  • NOWSZY" : "  • NEWER") : ""), FontSize = 11, FontWeight = FontWeights.Bold, Foreground = isNewer ? (SolidColorBrush)owner.FindResource("AccentGreen") : (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 0, 0, 6) });
            sp.Children.Add(new TextBlock { Text = FileEntryItem.FormatBytes(fi.Length), FontSize = 14, FontWeight = FontWeights.SemiBold });
            sp.Children.Add(new TextBlock { Text = fi.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss"), FontSize = 11.5, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 2, 0, 0) });
            sp.Children.Add(new TextBlock { Text = fi.DirectoryName ?? "", FontSize = 10, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 6, 0, 0) });
            card.Child = sp;
            return card;
        }

        var cSrc = MakeCard(pl ? "ŹRÓDŁO" : "SOURCE", srcInfo, srcNewer);
        var cDst = MakeCard(pl ? "CEL (ISTNIEJĄCY)" : "DESTINATION", dstInfo, dstNewer);
        Grid.SetColumn(cSrc, 0); Grid.SetColumn(cDst, 2);
        grid.Children.Add(cSrc); grid.Children.Add(cDst);
        root.Children.Add(grid);

        var chkAll = new System.Windows.Controls.CheckBox
        {
            Content = pl ? "Zastosuj wybór do wszystkich kolejnych konfliktów" : "Apply to all remaining conflicts",
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            Margin = new Thickness(0, 0, 0, 12)
        };
        root.Children.Add(chkAll);

        ConflictResolution chosen = ConflictResolution.Cancel;
        var btns = new WrapPanel { HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        Button MakeBtn(string text, ConflictResolution res, bool primary = false)
        {
            var b = new Button { Content = text, Style = (Style)owner.FindResource(primary ? "PrimaryButton" : "ActionButton"), Padding = new Thickness(12, 6, 12, 6), Margin = new Thickness(6, 0, 0, 0) };
            b.Click += (_, _) => { chosen = res; win.DialogResult = true; };
            return b;
        }
        btns.Children.Add(MakeBtn(pl ? "Pomiń" : "Skip", ConflictResolution.Skip));
        btns.Children.Add(MakeBtn(pl ? "Zastąp starsze" : "Replace older", ConflictResolution.ReplaceOlder));
        btns.Children.Add(MakeBtn(pl ? "Zachowaj oba" : "Keep both", ConflictResolution.KeepBoth));
        btns.Children.Add(MakeBtn(pl ? "Zastąp (do Kosza)" : "Replace (Trash)", ConflictResolution.Replace, primary: true));
        root.Children.Add(btns);

        win.Content = root;
        win.ShowDialog();
        return (chosen, chkAll.IsChecked == true);
    }
}
