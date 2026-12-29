using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>The field for a new name, in the place of the name below the preview.</summary>
internal sealed class NameField : StackPanel
{
    private readonly Window _window;
    private readonly TextBox _name = new() { FontSize = 13, MinWidth = 120 };
    private readonly TextBlock _count = Ui.Note(""), _ending = Ui.Note(""), _problem = Ui.Text("", "AccentRed");
    private readonly Button _next, _free;
    private readonly List<TextBlock> _keys = new();
    private readonly CheckBox _together = new() { IsChecked = true, Margin = new Thickness(0, 7, 0, 0) };
    private readonly WrapPanel _ideas = new() { Margin = new Thickness(0, 7, 0, 0) };
    private readonly StackPanel _why;
    private string _offer = "";
    private List<string> _companions = new();

    /// <summary>Saves the name: null stays at this file, otherwise the next (true) or the previous one gets a name too.</summary>
    public event Action<bool?>? Saved;
    public event Action? Canceled;

    public NameField(Window window)
    {
        _window = window;
        Visibility = Visibility.Collapsed;
        AutomationProperties.SetName(_name, T("New name"));
        var save = Key(T("Save"), "Enter", () => Saved?.Invoke(null), true);
        _next = Key(T("Save and Next"), "Tab", () => Saved?.Invoke(true));
        var cancel = Key(T("Cancel"), "Esc", () => Canceled?.Invoke());
        var line = new DockPanel();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Children = { save, _next, cancel } };
        DockPanel.SetDock(buttons, Dock.Right);
        DockPanel.SetDock(_count, Dock.Left);
        DockPanel.SetDock(_ending, Dock.Right);
        (_count.Margin, _count.VerticalAlignment) = (new Thickness(0, 0, 10, 0), VerticalAlignment.Center);
        (_ending.Margin, _ending.VerticalAlignment) = (new Thickness(6, 0, 4, 0), VerticalAlignment.Center);
        foreach (UIElement part in new UIElement[] { _count, buttons, _ending, _name }) line.Children.Add(part);
        _free = Ui.Button(window, "", () => { _name.Text = _offer; Saved?.Invoke(null); });
        _problem.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(_problem, AutomationLiveSetting.Assertive);
        _why = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 7, 0, 0), Children = { _problem, _free } };
        foreach (UIElement part in new UIElement[] { line, _why, _together, _ideas }) Children.Add(part);
    }

    private Button Key(string title, string key, Action action, bool main = false)
    {
        var hint = new TextBlock { Text = key, FontSize = 11, Opacity = 0.7, Margin = new Thickness(7, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        _keys.Add(hint);
        var b = Ui.Button(_window, title, action, main);
        AutomationProperties.SetName(b, title);
        b.Content = new StackPanel { Orientation = Orientation.Horizontal, Children = { new TextBlock { Text = title }, hint } };
        (b.IsDefault, b.Focusable, b.MinWidth, b.Padding) = (false, false, 0, new Thickness(12, 5, 12, 6));
        return b;
    }

    public bool IsOpen => Visibility == Visibility.Visible;

    /// <summary>The name as it was, without its ending.</summary>
    public string Old { get; private set; } = "";
    public string Ending => _ending.Text;

    /// <summary>What was typed, without the ending that stands beside it.</summary>
    public string Stem => Naming.Clean(_name.Text, Ending);
    public IReadOnlyCollection<string> Companions => _together.IsChecked == true ? _companions : new List<string>();

    public void Open(string name, string count, bool hasNext)
    {
        (Old, _ending.Text, _count.Text) = (Path.GetFileNameWithoutExtension(name), Path.GetExtension(name), count);
        _count.Visibility = count.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _next.Visibility = hasNext ? Visibility.Visible : Visibility.Collapsed;
        ShowCompanions(new());
        ShowIdeas(new());
        ShowProblem("");
        Visibility = Visibility.Visible;
        _name.Text = Old;
        _name.SelectAll();
        Dispatcher.BeginInvoke(new Action(() => { if (IsOpen) _name.Focus(); }), System.Windows.Threading.DispatcherPriority.Input);
    }

    public void Close() => Visibility = Visibility.Collapsed;

    public void ShowCompanions(List<string> files)
    {
        _companions = files;
        _together.IsChecked = true;
        _together.Visibility = files.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _together.Content = new TextBlock { Text = T("Also rename: {0}", string.Join(", ", files.Select(Path.GetFileName))), TextTrimming = TextTrimming.CharacterEllipsis };
    }

    public void ShowIdeas(List<string> ideas)
    {
        _ideas.Children.Clear();
        _ideas.Visibility = ideas.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        var title = Ui.Note(T("Ideas:"));
        title.VerticalAlignment = VerticalAlignment.Center;
        _ideas.Children.Add(title);
        foreach (string idea in ideas)
        {
            var b = Ui.Button(_window, "", () =>
            {
                _name.Text = idea;
                _name.CaretIndex = idea.Length;
                _name.Focus();
            });
            b.Content = new TextBlock { Text = idea, MaxWidth = 320, TextTrimming = TextTrimming.CharacterEllipsis };
            AutomationProperties.SetName(b, idea);
            (b.MinWidth, b.Padding) = (0, new Thickness(10, 3, 10, 4));
            _ideas.Children.Add(b);
        }
    }

    /// <param name="offer">A free name instead of a taken one.</param>
    public void ShowProblem(string why, string offer = "")
    {
        (_problem.Text, _offer) = (why, offer);
        _why.Visibility = why.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _free.Visibility = offer.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _free.Content = new TextBlock { Text = T("Use: {0}", offer) }; // no letter of a name is a key
        if (why.Length > 0) _name.Focus();
    }

    /// <summary>In a narrow window the names of the keys go first.</summary>
    public bool IsNarrow { set => _keys.ForEach(k => k.Visibility = value ? Visibility.Collapsed : Visibility.Visible); }

    /// <summary>Every other key writes.</summary>
    public void OnKey(KeyEventArgs e)
    {
        bool isTyping = _name.IsKeyboardFocused, shift = Keyboard.Modifiers == ModifierKeys.Shift;
        if (e.Key == System.Windows.Input.Key.Escape) Canceled?.Invoke();
        else if (e.Key == System.Windows.Input.Key.Tab && isTyping && (shift || Keyboard.Modifiers == ModifierKeys.None)) Saved?.Invoke(!shift);
        else if (e.Key == System.Windows.Input.Key.Enter && isTyping) Saved?.Invoke(null);
        else if (e.Key == System.Windows.Input.Key.Down && isTyping && _ideas.Children.Count > 1) _ideas.Children[1].Focus();
        else return;
        e.Handled = true;
    }
}
