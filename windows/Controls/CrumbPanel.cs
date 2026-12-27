using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using Panel = System.Windows.Controls.Panel;
using Size = System.Windows.Size;

namespace MarGibFiles.Controls;

/// <summary>
/// Lays out the parts of a path in one line. The first child stands for the parts that do not fit:
/// it appears only in a narrow panel, and then the parts from the beginning of the path give way.
/// </summary>
public sealed class CrumbPanel : Panel
{
    private int _hidden;

    /// <summary>How many children after the first one are not shown.</summary>
    public int HiddenCount => _hidden;

    protected override Size MeasureOverride(Size available)
    {
        var free = new Size(double.PositiveInfinity, available.Height);
        double total = 0, height = 0;
        foreach (UIElement child in InternalChildren)
        {
            child.Measure(free);
            height = Math.Max(height, child.DesiredSize.Height);
        }
        for (int i = 1; i < InternalChildren.Count; i++) total += InternalChildren[i].DesiredSize.Width;

        _hidden = 0;
        if (InternalChildren.Count > 0 && total > available.Width)
        {
            total += InternalChildren[0].DesiredSize.Width;
            while (total > available.Width && _hidden < InternalChildren.Count - 2)
                total -= InternalChildren[++_hidden].DesiredSize.Width;
        }
        return new Size(Math.Min(total, double.IsInfinity(available.Width) ? total : available.Width), height);
    }

    protected override Size ArrangeOverride(Size size)
    {
        double x = 0;
        for (int i = 0; i < InternalChildren.Count; i++)
        {
            var child = InternalChildren[i];
            bool shown = i == 0 ? _hidden > 0 : i > _hidden;
            double w = shown ? Math.Min(child.DesiredSize.Width, Math.Max(0, size.Width - x)) : 0;
            child.Arrange(shown ? new Rect(x, 0, w, size.Height) : new Rect(-10000, 0, child.DesiredSize.Width, size.Height));
            x += w;
        }
        return size;
    }
}
