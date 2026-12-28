using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ComboBox = System.Windows.Controls.ComboBox;
using ContextMenu = System.Windows.Controls.ContextMenu;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>The title of a group; a click folds it.</summary>
internal sealed class GitGroupRow
{
    public char Key;
    public string Title = "";
    public int Count;
    public bool IsFolded;
}

/// <summary>The end of a long group.</summary>
internal sealed class GitMoreRow
{
    public char Key;
    public string Title = "";
}

/// <summary>A branch or a tag, with the parts of its name that were looked for.</summary>
internal sealed class GitReferenceRow
{
    public GitReference Reference = new();
    public List<(int Start, int Length)> Found = new();
}

/// <summary>Branches of this computer, of the server, and tags, with a search over all of them and a choice of people.</summary>
internal sealed class GitBranchList : DockPanel
{
    private const int Most = 200;
    private static readonly char[] Keys = { 'b', 'r', 't' };

    private readonly GitState _state;
    private readonly TextBox _search = Ui.Input();
    private readonly ComboBox _people = new() { Height = 28, Margin = new Thickness(0, 6, 0, 0) };
    private readonly Button _inHistory;
    private readonly HashSet<char> _whole = new();
    private readonly Dictionary<GitReference, string> _names = new();
    private string _folded;
    private string? _mine;
    private bool _isFilling;

    public readonly ListBox Rows = GitRow.List(T("Branches|Git"), small: true);

    public GitBranchList(Window window, GitState state)
    {
        _state = state;
        _folded = GitOptions.FoldedOf(state.Place.Root);
        var field = Ui.Hinted(_search, T("Search branches"));
        _search.ToolTip = MainWindow.ShowKeys("Ctrl+Shift+F");
        _search.TextChanged += (_, _) => Fill();
        _search.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Down) return;
            e.Handled = true;
            Rows.SelectedItem ??= Rows.Items.OfType<GitReferenceRow>().FirstOrDefault();
            Ui.FocusRow(Rows);
        };
        _people.ToolTip = T("After the author of the last commit in the branch");
        AutomationProperties.SetName(_people, T("People"));
        _people.SelectionChanged += (_, _) => { if (!_isFilling) { Fill(); PersonChanged?.Invoke(); } };
        _inHistory = new Button { Content = T("Show in History Too"), Style = (Style)window.FindResource("FlatButton"), Margin = new Thickness(0, 4, 0, 0), Padding = new Thickness(6, 3, 6, 4), FontSize = 12, Visibility = Visibility.Collapsed };
        _inHistory.SetResourceReference(System.Windows.Controls.Control.ForegroundProperty, "AccentBlue");
        _inHistory.Click += (_, _) => { if (Email.Length > 0) HistoryWanted?.Invoke(null, Email); };
        Rows.Margin = new Thickness(-4, 6, -4, 0);
        foreach (UIElement part in new UIElement[] { field, _people, _inHistory }) { SetDock(part, Dock.Top); Children.Add(part); }
        Children.Add(Rows);

        Rows.PreviewMouseLeftButtonUp += (_, e) => { if (Ui.RowAt(e) is { } row) Click(row); };
        Rows.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) is GitReferenceRow { Reference.Kind: not GitReferenceKind.Tag } row) SwitchWanted?.Invoke(row.Reference); };
        Rows.KeyDown += OnKey;
        Rows.ContextMenuOpening += (_, e) =>
        {
            if (Selected is not { } reference) { e.Handled = true; return; }
            Rows.ContextMenu = new ContextMenu();
            foreach (var item in Menu?.Invoke(reference) ?? Enumerable.Empty<object>()) Rows.ContextMenu.Items.Add(item);
        };
        Rows.ContextMenu = new ContextMenu();
        FillPeople(new());
    }

    public GitReferences References { get; private set; } = new(new());
    public GitReference? Selected => (Rows.SelectedItem as GitReferenceRow)?.Reference;

    /// <summary>The address of the chosen person, or nothing.</summary>
    public string Email => (_people.SelectedValue as string) is not { } value ? "" : value == "me" ? _mine ?? "" : value;

    /// <summary>A branch, or all commits of a person.</summary>
    public event Action<GitReference?, string>? HistoryWanted;
    public event Action<GitReference>? SwitchWanted;
    public event Action? PersonChanged;
    public Func<GitReference, IEnumerable<object>>? Menu;

    public void FocusSearch() { _search.Focus(); _search.SelectAll(); }

    /// <summary>Whether there was a search to be cleared.</summary>
    public bool ClearSearch()
    {
        if (_search.Text.Length == 0) return false;
        _search.Text = "";
        return true;
    }

    /// <param name="mine">The address of the user, when Git knows it.</param>
    public void Show(GitReferences references, string? mine)
    {
        (References, _mine) = (references, mine?.ToLowerInvariant());
        _names.Clear();
        foreach (var r in references.All) _names[r] = Plain(r.Shown);
        FillPeople(references.People());
        Fill();
    }

    private void FillPeople(List<(GitPerson Person, int Count)> people)
    {
        _isFilling = true;
        string chosen = _people.SelectedValue as string ?? "";
        _people.SelectedValuePath = "Tag";
        _people.Items.Clear();
        _people.Items.Add(new ComboBoxItem { Content = T("All People"), Tag = "" });
        _people.Items.Add(new ComboBoxItem { Content = T("Mine|branches"), Tag = "me", IsEnabled = _mine != null });
        foreach (var (person, count) in people.Take(100)) _people.Items.Add(new ComboBoxItem { Content = $"{(person.Name.Length > 0 ? person.Name : person.Email)}   {count}", Tag = person.Email, ToolTip = person.ToString() });
        _people.SelectedValue = chosen;
        if (_people.SelectedIndex < 0) _people.SelectedIndex = 0;
        _isFilling = false;
    }

    /// <summary>Small letters without accents, each in its place.</summary>
    private static string Plain(string text)
    {
        var plain = new StringBuilder(text.Length);
        foreach (char c in text)
        {
            char low = char.ToLowerInvariant(c);
            plain.Append(low < 0x80 ? low : low == 'ł' ? 'l' : char.IsSurrogate(low) ? low : low.ToString().Normalize(NormalizationForm.FormD)[0]);
        }
        return plain.ToString();
    }

    private void Fill()
    {
        var words = Plain(_search.Text).Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
        string email = Email;
        _inHistory.Visibility = email.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var selected = Selected?.Full;
        var rows = new List<object>();
        foreach (var (key, title, all) in new[] { ('b', T("On This Computer"), References.Branches), ('r', T("On the Server"), References.Remotes), ('t', T("Tags|Git"), References.Tags) })
        {
            // People belong to branches; a tag of somebody is not looked for
            var found = all.Where(r => (email.Length == 0 || r.Kind != GitReferenceKind.Tag && r.Person.Email == email) && words.All(_names[r].Contains)).ToList();
            if (found.Count == 0) continue;
            bool isFolded = _folded.IndexOf(key) >= 0 && words.Length == 0;
            rows.Add(new GitGroupRow { Key = key, Title = title, Count = found.Count, IsFolded = isFolded });
            if (isFolded) continue;
            bool cuts = found.Count > Most && !_whole.Contains(key);
            foreach (var r in cuts ? found.Take(Most) : found) rows.Add(new GitReferenceRow { Reference = r, Found = Places(_names[r], words, r.Shown.Length - r.Name.Length) });
            if (cuts) rows.Add(new GitMoreRow { Key = key, Title = T("Show All ({0})", found.Count) });
        }
        Rows.ItemsSource = rows;
        Rows.SelectedItem = rows.OfType<GitReferenceRow>().FirstOrDefault(r => r.Reference.Full == selected);
    }

    /// <summary>Places in the short name, which is what the row shows.</summary>
    private static List<(int, int)> Places(string name, string[] words, int before) =>
        words.Select(w => (At: name.IndexOf(w, StringComparison.Ordinal) - before, w.Length)).Where(p => p.At >= 0).OrderBy(p => p.At).ToList();

    private void Click(object row)
    {
        switch (row)
        {
            case GitGroupRow group: Fold(group); break;
            case GitMoreRow more: _whole.Add(more.Key); Fill(); break;
            case GitReferenceRow r: HistoryWanted?.Invoke(r.Reference, ""); break;
        }
    }

    private void Fold(GitGroupRow group)
    {
        _folded = _folded.IndexOf(group.Key) >= 0 ? _folded.Replace(group.Key.ToString(), "") : _folded + group.Key;
        GitOptions.Fold(_state.Place.Root, new string(Keys.Where(k => _folded.IndexOf(k) >= 0).ToArray()));
        Fill();
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        switch (e.Key)
        {
            case Key.Enter when Rows.SelectedItem is GitReferenceRow { Reference.Kind: not GitReferenceKind.Tag } row: SwitchWanted?.Invoke(row.Reference); break;
            case Key.Enter or Key.Space when Rows.SelectedItem is { } row:
                int at = Rows.SelectedIndex;
                Click(row);
                Rows.SelectedIndex = Math.Min(at, Rows.Items.Count - 1);
                Ui.FocusRow(Rows);
                break;
            default: return;
        }
        e.Handled = true;
    }

    public void Select(string? full)
    {
        Rows.SelectedItem = Rows.Items.OfType<GitReferenceRow>().FirstOrDefault(r => r.Reference.Full == full);
        if (Rows.SelectedItem != null) Rows.ScrollIntoView(Rows.SelectedItem);
    }
}
