using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Controls;

/// <summary>
/// "Share": prepares a copy without the place where a photo was taken, and opens the messenger or the page that it is
/// for. The user puts it in there and sends it; the program never does.
/// </summary>
internal sealed partial class SharePanel
{
    /// <summary>So many files go to a page at once.</summary>
    private const int Most = 30;
    private const double Width = 356;

    private readonly Window _window;
    private readonly List<string> _paths;
    private readonly bool _isBorrowed, _hasFolder;
    private readonly Action<string> _tell;
    private readonly int _photos;

    /// <summary>Folders, or more files than a page takes: they go as one ZIP.</summary>
    private readonly bool _isPacked;
    private long _size; // of the files as they are
    private ShareWork? _work;
    private bool _isSmall = ShareOptions.IsSmall, _isClean = true, _filmHasPlace;

    /// <summary>Somebody wants the copies, so closing the small window does not end the work.</summary>
    private bool _isWanted;

    private readonly Popup _popup = new() { StaysOpen = false, AllowsTransparency = true, PopupAnimation = PopupAnimation.None };
    private readonly TextBlock _about = Ui.Note(""), _where = Ui.Note("");
    private readonly StackPanel _whereLine = new() { Orientation = Orientation.Horizontal };
    private readonly ToggleButton[] _sizes = new ToggleButton[2];

    /// <param name="isBorrowed">The file was fetched from somewhere and is deleted soon.</param>
    /// <param name="tell">Says something where the user looks.</param>
    private SharePanel(Window window, IEnumerable<string> paths, bool isBorrowed, Action<string> tell)
    {
        (_window, _paths, _isBorrowed, _tell) = (window, paths.ToList(), isBorrowed, tell);
        _hasFolder = _paths.Exists(Directory.Exists);
        _photos = _hasFolder ? 0 : _paths.Count(ShareCopy.IsPhoto);
        _isPacked = _hasFolder || _paths.Count > Most;
    }

    /// <summary>Opens over the button, or in the middle of the window. By mail it goes at once.</summary>
    public static void Show(Window window, FrameworkElement? button, IEnumerable<string> paths, bool isBorrowed, bool byMail, Action<string> tell)
    {
        var share = new SharePanel(window, paths, isBorrowed, tell);
        share._size = share._paths.Sum(p => new FileInfo(SafeCopy.Long(p)) is { Exists: true } file ? file.Length : 0);
        if (byMail) { share.Prepare(); share.Go(new Way(WayKind.Mail)); }
        else share.Open(button);
    }

    private void Open(FrameworkElement? button)
    {
        var all = Build();
        var frame = new Border { Child = all, Width = Width, Padding = new Thickness(14, 13, 14, 13), CornerRadius = new CornerRadius(11), BorderThickness = new Thickness(1), SnapsToDevicePixels = true };
        frame.SetResourceReference(Border.BackgroundProperty, "BgPopup");
        frame.SetResourceReference(Border.BorderBrushProperty, "BorderControl");
        // The arrows go over the tiles as they lie, and the keyboard stays inside
        KeyboardNavigation.SetDirectionalNavigation(frame, KeyboardNavigationMode.Contained);
        KeyboardNavigation.SetTabNavigation(frame, KeyboardNavigationMode.Cycle);
        AutomationProperties.SetName(frame, T("Share"));
        frame.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) { e.Handled = true; _popup.IsOpen = false; }
        };
        _popup.Child = frame;
        ThemeService.DressLike(_window, frame);
        (_popup.PlacementTarget, _popup.Placement, _popup.VerticalOffset) = (button ?? (UIElement)_window.Content, button != null ? PlacementMode.Top : PlacementMode.Center, button != null ? -6 : 0);
        if (button != null) _popup.HorizontalOffset = (button.ActualWidth - Width) / 2;
        var before = Keyboard.FocusedElement;
        _popup.Opened += (_, _) => all.MoveFocus(new TraversalRequest(FocusNavigationDirection.First));
        _popup.Closed += (_, _) =>
        {
            if (!_isWanted) _work?.Stop();
            if (before is UIElement { IsVisible: true }) Keyboard.Focus(before);
        };
        _popup.IsOpen = true;
        Prepare();
    }

    // ── What is in it ──

    private StackPanel Build()
    {
        var all = new StackPanel();
        all.Children.Add(Head());

        var ways = new UniformGrid { Rows = 1, Margin = new Thickness(-3, 12, -3, 0) };
        void Add(string symbol, string title, WayKind kind) => ways.Children.Add(Tile(symbol, title, new Way(kind)));
        Add("copy", T("Copy"), WayKind.Copy);
        Add("mail", T("E-mail"), WayKind.Mail);
        if (SystemShare.HasBluetooth) Add("bluetooth", "Bluetooth", WayKind.Bluetooth);
        Add("window", "Windows", WayKind.Windows);
        var system = (Button)ways.Children[ways.Children.Count - 1];
        system.ToolTip = T("Windows Sharing");
        AutomationProperties.SetName(system, T("Windows Sharing"));
        all.Children.Add(ways);

        var places = SharePlaces.Load();
        var title = Ui.Text(T("My places"), "TextSecondary", 11.5, true);
        title.Margin = new Thickness(1, 11, 0, 3);
        all.Children.Add(title);
        var grid = new UniformGrid { Columns = 3, Margin = new Thickness(-3, 0, -3, 0) };
        int n = 0;
        foreach (string id in places.Chosen)
        {
            if (places.Find(id) is not { } place) continue;
            var tile = Tile(place.Symbol, place.Title, new Way(WayKind.Place, place));
            // "Facebook, page, 3 of 6" for those who hear it
            AutomationProperties.SetName(tile, $"{place.Title}, {place.Word}, {T("{0} of {1}", ++n, places.Chosen.Count)}");
            tile.IsEnabled = place.CanOpen;
            grid.Children.Add(tile);
        }
        if (n > 0) all.Children.Add(grid);

        var line = new DockPanel { Margin = new Thickness(-6, 5, -6, 0), LastChildFill = false };
        if (!places.Chosen.Contains(ShareOptions.LastPlace) && places.Find(ShareOptions.LastPlace) is { CanOpen: true } last)
            line.Children.Add(Ui.Quiet(_window, T("Last: {0}", last.Title), () => Go(new Way(WayKind.Place, last))));
        var more = Ui.Quiet(_window, T("More Places…"), () =>
        {
            _isWanted = true;
            _popup.IsOpen = false;
            if (new SharePlacesWindow(_window).Ask() is { } place) Go(new Way(WayKind.Place, place)); else _work?.Stop();
        });
        DockPanel.SetDock(more, Dock.Right);
        line.Children.Add(more);
        all.Children.Add(line);
        AddSettings(all);
        return all;
    }

    private Button Tile(string symbol, string title, Way way)
    {
        bool isLow = way.Kind == WayKind.Place;
        var tile = new Button { Style = (Style)_window.FindResource("ActionButton"), Height = isLow ? 36 : 58, Margin = new Thickness(3), Padding = new Thickness(4, 2, 4, 2) };
        var sign = (FrameworkElement)Symbols.Of(symbol, tile)!;
        if (sign is System.Windows.Shapes.Path path) (path.Width, path.Height, path.StrokeThickness) = isLow ? (15, 15, 1.3) : (19, 19, 1.5);
        else if (sign is TextBlock glyph) (glyph.FontSize, glyph.Foreground) = (isLow ? 15 : 19, tile.Foreground);
        if (sign is TextBlock) sign.SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { Source = tile });
        var text = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = FontWeights.Normal, FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
        if (isLow)
        {
            var line = new DockPanel();
            sign.Margin = new Thickness(0, 0, 7, 0);
            line.Children.Add(sign);
            line.Children.Add(text);
            tile.Content = line;
        }
        else
        {
            var column = new StackPanel();
            (sign.HorizontalAlignment, sign.Margin, text.HorizontalAlignment) = (HorizontalAlignment.Center, new Thickness(0, 1, 0, 5), HorizontalAlignment.Center);
            column.Children.Add(sign);
            column.Children.Add(text);
            tile.Content = column;
        }
        AutomationProperties.SetName(tile, title);
        tile.Click += (_, _) => Go(way);
        return tile;
    }

    /// <summary>Up to three small pictures, the name and the size.</summary>
    private DockPanel Head()
    {
        var line = new DockPanel();
        var images = new Canvas { Width = 50 + 20 * Math.Min(2, _paths.Count - 1), Height = 36, Margin = new Thickness(0, 0, 11, 0) };
        for (int i = 0; i < Math.Min(3, _paths.Count); i++)
        {
            var image = SmallPicture(_paths[i], 48, 34, 4);
            Canvas.SetLeft(image, i * 20);
            images.Children.Add(image);
        }
        line.Children.Add(images);
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var name = Ui.Text(_paths.Count == 1 ? Album.NameOf(_paths[0].TrimEnd('\\')) : T(_photos == _paths.Count ? "Photos: {0}" : "Files: {0}", _paths.Count), size: 13, bold: true);
        (name.TextWrapping, name.TextTrimming) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        texts.Children.Add(name);
        var about = new List<string>();
        if (_size > 0) about.Add(FileEntryItem.FormatBytes(_size));
        if (_photos > 0 && _paths.Find(ShareCopy.IsConverted) is { } other) about.Add(T("{0} will become JPEG", ShareCopy.EndingOf(other).ToUpperInvariant()));
        if (_isPacked) about.Add(T("it will go as one ZIP"));
        _about.Text = string.Join(", ", about);
        texts.Children.Add(_about);
        line.Children.Add(texts);
        return line;
    }

    /// <summary>The icon of the file, until its picture is there.</summary>
    internal static Border SmallPicture(string path, double width, double height, double corner, Action<BitmapSource>? ready = null)
    {
        string kind = Directory.Exists(path) ? "dir" : FileEntryItem.KindOf(Path.GetExtension(path));
        var picture = new Border { Width = width, Height = height, CornerRadius = new CornerRadius(corner), BorderThickness = new Thickness(1) };
        picture.SetResourceReference(Border.BackgroundProperty, "BgSurface");
        picture.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");
        double side = Math.Min(height - 6, 72);
        picture.Child = new Image { Source = new DrawingImage(FileIcons.Get(kind)), Width = side, Height = side };
        async void Read()
        {
            var made = await Task.Run(() => kind == "img" ? Pictures.Read(path, (int)(width * 2), out _) : kind == "video" ? ShellFile.Frame(path, (int)(width * 2), out _, out _) : null);
            if (made == null) return;
            picture.Child = null;
            picture.Background = new ImageBrush(made) { Stretch = Stretch.UniformToFill };
            ready?.Invoke(made);
        }
        Read();
        return picture;
    }

    /// <summary>What is taken out of the copy, and how large it is. Nothing for files where that means nothing.</summary>
    private void AddSettings(StackPanel all)
    {
        bool Has(string kind) => _paths.Exists(p => FileEntryItem.KindOf(Path.GetExtension(p)) == kind);
        var part = new StackPanel();
        var sign = (System.Windows.Shapes.Path)Symbols.Of("placeMark", _sizes[0] = SizeButton(true))!;
        (sign.Width, sign.Height, sign.Margin) = (11, 13, new Thickness(0, 2, 5, 0));
        System.Windows.Data.BindingOperations.ClearBinding(sign, System.Windows.Shapes.Shape.StrokeProperty);
        sign.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "AccentAmber");
        _where.MaxWidth = Width - 70;
        _whereLine.Children.Add(sign);
        _whereLine.Children.Add(_where);
        // For photos its room is kept, so nothing moves when it is known
        _whereLine.Visibility = _photos > 0 ? Visibility.Hidden : Visibility.Collapsed;
        _where.Text = " ";
        if (_photos > 0)
        {
            var clean = new CheckBox { Content = T("Remove place and camera data"), IsChecked = true };
            // A screen reader changes it without a click
            RoutedEventHandler change = (_, _) => { _isClean = clean.IsChecked == true; Prepare(); };
            clean.Checked += change;
            clean.Unchecked += change;
            _whereLine.Margin = new Thickness(26, 2, 0, 0);
            part.Children.Add(clean);
            part.Children.Add(_whereLine);
        }
        void Note(string text) { var note = Ui.Note(text); note.Margin = new Thickness(0, part.Children.Count > 0 ? 7 : 0, 0, 0); part.Children.Add(note); }
        if (Has("video"))
        {
            Note(T("The program does not remove the place from videos."));
            if (_photos == 0) part.Children.Add(_whereLine);
        }
        if (Has("doc") || Has("book") || Has("sheet") || Has("pdf")) Note(T("A document can contain the name of its author."));
        if (_hasFolder) Note(T("Photos in a folder keep all their data, also the place."));
        if (_photos > 0)
        {
            _sizes[1] = SizeButton(false);
            var line = new DockPanel { Margin = new Thickness(0, 9, 0, 0) };
            var both = new StackPanel { Orientation = Orientation.Horizontal };
            both.Children.Add(_sizes[0]);
            both.Children.Add(_sizes[1]);
            DockPanel.SetDock(both, Dock.Right);
            line.Children.Add(both);
            var title = Ui.Text(T("Size"));
            title.VerticalAlignment = VerticalAlignment.Center;
            line.Children.Add(title);
            part.Children.Add(line);
        }
        if (part.Children.Count == 0) return;
        var border = new Border { Height = 1, Margin = new Thickness(-14, 9, -14, 11) };
        border.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
        all.Children.Add(border);
        all.Children.Add(part);
    }

    private string NameOfSize(bool isSmall) => isSmall ? T("To send") : $"{T("Original|size")}, {FileEntryItem.FormatBytes(_size)}";

    private ToggleButton SizeButton(bool isSmall)
    {
        var button = new ToggleButton { Style = (Style)_window.FindResource("SignToggle"), IsChecked = _isSmall == isSmall, Height = 30, Content = NameOfSize(isSmall) };
        button.Checked += (_, _) =>
        {
            if (_isSmall == isSmall) return;
            _isSmall = ShareOptions.IsSmall = isSmall;
            _sizes[isSmall ? 1 : 0].IsChecked = false;
            Prepare();
        };
        // One of them is always on
        button.Unchecked += (_, _) => { if (_isSmall == isSmall) button.IsChecked = true; };
        return button;
    }

    // ── The copies are made while the user still chooses ──

    private void Prepare()
    {
        _work?.Stop();
        // The size that was not known in the end
        if (_work is { IsDone: false } old && _sizes[1] != null) _sizes[old.IsSmall ? 0 : 1].Content = NameOfSize(old.IsSmall);
        if (_photos == 0) LookAtFilms();
        if (_isPacked) return;
        _work = new ShareWork(_paths, _isSmall, _isClean, ShowSizes);
        ShowSizes();
    }

    private void ShowSizes()
    {
        if (_photos == 0 || _work is not { } work || _sizes[1] == null) return;
        var (size, places) = work.Sum();
        string exact = work.IsDone ? FileEntryItem.FormatBytes(size) : T("counting…");
        _sizes[work.IsSmall ? 0 : 1].Content = $"{T(work.IsSmall ? "To send" : "Original|size")}, {exact}";
        if (places > 0) SayWhere(_photos == 1 ? T("This photo records where it was taken") : T("The place is recorded in {0} of {1} photos", places, _photos));
    }

    private void SayWhere(string text) => (_where.Text, _whereLine.Visibility) = (text, Visibility.Visible);

    /// <summary>A film tells where it was made, too, but nothing is taken out of it.</summary>
    private async void LookAtFilms()
    {
        var films = _paths.Where(p => FileEntryItem.KindOf(Path.GetExtension(p)) == "video").Take(Most).ToList();
        if (films.Count == 0) return;
        _filmHasPlace = await Task.Run(() => films.Exists(f => FileFacts.Read(f, "video").Place != null));
        if (_filmHasPlace) SayWhere(T("This video records where it was made"));
    }
}
