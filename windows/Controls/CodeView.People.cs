using System;
using System.Globalization;
using System.Windows;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Point = System.Windows.Point;
using ToolTip = System.Windows.Controls.ToolTip;

namespace MarGibFiles.Controls;

/// <summary>The column with the people who changed the lines.</summary>
internal sealed partial class CodeView
{
    private const int PeopleCells = 14; // two letters, a gap, the date and a gap

    private GitBlame? _people;
    private ToolTip? _tip;
    private DispatcherTimer? _tipWait;
    private int _tipLine = -1;

    /// <summary>A line of the column, or an identifier in an output, was clicked; tells the commit.</summary>
    public event Action<string>? CommitWanted;

    public GitBlame? People
    {
        get => _people;
        set
        {
            if (_people == value) return;
            _people = value;
            HideTip();
            ForgetRows();
        }
    }

    private double PeopleWidth => _people == null || _diff != null ? 0 : Inset + PeopleCells * _cell;
    private GitCommit? CommitOf(int line) => _people != null && line >= 0 && line < _people.Lines.Count ? _people.Lines[line] : null;
    private int LineAt(double y) => (int)((y + _bar.Value) / _row) is var row && row >= 0 && row < RowCount ? LineOf(row).Line : -1;

    /// <param name="isFirst">The first row on the screen, which tells it again.</param>
    private void DrawPerson(DrawingContext dc, int line, bool isFirst, double y)
    {
        if (CommitOf(line) is not { } commit) return;
        var person = new GitPerson(commit.Author, commit.Email);
        var own = Theme(ThemeService.LaneColors[person.Color]);
        // Lines that were typed since then have moved the others
        if (_text.IsChanged) dc.PushOpacity(0.4);
        dc.DrawRectangle(own, null, new Rect(0, y, 3, _row));
        if (isFirst || CommitOf(line - 1)?.Id != commit.Id)
        {
            var name = new FormattedText(person.Initials, LocalizationService.Culture, System.Windows.FlowDirection.LeftToRight, _typeface, _size, own, _dip);
            dc.DrawText(name, new Point(Inset, y + (_row - name.Height) / 2));
            DrawPlain(dc, commit.Date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), Inset + 3 * _cell, y, Theme("TextSecondary"), false);
        }
        if (_text.IsChanged) dc.Pop();
    }

    private void PointAtPeople(Point at)
    {
        int line = at.X >= 0 && at.X < PeopleWidth ? LineAt(at.Y) : -1;
        if (line == _tipLine) return;
        HideTip();
        if (line < 0 || line >= _people!.Lines.Count) return;
        _tipLine = line;
        if (_tipWait == null)
        {
            _tipWait = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(450) };
            _tipWait.Tick += (_, _) => ShowTip();
        }
        _tipWait.Start();
    }

    private void ShowTip()
    {
        _tipWait!.Stop();
        if (!IsMouseOver || _tipLine < 0) return;
        _tip ??= new ToolTip { PlacementTarget = this, Placement = PlacementMode.Mouse, MaxWidth = 520 };
        _tip.Content = CommitOf(_tipLine) is { } c ? $"{c.Subject}\n{c.Author} <{c.Email}>\n{c.Date:g}" : T("Not committed yet");
        _tip.IsOpen = true;
    }

    private void HideTip()
    {
        _tipWait?.Stop();
        _tipLine = -1;
        if (_tip != null) _tip.IsOpen = false;
    }

    protected override void OnMouseLeave(System.Windows.Input.MouseEventArgs e) { base.OnMouseLeave(e); HideTip(); }

    private bool ClickPerson(Point at)
    {
        if (at.X >= PeopleWidth) return false;
        HideTip();
        if (CommitOf(LineAt(at.Y)) is { } commit) CommitWanted?.Invoke(commit.Id);
        return true;
    }
}
