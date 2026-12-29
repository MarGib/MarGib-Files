using System;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Threading;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>What was done just now, and the way back.</summary>
internal sealed partial class GitWindow
{
    private readonly Border _note = new() { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(14, 7, 8, 7), Margin = new Thickness(12), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Visibility = Visibility.Collapsed };
    private readonly TextBlock _noteText = Ui.Text("", size: 13);
    private readonly DispatcherTimer _noteTime = new();
    private Button _noteBack = null!;

    /// <summary>The last operation, as Git has told it.</summary>
    private (GitPoint Step, GitWay Way)? _last;

    private void MakeNote()
    {
        _noteBack = Ui.Button(this, "", () => _ = UndoAsync());
        (_noteBack.MinWidth, _noteBack.Padding, _noteBack.Margin) = (0, new Thickness(11, 4, 11, 5), new Thickness(14, 0, 0, 0));
        _noteText.VerticalAlignment = VerticalAlignment.Center;
        _noteText.Margin = new Thickness(0, 0, 6, 1);
        AutomationProperties.SetLiveSetting(_noteText, AutomationLiveSetting.Polite);
        var line = new DockPanel();
        DockPanel.SetDock(_noteBack, Dock.Right);
        line.Children.Add(_noteBack);
        line.Children.Add(_noteText);
        _note.Child = line;
        _note.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        _note.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        System.Windows.Controls.Panel.SetZIndex(_note, 5);
        _noteTime.Tick += (_, _) => HideNote();
        Closed += (_, _) => _noteTime.Stop();
    }

    private void HideNote()
    {
        _noteTime.Stop();
        _note.Visibility = Visibility.Collapsed;
    }

    public void Say(string text) => Say(text, null, 6);

    /// <summary>With a button that takes it back.</summary>
    private void SayDone(string text) => Say(text, T("Undo"), 10);

    private void Say(string text, string? back, int seconds)
    {
        _noteText.Text = text;
        _noteBack.Content = back;
        _noteBack.Visibility = back == null ? Visibility.Collapsed : Visibility.Visible;
        _note.Visibility = Visibility.Visible;
        UIElementAutomationPeer.CreatePeerForElement(_noteText)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        _noteTime.Stop();
        _noteTime.Interval = TimeSpan.FromSeconds(seconds);
        _noteTime.Start();
    }

    private MenuItem? UndoItem()
    {
        if (_last is not var (step, way) || way == GitWay.Sent) return null;
        var item = GitMenu.Item(way == GitWay.Broken ? T("Return to the State Before") : T("Undo: {0}", NameOf(step.Operation)), () => _ = UndoAsync());
        item.InputGestureText = MainWindow.ShowKeys("Ctrl+Z");
        return item;
    }

    private void SetLast((GitPoint, GitWay)? last)
    {
        bool wasBroken = _last?.Way == GitWay.Broken;
        _last = last;
        // An unfinished merge or something like it has its own ways out
        if (_last?.Way == GitWay.Broken && !wasBroken && _state.Place.Unfinished == null && IsEnabled) Say(T("The last operation was interrupted."), T("Return to the State Before"), 60);
    }

    /// <summary>Takes the last operation back. What it is, is asked anew, because another program may have been here.</summary>
    private async Task UndoAsync()
    {
        if (!IsEnabled) return;
        HideNote();
        IsEnabled = false;
        GitPoint? step = null;
        var way = GitWay.Free;
        string? words = null;
        bool isDone;
        try
        {
            isDone = await GitService.WorkAsync(this, _state, (r, _, _) =>
            {
                step = r.LastStep();
                if (step == null) return;
                way = r.WayBack(step);
                if (way is GitWay.Free or GitWay.Broken) words = r.Undo(step, way);
            });
        }
        finally { IsEnabled = true; }
        if (!isDone) return;
        if (step == null) Say(T("There is nothing to undo."));
        else if (way == GitWay.Sent) Say(T("It is already on the server, so it cannot be undone."));
        else if (way == GitWay.Changed) Say(T("Something has changed since then, so it is not undone automatically."));
        else
        {
            if (words != null) _message.Text = MessageText is { Length: > 0 } typed ? words + "\n\n" + typed : words;
            Say(T("Undone: {0}", NameOf(step.Operation)));
        }
    }

    /// <summary>An operation after "Undo: ".</summary>
    private static string NameOf(GitOperation operation) => T(operation switch
    {
        GitOperation.Commit => "commit|undo", GitOperation.Amend => "correction of a commit|undo", GitOperation.Pull => "pull|undo", GitOperation.Merge => "merge|undo",
        GitOperation.Rebase => "moving a branch|undo", GitOperation.Tidy => "tidying up commits|undo", GitOperation.Revert => "safe undoing|undo", GitOperation.Move => "copying commits|undo",
        GitOperation.DeleteBranch => "deleting a branch|undo", GitOperation.DeleteTag => "deleting a tag|undo", GitOperation.DropStash => "deleting changes put aside|undo", _ => "a typed command|undo"
    });
}
