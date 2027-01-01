using System;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using MarGibFiles.Books;
using static MarGibFiles.Services.LocalizationService;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>A book that its shop has locked (DRM): its cover, and why there is nothing else. The lock is never touched.</summary>
internal static class LockedBook
{
    public static async Task<FrameworkElement> ShowAsync(Window window, BookSource book, Action open)
    {
        const double wide = 220, high = wide * 3 / 2;
        double dpi = VisualTreeHelper.GetDpi(window).DpiScaleX;
        var all = new StackPanel { Orientation = Orientation.Horizontal };
        try
        {
            var cover = new Image { Source = await book.PictureAsync(0, (int)(wide * dpi), (int)(high * dpi), "", System.Windows.Media.Brushes.Transparent, default), Width = wide, Height = high, Stretch = Stretch.Uniform, Margin = new Thickness(0, 0, 30, 0) };
            AutomationProperties.SetName(cover, T("Cover"));
            all.Children.Add(cover);
        }
        catch (OperationCanceledException) { }

        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, MaxWidth = 300 };
        void Say(string text, string color, double size, bool isBold)
        {
            if (text.Length == 0) return;
            var line = Ui.Text(text, color, size, isBold);
            line.Margin = new Thickness(0, 0, 0, 8);
            words.Children.Add(line);
        }
        Say(book.Title, "TextPrimary", 19, true);
        Say(book.Authors, "TextSecondary", 13, false);
        var reason = Ui.Text(T("This book cannot be opened here: its shop has locked it against other programs (DRM). You can open it in the program of that shop."));
        var mark = (FrameworkElement)Symbols.Of("lock", window)!;
        (mark.VerticalAlignment, mark.Margin) = (VerticalAlignment.Top, new Thickness(0, 1, 10, 0));
        DockPanel.SetDock(mark, Dock.Left);
        words.Children.Add(new DockPanel { Margin = new Thickness(0, 6, 0, 16), Children = { mark, reason } });
        var button = Ui.Button(window, T("Open in another program"), open, main: true);
        (button.HorizontalAlignment, button.Margin, button.IsDefault) = (HorizontalAlignment.Left, new Thickness(0), false);
        words.Children.Add(button);
        all.Children.Add(words);
        return all;
    }
}
