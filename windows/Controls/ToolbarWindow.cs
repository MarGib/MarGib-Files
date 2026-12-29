using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using static MarGibFiles.Services.LocalizationService;
using CheckBox = System.Windows.Controls.CheckBox;
using Path = System.Windows.Shapes.Path;

namespace MarGibFiles.Controls;

/// <summary>A list with a check box for each button of the toolbar. A row is dragged to its place, and every change is seen at once.</summary>
internal sealed class ToolbarWindow
{
    private const double RowHeight = 30;
    private readonly StackPanel _list = new() { Background = System.Windows.Media.Brushes.Transparent };
    private readonly Action<List<string>, List<string>> _apply;
    private double _from = double.NaN;
    private int _held;

    /// <param name="read">The buttons in their order.</param>
    /// <param name="apply">Takes the order and the buttons that are not shown; an empty order is the one at first.</param>
    public ToolbarWindow(Window owner, Func<IEnumerable<(string Id, string Title, Path Icon, bool IsShown)>> read, Action<List<string>, List<string>> apply)
    {
        _apply = apply;
        var win = Ui.Dialog(owner, T("Customize Toolbar…").TrimEnd('…'), 400);
        var scroll = new ScrollViewer { Content = _list, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        var note = Ui.Note(T("Drag a button to its place, or press Ctrl+↑ and Ctrl+↓."));
        note.Margin = new Thickness(0, 10, 0, 0);
        win.Content = Ui.Rows(scroll, scroll, note, Ui.Bottom(null, Ui.Button(win, T("Restore Defaults"), () => { _apply(new(), new()); Fill(read()); }), Ui.Close(win)));

        // The check box has the mouse until the row is really dragged; from then on it is no click
        _list.PreviewMouseLeftButtonDown += (_, e) => { _from = e.GetPosition(_list).Y; _held = At(_from); };
        _list.PreviewMouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed) { _from = double.NaN; return; }
            double y = e.GetPosition(_list).Y;
            if (double.IsNaN(_from) || !_list.IsMouseCaptured && Math.Abs(y - _from) <= 6) return;
            if (!_list.IsMouseCaptured) Mouse.Capture(_list);
            Move(_held, At(y));
        };
        _list.PreviewMouseLeftButtonUp += (_, _) => { _from = double.NaN; if (_list.IsMouseCaptured) _list.ReleaseMouseCapture(); };
        _list.PreviewKeyDown += (_, e) =>
        {
            if (Keyboard.Modifiers != ModifierKeys.Control || e.Key is not (Key.Up or Key.Down) || Keyboard.FocusedElement is not CheckBox box) return;
            e.Handled = true;
            _held = Boxes.IndexOf(box);
            Move(_held, Math.Max(0, Math.Min(_list.Children.Count - 1, _held + (e.Key == Key.Up ? -1 : 1))));
            box.Focus();
            box.BringIntoView();
        };
        Fill(read());
        win.Loaded += (_, _) => Boxes[0].Focus();
        win.ShowDialog();
    }

    private List<CheckBox> Boxes => _list.Children.OfType<Border>().Select(r => (CheckBox)((DockPanel)r.Child).Children[1]).ToList();

    private int At(double y) => Math.Max(0, Math.Min(_list.Children.Count - 1, (int)(y / RowHeight)));

    private void Move(int from, int to)
    {
        if (from == to) return;
        var row = _list.Children[from];
        _list.Children.RemoveAt(from);
        _list.Children.Insert(to, row);
        _held = to;
        Tell();
    }

    private void Tell() => _apply(Boxes.Select(b => (string)b.Tag).ToList(), Boxes.Where(b => b.IsChecked != true).Select(b => (string)b.Tag).ToList());

    private void Fill(IEnumerable<(string Id, string Title, Path Icon, bool IsShown)> buttons)
    {
        _list.Children.Clear();
        foreach (var (id, title, icon, isShown) in buttons)
        {
            var name = Ui.Text(title);
            name.Margin = new Thickness(10, 0, 0, 0);
            var inside = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            inside.Children.Add(new Path { Data = icon.Data, Stroke = icon.Stroke, Fill = icon.Fill, StrokeThickness = icon.StrokeThickness, StrokeLineJoin = PenLineJoin.Round, Width = 17, Height = 16, Stretch = Stretch.Uniform });
            inside.Children.Add(name);
            var box = new CheckBox { Content = inside, IsChecked = isShown, Tag = id, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetName(box, title);
            box.Checked += (_, _) => Tell();
            box.Unchecked += (_, _) => Tell();
            var handle = Ui.Text("⠿", "TextMuted", 14);
            handle.VerticalAlignment = VerticalAlignment.Center;
            handle.Margin = new Thickness(0, 0, 10, 0);
            var line = new DockPanel();
            line.Children.Add(handle);
            line.Children.Add(box);
            var row = new Border { Child = line, Height = RowHeight, CornerRadius = new CornerRadius(6), Padding = new Thickness(8, 0, 8, 0), Background = System.Windows.Media.Brushes.Transparent };
            row.MouseEnter += (_, _) => row.SetResourceReference(Border.BackgroundProperty, "BgSurfaceHover");
            row.MouseLeave += (_, _) => row.Background = System.Windows.Media.Brushes.Transparent;
            _list.Children.Add(row);
        }
    }
}
