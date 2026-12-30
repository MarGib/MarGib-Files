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
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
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

    /// <summary>Only some of its changes are chosen.</summary>
    public bool IsPart;
    public GitDoubt? Doubt;
    public long Size;

    /// <summary>What happens to it.</summary>
    public string Note => Change.IsPartlyPrepared ? T("prepared in part, goes in whole|Git") : "";

    /// <summary>Why it is not chosen from the start.</summary>
    public string Warning => Doubt switch
    {
        GitDoubt.Secret => T("May hold passwords or keys"), GitDoubt.Key => T("Holds something that looks like a key"), GitDoubt.Folder => T("A repository of its own"),
        GitDoubt.Large => T("Large file, {0}. GitHub takes up to 100 MB.", FileEntryItem.FormatBytes(Size)), _ => ""
    };
}

/// <summary>One row in the lists of the Git window: a changed file, a branch or a tag. Drawn in one pass, so long lists stay quick.</summary>
internal sealed class GitRow : FrameworkElement
{
    private const double FontSize = 12.5, Small = 11.5, Box = 15;
    private static TextPainter Regular => ProgramFonts.Regular;
    private static TextPainter Semibold => ProgramFonts.Semibold;
    private static readonly Geometry Check = Geometry.Parse("M3.6,7.8 L6.4,10.6 L11.6,4.6"), Dash = Geometry.Parse("M4,7.5 L11,7.5");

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

    /// <summary>The word that has Git leave a file out was clicked.</summary>
    public static readonly RoutedEvent IgnoredEvent = EventManager.RegisterRoutedEvent("Ignored", RoutingStrategy.Bubble, typeof(RoutedEventHandler), typeof(GitRow));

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
            GitChoice c => $"{c.Change.Path}, {GitService.WordFor(c.Change.Sign)}, {(c.IsPart ? T("chosen in part|Git") : c.IsChosen ? T("chosen|Git") : T("not chosen|Git"))}{string.Concat(new[] { c.Note, c.Warning }.Where(w => w.Length > 0).Select(w => ", " + w))}",
            GitConflictRow r => r.ToString(),
            GitShelved s => $"{GitShelfView.TitleOf(s)}, {GitShelfView.AboutOf(s)}",
            GitChange c => $"{c.Path}, {GitService.WordFor(c.Sign)}",
            GitLogRow r => r.ToString(),
            GitReferenceRow { Reference: var b } => string.Join(", ", new[] { b.Shown, b.IsCurrent ? T("current|branch") : "", b.Ahead > 0 ? T("To push: {0}", b.Ahead) : "", b.Behind > 0 ? T("To pull: {0}", b.Behind) : "", b.IsGone ? T("deleted on the server|Git") : "", b.Person.Name }.Where(w => w.Length > 0)),
            GitGroupRow g => $"{g.Title}, {g.Count}",
            GitMoreRow m => m.Title,
            GitVersion v => v.Title,
            SiteItem or SiteHeading or BackupItem => value.ToString()!,
            _ => ""
        };
        public object ConvertBack(object value, Type type, object parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    private const double Tall = 20, Narrow = 30;

    /// <summary>With many clouds only their signs have room.</summary>
    private static double CellWidth(double width, int count) => width - count * 122 >= 200 ? 122 : Narrow;

    protected override Size MeasureOverride(Size available) => new(double.IsInfinity(available.Width) ? 200 : available.Width, DataContext is GitShelved or GitChoice { Doubt: not null } or SiteItem { Doubt.Length: > 0 } ? Tall * 2 - 2 : Tall);

    private Brush Color(string key) => (Brush)FindResource((bool)GetValue(IsSelectedProperty) ? "ButtonText" : key);

    protected override void OnRender(DrawingContext dc)
    {
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip, width = ActualWidth, middle = ActualHeight / 2;
        dc.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(0, 0, width, ActualHeight));
        switch (DataContext)
        {
            case GitChoice choice:
                bool isSelected = (bool)GetValue(IsSelectedProperty);
                DrawBox(dc, choice.IsPart ? null : choice.IsChosen, 0, Tall / 2, (Brush)FindResource(isSelected ? "ButtonText" : choice.IsChosen ? "ButtonBg" : "BorderControl"), isSelected ? null : (Brush)FindResource("ButtonText"));
                DrawFile(dc, choice.Change, Box + 10, width, Tall / 2, dip, choice.Note);
                if (choice.Doubt == null) break;
                double ignore = Semibold.Measure(T("Ignore"), Small, dip), room = width - Box - 30;
                Regular.Draw(dc, choice.Warning, Box + 30, Tall * 1.5 - 2, room - ignore - 12, Small, Color("AccentAmber"), dip);
                Semibold.Draw(dc, T("Ignore"), width - ignore, Tall * 1.5 - 2, ignore + 1, Small, Color("AccentBlue"), dip);
                break;
            case SiteItem item:
                double left = item.Row == null ? 0 : Box + 10;
                bool isOn = (bool)GetValue(IsSelectedProperty);
                if (item.Row != null) DrawBox(dc, item.IsChosen, 0, Tall / 2, (Brush)FindResource(isOn ? "ButtonText" : item.IsChosen ? "ButtonBg" : "BorderControl"), isOn ? null : (Brush)FindResource("ButtonText"));
                DrawFile(dc, item.Change, left, width, Tall / 2, dip, item.Note, "TextSecondary");
                if (item.Doubt.Length > 0) Regular.Draw(dc, item.Doubt, left + 20, Tall * 1.5 - 2, width - left - 20, Small, Color("AccentAmber"), dip);
                break;
            case SiteHeading heading: Semibold.Draw(dc, heading.Title, 0, middle, width, Small, (Brush)FindResource("TextSecondary"), dip); break;
            case BackupItem file:
                bool isMarked = (bool)GetValue(IsSelectedProperty);
                double begin = file.HasBox ? Box + 10 : 0, column = CellWidth(width, file.Cells.Length), end = width - column * file.Cells.Length;
                if (file.HasBox) DrawBox(dc, file.IsChosen, 0, Tall / 2, (Brush)FindResource(isMarked ? "ButtonText" : file.IsChosen ? "ButtonBg" : "BorderControl"), isMarked ? null : (Brush)FindResource("ButtonText"));
                for (int n = 0; n < file.Cells.Length; n++)
                {
                    var (sign, word, color) = file.Cells[n];
                    double at = end + n * column + 12;
                    Semibold.Draw(dc, sign, at, middle, 14, Small, Color(color), dip);
                    if (column > Narrow) Regular.Draw(dc, word, at + 15, middle, column - 28, Small, Color(color), dip);
                }
                if (file.Note.Length > 0)
                {
                    double wide = Math.Min(Regular.Measure(file.Note, Small, dip), Math.Max(0, end - begin) * 0.55);
                    Regular.Draw(dc, file.Note, end - wide, middle, wide + 1, Small, Color("TextSecondary"), dip);
                    end -= wide + 10;
                }
                DrawName(dc, file.Path, "", begin, end, middle, dip);
                break;
            case BackupHead head:
                double each = CellWidth(width, head.Names.Count);
                for (int n = 0; n < head.Names.Count; n++) Regular.Draw(dc, each > Narrow ? head.Names[n] : head.Names[n].Substring(0, 1), width - (head.Names.Count - n) * each + 12, middle, each - 14, Small, (Brush)FindResource("TextSecondary"), dip);
                break;
            case GitShelved entry:
                Semibold.Draw(dc, GitShelfView.TitleOf(entry), 0, Tall / 2, width, FontSize, Color("TextPrimary"), dip);
                Regular.Draw(dc, GitShelfView.AboutOf(entry), 0, Tall * 1.5 - 2, width, Small, Color("TextSecondary"), dip);
                break;
            case GitConflictRow conflict:
                Semibold.Draw(dc, conflict.IsSolved ? "✓" : "!", 0, middle, 16, FontSize, Color(conflict.IsSolved ? "AccentGreen" : "AccentRed"), dip);
                DrawName(dc, conflict.File.Path, "", 20, width, middle, dip);
                break;
            case GitChange change: DrawFile(dc, change, 0, width, middle, dip, ""); break;
            case GitReferenceRow row: DrawReference(dc, row, width, middle, dip); break;
            case GitGroupRow group:
                GitShapes.Draw(dc, group.IsFolded ? GitShapes.Unfold : GitShapes.Fold, -3, middle, 13, Color("TextSecondary"));
                Regular.Draw(dc, group.Title, 14, middle, width - 50, Small + 0.5, Color("TextSecondary"), dip);
                Regular.Draw(dc, group.Count.ToString(), width - 40, middle, 40, Small, Color("TextSecondary"), dip, alignRight: true);
                break;
            case GitMoreRow more: Regular.Draw(dc, more.Title, 22, middle, width - 22, FontSize, Color("AccentBlue"), dip); break;
            case GitVersion version: Regular.Draw(dc, version.Title, 0, middle, width, FontSize, Color("TextPrimary"), dip); break;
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
            double wide = Math.Min((isBold ? Semibold : Regular)!.Measure(text, Small, dip), width * 0.45);
            (isBold ? Semibold : Regular)!.Draw(dc, text, right - wide, middle, wide + 1, Small, Color(key), dip);
            right -= wide + 8;
        }
        const double left = 22;
        var painter = b.IsCurrent ? Semibold : Regular;
        if (!(bool)GetValue(IsSelectedProperty))
            foreach (var (start, length) in row.Found)
            {
                double from = left + painter.Measure(b.Name.Substring(0, start), FontSize, dip), wide = painter.Measure(b.Name.Substring(start, length), FontSize, dip);
                if (from < right) dc.DrawRoundedRectangle((Brush)FindResource("FoundBg"), null, new Rect(from, middle - 9, Math.Min(wide, right - from), 18), 3, 3);
            }
        painter.Draw(dc, b.Name, left, middle, right - left, FontSize, Color("TextPrimary"), dip);
    }

    /// <param name="isOn">Null for something in between.</param>
    /// <param name="sign">The color of the sign on a filled box; without it the box stays empty behind the sign.</param>
    internal static void DrawBox(DrawingContext dc, bool? isOn, double x, double middle, Brush line, Brush? sign)
    {
        var box = new Rect(x + 0.5, Math.Round(middle - Box / 2) + 0.5, Box - 1, Box - 1);
        dc.DrawRoundedRectangle(isOn != false && sign != null ? line : null, new Pen(line, 1.2), box, 4, 4);
        if (isOn == false) return;
        dc.PushTransform(new TranslateTransform(x, box.Y - 0.5));
        dc.DrawGeometry(null, new Pen(sign ?? line, 1.6) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round }, isOn == true ? Check : Dash);
        dc.Pop();
    }

    private void DrawFile(DrawingContext dc, GitChange change, double x, double width, double middle, double dip, string note, string noteColor = "AccentAmber")
    {
        Semibold.Draw(dc, change.Letter, x, middle, 16, FontSize, Color(GitService.ColorOf(change.Sign)), dip);
        x += 20;
        if (note.Length > 0)
        {
            double wide = Math.Min(Regular.Measure(note, Small, dip), Math.Max(0, width - x) * 0.55);
            Regular.Draw(dc, note, width - wide, middle, wide + 1, Small, Color(noteColor), dip);
            width -= wide + 10;
        }
        foreach (var (count, sign, key) in new[] { (change.Removed, "−", "AccentRed"), (change.Added, "+", "AccentGreen") })
        {
            if (count is not > 0) continue;
            string number = sign + count;
            double wide = Regular.Measure(number, Small, dip);
            Regular.Draw(dc, number, width - wide, middle, wide + 1, Small, Color(key), dip);
            width -= wide + 9;
        }
        DrawName(dc, change.Path, change.From != null ? "← " + change.From : "", x, width, middle, dip);
    }

    /// <param name="about">In place of the folder.</param>
    private void DrawName(DrawingContext dc, string path, string about, double x, double width, double middle, double dip)
    {
        int slash = path.LastIndexOf('/');
        string name = path.Substring(slash + 1), folder = about.Length > 0 || slash < 0 ? about : path.Substring(0, slash);
        double nameWidth = Math.Min(Regular.Measure(name, FontSize, dip), Math.Max(0, width - x));
        Regular.Draw(dc, name, x, middle, nameWidth + 1, FontSize, Color("TextPrimary"), dip);
        x += nameWidth + 10;
        if (folder.Length > 0 && width - x > 24) Regular.Draw(dc, folder, x, middle, width - x, Small, Color("TextSecondary"), dip);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        var at = e.GetPosition(this);
        if (DataContext is SiteItem { Row: not null } item && at.X <= Box + 6)
        {
            item.IsChosen = !item.IsChosen;
            RaiseEvent(new RoutedEventArgs(ToggledEvent, this));
            e.Handled = true;
        }
        if (DataContext is BackupItem { HasBox: true } file && at.X <= Box + 6)
        {
            file.IsChosen = !file.IsChosen;
            RaiseEvent(new RoutedEventArgs(ToggledEvent, this));
            e.Handled = true;
        }
        if (DataContext is not GitChoice choice) return;
        if (at.X <= Box + 6)
        {
            // A choice in part becomes a whole one
            (choice.IsChosen, choice.IsPart) = (choice.IsPart || !choice.IsChosen, false);
            InvalidateVisual();
            RaiseEvent(new RoutedEventArgs(ToggledEvent, this));
        }
        else if (choice.Doubt != null && at.Y > Tall && at.X > ActualWidth - Semibold.Measure(T("Ignore"), Small, VisualTreeHelper.GetDpi(this).PixelsPerDip) - 6) RaiseEvent(new RoutedEventArgs(IgnoredEvent, this));
        else return;
        e.Handled = true;
    }
}
