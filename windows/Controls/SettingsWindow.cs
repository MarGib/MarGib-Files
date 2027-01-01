using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Shapes;
using System.Windows.Threading;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using CheckBox = System.Windows.Controls.CheckBox;
using ComboBox = System.Windows.Controls.ComboBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using RadioButton = System.Windows.Controls.RadioButton;

namespace MarGibFiles.Controls;

/// <summary>Everything that the settings window changes.</summary>
public sealed record AppSetup
{
    public string Theme = "", Language = "", Icons = "", DefaultSort = "", OwnServer = "";
    public bool ShowHidden, ConfirmDelete, FoldersFirst, TypingFilters, AutoSizes, CheckUpdates, RememberFolders, RememberBooks, UpdateFromServer, UpdateFromGitHub, UpdateFromOwn, Attributes, ShowGit, DimIgnored, CommanderKeys;
    public double SpeedLimit, FontSize;
    public int TooltipDelayMs;
}

/// <summary>The settings, in the same groups as on macOS. The window stays open while the work goes on, and every change applies at once.</summary>
internal sealed class SettingsWindow : Window
{
    private readonly Func<AppSetup> _read;
    private readonly Action<AppSetup> _apply;
    private readonly Func<IEnumerable<(string Id, string Title, Brush Color)>> _icons;
    private AppSetup _shown = new();
    private bool _building;

    public SettingsWindow(Window owner, Func<AppSetup> read, Action<AppSetup> apply, Func<IEnumerable<(string Id, string Title, Brush Color)>> icons)
    {
        (_read, _apply, _icons) = (read, apply, icons);
        Owner = owner;
        Width = 820;
        MaxHeight = SystemParameters.WorkArea.Height;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        SetResourceReference(BackgroundProperty, "BgPopup");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        SetResourceReference(FontFamilyProperty, "TextFont");
        ShowInTaskbar = false;
        ThemeService.UseDialogColors(this);
        Build();

        PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape || Keyboard.FocusedElement is ComboBoxItem or ComboBox { IsDropDownOpen: true }) return;
            e.Handled = true;
            Close();
        };
        // The same settings can be changed from the menus and with keys
        Activated += (_, _) => Refresh();
        ThemeService.Changed += Refresh;
        LanguageChanged += Refresh;
        Closed += (_, _) => { ThemeService.Changed -= Refresh; LanguageChanged -= Refresh; };
    }

    /// <summary>After the click or key that made the change has ended.</summary>
    private void Refresh() => Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => { if (IsLoaded && _read() != _shown) Build(); }));

    private void Change(Action<AppSetup> change)
    {
        if (_building) return;
        var next = _read() with { };
        change(next);
        bool rebuild = next.Theme != _shown.Theme || next.Language != _shown.Language;
        if (!rebuild) _shown = next;
        _apply(next);
        if (rebuild) Refresh();
    }

    private void Build()
    {
        string? focused = (Keyboard.FocusedElement as FrameworkElement)?.Tag as string;
        double place = (Content as ScrollViewer)?.VerticalOffset ?? 0;
        _building = true;
        var now = _shown = _read() with { };
        Title = T("MarGib Files Settings");

        var cards = new StackPanel { Margin = new Thickness(20, 14, 20, 20) };
        cards.Children.Add(Card(T("Appearance"),
            Themes(now.Theme),
            Row(T("Toolbar icons:"), IconColors(now.Icons)),
            Row(T("Language:"), Choice("language", SupportedLanguages.Select(l => (l.Code, l.DisplayName)), now.Language, (s, v) => s.Language = v)),
            Row(T("Text size:"), TextSize(now.FontSize))));
        var clear = new System.Windows.Controls.Button { Content = T("Clear"), Padding = new Thickness(10, 3, 10, 4), FontSize = 12, Tag = "clearFolders", IsEnabled = Services.RecentFolders.List.Count > 0 };
        clear.Click += (_, _) => { Services.RecentFolders.Clear(); clear.IsEnabled = false; };
        var clearBooks = new System.Windows.Controls.Button { Content = T("Clear"), Padding = new Thickness(10, 3, 10, 4), FontSize = 12, Tag = "clearBooks", IsEnabled = Books.BookPlaces.HasAny };
        clearBooks.Click += (_, _) => { Books.BookPlaces.Clear(); clearBooks.IsEnabled = false; };
        cards.Children.Add(Card(T("File list"),
            Row(T("Sort new folders by:"), Choice("sort", StartValues.Sorts.Zip(new[] { "Date, newest first", "Date, oldest first", "Name", "Ext", "Size" }, (id, title) => (id, T(title))), now.DefaultSort, (s, v) => s.DefaultSort = v)),
            Switch("Folders before files", now.FoldersFirst, (s, on) => s.FoldersFirst = on),
            Switch("Show hidden files", now.ShowHidden, (s, on) => s.ShowHidden = on),
            Switch("Column with attributes", now.Attributes, (s, on) => s.Attributes = on),
            Switch("Calculate folder sizes automatically", now.AutoSizes, (s, on) => s.AutoSizes = on),
            Switch("Typing filters the list", now.TypingFilters, (s, on) => s.TypingFilters = on),
            Switch("Remember recent folders", now.RememberFolders, (s, on) => s.RememberFolders = on),
            Row(T("Recent folders"), clear),
            Switch("Remember the place in books", now.RememberBooks, (s, on) => s.RememberBooks = on),
            Row(T("Places and bookmarks in books"), clearBooks),
            Row(T("Keyboard Shortcuts"), Choice("keys", new[] { (false, "MarGib Files"), (true, T("As in Total Commander")) }, now.CommanderKeys, (s, v) => s.CommanderKeys = v))));
        cards.Children.Add(Card(T("Clouds in the sidebar"), CloudRows().ToArray()));
        var operations = new List<FrameworkElement>
        {
            Switch("Ask before moving to Recycle Bin", now.ConfirmDelete, (s, on) => s.ConfirmDelete = on),
            Row(T("Copying speed limit:"), Choice("limit", StartValues.SpeedLimits.Select(x => (x, x == 0 ? T("No limit") : $"{x:0} MB/s")), now.SpeedLimit, (s, v) => s.SpeedLimit = v)),
            Row(T("Tooltip delay:"), Choice("delay", StartValues.TooltipDelays.Union(new[] { now.TooltipDelayMs }).OrderBy(x => x).Select(x => (x, $"{x / 1000.0:0.0} s")), now.TooltipDelayMs, (s, v) => s.TooltipDelayMs = v))
        };
        if (!StorePackage.IsUsed) operations.AddRange(new FrameworkElement[] { Switch("Look for new versions by itself", now.CheckUpdates, (s, on) => s.CheckUpdates = on), UpdatePlaces(now) });
        cards.Children.Add(Card(T("Operations"), operations.ToArray()));

        var git = new List<FrameworkElement>
        {
            Switch("Show Git in folders", now.ShowGit, (s, on) => s.ShowGit = on),
            Switch("Dim files that Git ignores", now.DimIgnored, (s, on) => s.DimIgnored = on)
        };
        foreach (string folder in GitService.Trusted.Folders)
        {
            var forget = new System.Windows.Controls.Button { Content = T("Do Not Trust"), Padding = new Thickness(10, 3, 10, 4), FontSize = 12, Tag = "trusted" };
            forget.Click += (_, _) => { GitService.Trusted.Remove(folder); Build(); };
            git.Add(Row(folder, forget));
        }
        cards.Children.Add(Card("Git", git.ToArray()));

        var scroll = new ScrollViewer { Content = cards, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        Content = scroll;
        scroll.ScrollToVerticalOffset(place);
        _building = false;
        if (focused != null) Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => Find(cards, focused)?.Focus()));
    }

    private static FrameworkElement? Find(DependencyObject parent, string tag)
    {
        foreach (object child in LogicalTreeHelper.GetChildren(parent))
        {
            if (child is FrameworkElement { Focusable: true } f && f.Tag as string == tag) return f;
            if (child is DependencyObject d && Find(d, tag) is { } found) return found;
        }
        return null;
    }

    // ── Parts ──

    private static StackPanel Card(string title, params FrameworkElement[] rows)
    {
        var lines = new StackPanel();
        foreach (var row in rows)
        {
            if (lines.Children.Count > 0)
            {
                var line = new Border { Height = 1 };
                line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
                lines.Children.Add(line);
            }
            lines.Children.Add(row);
        }
        var box = new Border { Child = lines, CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), Padding = new Thickness(14, 2, 14, 2), Margin = new Thickness(0, 6, 0, 0) };
        box.SetResourceReference(Border.BackgroundProperty, "BgSurface");
        box.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        var card = new StackPanel { Margin = new Thickness(0, 12, 0, 0) };
        card.Children.Add(Ui.Text(title, "TextSecondary", 12.5, bold: true));
        card.Children.Add(box);
        return card;
    }

    private static DockPanel Row(string label, FrameworkElement control)
    {
        string name = Bare(label);
        if (AutomationProperties.GetName(control).Length == 0) AutomationProperties.SetName(control, name);
        var row = new DockPanel { MinHeight = 38, Background = Brushes.Transparent };
        control.VerticalAlignment = VerticalAlignment.Center;
        control.Margin = new Thickness(16, 4, 0, 4);
        DockPanel.SetDock(control, Dock.Right);
        row.Children.Add(control);
        var text = Ui.Text(name, size: 13);
        text.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(text);
        return row;
    }

    private DockPanel Switch(string text, bool on, Action<AppSetup, bool> set)
    {
        var box = new CheckBox { IsChecked = on, Tag = text, Style = (Style)FindResource("SwitchStyle") };
        box.Checked += (_, _) => Change(s => set(s, true));
        box.Unchecked += (_, _) => Change(s => set(s, false));
        var row = Row(T(text), box);
        row.MouseLeftButtonUp += (_, _) => box.IsChecked = box.IsChecked != true; // the switch itself handles its own clicks
        return row;
    }

    /// <summary>Every cloud with a switch, and a way to add a folder that nobody tells about.</summary>
    private IEnumerable<FrameworkElement> CloudRows()
    {
        System.Windows.Controls.Button Small(string text, string tag, Action action)
        {
            var button = new System.Windows.Controls.Button { Content = text, Padding = new Thickness(10, 3, 10, 4), FontSize = 12, Tag = tag };
            button.Click += (_, _) => { action(); Build(); };
            return button;
        }
        var window = (MainWindow)Owner;
        foreach (var cloud in Services.Clouds.All)
        {
            DockPanel row;
            if (cloud.IsOwn) row = Row(cloud.Name, Small(T("Remove"), cloud.Path, () => window.RemoveCloud(cloud)));
            else
            {
                var box = new CheckBox { IsChecked = !Services.Clouds.IsHidden(cloud), Tag = cloud.Path, Style = (Style)FindResource("SwitchStyle") };
                Ui.OnTurned(box, on => window.HideCloud(cloud, !on));
                row = Row(cloud.Name, box);
                row.MouseLeftButtonUp += (_, _) => box.IsChecked = box.IsChecked != true;
            }
            row.ToolTip = cloud.Path;
            yield return row;
        }
        yield return Row(T("A folder that was not found"), Small(T("Add"), "addCloud", () => window.AddCloud(this)));
    }

    /// <summary>Where new versions are looked for. It stays open when they are looked for only by hand.</summary>
    private StackPanel UpdatePlaces(AppSetup now)
    {
        var none = Ui.Note(T("No place is selected, so MarGib Files does not look for new versions."));
        none.Margin = new Thickness(0, 0, 0, 9);
        var boxes = new List<CheckBox>();
        void Tell() => none.Visibility = boxes.Exists(b => b.IsChecked == true) ? Visibility.Collapsed : Visibility.Visible;
        CheckBox Place(string id, ReleasePlace place, bool on, Action<AppSetup, bool> set)
        {
            var box = Ui.Check(UpdateService.NameOf(place), on);
            (box.Margin, box.Tag, box.VerticalAlignment) = (new Thickness(0, 0, 18, 0), id, VerticalAlignment.Center);
            box.Checked += (_, _) => { Change(s => set(s, true)); Tell(); };
            box.Unchecked += (_, _) => { Change(s => set(s, false)); Tell(); };
            boxes.Add(box);
            return box;
        }
        var places = new WrapPanel
        {
            Children = { Place("updateServer", ReleasePlace.Server, now.UpdateFromServer, (s, on) => s.UpdateFromServer = on), Place("updateGitHub", ReleasePlace.GitHub, now.UpdateFromGitHub, (s, on) => s.UpdateFromGitHub = on) }
        };

        var own = Place("updateOwn", ReleasePlace.Own, now.UpdateFromOwn, (s, on) => s.UpdateFromOwn = on);
        var address = Ui.Input(now.OwnServer);
        address.Tag = "ownServer";
        var answer = Ui.Note("");
        (answer.Margin, answer.Visibility) = (new Thickness(0, 2, 0, 9), Visibility.Collapsed);
        AutomationProperties.SetLiveSetting(answer, AutomationLiveSetting.Polite);
        void Say(string text) => (answer.Text, answer.Visibility) = (text, text.Length > 0 ? Visibility.Visible : Visibility.Collapsed);
        void Keep()
        {
            address.Text = Releases.AddressOf(address.Text) ?? address.Text.Trim();
            Change(s => s.OwnServer = address.Text);
        }
        var check = new System.Windows.Controls.Button { Content = T("Check|Git"), Padding = new Thickness(12, 4, 12, 5), Margin = new Thickness(8, 0, 0, 0), Tag = "checkOwn" };
        check.Click += async (_, _) =>
        {
            Keep();
            string asked = address.Text;
            if (Releases.AddressOf(asked) == null) { Say(T("Enter an address that begins with https://, or a folder. In a local network http:// works too.")); return; }
            Say(T("Checking…"));
            var said = await Releases.AskAsync(ReleasePlace.Own, asked);
            if (address.Text == asked) Say(said.Newest != null ? T("Newest version there: {0}", said.Newest.Version) : T(said.HasAnswer ? "There is no version for this system at this address." : "No list of versions can be read at this address."));
        };
        address.TextChanged += (_, _) => Say("");
        address.LostKeyboardFocus += (_, _) => Keep();
        address.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; check.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent)); } };
        var line = new DockPanel { MinHeight = 38 };
        DockPanel.SetDock(check, Dock.Right);
        var field = Ui.Hinted(address, "https://…");
        AutomationProperties.SetName(address, T("Own server"));
        field.VerticalAlignment = check.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(own);
        line.Children.Add(check);
        line.Children.Add(field);
        foreach (var part in new FrameworkElement[] { field, check }) part.SetBinding(IsEnabledProperty, new Binding(nameof(CheckBox.IsChecked)) { Source = own });

        Tell();
        return new StackPanel { Children = { Row(T("Look for new versions on:"), places), line, answer, none } };
    }

    private ComboBox Choice<V>(string tag, IEnumerable<(V Value, string Title)> items, V selected, Action<AppSetup, V> set)
    {
        var box = Ui.Choice(items, selected);
        box.Tag = tag;
        box.MinWidth = 150;
        box.FontSize = 12.5;
        box.SelectionChanged += (_, _) => { if (box.SelectedValue is V v) Change(s => set(s, v)); };
        return box;
    }

    private sealed class IconColor
    {
        public string Id { get; set; } = "";
        public string Title { get; set; } = "";
        public Brush? Color { get; set; }
        public override string ToString() => Title;
    }

    private ComboBox IconColors(string selected)
    {
        var dot = new FrameworkElementFactory(typeof(Ellipse));
        dot.SetValue(WidthProperty, 13.0);
        dot.SetValue(HeightProperty, 13.0);
        dot.SetValue(MarginProperty, new Thickness(0, 0, 7, 0));
        dot.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        dot.SetBinding(Shape.FillProperty, new Binding(nameof(IconColor.Color)));
        dot.SetResourceReference(Shape.StrokeProperty, "BorderControl");
        var text = new FrameworkElementFactory(typeof(TextBlock));
        text.SetBinding(TextBlock.TextProperty, new Binding(nameof(IconColor.Title)));
        var line = new FrameworkElementFactory(typeof(StackPanel));
        line.SetValue(StackPanel.OrientationProperty, Orientation.Horizontal);
        line.AppendChild(dot);
        line.AppendChild(text);

        var box = new ComboBox { Tag = "icons", Height = 30, MinWidth = 150, FontSize = 12.5, SelectedValuePath = nameof(IconColor.Id), ItemTemplate = new DataTemplate { VisualTree = line } };
        foreach (var (id, title, color) in _icons()) box.Items.Add(new IconColor { Id = id, Title = title, Color = color });
        box.SelectedValue = selected;
        box.SelectionChanged += (_, _) => { if (box.SelectedValue is string v) Change(s => s.Icons = v); };
        return box;
    }

    /// <summary>Light themes in one row, dark ones and the one in between in the next, each with its name.</summary>
    private StackPanel Themes(string selected)
    {
        var all = new StackPanel { Margin = new Thickness(0, 9, 0, 8) };
        all.Children.Add(Ui.Text(Bare(T("Theme:")), size: 13));
        foreach (var ids in new[] { new[] { "system" }.Concat(ThemeService.LightIds), ThemeService.DarkIds.Concat(ThemeService.MiddleIds) })
        {
            var row = new WrapPanel { Margin = new Thickness(-8, 6, -8, 0) };
            foreach (string id in ids) row.Children.Add(Tile(id));
            all.Children.Add(row);
        }
        return all;

        StackPanel Tile(string id)
        {
            var tile = new RadioButton { Content = new ThemeSample(id), Tag = "theme-" + id, IsChecked = id == selected, GroupName = "theme", HorizontalAlignment = HorizontalAlignment.Center, Style = (Style)FindResource("ThemeTile") };
            AutomationProperties.SetName(tile, ThemeService.Title(id));
            tile.Checked += (_, _) => Change(s => s.Theme = id);
            var name = Ui.Text(ThemeService.Title(id), id == selected ? "TextPrimary" : "TextSecondary", 11, bold: id == selected);
            name.TextAlignment = TextAlignment.Center;
            var both = new StackPanel { Width = 84, Background = Brushes.Transparent, Cursor = System.Windows.Input.Cursors.Hand };
            both.Children.Add(tile);
            both.Children.Add(name);
            both.MouseLeftButtonUp += (_, _) => tile.IsChecked = true;
            return both;
        }
    }

    private StackPanel TextSize(double size)
    {
        const double Smallest = 10, Largest = 20;
        var value = Ui.Text(size.ToString("0.#"), size: 13);
        value.VerticalAlignment = VerticalAlignment.Center;
        value.Margin = new Thickness(0, 0, 10, 0);
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        row.Children.Add(value);
        foreach (int step in new[] { -1, 1 })
        {
            var button = new System.Windows.Controls.Primitives.RepeatButton { Content = step < 0 ? "−" : "+", Tag = step < 0 ? "smaller" : "larger", Style = (Style)FindResource("StepButton") };
            AutomationProperties.SetName(button, Bare(T("Text size:")) + (step < 0 ? " −" : " +"));
            button.Click += (_, _) =>
            {
                size = Math.Max(Smallest, Math.Min(Largest, step < 0 ? Math.Ceiling(size) - 1 : Math.Floor(size) + 1));
                value.Text = size.ToString("0.#");
                Change(s => s.FontSize = size);
            };
            row.Children.Add(button);
        }
        return row;
    }
}
