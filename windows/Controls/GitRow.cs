using System;
using System.Collections.Generic;
using System.Linq;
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

/// <summary>One row in the lists of the Git window: a changed file, a branch or a tag. Drawn in one pass, so long lists stay quick.</summary>
internal sealed class GitRow : FrameworkElement
{
    private const double FontSize = 12.5, Small = 11.5, Box = 15;
    private static TextPainter? _regular, _semibold;
    private static readonly Geometry Check = Geometry.Parse("M3.6,7.8 L6.4,10.6 L11.6,4.6");

    public static readonly DependencyProperty IsSelectedProperty = DependencyProperty.Register("IsSelected", typeof(bool), typeof(GitRow), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    public GitRow()
    {
        DataContextChanged += (_, _) =>
        {
            InvalidateMeasure();
            InvalidateVisual();
            ToolTip = DataContext is GitReferenceRow { Reference: var b } ? string.Join("\n", new[] { b.Shown, b.Person.ToString(), b.Subject }.Where(t => t.Length > 0)) : null;
        };
        SetBinding(IsSelectedProperty, new Binding("IsSelected") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) });
    }

    /// <summary>A box of a file was clicked.</summary>
    public static readonly RoutedEvent ToggledEvent = EventManager.RegisterRoutedEvent("Toggled", RoutingStrategy.Bubble, typeof(RoutedEventHandler), typeof(GitRow));

    /// <summary>A list of such rows. Only those on the screen are made.</summary>
    public static ListBox List(string name, bool small = false)
    {
        var list = new ListBox { SelectionMode = System.Windows.Controls.SelectionMode.Single, BorderBrush = System.Windows.Media.Brushes.Transparent, Background = System.Windows.Media.Brushes.Transparent, ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(GitRow)) } };
        VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(list, name);
        var style = new Style(typeof(ListBoxItem), (Style)System.Windows.Application.Current.FindResource(typeof(ListBoxItem)));
        style.Setters.Add(new Setter(System.Windows.Controls.Control.HorizontalContentAlignmentProperty, System.Windows.HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding { Converter = Words.Instance }));
        if (small) style.Setters.Add(new Setter(System.Windows.Controls.Control.PaddingProperty, new Thickness(8, 3, 8, 3)));
        list.ItemContainerStyle = style;
        return list;
    }

    /// <summary>What a screen reader says about a row.</summary>
    public sealed class Words : IValueConverter
    {
        public static readonly Words Instance = new();
        public object Convert(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => value switch
        {
            GitChoice c => $"{c.Change.Path}, {GitService.WordFor(c.Change.Sign)}, {(c.IsChosen ? T("chosen|Git") : T("not chosen|Git"))}{(c.Note.Length > 0 ? ", " + c.Note : "")}",
            GitChange c => $"{c.Path}, {GitService.WordFor(c.Sign)}",
            GitLogRow r => r.ToString(),
            GitReferenceRow { Reference: var b } => string.Join(", ", new[] { b.Shown, b.IsCurrent ? T("current|branch") : "", b.Ahead > 0 ? T("To push: {0}", b.Ahead) : "", b.Behind > 0 ? T("To pull: {0}", b.Behind) : "", b.IsGone ? T("deleted on the server|Git") : "", b.Person.Name }.Where(w => w.Length > 0)),
            GitGroupRow g => $"{g.Title}, {g.Count}",
            GitMoreRow m => m.Title,
            GitVersion v => v.Title,
            _ => ""
        };
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    protected override Size MeasureOverride(Size available) => new(double.IsInfinity(available.Width) ? 200 : available.Width, 20);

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
            case GitReferenceRow row: DrawReference(dc, row, width, middle, dip); break;
            case GitGroupRow group:
                GitShapes.Draw(dc, group.IsFolded ? GitShapes.Unfold : GitShapes.Fold, -3, middle, 13, Color("TextSecondary"));
                _regular.Draw(dc, group.Title, 14, middle, width - 50, Small + 0.5, Color("TextSecondary"), dip);
                _regular.Draw(dc, group.Count.ToString(), width - 40, middle, 40, Small, Color("TextSecondary"), dip, alignRight: true);
                break;
            case GitMoreRow more: _regular.Draw(dc, more.Title, 22, middle, width - 22, FontSize, Color("AccentBlue"), dip); break;
            case GitVersion version: _regular.Draw(dc, version.Title, 0, middle, width, FontSize, Color("TextPrimary"), dip); break;
        }
    }

    private void DrawReference(DrawingContext dc, GitReferenceRow row, double width, double middle, double dip)
    {
        var b = row.Reference;
        var (shape, color) = b.IsCurrent ? (GitShapes.Check, "AccentBlue") : b.Kind switch { GitReferenceKind.Branch => (GitShapes.Branch, "AccentGreen"), GitReferenceKind.Remote => (GitShapes.Cloud, "TextSecondary"), _ => (GitShapes.Tag, "AccentAmber") };
        GitShapes.Draw(dc, shape, 0, middle, 14, Color(color));
        // On the right: what waits for the server, or whose the last commit is
        double right = width;
        string way = (b.Ahead > 0 ? "↑ " + b.Ahead : "") + (b.Behind > 0 ? (b.Ahead > 0 ? "  " : "") + "↓ " + b.Behind : "");
        foreach (var (text, key, isBold) in new[] { (b.Kind == GitReferenceKind.Tag || way.Length > 0 ? "" : b.Person.Initials, ThemeService.LaneColors[b.Person.Color], true), (way, "AccentBlue", true), (b.IsGone ? T("deleted on the server|Git") : "", "AccentAmber", false) })
        {
            if (text.Length == 0) continue;
            double wide = Math.Min((isBold ? _semibold : _regular)!.Measure(text, Small, dip), width * 0.45);
            (isBold ? _semibold : _regular)!.Draw(dc, text, right - wide, middle, wide + 1, Small, Color(key), dip);
            right -= wide + 8;
        }
        const double left = 22;
        var painter = b.IsCurrent ? _semibold! : _regular!;
        if (!(bool)GetValue(IsSelectedProperty))
            foreach (var (start, length) in row.Found)
            {
                double from = left + painter.Measure(b.Name.Substring(0, start), FontSize, dip), wide = painter.Measure(b.Name.Substring(start, length), FontSize, dip);
                if (from < right) dc.DrawRoundedRectangle((Brush)FindResource("FoundBg"), null, new Rect(from, middle - 9, Math.Min(wide, right - from), 18), 3, 3);
            }
        painter.Draw(dc, b.Name, left, middle, right - left, FontSize, Color("TextPrimary"), dip);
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
        foreach (var (count, sign, key) in new[] { (change.Removed, "−", "AccentRed"), (change.Added, "+", "AccentGreen") })
        {
            if (count is not > 0) continue;
            string number = sign + count;
            double wide = _regular!.Measure(number, Small, dip);
            _regular.Draw(dc, number, width - wide, middle, wide + 1, Small, Color(key), dip);
            width -= wide + 9;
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
