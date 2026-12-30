using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Backups;
using MarGibFiles.Models;
using MarGibFiles.Services;
using MarGibFiles.Websites;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ListBox = System.Windows.Controls.ListBox;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

internal enum BackupView { ToCopy, ChangedThere, DeletedHere, OnlyThere, Versions, LeftOut }

/// <summary>What a backup would do and what it has done: every file with its state in every cloud. One window for each backup.</summary>
internal sealed class BackupWindow : Window
{
    /// <summary>Longer files are not compared side by side.</summary>
    private const long MostText = 5L << 20;
    private static readonly TimeSpan Aged = TimeSpan.FromDays(30);

    private static readonly (BackupView Page, string Glyph, string Title)[] Pages =
    {
        (BackupView.ToCopy, "\uE74A", "To Copy"), (BackupView.ChangedThere, "\uE7BA", "Changed There"), (BackupView.DeletedHere, "\uE74D", "Deleted Here"),
        (BackupView.OnlyThere, "\uE753", "Only in the Cloud"), (BackupView.Versions, "\uE81C", "Earlier Versions"), (BackupView.LeftOut, "\uE71C", "Left Out")
    };

    private readonly MainWindow _main;
    private readonly BackupState _state;
    private readonly TextBlock _name = Ui.Text("", size: 16, bold: true), _when = Ui.Text("", "TextSecondary", 12), _warning = Ui.Text(""), _count = Ui.Text("", "TextSecondary"), _totals = Ui.Text(""), _note = Ui.Note(""), _empty = Ui.Note(""), _about = Ui.Note("");
    private readonly Border _warningBar;
    private readonly Button _check;
    private readonly Button[] _rows, _answers, _acts;
    private readonly CheckBox _all = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Action<bool?> _showAll;
    private readonly StackPanel _clouds = new() { Margin = new Thickness(8, 4, 4, 0) };
    private readonly DockPanel _top = new() { Margin = new Thickness(8, 4, 8, 6) };
    private readonly GitRow _head = new() { Margin = new Thickness(0, 0, 0, 2) };
    private readonly ListBox _files = GitRow.List(T("Files"));
    private readonly Dictionary<string, bool> _decided = new(StringComparer.Ordinal);
    private List<(int Cloud, BackupStamp Stamp)>? _versions;
    private BackupSurvey? _shown;
    private BackupView _page;
    private bool _isFilling, _isReading;

    public BackupWindow(MainWindow main, BackupState state)
    {
        (_main, _state, Owner) = (main, state, main);
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var area = SystemParameters.WorkArea;
        (MinWidth, MinHeight, Width, Height) = (Math.Min(820, area.Width), Math.Min(540, area.Height), Math.Min(1120, area.Width), Math.Min(700, area.Height));
        SetResourceReference(FontFamilyProperty, "TextFont");
        SetResourceReference(BackgroundProperty, "BgCard");
        SetResourceReference(ForegroundProperty, "TextPrimary");
        ThemeService.UseDialogColors(this);
        Button Make(string title, Action action)
        {
            var b = Ui.Button(this, title, action);
            (b.MinWidth, b.IsDefault, b.Padding) = (0, false, new Thickness(13, 6, 13, 7));
            return b;
        }

        // ── The top row ──

        (_name.TextWrapping, _name.TextTrimming, _name.MaxWidth, _name.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, 330, VerticalAlignment.Center);
        var pill = new Border { Child = _when, CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1), Padding = new Thickness(11, 2, 11, 3), Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        pill.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        var left = new StackPanel { Orientation = Orientation.Horizontal, Children = { _name, pill } };
        _check = Make("", () => { if (_state.IsLooking) _state.CancelLook(); else _ = LookAsync(); });
        Button more = null!;
        more = Make(T("More") + " ▾", () =>
        {
            var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = more, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
            _main.FillBackupMenu(menu, _state, this);
            menu.IsOpen = true;
        });
        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in new[] { _check, Make(T("Restore…"), Restore), more }) right.Children.Add(b);
        var top = new DockPanel { Margin = new Thickness(16, 12, 16, 10), Height = 34 };
        DockPanel.SetDock(right, Dock.Right);
        top.Children.Add(right);
        top.Children.Add(left);

        _answers = new[] { Make("", () => Answer(0)), Make("", () => Answer(1)) };
        var answers = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in _answers) answers.Children.Add(b);
        DockPanel.SetDock(answers, Dock.Right);
        _warning.VerticalAlignment = VerticalAlignment.Center;
        _warningBar = new Border { Child = new DockPanel { Children = { answers, _warning } }, Padding = new Thickness(14, 7, 10, 8), Margin = new Thickness(16, 0, 16, 8), CornerRadius = new CornerRadius(7), Visibility = Visibility.Collapsed };
        _warningBar.SetResourceReference(Border.BackgroundProperty, "CmpDiffBg");

        // ── The left column ──

        var column = new DockPanel();
        var pages = new StackPanel();
        Border Line()
        {
            var line = new Border { Height = 1, Margin = new Thickness(0, 8, 0, 9) };
            line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
            return line;
        }
        _rows = Pages.Select(p => Ui.NavigationRow(this, () => Open(p.Page))).ToArray();
        for (int i = 0; i < _rows.Length; i++)
        {
            _rows[i].ToolTip = MainWindow.ShowKeys("Ctrl+" + (i + 1));
            if (Pages[i].Page == BackupView.Versions) pages.Children.Add(Line());
            pages.Children.Add(_rows[i]);
        }
        pages.Children.Add(Line());
        _about.Margin = new Thickness(8, 8, 4, 4);
        DockPanel.SetDock(pages, Dock.Top);
        DockPanel.SetDock(_about, Dock.Bottom);
        foreach (UIElement part in new UIElement[] { pages, _about, new ScrollViewer { Content = _clouds, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false } }) column.Children.Add(part);

        // ── The list ──

        // The names over the columns stay over them, with a bar for scrolling or without one
        ScrollViewer.SetVerticalScrollBarVisibility(_files, ScrollBarVisibility.Visible);
        _files.LayoutUpdated += (_, _) => PlaceHead();
        _files.SelectionChanged += (_, _) => { if (!_isFilling) ShowActs(); };
        _files.AddHandler(GitRow.ToggledEvent, new RoutedEventHandler((_, e) => { if ((e.OriginalSource as FrameworkElement)?.DataContext is BackupItem item) Decide(new[] { item }, item.IsChosen); }));
        _files.MouseDoubleClick += (_, e) => { if (Ui.RowAt(e) is BackupItem) { if (_page == BackupView.Versions) Restore(); else _ = ShowBesideAsync(); } };
        _files.ContextMenu = new System.Windows.Controls.ContextMenu();
        _files.ContextMenuOpening += (_, e) => { if (!FillMenu(_files.ContextMenu, false)) e.Handled = true; };
        AutomationProperties.SetName(_all, T("Select All"));
        _showAll = Ui.OnTurned(_all, on => Decide(Items, on));
        (_count.VerticalAlignment, _count.Margin) = (VerticalAlignment.Center, new Thickness(8, 0, 0, 0));
        foreach (UIElement part in new UIElement[] { _all, _count }) _top.Children.Add(part);
        (_empty.HorizontalAlignment, _empty.VerticalAlignment, _empty.TextAlignment, _empty.Margin) = (HorizontalAlignment.Center, VerticalAlignment.Center, TextAlignment.Center, new Thickness(20));
        _acts = Enumerable.Range(0, 3).Select(n => Make("", () => Act(n))).ToArray();
        var acts = new WrapPanel { Margin = new Thickness(-8, 4, 0, 0) };
        foreach (var act in _acts) { act.Margin = new Thickness(8, 4, 0, 0); acts.Children.Add(act); }
        _totals.Margin = new Thickness(0, 0, 0, 3);
        var below = new StackPanel { Margin = new Thickness(8, 8, 8, 4), Children = { _totals, _note, acts } };
        var middle = new DockPanel();
        DockPanel.SetDock(_top, Dock.Top);
        DockPanel.SetDock(_head, Dock.Top);
        DockPanel.SetDock(below, Dock.Bottom);
        foreach (UIElement part in new UIElement[] { _top, _head, below, new Grid { Children = { _files, _empty } } }) middle.Children.Add(part);

        var body = new Grid { Margin = new Thickness(16, 0, 16, 14) };
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(244) });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        body.ColumnDefinitions.Add(new ColumnDefinition());
        var (leftCard, middleCard) = (Ui.Card(column), Ui.Card(middle));
        Grid.SetColumn(middleCard, 2);
        body.Children.Add(leftCard);
        body.Children.Add(middleCard);
        var root = new DockPanel();
        foreach (var part in new UIElement[] { top, _warningBar }) { DockPanel.SetDock(part, Dock.Top); root.Children.Add(part); }
        root.Children.Add(body);
        Content = root;

        PreviewKeyDown += OnKey;
        _state.Changed += ShowAll;
        Closed += (_, _) => _state.Changed -= ShowAll;
        ShowAll();
        Loaded += (_, _) => { if (!_state.IsLooking && _state.Run == null) _ = LookAsync(); };
    }

    private IEnumerable<BackupItem> Items => _files.Items.OfType<BackupItem>().Where(i => i.HasBox);
    private List<BackupRow> Chosen => Items.Where(i => i.IsChosen).Select(i => i.Row!).ToList();
    private BackupRow? Current => (_files.SelectedItem as BackupItem)?.Row;

    /// <summary>For decisions: what is checked, or else the row with the cursor.</summary>
    private List<BackupRow> Meant => Chosen is { Count: > 0 } chosen ? chosen : Current is { } row ? new() { row } : new();

    private async Task LookAsync()
    {
        _versions = null;
        await _state.LookAsync();
        if (_page == BackupView.Versions) _ = ReadVersionsAsync();
    }

    public void Open(BackupView page)
    {
        _page = page;
        _shown = null;
        if (page == BackupView.Versions && _versions == null) _ = ReadVersionsAsync();
        ShowAll();
        Ui.FocusRow(_files);
    }

    private async Task ReadVersionsAsync()
    {
        if (_isReading) return;
        _isReading = true;
        try
        {
            _versions = await _state.DoAsync((plan, _) => plan.Targets.SelectMany((t, n) =>
            {
                try { return BackupPast.Measured(plan, t, CancellationToken.None).Select(s => (n, s)).ToList(); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return new List<(int, BackupStamp)>(); } // this cloud is not there now
            }).OrderByDescending(v => v.Item2.At).ThenBy(v => v.Item1).ToList());
        }
        finally { _isReading = false; }
        _shown = null;
        ShowAll();
    }

    // ── What is shown ──

    private static BackupView? PageOf(BackupGroup group) => group switch
    {
        BackupGroup.ToCopy => BackupView.ToCopy, BackupGroup.ChangedThere => BackupView.ChangedThere, BackupGroup.DeletedHere => BackupView.DeletedHere, BackupGroup.OnlyThere => BackupView.OnlyThere, _ => null
    };

    private int CountOf(BackupView page) => page == BackupView.Versions ? _versions?.Count ?? 0 : _state.Survey is not { } s ? 0 : page switch
    {
        BackupView.LeftOut => s.Skipped.Count + s.Closed.Count + s.Links.Count + s.OnlyInCloud.Count + s.Refused.Count,
        _ => s.Rows.Count(r => PageOf(r.Group) == page)
    };

    private void ShowAll()
    {
        var plan = _state.Plan;
        Title = T("Backup “{0}”", plan.Name);
        (_name.Text, _name.ToolTip) = (plan.Name, string.Join("\n", plan.Sources.Select(s => s.Path)));
        _when.Text = T(plan.IsPaused ? "Paused" : plan.When switch { BackupWhen.ByHand => "By hand", BackupWhen.Daily => "Every day", _ => "After changes" });
        (_check.Content, _check.IsEnabled) = (T(_state.IsLooking ? "Cancel" : "Check the Clouds"), _state.Run == null);
        ShowWarning();
        ShowClouds();
        for (int i = 0; i < Pages.Length; i++)
        {
            var (page, glyph, title) = Pages[i];
            int count = CountOf(page);
            Ui.FillNavigation(_rows[i], glyph, T(title), count > 0 ? count.ToString("N0") : "", page == _page);
            _rows[i].Visibility = count > 0 || page is BackupView.ToCopy or BackupView.Versions || page == _page ? Visibility.Visible : Visibility.Collapsed;
        }
        Fill();
        ShowCount();
    }

    private bool IsEmptied => _state.Survey?.Clouds.Contains(BackupStop.Emptied) == true;
    private bool AsksAboutSecrets => _state.Survey is { Secrets.Count: > 0, Alarm: null } && _state.Plan.CopiesSecrets == null;

    private void ShowWarning()
    {
        string text = _state.Problem.Length > 0 ? _state.Problem : _state.AlarmText;
        if (text.Length == 0) text = _state.WaitText;
        bool asks = text.Length == 0 && AsksAboutSecrets;
        if (asks)
        {
            var secrets = _state.Survey!.Secrets;
            text = T("These files may hold passwords: {0}.", string.Join(", ", secrets.Take(3).Select(WebNames.NameOf)) + (secrets.Count > 3 ? $" + {secrets.Count - 3:N0}" : "")) + " "
                + T(_state.Plan.IsEncrypted ? "In the cloud they will be encrypted." : "In the cloud everybody who gets into the account could read them.");
        }
        if (text.Length == 0) text = string.Join("\n", _state.Plan.Targets.Select((t, n) => (t.Name, State: _state.StandingOf(n))).Where(s => s.State.IsBad).Select(s => $"{s.Name}: {s.State.About}").Distinct());
        (_warning.Text, _warningBar.Visibility) = (text, text.Length > 0 ? Visibility.Visible : Visibility.Collapsed);
        bool isEmptied = !asks && _state.Problem.Length == 0 && _state.Survey?.Alarm == null && IsEmptied;
        (_answers[0].Content, _answers[0].Visibility) = (T(isEmptied ? "Copy Everything Again" : "Copy Them"), asks || isEmptied ? Visibility.Visible : Visibility.Collapsed);
        (_answers[1].Content, _answers[1].Visibility) = (T("Leave Them Out"), asks ? Visibility.Visible : Visibility.Collapsed);
    }

    private void Answer(int n)
    {
        if (AsksAboutSecrets) BackupService.Put(_state.Plan.With(copiesSecrets: n == 0));
        else if (IsEmptied)
        {
            if (!DialogsService.ShowConfirm(this, T("Copy Everything Again"), T("If you have deleted the copy in the cloud yourself, the program makes a new one. Otherwise look first whether the program of the cloud is signed in to the right account."), yes: T("Copy Everything Again"), enterCancels: true)) return;
            var emptied = Enumerable.Range(0, _state.Plan.Targets.Count).Where(i => _state.Survey!.Clouds[i] == BackupStop.Emptied).ToList();
            _ = AgainAsync();
            async Task AgainAsync()
            {
                await _state.DoAsync((_, books) => { foreach (int i in emptied) BackupCopy.Forget(books[i]); return true; });
                await LookAsync();
            }
            return;
        }
        _ = LookAsync();
    }

    private void ShowClouds()
    {
        _clouds.Children.Clear();
        for (int n = 0; n < _state.Plan.Targets.Count; n++)
        {
            var state = _state.StandingOf(n);
            var name = Ui.Text(_state.Plan.Targets[n].Name, bold: true);
            (name.TextWrapping, name.TextTrimming, name.ToolTip) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, _state.Plan.PathThere(_state.Plan.Targets[n], ""));
            var word = Ui.Text(state.Sign + " " + state.Word, state.Color, 12);
            (word.Margin, word.ToolTip) = (new Thickness(0, 0, 0, 8), state.About.Length > 0 ? state.About : null);
            AutomationProperties.SetHelpText(word, state.About);
            _clouds.Children.Add(name);
            _clouds.Children.Add(word);
        }
        var lines = new List<string>();
        if (_state.Survey is { } survey) lines.Add(T("Files without changes: {0}", survey.Same.ToString("N0")));
        if (_state.Diary.Last(_state.Plan) is { Ticks: > 0 } last) lines.Add(T("Last copy: {0}", Ui.When(last)));
        _about.Text = string.Join("\n", lines);
    }

    /// <summary>The list is made again only when there is something new to show, so that the cursor stays.</summary>
    private void Fill()
    {
        var survey = _state.Survey;
        bool isNew = survey == null || survey != _shown || _files.ItemsSource == null;
        if (isNew)
        {
            _shown = survey;
            var list = new List<object>();
            void Group(string title, IEnumerable<string> paths)
            {
                bool isFirst = true;
                foreach (string path in paths.OrderBy(p => p, StringComparer.CurrentCultureIgnoreCase))
                {
                    if (isFirst) list.Add(new SiteHeading { Title = title });
                    isFirst = false;
                    list.Add(new BackupItem { Path = path });
                }
            }
            switch (_page)
            {
                case BackupView.Versions:
                    foreach (var (cloud, stamp) in _versions ?? new())
                        list.Add(new BackupItem { Path = Ui.When(stamp.At) + "  •  " + _state.Plan.Targets[cloud].Name, Note = T("files: {0}", stamp.Files.ToString("N0")) + ", " + FileEntryItem.FormatBytes(stamp.Size), Version = (cloud, stamp) });
                    break;
                case BackupView.LeftOut when survey != null:
                    Group(T("Only in the Cloud"), survey.OnlyInCloud);
                    Group(T("Folders that cannot be read"), survey.Closed.Except(survey.Secrets));
                    if (_state.Plan.CopiesSecrets != true) Group(T("May hold passwords or keys"), survey.Secrets);
                    foreach (var refused in survey.Refused.Select(r => r.Split('\t')).GroupBy(r => r.Last())) Group(T("Names that {0} does not take", refused.Key), refused.Select(r => r[0]));
                    Group(T("Links that are not copied"), survey.Links);
                    Group(T("Left out by the rules"), survey.Skipped);
                    break;
                default:
                    foreach (var row in (survey?.Rows ?? new()).Where(r => PageOf(r.Group) == _page))
                        list.Add(new BackupItem
                        {
                            Path = row.Path, Row = row, HasBox = true, Note = FileEntryItem.FormatBytes(row.Here?.Size ?? row.Cells.Max(c => c?.There?.Size) ?? 0),
                            IsChosen = _decided.TryGetValue(row.Path, out bool chosen) ? chosen : _page == BackupView.ToCopy,
                            Cells = Enumerable.Range(0, row.Cells.Length).Select(n => BackupItem.CellOf(survey!, row, n)).ToArray()
                        });
                    break;
            }
            string? selected = (_files.SelectedItem as BackupItem)?.Path;
            _isFilling = true;
            _files.ItemsSource = list;
            _files.SelectedItem = list.OfType<BackupItem>().FirstOrDefault(i => i.Path == selected) ?? list.OfType<BackupItem>().FirstOrDefault();
            _isFilling = false;
            _head.DataContext = new BackupHead { Names = _state.Plan.Targets.Select(t => t.Name).ToList() };
        }
        _head.Visibility = Items.Any() ? Visibility.Visible : Visibility.Collapsed;
        _empty.Text = _files.Items.Count > 0 ? "" : _state.IsLooking ? _state.LookText : T(_page switch
        {
            BackupView.Versions when _versions == null => "Reading…", BackupView.Versions => "There are no earlier versions yet.", _ when survey == null => "The clouds were not checked.", BackupView.ToCopy => survey!.IsCopied ? "Everything is copied." : "There is nothing more to copy now.", _ => "There is nothing here."
        });
    }

    private void PlaceHead()
    {
        if (_head.Visibility != Visibility.Visible || FirstRow(_files) is not { ActualWidth: > 0 } row) return;
        double left = row.TranslatePoint(new System.Windows.Point(), _files).X, right = Math.Max(0, _files.ActualWidth - left - row.ActualWidth);
        if (Math.Abs(_head.Margin.Left - left) > 0.5 || Math.Abs(_head.Margin.Right - right) > 0.5) _head.Margin = new Thickness(left, 0, right, 2);

        static GitRow? FirstRow(DependencyObject parent)
        {
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
                if (VisualTreeHelper.GetChild(parent, i) is var child && (child as GitRow ?? FirstRow(child)) is { } row) return row;
            return null;
        }
    }

    private void Decide(IEnumerable<BackupItem> items, bool on)
    {
        foreach (var item in items.ToList()) _decided[item.Path] = item.IsChosen = on;
        Ui.Redraw(_files);
        ShowCount();
    }

    private void ShowCount()
    {
        int count = Items.Count(i => i.IsChosen), all = Items.Count();
        _top.Visibility = all > 0 ? Visibility.Visible : Visibility.Collapsed;
        _count.Text = T("Chosen: {0} of {1}", count.ToString("N0"), all.ToString("N0"));
        _showAll(count == 0 ? false : count == all ? true : null);
        ShowActs();
    }

    private List<(int Cloud, BackupStamp Stamp)> Old => (_versions ?? new()).Where(v => DateTime.Now - v.Stamp.At > Aged).ToList();

    private void ShowActs()
    {
        var chosen = Chosen;
        bool hasRows = Items.Any(), hasChosen = chosen.Count > 0;
        string count = chosen.Count.ToString("N0");
        var old = Old;
        var titles = _page switch
        {
            BackupView.ToCopy => new[] { (T("Copy files: {0}", count), hasChosen), (T("Leave Out…"), hasRows) },
            BackupView.ChangedThere => new[] { (T("Replace with Mine"), hasRows), (T("Leave as It Is"), hasRows), (T("Show Differences"), CanDiffer(out _)) },
            BackupView.DeletedHere => new[] { (T("Move to earlier versions: {0}", count), hasChosen), (T("Restore…"), hasRows) },
            BackupView.OnlyThere => new[] { (T("Restore…"), hasRows) },
            BackupView.Versions when old.Count > 0 => new[] { (T("Restore…"), _files.SelectedItem != null), (T("Free up {0}: older than 30 days…", FileEntryItem.FormatBytes(old.Sum(o => o.Stamp.Size))), true) },
            BackupView.Versions => new[] { (T("Restore…"), _files.SelectedItem != null) },
            _ => new[] { (T("Change the List…"), true) }
        };
        bool isBusy = _state.IsLooking || _state.Run != null;
        for (int i = 0; i < _acts.Length; i++)
        {
            _acts[i].Visibility = i < titles.Length ? Visibility.Visible : Visibility.Collapsed;
            if (i < titles.Length) (_acts[i].Content, _acts[i].IsEnabled) = (titles[i].Item1, titles[i].Item2 && (!isBusy || _page == BackupView.LeftOut));
        }
        // Between two versions there is no usual answer
        _acts[0].Style = (Style)FindResource(_page is BackupView.ChangedThere or BackupView.DeletedHere ? "ActionButton" : "PrimaryButton");
        _totals.Text = _page != BackupView.ToCopy ? "" : string.Join("  •  ", _state.Plan.Targets.Select((t, n) => (t.Name, Rows: chosen.Where(r => r.Cells.ElementAtOrDefault(n)?.IsToCopy == true).ToList())).Where(x => x.Rows.Count > 0)
            .Select(x => $"{x.Name}: {T("files: {0}", x.Rows.Count.ToString("N0"))}, {FileEntryItem.FormatBytes(x.Rows.Sum(r => r.Here?.Size ?? 0))}"));
        _totals.Visibility = _totals.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _note.Text = T(_page switch
        {
            BackupView.ToCopy => "Replaced files go to the earlier versions. Nothing is deleted.",
            BackupView.ChangedThere => "Somebody has changed these files in the cloud. The ones from there go to the earlier versions.",
            BackupView.DeletedHere => "They stay in the clouds as long as you want. The program never deletes them by itself.",
            BackupView.OnlyThere => "Another computer or another person has put them there. They stay as they are.",
            BackupView.Versions => "They take space in your accounts. They are deleted only when you want it.",
            _ => "These files are not copied."
        });
    }

    // ── Doing it ──

    private void Act(int n)
    {
        if (_acts[n].Visibility != Visibility.Visible || !_acts[n].IsEnabled) return;
        switch (_page, n)
        {
            case (BackupView.ToCopy, 0): _ = CopyAsync(Chosen, c => c.IsToCopy); break;
            case (BackupView.ToCopy, _):
                var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = _acts[n], Placement = System.Windows.Controls.Primitives.PlacementMode.Top };
                if (FillMenu(menu, true)) menu.IsOpen = true;
                break;
            case (BackupView.ChangedThere, 0): _ = CopyAsync(Meant, c => c.IsToCopy || c.NeedsDecision && !c.IsRefused); break;
            case (BackupView.ChangedThere, 1): _ = LeaveAsync(Meant); break;
            case (BackupView.ChangedThere, _): _ = ShowBesideAsync(); break;
            case (BackupView.DeletedHere, 0): _ = RetireAsync(Chosen); break;
            case (BackupView.Versions, 1): _ = ClearAsync(); break;
            case (BackupView.LeftOut, _): _main.EditBackup(this, _state); break;
            default: Restore(); break;
        }
    }

    private static List<BackupTask> TasksOf(IEnumerable<BackupRow> rows, Func<BackupCell, bool> isMeant) => rows.SelectMany(r => Enumerable.Range(0, r.Cells.Length).Where(i => r.Cells[i] is { } c && isMeant(c)).Select(i => new BackupTask(r, i))).ToList();

    private async Task CopyAsync(List<BackupRow> rows, Func<BackupCell, bool> isMeant)
    {
        if (_state.Survey?.Alarm != null && !DialogsService.ShowConfirm(this, T("Copy in spite of the warning?"), _state.AlarmText, isDanger: true, yes: T("Copy"), enterCancels: true)) return;
        // The file is not here any more, so mine means none
        var gone = rows.Where(r => r.Here == null).ToList();
        if (gone.Count > 0 && !AskToRetire(gone)) return;
        if (!await _main.UnlockAsync(this, _state)) return;
        if (!_state.Plan.IsApproved) BackupService.Put(_state.Plan.With(isApproved: true));
        _decided.Clear();
        _versions = null;
        if (rows.Except(gone).ToList() is { Count: > 0 } here) await _main.RunBackupAsync(this, _state, TasksOf(here, isMeant));
        if (gone.Count > 0) await _main.RunBackupAsync(this, _state, TasksOf(gone, c => c.There != null), retires: true);
        if (_page == BackupView.Versions) _ = ReadVersionsAsync();
    }

    private bool AskToRetire(List<BackupRow> rows) => DialogsService.ShowConfirm(this, T("Move to earlier versions: {0}", rows.Count.ToString("N0")), MainWindow.Listed(rows.Select(r => r.Path)) + "\n\n" + T("They move from the copy to the earlier versions, in every cloud."), isDanger: true, yes: T("Move"), enterCancels: true);

    private async Task RetireAsync(List<BackupRow> rows)
    {
        if (rows.Count == 0 || !AskToRetire(rows)) return;
        _decided.Clear();
        _versions = null;
        await _main.RunBackupAsync(this, _state, TasksOf(rows, c => c.State == WebState.DeletedHere), retires: true);
    }

    /// <summary>The clouds keep their version until the file changes here again.</summary>
    private async Task LeaveAsync(List<BackupRow> rows)
    {
        try
        {
            await _state.DoAsync((plan, books) =>
            {
                var copy = new BackupCopy(plan, books, null, CancellationToken.None);
                foreach (var row in rows) copy.Leave(row);
                return true;
            });
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, T("Leave as It Is"), ex.Message, "⚠", "#F59E0B"); }
        await LookAsync();
    }

    private void Restore()
    {
        if (_page == BackupView.Versions && _files.SelectedItem is BackupItem { Version: var (cloud, stamp) }) { BackupRestoreWindow.Show(_main, this, _state, cloud, stamp.At, null); return; }
        // What is here no longer, or never was, is what the user looks at
        var rows = _page is BackupView.DeletedHere or BackupView.OnlyThere ? Meant : new();
        int first = rows.Count == 0 ? 0 : Math.Max(0, Array.FindIndex(rows[0].Cells, c => c?.There != null));
        BackupRestoreWindow.Show(_main, this, _state, first, null, rows.Count > 0 ? new HashSet<string>(rows.Select(r => r.Path)) : null);
    }

    private async Task ClearAsync()
    {
        var old = Old;
        string title = T("Delete earlier versions (files: {0}, {1})?", old.Sum(o => o.Stamp.Files).ToString("N0"), FileEntryItem.FormatBytes(old.Sum(o => o.Stamp.Size)));
        string list = MainWindow.Listed(old.Select(o => $"{_state.Plan.Targets[o.Cloud].Name}, {Ui.When(o.Stamp.At)}: {T("files: {0}", o.Stamp.Files.ToString("N0"))}"));
        if (!DialogsService.ShowConfirm(this, title, list + "\n\n" + T("These earlier versions cannot be brought back any more. The current copies stay."), isDanger: true, enterCancels: true)) return;
        try { await _state.DoAsync((plan, _) => { foreach (var cloud in old.GroupBy(o => o.Cloud)) BackupPast.Clear(plan, plan.Targets[cloud.Key], cloud.Select(c => c.Stamp), CancellationToken.None); return true; }); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, T("Earlier Versions"), ex.Message, "⚠", "#F59E0B"); }
        await ReadVersionsAsync();
    }

    // ── One file ──

    /// <param name="cloud">The first one that has something else than this computer.</param>
    private bool CanDiffer(out int cloud)
    {
        cloud = -1;
        if (Current is not { Here: { Size: <= MostText } } row) return false;
        cloud = Array.FindIndex(row.Cells, c => c is { There.Size: <= MostText } && c.State != WebState.Same);
        return cloud >= 0;
    }

    private async Task ShowBesideAsync()
    {
        if (!CanDiffer(out int cloud) || Current is not { } row || !await _main.UnlockAsync(this, _state)) return;
        var (plan, password) = (_state.Plan, _state.Password);
        try
        {
            var pair = await Ui.WaitAsync(this, T("Show Differences"), T("Reading…"), _ =>
            {
                string there = plan.PathThere(plan.Targets[cloud], row.Path);
                byte[] before;
                if (!plan.IsEncrypted) before = Read(there);
                else
                {
                    string open = Path.Combine(plan.OwnMemory, Path.GetRandomFileName());
                    try { Encryption.Decrypt(SafeCopy.Long(there), open, password!); before = File.ReadAllBytes(open); }
                    finally { File.Delete(open); }
                }
                return Tuple.Create(before, Read(plan.PathHere(row.Path)!));
            });
            if (pair == null) return;
            if (pair.Item1.Take(8000).Contains((byte)0) || pair.Item2.Take(8000).Contains((byte)0)) DialogsService.ShowInfo(this, T("Show Differences"), T("This is not a text, so the contents cannot be shown side by side."));
            else DiffWindow.Open(pair.Item1, pair.Item2, plan.Targets[cloud].Name, T("On this computer"));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.Cryptography.CryptographicException) { DialogsService.ShowInfo(this, T("Show Differences"), ex.Message, "⚠", "#F59E0B"); }

        static byte[] Read(string path)
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var all = new MemoryStream();
            file.CopyTo(all);
            return all.ToArray();
        }
    }

    private bool FillMenu(System.Windows.Controls.ContextMenu menu, bool onlyLeaving)
    {
        menu.Items.Clear();
        if (Current is not { } row) return false;
        void Add(string title, Action action)
        {
            var item = new MenuItem { Header = title.Replace("_", "__") };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        if (!onlyLeaving && CanDiffer(out _)) Add(T("Show Differences"), () => _ = ShowBesideAsync());
        if (row.Here == null) return menu.Items.Count > 0;
        // Rules fit from the folder that is copied, not from the folder of the copy
        string path = row.Path.Substring(row.Path.IndexOf('/') + 1), folder = WebNames.FolderOf(path), ending = Path.GetExtension(WebNames.NameOf(path));
        void Leave(string title, string shown, string rule) => Add(T(title, shown), () =>
        {
            BackupService.Put(_state.Plan.With(skip: new Skip(_state.Plan.Skip.Rules.Append(rule))));
            _ = LookAsync();
        });
        Leave("Leave Out This File: {0}", path, "/" + path);
        if (folder.Length > 0) Leave("Leave Out This Folder: {0}", folder, "/" + folder);
        if (ending.Length > 1) Leave("Leave Out All: {0}", "*" + ending, "*" + ending);
        return true;
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        bool isCtrl = Keyboard.Modifiers == ModifierKeys.Control;
        int page = e.Key is >= Key.D1 and <= Key.D6 ? e.Key - Key.D1 : -1;
        if (isCtrl && page >= 0) { if (_rows[page].Visibility == Visibility.Visible) Open(Pages[page].Page); }
        else if (isCtrl && e.Key == Key.Enter) Act(0);
        else if (isCtrl && e.Key == Key.W) Close();
        else if (isCtrl && e.Key == Key.A && Items.Any()) Decide(Items, true);
        else if (e.Key == Key.F5) { if (!_state.IsLooking && _state.Run == null) _ = LookAsync(); }
        else if (e.Key == Key.Space && Keyboard.Modifiers == ModifierKeys.None && _files.IsKeyboardFocusWithin && _files.SelectedItem is BackupItem { HasBox: true } item) Decide(new[] { item }, !item.IsChosen);
        else if (e.Key == Key.Escape) { if (_state.IsLooking) _state.CancelLook(); else Close(); }
        else return;
        e.Handled = true;
    }
}
