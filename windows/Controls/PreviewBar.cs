using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>The bar below the preview: where the file stands, its name, what is known about it, and buttons.</summary>
internal sealed class PreviewBar : Border
{
    private readonly Window _window;
    private readonly TextBlock _count = Ui.Note(""), _facts = Ui.Note("");
    private readonly NameLine _name = new() { FontSize = 13 };
    private readonly UIElement _pencil;
    private readonly DockPanel _plain = new();
    private readonly DispatcherTimer _said = new() { Interval = TimeSpan.FromSeconds(6) };
    private string _line = "";

    public readonly Button Previous, Next, FileName, Undo, Trash, ToOther, Share, Reveal, Open, More;
    public readonly ToggleButton List;
    public readonly NameField Field;

    public PreviewBar(Window window)
    {
        _window = window;
        BorderThickness = new Thickness(0, 1, 0, 0);
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(BorderBrushProperty, "BorderSubtle");
        (Previous, Next) = (Sign("back"), Sign("forward"));
        (Trash, ToOther, Share, More) = (Sign("moveToTrash"), Sign("toPanel"), Sign("share"), Sign("more"));
        List = new ToggleButton { Style = (Style)window.FindResource("SignToggle"), MinWidth = 36, Height = 32 };
        Prepare(List, "list");
        Tell(Trash, $"{T("Move to Recycle Bin")} (Del)");
        Tell(List, T("List of files (L)"));
        Tell(Share, T("Share (S)"));
        Tell(More, T("More"));
        (Reveal, Open) = (Ui.Button(window, T("Show in Explorer"), () => { }), Ui.Button(window, T("Open"), () => { }));
        Undo = Ui.Quiet(window, T("Undo"), () => { });
        (Undo.Visibility, Undo.Padding) = (Visibility.Collapsed, new Thickness(8, 0, 8, 0)); // the bar keeps its height

        _pencil = Symbols.Of("pencil", List)!;
        ((FrameworkElement)_pencil).Margin = new Thickness(7, 0, 0, 0);
        ((FrameworkElement)_pencil).SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "TextSecondary");
        var title = new DockPanel();
        DockPanel.SetDock(_pencil, Dock.Right);
        title.Children.Add(_pencil);
        title.Children.Add(_name);
        FileName = new Button { Content = title, Style = (Style)window.FindResource("FlatButton"), HorizontalAlignment = System.Windows.HorizontalAlignment.Left, Padding = new Thickness(5, 1, 5, 2), Margin = new Thickness(-5, 0, 0, 0), ToolTip = T("Rename (F2)") };
        foreach (var text in new[] { _count, _facts }) (text.TextWrapping, text.VerticalAlignment) = (TextWrapping.NoWrap, VerticalAlignment.Center);
        _count.Margin = new Thickness(8, 0, 8, 0);
        _facts.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetLiveSetting(_facts, AutomationLiveSetting.Polite);
        var facts = new DockPanel();
        DockPanel.SetDock(Undo, Dock.Right);
        facts.Children.Add(Undo);
        facts.Children.Add(_facts);
        facts.HorizontalAlignment = System.Windows.HorizontalAlignment.Left;

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (UIElement b in new UIElement[] { Trash, ToOther, List, Share, Reveal, Open, More }) buttons.Children.Add(b);
        var way = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(-6, 0, 6, 0), Children = { Previous, _count, Next } };
        DockPanel.SetDock(buttons, Dock.Right);
        DockPanel.SetDock(way, Dock.Left);
        _plain.Children.Add(buttons);
        _plain.Children.Add(way);
        _plain.Children.Add(new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { FileName, facts } });
        Field = new NameField(window);
        Child = new Grid { Margin = new Thickness(14, 8, 14, 9), Children = { _plain, Field } };
        _said.Tick += (_, _) => Rest();
    }

    private Button Sign(string symbol)
    {
        var b = Ui.Button(_window, "", () => { });
        (b.MinWidth, b.Height, b.Padding, b.Margin) = (36, 32, new Thickness(0), new Thickness(6, 0, 0, 0));
        Prepare(b, symbol);
        return b;
    }

    private static void Prepare(ContentControl b, string symbol)
    {
        b.Content = Symbols.Of(symbol, b);
        b.VerticalAlignment = VerticalAlignment.Center;
    }

    /// <summary>What a button does, for the mouse and for a screen reader.</summary>
    public static void Tell(FrameworkElement button, string words)
    {
        button.ToolTip = words;
        AutomationProperties.SetName(button, words);
    }

    /// <summary>"Next photo" is another word in many languages for each kind.</summary>
    public static string TurnTitle(string kind, bool forward) => (kind, forward) switch
    {
        ("img", true) => T("Next photo (N)"), ("img", false) => T("Previous photo (B)"),
        ("video", true) => T("Next video (N)"), ("video", false) => T("Previous video (B)"),
        ("audio", true) => T("Next track (N)"), ("audio", false) => T("Previous track (B)"),
        ("book", true) => T("Next book (N)"), ("book", false) => T("Previous book (B)"),
        (_, true) => T("Next file (N)"), _ => T("Previous file (B)")
    };

    private static Visibility If(bool on) => on ? Visibility.Visible : Visibility.Collapsed;

    /// <param name="isMedia">It has a name and symbols; the other files have one line and words.</param>
    /// <param name="canChange">A file of this computer.</param>
    /// <param name="isNarrow">Some buttons are only in the menu then.</param>
    public void ShowKind(bool isMedia, bool canChange, bool isNarrow)
    {
        FileName.Visibility = More.Visibility = If(isMedia);
        FileName.IsHitTestVisible = FileName.IsTabStop = canChange;
        _pencil.Visibility = If(canChange);
        Trash.Visibility = ToOther.Visibility = If(isMedia && canChange);
        Share.Visibility = If(!isNarrow || !isMedia);
        Reveal.Visibility = If(!isMedia);
        Field.IsNarrow = isNarrow;
    }

    public void ShowName(string name)
    {
        _name.Show(name);
        AutomationProperties.SetName(FileName, name);
    }

    /// <param name="at">Counted from one.</param>
    /// <param name="hasButtons">The player has none of its own.</param>
    public void ShowPlace(string kind, int at, int of, bool hasButtons)
    {
        bool isShown = kind.Length > 0 && of > 1;
        _count.Visibility = If(isShown);
        _count.Text = T("{0} of {1}", at, of);
        Previous.Visibility = Next.Visibility = If(isShown && hasButtons);
        (Previous.IsEnabled, Next.IsEnabled) = (at > 1, at < of);
        Tell(Previous, TurnTitle(kind, false));
        Tell(Next, TurnTitle(kind, true));
    }

    /// <summary>A message is on the bar, or it has just gone.</summary>
    public bool IsTelling => _said.IsEnabled;
    public event Action? Told;

    /// <summary>The line with sizes. A message in its place goes first.</summary>
    public string Line
    {
        set
        {
            _line = value;
            if (!_said.IsEnabled) _facts.Text = value;
        }
    }

    /// <summary>Not over the picture, because the player of films from phones covers everything that lies on it.</summary>
    public void Say(string text, bool canUndo = false)
    {
        _said.Stop();
        _facts.Text = text;
        _facts.SetResourceReference(TextBlock.ForegroundProperty, "TextPrimary");
        Undo.Visibility = If(canUndo);
        UIElementAutomationPeer.CreatePeerForElement(_facts)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        _said.Start();
        Told?.Invoke();
    }

    private void Rest()
    {
        _said.Stop();
        Undo.Visibility = Visibility.Collapsed;
        _facts.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondary");
        _facts.Text = _line;
        Told?.Invoke();
    }

    public void OpenField(string name, string count, bool hasNext)
    {
        _plain.Visibility = Visibility.Collapsed;
        Field.Open(name, count, hasNext);
    }

    public void CloseField()
    {
        Field.Close();
        _plain.Visibility = Visibility.Visible;
    }
}
