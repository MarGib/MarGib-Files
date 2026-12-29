using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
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

    /// <summary>The password of an archive, which can be shown while it is written.</summary>
    public static string? AskArchivePassword(Window owner, string name, bool wasWrong)
    {
        var win = Ui.Dialog(owner, Bare(T("Password:")), 460);
        var hidden = new PasswordBox { MinHeight = 28 };
        var plain = Ui.Input();
        plain.Visibility = Visibility.Collapsed;
        var eye = new System.Windows.Controls.Primitives.ToggleButton { Content = "\uE7B3", FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets"), Width = 34, Margin = new Thickness(6, 0, 0, 0), Style = (Style)win.FindResource("SignToggle"), ToolTip = T("Show the password") };
        System.Windows.Automation.AutomationProperties.SetName(eye, T("Show the password"));
        eye.Click += (_, _) =>
        {
            bool isPlain = eye.IsChecked == true;
            if (isPlain) plain.Text = hidden.Password; else hidden.Password = plain.Text;
            (plain.Visibility, hidden.Visibility) = isPlain ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
            if (isPlain) { plain.Focus(); plain.CaretIndex = plain.Text.Length; } else hidden.Focus();
        };
        var line = new DockPanel();
        DockPanel.SetDock(eye, Dock.Right);
        line.Children.Add(eye);
        line.Children.Add(new Grid { Children = { hidden, plain } });
        System.Windows.Automation.AutomationProperties.SetName(hidden, Bare(T("Password:")));
        System.Windows.Automation.AutomationProperties.SetName(plain, Bare(T("Password:")));
        string? result = null;
        var ok = Ui.Button(win, T("Open"), () => { result = eye.IsChecked == true ? plain.Text : hidden.Password; win.DialogResult = true; }, main: true);
        var wrong = Ui.Text(wasWrong ? T("This password does not fit. Try again.") : "", "AccentRed", 12);
        (wrong.Visibility, wrong.Margin, line.Margin) = (wasWrong ? Visibility.Visible : Visibility.Collapsed, new Thickness(0, 6, 0, 0), new Thickness(0, 12, 0, 0));
        var note = Ui.Note(T("It is remembered only while the archive is open."));
        note.Margin = new Thickness(0, 8, 0, 0);
        win.Content = Ui.Rows(null, Ui.Text(T("“{0}” is protected with a password.", name), size: 13), line, wrong, note, Ui.Bottom(null, Ui.Cancel(win), ok));
        win.Loaded += (_, _) => hidden.Focus();
        win.ShowDialog();
        return result;
    }

    /// <param name="yes">The text of the main button says what will happen.</param>
    /// <param name="enterCancels">For questions that come up by surprise: Enter pressed without reading must not lose anything.</param>
    public static bool ShowConfirm(Window owner, string title, string message, bool isDanger = false, string? yes = null, bool enterCancels = false)
    {
        bool result = false;
        var win = Ui.Dialog(owner, title.TrimEnd('…'), 480);
        var main = Ui.Button(win, yes ?? T(isDanger ? "Delete" : "Continue"), () => { result = true; win.Close(); }, main: true);
        if (isDanger) Ui.Danger(main);
        var cancel = Ui.Cancel(win);
        if (enterCancels) (main.IsDefault, cancel.IsDefault) = (false, true);
        win.Content = Ui.Rows(null, MessageRow(win, isDanger ? "!" : "?", isDanger ? "AccentRed" : "AccentBlue", message), Ui.Bottom(null, cancel, main));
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

    /// <summary>Somebody else changed the file on the server. True to replace it, false for another name, null to leave it.</summary>
    public static bool? AskAboutChanged(Window owner, string name, string server)
    {
        bool? result = null;
        var win = Ui.Dialog(owner, T("{0} on {1}", name, server), 520);
        var replace = Ui.Danger(Ui.Button(win, T("Overwrite"), () => { result = true; win.Close(); }));
        var other = Ui.Button(win, T("Save as…"), () => { result = false; win.Close(); });
        var cancel = Ui.Cancel(win);
        cancel.IsDefault = true;
        win.Content = Ui.Rows(null, MessageRow(win, "!", "AccentAmber", T("Somebody has changed this file on the server.")), Ui.Bottom(null, replace, other, cancel));
        win.Loaded += (_, _) => cancel.Focus();
        win.ShowDialog();
        return result;
    }

    public enum Unsent { AskLater, Discard, Show, Send }

    /// <summary>What to do with changes that did not reach their server.</summary>
    public static Unsent AskAboutUnsent(Window owner, string name, string server)
    {
        var result = Unsent.AskLater;
        var win = Ui.Dialog(owner, T("Not saved on the server"), 600);
        Button Way(string title, Unsent way, bool main = false) => Ui.Button(win, title, () => { result = way; win.Close(); }, main);
        var later = Way(T("Later"), Unsent.AskLater);
        later.IsCancel = true;
        var discard = Way(T("Discard Changes"), Unsent.Discard);
        var show = Way(T("Show the file"), Unsent.Show);
        var send = Way(T("Send"), Unsent.Send, true);
        win.Content = Ui.Rows(null, MessageRow(win, "!", "AccentAmber", T("“{0}” was changed on this computer, and the changes have not reached the server {1}.", name, server)), Ui.Bottom(null, later, discard, show, send));
        win.ShowDialog();
        return result;
    }

    /// <summary>Shows the certificate of a server that Windows cannot verify. Enter does not accept it.</summary>
    public static bool AskToTrust(Window owner, UnknownCertificateException certificate)
    {
        bool result = false;
        var win = Ui.Dialog(owner, T("Unknown certificate"), 600);
        var details = Ui.Text($"{T("Issued to")}: {certificate.Subject}\n{T("Valid until")}: {certificate.Expires:d}\nSHA-256:\n{certificate.Fingerprint}");
        details.FontFamily = ProgramFonts.Code;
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

    internal static UIElement MessageRow(Window win, string glyph, string color, string message)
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

    /// <summary>A file that arrives and the one that is already there.</summary>
    public sealed class Conflict
    {
        public Conflict(string name, string to, long size, long oldSize, DateTime time, DateTime oldTime)
        {
            To = to;
            Name = name;
            double newer = (time - oldTime).TotalSeconds;
            (IsNewer, IsOlder) = (newer > 2, newer < -2);
            string Words(long bytes, DateTime when, bool stands) => $"{when:yyyy-MM-dd HH:mm}  {FileEntryItem.FormatBytes(bytes)}"
                + (stands ? " · " + T("Newer").ToLower() : IsNewer || IsOlder ? "" : " · " + T("same date"));
            (Arriving, There) = (Words(size, time, IsNewer), Words(oldSize, oldTime, IsOlder));
        }

        public string To { get; }
        public string FileKind => FileEntryItem.KindOf(System.IO.Path.GetExtension(Name));
        /// <summary>With the folders below the one that gets the files.</summary>
        public string Name { get; }
        public string Arriving { get; }
        public string There { get; }
        public bool IsNewer { get; }
        public bool IsOlder { get; }
    }

    /// <summary>Shows all files that would be replaced and asks once for all of them.</summary>
    public static ConflictResolution ShowConflicts(Window owner, string folder, List<Conflict> list, bool isOnServer = false, bool isRough = false)
    {
        var win = Ui.Dialog(owner, T("Files that already exist: {0}", list.Count), 760);
        var table = Ui.Table((T("Name"), nameof(Conflict.Name), 0), (T("Arriving"), nameof(Conflict.Arriving), 245), (T("Already there"), nameof(Conflict.There), 245));
        Ui.AddIcons(table);
        table.MaxHeight = 300;
        table.ItemsSource = list;
        foreach (var (column, newer) in new[] { (1, nameof(Conflict.IsNewer)), (2, nameof(Conflict.IsOlder)) })
        {
            var stands = new DataTrigger { Binding = new System.Windows.Data.Binding(newer), Value = true };
            stands.Setters.Add(new Setter(TextBlock.ForegroundProperty, new DynamicResourceExtension("AccentGreen")));
            var look = new Style(typeof(TextBlock), ((DataGridTextColumn)table.Columns[column]).ElementStyle);
            look.Triggers.Add(stands);
            ((DataGridTextColumn)table.Columns[column]).ElementStyle = look;
        }
        var older = Ui.Check(T("Replace only files that are older"), false);
        older.Margin = new Thickness(0, 14, 0, 0);
        if (isRough)
        {
            older.IsEnabled = false;
            older.ToolTip = T("Servers of this kind do not tell exact dates.");
            ToolTipService.SetShowOnDisabled(older, true);
        }
        var note = Ui.Note(T(isOnServer ? "A server has no Recycle Bin. Replaced files cannot be brought back." : FileSystemService.HasRecycleBin(list[0].To) ? "Replaced files go to the Recycle Bin, and Ctrl+Z brings them back." : "This disk has no Recycle Bin. Replaced files cannot be brought back."));
        note.Margin = new Thickness(0, 10, 0, 0);

        var chosen = ConflictResolution.Cancel;
        Button Choose(string text, ConflictResolution r, bool main = false) => Ui.Button(win, text, () => { chosen = r; win.DialogResult = true; }, main);
        var both = Choose(T("Keep both"), ConflictResolution.KeepBoth, main: true);
        win.Content = Ui.Rows(null, Ui.Text(T("“{0}” already contains:", Path.GetFileName(folder.TrimEnd('\\', '/')) is { Length: > 0 } name ? name : folder)), table, older, note,
            Ui.Bottom(null, Ui.Cancel(win), Choose(T("Skip these"), ConflictResolution.Skip), Choose(T("Replace"), ConflictResolution.Replace), both));
        win.Loaded += (_, _) => both.Focus();
        win.ShowDialog();
        return chosen == ConflictResolution.Replace && older.IsChecked == true ? ConflictResolution.ReplaceOlder : chosen;
    }

    // ── Names of many files ──

    /// <param name="later">Gets the names for files of a server, which are renamed after the window has closed.</param>
    /// <param name="there">The names that a server has in this folder.</param>
    public static int ShowMultiRenameDialog(Window owner, List<FileEntryItem> items, List<(FileEntryItem Item, string NewName)>? later = null, HashSet<string>? there = null)
    {
        var files = items.Where(i => !i.IsParentEntry).ToList();
        if (files.Count == 0) return 0;
        int renamed = 0;
        var win = Ui.Dialog(owner, T("Rename many files"), 920, 600);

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

        var table = Ui.Table((T("Now"), "Name", 0), (T("After"), "NewName", 0));
        Ui.AddIcons(table);
        var note = Ui.Note("");

        List<(FileEntryItem Item, string NewName)> Plan()
        {
            int number = 1, digits = Math.Max(2, files.Count.ToString().Length);
            return files.Select(it =>
            {
                string old = NameOf(it);
                int dot = it.IsDirectory ? -1 : old.LastIndexOf('.');
                string stem = dot < 0 ? old : old.Substring(0, dot), ext = dot < 0 ? "" : old.Substring(dot);
                if (find.Text.Length > 0) stem = Regex.Replace(stem, Regex.Escape(find.Text), _ => replace.Text, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
                stem = prefix.Text.Replace("[C]", (number++).ToString(new string('0', digits))) + stem;
                if (strip.IsChecked == true) stem = ProToolsService.StripDiacritics(stem);
                return (it, stem + ext);
            }).ToList();
        }

        var apply = Ui.Button(win, T("Rename|many"), () =>
        {
            var plan = Plan().Where(p => p.NewName != NameOf(p.Item)).ToList();
            if (later != null) { later.AddRange(plan); win.DialogResult = true; return; }
            (renamed, var errors) = RenameAll(plan);
            if (errors.Count > 0) ShowInfo(win, T("Rename many files"), string.Join("\n\n", errors.Take(12)), "⚠", "#F59E0B");
            win.DialogResult = true;
        }, main: true);

        void Refresh()
        {
            var plan = Plan();
            table.ItemsSource = plan.Select(p => new { Name = NameOf(p.Item), p.NewName, p.Item.FileKind }).ToList();
            var changes = plan.Where(p => p.NewName != NameOf(p.Item)).ToList();
            string? problem = FindRenameProblem(changes, there);
            note.Text = problem ?? T("{0} of {1} names change", changes.Count, plan.Count) + ". " + T("Extensions stay as they are.");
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

    private static string NameOf(FileEntryItem item) => item.FullPath.TrimEnd('\\').Substring(item.FullPath.TrimEnd('\\').LastIndexOfAny(new[] { '\\', '/' }) + 1);

    /// <summary>Two files with the same new name, a name already taken by another file, or a name that Windows does not accept.</summary>
    private static string? FindRenameProblem(List<(FileEntryItem Item, string NewName)> plan, HashSet<string>? there)
    {
        var leaving = new HashSet<string>(plan.Select(p => p.Item.FullPath), StringComparer.OrdinalIgnoreCase);
        var taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (it, name) in plan)
        {
            if (name.Trim().Length == 0 || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0) return T("A name cannot contain \\ / : * ? \" < > | or end with a dot.");
            if (there != null)
            {
                if (!taken.Add(it.FullPath.Substring(0, it.FullPath.LastIndexOf('/') + 1) + name) || there.Contains(name) && !plan.Exists(p => NameOf(p.Item) == name)) return T("Two files would be named {0}.", name);
                continue;
            }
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
        TextBox Line(string value) => new() { Text = value, IsReadOnly = true, FontFamily = ProgramFonts.Code, FontSize = 12.5, Padding = new Thickness(6, 5, 6, 5) };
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
            Ui.Bottom(null, CopySums(win, sha256), Ui.Button(win, T("Close"), win.Close, main: true)));
        win.ShowDialog();
    }

    private static Button CopySums(Window win, string text) => Ui.Button(win, T("Copy") + " SHA-256", () => { try { System.Windows.Clipboard.SetText(text); } catch (System.Runtime.InteropServices.ExternalException) { } });

    public sealed class FileSums
    {
        public string Name { get; set; } = "";
        /// <summary>Or why the file could not be read.</summary>
        public string Sha256 { get; set; } = "";
        public string Md5 { get; set; } = "";
    }

    /// <summary>The sums of many files. A pasted sum finds the file that it belongs to.</summary>
    public static void ShowHashesDialog(Window owner, IReadOnlyList<FileSums> files)
    {
        var win = Ui.Dialog(owner, T("Checksums"), 1080, 480);
        var table = Ui.Table((T("Name"), nameof(FileSums.Name), 0), ("SHA-256", nameof(FileSums.Sha256), 500), ("MD5", nameof(FileSums.Md5), 260));
        foreach (var column in table.Columns.Skip(1).Cast<DataGridTextColumn>()) (column.FontFamily, column.FontSize) = (new System.Windows.Media.FontFamily("Consolas"), 12);
        table.ItemsSource = files;
        var expected = Ui.Input();
        var result = Ui.Note("");
        expected.TextChanged += (_, _) =>
        {
            string e = expected.Text.Trim();
            var found = e.Length == 0 ? null : files.FirstOrDefault(f => f.Md5.Length > 0 && (e.Equals(f.Sha256, StringComparison.OrdinalIgnoreCase) || e.Equals(f.Md5, StringComparison.OrdinalIgnoreCase)));
            result.Text = e.Length == 0 ? "" : found != null ? $"{T("The checksums match.")} {found.Name}" : T("The checksums differ.");
            result.SetResourceReference(TextBlock.ForegroundProperty, found != null ? "AccentGreen" : "AccentRed");
            table.SelectedItem = found;
            if (found != null) table.ScrollIntoView(found);
        };
        win.Content = Ui.Rows(table, table, Ui.Field(T("Paste a checksum to compare:"), expected),
            Ui.Bottom(result, CopySums(win, string.Concat(files.Where(f => f.Md5.Length > 0).Select(f => $"{f.Sha256}  {f.Name}\r\n"))), Ui.Button(win, T("Close"), win.Close, main: true)));
        win.Loaded += (_, _) => expected.Focus();
        win.ShowDialog();
    }
}
