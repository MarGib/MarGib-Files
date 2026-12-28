using System;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MarGibFiles.Services;
using Image = System.Windows.Controls.Image;

namespace MarGibFiles.Controls;

/// <summary>Pages of a PDF one under another. Only those on the screen are drawn and kept in memory.</summary>
internal sealed class PdfView : ScrollViewer
{
    private readonly PdfFile _file;
    private readonly StackPanel _pages = new() { Margin = new Thickness(0, 6, 0, 6) };
    private readonly bool[] _busy;
    private double _shape = 1.414; // height to width, known after the first page

    public PdfView(PdfFile file)
    {
        _file = file;
        _busy = new bool[file.PageCount];
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        FocusVisualStyle = null; // the only thing in the window that takes the keys
        Content = _pages;
        for (int i = 0; i < file.PageCount; i++)
        {
            var page = new Border { Background = System.Windows.Media.Brushes.White, BorderThickness = new Thickness(1), Margin = new Thickness(0, 6, 0, 6), HorizontalAlignment = System.Windows.HorizontalAlignment.Center };
            page.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle"); // white paper has to end somewhere in a white window
            _pages.Children.Add(page);
        }
        ScrollChanged += (_, e) =>
        {
            if (e.ViewportWidthChange != 0) Arrange();
            ShowVisible();
        };
    }

    private double PageWidth => Math.Max(200, Math.Min(900, ViewportWidth - 40));

    private void Arrange()
    {
        foreach (Border page in _pages.Children)
        {
            page.Width = PageWidth;
            page.Height = page.Child is Image { Source: { } s } ? PageWidth * s.Height / s.Width : PageWidth * _shape;
        }
    }

    private async void ShowVisible()
    {
        if (ViewportHeight <= 0) return;
        double step = PageWidth * _shape + 12;
        int width = (int)(PageWidth * VisualTreeHelper.GetDpi(this).DpiScaleX);
        for (int i = 0; i < _pages.Children.Count; i++)
        {
            var page = (Border)_pages.Children[i];
            double top = page.TranslatePoint(new System.Windows.Point(), this).Y;
            bool near = top < ViewportHeight + step && top + page.ActualHeight > -step;
            if (!near) { page.Child = null; continue; }
            if (page.Child != null || _busy[i]) continue;
            _busy[i] = true;
            int index = i;
            var picture = await Task.Run(() => _file.Draw(index, width));
            _busy[i] = false;
            if (picture == null) continue;
            double shape = picture.Height / picture.Width;
            page.Height = PageWidth * shape;
            page.Child = new Image { Source = picture };
            if (i == 0 && Math.Abs(shape - _shape) > 0.01) { _shape = shape; Arrange(); }
        }
    }
}
