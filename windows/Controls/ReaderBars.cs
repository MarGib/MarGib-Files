using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>A bar above or below the pages.</summary>
internal abstract class ReaderBar : Border
{
    protected readonly Window Window;
    protected readonly DockPanel Line = new();

    protected ReaderBar(Window window, Thickness edge)
    {
        (Window, Child, BorderThickness, Padding) = (window, Line, edge, new Thickness(10, 5, 10, 5));
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(BorderBrushProperty, "BorderSubtle");
    }

    protected Button Sign(string symbol, string tip)
    {
        var button = new Button { Style = (Style)Window.FindResource("BarButton"), Margin = new Thickness(2, 0, 2, 0), Focusable = false };
        button.Content = symbol.Length > 0 ? Shape(symbol, button) : null;
        PreviewBar.Tell(button, tip);
        return button;
    }

    protected static FrameworkElement Shape(string symbol, System.Windows.Controls.Control owner)
    {
        var shape = (System.Windows.Shapes.Path)Symbols.Of(symbol, owner)!;
        // Each in its own square, so that a narrow bookmark is not as wide as a magnifying glass
        (shape.Width, shape.Height, shape.Stretch, shape.StrokeThickness) = (24, 24, Stretch.None, 1.9);
        return new Viewbox { Child = shape, Width = 18, Height = 18 };
    }

    protected static TextBlock Words(double size = 12.5, string color = "TextSecondary")
    {
        var text = Ui.Text("", color, size);
        (text.TextWrapping, text.TextTrimming, text.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
        return text;
    }

    protected void Add(UIElement part, Dock side)
    {
        DockPanel.SetDock(part, side);
        Line.Children.Add(part);
    }

    public static void Mark(FrameworkElement button, bool on) => button.Tag = on ? "on" : null;
}

/// <summary>What the book is, how it is shown, and what opens above the pages.</summary>
internal sealed class ReaderHead : ReaderBar
{
    private readonly TextBlock _name = Words(13, "TextPrimary"), _about = Words();
    private readonly TextBlock[] _views = { Words(), Words() };
    private readonly System.Windows.Shapes.Path _mark;
    private readonly System.Windows.Shapes.Ellipse _color = new() { Width = 18, Height = 18, StrokeThickness = 1 };

    public readonly Button Back, Contents, Search, Look, Color, Rotate, Bookmark, List, More;
    public readonly System.Windows.Controls.Panel Views;

    public ReaderHead(Window window, Action<bool> chooseView, bool isOpenBook) : base(window, new Thickness(0, 0, 0, 1))
    {
        Back = Ui.Quiet(window, T("Back"), () => { });
        (Back.Visibility, Back.Focusable) = (Visibility.Collapsed, false);
        PreviewBar.Tell(Back, T("Back to where the link was (Alt+←)"));
        Views = Ui.Segments(window, T("Layout"), new[] { (false, T("Pages|book")), (true, T("Book|view")) }, isOpenBook, chooseView);
        (Views.VerticalAlignment, Views.Margin) = (VerticalAlignment.Center, new Thickness(8, 0, 8, 0));
        for (int n = 0; n < 2; n++)
        {
            var view = (ToggleButton)Views.Children[n];
            _views[n].Text = (string)view.Content;
            _views[n].SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { Source = view });
            _views[n].Margin = new Thickness(7, 0, 2, 0);
            view.Content = new StackPanel { Orientation = Orientation.Horizontal, Children = { Shape(n == 0 ? "viewPages" : "viewBook", view), _views[n] } };
            view.Focusable = false;
            view.ToolTip = n == 0 ? T("Pages one under another (K)") : T("An open book with pages that turn (K)");
            AutomationProperties.SetName(view, _views[n].Text);
        }
        (Contents, Search) = (Sign("contents", T("Contents and bookmarks (T)")), Sign("find", T("Find (Ctrl+F)")));
        (Look, Rotate) = (Sign("", T("Look of the page (A)")), Sign("turnRight", T("Rotate (R, Shift+R)")));
        Look.Content = new TextBlock { Text = "Aa", FontFamily = new System.Windows.Media.FontFamily(Books.PageLook.Fonts[0]), FontSize = 16, FontWeight = FontWeights.Bold, Margin = new Thickness(5, -2, 5, 0) };
        Color = Sign("", T("Color of the page (C)"));
        _color.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "BorderControl");
        Color.Content = _color;
        (Bookmark, List, More) = (Sign("bookmark", T("Bookmark (D)")), Sign("sideList", T("List of files (L)")), Sign("more", T("More")));
        _mark = (System.Windows.Shapes.Path)((Viewbox)Bookmark.Content).Child;
        foreach (var button in new[] { More, List, Bookmark, Rotate, Color, Look, Search, Contents }) Add(button, Dock.Right);
        Add(Views, Dock.Right);
        Add(Back, Dock.Right);
        _name.FontWeight = FontWeights.SemiBold;
        _about.Margin = new Thickness(8, 1, 8, 0);
        Add(_name, Dock.Left);
        Line.Children.Add(_about);
        SizeChanged += (_, _) =>
        {
            bool isNarrow = ActualWidth < 660;
            foreach (var view in _views) view.Visibility = isNarrow ? Visibility.Collapsed : Visibility.Visible;
            _name.MaxWidth = Math.Max(60, ActualWidth - (isNarrow ? 390 : 560));
        };
    }

    public void ShowName(string file) => _name.ToolTip = _name.Text = file;
    public void ShowAbout(string names) => _about.ToolTip = (_about.Text = names).Length > 0 ? names : null;

    /// <summary>Half of the circle is the page, the other half its letters.</summary>
    public void ShowPaper(Books.Paper paper) => _color.Fill = Symbols.Stripes(paper.Back.Color.ToString(), paper.Text.Color.ToString());

    public void ShowMark(bool on)
    {
        Mark(Bookmark, on);
        if (on) _mark.SetBinding(System.Windows.Shapes.Shape.FillProperty, new System.Windows.Data.Binding("Foreground") { Source = Bookmark }); else _mark.Fill = null;
    }
}

/// <summary>Where the reader is, and how large the pages are.</summary>
internal sealed class ReaderFoot : ReaderBar
{
    private readonly StackPanel _zooms = new() { Orientation = Orientation.Horizontal };
    private bool _isShowing;

    public readonly Button Previous, Next, Smaller, Zoom, Larger, FitWidth, FitPage;
    public readonly TextBox Number = Ui.Input(width: 54);
    public readonly TextBlock Of = Words();

    /// <summary>How much is left of the chapter, or a message.</summary>
    public readonly TextBlock Note = Words();

    /// <summary>Where the reader is in the book.</summary>
    public readonly Slider Slider = new() { Focusable = false, IsMoveToPointEnabled = true, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 2, 0) };
    public event Action<int>? Slid;

    public ReaderFoot(Window window) : base(window, new Thickness(0, 1, 0, 0))
    {
        (Previous, Next) = (Sign("back", T("Previous page (←)")), Sign("forward", T("Next page (→)")));
        (Smaller, Larger) = (Sign("minus", T("Smaller (Ctrl+−)")), Sign("plus", T("Larger (Ctrl++)")));
        (FitWidth, FitPage) = (Sign("fitWidth", T("Width of the window (W)")), Sign("fitPage", T("Whole page (P)")));
        Zoom = new Button { Style = (Style)window.FindResource("ActionButton"), MinWidth = 58, Height = 28, Margin = new Thickness(2, 0, 2, 0), FontSize = 12.5, FontWeight = FontWeights.Normal, VerticalAlignment = VerticalAlignment.Center, Focusable = false };
        Zoom.ToolTip = T("Size of the page");
        (Number.TextAlignment, Number.VerticalAlignment, Number.Margin, Number.MaxLength) = (TextAlignment.Center, VerticalAlignment.Center, new Thickness(2, 0, 6, 0), 6);
        PreviewBar.Tell(Number, T("Page number (Ctrl+G)"));
        AutomationProperties.SetName(Slider, T("Place in the book"));
        AutomationProperties.SetLiveSetting(Note, AutomationLiveSetting.Polite);
        Slider.ValueChanged += (_, _) => { if (!_isShowing) Slid?.Invoke((int)Math.Round(Slider.Value)); };
        foreach (var part in new UIElement[] { Previous, Number, Of, Next }) Add(part, Dock.Left);
        foreach (var part in new UIElement[] { Smaller, Zoom, Larger, FitWidth, FitPage }) _zooms.Children.Add(part);
        Add(_zooms, Dock.Right);
        Note.Margin = new Thickness(10, 0, 8, 0);
        Add(Note, Dock.Left);
        Line.Children.Add(Slider);
    }

    public void ShowView(bool isOpenBook)
    {
        (Slider.Visibility, _zooms.Visibility) = isOpenBook ? (Visibility.Visible, Visibility.Collapsed) : (Visibility.Hidden, Visibility.Visible);
        // The slider takes the room that is left, and so does a message when there is none
        Note.MaxWidth = isOpenBook ? 420 : double.PositiveInfinity;
    }

    public void ShowZoom(double scale)
    {
        Zoom.Content = $"{Math.Round(scale * 100)}%";
        AutomationProperties.SetName(Zoom, $"{T("Size of the page")}: {Zoom.Content}");
    }

    public void ShowSlider(int page, int last)
    {
        _isShowing = true;
        (Slider.Maximum, Slider.Value) = (Math.Max(1, last), page);
        _isShowing = false;
    }
}
