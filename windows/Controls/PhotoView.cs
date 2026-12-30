using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>A photo that can be enlarged, moved and turned. It fits the window at first, and a small one keeps its size.</summary>
internal sealed class PhotoView : FrameworkElement
{
    private const double Step = 1.25, Border = 12, Largest = 8;
    private BitmapSource _picture;
    private readonly System.Windows.Size _whole;
    private readonly bool _isStandIn;
    private double _scale; // points of the screen for one of the photo; zero while it fits
    private Vector _shift;
    private int _angle;
    private Point? _held;
    private bool _wantsMore;

    /// <param name="whole">The size of the photo in its file, turned as the camera was held.</param>
    /// <param name="isStandIn">Only a small picture until the photo is there: as large as the window lets it be.</param>
    public PhotoView(BitmapSource picture, System.Windows.Size whole, bool isStandIn = false)
    {
        (_picture, _whole, _isStandIn, ClipToBounds, Focusable, FocusVisualStyle) = (picture, whole, isStandIn, true, !isStandIn, null);
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
    }

    /// <summary>It is shown larger than it was read. Raised once.</summary>
    public event Action? NeedsMore;

    /// <summary>The same photo with more points.</summary>
    public void Sharpen(BitmapSource picture)
    {
        _picture = picture;
        InvalidateVisual();
    }

    private double Dip => VisualTreeHelper.GetDpi(this).PixelsPerDip;
    private System.Windows.Size Turned => _angle % 180 == 0 ? _whole : new System.Windows.Size(_whole.Height, _whole.Width);

    private double Fit
    {
        get
        {
            double fit = Math.Min(Math.Max(1, ActualWidth - Border * 2) / Turned.Width, Math.Max(1, ActualHeight - Border * 2) / Turned.Height);
            return _isStandIn ? fit : Math.Min(fit, 1 / Dip);
        }
    }

    private double Scale => _scale > 0 ? _scale : Fit;
    public bool IsEnlarged => _scale > Fit * 1.001;

    // ── What can be done ──

    public void Larger() => Zoom(Scale * Step, Middle);
    public void Smaller() => Zoom(Scale / Step, Middle);

    public void FitWindow()
    {
        (_scale, _shift) = (0, default);
        Show();
    }

    public void Turn(int by)
    {
        _angle = (_angle + by + 360) % 360;
        FitWindow();
    }

    private Point Middle => new(ActualWidth / 2, ActualHeight / 2);

    /// <summary>What is under the point stays there.</summary>
    private void Zoom(double scale, Point at)
    {
        double before = Scale;
        scale = Math.Min(scale, Math.Max(Largest / Dip, Fit * 2));
        if (scale <= Fit * 1.001) { FitWindow(); return; }
        var from = at - Middle;
        _shift = from - (from - _shift) * (scale / before);
        _scale = scale;
        Show();
    }

    private void Show()
    {
        // Its edge never comes inside the window
        double wide = Math.Max(0, (Turned.Width * Scale - ActualWidth) / 2), high = Math.Max(0, (Turned.Height * Scale - ActualHeight) / 2);
        _shift = new Vector(Math.Max(-wide, Math.Min(wide, _shift.X)), Math.Max(-high, Math.Min(high, _shift.Y)));
        Cursor = IsEnlarged ? System.Windows.Input.Cursors.SizeAll : null;
        InvalidateVisual();
        if (_wantsMore || _isStandIn || Math.Max(_picture.PixelWidth, _picture.PixelHeight) >= Math.Max(_whole.Width, _whole.Height) || Math.Max(_whole.Width, _whole.Height) * Scale * Dip <= Math.Max(_picture.PixelWidth, _picture.PixelHeight) * 1.05) return;
        _wantsMore = true;
        NeedsMore?.Invoke();
    }

    // ── Drawing ──

    protected override void OnRender(DrawingContext dc)
    {
        dc.DrawRectangle(System.Windows.Media.Brushes.Transparent, null, new Rect(RenderSize)); // so that the mouse finds all of it
        double wide = _whole.Width * Scale, high = _whole.Height * Scale;
        dc.PushTransform(new TranslateTransform(Math.Round((Middle.X + _shift.X) * Dip) / Dip, Math.Round((Middle.Y + _shift.Y) * Dip) / Dip));
        dc.PushTransform(new RotateTransform(_angle));
        dc.DrawImage(_picture, new Rect(-wide / 2, -high / 2, wide, high));
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo info)
    {
        base.OnRenderSizeChanged(info);
        if (_scale > 0) Show(); else InvalidateVisual();
    }

    // ── The mouse ──

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        Zoom(Scale * Math.Pow(Step, e.Delta / 120.0), e.GetPosition(this));
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        if (e.ClickCount == 2)
        {
            // One point of the photo for one of the screen, or twice as large where it is so already
            if (IsEnlarged) FitWindow(); else Zoom(Fit * Dip > 0.8 ? Fit * 2 : 1 / Dip, e.GetPosition(this));
        }
        else if (IsEnlarged && CaptureMouse()) _held = e.GetPosition(this);
        e.Handled = true;
    }

    protected override void OnMouseMove(System.Windows.Input.MouseEventArgs e)
    {
        if (_held is not { } from) return;
        _held = e.GetPosition(this);
        _shift += _held.Value - from;
        Show();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => ReleaseMouseCapture();
    protected override void OnLostMouseCapture(System.Windows.Input.MouseEventArgs e) => _held = null;

    // ── Screen readers ──

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed class Peer : FrameworkElementAutomationPeer
    {
        public Peer(PhotoView owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Image;
        protected override string GetNameCore() => AutomationProperties.GetName(Owner);
    }
}
