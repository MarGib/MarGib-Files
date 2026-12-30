using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Comfort;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Brushes = System.Windows.Media.Brushes;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

internal enum GoToView { All, Bookmarks, Recent }

/// <summary>"Go To…": one field that finds bookmarks, visited folders, tabs, disks, servers and commands.</summary>
internal sealed class GoToWindow : Window
{
    private const double Wide = 620;
    // More rows nobody reads
    private const int Most = 200, Rows = 9, FirstBookmarks = 10, Page = 8;

    private readonly TextBox _field = Ui.Input();
    private readonly ListBox _list;
    private readonly PathTyping _typing;
    private readonly DockPanel _problem = new() { Margin = new Thickness(4, 10, 4, 2), Visibility = Visibility.Collapsed };
    private readonly TextBlock _hint = Ui.Note("");
    private readonly Func<List<GoToItem>> _read;
    private List<GoToItem> _items;
    private GoToView _view;
    private bool _takesLetters, _isClosing;
    private int _asking;

    /// <param name="read">All that can be found; read again when something is taken away.</param>
    /// <param name="resolve">The path of a disk that a typed text means.</param>
    public GoToWindow(Window owner, GoToView view, Func<List<GoToItem>> read, Func<string, string> resolve)
    {
        (_read, _items) = (read, read());
        (Owner, Title, Width, SizeToContent) = (owner, T("Go To…").TrimEnd('…'), Wide + 40, SizeToContent.Height);
        (WindowStyle, ResizeMode, AllowsTransparency, Background, ShowInTaskbar) = (WindowStyle.None, ResizeMode.NoResize, true, Brushes.Transparent, false);
        WindowStartupLocation = WindowStartupLocation.Manual;
        var place = owner.PointToScreen(new System.Windows.Point(owner.ActualWidth / 2, 64));
        var dpi = VisualTreeHelper.GetDpi(owner);
        (Left, Top) = (place.X / dpi.DpiScaleX - Width / 2, place.Y / dpi.DpiScaleY);

        AutomationProperties.SetName(_field, T("Folder, server or command"));
        _typing = new PathTyping(_field, resolve);
        _list = new ListBox
        {
            BorderBrush = Brushes.Transparent, Background = Brushes.Transparent, Focusable = false, Margin = new Thickness(-4, 6, -4, 0), MaxHeight = Rows * 44 + 10,
            ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(Row)) }
        };
        VirtualizingPanel.SetVirtualizationMode(_list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(_list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(_list, Title);
        var style = new Style(typeof(ListBoxItem), (Style)FindResource(typeof(ListBoxItem)));
        style.Setters.Add(new Setter(HeightProperty, 44.0));
        style.Setters.Add(new Setter(FocusableProperty, false));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new System.Windows.Data.Binding { Converter = Words.Instance }));
        _list.ItemContainerStyle = style;
        _list.PreviewMouseLeftButtonUp += (_, e) => { if (Ui.RowAt(e) is GoToItem item) _ = OpenAsync(item, Keyboard.Modifiers == ModifierKeys.Control); };

        _hint.Margin = new Thickness(4, 8, 4, 0);
        var parts = new StackPanel();
        foreach (UIElement part in new UIElement[] { Ui.Hinted(_field, T("Folder, server or command")), _problem, _list, _hint }) parts.Children.Add(part);
        var frame = new Border { Child = parts, CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1), Padding = new Thickness(14), Margin = new Thickness(20, 12, 20, 28), Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 24, ShadowDepth = 6, Opacity = 0.4 } };
        frame.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        Content = frame;
        ThemeService.UseDialogColors(this);

        _field.TextChanged += (_, _) => { _takesLetters = false; Fill(); };
        _field.PreviewMouseDown += (_, _) => _takesLetters = false;
        _field.PreviewTextInput += (_, e) =>
        {
            if (!_takesLetters || e.Text.Length == 0 || char.IsControl(e.Text[0])) return;
            // Here a letter opens a bookmark, and letters without one do nothing
            e.Handled = true;
            if (_items.Find(i => i.Kind == GoToKind.Bookmark && i.Letter.Length > 0 && i.Letter.Equals(e.Text, StringComparison.CurrentCultureIgnoreCase)) is { } item) _ = OpenAsync(item, false);
        };
        PreviewKeyDown += OnKey;
        Deactivated += (_, _) => Leave();
        Closing += (_, _) => _isClosing = true;
        ContentRendered += (_, _) => _field.Focus();
        Show(view);
    }

    /// <summary>A place or a command was chosen; whether it is for the other panel.</summary>
    public event Action<GoToItem, bool>? Chosen;
    /// <summary>A path or an address was typed.</summary>
    public event Action<string, bool>? Typed;
    /// <summary>The user wants a folder that is gone out of the lists.</summary>
    public event Action<GoToItem>? Removed;
    public event Action? Gone;

    private void Leave()
    {
        if (_isClosing) return;
        _asking++;
        Close();
        Gone?.Invoke();
    }

    public void Show(GoToView view)
    {
        _view = view;
        _field.Text = "";
        _takesLetters = view == GoToView.Bookmarks;
        _hint.Text = _takesLetters ? T("Press a letter to open a bookmark") : T("Enter opens here · {0} in the other panel · Esc closes", MainWindow.ShowKeys("Ctrl+Enter"));
        Fill();
    }

    /// <summary>The key of the command that opens this window, pressed in it: only bookmarks, and all again.</summary>
    public void Turn() => Show(_view == GoToView.Bookmarks ? GoToView.All : GoToView.Bookmarks);

    private bool IsTyped => PathCompletion.IsPath(_field.Text) || ServerPlace.IsPath(_field.Text.Trim());

    private void Fill()
    {
        _asking++;
        string text = _field.Text;
        var from = _view switch
        {
            GoToView.Bookmarks => _items.FindAll(i => i.Kind == GoToKind.Bookmark),
            GoToView.Recent => _items.FindAll(i => i.Days != null).OrderBy(i => i.Days).ToList(),
            _ => _items
        };
        bool isEmpty = text.Trim().Length == 0;
        List<GoToItem> found;
        if (IsTyped) found = new();
        else if (!isEmpty) found = GoToOrder.Find(text, from);
        else if (_view != GoToView.All) found = from;
        else found = from.Where(i => i.Kind == GoToKind.Bookmark).Take(FirstBookmarks).Concat(from.Where(i => i.Kind != GoToKind.Bookmark && i.Days != null).OrderBy(i => i.Days)).ToList();
        if (found.Count > Most) found.RemoveRange(Most, found.Count - Most);
        Row.Text = text;
        _list.ItemsSource = found;
        _list.SelectedIndex = found.Count > 0 ? 0 : -1;
        if (found.Count > 0) _list.ScrollIntoView(found[0]);
        _list.Visibility = found.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Tell(found.Count == 0 && !IsTyped && !(isEmpty && _view == GoToView.All) ? T("Nothing found") : null);
    }

    /// <summary>A line above the list, with a button that takes away what it is about.</summary>
    private void Tell(string? words, GoToItem? gone = null)
    {
        _problem.Children.Clear();
        _problem.Visibility = words != null ? Visibility.Visible : Visibility.Collapsed;
        if (words == null) return;
        if (gone != null)
        {
            var remove = Ui.Quiet(this, T("Remove from the list"), () => { Removed?.Invoke(gone); Again(); });
            DockPanel.SetDock(remove, Dock.Right);
            _problem.Children.Add(remove);
        }
        var text = Ui.Text(words);
        text.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(text, AutomationLiveSetting.Assertive);
        _problem.Children.Add(text);
        (System.Windows.Automation.Peers.UIElementAutomationPeer.FromElement(text) ?? System.Windows.Automation.Peers.UIElementAutomationPeer.CreatePeerForElement(text))?.RaiseAutomationEvent(System.Windows.Automation.Peers.AutomationEvents.LiveRegionChanged);
    }

    private void Again()
    {
        int at = _list.SelectedIndex;
        _items = _read();
        Fill();
        Select(Math.Min(at, _list.Items.Count - 1));
        _field.Focus();
    }

    private void Select(int index)
    {
        if (_list.Items.Count == 0) return;
        _list.SelectedIndex = Math.Max(0, Math.Min(_list.Items.Count - 1, index));
        _list.ScrollIntoView(_list.SelectedItem);
        if (_list.ItemContainerGenerator.ContainerFromIndex(_list.SelectedIndex) is ListBoxItem row && System.Windows.Automation.Peers.UIElementAutomationPeer.FromElement(row) is { } peer)
            peer.RaiseAutomationEvent(System.Windows.Automation.Peers.AutomationEvents.AutomationFocusChanged);
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        int step = e.Key switch { Key.Up => -1, Key.Down => 1, Key.PageUp => -Page, Key.PageDown => Page, _ => 0 };
        // The list of folders below a typed path has its own keys
        if (_typing.IsOpen && (step != 0 || e.Key is Key.Tab or Key.Escape) || IsTyped && (step != 0 || e.Key == Key.Tab)) return;
        e.Handled = true;
        if (step != 0 && mods == ModifierKeys.None) { _takesLetters = false; Select(_list.SelectedIndex + step); }
        else if (e.Key == Key.Escape) Leave();
        else if (e.Key == Key.Tab) { }
        else if (e.Key == Key.P && mods == ModifierKeys.Control) Turn();
        else if (e.Key == Key.Enter && mods is ModifierKeys.None or ModifierKeys.Control) Accept(mods == ModifierKeys.Control);
        else if (e.Key == Key.Delete && mods == ModifierKeys.None && _field.Text.Length == 0)
        {
            if (_list.SelectedItem is GoToItem { Kind: GoToKind.Folder } item) { RecentFolders.Forget(item.Path); Again(); }
        }
        else e.Handled = false;
    }

    private void Accept(bool other)
    {
        if (IsTyped)
        {
            string text = _field.Text.Trim();
            Leave();
            Typed?.Invoke(text, other);
        }
        else if (_list.SelectedItem is GoToItem item) _ = OpenAsync(item, other);
    }

    /// <summary>Only now a disk is asked whether the folder is still there. Esc ends the waiting.</summary>
    private async Task OpenAsync(GoToItem item, bool other)
    {
        if (item.Kind == GoToKind.Command && other) return;
        if (item.Kind is GoToKind.Bookmark or GoToKind.Folder or GoToKind.Tab or GoToKind.Project or GoToKind.Cloud && Places.Of(item.Path) == null)
        {
            int asking = ++_asking;
            var work = Task.Run(() => (IsThere: Directory.Exists(item.Path), IsDisk: Directory.Exists(Path.GetPathRoot(item.Path))));
            if (await Task.WhenAny(work, Task.Delay(400)) != work && asking == _asking) Tell(T("Reading…"));
            var (isThere, isDisk) = await work;
            if (asking != _asking) return;
            if (!isThere) { Tell(T(isDisk ? "This folder is no longer there" : "The disk is not connected"), isDisk && item.Kind is GoToKind.Bookmark or GoToKind.Folder ? item : null); return; }
        }
        Leave();
        Chosen?.Invoke(item, other);
    }

    // ── A row ──

    private static string NoteOf(GoToItem item)
    {
        string note = item.Kind switch
        {
            GoToKind.Bookmark => T("bookmark"),
            GoToKind.Tab => T("tab"),
            GoToKind.Disk => T("disk"),
            GoToKind.Cloud => T("cloud"),
            GoToKind.Server => T("server"),
            GoToKind.Project => T("project"),
            GoToKind.Command => MainWindow.ShowKeys(((MainWindow.Command)item.Target!).KeyText),
            // Which of the days matters less when there were many
            _ => item.Visits >= 10 ? T("often, {0} times", item.Visits) : Ui.When(DateTime.Now.AddDays(-item.Days ?? 0))
        };
        return item.Letter.Length > 0 ? $"{note} · {item.Letter}" : note;
    }

    private static string WayOf(GoToItem item) => ArchivePlace.Shown(item.Path);

    private sealed class Words : IValueConverter
    {
        public static readonly Words Instance = new();
        public object Convert(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => value is GoToItem item ? string.Join(", ", new[] { item.Name, NoteOf(item), WayOf(item) }.Where(w => w.Length > 0)) : "";
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    private sealed class Row : DockPanel
    {
        /// <summary>What was looked for, to mark it in the names.</summary>
        internal static string Text = "";

        private static string SymbolOf(GoToItem item) => item.Kind switch
        {
            GoToKind.Bookmark => "star", GoToKind.Disk => "disk", GoToKind.Cloud => "cloud", GoToKind.Server => "network", GoToKind.Project => "gitBranch",
            GoToKind.Command => ((MainWindow.Command)item.Target!).Id, _ => "folder"
        };

        public Row()
        {
            DataContextChanged += (_, _) => Fill();
            Loaded += (_, _) => { if (Children.Count == 0) Fill(); };
        }

        private void Fill()
        {
            Children.Clear();
            if (DataContext is not GoToItem item) return;
            DependencyObject? above = this;
            while (above is not (null or ListBoxItem)) above = VisualTreeHelper.GetParent(above);
            if (above is not ListBoxItem row) return; // it is filled when it gets its place
            var picture = new Border { Width = 28, Child = Symbols.Of(SymbolOf(item), row), VerticalAlignment = VerticalAlignment.Center };
            Children.Add(picture);
            string note = NoteOf(item), way = WayOf(item);
            var right = new TextBlock { Text = note, FontSize = 12, Opacity = 0.8, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 2, 0) };
            SetDock(right, Dock.Right);
            Children.Add(right);

            double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip, room = Wide - 100 - ProgramFonts.Regular.Measure(note, 12, dip);
            var words = new StackPanel { Orientation = Orientation.Vertical, VerticalAlignment = VerticalAlignment.Center };
            var name = new TextBlock { FontSize = 13.5, TextTrimming = TextTrimming.CharacterEllipsis };
            int at = 0;
            foreach (var (start, length) in GoToOrder.Hits(Text, item.Name))
            {
                name.Inlines.Add(new Run(item.Name.Substring(at, start - at)));
                name.Inlines.Add(new Run(item.Name.Substring(start, length)) { FontWeight = FontWeights.Bold, TextDecorations = TextDecorations.Underline });
                at = start + length;
            }
            name.Inlines.Add(new Run(item.Name.Substring(at)));
            words.Children.Add(name);
            if (way.Length > 0) words.Children.Add(new TextBlock { Text = EndOf(way, room, dip), FontSize = 11.5, Opacity = 0.8 });
            Children.Add(words);
        }

        /// <summary>The end of a long path says more than its beginning.</summary>
        private static string EndOf(string path, double room, double dip)
        {
            string text = path;
            for (int from = 1; from < path.Length && ProgramFonts.Regular.Measure(text, 11.5, dip) > room; from++) text = "…" + path.Substring(from);
            return text;
        }
    }
}
