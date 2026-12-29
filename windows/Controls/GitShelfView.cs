using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ListBox = System.Windows.Controls.ListBox;
using RadioButton = System.Windows.Controls.RadioButton;

namespace MarGibFiles.Controls;

/// <summary>Changes that were put aside, and beside them the files of the chosen ones.</summary>
internal sealed class GitShelfView
{
    private readonly Window _window;
    private readonly GitState _state;
    private readonly ListBox _list = GitRow.List(T("Put Aside|git")), _files = GitRow.List(T("Changes|Git"), small: true);
    private readonly CheckBox _keeps = Ui.Check(T("Keep it here as well"), false);
    private readonly TextBlock _title = Ui.Text("", size: 14, bold: true), _about = Ui.Note("");
    private readonly Button _restore, _delete;
    private int _load;

    public readonly DockPanel List = new();
    public readonly Grid Details = new();
    public readonly GitFileView Files;

    public event Action? Restored;
    public event Action? Deleted;

    public int Count => _list.Items.Count;

    public static string TitleOf(GitShelved entry) => entry.Commit.Subject.Length > 0 ? entry.Commit.Subject : T("Without a description");
    public static string AboutOf(GitShelved entry) => (entry.Branch.Length > 0 ? entry.Branch + "  •  " : "") + Ui.When(entry.Commit.Date);

    public GitShelfView(Window window, GitState state)
    {
        (_window, _state) = (window, state);
        Files = new GitFileView(window);
        _restore = Ui.Button(window, T("Bring Back"), () => _ = RestoreAsync(), main: true);
        _delete = Ui.Button(window, T("Delete…"), () => _ = DeleteAsync());
        var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(0, 9, 0, 2) };
        foreach (var b in new[] { _restore, _delete })
        {
            (b.IsDefault, b.MinWidth, b.Margin, b.Padding) = (false, 0, new Thickness(4, 0, 4, 0), new Thickness(6, 7, 6, 8));
            buttons.Children.Add(b);
        }
        _keeps.Margin = new Thickness(6, 8, 0, 0);
        _list.Margin = new Thickness(-4, 0, -4, 0);
        _list.SelectionChanged += (_, _) => _ = ShowEntryAsync();
        _list.KeyDown += (_, e) => { if (e.Key is Key.Delete or Key.F8 && _delete.IsEnabled) { e.Handled = true; _ = DeleteAsync(); } };
        foreach (UIElement part in new UIElement[] { buttons, _keeps }) { DockPanel.SetDock(part, Dock.Bottom); List.Children.Add(part); }
        List.Children.Add(_list);

        _title.Margin = new Thickness(8, 4, 8, 3);
        _about.Margin = new Thickness(8, 0, 8, 6);
        _files.Margin = new Thickness(-4, 0, -4, 0);
        _files.SelectionChanged += (_, _) => ShowFile();
        _files.MouseDoubleClick += (_, _) => OpenDiff();
        Files.SideBySideWanted += OpenDiff;
        var head = new StackPanel();
        head.Children.Add(_title);
        head.Children.Add(_about);
        Details.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Details.RowDefinitions.Add(new RowDefinition { Height = new GridLength(2, GridUnitType.Star), MaxHeight = 220 });
        Details.RowDefinitions.Add(new RowDefinition { Height = new GridLength(3, GridUnitType.Star), MinHeight = 120 });
        int row = 0;
        foreach (UIElement part in new UIElement[] { head, _files, Files }) { Grid.SetRow(part, row++); Details.Children.Add(part); }
    }

    public void FocusList() => Ui.FocusRow(_list);

    private GitShelved? Chosen => _list.SelectedItem as GitShelved;

    public void Show(List<GitShelved> entries)
    {
        if (entries.Select(e => e.Commit.Id).SequenceEqual(_list.Items.Cast<GitShelved>().Select(e => e.Commit.Id))) return;
        string? before = Chosen?.Commit.Id;
        int index = Math.Max(0, _list.SelectedIndex);
        _list.ItemsSource = entries;
        _list.SelectedItem = entries.Find(e => e.Commit.Id == before) ?? entries.ElementAtOrDefault(Math.Min(index, entries.Count - 1));
    }

    private async Task ShowEntryAsync()
    {
        int load = ++_load;
        _restore.IsEnabled = _delete.IsEnabled = Chosen != null;
        if (Chosen is not { } entry || _state.Repository is not { } repository)
        {
            (_title.Text, _about.Text, _files.ItemsSource) = ("", "", null);
            Files.Clear("");
            return;
        }
        (_title.Text, _about.Text) = (TitleOf(entry), AboutOf(entry));
        try
        {
            var files = await Task.Run(() => repository.FilesOf(entry));
            if (load != _load) return;
            _files.ItemsSource = files;
            _files.SelectedIndex = 0;
            if (files.Count == 0) Files.Clear(T("There are no changed lines."));
        }
        catch (Exception ex) when (ex is GitException or IOException) { if (load == _load) Files.Clear(ex.Message); }
    }

    private void ShowFile()
    {
        if (_files.SelectedItem is not GitChange file || Chosen is not { } entry || _state.Repository is not { } repository) return;
        _ = Files.ShowAsync(file, () => { var (before, after) = repository.VersionsOf(entry, file); return repository.Read(before, after, file); }, () => { var (before, after) = repository.VersionsOf(entry, file); return repository.Diff(before, after, file); });
    }

    public void OpenDiff()
    {
        if (_files.SelectedItem is not GitChange file || Chosen is not { } entry || _state.Repository is not { } repository) return;
        var (before, after) = repository.VersionsOf(entry, file);
        DiffWindow.Open(_state, new GitVersion(before, T("Before|versions")), new GitVersion(after, TitleOf(entry)), wanted: file.Path);
    }

    private async Task RestoreAsync()
    {
        if (Chosen is not { } entry) return;
        bool keeps = _keeps.IsChecked == true;
        _restore.IsEnabled = false;
        bool fits = true, isDone = await GitService.WorkAsync(_window, _state, (r, _, _) => fits = r.Unshelve(entry, keeps).Count == 0);
        _restore.IsEnabled = Chosen != null;
        if (!isDone) return;
        _keeps.IsChecked = false;
        if (!fits) { GitService.TellAfter(_window, _state, GitReturn.Conflict, "", false); return; }
        Restored?.Invoke();
    }

    private async Task DeleteAsync()
    {
        if (Chosen is not { } entry) return;
        string message = $"{TitleOf(entry)}\n{AboutOf(entry)}\n\n{T("Files: {0}", _files.Items.Count)}";
        if (!DialogsService.ShowConfirm(_window, T("Delete Changes Put Aside"), message, isDanger: true)) return;
        if (await GitService.WorkAsync(_window, _state, (r, _, _) => r.DropShelved(entry))) Deleted?.Invoke();
    }

    /// <summary>Asks for a description and for which files. Gives back the words, and whether it is about all files.</summary>
    public static (string Words, bool IsAll)? Ask(Window owner, string words, int chosen, int all)
    {
        var win = Ui.Dialog(owner, T("Put Aside for Later"), 480);
        var field = Ui.Input(words);
        var some = new RadioButton { Content = T("Selected files ({0})", chosen), Margin = new Thickness(0, 12, 0, 0), GroupName = "which" };
        var every = new RadioButton { Content = T("All changes ({0})", all), Margin = new Thickness(0, 6, 0, 0), GroupName = "which" };
        bool hasChoice = chosen > 0 && chosen < all, isAgreed = false;
        (hasChoice ? some : every).IsChecked = true;
        some.Visibility = every.Visibility = hasChoice ? Visibility.Visible : Visibility.Collapsed;
        win.Content = Ui.Rows(null, Ui.Note(T("The files return to the last commit, and the changes wait in the list on the left until you bring them back.")), Ui.Field(T("Description"), field), some, every,
            Ui.Bottom(null, Ui.Cancel(win), Ui.Button(win, T("Put Aside"), () => { isAgreed = true; win.Close(); }, main: true)));
        win.Loaded += (_, _) => { field.Focus(); field.SelectAll(); };
        win.ShowDialog();
        return isAgreed ? (field.Text.Trim(), every.IsChecked == true) : null;
    }
}
