using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Backups;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using CheckBox = System.Windows.Controls.CheckBox;

namespace MarGibFiles.Controls;

/// <summary>Brings files of a backup back, into a new folder.</summary>
internal static class BackupRestoreWindow
{
    /// <param name="before">As it was before the copy of this moment; null for the latest one.</param>
    /// <param name="only">The other files are not chosen.</param>
    public static void Show(MainWindow main, Window owner, BackupState state, int cloud, DateTime? before, HashSet<string>? only)
    {
        var plan = state.Plan;
        var win = Ui.Dialog(owner, T("Restore from “{0}”", plan.Name), 760, Math.Min(620, SystemParameters.WorkArea.Height));
        var clouds = Ui.Choice(plan.Targets.Select((t, n) => (n, t.Name)), cloud);
        var versions = Ui.Choice(new[] { (0, T("The latest copy")) }, 0);
        var two = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
        var (a, b) = (Ui.Field(T("Cloud"), clouds, 0), Ui.Field(T("Version"), versions, 0));
        (a.Margin, b.Margin) = (new Thickness(0, 0, 6, 0), new Thickness(6, 0, 0, 0));
        two.Children.Add(a);
        two.Children.Add(b);

        var stamps = new List<BackupStamp>();
        var items = new List<BackupItem>();
        int load = 0;
        var all = new CheckBox { VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(all, T("Select All"));
        var count = Ui.Text("", "TextSecondary");
        (count.VerticalAlignment, count.Margin) = (VerticalAlignment.Center, new Thickness(8, 0, 12, 0));
        var find = Ui.Input();
        AutomationProperties.SetName(find, T("Filter by name"));
        var files = GitRow.List(T("Files"));
        var line = new DockPanel { Margin = new Thickness(6, 2, 6, 8) };
        foreach (UIElement part in new UIElement[] { all, count, Ui.Hinted(find, T("Filter by name")) }) line.Children.Add(part);
        var inside = new DockPanel();
        DockPanel.SetDock(line, Dock.Top);
        inside.Children.Add(line);
        inside.Children.Add(files);
        var card = Ui.Card(inside);
        card.Margin = new Thickness(0, 12, 0, 0);

        string top = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), T("Restored {0}", DateTime.Now.ToString("yyyy-MM-dd"))), place = top;
        for (int n = 2; Directory.Exists(place); n++) place = $"{top} ({n})";
        var to = Ui.Input(place);
        var choose = Ui.Button(win, T("Choose…"), () => { if (Ui.AskFolder(Path.GetDirectoryName(to.Text) ?? "") is { } folder) to.Text = Path.Combine(folder, Path.GetFileName(to.Text.TrimEnd('\\'))); });
        var target = new DockPanel();
        DockPanel.SetDock(choose, Dock.Right);
        target.Children.Add(choose);
        target.Children.Add(to);
        var toField = Ui.Field(T("Into a new folder"), target);
        AutomationProperties.SetName(to, T("Into a new folder"));
        var note = Ui.Note("");
        var act = Ui.Button(win, T("Restore"), () => _ = RestoreAsync(), main: true);

        IEnumerable<BackupItem> Shown() => files.Items.OfType<BackupItem>();
        Action<bool?> showAll = null!;
        showAll = Ui.OnTurned(all, on => { foreach (var item in Shown()) item.IsChosen = on; Ui.Redraw(files); Count(); });
        void Count()
        {
            var chosen = items.Where(i => i.IsChosen).ToList();
            count.Text = T("Chosen: {0} of {1}", chosen.Count.ToString("N0"), items.Count.ToString("N0"));
            int on = Shown().Count(i => i.IsChosen), shown = files.Items.Count;
            showAll(on == 0 ? false : on == shown ? true : null);
            long far = chosen.Where(i => i.Piece!.IsFar).Sum(i => i.Piece!.Size);
            note.Text = far > 0 ? T("Up to {0} will be downloaded from the account.", FileEntryItem.FormatBytes(far)) : FileEntryItem.FormatBytes(chosen.Sum(i => i.Piece!.Size));
            act.IsEnabled = chosen.Count > 0;
        }
        void Filter()
        {
            string word = find.Text.Trim();
            files.ItemsSource = items.Where(i => word.Length == 0 || i.Path.IndexOf(word, StringComparison.CurrentCultureIgnoreCase) >= 0).ToList();
            Count();
        }
        async Task ReadVersionsAsync()
        {
            int own = ++load, at = (int)clouds.SelectedValue;
            List<BackupStamp> found;
            try { found = await state.DoAsync((p, _) => BackupPast.Stamps(p, p.Targets[at])); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { found = new(); }
            if (own != load) return;
            stamps = found;
            versions.SelectionChanged -= OnVersion;
            versions.Items.Clear();
            versions.Items.Add(new KeyValuePair<int, string>(0, T("The latest copy")));
            for (int n = 0; n < found.Count; n++) versions.Items.Add(new KeyValuePair<int, string>(n + 1, T("Before the copy of {0}", Ui.When(found[n].At))));
            versions.SelectedIndex = before is { } moment ? found.FindIndex(s => s.At == moment) + 1 : 0;
            before = null;
            versions.SelectionChanged += OnVersion;
            await ReadFilesAsync();
        }
        async Task ReadFilesAsync()
        {
            int own = ++load, at = (int)clouds.SelectedValue;
            DateTime? moment = versions.SelectedIndex > 0 ? stamps[versions.SelectedIndex - 1].At : null;
            (act.IsEnabled, note.Text) = (false, T("Reading…"));
            var found = new List<BackupPiece>();
            string problem = "";
            try { found = await state.DoAsync((p, books) => BackupPast.AsOf(p, p.Targets[at], books[at], moment, CancellationToken.None)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { problem = ex.Message; }
            if (own != load) return;
            items = found.Select(p => new BackupItem { Path = p.Path, Piece = p, HasBox = true, IsChosen = only?.Contains(p.Path) != false, Note = (p.Until is { } until ? T("until {0}", Ui.When(until)) + "   " : "") + FileEntryItem.FormatBytes(p.Size) }).ToList();
            only = null;
            Filter();
            if (problem.Length > 0) note.Text = problem;
        }
        void OnVersion(object sender, SelectionChangedEventArgs e) => _ = ReadFilesAsync();
        async Task RestoreAsync()
        {
            string folder = to.Text.Trim().TrimEnd('\\');
            if (folder.Length < 4 || !Path.IsPathRooted(folder) || Directory.Exists(folder) && Directory.EnumerateFileSystemEntries(folder).Any()) { note.Text = T("Choose a new or an empty folder."); to.Focus(); return; }
            var pieces = items.Where(i => i.IsChosen).Select(i => i.Piece!).ToList();
            if (!await main.UnlockAsync(win, state)) return;
            win.Close();
            await main.RestoreBackupAsync(state, pieces, folder);
        }

        clouds.SelectionChanged += (_, _) => _ = ReadVersionsAsync();
        find.TextChanged += (_, _) => Filter();
        files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((_, _) => Count()));
        files.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Space || files.SelectedItem is not BackupItem item) return;
            item.IsChosen = !item.IsChosen;
            Ui.Redraw(files);
            Count();
            e.Handled = true;
        };
        win.Content = Ui.Rows(card, two, card, toField, Ui.Bottom(note, Ui.Cancel(win), act));
        win.Loaded += (_, _) => { versions.Focus(); _ = ReadVersionsAsync(); };
        win.Closed += (_, _) => load++;
        win.ShowDialog();
    }
}
