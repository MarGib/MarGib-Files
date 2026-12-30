using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Backups;
using MarGibFiles.Models;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;

namespace MarGibFiles.Controls;

/// <summary>What the user has described: the backup, and the new password when there is one.</summary>
internal sealed class BackupWish
{
    public Backup Plan = null!;
    public Encryption.Key? Key;
    public string Password = "";
    public bool Remembers;

    /// <summary>Another set of files begins next to the old one.</summary>
    public bool IsOther;
}

/// <summary>A new backup, or the settings of one: which folders, to which clouds, when, and whether they are encrypted.</summary>
internal static class BackupDialog
{
    /// <param name="cloud">The cloud that is chosen from the start.</param>
    /// <param name="used">The folders in the clouds that other backups have.</param>
    /// <returns>Null when cancelled.</returns>
    public static BackupWish? Ask(Window owner, Backup old, bool isNew, string? cloud, IReadOnlyCollection<string> used)
    {
        BackupWish? result = null;
        var plan = old;
        var places = new List<(BackupTarget Target, CheckBox Box)>();
        var win = Ui.Dialog(owner, T(isNew ? "Backup to Clouds…" : "Settings of the Backup…").TrimEnd('…'), 660);
        var name = Ui.Input(old.Name);
        var rules = Ui.Input(string.Join(", ", old.Skip.Rules));
        var size = Ui.Note("");
        var room = Ui.Note("");
        var problem = Ui.Text("", "AccentRed", 12);
        (problem.Visibility, problem.Margin, size.Margin, room.Margin) = (Visibility.Collapsed, new Thickness(0, 10, 0, 0), new Thickness(1, 4, 0, 0), new Thickness(1, 12, 0, 0));
        void Say(string why) => (problem.Text, problem.Visibility) = (why, why.Length > 0 ? Visibility.Visible : Visibility.Collapsed);

        // ── What ──

        (int Files, long Size)? counted = null;
        var counting = new CancellationTokenSource();
        var chips = new WrapPanel();
        Skip Rules() => new(rules.Text.Split(','));
        async void Count()
        {
            counting.Cancel();
            var stop = counting = new CancellationTokenSource();
            counted = null;
            size.Text = plan.Sources.Count > 0 ? T("Counting…") : "";
            var now = plan.With(skip: Rules(), targets: Array.Empty<BackupTarget>());
            try
            {
                var found = await Task.Run(() => BackupLook.Survey(now, Array.Empty<WebBooks>(), null, stop.Token));
                if (stop.IsCancellationRequested) return;
                counted = (found.Files, found.Size);
                size.Text = found.Files > 0 ? T("files: {0}", found.Files.ToString("N0")) + ", " + FileEntryItem.FormatBytes(found.Size) : "";
                if (found.OnlyInCloud.Count > 0) size.Text += (size.Text.Length > 0 ? " • " : "") + T("Only in the cloud, so not copied: {0}", found.OnlyInCloud.Count.ToString("N0"));
                ShowRoom();
            }
            catch (OperationCanceledException) { }
        }
        void ShowFolders()
        {
            chips.Children.Clear();
            foreach (var source in plan.Sources)
            {
                var chip = new Button { Content = source.Name + "  ✕", Style = (Style)win.FindResource("ActionButton"), Padding = new Thickness(9, 2, 8, 3), Margin = new Thickness(0, 0, 6, 6), FontSize = 12, ToolTip = source.Path + "\n" + T("Remove “{0}”", source.Name) };
                AutomationProperties.SetName(chip, T("Remove “{0}”", source.Name));
                chip.Click += (_, _) => { plan = plan.With(sources: plan.Sources.Where(s => s != source)); ShowFolders(); };
                chips.Children.Add(chip);
            }
            var add = Ui.Quiet(win, "+ " + T("Add a Folder…"), () =>
            {
                Say("");
                if (Ui.AskFolder(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) is not { } folder) return;
                if (plan.Add(folder) is not { } more) { Say(T("This folder is in the backup already.")); return; }
                plan = more;
                ShowFolders();
            });
            add.Margin = new Thickness(0, 0, 0, 6);
            chips.Children.Add(add);
            Count();
        }
        rules.LostFocus += (_, _) => { if (!Rules().Rules.SequenceEqual(plan.Skip.Rules)) { plan = plan.With(skip: Rules()); Count(); } };

        // ── Where to ──

        foreach (var c in Clouds.Shown)
        {
            var known = old.Targets.FirstOrDefault(t => t.Path.Equals(PlaceIn(c), StringComparison.OrdinalIgnoreCase));
            var target = known ?? new BackupTarget(Backup.NewId(), c.Name, c.Service, PlaceIn(c), IsDisk(c));
            places.Add((target, Ui.Check(c.Name, known != null || c.Path.Equals(cloud, StringComparison.OrdinalIgnoreCase))));
        }
        foreach (var gone in old.Targets.Where(t => !places.Exists(p => p.Target.Path.Equals(t.Path, StringComparison.OrdinalIgnoreCase)))) places.Add((gone, Ui.Check(gone.Name, true)));
        var list = new StackPanel();
        foreach (var (target, box) in places)
        {
            (box.Margin, box.ToolTip) = (new Thickness(0, 3, 0, 3), target.Path);
            box.Checked += (_, _) => ShowRoom();
            box.Unchecked += (_, _) => ShowRoom();
            list.Children.Add(box);
        }
        if (places.Count == 0) list.Children.Add(Ui.Note(T("No cloud was found on this computer. Install the program of a cloud, or add its folder in Settings.")));
        else
        {
            var known = Clouds.Shown.Select(c => (c.Name, Free: Clouds.FreeInAccount(c))).Where(c => c.Free != null).Select(c => c.Name + ": " + T("Free in the account: {0}", FileEntryItem.FormatBytes(c.Free!.Value)));
            list.Children.Add(Ui.Note(string.Join("\n", known.DefaultIfEmpty(T("How much is free in the account is not known.")))));
        }
        if (places.Count > 1)
        {
            var all = Ui.Quiet(win, T("All of Them"), () => { foreach (var p in places) p.Box.IsChecked = true; });
            (all.Margin, all.Padding) = (new Thickness(-1, 2, 0, 0), new Thickness(1, 2, 6, 3));
            list.Children.Add(all);
        }
        void ShowRoom()
        {
            // Every folder on the disk of the computer takes the room once more, until its program has sent the files
            int lying = places.Count(p => p.Box.IsChecked == true && !p.Target.IsDisk);
            var first = places.FirstOrDefault(p => p.Box.IsChecked == true && !p.Target.IsDisk).Target;
            var space = first != null && counted is { Size: > 0 } ? BackupDisk.SpaceOf(first.Path) : null;
            room.Visibility = space != null ? Visibility.Visible : Visibility.Collapsed;
            if (space is not { } s) return;
            long needed = counted!.Value.Size * lying;
            room.Text = T("Until the programs of the clouds have sent them, the copies take up to {0} on this computer. Free: {1}.", FileEntryItem.FormatBytes(needed), FileEntryItem.FormatBytes(s.Free));
            room.SetResourceReference(TextBlock.ForegroundProperty, s.Free < needed ? "AccentRed" : "TextSecondary");
        }

        // ── When ──

        var when = Ui.Choice(new[] { (BackupWhen.ByHand, T("By hand")), (BackupWhen.Daily, T("Every day")), (BackupWhen.AfterChanges, T("After changes")) }, old.When);
        when.Width = 190;
        var whenLine = new DockPanel();
        var whenNote = Ui.Note(T("Only while the program is running. A copy that was missed is made two minutes after the next start."));
        (whenNote.Margin, whenNote.VerticalAlignment) = (new Thickness(14, 0, 0, 0), VerticalAlignment.Center);
        AutomationProperties.SetName(when, T("When"));
        whenLine.Children.Add(when);
        whenLine.Children.Add(whenNote);

        // ── The password ──

        CheckBox Switch(string title, string about, bool on, out DockPanel line)
        {
            var box = new CheckBox { Style = (Style)win.FindResource("SwitchStyle"), IsChecked = on, VerticalAlignment = VerticalAlignment.Top };
            AutomationProperties.SetName(box, title);
            AutomationProperties.SetHelpText(box, about);
            var words = new StackPanel { Margin = new Thickness(10, 1, 0, 0) };
            words.Children.Add(Ui.Text(title, bold: true));
            words.Children.Add(Ui.Note(about));
            line = new DockPanel { Margin = new Thickness(0, 14, 0, 0) };
            line.Children.Add(box);
            line.Children.Add(words);
            return box;
        }
        var encrypts = Switch(T("Encrypt with a password (.mgenc)"), T("The cloud sees only the names and sizes of the files. Without the password nobody can bring the copy back, not even you."), old.IsEncrypted, out var encryptLine);
        var (firstLine, first1) = Ui.Password(win, T("Password"));
        var (secondLine, second) = Ui.Password(win, T("Repeat the password"));
        var remembers = Ui.Check(T("Remember in the Credential Manager of Windows"), false);
        var both = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
        var (a, b) = (Ui.Field(T("Password"), firstLine), Ui.Field(T("Repeat the password"), secondLine));
        (a.Margin, b.Margin) = (new Thickness(0, 8, 7, 0), new Thickness(7, 8, 0, 0));
        both.Children.Add(a);
        both.Children.Add(b);
        var secret = new StackPanel { Margin = new Thickness(46, 0, 0, 0) };
        secret.Children.Add(both);
        secret.Children.Add(remembers);
        if (!isNew)
        {
            var note = Ui.Note(T("A new copy begins next to the old one. The old files stay in the clouds as they are, until you delete them yourself."));
            note.Margin = new Thickness(0, 8, 0, 0);
            secret.Children.Add(note);
        }
        bool changesPassword = false;
        bool HasNewPassword() => encrypts.IsChecked == true && (isNew || !old.IsEncrypted || changesPassword);
        Button again = null!;
        again = Ui.Quiet(win, T("Change the Password…"), () => { changesPassword = true; ShowSecret(true); });
        again.Margin = new Thickness(40, 4, 0, 0);
        void ShowSecret(bool goes)
        {
            secret.Visibility = HasNewPassword() ? Visibility.Visible : Visibility.Collapsed;
            again.Visibility = !isNew && old.IsEncrypted && encrypts.IsChecked == true && !changesPassword ? Visibility.Visible : Visibility.Collapsed;
            // Once the fields have their places, so that the window scrolls to them
            if (goes && HasNewPassword()) win.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, new Action(() => { secret.BringIntoView(); first1.Focus(); }));
        }
        Ui.OnTurned(encrypts, _ => ShowSecret(true));
        ShowSecret(false);
        var frees = Switch(T("After sending keep the copy only in the cloud"), T("The program of the cloud frees the space on this computer when it has sent a file. This does not work with Google Drive, MEGA, pCloud."), old.FreesSpace, out var freesLine);

        // ── The end ──

        Button save = null!;
        save = Ui.Button(win, T(isNew ? "Save and Show Preview" : "Save"), () => _ = AcceptAsync(), main: true);
        async Task AcceptAsync()
        {
            Say("");
            var now = plan.With(name: name.Text.Trim(), when: (BackupWhen)when.SelectedValue, skip: Rules(), targets: places.Where(p => p.Box.IsChecked == true).Select(p => p.Target), freesSpace: frees.IsChecked == true);
            string? password = HasNewPassword() ? first1.Text : null;
            if (now.Name.Length == 0) { Say(T("Enter a name.")); name.Focus(); return; }
            if (now.Sources.Count == 0) { Say(T("Choose at least one folder.")); return; }
            if (now.Targets.Count == 0) { Say(T("Choose at least one cloud.")); return; }
            if (password?.Length == 0) { Say(T("Enter a password.")); first1.Focus(); return; }
            if (password != null && password != second.Text) { Say(T("The passwords differ.")); second.Focus(); return; }
            // Readable and encrypted files, or two passwords, never lie in one folder
            bool isOther = !isNew && (password != null || encrypts.IsChecked == true != old.IsEncrypted);
            if (isOther) now = now.Anew();
            if (isNew || isOther)
            {
                string top = Path.GetDirectoryName(now.Folder)!, own = Backup.FolderName(now.Name), folder = own;
                for (int n = 2; used.Contains(Path.Combine(top, folder), StringComparer.OrdinalIgnoreCase); n++) folder = $"{own} ({n})";
                now = now.With(folder: Path.Combine(top, folder));
            }
            if (encrypts.IsChecked != true) now = now.With(salt: "");
            save.IsEnabled = false;
            try
            {
                var (why, key) = await Task.Run(() => (Wrong(now), password == null ? null : Tried(password)));
                if (why.Length > 0) { Say(why); return; }
                if (key != null) now = now.With(salt: key.SaltText);
                result = new BackupWish { Plan = now, Key = key, Password = password ?? "", Remembers = remembers.IsChecked == true, IsOther = isOther };
                win.Close();
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.Cryptography.CryptographicException) { Say(ex.Message); }
            finally { save.IsEnabled = true; }
        }

        ShowFolders();
        var inside = new StackPanel { Margin = new Thickness(0, 0, 10, 0) };
        var what = Ui.Field(T("What to copy"), chips);
        what.Children.Add(size);
        foreach (UIElement part in new UIElement[] { Ui.Field(T("Name"), name, 0), what, Ui.Field(T("Where to"), list), Ui.Field(T("When"), whenLine), encryptLine, secret, again, freesLine, Ui.Field(T("Never copy these files"), rules, 14), room }) inside.Children.Add(part);
        var scroll = new ScrollViewer { Content = inside, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = SystemParameters.WorkArea.Height - 170, Focusable = false };
        win.Content = Ui.Rows(null, scroll, problem, Ui.Bottom(Ui.Note(T("The backup deletes nothing in the clouds.")), Ui.Cancel(win), save));
        win.Loaded += (_, _) => { name.Focus(); name.SelectAll(); };
        win.Closed += (_, _) => counting.Cancel();
        win.ShowDialog();
        return result;
    }

    /// <summary>Google shows the disk of the account with other things at its top; own files belong into "My Drive".</summary>
    private static string PlaceIn(Comfort.Cloud cloud)
    {
        if (cloud.Service != "Google Drive") return cloud.Path;
        try
        {
            // Its name is in the language of the account, and shared drives stand next to it
            return new[] { "My Drive", "Mój dysk", "Meine Ablage", "Mon Drive", "Mi unidad", "Il mio Drive", "Meu Drive", "Mijn Drive", "Můj disk", "Мій диск", "マイドライブ", "내 드라이브", "我的云端硬盘" }.Select(n => Path.Combine(cloud.Path, n)).FirstOrDefault(Directory.Exists) ?? cloud.Path;
        }
        catch (ArgumentException) { return cloud.Path; }
    }

    /// <summary>A disk that shows the account. The files are not on this computer.</summary>
    internal static bool IsDisk(Comfort.Cloud cloud) => cloud.Service is "Google Drive" or "pCloud";

    /// <summary>What does not go together, or empty.</summary>
    private static string Wrong(Backup plan)
    {
        static string End(string path) => (Git.GitPlace.Canonical(path) ?? path).TrimEnd('\\') + "\\";
        foreach (var source in plan.Sources)
        {
            if (!Directory.Exists(SafeCopy.Long(source.Path))) continue; // a disk that is not there now
            string from = End(source.Path);
            if (Clouds.Of(source.Path) is { } cloud && IsDisk(cloud)) return T("“{0}” is not on this computer. Copy it here first, then it can be backed up.", source.Name);
            foreach (var target in plan.Targets)
            {
                string to = End(target.Path) + plan.Folder + "\\";
                if (to.StartsWith(from, StringComparison.OrdinalIgnoreCase) || from.StartsWith(to, StringComparison.OrdinalIgnoreCase)) return T("The copy in “{0}” would be inside of “{1}”, and would copy itself. Choose another folder.", target.Name, source.Name);
            }
        }
        foreach (var target in plan.Targets)
            // What stays when the program of a cloud was removed is a folder without anything in it
            if (!Directory.Exists(SafeCopy.Long(target.Path)) || !target.IsDisk && !Directory.EnumerateFileSystemEntries(SafeCopy.Long(target.Path)).Any() && !BackupDisk.Tells(target.Path))
                return T("The program of {0} does not seem to work with this folder. Start it and sign in first.", target.Name);
        return "";
    }

    /// <summary>A key with which a small text was encrypted and opened again.</summary>
    private static Encryption.Key Tried(string password)
    {
        var key = Encryption.Key.Of(password);
        string sealedFile = Path.GetTempFileName(), open = sealedFile + ".txt";
        try
        {
            using (var to = new FileStream(sealedFile, FileMode.Create)) Encryption.Encrypt(new MemoryStream(new byte[] { 1, 2, 3 }), to, key);
            Encryption.Decrypt(sealedFile, open, password);
            if (!File.ReadAllBytes(open).SequenceEqual(new byte[] { 1, 2, 3 })) throw new IOException(T("The encrypted file could not be opened again."));
            return key;
        }
        finally { File.Delete(sealedFile); File.Delete(open); }
    }
}
