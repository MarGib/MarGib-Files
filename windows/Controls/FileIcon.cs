using System.Windows;
using System.Windows.Media;

namespace MarGibFiles.Controls;

/// <summary>The icon of one kind of files, for the tables in windows.</summary>
internal sealed class FileIcon : FrameworkElement
{
    private const double Side = 16;

    public static readonly DependencyProperty KindProperty = DependencyProperty.Register("Kind", typeof(string), typeof(FileIcon), new FrameworkPropertyMetadata("", FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty IsChosenProperty = DependencyProperty.Register("IsChosen", typeof(bool), typeof(FileIcon), new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    protected override System.Windows.Size MeasureOverride(System.Windows.Size room) => new(Side + 6, Side);

    protected override void OnRender(DrawingContext dc)
    {
        if (GetValue(KindProperty) is string { Length: > 0 } kind) FileIcons.Draw(dc, kind, 0, ActualHeight / 2, Side, (bool)GetValue(IsChosenProperty));
    }
}
