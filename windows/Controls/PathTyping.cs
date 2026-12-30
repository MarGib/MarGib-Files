using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using MarGibFiles.Comfort;
using static MarGibFiles.Services.LocalizationService;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>Tab completes a path in a field: as far as all folders agree, then one after another from a list below.</summary>
internal sealed class PathTyping
{
    private const int Shown = 9;

    private readonly TextBox _field;
    private readonly Popup _popup;
    private readonly ListBox _list;
    private readonly Func<string, string> _resolve;
    private readonly bool _takesAll;
    private List<string> _names = new();
    private string _above = "", _done = "";
    private int _reading;
    private bool _isFilling;

    /// <param name="resolve">The path of a disk that a typed text means.</param>
    /// <param name="takesAll">Everything typed here is a path, also a name without a disk.</param>
    public PathTyping(TextBox field, Func<string, string> resolve, bool takesAll = false)
    {
        (_field, _resolve, _takesAll) = (field, resolve, takesAll);
        _list = new ListBox { Focusable = false, MaxHeight = Shown * 27 + 10, MinWidth = 220, MaxWidth = 520 };
        _list.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "BgPopup");
        ScrollViewer.SetHorizontalScrollBarVisibility(_list, ScrollBarVisibility.Disabled);
        _popup = new Popup { PlacementTarget = field, Placement = PlacementMode.Bottom, VerticalOffset = 3, AllowsTransparency = true, Child = _list };
        // A click must not take the keyboard from the field
        _list.PreviewMouseDown += (_, e) =>
        {
            for (var d = e.OriginalSource as DependencyObject; d != null; d = Ui.Above(d))
                if (d is ListBoxItem item)
                {
                    e.Handled = true;
                    Take(_list.ItemContainerGenerator.IndexFromContainer(item));
                    Stop();
                    return;
                }
        };
        field.PreviewKeyDown += OnKey;
        field.TextChanged += (_, _) => { if (!_isFilling) Stop(); };
        field.LostKeyboardFocus += (_, _) => Stop();
    }

    /// <summary>The list of folders takes the arrows and Esc.</summary>
    public bool IsOpen => _popup.IsOpen;

    /// <summary>The text that is in the field from the start is not completed.</summary>
    public void Begin() => _done = _field.Text;

    private void Stop()
    {
        _reading++;
        _popup.IsOpen = false;
        _names = new();
    }

    private void Write(string text)
    {
        _isFilling = true;
        _field.Text = text;
        _field.CaretIndex = text.Length;
        _isFilling = false;
    }

    private void Take(int index)
    {
        if (index >= 0 && index < _names.Count) Write(_above + _names[index] + (_above.IndexOf('\\') < 0 && _above.IndexOf('/') >= 0 ? "/" : "\\"));
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        if ((Keyboard.Modifiers & ~ModifierKeys.Shift) != 0) return;
        if (e.Key == Key.Escape && _popup.IsOpen) { e.Handled = true; Stop(); _done = _field.Text; return; }
        int step = e.Key switch { Key.Down => 1, Key.Up => -1, Key.Tab => Keyboard.Modifiers == ModifierKeys.Shift ? -1 : 1, _ => 0 };
        if (step == 0) return;
        if (_popup.IsOpen && _names.Count > 0)
        {
            e.Handled = true;
            _list.SelectedIndex = _list.SelectedIndex < 0 ? step > 0 ? 0 : _names.Count - 1 : (_list.SelectedIndex + step + _names.Count) % _names.Count;
            _list.ScrollIntoView(_list.SelectedItem);
            Take(_list.SelectedIndex);
            return;
        }
        // From an empty or a finished field the key goes on, or the keyboard could never leave it
        string text = _field.Text;
        if (e.Key != Key.Tab || step < 0 || text.Length == 0 || text == _done || !(_takesAll || PathCompletion.IsPath(text))) return;
        e.Handled = true;
        _ = CompleteAsync(text);
    }

    private async Task CompleteAsync(string text)
    {
        int reading = ++_reading;
        int at = text.LastIndexOfAny(new[] { '\\', '/' }) + 1;
        string above = text.Substring(0, at), last = text.Substring(at), folder = _resolve(above);
        if (text == "~") { Write("~\\"); return; }
        var work = Task.Run(() =>
        {
            try { return PathCompletion.Complete(last, new DirectoryInfo(folder).EnumerateDirectories().Where(d => !d.Attributes.HasFlag(FileAttributes.System) || !d.Attributes.HasFlag(FileAttributes.Hidden)).Select(d => d.Name)); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or System.Security.SecurityException) { return (last, new List<string>()); }
        });
        if (await Task.WhenAny(work, Task.Delay(150)) != work && reading == _reading) Show(new List<string> { T("Reading…") });
        var (found, names) = await work;
        if (reading != _reading) return;
        _popup.IsOpen = false;
        if (names.Count == 0)
        {
            _done = text;
            if (_takesAll && last.Length == 0) _field.MoveFocus(new TraversalRequest(FocusNavigationDirection.Next));
            return;
        }
        _above = above;
        _names = names;
        if (names.Count == 1) { Take(0); _names = new(); return; }
        Write(above + found);
        Show(names);
    }

    private void Show(List<string> names)
    {
        _list.ItemsSource = names;
        _list.SelectedIndex = -1;
        if (_list.Items.Count > 0) _list.ScrollIntoView(_list.Items[0]);
        _popup.IsOpen = true;
    }
}
