using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Threading;
using MarGibFiles.Models;
using Point = System.Windows.Point;

namespace MarGibFiles.Controls;

/// <summary>Describes the file list to screen readers: only the rows on screen, so long folders stay fast.</summary>
internal sealed class FileListPeer : FrameworkElementAutomationPeer, ISelectionProvider
{
    private Dictionary<FileEntryItem, FileRowPeer> _rows = new();

    public FileListPeer(FileListView owner) : base(owner) { }

    internal FileListView List => (FileListView)Owner;

    protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.List;
    protected override string GetClassNameCore() => nameof(FileListView);
    protected override bool IsContentElementCore() => true;
    protected override bool IsControlElementCore() => true;
    public override object? GetPattern(PatternInterface pattern) => pattern == PatternInterface.Selection ? this : base.GetPattern(pattern);

    private List<AutomationPeer>? _children;
    private DispatcherTimer? _later;
    private bool _focusPending;

    protected override List<AutomationPeer> GetChildrenCore() => _children ??= DescribeRows();

    private List<AutomationPeer> DescribeRows()
    {
        var next = new Dictionary<FileEntryItem, FileRowPeer>();
        var result = new List<AutomationPeer>();
        var (first, last) = List.VisibleRows;
        for (int i = first; i <= last; i++)
        {
            var it = List.Items[i];
            if (!_rows.TryGetValue(it, out var peer)) peer = new FileRowPeer(this, it);
            peer.Index = i;
            next[it] = peer;
            result.Add(peer);
        }
        _rows = next;
        return result;
    }

    /// <summary>
    /// Other rows are on screen. Many programs, not only screen readers, listen to these descriptions, and
    /// making them during every scroll step costs five times more than drawing, so they wait for a pause.
    /// </summary>
    internal void RowsChanged()
    {
        if (_later == null)
        {
            _later = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(250) };
            _later.Tick += (_, _) =>
            {
                _later.Stop();
                _children = DescribeRows();
                ResetChildrenCache(); // a list that was asked about while it was empty would stay empty
                if (_focusPending) ReportFocus();
            };
        }
        _later.Stop();
        _later.Start();
    }

    internal void ReportFocus()
    {
        _focusPending = false;
        if (!ListenerExists(AutomationEvents.AutomationFocusChanged) || !List.IsKeyboardFocusWithin) return;
        int i = List.SelectedIndex;
        if (i < 0 || i >= List.Items.Count) return;
        if (_rows.TryGetValue(List.Items[i], out var peer)) peer.RaiseAutomationEvent(AutomationEvents.AutomationFocusChanged);
        else _focusPending = true;
    }

    internal IRawElementProviderSimple Provider(AutomationPeer peer) => ProviderFromPeer(peer);

    IRawElementProviderSimple[] ISelectionProvider.GetSelection() =>
        List.SelectedItems.Where(_rows.ContainsKey).Select(x => ProviderFromPeer(_rows[x])).ToArray();
    bool ISelectionProvider.CanSelectMultiple => true;
    bool ISelectionProvider.IsSelectionRequired => false;
}

internal sealed class FileRowPeer : AutomationPeer, ISelectionItemProvider, IInvokeProvider
{
    private readonly FileListPeer _parent;
    private readonly FileEntryItem _item;

    public FileRowPeer(FileListPeer parent, FileEntryItem item)
    {
        _parent = parent;
        _item = item;
    }

    public int Index { get; set; }

    public override object? GetPattern(PatternInterface pattern) =>
        pattern is PatternInterface.SelectionItem or PatternInterface.Invoke ? this : null;

    protected override Rect GetBoundingRectangleCore()
    {
        var r = _parent.List.RowRect(Index);
        if (r.IsEmpty || PresentationSource.FromVisual(_parent.List) == null) return Rect.Empty;
        return new Rect(_parent.List.PointToScreen(r.TopLeft), _parent.List.PointToScreen(r.BottomRight));
    }

    protected override Point GetClickablePointCore()
    {
        var r = GetBoundingRectangleCore();
        return r.IsEmpty ? new Point(double.NaN, double.NaN) : new Point(r.X + r.Width / 2, r.Y + r.Height / 2);
    }

    protected override void SetFocusCore()
    {
        _parent.List.Focus();
        _parent.List.SelectedItem = _item;
    }

    protected override string GetNameCore() => _item.IsParentEntry ? Services.LocalizationService.T("Parent Folder") : _item.Name;
    protected override string GetItemStatusCore()
    {
        var (sign, isIgnored) = _item.IsParentEntry ? default : _parent.List.GitMarks?.Invoke(_item) ?? default;
        string git = sign is { } known ? ", " + Services.GitService.WordFor(known) : isIgnored ? ", " + Services.LocalizationService.T("ignored|Git") : "";
        var (way, isSkipped) = _item.IsParentEntry ? default : _parent.List.SiteMarks?.Invoke(_item) ?? default;
        string site = isSkipped ? "Left Out" : way switch { Websites.WebWay.Up => "To Send", Websites.WebWay.Down => "Newer on the Server", Websites.WebWay.Both => "Changed Here and There", _ => "" };
        if (site.Length > 0) git += ", " + Services.LocalizationService.T(site);
        return $"{_item.SizeDisplay}, {_item.ModifiedDisplay}{git}";
    }
    protected override string GetItemTypeCore() => _item.FileKind;
    protected override string GetClassNameCore() => "FileRow";
    protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.ListItem;
    protected override bool IsOffscreenCore() => _parent.List.RowRect(Index).IsEmpty;
    protected override bool HasKeyboardFocusCore() => _parent.List.IsKeyboardFocusWithin && _parent.List.SelectedIndex == Index;
    protected override bool IsKeyboardFocusableCore() => true;
    protected override bool IsEnabledCore() => _parent.List.IsEnabled;
    protected override bool IsContentElementCore() => true;
    protected override bool IsControlElementCore() => true;
    protected override bool IsPasswordCore() => false;
    protected override bool IsRequiredForFormCore() => false;
    protected override List<AutomationPeer>? GetChildrenCore() => null;
    protected override AutomationPeer? GetLabeledByCore() => null;
    protected override AutomationOrientation GetOrientationCore() => AutomationOrientation.None;
    protected override string GetAcceleratorKeyCore() => "";
    protected override string GetAccessKeyCore() => "";
    protected override string GetAutomationIdCore() => "";
    protected override string GetHelpTextCore() => "";

    void ISelectionItemProvider.Select() => _parent.List.SelectedItem = _item;
    void ISelectionItemProvider.AddToSelection() => _parent.List.SetSelected(_item, true);
    void ISelectionItemProvider.RemoveFromSelection() => _parent.List.SetSelected(_item, false);
    bool ISelectionItemProvider.IsSelected => _parent.List.IsSelected(_item);
    IRawElementProviderSimple ISelectionItemProvider.SelectionContainer => _parent.Provider(_parent);

    void IInvokeProvider.Invoke() =>
        _parent.List.Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => _parent.List.Activate(_item)));
}
