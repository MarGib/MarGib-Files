using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Brush = System.Windows.Media.Brush;
using ListBox = System.Windows.Controls.ListBox;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>The list of files beside the preview, with small pictures. Only the rows on the screen exist.</summary>
internal sealed class AlbumList : ListBox
{
    private Thumbnails? _thumbnails;
    private bool _isLed;

    public AlbumList()
    {
        ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(Row)) };
        (BorderBrush, Background, Padding) = (System.Windows.Media.Brushes.Transparent, System.Windows.Media.Brushes.Transparent, new Thickness(0));
        VirtualizingPanel.SetVirtualizationMode(this, VirtualizationMode.Recycling);
        VirtualizingPanel.SetScrollUnit(this, ScrollUnit.Pixel);
        ScrollViewer.SetHorizontalScrollBarVisibility(this, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(this, T("Files"));
        var style = new Style(typeof(ListBoxItem), (Style)System.Windows.Application.Current.FindResource(typeof(ListBoxItem)));
        style.Setters.Add(new Setter(HorizontalContentAlignmentProperty, System.Windows.HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(PaddingProperty, new Thickness(6)));
        style.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding { Converter = new Words() }));
        ItemContainerStyle = style;
        SelectionChanged += (_, _) => { if (!_isLed && SelectedItem is AlbumEntry entry) Chosen?.Invoke(entry); };
        Unloaded += (_, _) => _thumbnails?.Stop();
    }

    /// <summary>The user chose a file in the list.</summary>
    public event Action<AlbumEntry>? Chosen;

    public void Fill(Album album, bool isNear)
    {
        _thumbnails?.Stop();
        double dip = VisualTreeHelper.GetDpi(this).DpiScaleX;
        _thumbnails = new Thumbnails((int)Math.Ceiling(Row.Wide * dip), isNear, Refresh);
        Show(album);
    }

    /// <summary>The files are the same or others, and the one in the album is marked.</summary>
    public void Show(Album album)
    {
        _isLed = true;
        if (ItemsSource != album.Entries) ItemsSource = album.Entries; else Items.Refresh();
        _isLed = false;
        Point(album);
    }

    public void Point(Album album)
    {
        _isLed = true;
        SelectedItem = album.Current;
        _isLed = false;
        if (album.Current is { } now) ScrollIntoView(now);
    }

    /// <summary>Null when it is not there.</summary>
    public Thumbnail? Thumbnail(AlbumEntry entry) => _thumbnails?.Of(entry);

    /// <summary>After a new name, or when its picture has come.</summary>
    public void Refresh(AlbumEntry entry)
    {
        if (ItemContainerGenerator.ContainerFromItem(entry) is not ListBoxItem item) return;
        AutomationProperties.SetName(item, Words.Of(entry));
        Find(item)?.InvalidateVisual();
    }

    public void ForgetPicture(AlbumEntry entry) => _thumbnails?.Forget(entry);

    private static Row? Find(DependencyObject from)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(from); i++)
            if ((VisualTreeHelper.GetChild(from, i) is Row row ? row : Find(VisualTreeHelper.GetChild(from, i))) is { } found) return found;
        return null;
    }

    private sealed class Words : IValueConverter
    {
        public object Convert(object value, Type type, object parameter, CultureInfo culture) => value is AlbumEntry entry ? Of(entry) : "";
        public object ConvertBack(object value, Type type, object parameter, CultureInfo culture) => throw new NotSupportedException();
        public static string Of(AlbumEntry entry) => string.Join(", ", Parts(entry));

        private static IEnumerable<string> Parts(AlbumEntry entry)
        {
            yield return entry.Name;
            if (entry.Item.SizeBytes >= 0) yield return entry.Item.SizeDisplay;
            if (entry.Item.IsCloudOnly) yield return T("only in the cloud|file");
            if (entry.IsGone) yield return T("This file is no longer here.");
        }
    }

    /// <summary>One file, drawn in one pass.</summary>
    private sealed class Row : FrameworkElement
    {
        internal const double Wide = 66, High = 44;
        private AlbumList? _list;

        public Row()
        {
            RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
            DataContextChanged += (_, _) =>
            {
                InvalidateVisual();
                ToolTip = (DataContext as AlbumEntry)?.Name;
            };
            SetBinding(IsSelectedProperty, new Binding("IsSelected") { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) });
            // Drawn again when the window takes other colors
            SetResourceReference(InkProperty, "TextPrimary");
            ToolTipOpening += (_, _) => ToolTip = (DataContext as AlbumEntry)?.Name;
        }

        private static readonly DependencyProperty IsSelectedProperty = DependencyProperty.Register("IsSelected", typeof(bool), typeof(Row), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

        private static readonly DependencyProperty InkProperty = DependencyProperty.Register("Ink", typeof(Brush), typeof(Row), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

        protected override Size MeasureOverride(Size available) => new(double.IsInfinity(available.Width) ? 200 : available.Width, High);

        protected override void OnRender(DrawingContext dc)
        {
            if (DataContext is not AlbumEntry entry) return;
            _list ??= ItemsControl.ItemsControlFromItemContainer(ContainerOf(this)) as AlbumList;
            bool isSelected = (bool)GetValue(IsSelectedProperty);
            Brush Color(string key) => (Brush)FindResource(isSelected ? "SelectionText" : key);
            double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip, left = Wide + 10, width = ActualWidth - left;
            dc.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(RenderSize));

            var known = _list?.Thumbnail(entry);
            if (known?.Picture is { } picture)
            {
                double by = Math.Min(Wide / picture.PixelWidth, High / picture.PixelHeight), wide = picture.PixelWidth * by, high = picture.PixelHeight * by;
                var place = new Rect((Wide - wide) / 2, (High - high) / 2, wide, high);
                dc.PushClip(new RectangleGeometry(place, 3, 3));
                dc.DrawImage(picture, place);
                dc.Pop();
            }
            else FileIcons.Draw(dc, entry.Item.FileKind, (Wide - 30) / 2, High / 2, 30, isSelected, ThemeService.IsDressed(this));

            string about = entry.IsGone ? T("This file is no longer here.") : string.Join(" · ", new[] { known?.Duration ?? "", entry.Item.SizeDisplay, entry.Item.IsCloudOnly ? T("only in the cloud|file") : "", entry.Folder }.Where(p => p.Length > 0));
            var painter = ProgramFonts.Regular;
            painter.Draw(dc, NameLine.Shortened(entry.Name, s => painter.Measure(s, 12.5, dip) <= width), left, 13, width, 12.5, Color(entry.IsGone ? "TextMuted" : "TextPrimary"), dip);
            painter.Draw(dc, about, left, 32, width, 11.5, Color("TextSecondary"), dip);
        }

        private static DependencyObject? ContainerOf(DependencyObject? from)
        {
            while (from is not (null or ListBoxItem)) from = VisualTreeHelper.GetParent(from);
            return from;
        }
    }
}
