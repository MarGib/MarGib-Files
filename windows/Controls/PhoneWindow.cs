using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MarGibFiles.Phone;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Binding = System.Windows.Data.Binding;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using ComboBox = System.Windows.Controls.ComboBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using ProgressBar = System.Windows.Controls.ProgressBar;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>
/// Copies photos and films from a phone. The window helps to connect the phone, to choose what to copy and where, shows
/// how it goes and what came of it. The copy itself belongs to the program, so the window may be closed.
/// </summary>
internal sealed class PhoneWindow : Window
{
    /// <summary>A phone, a memory card or a folder in the list of sources.</summary>
    private sealed class Source
    {
        public string Key = "", Name = "", Badge = "";
        public bool IsCable, IsLink;
        public override string ToString() => Badge.Length > 0 ? $"{Name}   ({Badge})" : Name;
    }

    private readonly Grid _page = new();
    private readonly ScrollViewer _scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Focusable = false };
    private readonly ContentControl _bottom = new() { Focusable = false };
    private readonly ComboBox _from = new() { Height = 32 };
    private readonly DispatcherTimer _watch = new() { Interval = TimeSpan.FromSeconds(2) }, _soon = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private readonly string _wanted;

    private Source? _own;
    private bool _isLooking, _isUsbBusy, _isFilling;
    private PhoneState _state = PhoneState.Gone;

    // The chosen phone
    private string _key = "", _serial = "", _phoneName = "", _folder = "";
    private bool _mayConvert;
    private PhoneRoute _route;
    private PhonePlan? _plan;
    private int _found, _reading;
    private string _readError = "";
    private CancellationTokenSource? _readCancel;

    // The place for the copies
    private readonly TextBox _to = Ui.Input();
    private PhoneLayout _layout = PhoneLayout.YearAndMonth;
    private bool _isSplit, _isTable, _isKnown;
    private int _knownLook;

    /// <summary>A task with this phone that was stopped before its end.</summary>
    private PhoneJournal? _unfinished;
    private PhoneTask? _task;
    private string _shown = "";
    private bool _isOwnHeight;
    private Action? _refresh;

    /// <param name="device">The phone that was clicked, if any.</param>
    public PhoneWindow(Window owner, string? device)
    {
        _wanted = device ?? "";
        Owner = owner;
        Title = T("Photos from a phone");
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        (Width, MinWidth, MinHeight) = (720, 560, 380);
        // As high as its contents, but it fits on a small screen
        MaxHeight = Math.Min(728, SystemParameters.WorkArea.Height);
        SizeToContent = SizeToContent.Height;
        SizeChanged += (_, e) =>
        {
            if (!e.HeightChanged || WindowState != WindowState.Normal) return;
            if (Mouse.LeftButton == MouseButtonState.Pressed && SizeToContent == SizeToContent.Manual) return; // the user sets the size
            var area = System.Windows.Forms.Screen.FromHandle(new System.Windows.Interop.WindowInteropHelper(this).Handle).WorkingArea;
            double scale = PresentationSource.FromVisual(this)?.CompositionTarget.TransformFromDevice.M22 ?? 1;
            if (Top + ActualHeight > area.Bottom * scale) Top = Math.Max(area.Top * scale, area.Bottom * scale - ActualHeight);
        };
        ThemeService.UseDialogColors(this);

        var rows = new Grid { Margin = new Thickness(18, 14, 18, 16) };
        rows.RowDefinitions.Add(new RowDefinition());
        rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _scroll.Content = _page;
        rows.Children.Add(_scroll);
        Grid.SetRow(_bottom, 1);
        rows.Children.Add(_bottom);
        Content = rows;

        PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape || Keyboard.FocusedElement is ComboBox { IsDropDownOpen: true }) return;
            e.Handled = true;
            Close();
        };
        AutomationProperties.SetName(_from, T("From where"));
        AutomationProperties.SetName(_to, T("Where to"));
        _from.SelectionChanged += (_, _) => { if (!_isFilling && _from.SelectedItem is Source s) _ = UseAsync(s); };
        _to.TextChanged += (_, _) => { _isKnown = false; _soon.Stop(); _soon.Start(); };
        _soon.Tick += (_, _) => { _soon.Stop(); _ = LookForCopiesAsync(); };
        _watch.Tick += async (_, _) => await LookAsync();
        Loaded += async (_, _) => { _watch.Start(); await LookAsync(); };
        Closed += (_, _) =>
        {
            _watch.Stop();
            _soon.Stop();
            _readCancel?.Cancel();
            Follow(null);
        };
        if (PhoneTasks.All.LastOrDefault(t => t.Job.BaseFolder == null && (t.IsRunning || t.IsPaused || t.End != null)) is { } task) Follow(task);
        Show_();
    }

    // ── What is connected ──

    private async Task LookAsync()
    {
        // A card reader or a phone can take seconds to answer
        if (_isLooking || _from.IsDropDownOpen) return;
        _isLooking = true;
        var (found, isUsb) = await Task.Run(() =>
        {
            var all = PortableDevices.List().Select(d => new Source { Key = d.Id, Name = d.Name, Badge = T("Cable"), IsCable = true }).ToList();
            all.AddRange(PhoneFinder.Cards().Select(c => new Source { Key = c, Name = c }));
            foreach (string name in PhoneFinder.OnPhoneLink().Where(n => all.All(s => s.Name != n))) all.Add(new Source { Key = "link:" + name, Name = name, Badge = "Wi-Fi", IsLink = true });
            return (all, PhoneFinder.IsAnythingLikeAPhoneOnUsb());
        });
        _isLooking = false;
        if (!IsLoaded || _from.IsDropDownOpen) return;
        _isUsbBusy = isUsb;
        if (_own != null) found.Add(_own);
        // The one that somebody pointed at over the network is there on the cable now, which is faster and safer
        if (_from.SelectedItem is Source { IsLink: true } link && found.FirstOrDefault(s => s.IsCable && s.Name == link.Name) is { } better) _key = better.Key;
        if (!found.Select(s => s.Key).SequenceEqual(_from.Items.Cast<Source>().Select(s => s.Key)))
        {
            string wanted = _key.Length > 0 ? _key : _wanted;
            _isFilling = true;
            _from.Items.Clear();
            foreach (var s in found) _from.Items.Add(s);
            _from.SelectedItem = found.FirstOrDefault(s => s.Key == wanted) ?? (_plan == null ? found.FirstOrDefault() : null);
            _isFilling = false;
        }
        if (_from.SelectedItem is Source chosen) await UseAsync(chosen);
        else { _state = PhoneState.Gone; if (_plan == null) Show_(); }
    }

    /// <summary>Asks the phone whether it can be read, and reads its list when it can.</summary>
    private async Task UseAsync(Source s)
    {
        if (_task is { End: null }) return; // it is busy, and the task itself says how it is
        if (s.Key != _key)
        {
            _readCancel?.Cancel();
            (_key, _plan, _serial, _state, _found, _readError) = (s.Key, null, "", PhoneState.Gone, 0, "");
            _reading++;
        }
        if (s.IsLink || _plan != null || _readCancel is { IsCancellationRequested: false }) { Show_(); return; }

        int reading = ++_reading;
        var cancel = _readCancel = new CancellationTokenSource();
        _folder = s.IsCable ? "" : s.Key;
        PhoneState state;
        (string Serial, bool MayConvert, PhoneRoute Route) about = ("", false, PhoneRoute.Folder);
        try
        {
            (state, about) = await Task.Run(() =>
            {
                try
                {
                    using var source = s.IsCable ? new CablePhone(s.Key) : (IPhoneSource)new FolderPhone(s.Key);
                    return (source.Look(), (source.Serial, source.MayConvert, source.Route));
                }
                catch (PhoneException ex) { return (ex.InnerException is IOException { InnerException.HResult: unchecked((int)0x800700AA) or unchecked((int)0x80070020) or unchecked((int)0x80070005) } ? PhoneState.Busy : PhoneState.Gone, ("", false, PhoneRoute.Folder)); }
            });
            if (reading != _reading) return;
            _state = state;
            if (state != PhoneState.Ready) return;
            (_serial, _mayConvert, _route, _phoneName) = (about.Serial, about.MayConvert, about.Route, s.IsCable ? s.Name : Path.GetFileName(s.Key) is { Length: > 0 } name and not "DCIM" ? name : T("Memory card"));
            if (PhoneTasks.RunningWith(_serial) is { } running) { Follow(running); return; }
            Show_();
            var files = new List<PhoneFile>();
            var line = PhoneTasks.LineOf(_serial, _folder);
            var counter = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            counter.Tick += (_, _) => _refresh?.Invoke();
            counter.Start();
            try
            {
                var plan = await Task.Run(() =>
                {
                    void Read() => line.Ask(PhoneUrgency.Shown, (source, call) =>
                    {
                        files = new List<PhoneFile>();
                        source.List(f => { call.Beat(); files.Add(f); _found = files.Count; }, cancel.Token);
                        return true;
                    }, cancel.Token);
                    for (int again = 0; ; again++)
                    {
                        try { Read(); break; }
                        catch (PhoneException ex) when (ex.Message == PhoneReason.Busy && again < 3)
                        {
                            cancel.Token.WaitHandle.WaitOne(4000);
                            line.Renew();
                        }
                    }
                    // A phone that has just been connected may give only a part of its list at first
                    for (int before = -1; s.IsCable && before < files.Count && PortableDevices.SeenFor(s.Key) < TimeSpan.FromMinutes(2);)
                    {
                        before = files.Count;
                        cancel.Token.WaitHandle.WaitOne(4000);
                        line.Renew();
                        Read();
                    }
                    var all = PhoneChoice.Distinct(files);
                    return new PhonePlan(all, all.Select(f => f.Path.Split('/')[0]).Distinct().Skip(1).Any());
                }, cancel.Token);
                if (reading != _reading) return;
                _plan = plan;
                Remembered();
                await LookForCopiesAsync();
            }
            finally
            {
                counter.Stop();
                PhoneTasks.Release(_serial);
            }
        }
        catch (OperationCanceledException) { }
        catch (PhoneException ex) { if (reading == _reading) _readError = PhoneTexts.Reason(ex.Message); }
        finally
        {
            if (reading == _reading)
            {
                _readCancel = null;
                Show_();
            }
        }
    }

    // ── What was chosen before ──

    /// <summary>The choice for this phone from the last time. Dates and single files are chosen anew.</summary>
    private void Remembered()
    {
        if (_plan == null) return;
        var known = PhoneSettings.Load(_serial);
        string folder = known.Target.Length > 0 && (Directory.Exists(known.Target) || Directory.Exists(Path.GetPathRoot(known.Target))) ? known.Target
            : Path.Combine(OwnFolder(), T("From a phone"), PhonePlace.SafeName(_phoneName));
        if (known.Target.Length > 0)
        {
            (_plan.Kind, _layout, _isSplit) = (known.Kind, known.Layout, known.IsSplit);
            if (known.Folders.Count > 0) foreach (var f in _plan.Folders) f.IsChosen = known.Folders.Contains(f.Path);
        }
        _to.Text = folder;
        _soon.Stop();
    }

    /// <summary>Pictures, unless they go to the cloud: hundreds of gigabytes would follow them there.</summary>
    private static string OwnFolder()
    {
        string pictures = Environment.GetFolderPath(Environment.SpecialFolder.MyPictures);
        return pictures.Length > 0 && !PhoneDisk.IsCloud(pictures) ? pictures : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    }

    private PhoneDisk? Disk()
    {
        try
        {
            string text = Environment.ExpandEnvironmentVariables(_to.Text.Trim().Trim('"'));
            return text.Length > 2 && Path.IsPathRooted(text) ? new PhoneDisk(text) : null;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or IOException) { return null; }
    }

    /// <summary>What of the chosen files is in the folder already, or on another disk.</summary>
    private async Task LookForCopiesAsync()
    {
        if (_plan is not { } plan) return;
        int look = ++_knownLook;
        var disk = Disk();
        string serial = _serial;
        bool mayConvert = _mayConvert;
        if (disk == null || disk.Volume.Length == 0) { plan.Use(new()); _isKnown = true; Show_(); return; }
        var known = await Task.Run(() =>
        {
            var journals = PhoneTasks.Journals(serial);
            _unfinished = journals.Find(j => !j.IsFinished && j.Entries.Any(e => e.State is PhoneCopyState.None or PhoneCopyState.Begun));
            return plan.Look(new PhoneKnown(disk, journals), mayConvert);
        });
        if (look != _knownLook || plan != _plan) return;
        plan.Use(known);
        _isKnown = true;
        Show_();
    }

    // ── Pages ──

    /// <summary>A task that was started from a panel and needs an answer, or has something to tell.</summary>
    public void ShowTask(PhoneTask task, bool asksToDelete)
    {
        Follow(task);
        Show_();
        if (asksToDelete && task.MayBeDeleted().Count > 0) Dispatcher.BeginInvoke(new Action(() => AskToDelete(task)));
    }

    private void Follow(PhoneTask? task)
    {
        if (_task != null) _task.Changed -= Show_;
        _task = task;
        if (task != null) task.Changed += Show_;
        if (IsLoaded) Show_();
    }

    /// <summary>Shows the page for what is going on now. The same page is not built again, only its numbers change.</summary>
    private void Show_()
    {
        string page = _task is { IsCleaning: true } ? "cleaning" : _task is { End: { } end } ? "result" + end + _task.CleanEnd : _task != null ? "progress" : _plan != null ? (_isTable ? "table" : "folders") + _key : _state == PhoneState.Ready && _readError.Length == 0 ? "reading" : "guide";
        if (page == _shown) { _refresh?.Invoke(); return; }
        _shown = page;
        _refresh = null;
        (_from.Parent as System.Windows.Controls.Panel)?.Children.Remove(_from);
        (_to.Parent as System.Windows.Controls.Panel)?.Children.Remove(_to);
        _page.Children.Clear();
        // A table takes all the room there is, and so it stays when the user has chosen a height
        if (page.StartsWith("table", StringComparison.Ordinal)) { if (SizeToContent != SizeToContent.Manual) { SizeToContent = SizeToContent.Manual; Height = MaxHeight; _isOwnHeight = true; } }
        else if (_isOwnHeight) { SizeToContent = SizeToContent.Height; _isOwnHeight = false; }
        _scroll.VerticalScrollBarVisibility = page.StartsWith("table", StringComparison.Ordinal) ? ScrollBarVisibility.Disabled : ScrollBarVisibility.Auto;
        _page.Children.Add(page switch
        {
            "progress" => ProgressPage(),
            "cleaning" => CleaningPage(),
            "reading" => ReadingPage(),
            "guide" => GuidePage(),
            _ when page.StartsWith("result", StringComparison.Ordinal) => ResultPage(),
            _ when page.StartsWith("table", StringComparison.Ordinal) => TablePage(),
            _ => FoldersPage()
        });
        _refresh?.Invoke();
    }

    private static StackPanel Stack(params UIElement[] parts)
    {
        var s = new StackPanel { Margin = new Thickness(0, 0, 6, 0) };
        foreach (var p in parts) s.Children.Add(p);
        return s;
    }

    private static DockPanel Beside(FrameworkElement main, params FrameworkElement[] right)
    {
        var row = new DockPanel();
        foreach (var r in right.Reverse())
        {
            r.Margin = new Thickness(8, 0, 0, 0);
            DockPanel.SetDock(r, Dock.Right);
            row.Children.Add(r);
        }
        row.Children.Add(main);
        return row;
    }

    private Button Small(string text, Action action)
    {
        var b = Ui.Button(this, text, action);
        (b.Padding, b.VerticalAlignment, b.MinWidth) = (new Thickness(12, 5, 12, 6), VerticalAlignment.Center, 0);
        return b;
    }

    /// <summary>A frame with a colored background: a title, an explanation and maybe a button.</summary>
    private static Border Box(string background, string border, string title, string text, FrameworkElement? button = null)
    {
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        if (title.Length > 0) words.Children.Add(Ui.Text(title, size: 13, bold: true));
        if (text.Length > 0) words.Children.Add(Ui.Text(text));
        var box = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(12, 9, 12, 10), Margin = new Thickness(0, 12, 0, 0), Child = button == null ? words : Beside(words, button) };
        box.SetResourceReference(Border.BackgroundProperty, background);
        box.SetResourceReference(Border.BorderBrushProperty, border);
        return box;
    }

    /// <summary>The same with a symbol at the left.</summary>
    private static Border WithSign(string symbol, string title, string text)
    {
        var box = Box("BgSurface", "BorderSubtle", title, text);
        var words = (StackPanel)box.Child;
        box.Child = null;
        var sign = new TextBlock { Text = symbol, FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets"), FontSize = 20, Margin = new Thickness(2, 0, 14, 0), VerticalAlignment = VerticalAlignment.Center };
        sign.SetResourceReference(TextBlock.ForegroundProperty, "AccentBlue");
        var row = new DockPanel();
        row.Children.Add(sign);
        row.Children.Add(words);
        box.Child = row;
        return box;
    }

    private static Border Card(params UIElement[] rows)
    {
        var all = new StackPanel();
        foreach (var row in rows)
        {
            var line = new Border { Child = row, Padding = new Thickness(12, 8, 12, 9), BorderThickness = new Thickness(0, all.Children.Count == 0 ? 0 : 1, 0, 0) };
            line.SetResourceReference(Border.BorderBrushProperty, "GridLineBrush");
            all.Children.Add(line);
        }
        var card = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Margin = new Thickness(0, 12, 0, 0), Child = all };
        card.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        card.SetResourceReference(Border.BackgroundProperty, "BgInput");
        return card;
    }

    /// <summary>A step with a sign: done, going on or not yet.</summary>
    private static (DockPanel Row, TextBlock Sign, TextBlock Text) Step(string title, string text, FrameworkElement? more = null)
    {
        var sign = new TextBlock { FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets"), FontSize = 17, Margin = new Thickness(0, 2, 12, 0), VerticalAlignment = VerticalAlignment.Top };
        var note = Ui.Note(text);
        var words = new StackPanel();
        words.Children.Add(Ui.Text(title, size: 13, bold: true));
        if (more != null) words.Children.Add(more);
        words.Children.Add(note);
        var row = new DockPanel();
        row.Children.Add(sign);
        row.Children.Add(words);
        return (row, sign, note);
    }

    /// <param name="step">0 not yet, 1 now, 2 done.</param>
    private static void Mark(TextBlock sign, int step)
    {
        sign.Text = step switch { 2 => "", 1 => "", _ => "" };
        sign.SetResourceReference(TextBlock.ForegroundProperty, step switch { 2 => "AccentGreen", 1 => "AccentBlue", _ => "TextMuted" });
    }

    /// <summary>A few choices joined into one bar, one of them on.</summary>
    private StackPanel Segments<V>(string name, IReadOnlyList<(V Value, string Title)> items, V selected, Action<V> choose)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        AutomationProperties.SetName(row, name);
        ToggleButton? on = null;
        foreach (var (value, title) in items)
        {
            var b = new ToggleButton { Content = title, Style = (Style)FindResource("SignToggle"), IsChecked = Equals(value, selected), FontSize = 12.5 };
            bool isFirst = row.Children.Count == 0, isLast = row.Children.Count == items.Count - 1;
            b.Margin = new Thickness(isFirst ? 0 : -1, 0, 0, 0);
            b.Loaded += (_, _) => { if (b.Template.FindName("Bd", b) is Border edge) edge.CornerRadius = new CornerRadius(isFirst ? 6 : 0, isLast ? 6 : 0, isLast ? 6 : 0, isFirst ? 6 : 0); };
            // Not the click, because screen readers switch it without one. A choice that is on stays on
            b.Checked += (_, _) =>
            {
                on = b;
                foreach (ToggleButton other in row.Children) if (other != b) other.IsChecked = false;
                choose(value);
            };
            b.Unchecked += (_, _) => { if (on == b) b.IsChecked = true; };
            if (b.IsChecked == true) on = b;
            row.Children.Add(b);
        }
        return row;
    }

    private Button CloseButton() => Ui.Close(this);

    private void ChooseSource()
    {
        if (Ui.AskFolder("") is not { } chosen) return;
        _own = FolderPhone.IsPhoneLink(chosen) ? new Source { Key = "link:" + chosen, Name = Path.GetFileName(chosen.TrimEnd('\\')), Badge = "Wi-Fi", IsLink = true } : new Source { Key = chosen, Name = chosen };
        if (_from.Items.Cast<Source>().FirstOrDefault(s => s.Key == _own.Key) is { } known) { _from.SelectedItem = known; return; }
        _from.Items.Add(_own);
        _from.SelectedItem = _own;
    }

    // ── Page: how to connect the phone ──

    private StackPanel GuidePage()
    {
        var warning = new ContentControl { Focusable = false };
        var (first, firstSign, firstText) = Step(T("Connect the phone with a cable"), "");
        var (second, secondSign, secondText) = Step(T("Allow file transfer"), "");
        var (third, thirdSign, _) = Step(T("The program finds photos and videos"), T("The window goes on by itself, nothing has to be clicked."));
        Mark(thirdSign, 0);
        _bottom.Content = Ui.Bottom(Ui.Note(T("Waiting for the phone…")), CloseButton());
        string shown = "";
        _refresh = () =>
        {
            var source = _from.SelectedItem as Source;
            bool isLink = source?.IsLink == true, isCable = source?.IsCable == true, isApple = isCable && CablePhone.IsApple(source!.Key);
            string now = $"{isLink} {isCable} {isApple} {_isUsbBusy} {_state} {_readError}";
            if (now == shown) return;
            shown = now;
            // A phone on USB that shows nothing is only being charged, and the cable is good
            bool isData = isCable || _isUsbBusy;
            Mark(firstSign, isData ? 2 : 1);
            firstText.Text = isData ? T("The cable carries data.") : T("Plug it straight into the computer. If it is charging and nothing happens here, the cable may not carry data. Try another one.");
            Mark(secondSign, isData ? 1 : 0);
            secondText.Text = isApple ? T("Unlock the iPhone, tap “Trust” and enter the code. If the question does not come, unplug the cable and plug it in again.")
                : T("Unlock the phone, swipe down from the top of the screen, tap the USB message and choose “File transfer”. If it asks for access, tap “Allow”.");
            warning.Content = _readError.Length > 0 ? Box("CmpDiffBg", "AccentAmber", T("The list of the phone could not be read"), _readError, Small(T("Try again"), () => { _readError = ""; _shown = ""; if (source != null) _ = UseAsync(source); }))
                : isLink ? Box("CmpDiffBg", "AccentAmber", T("This is a Wi-Fi connection, not the cable"), isData ? T("The cable only charges the phone now. Over the network Windows fetches every file separately and often refuses, so this way is not good for copying. Allow file transfer as below.")
                    : T("Phone Link shows the phone over the network. Windows fetches every file separately then and often refuses, so this way is not good for copying. Connect the phone with a cable that carries data."))
                : _state == PhoneState.Busy ? Box("CmpDiffBg", "AccentAmber", T("Another program is using the phone"), PhoneTexts.Missing(PhoneState.Busy)) : null;
        };
        return Stack(Ui.Field(T("From where"), Beside(_from, Small(T("Choose…"), ChooseSource)), 0), warning, Card(first, second, third),
            Box("BgSurface", "BorderSubtle", T("Is there no USB message?"), T("Unplug the cable and plug it in again, best straight into the computer. Some cables only charge: try another one.")));
    }

    private StackPanel ReadingPage()
    {
        var text = Ui.Text("", size: 13);
        text.Margin = new Thickness(0, 14, 0, 6);
        var bar = new ProgressBar { Height = 6, IsIndeterminate = true };
        _bottom.Content = Ui.Bottom(null, CloseButton());
        _refresh = () => text.Text = $"{T("Reading the list of photos…")} {_found:N0}";
        return Stack(Ui.Field(T("From where"), Beside(_from, Small(T("Choose…"), ChooseSource)), 0), text, bar);
    }

    // ── Page: what to copy ──

    private static string NameOf(string folder)
    {
        string last = folder.Substring(folder.LastIndexOf('/') + 1);
        return last switch
        {
            "Camera" => T("Camera"), "Screenshots" => T("Screenshots"), "Movies" => T("Videos"), "Pictures" => T("Pictures"), "Download" => T("Downloads"), "DCIM" => T("Photos"),
            _ when folder.IndexOf("whatsapp", StringComparison.OrdinalIgnoreCase) >= 0 => "WhatsApp",
            _ when folder.IndexOf("telegram", StringComparison.OrdinalIgnoreCase) >= 0 => "Telegram",
            _ => last
        };
    }

    /// <summary>The phone, and under it how much there is in all.</summary>
    private UIElement SourceRow()
    {
        var all = Ui.Note(T("Photos and videos: {0}", $"{_plan!.Folders.Sum(f => f.Files):N0} · {PhoneTexts.Size(_plan.Folders.Sum(f => f.Size))}"));
        all.Margin = new Thickness(1, 5, 0, 0);
        var both = Stack(SourceField(), all);
        both.Margin = new Thickness(0);
        return both;
    }

    private UIElement SourceField() => Ui.Field(T("From where"), Beside(_from, Small(T("Choose…"), ChooseSource),
        Segments(T("View"), new[] { (false, T("Folders")), (true, T("All files")) }, _isTable, v =>
        {
            // One choice in two views: nothing gets lost on the way
            if (v && _plan!.Picked == null) _plan.Picked = new HashSet<PhoneUnit>(_plan.Units.Where(_plan.IsChosen));
            _isTable = v;
            Show_();
        })), 0);

    private ComboBox Dates()
    {
        int year = DateTime.Today.Year;
        var items = new List<(string Key, string Title)> { ("", T("All dates")), ("30", T("Last 30 days")), ("year", T("This year")), ("old", T("Older than a year")) };
        items.AddRange(_plan!.Units.Select(u => u.Taken.Year).Where(y => y >= 1990 && y < year).Distinct().OrderByDescending(y => y).Select(y => (y.ToString(CultureInfo.InvariantCulture), y.ToString(CultureInfo.InvariantCulture))));
        var box = Ui.Choice(items, _dates);
        AutomationProperties.SetName(box, T("Dates"));
        box.MinWidth = 160;
        box.SelectionChanged += (_, _) =>
        {
            _dates = box.SelectedValue as string ?? "";
            var today = DateTime.Today;
            (_plan.From, _plan.To) = _dates switch
            {
                "" => (DateTime.MinValue, DateTime.MaxValue),
                "30" => (today.AddDays(-30), DateTime.MaxValue),
                "year" => (new DateTime(year, 1, 1), DateTime.MaxValue),
                "old" => (DateTime.MinValue, today.AddYears(-1)),
                _ => (new DateTime(int.Parse(_dates, CultureInfo.InvariantCulture), 1, 1), new DateTime(int.Parse(_dates, CultureInfo.InvariantCulture) + 1, 1, 1))
            };
            _refresh?.Invoke();
        };
        return box;
    }

    private string _dates = "";

    private const double FolderRow = 29;

    private StackPanel FoldersPage()
    {
        var plan = _plan!;
        plan.Picked = null;
        var kinds = Segments(T("What to copy"), new[] { (WantedKind.All, T("Photos and videos")), (WantedKind.Photos, T("Photos only")), (WantedKind.Films, T("Videos only")) }, plan.Kind, v => { plan.Kind = v; _refresh?.Invoke(); });
        var folders = new StackPanel();
        foreach (var f in plan.Folders)
        {
            var name = new TextBlock { Text = NameOf(f.Path), TextTrimming = TextTrimming.CharacterEllipsis };
            var box = new CheckBox { Content = name, IsChecked = f.IsChosen, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetName(box, $"{NameOf(f.Path)}, {f.Path}, {f.Files:N0}, {PhoneTexts.Size(f.Size)}");
            box.Checked += (_, _) => { f.IsChosen = true; _refresh?.Invoke(); };
            box.Unchecked += (_, _) => { f.IsChosen = false; _refresh?.Invoke(); };
            var size = Ui.Text(PhoneTexts.Size(f.Size));
            (size.Width, size.TextAlignment, size.VerticalAlignment) = (76, TextAlignment.Right, VerticalAlignment.Center);
            var count = Ui.Note(T("files: {0}", f.Files.ToString("N0")));
            count.VerticalAlignment = VerticalAlignment.Center;
            var path = Ui.Note(f.Path);
            (path.VerticalAlignment, path.TextWrapping, path.TextTrimming, path.ToolTip) = (VerticalAlignment.Center, TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, f.Path);
            (box.Width, box.Margin) = (180, new Thickness(0, 0, 12, 0));
            DockPanel.SetDock(box, Dock.Left);
            var columns = Beside(path, count, size);
            columns.Children.Insert(0, box);
            var row = new Border { Child = columns, Padding = new Thickness(12, 0, 12, 0), Height = FolderRow };
            if (folders.Children.Count % 2 == 1) row.SetResourceReference(Border.BackgroundProperty, "BgAltRow");
            folders.Children.Add(row);
        }
        var list = new Border { BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 10, 0, 0), Child = new ScrollViewer { MaxHeight = 8 * FolderRow + 8, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = folders, Focusable = false, Padding = new Thickness(0, 4, 0, 4) } };
        list.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        list.SetResourceReference(Border.BackgroundProperty, "BgInput");

        var example = new DateTime(DateTime.Today.Year, 7, 1);
        var layouts = Ui.Choice(new[]
        {
            (PhoneLayout.YearAndMonth, $"{T("Year and month")}   {example:yyyy} › {example:yyyy-MM}"), (PhoneLayout.Month, $"{T("Month")}   {example:yyyy-MM}"), (PhoneLayout.Year, $"{T("Year")}   {example:yyyy}"),
            (PhoneLayout.AsOnPhone, T("As on the phone")), (PhoneLayout.Flat, T("No subfolders"))
        }, _layout);
        AutomationProperties.SetName(layouts, T("Folder layout"));
        layouts.SelectionChanged += (_, _) => { if (layouts.SelectedValue is PhoneLayout l) _layout = l; };
        var split = Ui.Choice(new[] { (false, T("Photos and videos together")), (true, T("Photos and videos separately")) }, _isSplit);
        AutomationProperties.SetName(split, T("Photos and videos"));
        split.SelectionChanged += (_, _) => { if (split.SelectedValue is bool b) _isSplit = b; };
        var layout = new UniformGrid { Columns = 2 };
        split.Margin = new Thickness(8, 0, 0, 0);
        layout.Children.Add(layouts);
        layout.Children.Add(split);

        return Stack(SourceRow(), Ui.Field(T("What to copy"), Beside(kinds, Dates())), list, TargetRow(), Ui.Field(T("Folder layout"), layout), Summary());
    }

    private UIElement TargetRow()
    {
        var free = Ui.Note("");
        (free.VerticalAlignment, free.HorizontalAlignment, free.IsHitTestVisible) = (VerticalAlignment.Center, HorizontalAlignment.Right, false);
        free.Margin = new Thickness(0, 0, 10, 0);
        _to.VerticalContentAlignment = VerticalAlignment.Center;
        // The free space stands in the field, and a long path ends before it
        free.SizeChanged += (_, _) => _to.Padding = new Thickness(_to.Padding.Left, _to.Padding.Top, free.ActualWidth > 0 ? free.ActualWidth + 20 : _to.Padding.Left, _to.Padding.Bottom);
        var place = new Grid();
        place.Children.Add(_to);
        place.Children.Add(free);
        var field = Ui.Field(T("Where to"), Beside(place, Small(T("Choose…"), () => _to.Text = Ui.AskFolder(_to.Text) ?? _to.Text)));
        _freeText = free;
        return field;
    }

    private TextBlock? _freeText;

    /// <summary>What will be copied and whether there is room for it, with ways out when there is not.</summary>
    private UIElement Summary()
    {
        var plan = _plan!;
        var place = new StackPanel();
        var start = Ui.Button(this, T("Copy and verify"), () => Begin(null), main: true);
        _bottom.Content = Ui.Bottom(Ui.Note(T("Nothing disappears from the phone without your separate consent.")), CloseButton(), start);
        _refresh = () =>
        {
            place.Children.Clear();
            var disk = Disk();
            string root = disk != null ? Path.GetPathRoot(disk.Target) : "";
            bool isHere = disk?.Volume.Length > 0, isFat = isHere && PhoneDisk.FormatOf(root).StartsWith("FAT", StringComparison.OrdinalIgnoreCase);
            var sum = plan.Count(isHere ? PhoneDisk.ClusterOf(root) : 4096, isFat);
            long free = isHere ? disk!.Free : 0, reserve = isHere ? PhoneTasks.ReserveOf(disk!) : 0;
            if (_freeText != null) _freeText.Text = isHere ? T("Free {0}", Models.FileEntryItem.FormatSpace(free)) : "";
            string? wrong = disk == null || !isHere ? T("Choose a folder for the copies on a disk that is connected.")
                : FolderPhone.IsPhoneLink(disk.Target) ? T("This folder is on the phone itself. Choose a folder on a disk.")
                : _folder.Length > 0 && (disk.Target + "\\").StartsWith(_folder.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase) ? T("The copies cannot go into the folder that they come from.") : null;
            long missing = new PhoneSpace { Needed = sum.OnDisk, Free = free, Reserve = reserve }.Short;
            // A folder that is all there can still be compared
            start.IsEnabled = _isKnown && wrong == null && missing == 0 && sum.Files + sum.Here > 0;
            start.Content = sum.Files == 0 && sum.Here > 0 ? T("Verify the copies") : T("Copy and verify");
            if (wrong != null) { place.Children.Add(Box("CmpDiffBg", "AccentAmber", wrong, "")); return; }
            if (!_isKnown) { place.Children.Add(Box("BgSurface", "BorderSubtle", T("Looking for photos that are already there…"), "")); return; }

            if (_unfinished is { } old)
                place.Children.Add(Box("BgSurface", "AccentBlue", T("The copy of {0} is not finished", old.Job.Created.ToString("d MMMM, HH:mm", CultureInfo.GetCultureInfo(CurrentCode))),
                    $"{old.Job.Target}\n{T("Not copied yet: {0}", old.Entries.Count(e => e.State is PhoneCopyState.None or PhoneCopyState.Begun).ToString("N0"))}", Small(T("Finish it"), () => Follow(PhoneTasks.Begin(old)))));

            string details = $"{T("Photos: {0}", $"{sum.Photos:N0}, {PhoneTexts.Size(sum.PhotosSize)}")}. {T("Videos: {0}", $"{sum.Films:N0}, {PhoneTexts.Size(sum.FilmsSize)}")}.";
            if (missing == 0) details += " " + T("{0} stays free on the disk.", Models.FileEntryItem.FormatSpace(free - sum.OnDisk));
            if (sum.Here > 0) details += "\n" + T("Already in this folder: {0}", $"{sum.Here:N0}, {PhoneTexts.Size(sum.HereSize)}") + ".";
            string title = T("To copy: {0}", $"{T("files: {0}", sum.Files.ToString("N0"))}, {PhoneTexts.Size(sum.Size)}");
            if (missing == 0) place.Children.Add(WithSign("\uE896", title, details));
            else
            {
                place.Children.Add(Box("CmpDiffBg", "AccentRed", T("{0} short", PhoneTexts.Size(missing)), T("The chosen files take {0}. The disk {1} has {2}, and {3} have to stay free.", PhoneTexts.Size(sum.OnDisk), root.TrimEnd('\\'), PhoneTexts.Size(free), PhoneTexts.Size(reserve))));
                WaysOut(place, sum, disk!, free - reserve, isFat);
            }
            if (sum.Elsewhere > 0 || plan.TakesElsewhere)
            {
                var too = Ui.Check(T("Copy them here too, for a second copy"), plan.TakesElsewhere);
                too.Checked += (_, _) => { plan.TakesElsewhere = true; _refresh?.Invoke(); };
                too.Unchecked += (_, _) => { plan.TakesElsewhere = false; _refresh?.Invoke(); };
                place.Children.Add(Box("BgSurface", "BorderSubtle", sum.Elsewhere > 0 ? T("Already on another disk: {0}", $"{sum.Elsewhere:N0}, {PhoneTexts.Size(sum.ElsewhereSize)}") : T("Files with a copy on another disk are chosen too"), ""));
                ((StackPanel)((Border)place.Children[place.Children.Count - 1]).Child).Children.Add(too);
            }
            if (PhoneDisk.IsCloud(disk!.Target)) place.Children.Add(Box("CmpDiffBg", "AccentAmber", T("This folder goes to the cloud"), T("Everything copied here is also sent over the internet, and it takes space on this computer too.")));
            if (sum.TooLarge > 0) place.Children.Add(Box("CmpDiffBg", "AccentAmber", T("Videos larger than 4 GB: {0}", sum.TooLarge), T("This disk has the FAT32 format, which cannot hold them, so they stay on the phone. Choose a disk with exFAT or NTFS.")));
        };
        return place;
    }

    private void WaysOut(StackPanel place, PhonePlan.Sum sum, PhoneDisk disk, long space, bool isFat)
    {
        var plan = _plan!;
        var ways = new List<UIElement>();
        void Way(string title, string text, string button, Action action)
        {
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            words.Children.Add(Ui.Text(title, size: 13, bold: true));
            words.Children.Add(Ui.Note(text));
            ways.Add(Beside(words, Small(button, action)));
        }

        string root = Path.GetPathRoot(disk.Target);
        // A second copy on the disk that has the first one would protect nothing
        var used = plan.TakesElsewhere ? plan.OtherTargets().Select(Path.GetPathRoot).ToList() : new();
        foreach (var (drive, label, free) in OtherDisks(root).Where(d => d.Free - (1L << 30) >= sum.OnDisk && !used.Contains(d.Root, StringComparer.OrdinalIgnoreCase)).OrderByDescending(d => d.Free).Take(2))
            Way(T("Copy to the disk {0}", $"{drive.TrimEnd('\\')} {label}".Trim()), T("{0} free, everything fits", PhoneTexts.Size(free)), T("Choose this disk"),
                () => _to.Text = Path.Combine(drive, T("From a phone"), PhonePlace.SafeName(_phoneName)));
        int cluster = PhoneDisk.ClusterOf(root);
        var part = PhoneChoice.OldestThatFit(sum.Units, space, cluster);
        if (part.Count > 0)
        {
            long size = part.Sum(u => u.Size);
            string until = part.Last().Taken > DateTime.MinValue ? T("until {0}", part.Last().Taken.ToString("d MMMM yyyy", CultureInfo.GetCultureInfo(CurrentCode))) : "";
            Way(T("Copy some now, the rest later"), T("The oldest files now: {0}. The rest, {1}, you can copy to another disk.", $"{part.Sum(u => u.Files.Count):N0}, {PhoneTexts.Size(size)} {until}".Trim(), PhoneTexts.Size(sum.Size - size)), T("Copy some"),
                () => Begin(new HashSet<PhoneUnit>(part)));
        }
        if (plan.Picked == null && plan.Kind == WantedKind.All)
            foreach (var (kind, title) in new[] { (WantedKind.Photos, T("Photos only")), (WantedKind.Films, T("Videos only")) })
                if (plan.Count(cluster, isFat, kind) is { Files: > 0 } only && only.OnDisk <= space)
                    Way(title, $"{only.Files:N0}, {PhoneTexts.Size(only.Size)}", T("Choose"), () => { plan.Kind = kind; _shown = ""; Show_(); });
        if (plan.Picked == null) Way(T("Choose files one by one"), T("In a table with the largest ones at the top"), T("Choose files…"), () =>
        {
            plan.Picked = new HashSet<PhoneUnit>(plan.Units.Where(plan.IsChosen));
            _isTable = true;
            Show_();
        });
        if (ways.Count > 0) place.Children.Add(Card(ways.ToArray()));
        place.Children.Add(Ui.Note(T("A disk that you connect now appears here by itself.")));
    }

    private static IEnumerable<(string Root, string Label, long Free)> OtherDisks(string root)
    {
        foreach (var d in DriveInfo.GetDrives())
        {
            (string, string, long) found;
            try
            {
                if (d.DriveType is not (DriveType.Fixed or DriveType.Removable) || !d.IsReady || d.Name.Equals(root, StringComparison.OrdinalIgnoreCase)) continue;
                found = (d.Name, d.VolumeLabel ?? "", d.AvailableFreeSpace);
                if (PhoneDisk.IsCloud(found.Item1)) continue;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { continue; }
            yield return found;
        }
    }

    private void Begin(HashSet<PhoneUnit>? only)
    {
        if (_plan is not { } plan || Disk() is not { } disk) return;
        PhoneSettings.Save(_serial, new PhoneSettings { Kind = plan.Kind, Layout = _layout, IsSplit = _isSplit, Target = disk.Target, Folders = plan.Folders.Where(f => f.IsChosen).Select(f => f.Path).ToList() });
        bool isFat = PhoneDisk.FormatOf(Path.GetPathRoot(disk.Target)).StartsWith("FAT", StringComparison.OrdinalIgnoreCase);
        var job = new PhoneJob
        {
            Serial = _serial, PhoneName = _phoneName, SourceFolder = _folder, Route = _route, Volume = disk.Volume, Target = disk.Target, Layout = _layout,
            PhotosFolder = _isSplit ? T("Photos") : "", VideosFolder = _isSplit ? PhonePlace.VideosFolderIn(disk.Target, T("Videos|phone")) : "", NoDateFolder = T("No date")
        };
        Follow(PhoneTasks.Begin(job, plan.Wanted(isFat, only).ToList()));
    }

    // ── Page: all files in a table ──

    private sealed class Line
    {
        private readonly PhonePlan _plan;
        private readonly Action _changed;
        public readonly PhoneUnit Unit;

        public Line(PhonePlan plan, PhoneUnit unit, Action changed)
        {
            (_plan, Unit, _changed) = (plan, unit, changed);
            Name = unit.Files[0].Name + (unit.Files.Count > 1 ? "  + " + string.Join(", ", unit.Files.Skip(1).Select(f => Path.GetExtension(f.Name).TrimStart('.').ToUpperInvariant())) : "");
            Folder = NameOf(plan.FolderOf(unit).Path);
            Copy = unit.Files.Select(f => plan.Known(f).State).Min() switch { PhoneCopyKnown.Checked => T("verified"), PhoneCopyKnown.Copied or PhoneCopyKnown.Probably => T("copied"), PhoneCopyKnown.Elsewhere => T("on another disk"), _ => "" };
        }

        public string Name { get; }
        public string Folder { get; }
        public string Copy { get; }
        public DateTime Taken => Unit.Taken;
        public long Size => Unit.Size;
        public string TakenText => Taken > DateTime.MinValue ? Taken.ToString("yyyy-MM-dd HH:mm") : "";
        public string SizeText => PhoneTexts.Size(Size);
        public bool IsChosen
        {
            get => _plan.Picked!.Contains(Unit);
            set { if (value) _plan.Picked!.Add(Unit); else _plan.Picked!.Remove(Unit); _changed(); }
        }
    }

    private Grid TablePage()
    {
        var plan = _plan!;
        var search = Ui.Input();
        AutomationProperties.SetName(search, T("Search in names"));
        search.ToolTip = T("Search in names");
        ToggleButton Filter(string text) => new() { Content = text, Style = (Style)FindResource("SignToggle"), FontSize = 12.5 };
        ToggleButton photos = Filter(T("Photos")), films = Filter(T("Videos|phone")), without = Filter(T("Without a copy"));
        var large = Ui.Choice(new[] { (0L, T("Any size")), (100L << 20, "> 100 MB"), (1L << 30, "> 1 GB"), (4L << 30, "> 4 GB") }, 0L);
        AutomationProperties.SetName(large, T("Size"));
        var folder = Ui.Choice(new[] { ("", T("All folders")) }.Concat(plan.Folders.Select(f => (f.Path, NameOf(f.Path)))), "");
        AutomationProperties.SetName(folder, T("Folder"));
        var dates = Dates();
        var filters = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        search.Width = 170;
        foreach (FrameworkElement f in new FrameworkElement[] { search, photos, films, without, large, dates, folder }) { f.Margin = new Thickness(0, 0, 6, 6); filters.Children.Add(f); }

        var table = Ui.Table((T("Name"), nameof(Line.Name), 0), (T("Folder"), nameof(Line.Folder), 110), (T("Taken"), nameof(Line.TakenText), 122), (T("Size"), nameof(Line.SizeText), 82), (T("Copy|noun"), nameof(Line.Copy), 96));
        table.Columns[2].SortMemberPath = nameof(Line.Taken);
        table.Columns[3].SortMemberPath = nameof(Line.Size);
        Ui.AddCheckColumn(table, nameof(Line.IsChosen));
        table.Margin = new Thickness(0, 4, 0, 0);
        var shownText = Ui.Note("");
        shownText.Margin = new Thickness(0, 6, 0, 0);
        List<Line> lines = new(), shown = new();
        bool isBatch = false;

        var start = Ui.Button(this, T("Copy and verify"), () => Begin(null), main: true);
        var place = Summary();
        // The same summary as in the other view, in one line, so that the table keeps its place
        var bottomText = Ui.Text("", size: 13, bold: true);
        var bottomNote = Ui.Note("");
        var count = _refresh!;
        var words = new StackPanel();
        words.Children.Add(bottomText);
        words.Children.Add(bottomNote);
        _bottom.Content = Ui.Bottom(words, CloseButton(), start);

        void Fill()
        {
            string text = search.Text.Trim();
            string only = folder.SelectedValue as string ?? "";
            long least = large.SelectedValue is long l ? l : 0;
            bool anyKind = photos.IsChecked == films.IsChecked;
            shown = lines.Where(x => (text.Length == 0 || x.Name.IndexOf(text, StringComparison.CurrentCultureIgnoreCase) >= 0) && (anyKind || x.Unit.IsFilm == (films.IsChecked == true)) && x.Size > least
                && (without.IsChecked != true || x.Copy.Length == 0) && (only.Length == 0 || plan.FolderOf(x.Unit).Path == only) && x.Taken >= plan.From && x.Taken < plan.To).ToList();
            var sort = table.Items.SortDescriptions.ToList();
            table.ItemsSource = shown;
            foreach (var s in sort) table.Items.SortDescriptions.Add(s);
            Numbers();
        }
        void Numbers()
        {
            if (isBatch) return;
            var disk = Disk();
            bool isHere = disk?.Volume.Length > 0;
            string root = disk != null ? Path.GetPathRoot(disk.Target) : "";
            bool isFat = isHere && PhoneDisk.FormatOf(root).StartsWith("FAT", StringComparison.OrdinalIgnoreCase);
            var sum = plan.Count(isHere ? PhoneDisk.ClusterOf(root) : 4096, isFat);
            long free = isHere ? disk!.Free : 0, missing = isHere ? new PhoneSpace { Needed = sum.OnDisk, Free = free, Reserve = PhoneTasks.ReserveOf(disk!) }.Short : 0;
            if (_freeText != null) _freeText.Text = isHere ? T("Free {0}", Models.FileEntryItem.FormatSpace(free)) : "";
            int hidden = plan.Picked!.Count - shown.Count(x => plan.Picked.Contains(x.Unit));
            bottomText.Text = T("To copy: {0}", $"{T("files: {0}", sum.Files.ToString("N0"))}, {PhoneTexts.Size(sum.Size)}") + (hidden > 0 ? "  " + T("(not shown now: {0})", hidden.ToString("N0")) : "");
            bottomNote.Text = !isHere ? T("Choose a folder for the copies on a disk that is connected.") : missing > 0 ? T("{0} short", PhoneTexts.Size(missing)) : sum.TooLarge > 0 ? T("Videos larger than 4 GB: {0}", sum.TooLarge) + ". FAT32." : T("Nothing disappears from the phone without your separate consent.");
            bottomNote.SetResourceReference(TextBlock.ForegroundProperty, !isHere || missing > 0 || sum.TooLarge > 0 ? "AccentRed" : "TextSecondary");
            start.IsEnabled = isHere && _isKnown && missing == 0 && sum.Files + sum.Here > 0;
            shownText.Text = T("Shown: {0} of {1}. Ctrl+A marks all that are shown, a second time clears them.", shown.Count.ToString("N0"), lines.Count.ToString("N0"));
        }
        void Reload()
        {
            lines = plan.Units.Select(u => new Line(plan, u, Numbers)).OrderByDescending(x => x.Size).ToList();
            Fill();
        }
        table.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.A || Keyboard.Modifiers != ModifierKeys.Control) return;
            e.Handled = true;
            isBatch = true;
            bool on = shown.Any(x => !x.IsChosen);
            foreach (var x in shown) x.IsChosen = on;
            isBatch = false;
            table.Items.Refresh();
            Numbers();
        };
        search.TextChanged += (_, _) => Fill();
        foreach (var b in new[] { photos, films, without }) { b.Checked += (_, _) => Fill(); b.Unchecked += (_, _) => Fill(); }
        large.SelectionChanged += (_, _) => Fill();
        folder.SelectionChanged += (_, _) => Fill();
        bool wasKnown = !_isKnown;
        _refresh = () => { if (wasKnown != _isKnown || lines.Count == 0) { wasKnown = _isKnown; Reload(); } else Fill(); };

        var grid = Ui.Rows(table, SourceRow(), filters, table, shownText, TargetRow());
        grid.Margin = new Thickness(0);
        return grid;
    }

    // ── Page: copying ──

    private StackPanel ProgressPage()
    {
        var task = _task!;
        var where = Ui.Text($"{task.Job.PhoneName}  →  {task.Target}", size: 13);
        var warning = new ContentControl { Focusable = false };
        ProgressBar Bar() => new() { Height = 6, Margin = new Thickness(0, 6, 0, 6) };
        ProgressBar copyBar = Bar(), checkBar = Bar();
        AutomationProperties.SetName(copyBar, T("Copying"));
        AutomationProperties.SetName(checkBar, T("Verifying the copy"));
        var (copy, copySign, copyText) = Step(T("Copying"), "", copyBar);
        var (check, checkSign, checkText) = Step(T("Verifying the copy"), "", checkBar);
        var (result, resultSign, _) = Step(T("Result"), T("You will see what was copied and verified."));
        Mark(resultSign, 0);
        Button pause = null!;
        var skip = Ui.Button(this, T("Skip verification"), () => task.SkipChecks());
        pause = Ui.Button(this, "", () => { if (task.IsPaused) task.GoOn(); else task.Pause(); });
        var stop = Ui.Button(this, T("Stop|end copying"), () =>
        {
            if (DialogsService.ShowConfirm(this, T("Photos from a phone"), T("What was copied stays, and you can finish later. End copying now?"), yes: T("Stop|end copying"), enterCancels: true)) task.Stop();
        });
        var hide = Ui.Button(this, T("Hide the window"), Close, main: true);
        var note = Ui.Note("");
        _bottom.Content = Ui.Bottom(note, skip, stop, pause, hide);
        string shown = "";
        string lastCopied = "";
        _refresh = () =>
        {
            var p = task.Now;
            bool isChecking = p.Step == PhoneStep.Checking, isWaiting = p.Step is PhoneStep.WaitingForPhone or PhoneStep.WaitingForDisk;
            Mark(copySign, isChecking ? 2 : 1);
            Mark(checkSign, isChecking ? 1 : 0);
            (copyBar.Visibility, checkBar.Visibility) = (isChecking ? Visibility.Collapsed : Visibility.Visible, isChecking ? Visibility.Visible : Visibility.Collapsed);
            double percent = p.Bytes > 0 ? p.BytesDone * 100.0 / p.Bytes : 0;
            string numbers = p.Step == PhoneStep.Listing ? T("Reading the list of photos…") : $"{percent:0}%  •  {PhoneTexts.CountOf(p)}" + (p.Speed > 0 && !isWaiting ? $"  •  {p.Speed / 1048576:0.0} MB/s" : "") + (p.Left != null ? "  •  " + PhoneTexts.Left(p.Left) : "");
            if (isChecking)
            {
                checkBar.Value = percent;
                checkText.Text = T("The program reads the files from the disk again and compares them with what the phone sent.") + "\n" + numbers;
                copyText.Text = lastCopied;
            }
            else
            {
                copyBar.Value = percent;
                copyText.Text = numbers + (p.FileName.Length > 0 && !isWaiting ? "\n" + p.FileName : "");
                checkText.Text = T("The program will read the files from the disk again and compare them with what the phone sent.");
                if (p.Files > 0) lastCopied = PhoneTexts.CountOf(p);
            }
            skip.Visibility = isChecking ? Visibility.Visible : Visibility.Collapsed;
            pause.Content = task.IsPaused ? T("Continue") : T("Pause");
            note.Text = isChecking ? T("Without verifying, space on the phone cannot be freed.") : System.Windows.Forms.SystemInformation.PowerStatus.PowerLineStatus == System.Windows.Forms.PowerLineStatus.Offline ? T("Connect the computer to power.") : T("The computer stays awake as long as it copies.");
            string now = $"{task.IsPaused} {isWaiting} {p.Step} {p.Missing}";
            if (now == shown) return;
            shown = now;
            warning.Content = task.IsPaused ? Box("BgSurface", "BorderSubtle", T("Paused"), T("Nothing is lost. You can also close the program or the computer and finish tomorrow."))
                : isWaiting ? Box("CmpDiffBg", "AccentAmber", PhoneTexts.StepOf(p), T("Nothing is lost. You can also close the program or the computer and finish tomorrow."))
                : Box("BgSurface", "BorderSubtle", "", T("Do not unplug the phone or the disk. If the cable comes loose, the work waits and goes on."));
        };
        return Stack(where, warning, Card(copy, check, result));
    }

    // ── Page: what came of it ──

    private StackPanel ResultPage()
    {
        var task = _task!;
        var entries = task.Journal.Entries;
        var good = entries.Where(e => e.IsChecked && !e.IsDeleted).ToList();
        var copied = entries.Where(e => e.State == PhoneCopyState.Copied && !e.IsChecked).ToList();
        var present = entries.Where(e => e.State == PhoneCopyState.Present).ToList();
        var missed = entries.Where(e => e.State == PhoneCopyState.Missed).ToList();
        int left = entries.Count(e => e.State is PhoneCopyState.None or PhoneCopyState.Begun);
        string Sum(List<PhoneEntry> all) => $"{all.Count:N0} ({PhoneTexts.Size(all.Sum(e => e.Size))})";

        var page = Stack(Ui.Text($"{task.Job.PhoneName}  →  {task.Target}", size: 13));
        if (task.End != PhoneEnd.Done)
            page.Children.Add(Box("CmpDiffBg", task.End == PhoneEnd.Cancelled ? "AccentAmber" : "AccentRed", PhoneTexts.EndOf(task), left > 0 ? T("Not copied yet: {0}", left.ToString("N0")) + ". " + T("“Continue” goes on where it stopped.") : ""));
        // What is missing comes first, so that nobody takes the copy for a whole one
        if (missed.Count > 0)
        {
            string why = string.Join("\n", missed.GroupBy(e => PhoneTexts.Reason(e.Reason)).OrderByDescending(g => g.Count()).Take(4).Select(g => $"{g.Count():N0}: {g.Key}"));
            page.Children.Add(Box("CmpDiffBg", "AccentRed", T("Not copied: {0}", Sum(missed)), why, Small(T("Show the list"), () => Report(task, 3))));
        }
        if (good.Count > 0) page.Children.Add(Box("CmpUniqueBg", "AccentGreen", T("Files with a verified copy: {0}", Sum(good)), T("Each was read from the disk again and is identical to what the phone sent.")));
        if (copied.Count > 0) page.Children.Add(Box("BgSurface", "BorderSubtle", T("Copied: {0}", Sum(copied)), T("These copies were not compared.")));
        if (present.Count > 0) page.Children.Add(Box("BgSurface", "BorderSubtle", T("Were in the folder before: {0}", Sum(present)), T("They have the same name and size. Nobody compared their content."), Small(T("Compare with the phone"), () =>
        {
            // It takes as long as copying them, because every byte has to come from the phone
            if (!DialogsService.ShowConfirm(this, T("Compare with the phone"), T("The program reads these files from the phone again, {0}, and compares them with the copies. It takes as long as copying them.", PhoneTexts.Size(present.Sum(e => e.Size))))) return;
            task.Compares = true;
            PhoneTasks.Begin(task.Journal);
            Show_();
        })));
        if (entries.Any(e => e.IsConverted)) page.Children.Add(Box("BgSurface", "BorderSubtle", "", T("iPhone: in Settings › Apps › Photos › Transfer to Mac or PC choose “Keep Originals”, then copy again.")));
        if (good.Count > 0 && task.End == PhoneEnd.Done && !HasSecondCopy(task, good))
        {
            long size = good.Sum(e => e.Size) + (1L << 30);
            var other = OtherDisks(Path.GetPathRoot(task.Target)).Where(d => d.Free > size).OrderByDescending(d => d.Free).FirstOrDefault().Root;
            page.Children.Add(Box("BgSurface", "BorderSubtle", T("You have one copy now, on the disk {0}", Path.GetPathRoot(task.Target).TrimEnd('\\')), T("Disks fail too. A second copy on another disk protects your photos."), other == null ? null : Small(T("Make a second copy…"), () =>
            {
                Leave();
                if (_plan == null) return;
                _plan.TakesElsewhere = true;
                _to.Text = Path.Combine(other, T("From a phone"), PhonePlace.SafeName(task.Job.PhoneName));
            })));
        }

        var delete = Deleting(page, task, good);
        var buttons = new List<Button> { Ui.Button(this, T("Show the report"), () => Report(task, 0)) };
        var folder = Ui.Button(this, T("Open the folder"), () => { if (Directory.Exists(task.Target)) ShowFolder?.Invoke(task.Target); });
        buttons.Add(folder);
        if (left > 0 || missed.Count > 0) buttons.Add(Ui.Button(this, left > 0 ? T("Continue") : T("Retry failed"), () => { PhoneTasks.Begin(task.Journal); Show_(); }));
        else buttons.Add(Ui.Button(this, T("Copy more"), Leave));
        var done = Ui.Button(this, T("Done"), () =>
        {
            if (delete?.IsChecked == true) { AskToDelete(task); return; }
            PhoneTasks.All.Remove(task);
            Close();
        }, main: true);
        if (delete != null)
        {
            delete.Checked += (_, _) => done.Content = T("Next…");
            delete.Unchecked += (_, _) => done.Content = T("Done");
        }
        buttons.Add(done);
        _bottom.Content = Ui.Bottom(null, buttons.ToArray());
        return page;
    }

    /// <summary>What came of deleting, and the choice between keeping and deleting. Keeping is chosen every time.</summary>
    private System.Windows.Controls.RadioButton? Deleting(StackPanel page, PhoneTask task, List<PhoneEntry> good)
    {
        if (task is { CleanEnd: { } end, Clean: { } clean })
        {
            string how = end switch
            {
                PhoneCleanEnd.Cancelled => T("You stopped it. Nothing goes on by itself."),
                PhoneCleanEnd.PhoneLost => T("The phone was disconnected or locked itself, so deleting stopped. It does not go on by itself."),
                PhoneCleanEnd.DiskLost => T("The disk with the copies is not there, so deleting stopped."),
                PhoneCleanEnd.Refused => T("The phone refused three times in a row, so deleting stopped."),
                _ => ""
            };
            if (end == PhoneCleanEnd.Done && clean.FreeBefore >= 0 && clean.FreeAfter - clean.FreeBefore < clean.Freed * 0.8) how = T("The phone has less new space than that. Files in the bin of its gallery still take space: empty it on the phone.");
            page.Children.Insert(1, Box(end == PhoneCleanEnd.Done ? "CmpUniqueBg" : "CmpDiffBg", end == PhoneCleanEnd.Done ? "AccentGreen" : "AccentAmber", T("Deleted from the phone: {0}, freed {1}", clean.Deleted.ToString("N0"), PhoneTexts.Size(clean.Freed)), how));
            var kept = task.Journal.Entries.Where(e => !e.IsDeleted && e.Reason.StartsWith("#", StringComparison.Ordinal)).ToList();
            if (kept.Count > 0)
                page.Children.Insert(2, Box("CmpDiffBg", "AccentAmber", T("Stayed on the phone: {0}", kept.Count.ToString("N0")), string.Join("\n", kept.GroupBy(e => PhoneTexts.Reason(e.Reason)).OrderByDescending(g => g.Count()).Take(4).Select(g => $"{g.Count():N0}: {g.Key}")), Small(T("Show the list"), () => Report(task, 0))));
        }
        if (good.Count == 0 || task.End != PhoneEnd.Done || task.Job.Route == PhoneRoute.Folder) return null;
        string? why = task.Job.Route switch
        {
            PhoneRoute.IPhone => T("Files on an iPhone can only be deleted on the iPhone itself. The program cannot see from Windows whether iCloud Photos are on, and then they would disappear from all your devices."),
            PhoneRoute.CableImages => T("To free the phone here, choose “File transfer” in its USB message."),
            _ => new PhoneDisk(task.Target, task.Job.Volume).IsLocal ? null : T("The copies are on the network or in the cloud, and nobody can check there what is really stored. To free the phone, copy the files to a disk of this computer too.")
        };
        if (why != null) { page.Children.Add(Box("BgSurface", "BorderSubtle", "", why)); return null; }

        var may = task.MayBeDeleted();
        long size = good.Where(e => may.Contains(e.Path)).Sum(e => e.Size);
        if (may.Count == 0) return null;
        System.Windows.Controls.RadioButton Way(string title, string text, bool isOn)
        {
            var words = new StackPanel { Margin = new Thickness(6, -2, 0, 0) };
            words.Children.Add(Ui.Text(title, size: 13, bold: true));
            words.Children.Add(Ui.Note(text));
            var b = new System.Windows.Controls.RadioButton { Content = words, IsChecked = isOn, GroupName = "phone" };
            AutomationProperties.SetName(b, title);
            return b;
        }
        var delete = Way(T("Delete files with a verified copy from the phone"), T("Frees {0}. The program asks once more before it deletes.", PhoneTexts.Size(size)), false);
        page.Children.Add(Ui.Field(T("What to do with the files on the phone"), Card(Way(T("Keep on the phone"), T("Nothing changes. You can come back to this choice at any time."), true), delete), 14));
        return delete;
    }

    /// <summary>The consent is for exactly these files and only for this time. Enter and Esc cancel.</summary>
    private void AskToDelete(PhoneTask task)
    {
        var may = task.MayBeDeleted();
        var entries = task.Journal.Entries.Where(e => !e.IsDeleted).ToList();
        if (entries.Any(e => e.IsChecked && !e.IsCheckedNow))
        {
            // The disk was away since then, so its files are read once more
            PhoneTasks.Begin(task.Journal);
            Show_();
            return;
        }
        var chosen = entries.Where(e => may.Contains(e.Path)).ToList();
        int films = PhoneChoice.Units(chosen.Select(e => new PhoneFile { Path = e.Path, Name = e.Path.Substring(e.Path.LastIndexOf('/') + 1) })).Where(u => u.IsFilm).Sum(u => u.Files.Count);
        string count = chosen.Count.ToString("N0");
        var win = Ui.Dialog(this, T("Delete from the phone"), 560);
        DockPanel Row(string name, string value)
        {
            var v = Ui.Text(value, bold: true);
            v.TextAlignment = TextAlignment.Right;
            var row = new DockPanel();
            var n = Ui.Text(name);
            n.Margin = new Thickness(0, 0, 16, 0);
            row.Children.Add(n);
            row.Children.Add(v);
            return row;
        }
        bool isAgreed = false;
        var yes = Ui.Button(win, T("Delete from the phone: {0}", count), () => { isAgreed = true; win.Close(); });
        Ui.Danger(yes);
        var no = Ui.Button(win, T("Cancel"), win.Close, main: true);
        no.IsCancel = true;
        var all = Stack(Ui.Text(T("Delete {0} files from {1}?", count, task.Job.PhoneName), size: 15, bold: true), Ui.Text(T("This cannot be undone. Files deleted over the cable do not go to the phone's trash.")),
            Card(Row(T("Photos"), (chosen.Count - films).ToString("N0")), Row(T("Videos|phone"), films.ToString("N0")), Row(T("Space freed on the phone"), PhoneTexts.Size(chosen.Sum(e => e.Size))), Row(T("Verified copy"), task.Target),
                Row(T("Stay on the phone"), T("files: {0}", (entries.Count - chosen.Count).ToString("N0")))),
            Box("CmpDiffBg", "AccentAmber", T("A gallery with a cloud"), T("If the phone synchronizes its photos, for example with OneDrive, they may disappear there too. The copy on the disk stays.")));
        if (!HasSecondCopy(task, chosen)) all.Children.Add(Box("BgSurface", "BorderSubtle", "", T("This is the only copy that the program knows about. A second one, on another disk, protects against its failure.")));
        win.Content = Ui.Rows(null, all, Ui.Bottom(null, yes, no));
        win.Loaded += (_, _) => no.Focus();
        win.ShowDialog();
        if (isAgreed) _ = task.DeleteAsync(may);
        Show_();
    }

    private StackPanel CleaningPage()
    {
        var task = _task!;
        var bar = new ProgressBar { Height = 6, Margin = new Thickness(0, 12, 0, 8) };
        var text = Ui.Note("");
        AutomationProperties.SetName(bar, T("Deleting from the phone"));
        _bottom.Content = Ui.Bottom(null, Ui.Button(this, T("Stop|end copying"), task.StopDeleting));
        _refresh = () =>
        {
            var (done, all) = task.CleanStep;
            bar.Value = all > 0 ? done * 100.0 / all : 0;
            text.Text = $"{T("files: {0} of {1}", done.ToString("N0"), all.ToString("N0"))}  •  {T("freed {0}", PhoneTexts.Size(task.Clean?.Freed ?? 0))}";
        };
        return Stack(Ui.Text(T("Deleting from the phone"), size: 15, bold: true), Ui.Note(T("Before every file the program looks once more at its copy and at the file on the phone.")), bar, text,
            Box("BgSurface", "BorderSubtle", "", T("Do not unplug the phone or the disk with the copies. If that happens, deleting stops and does not go on by itself.")));
    }

    /// <summary>Shows a folder in the active panel.</summary>
    public Action<string>? ShowFolder;

    /// <summary>Back to choosing, for another copy.</summary>
    private void Leave()
    {
        if (_task != null) PhoneTasks.All.Remove(_task);
        _isKnown = false;
        Follow(null);
        if (_plan != null) _ = LookForCopiesAsync();
        else if (_from.SelectedItem is Source s) _ = UseAsync(s);
    }

    private static bool HasSecondCopy(PhoneTask task, List<PhoneEntry> good)
    {
        var others = PhoneTasks.Journals(task.Job.Serial).Where(j => j.Job.Volume != task.Job.Volume).ToList();
        return others.Count > 0 && good.All(e => others.Any(j => j.Find(e.Path) is { IsChecked: true } o && o.Size == e.Size && o.Modified == e.Modified));
    }

    // ── The report ──

    private sealed class ReportLine
    {
        public string Name { get; set; } = "";
        public string State { get; set; } = "";
        public string Copy { get; set; } = "";
        public long Bytes { get; set; }
        public string Size => PhoneTexts.Size(Bytes);
        public string Phone { get; set; } = "";
        public int Kind { get; set; }
    }

    private void Report(PhoneTask task, int filter)
    {
        var lines = task.Journal.Entries.Select(e =>
        {
            var (kind, state) = e.IsDeleted ? (4, T("deleted from the phone")) : e.State switch
            {
                PhoneCopyState.Copied when e.SameAs.Length > 0 => (1, T("the same as {0}", e.SameAs.Substring(e.SameAs.LastIndexOf('/') + 1)) + (e.IsChecked ? ", " + T("verified") : "")),
                PhoneCopyState.Copied when e.Reason.StartsWith("#", StringComparison.Ordinal) => (1, T("copied, stays on the phone: {0}", PhoneTexts.Reason(e.Reason))),
                PhoneCopyState.Copied => (1, e.IsChecked ? T("copied and verified") : T("copied")),
                PhoneCopyState.Present => (2, T("was there before")),
                PhoneCopyState.Missed => (3, T("Not copied: {0}", PhoneTexts.Reason(e.Reason))),
                _ => (3, T("not copied yet"))
            };
            string path = e.Path.Split('\n')[0];
            return new ReportLine { Name = path.Substring(path.LastIndexOf('/') + 1), Phone = path, State = state, Copy = e.Copy, Bytes = e.Size, Kind = kind };
        }).OrderByDescending(l => l.Kind == 3).ToList();
        var win = Ui.Dialog(this, T("Report"), 820, 520);
        var table = Ui.Table((T("Name"), nameof(ReportLine.Name), 190), (T("Size"), nameof(ReportLine.Size), 80), (T("Result"), nameof(ReportLine.State), 0), (T("Copy|noun"), nameof(ReportLine.Copy), 240));
        table.Columns[1].SortMemberPath = nameof(ReportLine.Bytes);
        var kinds = Ui.Choice(new[] { (0, T("All files")), (1, T("Copied|files")), (2, T("Were there before")), (3, T("Not copied")), (4, T("Deleted from the phone")) }.Where(k => k.Item1 == 0 || lines.Any(l => l.Kind == k.Item1)), filter);
        void Fill() => table.ItemsSource = lines.Where(l => kinds.SelectedValue is not int k || k == 0 || l.Kind == k).ToList();
        kinds.SelectionChanged += (_, _) => Fill();
        kinds.HorizontalAlignment = HorizontalAlignment.Left;
        kinds.MinWidth = 200;
        Fill();
        var save = Ui.Button(win, T("Save…"), () =>
        {
            var dialog = new Microsoft.Win32.SaveFileDialog { FileName = $"{PhonePlace.SafeName(task.Job.PhoneName)} {task.Job.Created:yyyy-MM-dd}.csv", Filter = "CSV|*.csv" };
            if (dialog.ShowDialog(win) != true) return;
            string Cell(string s) => "\"" + s.Replace("\"", "\"\"") + "\"";
            string separator = CultureInfo.CurrentCulture.TextInfo.ListSeparator;
            try
            {
                File.WriteAllLines(dialog.FileName, new[] { string.Join(separator, new[] { T("Name"), T("Size"), T("Result"), T("Copy|noun") }.Select(Cell)) }
                    .Concat(lines.Select(l => string.Join(separator, Cell(l.Phone), l.Bytes, Cell(l.State), Cell(l.Copy)))), new System.Text.UTF8Encoding(true));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(win, T("Report"), ex.Message, "✕", "#EF4444"); }
        });
        win.Content = Ui.Rows(table, kinds, table, Ui.Bottom(null, save, Ui.Close(win)));
        win.ShowDialog();
    }
}
