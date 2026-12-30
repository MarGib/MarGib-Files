using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using DataFormats = System.Windows.DataFormats;
using DataObject = System.Windows.DataObject;
using DragDropEffects = System.Windows.DragDropEffects;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using ProgressBar = System.Windows.Controls.ProgressBar;

namespace MarGibFiles.Controls;

/// <summary>
/// "Your photo is ready to paste": a small window in the corner that stays while the user is on a page and never takes
/// the keyboard. The picture in it can be dragged to where pasting does not work. There is never more than one.
/// </summary>
internal sealed class ShareCard
{
    private static ShareCard? _last;
    private readonly Window _owner;
    private readonly StackPanel _content = new() { Width = 280 };
    private readonly TextBlock _title = Ui.Text(T("Share"), size: 13, bold: true);
    private readonly DispatcherTimer _timer = new();
    private readonly Window _window;
    private Action? _cancelled;
    private bool _isClosed;

    /// <param name="cancelled">When the user closes the card before the copies are ready.</param>
    public ShareCard(Window owner, Action cancelled)
    {
        (_owner, _cancelled) = (owner, cancelled);
        CloseLast();
        _last = this;
        var head = new DockPanel { Margin = new Thickness(0, 0, 0, 9) };
        var close = new Button { Style = (Style)owner.FindResource("FlatButton"), Padding = new Thickness(6, 1, 6, 3), Margin = new Thickness(6, -3, -6, 0), Content = "✕" };
        AutomationProperties.SetName(close, T("Close"));
        close.Click += (_, _) => Close(isAsked: true);
        DockPanel.SetDock(close, Dock.Right);
        head.Children.Add(close);
        head.Children.Add(_title);
        var all = new StackPanel();
        all.Children.Add(head);
        all.Children.Add(_content);
        var frame = new Border { Child = all, Padding = new Thickness(14, 11, 14, 13), CornerRadius = new CornerRadius(11), BorderThickness = new Thickness(1) };
        frame.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        _window = new Window
        {
            Title = T("Share"), Content = frame, WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, AllowsTransparency = true, Background = System.Windows.Media.Brushes.Transparent,
            SizeToContent = SizeToContent.WidthAndHeight, ShowActivated = false, ShowInTaskbar = false, Topmost = true, WindowStartupLocation = WindowStartupLocation.Manual
        };
        _window.SourceInitialized += (_, _) =>
        {
            var handle = new WindowInteropHelper(_window).Handle;
            SetWindowLong(handle, ExStyle, GetWindowLong(handle, ExStyle) | NoActivate | ToolWindow);
        };
        _window.SizeChanged += (_, _) => Place();
        _window.DpiChanged += (_, _) => _window.Dispatcher.BeginInvoke(new Action(Place));
        // The card does not keep the program running, and leaves with the window it came from
        owner.Closed += OnOwnerClosed;
    }

    private void OnOwnerClosed(object? sender, EventArgs e) => Close();

    public static void CloseLast() => _last?.Close(isAsked: true);

    public void Close() => Close(isAsked: false);

    private void Close(bool isAsked)
    {
        if (_isClosed) return;
        _isClosed = true;
        _timer.Stop();
        _owner.Closed -= OnOwnerClosed;
        if (_last == this) _last = null;
        if (isAsked) _cancelled?.Invoke();
        _window.Close();
    }

    public void Hide()
    {
        _timer.Stop();
        _window.Hide();
    }

    /// <summary>The lower right corner of the screen on which the program is.</summary>
    private void Place()
    {
        var handle = new WindowInteropHelper(_window).Handle;
        if (handle == IntPtr.Zero) return;
        var room = System.Windows.Forms.Screen.FromHandle(new WindowInteropHelper(_owner).Handle).WorkingArea;
        var scale = VisualTreeHelper.GetDpi(_window);
        int width = (int)Math.Ceiling(_window.ActualWidth * scale.DpiScaleX), height = (int)Math.Ceiling(_window.ActualHeight * scale.DpiScaleY), gap = (int)(18 * scale.DpiScaleX);
        const int sameSize = 1, sameOrder = 4, noActivate = 0x10;
        SetWindowPos(handle, IntPtr.Zero, room.Right - width - gap, room.Bottom - height - gap, 0, 0, sameSize | sameOrder | noActivate);
    }

    /// <summary>Shows how far it is, unless it is ready before.</summary>
    /// <param name="progress">Such as "3 of 5", or nothing.</param>
    public void WaitFrom(int soon, Func<string> progress, int count)
    {
        var text = Ui.Text(T("Preparing the copy…"));
        var bar = new ProgressBar { Height = 6, IsIndeterminate = true, Margin = new Thickness(0, 9, 0, 0) };
        _content.Children.Add(text);
        _content.Children.Add(bar);
        var cancel = Ui.Button(_owner, T("Cancel"), () => Close(isAsked: true));
        (cancel.HorizontalAlignment, cancel.Margin) = (HorizontalAlignment.Right, new Thickness(0, 11, 0, 0));
        _content.Children.Add(cancel);
        _timer.Interval = TimeSpan.FromMilliseconds(soon);
        _timer.Tick += OnWait;
        _timer.Start();

        void OnWait(object? sender, EventArgs e)
        {
            if (_cancelled == null || _isClosed) { _timer.Tick -= OnWait; return; }
            _timer.Interval = TimeSpan.FromMilliseconds(150);
            if (count > 1) text.Text = $"{T("Preparing the copy…")} {progress()}".TrimEnd();
            if (!_window.IsVisible) _window.Show();
        }
    }

    /// <summary>The copy is on the clipboard.</summary>
    /// <param name="shown">The file whose picture is on the card.</param>
    public void ShowReady(string title, List<string> files, string? shown, bool isWizard, bool isPage, bool isClean, bool hasPlace)
    {
        _cancelled = null;
        _timer.Stop();
        _content.Children.Clear();
        _title.Text = _window.Title = title;
        var picture = SharePanel.SmallPicture(shown ?? files[0], 280, 158, 7);
        picture.Cursor = System.Windows.Input.Cursors.Hand;
        LetDrag(picture, files);
        _content.Children.Add(picture);

        void Note(string text, double top = 6)
        {
            var note = Ui.Text(text);
            note.Margin = new Thickness(0, top, 0, 0);
            _content.Children.Add(note);
        }
        if (isWizard) Note(T("Choose to browse in the wizard, and paste the path there: {0}", "Ctrl+V"), 10);
        else if (files.Exists(f => FileEntryItem.KindOf(System.IO.Path.GetExtension(f)) == "video")) Note(T("Paste it ({0}) or drag the video to the page.", "Ctrl+V"), 10);
        else
        {
            Note(T(isPage ? "Paste it on the page: {0}" : "Paste it in the program: {0}", "Ctrl+V"), 10);
            Note(T("Does not work? Drag it from here."), 2);
        }
        if (isClean || hasPlace)
        {
            var line = new DockPanel { Margin = new Thickness(0, 9, 0, 0) };
            string color = isClean ? "AccentGreen" : "AccentAmber";
            var sign = (System.Windows.Shapes.Path)Symbols.Of(isClean ? "check" : "placeMark", new Button())!;
            sign.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, color);
            (sign.Width, sign.Height, sign.Margin, sign.StrokeThickness) = (13, 13, new Thickness(0, 1, 7, 0), 1.6);
            line.Children.Add(sign);
            line.Children.Add(Ui.Text(T(isClean ? "Copy without place and camera data" : "The copy contains the place where it was taken"), color, 11.5));
            _content.Children.Add(line);
        }
        AutomationProperties.SetLiveSetting(_title, AutomationLiveSetting.Polite);
        _window.Show();
        _timer.Tick += (_, _) => Close();
        _timer.Interval = TimeSpan.FromMinutes(5);
        _timer.Start();
    }

    private void LetDrag(Border picture, List<string> files)
    {
        System.Windows.Point? from = null;
        picture.MouseLeftButtonDown += (_, e) => from = e.GetPosition(picture);
        picture.MouseLeftButtonUp += (_, _) => from = null;
        picture.MouseMove += (_, e) =>
        {
            if (from is not { } start || e.LeftButton != MouseButtonState.Pressed) return;
            var moved = e.GetPosition(picture) - start;
            if (Math.Abs(moved.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(moved.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            from = null;
            if (System.Windows.DragDrop.DoDragDrop(picture, new DataObject(DataFormats.FileDrop, files.ToArray()), DragDropEffects.Copy) != DragDropEffects.None) Close();
        };
    }

    private const int ExStyle = -20, NoActivate = 0x08000000, ToolWindow = 0x80;

    [DllImport("user32.dll")]
    private static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")]
    private static extern int SetWindowLong(IntPtr window, int index, int value);
    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, int flags);
}
