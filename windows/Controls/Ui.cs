using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using System.Windows.Input;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ComboBox = System.Windows.Controls.ComboBox;
using Control = System.Windows.Controls.Control;
using DataGrid = System.Windows.Controls.DataGrid;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>Building blocks of dialogs, so that all of them have the same look, spacing and keys.</summary>
internal static class Ui
{
    /// <summary>A dialog over its owner. Esc closes it. Without a height it takes the size of its content.</summary>
    public static Window Dialog(Window owner, string title, double width, double height = 0)
    {
        var w = new Window
        {
            Title = title, Width = width, Owner = owner, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            MaxHeight = SystemParameters.WorkArea.Height
        };
        if (height > 0)
        {
            w.Height = height;
            w.MinWidth = Math.Min(width, 480);
            w.MinHeight = Math.Min(height, 320);
        }
        else
        {
            w.SizeToContent = SizeToContent.Height;
            w.ResizeMode = ResizeMode.NoResize;
        }
        Services.ThemeService.UseDialogColors(w);
        w.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape || Keyboard.FocusedElement is ComboBox { IsDropDownOpen: true }) return;
            e.Handled = true;
            w.Close();
        };
        return w;
    }

    public static TextBlock Text(string text, string color = "TextPrimary", double size = 12.5, bool bold = false)
    {
        var t = new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal };
        t.SetResourceReference(TextBlock.ForegroundProperty, color);
        return t;
    }

    public static TextBlock Note(string text) => Text(text, "TextSecondary", 12);

    public static TextBox Input(string text = "", double width = double.NaN) => new() { Text = text, Width = width, MinHeight = 28, Padding = new Thickness(6, 4, 6, 4) };

    /// <summary>Puts the word "Search" into an empty field.</summary>
    public static Grid Search(TextBox field)
    {
        string word = T("Search");
        System.Windows.Automation.AutomationProperties.SetName(field, word);
        var hint = Note(word);
        hint.Margin = new Thickness(10, 6, 0, 0);
        hint.IsHitTestVisible = false;
        field.TextChanged += (_, _) => hint.Visibility = field.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var box = new Grid();
        box.Children.Add(field);
        box.Children.Add(hint);
        return box;
    }

    /// <summary>A label with a field below it.</summary>
    public static StackPanel Field(string label, FrameworkElement field, double top = 10)
    {
        var note = Note(label);
        note.Margin = new Thickness(1, 0, 0, 4);
        System.Windows.Automation.AutomationProperties.SetName(field, Bare(label));
        var s = new StackPanel { Margin = new Thickness(0, top, 0, 0) };
        s.Children.Add(note);
        s.Children.Add(field);
        return s;
    }

    public static CheckBox Check(string text, bool on) => new() { Content = text, IsChecked = on, Margin = new Thickness(0, 8, 0, 0) };

    public static ComboBox Choice<T>(IEnumerable<(T Value, string Title)> items, T selected)
    {
        var box = new ComboBox { Height = 30, DisplayMemberPath = "Value", SelectedValuePath = "Key" };
        foreach (var (value, title) in items) box.Items.Add(new KeyValuePair<T, string>(value, title));
        box.SelectedValue = selected;
        return box;
    }

    public static Button Button(Window window, string text, Action action, bool main = false)
    {
        var b = new Button
        {
            Content = text, Style = (Style)window.FindResource(main ? "PrimaryButton" : "ActionButton"),
            Padding = new Thickness(16, 6, 16, 7), Margin = new Thickness(8, 0, 0, 0), FontSize = 12.5, MinWidth = 84, IsDefault = main
        };
        b.Click += (_, _) => action();
        return b;
    }

    /// <summary>A few choices joined into one bar, one of them on.</summary>
    public static System.Windows.Controls.Panel Segments<V>(Window window, string name, IReadOnlyList<(V Value, string Title)> items, V selected, Action<V> choose, bool isWide = false)
    {
        System.Windows.Controls.Panel row = isWide ? new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 } : new StackPanel { Orientation = Orientation.Horizontal };
        AutomationProperties.SetName(row, name);
        System.Windows.Controls.Primitives.ToggleButton? on = null;
        foreach (var (value, title) in items)
        {
            var b = new System.Windows.Controls.Primitives.ToggleButton { Content = title, Style = (Style)window.FindResource("SignToggle"), IsChecked = Equals(value, selected), FontSize = 12.5 };
            bool isFirst = row.Children.Count == 0, isLast = row.Children.Count == items.Count - 1;
            b.Margin = new Thickness(isFirst ? 0 : -1, 0, 0, 0);
            b.Loaded += (_, _) => { b.ApplyTemplate(); if (b.Template.FindName("Bd", b) is Border edge) edge.CornerRadius = new CornerRadius(isFirst ? 6 : 0, isLast ? 6 : 0, isLast ? 6 : 0, isFirst ? 6 : 0); };
            // Not the click, because screen readers switch it without one. A choice that is on stays on
            b.Checked += (_, _) =>
            {
                on = b;
                foreach (System.Windows.Controls.Primitives.ToggleButton other in row.Children) if (other != b) other.IsChecked = false;
                choose(value);
            };
            b.Unchecked += (_, _) => { if (on == b) b.IsChecked = true; };
            if (b.IsChecked == true) on = b;
            row.Children.Add(b);
        }
        return row;
    }

    /// <summary>A password, which can be shown while it is written.</summary>
    internal sealed class PasswordField
    {
        public readonly PasswordBox Hidden = new() { MinHeight = 28 };
        public readonly TextBox Plain = Input();
        public bool IsShown;
        public event Action? Changed;
        public string Text => IsShown ? Plain.Text : Hidden.Password;
        public void Tell() => Changed?.Invoke();
        public void Focus() { if (IsShown) Plain.Focus(); else Hidden.Focus(); }
    }

    /// <param name="hint">What stands in the field as long as it is empty.</param>
    public static (DockPanel Line, PasswordField Field) Password(Window window, string name, string hint = "")
    {
        var field = new PasswordField();
        var (hidden, plain) = (field.Hidden, field.Plain);
        plain.Visibility = Visibility.Collapsed;
        var eye = new System.Windows.Controls.Primitives.ToggleButton { Content = "\uE7B3", FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets"), Width = 34, Margin = new Thickness(6, 0, 0, 0), Style = (Style)window.FindResource("SignToggle"), ToolTip = T("Show the password") };
        AutomationProperties.SetName(eye, T("Show the password"));
        eye.Click += (_, _) =>
        {
            field.IsShown = eye.IsChecked == true;
            if (field.IsShown) plain.Text = hidden.Password; else hidden.Password = plain.Text;
            (plain.Visibility, hidden.Visibility) = field.IsShown ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Collapsed, Visibility.Visible);
            field.Focus();
            plain.CaretIndex = plain.Text.Length;
            field.Tell();
        };
        var note = Note(hint);
        (note.IsHitTestVisible, note.Margin, note.VerticalAlignment) = (false, new Thickness(11, 0, 8, 0), VerticalAlignment.Center);
        void Tell()
        {
            note.Visibility = field.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            field.Tell();
        }
        hidden.PasswordChanged += (_, _) => Tell();
        plain.TextChanged += (_, _) => Tell();
        AutomationProperties.SetName(hidden, name);
        AutomationProperties.SetName(plain, name);
        var line = new DockPanel();
        DockPanel.SetDock(eye, Dock.Right);
        line.Children.Add(eye);
        line.Children.Add(new Grid { Children = { hidden, plain, note } });
        return (line, field);
    }

    /// <summary>What a box does when the user turns it, also with a screen reader, which makes no click.</summary>
    /// <returns>Shows a state without doing anything.</returns>
    public static Action<bool?> OnTurned(CheckBox box, Action<bool> action)
    {
        bool isShowing = false;
        box.Checked += (_, _) => { if (!isShowing) action(true); };
        box.Unchecked += (_, _) => { if (!isShowing) action(false); };
        return state => (isShowing, box.IsChecked, isShowing) = (true, state, false);
    }

    /// <summary>A button that looks like a word in a text.</summary>
    public static Button Quiet(Window window, string text, Action action)
    {
        var b = new Button { Content = text, Style = (Style)window.FindResource("FlatButton"), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(6, 3, 6, 4) };
        b.SetResourceReference(Control.ForegroundProperty, "AccentBlue");
        b.Click += (_, _) => action();
        return b;
    }

    /// <summary>The look of a button after which something is gone.</summary>
    public static Button Danger(Button b)
    {
        b.SetResourceReference(Control.BackgroundProperty, "DangerBg");
        b.SetResourceReference(Control.BorderBrushProperty, "DangerBg");
        b.SetResourceReference(Control.ForegroundProperty, "DangerText");
        return b;
    }

    /// <summary>Buttons at the bottom right, with an optional note on the left.</summary>
    public static DockPanel Bottom(UIElement? left, params Button[] buttons)
    {
        var row = new DockPanel { Margin = new Thickness(0, 16, 0, 0), LastChildFill = left != null };
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom };
        foreach (var b in buttons) right.Children.Add(b);
        DockPanel.SetDock(right, Dock.Right);
        row.Children.Add(right);
        if (left is FrameworkElement f) { f.VerticalAlignment = VerticalAlignment.Center; row.Children.Add(f); }
        return row;
    }

    /// <summary>Parts one under another; the one given as <paramref name="stretch"/> takes the free height.</summary>
    public static Grid Rows(UIElement? stretch, params UIElement[] parts)
    {
        var g = new Grid { Margin = new Thickness(18, 14, 18, 16) };
        for (int i = 0; i < parts.Length; i++)
        {
            g.RowDefinitions.Add(new RowDefinition { Height = ReferenceEquals(parts[i], stretch) ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
            Grid.SetRow(parts[i], i);
            g.Children.Add(parts[i]);
        }
        return g;
    }

    /// <summary>A screen reader says the title of the window for a list that has no title of its own.</summary>
    public static T NamedAsWindow<T>(T list) where T : FrameworkElement
    {
        list.SetBinding(AutomationProperties.NameProperty, new Binding("Title") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(Window), 1) });
        return list;
    }

    /// <summary>All words that are seen in it, for a screen reader.</summary>
    public static string TextIn(object? content) => content is TextBlock text ? text.Text
        : content is DependencyObject whole ? string.Join(", ", LogicalTreeHelper.GetChildren(whole).Cast<object>().Where(c => c is not Control).Select(TextIn).Where(t => t.Length > 0)) : "";

    /// <summary>A table; a width of 0 takes the rest of the place.</summary>
    public static DataGrid Table(params (string Title, string Property, double Width)[] columns)
    {
        var grid = NamedAsWindow(new DataGrid { IsReadOnly = true, Margin = new Thickness(0, 10, 0, 0), EnableRowVirtualization = true });
        var row = new MultiBinding { StringFormat = string.Join(", ", columns.Select((_, i) => $"{{{i}}}")) };
        foreach (var (_, property, _) in columns) row.Bindings.Add(new Binding(property) { Mode = BindingMode.OneWay });
        grid.RowStyle = new Style(typeof(DataGridRow), (Style)grid.FindResource(typeof(DataGridRow))) { Setters = { new Setter(AutomationProperties.NameProperty, row) } };
        VirtualizingPanel.SetVirtualizationMode(grid, VirtualizationMode.Recycling);
        foreach (var (title, property, width) in columns)
        {
            var column = new DataGridTextColumn { Header = title, Binding = new Binding(property), Width = width > 0 ? width : new DataGridLength(1, DataGridLengthUnitType.Star), IsReadOnly = true };
            column.ElementStyle = new Style(typeof(TextBlock), column.ElementStyle) { Setters = { new Setter(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis) } };
            grid.Columns.Add(column);
            if (property is not ("Size" or "SizeText" or "SizeDisplay" or "Packed")) continue;
            // Numbers are compared more easily when they end in one line
            column.ElementStyle = new Style(typeof(TextBlock), column.ElementStyle) { Setters = { new Setter(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Right) } };
            column.HeaderStyle = new Style(typeof(System.Windows.Controls.Primitives.DataGridColumnHeader), (Style)grid.FindResource(typeof(System.Windows.Controls.Primitives.DataGridColumnHeader))) { Setters = { new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Right) } };
        }
        return grid;
    }

    /// <summary>The icon of the file before the name in a column. The rows say the kind of the file in "FileKind".</summary>
    public static void AddIcons(DataGrid grid, int column = 0)
    {
        var plain = (DataGridTextColumn)grid.Columns[column];
        var icon = new FrameworkElementFactory(typeof(FileIcon));
        icon.SetBinding(FileIcon.KindProperty, new Binding("FileKind"));
        icon.SetBinding(FileIcon.IsChosenProperty, new Binding("IsSelected") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(DataGridRow), 1) });
        var name = new FrameworkElementFactory(typeof(TextBlock));
        name.SetBinding(TextBlock.TextProperty, plain.Binding);
        name.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis);
        name.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        var both = new FrameworkElementFactory(typeof(DockPanel));
        both.AppendChild(icon);
        both.AppendChild(name);
        grid.Columns[column] = new DataGridTemplateColumn { Header = plain.Header, Width = plain.Width, CellTemplate = new DataTemplate { VisualTree = both }, SortMemberPath = plain.SortMemberPath, ClipboardContentBinding = plain.Binding };
    }

    public static string? AskFolder(string selected)
    {
        using var dialog = new System.Windows.Forms.FolderBrowserDialog { SelectedPath = selected, ShowNewFolderButton = true };
        return dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK ? dialog.SelectedPath : null;
    }

    /// <summary>A column of check boxes that react to the first click.</summary>
    public static void AddCheckColumn(DataGrid grid, string property, Action? changed = null, string? isShown = null)
    {
        var box = new FrameworkElementFactory(typeof(CheckBox));
        box.SetBinding(System.Windows.Controls.Primitives.ToggleButton.IsCheckedProperty, new Binding(property) { Mode = BindingMode.TwoWay, UpdateSourceTrigger = UpdateSourceTrigger.PropertyChanged });
        box.SetBinding(AutomationProperties.NameProperty, new Binding("Name") { Mode = BindingMode.OneWay });
        box.SetValue(FrameworkElement.MarginProperty, new Thickness(2, 0, 0, 0));
        box.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left);
        if (isShown != null) box.SetBinding(UIElement.VisibilityProperty, new Binding(isShown) { Converter = new BooleanToVisibilityConverter() });
        if (changed != null) box.AddHandler(System.Windows.Controls.Primitives.ButtonBase.ClickEvent, new RoutedEventHandler((_, _) => changed()));
        grid.Columns.Insert(0, new DataGridTemplateColumn { Header = "", Width = 40, CellTemplate = new DataTemplate { VisualTree = box } });
    }

    public static Button Cancel(Window window)
    {
        var b = Button(window, T("Cancel"), window.Close);
        b.IsCancel = true;
        return b;
    }

    /// <summary>Works in the background. A window with a way to cancel comes only when it takes a moment.</summary>
    /// <returns>Null after "Cancel".</returns>
    public static async Task<T?> WaitAsync<T>(Window owner, string title, string note, Func<CancellationToken, T> work) where T : class
    {
        var stop = new CancellationTokenSource();
        var task = Task.Run(() => work(stop.Token));
        if (await Task.WhenAny(task, Task.Delay(400)) != task)
        {
            var win = Dialog(owner, title, 420);
            win.Content = Rows(null, Text(note), new System.Windows.Controls.ProgressBar { Height = 6, IsIndeterminate = true, Margin = new Thickness(0, 12, 0, 0) }, Bottom(null, Cancel(win)));
            _ = task.ContinueWith(_ => win.Close(), TaskScheduler.FromCurrentSynchronizationContext());
            win.ShowDialog();
            // A disk that does not answer is not waited for
            if (!task.IsCompleted) { stop.Cancel(); return null; }
        }
        return await task;
    }

    public static Button Close(Window window) => Button(window, T("Close"), window.Close);

    /// <summary>A part of a window with a border around it.</summary>
    public static Border Card(UIElement content)
    {
        var card = new Border { Child = content, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(10), Padding = new Thickness(8) };
        card.SetResourceReference(Border.BackgroundProperty, "BgPrimary");
        card.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        return card;
    }

    /// <summary>A field that says what belongs into it as long as it is empty.</summary>
    public static Grid Hinted(TextBox field, string hint)
    {
        System.Windows.Automation.AutomationProperties.SetName(field, hint);
        var note = Note(hint);
        (note.IsHitTestVisible, note.Margin, note.TextWrapping, note.TextTrimming) = (false, new Thickness(11, field.AcceptsReturn ? 8 : 0, 8, 0), TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        note.VerticalAlignment = field.AcceptsReturn ? VerticalAlignment.Top : VerticalAlignment.Center;
        void Show() => note.Visibility = field.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        field.TextChanged += (_, _) => Show();
        Show();
        var both = new Grid();
        both.Children.Add(field);
        both.Children.Add(note);
        return both;
    }

    /// <summary>The name gets shorter when there is no room, and the numbers stay right behind it.</summary>
    public static Grid NameAndNumbers(TextBlock name, params TextBlock[] numbers)
    {
        var line = new Grid();
        var room = new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) };
        line.ColumnDefinitions.Add(room);
        foreach (var t in numbers) line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.0001, GridUnitType.Star) });
        int column = 0;
        foreach (var t in new[] { name }.Concat(numbers))
        {
            (t.VerticalAlignment, t.TextWrapping, t.Margin) = (VerticalAlignment.Center, TextWrapping.NoWrap, new Thickness(column == 0 ? 0 : 12, 0, 0, 0));
            Grid.SetColumn(t, column++);
            line.Children.Add(t);
        }
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var measure = System.ComponentModel.DependencyPropertyDescriptor.FromProperty(TextBlock.TextProperty, typeof(TextBlock));
        void Fit(object? s, EventArgs e)
        {
            var free = new TextBlock { Text = name.Text, FontSize = name.FontSize, FontWeight = name.FontWeight, FontFamily = name.FontFamily };
            free.Measure(new System.Windows.Size(double.PositiveInfinity, 60));
            room.MaxWidth = free.DesiredSize.Width + 1;
        }
        measure.AddValueChanged(name, Fit);
        line.Unloaded += (_, _) => measure.RemoveValueChanged(name, Fit);
        return line;
    }

    /// <summary>A row on the left side of a window that opens one of its pages.</summary>
    public static Button NavigationRow(Window window, Action action)
    {
        var row = new Button { Style = (Style)window.FindResource("SidebarRow"), Padding = new Thickness(8, 6, 8, 7), HorizontalContentAlignment = HorizontalAlignment.Stretch };
        row.Click += (_, _) => action();
        return row;
    }

    public static void FillNavigation(Button row, string glyph, string title, string count, bool isChosen)
    {
        var line = new DockPanel();
        var icon = new TextBlock { Text = glyph, FontFamily = new System.Windows.Media.FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 14, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1, 10, 0) };
        var number = Text(count, "AccentAmber", 12.5, true);
        number.VerticalAlignment = VerticalAlignment.Center;
        DockPanel.SetDock(number, Dock.Right);
        var name = Text(title, size: 13, bold: isChosen);
        name.VerticalAlignment = VerticalAlignment.Center;
        name.TextWrapping = TextWrapping.NoWrap;
        icon.SetResourceReference(TextBlock.ForegroundProperty, isChosen ? "TextPrimary" : "TextSecondary");
        foreach (UIElement part in new UIElement[] { icon, number, name }) line.Children.Add(part);
        row.Content = line;
        System.Windows.Automation.AutomationProperties.SetName(row, count.Length > 0 ? $"{title}, {count}" : title);
        if (isChosen) row.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "SelectionIdleBg"); else row.Background = System.Windows.Media.Brushes.Transparent;
    }

    // ── Lists that draw their rows ──

    public static readonly IValueConverter Words = GitRow.Words.Instance;

    /// <summary>What the row under the mouse shows, or null.</summary>
    public static object? RowAt(System.Windows.Input.MouseEventArgs e)
    {
        for (var d = e.OriginalSource as DependencyObject; d != null; d = Above(d)) if (d is ListBoxItem item) return item.DataContext;
        return null;
    }

    public static DependencyObject? Above(DependencyObject part) => part is System.Windows.Media.Visual ? System.Windows.Media.VisualTreeHelper.GetParent(part) : null;

    /// <summary>Gives the keyboard to the chosen row, or to the first one.</summary>
    public static void FocusRow(System.Windows.Controls.ListBox list)
    {
        if (list.Items.Count == 0) { list.Focus(); return; }
        if (list.SelectedIndex < 0) list.SelectedIndex = 0;
        list.ScrollIntoView(list.SelectedItem);
        list.UpdateLayout();
        if (list.ItemContainerGenerator.ContainerFromIndex(list.SelectedIndex) is ListBoxItem item) item.Focus(); else list.Focus();
    }

    /// <summary>Draws the rows on the screen again, and tells screen readers their new words.</summary>
    public static void Redraw(DependencyObject parent)
    {
        if (parent is GitRow or GitLogRowView) { ((UIElement)parent).InvalidateVisual(); return; }
        if (parent is ListBoxItem item) item.GetBindingExpression(System.Windows.Automation.AutomationProperties.NameProperty)?.UpdateTarget();
        for (int i = 0; i < System.Windows.Media.VisualTreeHelper.GetChildrenCount(parent); i++) Redraw(System.Windows.Media.VisualTreeHelper.GetChild(parent, i));
    }

    /// <summary>The time in few signs: the hour of today and yesterday, the day of this year, or the whole date.</summary>
    public static string When(DateTime time)
    {
        string hour = time.ToString("HH:mm");
        if (time.Date == DateTime.Today) return T("today {0}", hour);
        if (time.Date == DateTime.Today.AddDays(-1)) return T("yesterday {0}", hour);
        return time.Year == DateTime.Today.Year ? $"{time.ToString(CurrentCode is "ja" or "zh-Hans" or "ko" ? "m" : "d MMM", Culture)} {hour}" : time.ToString("yyyy-MM-dd");
    }
}
