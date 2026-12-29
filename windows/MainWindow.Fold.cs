using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using ContextMenu = System.Windows.Controls.ContextMenu;
using DragEventArgs = System.Windows.DragEventArgs;
using ToolTip = System.Windows.Controls.ToolTip;

namespace MarGibFiles;

/// <summary>
/// Widths of the sidebar, the panels and the preview. One panel can be folded to a strip in its place. It keeps its
/// folder, tabs and cursor, and stays the target of F5 and F6, so the strip always says which folder that is.
/// </summary>
public partial class MainWindow
{
    private const double Strip = 36, Gap = 7, NarrowestPanel = 320, NarrowestPreview = 225, PreviewWidth = 300;
    private const int FoldHints = 3;

    private bool? _folded; // true: the left panel
    private double _panelShare = 0.5; // of the left panel, when both are open
    private double _previewWidth = PreviewWidth;
    /// <summary>Of the preview next to a folded panel. Below zero it was counted so that the list kept its width, and nobody chose it.</summary>
    private double _pictureShare = -0.6;
    private int _foldHints, _hint;

    private Border PanelBorder(bool isLeft) => isLeft ? LeftPanelBorder : RightPanelBorder;

    // ── Widths ──

    private void SetColumns()
    {
        SidebarCol.MinWidth = _sidebarVisible ? NarrowestSidebar : 0;
        SidebarCol.Width = new GridLength(_sidebarVisible ? _sidebarWidth : 0);
        SidebarGap.Width = new GridLength(_sidebarVisible ? Gap : 0);
        PreviewGap.Width = new GridLength(_showPreviewPane ? Gap : 0);
        PreviewCol.MinWidth = _showPreviewPane ? NarrowestPreview : 0;
        double picture = Math.Abs(_pictureShare);
        foreach (bool isLeft in new[] { true, false })
        {
            var column = isLeft ? LeftCol : RightCol;
            column.MinWidth = _folded == isLeft ? Strip : NarrowestPanel;
            column.Width = _folded == isLeft ? new GridLength(Strip)
                : new GridLength(_folded == null ? isLeft ? _panelShare : 1 - _panelShare : _showPreviewPane ? 1 - picture : 1, GridUnitType.Star);
        }
        PreviewCol.Width = !_showPreviewPane ? new GridLength(0) : _folded == null ? new GridLength(_previewWidth) : new GridLength(picture, GridUnitType.Star);
    }

    private EventHandler? _gliding;

    /// <summary>Moves everything to its new place in 150 ms, so that it can be seen where a panel has gone.</summary>
    private void Glide(Action change)
    {
        if (_gliding != null) CompositionTarget.Rendering -= _gliding;
        _gliding = null;
        var columns = new[] { SidebarCol, LeftCol, RightCol, PreviewCol };
        var from = columns.Select(c => c.ActualWidth).ToArray();
        change();
        SetColumns();
        if (!IsLoaded || !SystemParameters.ClientAreaAnimation) return;
        PanelsGrid.UpdateLayout();
        var to = columns.Select(c => c.ActualWidth).ToArray();
        if (from.Zip(to, (a, b) => Math.Abs(a - b)).Max() < 2) return;
        foreach (var c in columns) c.MinWidth = 0;
        var time = System.Diagnostics.Stopwatch.StartNew();
        void Step(object? sender, EventArgs? e)
        {
            double part = Math.Min(1, time.Elapsed.TotalMilliseconds / 150);
            if (part < 1)
            {
                part = part * (2 - part);
                for (int i = 0; i < columns.Length; i++) columns[i].Width = new GridLength(from[i] + (to[i] - from[i]) * part);
                return;
            }
            CompositionTarget.Rendering -= _gliding;
            _gliding = null;
            SetColumns();
        }
        Step(null, null);
        CompositionTarget.Rendering += _gliding = Step;
    }

    // ── Dragging the lines ──

    private (bool? Folded, double Share, double X) _drag;

    private double PanelsStart => SidebarCol.ActualWidth + SidebarGap.ActualWidth;
    /// <summary>Room for both panels when none is folded.</summary>
    private double PanelsRoom => PanelsGrid.ActualWidth - PanelsStart - Gap - (_showPreviewPane ? Gap + _previewWidth : 0);

    private void PanelSplitter_DragStarted(object sender, DragStartedEventArgs e) => _drag = (_folded, _panelShare, Mouse.GetPosition(PanelsGrid).X);

    private void PanelSplitter_DragDelta(object sender, DragDeltaEventArgs e)
    {
        const double past = 200, away = 24; // well below the least width; and away from a strip that was there before
        double x = Mouse.GetPosition(PanelsGrid).X, left = x - PanelsStart - Gap / 2, room = PanelsRoom;
        bool? folded = _drag.Folded is { } was && (was ? x - _drag.X : _drag.X - x) < away ? was
            : left < past && _drag.Folded != true ? true : room - left < past && _drag.Folded != false ? false : null;
        if (folded == null) _panelShare = Math.Max(NarrowestPanel, Math.Min(room - NarrowestPanel, left)) / Math.Max(1, room);
        if (folded != _folded) Fold(folded); else SetColumns();
    }

    private void PanelSplitter_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        if (_folded != null) _panelShare = _drag.Share;
        if (_folded != _drag.Folded) AfterFold(isDragged: true); else SavePreferences();
    }

    /// <summary>A double click makes both panels equal, as always.</summary>
    private void PanelSplitter_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (_folded != null) return;
        _panelShare = 0.5;
        SetColumns();
        SavePreferences();
    }

    private void PreviewSplitter_DragDelta(object sender, DragDeltaEventArgs e)
    {
        double width = PanelsGrid.ActualWidth - Mouse.GetPosition(PanelsGrid).X - Gap / 2, room = PanelsGrid.ActualWidth - PanelsStart - 2 * Gap - (_folded == null ? 2 * NarrowestPanel : NarrowestPanel + Strip);
        _drag.X = width; // far below the least width it is hidden when the button is let go
        width = Math.Max(NarrowestPreview, Math.Min(room, width));
        if (_folded == null) _previewWidth = width; else _pictureShare = width / Math.Max(1, room + NarrowestPanel);
        PreviewPaneBorder.Opacity = _drag.X < NarrowestPreview / 2 ? 0.35 : 1;
        SetColumns();
    }

    private void PreviewSplitter_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        PreviewPaneBorder.Opacity = 1;
        if (_drag.X < NarrowestPreview / 2) TogglePreview();
        else
        {
            SavePreferences();
            UpdateInlinePreview(ActiveGrid.SelectedItem);
        }
    }

    private void PreviewSplitter_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (_folded == null) _previewWidth = PreviewWidth; else CountPictureShare();
        SetColumns();
        SavePreferences();
    }

    private void SidebarSplitter_DragDelta(object sender, DragDeltaEventArgs e)
    {
        _drag.X = Mouse.GetPosition(PanelsGrid).X - Gap / 2;
        _sidebarWidth = Math.Max(NarrowestSidebar, Math.Min(SidebarCol.MaxWidth, _drag.X));
        SidebarBorder.Opacity = _drag.X < NarrowestSidebar / 2 ? 0.35 : 1;
        SetColumns();
    }

    private void SidebarSplitter_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        SidebarBorder.Opacity = 1;
        if (_drag.X < NarrowestSidebar / 2) ToggleSidebar(); else SavePreferences();
    }

    /// <summary>A double click brings the first width back.</summary>
    private void SidebarSplitter_DoubleClick(object sender, MouseButtonEventArgs e) { _sidebarWidth = SidebarWidth; ApplyBars(); }

    // ── Folding ──

    /// <summary>The panel without the cursor folds, or the folded one comes back. The cursor stays on its file.</summary>
    private void ToggleFold()
    {
        bool? side = _folded == null ? !_leftActive : null;
        Glide(() => Fold(side));
        AfterFold();
    }

    private void BtnLeftFold_Click(object sender, RoutedEventArgs e) => FoldThis(true);
    private void BtnRightFold_Click(object sender, RoutedEventArgs e) => FoldThis(false);

    private void FoldThis(bool isLeft)
    {
        Glide(() => Fold(isLeft));
        AfterFold();
    }

    /// <summary>Both panels are open again, for a command that goes to the folded one or shows what is in it.</summary>
    private void Unfold()
    {
        if (_folded == null) return;
        Glide(() => Fold(null));
        AfterFold();
    }

    private void CountPictureShare()
    {
        double room = PanelsRoom + (_showPreviewPane ? _previewWidth : PreviewWidth) - Strip;
        double list = Math.Max(NarrowestPanel, PanelsRoom * (_folded == true ? 1 - _panelShare : _panelShare));
        _pictureShare = -Math.Max(0.1, Math.Min(0.9, 1 - list / Math.Max(1, room)));
    }

    private void Fold(bool? side)
    {
        var before = _folded;
        if (before == side) return;
        HideHint();
        _folded = side;
        if (before is { } opened)
        {
            var border = PanelBorder(opened);
            (border.Visibility, border.Width, border.HorizontalAlignment) = (Visibility.Visible, double.NaN, System.Windows.HorizontalAlignment.Stretch);
        }
        if (side is { } closed)
        {
            // Not collapsed: it keeps its size, and with it the place to which it was scrolled
            var border = PanelBorder(closed);
            (border.Width, border.HorizontalAlignment) = (Math.Max(NarrowestPanel, border.ActualWidth), System.Windows.HorizontalAlignment.Left);
            border.Visibility = Visibility.Hidden;
            Grid.SetColumn(FoldStrip, Grid.GetColumn(border));
            StripWay.Data = Geometry.Parse(closed ? "M10,6 L16,12 L10,18" : "M14,6 L8,12 L14,18");
            if (_pictureShare <= 0 && IsLoaded) CountPictureShare();
            // The cursor is never in a panel that cannot be seen
            if (_leftActive == closed)
            {
                _leftActive = !closed;
                UpdateActiveBorder();
                FocusGridRow(ActiveGrid);
            }
        }
        FoldStrip.Visibility = side == null ? Visibility.Collapsed : Visibility.Visible;
        SetColumns();
        ShowFoldButtons();
        ShowStrip();
    }

    private void AfterFold(bool isDragged = false)
    {
        if (_folded is { } side)
        {
            View(side).Sizes?.Cancel();
            ShowHintAsync(side, isDragged);
        }
        else foreach (bool isLeft in new[] { true, false }) if (!Tab(isLeft).IsRemote) CountFolderSizes(isLeft, Tab(isLeft).Path, isLeft ? _leftItems : _rightItems);
        SavePreferences();
        if (_showPreviewPane) UpdatePreviewSoon();
    }

    /// <summary>The picture gets another size.</summary>
    private async void UpdatePreviewSoon()
    {
        await Task.Delay(180);
        UpdateInlinePreview(ActiveGrid.SelectedItem);
    }

    /// <summary>In a narrow panel the path needs the place, and the command stays in the menu.</summary>
    private void ShowFoldButtons()
    {
        foreach (bool isLeft in new[] { true, false })
            (isLeft ? BtnLeftFold : BtnRightFold).Visibility = _folded == null && PanelBorder(isLeft).ActualWidth >= 400 ? Visibility.Visible : Visibility.Collapsed;
    }

    // ── The strip ──

    private void PrepareStrip()
    {
        AcceptFiles(FoldStrip, () => _folded is { } side ? Tab(side).Path : null);
        var note = new ToolTip { PlacementTarget = FoldStrip, Placement = PlacementMode.Bottom, VerticalOffset = -120 };
        FoldStrip.DragEnter += (_, e) =>
        {
            if (_folded is not { } side || e.Effects == System.Windows.DragDropEffects.None) return;
            note.Content = T("Copy to: {0}", FolderName(side));
            note.IsOpen = true;
            FoldStrip.SetResourceReference(BorderBrushProperty, "AccentBlue");
        };
        void Gone(object sender, DragEventArgs e)
        {
            note.IsOpen = false;
            FoldStrip.SetResourceReference(BorderBrushProperty, "BorderSubtle");
        }
        FoldStrip.DragLeave += Gone;
        FoldStrip.Drop += Gone;
        FoldStrip.MouseRightButtonUp += (_, e) =>
        {
            if (_folded is not { } side) return;
            e.Handled = true;
            var menu = new ContextMenu();
            AddMenuItem(menu, T("Expand Panel"), () => { OpenStrip(); return Task.CompletedTask; });
            AddMenuItem(menu, T("Swap Panels"), SwapPanelsAsync);
            AddMenuItem(menu, T("Copy Path"), () => { CopyPath(Tab(side).Path); return Task.CompletedTask; });
            menu.IsOpen = true;
        };
        PanelsGrid.SizeChanged += (_, _) => ShowFoldButtons();
        LeftPanelBorder.SizeChanged += (_, _) => ShowFoldButtons();
        KeyBar.SizeChanged += (_, _) => FitTargets();
    }

    private void FoldStrip_Click(object sender, RoutedEventArgs e) => OpenStrip();

    private void OpenStrip()
    {
        if (_folded is not { } side) return;
        _leftActive = side;
        UpdateActiveBorder(); // opens it
        FocusGridRow(ActiveGrid);
        UpdateInlinePreview(ActiveGrid.SelectedItem);
    }

    private string FolderName(bool isLeft) => PathParts(Tab(isLeft)) is { Count: > 0 } parts ? parts[parts.Count - 1].Label : Tab(isLeft).Path;

    /// <summary>The symbol and the name of the disk, the phone, the server or the cloud in which a folder is.</summary>
    private (string Icon, string Name) DiskOf(PanelTabState tab)
    {
        if (tab.Place is { } place) return (place is PhoneInPanel ? IconPhone : place is PastPlace ? IconPast : place is ArchivePlace ? IconArchive : IconNetwork, place.Title);
        string user = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        foreach (var (name, folder) in CloudFolders)
            if ((tab.Path + "\\").StartsWith(Path.Combine(user, folder) + "\\", StringComparison.OrdinalIgnoreCase)) return (IconCloud, name);
        string root = Path.GetPathRoot(tab.Path) ?? "";
        if (_drives.Find(d => d.Root.Equals(root, StringComparison.OrdinalIgnoreCase)) is not { } drive) return (root.StartsWith(@"\\", StringComparison.Ordinal) ? IconNetwork : IconDisk, root.TrimEnd('\\'));
        return (DriveIcon(drive.Type), $"{drive.Letter} {drive.Label}".Trim());
    }

    /// <summary>Everything that names the folder of the folded panel.</summary>
    private void ShowStrip()
    {
        if (_folded is { } side)
        {
            var tab = Tab(side);
            string name = FolderName(side);
            var (icon, disk) = DiskOf(tab);
            int tabs = (side ? _leftTabs : _rightTabs).Count;
            StripPlace.Data = Geometry.Parse(icon);
            StripName.Show(name, string.Join("   ", new[] { disk == name || disk.TrimEnd('\\') == name.TrimEnd('\\') ? "" : disk, tabs > 1 ? T("Tabs: {0}", tabs) : "" }.Where(x => x.Length > 0)));
            FoldStrip.ToolTip = $"{ArchivePlace.Shown(tab.Path)}\n{ShowKeys("Shift+F9")}";
            System.Windows.Automation.AutomationProperties.SetName(FoldStrip, T("Expand Panel {0}", name));
            if (HintBorder.Tag is string told && told != name) HideHint();
        }
        FitTargets();
    }

    /// <summary>Behind "Copy" and "Move" in the row of function keys.</summary>
    private readonly List<NameLine> _targets = new();

    /// <summary>The name of the folder gets shorter when the row is narrow and gives way at last, never the names of the keys.</summary>
    private void FitTargets()
    {
        foreach (var target in _targets) target.Visibility = Visibility.Collapsed;
        if (_folded is not { } side || KeyBar.ActualWidth == 0) return;
        KeyBar.UpdateLayout();
        double room = (KeyBar.ActualWidth - KeyBar.Children.Cast<UIElement>().Sum(key => key.DesiredSize.Width)) / _targets.Count - 60; // some of it stays between the keys
        if (room < 60) return;
        foreach (var target in _targets)
        {
            target.Show("→ " + FolderName(side));
            target.MaxWidth = Math.Min(160, room);
            target.Visibility = Visibility.Visible;
        }
    }

    /// <summary>Files have come to the folded panel, where nobody can see them.</summary>
    private async void TellArrived(string folder, int count, bool isMove)
    {
        if (count == 0 || _folded is not { } side || !Tab(side).Path.TrimEnd('\\').Equals(folder.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return;
        ShowToast(T(isMove ? "Moved to {0}: {1}" : "Copied to {0}: {1}", FolderName(side), count));
        FoldStrip.SetResourceReference(BorderBrushProperty, "AccentBlue");
        FoldStrip.SetResourceReference(BackgroundProperty, "BgSurfaceHover");
        await Task.Delay(500);
        FoldStrip.SetResourceReference(BorderBrushProperty, "BorderSubtle");
        FoldStrip.ClearValue(BackgroundProperty);
    }

    // ── The explanation next to the strip ──

    private void HideHint()
    {
        _hint++;
        HintBorder.Visibility = Visibility.Collapsed;
        HintBorder.Tag = null;
    }

    /// <summary>The first three times, and always when the panel may have been folded by a slip of the hand.</summary>
    private async void ShowHintAsync(bool side, bool isDragged)
    {
        if (_foldHints >= FoldHints && !isDragged) return;
        _foldHints = Math.Min(FoldHints, _foldHints + 1);
        string name = FolderName(side);
        TxtHint.Text = T("The panel “{0}” is folded to this strip.", name);
        TxtHintMore.Text = T("Click the strip or press Shift+F9 to bring it back.").Replace("Shift+F9", ShowKeys("Shift+F9"));
        BtnHintUndo.Content = T("Undo");
        BtnHintUndo.Visibility = isDragged ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetColumn(HintBorder, side ? 4 : _showPreviewPane ? 6 : 2);
        HintBorder.HorizontalAlignment = side || _showPreviewPane ? System.Windows.HorizontalAlignment.Left : System.Windows.HorizontalAlignment.Right;
        HintBorder.Tag = name;
        int hint = ++_hint;
        await Task.Delay(180);
        if (hint != _hint) return;
        HintBorder.Visibility = Visibility.Visible;
        await Task.Delay(8000);
        if (hint == _hint) HideHint();
    }

    private void BtnHintUndo_Click(object sender, RoutedEventArgs e) => Unfold();
}
