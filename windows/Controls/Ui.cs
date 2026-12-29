using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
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
        System.Windows.Automation.AutomationProperties.SetName(field, label.TrimEnd(':', ' '));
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

    /// <summary>A table; a width of 0 takes the rest of the place.</summary>
    public static DataGrid Table(params (string Title, string Property, double Width)[] columns)
    {
        var grid = new DataGrid { IsReadOnly = true, Margin = new Thickness(0, 10, 0, 0), EnableRowVirtualization = true };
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
}
