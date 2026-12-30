using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using DataObject = System.Windows.DataObject;
using DragDropEffects = System.Windows.DragDropEffects;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using RadioButton = System.Windows.Controls.RadioButton;

namespace MarGibFiles.Controls;

/// <summary>"More places": all of them, which ones are seen at once and in what order, and those that the user adds.</summary>
internal sealed class SharePlacesWindow
{
    private const string DragKind = "MarGibFiles.Place";

    private readonly Window _window;
    private readonly SharePlaces _places = SharePlaces.Load();
    private readonly StackPanel _own = new() { Margin = new Thickness(8, 6, 8, 10) }, _others = new() { Margin = new Thickness(8, 6, 8, 10) };
    private readonly TextBlock _note = Ui.Text("", "AccentAmber", 12);
    private SharePlace? _chosen;

    public SharePlacesWindow(Window owner)
    {
        _window = Ui.Dialog(owner, T("Places for sharing"), 740, 560);
        var columns = new Grid();
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(_others, 1);
        columns.Children.Add(_own);
        columns.Children.Add(_others);
        var frame = Ui.Card(new ScrollViewer { Content = columns, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false });
        frame.Padding = new Thickness(0);
        var left = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        var add = Ui.Button(_window, T("Add Your Own…"), Add);
        add.Margin = new Thickness(0);
        left.Children.Add(add);
        left.Children.Add(Ui.Button(_window, T("E-mail…"), () => AskMail(_window)));
        _note.Margin = new Thickness(1, 8, 0, 0);
        AutomationProperties.SetLiveSetting(_note, AutomationLiveSetting.Polite);
        _window.Content = Ui.Rows(frame, frame, _note, Ui.Bottom(left, Ui.Button(_window, T("Done"), _window.Close, main: true)));
        Fill("");
    }

    /// <summary>The place that was clicked, or null.</summary>
    public SharePlace? Ask()
    {
        _window.ShowDialog();
        return _chosen;
    }

    /// <summary>Makes the rows again; the keyboard goes to the place with this id.</summary>
    private void Fill(string focus)
    {
        _own.Children.Clear();
        _others.Children.Clear();
        void Title(StackPanel column, string text)
        {
            var title = Ui.Text(text, "TextSecondary", 11.5, true);
            title.Margin = new Thickness(9, 8, 0, 4);
            column.Children.Add(title);
        }
        Title(_own, T("My places, in this order"));
        for (int i = 0; i < _places.Chosen.Count; i++)
        {
            if (_places.Find(_places.Chosen[i]) is not { } place) continue;
            var row = Row(place, i);
            _own.Children.Add(row);
            if (place.Id == focus) _window.Dispatcher.BeginInvoke(new Action(() => row.MoveFocus(new TraversalRequest(FocusNavigationDirection.First))), DispatcherPriority.Input);
        }
        foreach (string text in new[] { T("Drag to change the order, or use Alt+↑ and Alt+↓."), T("The star adds a place or takes it away, up to six.") })
        {
            var note = Ui.Note(text);
            note.Margin = new Thickness(9, 8, 6, 0);
            _own.Children.Add(note);
        }
        foreach (var (group, title) in new[] { (PlaceGroup.Messenger, T("Messengers")), (PlaceGroup.Public, T("Public, everyone can see")), (PlaceGroup.Notes, T("Notes and photos")), (PlaceGroup.Own, T("Your own")) })
        {
            var rest = _places.All.Where(p => p.Group == group && !_places.Chosen.Contains(p.Id)).ToList();
            if (rest.Count > 0) Title(_others, title);
            foreach (var place in rest) _others.Children.Add(Row(place, -1));
        }
    }

    private void Change(string id, Func<bool> change)
    {
        bool isRight = change();
        _note.Text = isRight ? "" : T("There are six already. Take one away first.");
        if (!isRight) return;
        _places.Save();
        Fill(id);
    }

    /// <param name="at">Where it stands among the chosen ones, or -1.</param>
    private DockPanel Row(SharePlace place, int at)
    {
        bool isChosen = at >= 0;
        var row = new DockPanel { Background = System.Windows.Media.Brushes.Transparent };
        Button Small(string symbol, string tip, Action action)
        {
            var button = new Button { Style = (Style)_window.FindResource("FlatButton"), Padding = new Thickness(7, 6, 7, 6), ToolTip = tip };
            button.Content = Symbols.Of(symbol, button) ?? new TextBlock { Text = "✕" };
            AutomationProperties.SetName(button, $"{tip}: {place.Title}");
            button.Click += (_, _) => action();
            DockPanel.SetDock(button, Dock.Right);
            row.Children.Add(button);
            return button;
        }
        var star = Small("star", isChosen ? T("Take away from my places") : T("Add to my places"), () => Change(place.Id, () => _places.Toggle(place.Id)));
        if (isChosen && star.Content is System.Windows.Shapes.Path shape) shape.SetBinding(System.Windows.Shapes.Shape.FillProperty, new System.Windows.Data.Binding("Foreground") { Source = star });
        if (place.Group == PlaceGroup.Own) Small("", T("Remove"), () => Change("", () => { _places.Remove(place.Id); return true; }));

        var open = new Button { Style = (Style)_window.FindResource("FlatButton"), Padding = new Thickness(9, 6, 9, 6), HorizontalContentAlignment = HorizontalAlignment.Stretch, IsEnabled = place.CanOpen };
        if (!place.CanOpen) open.Opacity = 0.5;
        open.SetResourceReference(System.Windows.Controls.Control.ForegroundProperty, "TextPrimary");
        var line = new DockPanel();
        foreach (string symbol in isChosen ? new[] { "grip", place.Symbol } : new[] { place.Symbol })
        {
            var sign = (FrameworkElement)Symbols.Of(symbol, open)!;
            sign.Margin = new Thickness(0, 0, 10, 0);
            line.Children.Add(sign);
        }
        var word = Ui.Note(place.Word);
        word.Margin = new Thickness(8, 0, 0, 0);
        DockPanel.SetDock(word, Dock.Right);
        line.Children.Add(word);
        line.Children.Add(new TextBlock { Text = place.Title, TextTrimming = TextTrimming.CharacterEllipsis, FontSize = 12.5 });
        open.Content = line;
        if (place.Group == PlaceGroup.Own) open.ToolTip = place.Page;
        AutomationProperties.SetName(open, $"{place.Title}, {place.Word}");
        open.Click += (_, _) => { _chosen = place; _window.Close(); };
        row.Children.Add(open);
        if (isChosen) LetMove(row, place.Id, at);
        return row;
    }

    private void LetMove(DockPanel row, string id, int at)
    {
        void Move(string moved, int to) => Change(moved, () => { _places.Put(moved, to); return true; });
        row.PreviewKeyDown += (_, e) =>
        {
            int to = e.SystemKey switch { Key.Up => at - 1, Key.Down => at + 1, _ => -1 };
            if (Keyboard.Modifiers != ModifierKeys.Alt || to < 0 || to >= _places.Chosen.Count) return;
            e.Handled = true;
            Move(id, to);
        };
        System.Windows.Point? from = null;
        row.PreviewMouseLeftButtonDown += (_, e) => from = e.GetPosition(row);
        row.PreviewMouseMove += (_, e) =>
        {
            if (from is not { } start || e.LeftButton != MouseButtonState.Pressed || Math.Abs(e.GetPosition(row).Y - start.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            from = null;
            Mouse.Capture(null); // the button would take the end of the drag for a click
            DragDrop.DoDragDrop(row, new DataObject(DragKind, id), DragDropEffects.Move);
        };
        row.AllowDrop = true;
        row.DragOver += (_, e) => (e.Effects, e.Handled) = (e.Data.GetDataPresent(DragKind) ? DragDropEffects.Move : DragDropEffects.None, true);
        row.Drop += (_, e) =>
        {
            e.Handled = true;
            // Not while the row that is dragged is still at work
            if (e.Data.GetData(DragKind) is string moved && moved != id) _window.Dispatcher.BeginInvoke(new Action(() => Move(moved, at)));
        };
    }

    private void Add()
    {
        var ask = Ui.Dialog(_window, T("Add Your Own"), 460);
        var (name, address, problem) = (Ui.Input(), Ui.Input("https://"), Ui.Text("", "AccentAmber", 12));
        problem.Margin = new Thickness(1, 8, 0, 0);
        problem.Visibility = Visibility.Collapsed;
        AutomationProperties.SetLiveSetting(problem, AutomationLiveSetting.Assertive);
        var line = new DockPanel { Margin = new Thickness(0, 10, 0, 0) };
        var program = Ui.Button(ask, T("Program…"), () =>
        {
            var find = new Microsoft.Win32.OpenFileDialog { Filter = "*.exe|*.exe", InitialDirectory = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles) };
            if (find.ShowDialog(ask) != true) return;
            address.Text = find.FileName;
            if (name.Text.Length == 0) name.Text = Path.GetFileNameWithoutExtension(find.FileName);
        });
        program.VerticalAlignment = VerticalAlignment.Bottom;
        DockPanel.SetDock(program, Dock.Right);
        line.Children.Add(program);
        line.Children.Add(Ui.Field(T("Address of the page, or a program"), address, 0));
        void Save()
        {
            if (_places.Add(name.Text, address.Text)) { _places.Save(); Fill(""); ask.Close(); return; }
            problem.Text = T("It needs a name, and an address that begins with https:// or a program from this computer.");
            problem.Visibility = Visibility.Visible;
        }
        ask.Content = Ui.Rows(null, Ui.Field(T("Name"), name, 0), line, problem, Ui.Bottom(null, Ui.Cancel(ask), Ui.Button(ask, T("Add"), Save, main: true)));
        ask.Loaded += (_, _) => name.Focus();
        ask.ShowDialog();
    }

    /// <summary>Which program or page is used for messages. False when the user does not say.</summary>
    public static bool AskMail(Window owner)
    {
        var ask = Ui.Dialog(owner, T("What do you use for e-mail?"), 440);
        // Without a program the first page is the likely answer
        string now = ShareOptions.Mail.Length > 0 ? ShareOptions.Mail : SystemShare.HasMailAddress ? "program" : SharePanel.MailPages[0].Id;
        bool isPage = SharePlaces.IsPage(now);
        var address = Ui.Input(isPage ? now : "https://");
        address.Margin = new Thickness(24, 5, 0, 0);
        AutomationProperties.SetName(address, T("Another page"));
        var titles = SharePanel.MailPages.Select(p => p.Name).Concat(new[] { T("Another page"), T("A program on this computer") });
        var ways = titles.Select(t => new RadioButton { Content = t, Margin = new Thickness(0, 8, 0, 0) }).ToList();
        int chosen = Array.FindIndex(SharePanel.MailPages, p => p.Id == now);
        ways[chosen >= 0 ? chosen : isPage ? 2 : 3].IsChecked = true;
        address.SetBinding(UIElement.IsEnabledProperty, new System.Windows.Data.Binding("IsChecked") { Source = ways[2] });
        var all = new StackPanel();
        foreach (var way in ways)
        {
            all.Children.Add(way);
            if (way == ways[2]) all.Children.Add(address);
        }
        bool isSaved = false;
        void Save()
        {
            int n = ways.FindIndex(w => w.IsChecked == true);
            string page = address.Text.Trim();
            if (n == 2 && !SharePlaces.IsPage(page)) { address.Focus(); address.SelectAll(); return; }
            ShareOptions.Mail = n < 2 ? SharePanel.MailPages[n].Id : n == 2 ? page : "program";
            isSaved = true;
            ask.Close();
        }
        ask.Content = Ui.Rows(null, all, Ui.Bottom(null, Ui.Cancel(ask), Ui.Button(ask, T("Save"), Save, main: true)));
        ask.Loaded += (_, _) => ways.Find(w => w.IsChecked == true)!.Focus();
        ask.ShowDialog();
        return isSaved;
    }
}
