using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Threading;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using MenuItem = System.Windows.Controls.MenuItem;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>The player for films and sound, with its buttons, keys and subtitles.</summary>
internal sealed class PlayerView : Grid, IDisposable
{
    private const string PlaySign = "", PauseSign = "", SoundSign = "", MutedSign = "", RotateSign = "", SubtitleSign = "", FullScreenSign = "";

    // Volume, speed and the size of subtitles stay the same for the next film
    private static double _volume = StartValues.Volume, _speed = StartValues.Speed, _textSize = 24;
    private static bool _isMuted;
    private static SpectrumView.Kind _kind;

    private readonly Window _window;
    private string _path;
    private readonly bool _isAudio;
    private readonly Action _openElsewhere;
    private readonly Grid _stage = new();
    private readonly Border _deck = new() { Padding = new Thickness(16, 8, 16, 10), BorderThickness = new Thickness(0, 1, 0, 0) };
    private readonly Slider _time = new() { IsMoveToPointEnabled = true, Focusable = false, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 10, 0) };
    private readonly Slider _sound = new() { Maximum = 1, Width = 90, IsMoveToPointEnabled = true, Focusable = false, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _now = Ui.Text("0:00", size: 12), _length = Ui.Text("0:00", "TextSecondary", 12);
    private readonly TextBlock _words, _message;
    private readonly Button _play, _mute, _speedButton, _again, _previous, _next;
    private readonly DispatcherTimer _timer = new();
    private readonly DispatcherTimer _hide = new() { Interval = TimeSpan.FromSeconds(2.5) };
    private readonly SpectrumView? _spectrum;

    private IPlayback _media;
    private readonly bool _isPhoneFilm;
    private bool _isNative, _triedBoth, _isPlaying = true, _isMoving, _isShowing, _isFailed, _isFullScreen, _isResumed;
    private int _angle, _messageTicks;
    private double _shift, _place;
    private readonly System.Windows.Input.MouseEventHandler _onMouse;
    private Subtitles? _subtitles;
    private FilmTracks? _tracks;
    private CancellationTokenSource _reading = new();
    private int _voice = -1; // Windows chooses
    private double? _returnTo;
    private int _losses;
    private Popup? _still;
    private FilmFrames? _frames;

    /// <param name="deckPlace">Where the buttons are. Those of the file before stay there until this moment.</param>
    /// <param name="turn">Goes to the next (true) or the previous file.</param>
    public PlayerView(Window window, string path, bool isAudio, Action openElsewhere, Decorator deckPlace, Action<bool> turn)
    {
        _window = window;
        _path = path;
        _isAudio = isAudio;
        _openElsewhere = openElsewhere;
        RowDefinitions.Add(new RowDefinition());
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Children.Add(_stage);
        if (isAudio)
        {
            _spectrum = new SpectrumView { Shown = _kind, Margin = new Thickness(18, 14, 18, 10) };
            _stage.Children.Add(_spectrum);
        }
        else Background = System.Windows.Media.Brushes.Black;

        _words = new TextBlock
        {
            FontSize = _textSize, FontWeight = FontWeights.SemiBold, Foreground = System.Windows.Media.Brushes.White, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false,
            Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 1, Opacity = 1 }
        };
        _message = Ui.Text("", size: 13);
        _message.VerticalAlignment = VerticalAlignment.Center;

        // ── Buttons ──

        _play = MakeButton(PauseSign, T("Play / pause (Space)"), Toggle, "PrimaryButton");
        _mute = MakeButton(SoundSign, T("Mute (M)"), () => Mute(!_isMuted));
        _speedButton = MakeButton("1×", T("Speed"), ShowSpeeds);
        var left = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Left };
        _previous = MakeButton("\uE892", "", () => turn(false));
        _next = MakeButton("\uE893", "", () => turn(true));
        ShowTurns("", false, false);
        left.Children.Add(_previous);
        left.Children.Add(MakeButton("−10", "←", () => Move(-10)));
        left.Children.Add(_play);
        left.Children.Add(MakeButton("+10", "→", () => Move(10)));
        left.Children.Add(_next);
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        right.Children.Add(_speedButton);
        if (_spectrum != null)
        {
            Button? kind = null;
            kind = MakeButton(KindTitle, "", () =>
            {
                _spectrum.Shown = _kind = (SpectrumView.Kind)(((int)_kind + 1) % 3);
                kind!.Content = KindTitle;
            });
            right.Children.Add(kind);
        }
        else
        {
            right.Children.Add(MakeButton(RotateSign, T("Rotate (R, Shift+R)"), () => Rotate(90)));
            Button? words = null;
            words = MakeButton(SubtitleSign, T("Subtitles and languages (C)"), () => ShowSubtitleMenu(words!));
            right.Children.Add(words);
            right.Children.Add(MakeButton(FullScreenSign, T("Full screen (F)"), () => FullScreenAsked?.Invoke(!_isFullScreen)));
        }
        right.Children.Add(_mute);
        right.Children.Add(_sound);
        System.Windows.Automation.AutomationProperties.SetName(_sound, T("Volume|sound"));
        System.Windows.Automation.AutomationProperties.SetName(_time, T("Position|playback"));

        var line = new DockPanel();
        DockPanel.SetDock(_length, Dock.Right);
        line.Children.Add(_now);
        line.Children.Add(_length);
        line.Children.Add(_time);
        var buttons = new Grid { Margin = new Thickness(0, 6, 0, 0) };
        buttons.Children.Add(left);
        _again = Ui.Button(window, T("From the Beginning"), () => { MoveTo(0); _again!.Visibility = Visibility.Collapsed; _message.Text = ""; });
        (_again.Visibility, _again.Focusable, _again.Margin) = (Visibility.Collapsed, false, new Thickness(10, 0, 0, 0));
        var middle = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
        middle.Children.Add(_message);
        middle.Children.Add(_again);
        buttons.Children.Add(middle);
        buttons.Children.Add(right);
        var rows = new StackPanel();
        rows.Children.Add(line);
        rows.Children.Add(buttons);
        _deck.Child = rows;
        _deck.VerticalAlignment = VerticalAlignment.Bottom;
        _deck.SetResourceReference(Border.BackgroundProperty, "BgCard");
        _deck.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        deckPlace.Child = _deck;

        // Films of phones are usually HEVC, which only the second way plays
        string type = Path.GetExtension(path).ToLowerInvariant();
        _isNative = _isPhoneFilm = !isAudio && (type is ".mov" or ".m4v" or ".3gp" || path.Any(c => c is >= '' and <= ''));
        // Without the decoder there would be sound and a black picture
        var missing = isAudio ? new List<string>() : Codecs.MissingFor(path);
        _media = missing.Count > 0 ? new NoPlayback() : Open();
        if (missing.Count > 0) ExplainCodecs(missing);
        if (!isAudio)
        {
            FindSubtitles();
            _time.MouseMove += (_, e) => ShowStill(e);
            _time.MouseLeave += (_, _) => HideStill();
        }

        _time.AddHandler(Thumb.DragStartedEvent, new DragStartedEventHandler((_, _) => _isMoving = true));
        _time.AddHandler(Thumb.DragCompletedEvent, new DragCompletedEventHandler((_, _) => { _isMoving = false; MoveTo(_time.Value); }));
        _time.ValueChanged += (_, _) =>
        {
            if (_isMoving) _now.Text = Clock(_time.Value);
            else if (!_isShowing) MoveTo(_time.Value);
        };
        _sound.Value = _volume;
        _sound.ValueChanged += (_, _) =>
        {
            _media.Volume = _volume = _sound.Value;
            if (_isMuted) Mute(false);
        };

        _timer.Interval = TimeSpan.FromMilliseconds(100);
        _timer.Tick += (_, _) => Tick();
        _timer.Start();
        _hide.Tick += (_, _) =>
        {
            if (!_isFullScreen || !_isPlaying || _deck.IsMouseOver) return;
            _deck.Visibility = Visibility.Collapsed;
            _window.Cursor = System.Windows.Input.Cursors.None;
        };
        _stage.MouseLeftButtonDown += (_, e) => { if (e.ClickCount == 2 && !_isAudio) FullScreenAsked?.Invoke(!_isFullScreen); };
        System.Windows.Point last = default;
        window.PreviewMouseMove += _onMouse = (_, e) =>
        {
            var at = e.GetPosition(window);
            if (at == last) return; // a change of the layout is reported as a movement too
            last = at;
            ShowDeck();
        };
    }

    /// <summary>The user wants the whole screen, or gives it back.</summary>
    public event Action<bool>? FullScreenAsked;

    /// <summary>It plays, or cannot.</summary>
    public event Action? StateChanged;
    public event Action? Ended;
    public bool IsFailed => _isFailed;

    /// <summary>The buttons can lie on the picture.</summary>
    public bool AllowsOverlay => _media.AllowsOverlay;

    /// <summary>The buttons to the files beside this one. An empty kind has none.</summary>
    public void ShowTurns(string kind, bool canGoBack, bool canGoOn)
    {
        _previous.Visibility = _next.Visibility = kind.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        (_previous.IsEnabled, _next.IsEnabled) = (canGoBack, canGoOn);
        PreviewBar.Tell(_previous, PreviewBar.TurnTitle(kind, false));
        PreviewBar.Tell(_next, PreviewBar.TurnTitle(kind, true));
    }

    private static string KindTitle => _kind switch { SpectrumView.Kind.Bars => T("Bars"), SpectrumView.Kind.Wave => T("Wave"), _ => T("Both|spectrum") };

    internal static string Clock(double seconds)
    {
        var t = TimeSpan.FromSeconds(Math.Max(0, seconds));
        return t.TotalHours >= 1 ? $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Minutes}:{t.Seconds:00}";
    }

    private Button MakeButton(string sign, string tip, Action action, string style = "ActionButton")
    {
        bool isIcon = sign[0] is >= '' and <= '';
        var b = new Button { Content = sign, Style = (Style)_window.FindResource(style), Focusable = false, Margin = new Thickness(0, 0, 6, 0), Padding = new Thickness(10, 5, 10, 6), MinWidth = 40, FontSize = isIcon ? 14 : 12 };
        if (isIcon) b.FontFamily = new System.Windows.Media.FontFamily("Segoe MDL2 Assets");
        if (tip.Length > 0) b.ToolTip = tip;
        System.Windows.Automation.AutomationProperties.SetName(b, tip.Length > 1 ? tip : sign);
        b.Click += (_, _) => action();
        return b;
    }

    // ── Playing ──

    private IPlayback Open()
    {
        IPlayback media = _isNative ? new NativePlayback(_path, _voice < 0 ? -1 : _tracks!.StreamOf(_voice), _tracks?.Voices.Count ?? 0) : new WpfPlayback(_path, isFilm: !_isAudio);
        media.Failed += reason => { if (media == _media) OnFailed(reason); }; // one that is closed may still complain
        media.Ended += () =>
        {
            if (media != _media) return;
            _isPlaying = false;
            ShowPlaying();
            ShowDeck();
            Ended?.Invoke();
        };
        if (_isAudio) media.View.Visibility = Visibility.Hidden;
        _stage.Children.Insert(0, media.View);
        media.Volume = _volume;
        media.IsMuted = _isMuted;
        if (_isNative && _returnTo is { } place) (media.Position, _isResumed) = (TimeSpan.FromSeconds(place), true);
        if (_isPlaying) media.Play(); else media.Pause();
        if (_speed != 1) media.Speed = _speed;
        _speedButton.Content = $"{_speed}×";
        _mute.Content = _isMuted ? MutedSign : SoundSign;

        // Subtitles go over the picture, or below it where nothing can lie on top
        ((System.Windows.Controls.Panel?)_words.Parent)?.Children.Remove(_words);
        bool over = media.AllowsOverlay;
        (over ? _stage : this).Children.Add(_words);
        SetRow(_words, over ? 0 : 1);
        _words.Margin = over ? new Thickness(40, 0, 40, 24) : new Thickness(40, 6, 40, 8);
        return media;
    }

    private void ExplainCodecs(List<string> missing)
    {
        ProblemLog.Error("media", "codec", string.Join(", ", missing), _path);
        _isFailed = true;
        _isPlaying = false;
        ShowPlaying();
        var place = new Border();
        place.Child = Codecs.Explain(_window, _path, missing, _openElsewhere, () =>
        {
            _stage.Children.Remove(place);
            _isFailed = false;
            _isPlaying = true;
            _media = Open();
            ShowPlaying();
            StateChanged?.Invoke();
        });
        _stage.Children.Add(place);
    }

    private void OnFailed(string reason)
    {
        if (_isFailed) return;
        _stage.Children.Remove(_media.View);
        _media.Dispose();
        if (_voice >= 0)
        {
            (_voice, _isNative, _returnTo, _isResumed) = (-1, _isPhoneFilm, _place, false);
            _media = Open();
            Say(T("Windows cannot play this sound."));
            return;
        }
        if (!_isAudio && _isResumed && ++_losses <= 3)
        {
            // Windows gives up some MKV after a jump. Going to the place before the start is the way that always works
            (_isNative, _returnTo) = (true, _place);
            _media = Open();
            return;
        }
        if (!_isAudio && !_triedBoth)
        {
            _triedBoth = true;
            _isNative = !_isNative;
            _media = Open();
            return;
        }
        _isFailed = true;
        _isPlaying = false;
        var number = System.Text.RegularExpressions.Regex.Match(reason, "0x[0-9A-Fa-f]{8}");
        ProblemLog.Error("media", number.Success ? number.Value : "app", reason, _path);
        ShowPlaying();
        var title = Ui.Text(T("Windows cannot play this file by itself."), size: 15, bold: true);
        // What Windows said, with its number, is in the problem log
        bool isCut = !_isAudio && Codecs.IsCut(_path);
        var text = Ui.Note(T(isCut ? "This video is damaged or not complete." : "The file may be damaged, or it needs another program."));
        title.TextAlignment = text.TextAlignment = TextAlignment.Center;
        text.Margin = new Thickness(0, 8, 0, 16);
        var open = Ui.Button(_window, T("Open in another program"), _openElsewhere, main: true);
        open.HorizontalAlignment = HorizontalAlignment.Center;
        var note = new StackPanel { MaxWidth = 520, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(24) };
        note.Children.Add(title);
        note.Children.Add(text);
        note.Children.Add(open);
        Background = null;
        _stage.Children.Clear();
        _stage.Children.Add(note);
        StateChanged?.Invoke();
    }

    private void Tick()
    {
        if (_spectrum != null) (_spectrum.Volume, _spectrum.IsPlaying) = (_volume, _isPlaying && !_isMuted && !_isFailed && _media.Position > TimeSpan.Zero);
        if (_isFailed) return;
        double duration = _media.Duration.TotalSeconds, now = duration > 0 ? _media.Position.TotalSeconds : 0;
        if (duration > 0)
        {
            if (!_isResumed)
            {
                _isResumed = true;
                double stopped = _returnTo ?? PlaybackPositions.Get(_path);
                if (stopped > 0 && stopped < duration)
                {
                    MoveTo(now = stopped);
                    if (_returnTo == null)
                    {
                        Say(T("Continued at {0}", Clock(stopped)));
                        _messageTicks += 3000; // time enough for the button
                        _again.Visibility = Visibility.Visible;
                    }
                }
            }
            if (!_isMoving)
            {
                _isShowing = true;
                _time.Maximum = duration;
                _time.Value = now;
                _isShowing = false;
                _now.Text = Clock(now);
            }
            if (now > 0 && _stage.Background != null && _place > 0) _stage.Background = null;
            if (now > _returnTo + 2) _losses = 0;
            if (now > 0) _place = now;
            _length.Text = Clock(duration);
        }
        string words = _subtitles?.At(now - _shift) ?? "";
        if (_words.Text != words) _words.Text = words;
        _words.Visibility = words.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_message.Text.Length > 0 && Environment.TickCount - _messageTicks > 2500) (_message.Text, _again.Visibility) = ("", Visibility.Collapsed);
    }

    private void ShowPlaying() => _play.Content = _isPlaying ? PauseSign : PlaySign;

    /// <summary>The buttons, after a file that could not be played can be.</summary>
    public void ShowDeckIn(Decorator place) => place.Child = _deck;

    /// <summary>Plays, waits, or changes between them.</summary>
    public void Play(bool? on)
    {
        if (on != _isPlaying) Toggle();
    }

    private void Toggle()
    {
        if (_isFailed) return;
        if (_isPlaying) _media.Pause();
        else
        {
            if (_media.Duration > TimeSpan.Zero && _media.Position >= _media.Duration - TimeSpan.FromSeconds(0.2)) _media.Position = TimeSpan.Zero;
            _media.Play();
        }
        _isPlaying = !_isPlaying;
        ShowPlaying();
        ShowDeck();
    }

    private void Move(double seconds) => MoveTo(_media.Position.TotalSeconds + seconds);

    private void MoveTo(double seconds)
    {
        double duration = _media.Duration.TotalSeconds;
        if (duration <= 0 || _isFailed) return;
        seconds = Math.Max(0, Math.Min(duration - 0.05, seconds));
        _media.Position = TimeSpan.FromSeconds(_place = seconds);
        _now.Text = Clock(seconds);
    }

    private void ShowSpeeds() => ShowMenu(_speedButton, StartValues.Speeds.Select(s => MakeItem($"{s}×", () =>
    {
        _media.Speed = _speed = s;
        _speedButton.Content = $"{s}×";
    }, s == _speed)));

    private void Mute(bool on)
    {
        _media.IsMuted = _isMuted = on;
        _mute.Content = on ? MutedSign : SoundSign;
    }

    private void ChangeVolume(double by)
    {
        _sound.Value = Math.Max(0, Math.Min(1, _sound.Value + by));
        Say($"{T("Volume|sound")}: {_sound.Value:P0}");
    }

    private void Rotate(int by)
    {
        _angle = (_angle + by) % 360;
        if (_media.Rotate(_angle)) return;
        _angle = 0;
        Say(T("The picture of this video cannot be rotated."));
    }

    /// <summary>A short note between the buttons.</summary>
    public void Say(string text)
    {
        _message.Text = text;
        _again.Visibility = Visibility.Collapsed;
        _messageTicks = Environment.TickCount;
        ShowDeck();
    }

    // ── Full screen ──

    /// <summary>The window has the whole screen now, or not any more.</summary>
    public void ShowFullScreen(bool on)
    {
        _isFullScreen = on;
        ShowDeck();
    }

    // ── A new name while it plays ──

    /// <summary>Lets go of the file, and keeps what is needed to go on: the place, the pause, the speed, the turn and the subtitles.</summary>
    public void Release()
    {
        if (_isFailed) return;
        (_returnTo, _isResumed) = (_media.Duration > TimeSpan.Zero ? _media.Position.TotalSeconds : _returnTo, false);
        HideStill();
        if (_media.AllowsOverlay && _stage.ActualWidth >= 1 && _stage.ActualHeight >= 1)
        {
            // The last picture stays on the screen
            double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var still = new System.Windows.Media.Imaging.RenderTargetBitmap((int)(_stage.ActualWidth * dip), (int)(_stage.ActualHeight * dip), 96 * dip, 96 * dip, PixelFormats.Pbgra32);
            still.Render(_stage);
            _stage.Background = new ImageBrush(still);
        }
        _stage.Children.Remove(_media.View);
        _media.Dispose();
        _media = new NoPlayback();
    }

    /// <summary>Goes on after <see cref="Release"/>, under the name that the file has now.</summary>
    public void GoOn(string path)
    {
        _path = path;
        if (_isFailed) return;
        _media = Open();
        if (!_media.Rotate(_angle)) _angle = 0;
        StateChanged?.Invoke();
    }

    /// <summary>The file has another name, and the player did not mind.</summary>
    public string FilePath
    {
        set
        {
            _path = value;
            HideStill();
            _tracks?.Follow(value);
        }
    }

    /// <summary>In full screen the buttons come back when the mouse moves, and leave again soon after.</summary>
    private void ShowDeck()
    {
        _deck.Visibility = Visibility.Visible;
        _window.Cursor = null;
        _hide.Stop();
        if (_isFullScreen) _hide.Start();
    }

    // ── The picture above the time ──

    private void ShowStill(System.Windows.Input.MouseEventArgs e)
    {
        if (_isFailed || _media.Duration == TimeSpan.Zero || _time.Template.FindName("PART_Track", _time) is not Track track) return;
        if (_still == null)
        {
            var image = new System.Windows.Controls.Image { Width = StillWidth, Height = StillWidth * 9 / 16, Stretch = Stretch.Uniform };
            var clock = Ui.Text("", size: 11.5);
            clock.HorizontalAlignment = HorizontalAlignment.Center;
            var card = new Border { Child = new StackPanel { Children = { image, clock } }, Padding = new Thickness(5, 5, 5, 3), CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1) };
            card.SetResourceReference(Border.BackgroundProperty, "BgCard");
            card.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
            _still = new Popup { Child = card, PlacementTarget = _time, Placement = PlacementMode.Relative, AllowsTransparency = true, IsHitTestVisible = false, VerticalOffset = -StillWidth * 9 / 16 - 36 };
        }
        double seconds = Math.Max(0, Math.Min(_time.Maximum, track.ValueFromPoint(e.GetPosition(track))));
        _still.HorizontalOffset = Math.Max(0, Math.Min(_time.ActualWidth - StillWidth - 12, e.GetPosition(_time).X - StillWidth / 2 - 6));
        var stack = (StackPanel)((Border)_still.Child).Child;
        ((TextBlock)stack.Children[1]).Text = Clock(seconds);
        FilmFrames? frames = null;
        frames = _frames ??= new FilmFrames(_path, (int)(StillWidth * 2), (_, picture) => Dispatcher.BeginInvoke(new Action(() =>
        {
            if (_frames == null || _frames != frames) return; // the pointer has left meanwhile
            ((System.Windows.Controls.Image)stack.Children[0]).Source = picture;
            _still.IsOpen = true;
        })));
        frames.Ask(seconds);
    }

    private const double StillWidth = 176;

    private void HideStill()
    {
        _frames?.Dispose();
        _frames = null;
        if (_still != null) _still.IsOpen = false;
    }

    // ── Subtitles and voices ──

    /// <summary>Those next to the film, otherwise those inside it in the language of the user, unless that is what is spoken.</summary>
    private async void FindSubtitles()
    {
        var cancel = _reading.Token;
        var (beside, tracks) = await Task.Run(() => (Subtitles.Beside(_path).Select(Subtitles.Load).FirstOrDefault(s => s != null), FilmTracks.Read(_path)));
        if (cancel.IsCancellationRequested) return;
        _tracks = tracks;
        if (beside != null) _subtitles = beside;
        else if (tracks != null && !(tracks.Voices.Count > 0 && tracks.Voices[0].IsIn(CurrentCode)) && tracks.Texts.Find(t => t.IsIn(CurrentCode)) is { } mine) Use(mine);
    }

    private void Use(Subtitles? subtitles)
    {
        _reading.Cancel();
        _reading = new();
        (_subtitles, _shift) = (subtitles, 0);
    }

    private void Use(FilmTracks.Track inside)
    {
        Use((Subtitles?)null);
        double duration = _media.Duration.TotalSeconds;
        _subtitles = _tracks!.Load(inside, duration > 0 ? _media.Position.TotalSeconds / duration : 0, _reading.Token);
    }

    /// <summary>By itself the second way of playing takes the first voice as Windows counts them.</summary>
    private int Voice => _voice >= 0 || !_isNative ? Math.Max(0, _voice) : _tracks!.StreamOf(0);

    /// <summary>The first way of playing knows only one voice, so the film goes on in the other one.</summary>
    private void UseVoice(int voice)
    {
        if (voice == Voice || _isFailed) return;
        (_returnTo, _isResumed) = (_media.Position.TotalSeconds, false);
        _stage.Children.Remove(_media.View);
        _media.Dispose();
        (_voice, _isNative) = voice == 0 && !_isPhoneFilm ? (-1, false) : (voice, true);
        _media = Open();
        _isPlaying = true;
        ShowPlaying();
        if (!_media.Rotate(_angle)) _angle = 0;
        StateChanged?.Invoke();
    }

    private void Shift(double by)
    {
        if (_subtitles == null) return;
        _shift += by;
        Say(T("Subtitles shifted by {0} s", _shift.ToString("+0.0;-0.0;0.0")));
    }

    private void ShowSubtitleMenu(Button button)
    {
        void Load(string file)
        {
            if (Subtitles.Load(file) is { } loaded) Use(loaded); else Say(T("There are no subtitles in this file."));
        }
        void Choose()
        {
            var dialog = new Microsoft.Win32.OpenFileDialog
            {
                Title = T("Choose a file with subtitles"), InitialDirectory = Path.GetDirectoryName(_path),
                Filter = "SRT, VTT, ASS, SUB, TXT|" + string.Join(";", Subtitles.Extensions.Select(e => "*" + e))
            };
            if (dialog.ShowDialog(_window) == true) Load(dialog.FileName);
        }
        void Enlarge(double by) => _words.FontSize = _textSize = Math.Max(12, Math.Min(60, _textSize + by));

        var files = Subtitles.Beside(_path);
        if (_subtitles is { Inside: null } && !files.Contains(_subtitles.Path)) files.Add(_subtitles.Path);
        var items = new List<object> { MakeItem(T("No Subtitles"), () => Use((Subtitles?)null), _subtitles == null) };
        if (_tracks != null) items.AddRange(_tracks.Texts.Select((t, i) => MakeItem(t.Title(i + 1), () => Use(t), t == _subtitles?.Inside)));
        items.AddRange(files.Select(f => MakeItem(Path.GetFileName(f), () => Load(f), f == _subtitles?.Path)));
        if (_tracks is { HasPictures: true, Texts.Count: 0 }) items.Add(new MenuItem { Header = T("The subtitles inside this video are pictures, which cannot be shown."), IsEnabled = false });
        items.Add(new Separator());
        items.Add(MakeItem(T("Subtitles from a file…"), Choose));
        if (_subtitles != null)
        {
            items.Add(new Separator());
            items.Add(MakeItem(T("Subtitles 0.5 s earlier (G)"), () => Shift(-0.5)));
            items.Add(MakeItem(T("Subtitles 0.5 s later (H)"), () => Shift(0.5)));
            items.Add(MakeItem(T("Larger subtitles"), () => Enlarge(4)));
            items.Add(MakeItem(T("Smaller subtitles"), () => Enlarge(-4)));
        }
        if (_tracks is { Voices.Count: > 1 })
        {
            items.Add(new Separator());
            items.AddRange(_tracks.Voices.Select((v, i) => MakeItem(T("Sound: {0}", v.Title(i + 1)), () => UseVoice(i), i == Voice)));
        }
        ShowMenu(button, items);
    }

    private static MenuItem MakeItem(string title, Action action, bool isChecked = false)
    {
        var item = new MenuItem { Header = title.Replace("_", "__"), IsChecked = isChecked };
        item.Click += (_, _) => action();
        return item;
    }

    private static void ShowMenu(Button button, IEnumerable<object> items)
    {
        var menu = new System.Windows.Controls.ContextMenu { PlacementTarget = button, Placement = PlacementMode.Top };
        foreach (var item in items) menu.Items.Add(item);
        menu.IsOpen = true;
    }

    // ── Keys ──

    public void OnKey(KeyEventArgs e)
    {
        if (e.Key == Key.Escape && _isFullScreen) { e.Handled = true; FullScreenAsked?.Invoke(false); return; }
        if (_isFailed || (Keyboard.Modifiers & ~ModifierKeys.Shift) != 0) return;
        bool shift = Keyboard.Modifiers == ModifierKeys.Shift;
        double duration = _media.Duration.TotalSeconds;
        void Step(double by)
        {
            if (_isPlaying) Toggle();
            Move(by);
        }

        e.Handled = true;
        switch (e.Key)
        {
            case Key.Space or Key.K or Key.P: Toggle(); break;
            case Key.Left: Move(shift ? -60 : -10); break;
            case Key.Right: Move(shift ? 60 : 10); break;
            case Key.Home: MoveTo(0); break;
            case Key.End: MoveTo(duration - 5); break;
            case >= Key.D0 and <= Key.D9: MoveTo(duration * (e.Key - Key.D0) / 10); break;
            case >= Key.NumPad0 and <= Key.NumPad9: MoveTo(duration * (e.Key - Key.NumPad0) / 10); break;
            case Key.OemComma: Step(-0.04); break;
            case Key.OemPeriod: Step(0.04); break;
            case Key.Up: ChangeVolume(0.05); break;
            case Key.Down: ChangeVolume(-0.05); break;
            case Key.M: Mute(!_isMuted); break;
            case Key.R when !_isAudio: Rotate(shift ? 270 : 90); break;
            case Key.F when !_isAudio: FullScreenAsked?.Invoke(!_isFullScreen); break;
            case Key.G when !_isAudio: Shift(-0.5); break;
            case Key.H when !_isAudio: Shift(0.5); break;
            case Key.C when !_isAudio: ShowDeck(); ShowSubtitleMenu(_play); break;
            default: e.Handled = false; break;
        }
    }

    public void Dispose()
    {
        _timer.Stop();
        _hide.Stop();
        _reading.Cancel();
        HideStill();
        _spectrum?.Dispose();
        _window.PreviewMouseMove -= _onMouse;
        _window.Cursor = null;
        if (_isFailed) return;
        double duration = _media.Duration.TotalSeconds;
        if (duration > 0) PlaybackPositions.Set(_path, _media.Position.TotalSeconds, duration);
        _media.Dispose();
        // The buttons stay on the screen until the next file has its own
        (_media, _isFailed) = (new NoPlayback(), true);
    }
}
