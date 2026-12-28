using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
using FontFamily = System.Windows.Media.FontFamily;
using ListBox = System.Windows.Controls.ListBox;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>A changed file that can be chosen for the next commit.</summary>
internal sealed class GitChoice
{
    public GitChange Change = new();
    public bool IsChosen;
    public GitDoubt? Doubt;

    /// <summary>Why it is not chosen from the start, or what happens to it.</summary>
    public string Note => Doubt switch
    {
        GitDoubt.Secret => T("may hold a password|Git"), GitDoubt.Large => T("large file|Git"), GitDoubt.Folder => T("a repository of its own|Git"),
        _ => Change.IsPartlyPrepared ? T("prepared in part, goes in whole|Git") : ""
    };
}

/// <summary>One row in the lists of the Git window: a changed file, a commit or a branch. Drawn in one pass, so long lists stay quick.</summary>
internal sealed class GitRow : FrameworkElement
{
    private const double FontSize = 12.5, Small = 11.5, Box = 15;
    private static TextPainter? _regular, _semibold;
    private static readonly Geometry Check = Geometry.Parse("M3.6,7.8 L6.4,10.6 L11.6,4.6");

    public static readonly DependencyProperty IsSelectedProperty = DependencyProperty.Register("IsSelected", typeof(bool), typeof(GitRow), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    public GitRow()
    {
        DataContextChanged += (_, _) => { InvalidateMeasure(); InvalidateVisual(); };
        SetBinding(IsSelectedProperty, new Binding("IsSelected") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) });
    }

    /// <summary>A box of a file was clicked.</summary>
    public static readonly RoutedEvent ToggledEvent = EventManager.RegisterRoutedEvent("Toggled", RoutingStrategy.Bubble, typeof(RoutedEventHandler), typeof(GitRow));

    /// <summary>A list of such rows. Only those on the screen are made.</summary>
    public static ListBox List(string name)
    {
        var list = new ListBox { SelectionMode = System.Windows.Controls.SelectionMode.Single, BorderBrush = System.Windows.Media.Brushes.Transparent, Background = System.Windows.Media.Brushes.Transparent, ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(GitRow)) } };
        VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(list, name);
        var style = new Style(typeof(ListBoxItem), (Style)System.Windows.Application.Current.FindResource(typeof(ListBoxItem)));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.HorizontalContentAlignmentProperty, System.Windows.HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding { Converter = Words.Instance }));
        list.ItemContainerStyle = style;
        return list;
    }

    /// <summary>What a screen reader says about a row.</summary>
    private sealed class Words : IValueConverter
    {
        public static readonly Words Instance = new();
        public object Convert(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => value switch
        {
            GitChoice c => $"{c.Change.Path}, {GitService.WordFor(c.Change.Sign)}, {(c.IsChosen ? T("chosen|Git") : T("not chosen|Git"))}{(c.Note.Length > 0 ? ", " + c.Note : "")}",
            GitChange c => $"{c.Path}, {GitService.WordFor(c.Sign)}",
            GitCommit c => $"{c.Subject}, {c.Author}, {c.Date:g}",
            GitBranch b => (b.Remote == null ? b.Name : $"{b.Remote}/{b.Name}") + (b.IsCurrent ? ", " + T("current|branch") : ""),
            _ => ""
        };
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    protected override Size MeasureOverride(Size available) => new(double.IsInfinity(available.Width) ? 200 : available.Width, DataContext is GitCommit or GitBranch ? 34 : 20);

    private Brush Color(string key) => (Brush)FindResource((bool)GetValue(IsSelectedProperty) ? "ButtonText" : key);

    protected override void OnRender(DrawingContext dc)
    {
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip, width = ActualWidth, middle = ActualHeight / 2;
        var family = new FontFamily("Segoe UI");
        _regular ??= new TextPainter(family, FontWeights.Normal);
        _semibold ??= new TextPainter(family, FontWeights.SemiBold);
        dc.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(0, 0, width, ActualHeight));
        switch (DataContext)
        {
            case GitChoice choice:
                DrawBox(dc, choice.IsChosen, middle);
                DrawFile(dc, choice.Change, Box + 10, width, middle, dip, choice.Note);
                break;
            case GitChange change: DrawFile(dc, change, 0, width, middle, dip, ""); break;
            case GitCommit commit:
                _regular.Draw(dc, commit.Subject.Length > 0 ? commit.Subject : "—", 0, 9, width, FontSize, Color("TextPrimary"), dip);
                _regular.Draw(dc, $"{commit.Author}   •   {commit.Date:yyyy-MM-dd HH:mm}   •   {commit.Id.Substring(0, Math.Min(7, commit.Id.Length))}", 0, 26, width, Small, Color("TextSecondary"), dip);
                break;
            case GitBranch branch:
                if (branch.IsCurrent) dc.DrawEllipse(Color("AccentGreen"), null, new Point(5, 9), 4, 4);
                (branch.IsCurrent ? _semibold : _regular).Draw(dc, branch.Name, 18, 9, width - 18, FontSize, Color("TextPrimary"), dip);
                string about = branch.Remote != null ? T("only on the server ({0})|Git", branch.Remote) : branch.IsGone ? T("no longer on the server|Git") : branch.Upstream ?? T("only on this computer|Git");
                if (branch.Time > 0) about += $"   •   {DateTimeOffset.FromUnixTimeSeconds(branch.Time).LocalDateTime:yyyy-MM-dd HH:mm}";
                _regular.Draw(dc, about, 18, 26, width - 18, Small, Color("TextSecondary"), dip);
                break;
        }
    }

    private void DrawBox(DrawingContext dc, bool isOn, double middle)
    {
        bool isSelected = (bool)GetValue(IsSelectedProperty);
        var box = new Rect(0.5, Math.Round(middle - Box / 2) + 0.5, Box - 1, Box - 1);
        var line = (Brush)FindResource(isSelected ? "ButtonText" : isOn ? "ButtonBg" : "BorderControl");
        dc.DrawRoundedRectangle(isOn && !isSelected ? line : null, new Pen(line, 1.2), box, 4, 4);
        if (!isOn) return;
        dc.PushTransform(new TranslateTransform(0, box.Y - 0.5));
        dc.DrawGeometry(null, new Pen((Brush)FindResource("ButtonText"), 1.6) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round }, Check);
        dc.Pop();
    }

    private void DrawFile(DrawingContext dc, GitChange change, double x, double width, double middle, double dip, string note)
    {
        _semibold!.Draw(dc, change.Letter, x, middle, 16, FontSize, Color(GitService.ColorOf(change.Sign)), dip);
        x += 20;
        int slash = change.Path.LastIndexOf('/');
        string name = change.Path.Substring(slash + 1), folder = slash < 0 ? "" : change.Path.Substring(0, slash);
        if (change.From != null) folder = "← " + change.From;
        if (note.Length > 0)
        {
            double wide = Math.Min(_regular!.Measure(note, Small, dip), Math.Max(0, width - x) * 0.55);
            _regular.Draw(dc, note, width - wide, middle, wide + 1, Small, Color("AccentAmber"), dip);
            width -= wide + 10;
        }
        double nameWidth = Math.Min(_regular!.Measure(name, FontSize, dip), Math.Max(0, width - x));
        _regular.Draw(dc, name, x, middle, nameWidth + 1, FontSize, Color("TextPrimary"), dip);
        x += nameWidth + 10;
        if (folder.Length > 0 && width - x > 24) _regular.Draw(dc, folder, x, middle, width - x, Small, Color("TextSecondary"), dip);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        if (DataContext is not GitChoice choice || e.GetPosition(this).X > Box + 6) return;
        choice.IsChosen = !choice.IsChosen;
        InvalidateVisual();
        RaiseEvent(new RoutedEventArgs(ToggledEvent, this));
        e.Handled = true;
    }
}
