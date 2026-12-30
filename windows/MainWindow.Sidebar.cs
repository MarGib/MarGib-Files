using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using ProgressBar = System.Windows.Controls.ProgressBar;

namespace MarGibFiles;

/// <summary>The panel on the left: places, bookmarks, cloud folders, disks and tools.</summary>
public partial class MainWindow
{
    private sealed class DriveEntry
    {
        public string Root = "", Label = "";
        public long Free, Total;
        public DriveType Type;
        public string Letter => Root.TrimEnd('\\');
    }

    private const string IconDesktop = "M3,4 H21 V16 H3 Z M8,20 H16 M12,16 V20";
    private const string IconDownloads = "M12,3 V15 M7,10 L12,15 L17,10 M4,20 H20";
    private const string IconDocuments = "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9,13 H16 M9,17 H14";
    private const string IconPictures = "M3,5 H21 V19 H3 Z M8,10 A1.5,1.5 0 1,0 8.01,10 M3,16 L8,11 L13,16 L16,13 L21,18";
    private const string IconMusic = "M9,18 V6 L20,4 V16 M9,18 A2.5,2.5 0 1,1 4,18 A2.5,2.5 0 1,1 9,18 M20,16 A2.5,2.5 0 1,1 15,16 A2.5,2.5 0 1,1 20,16";
    private const string IconVideos = "M3,6 H15 V18 H3 Z M15,10 L21,7 V17 L15,14 Z";
    private const string IconHome = "M3,11 L12,3 L21,11 M5,10 V20 H19 V10";
    internal const string IconCloud = "M7,18 H18 A4,4 0 0,0 18,10 A5.5,5.5 0 0,0 7.2,8.5 A4,4 0 0,0 7,18 Z";
    internal const string IconDisk = "M7,5 H17 L21,13 V18 A1.5,1.5 0 0 1 19.5,19.5 H4.5 A1.5,1.5 0 0 1 3,18 V13 Z M3,13 H21 M17,16.3 H17.1";
    private const string IconUsb = "M8,3 H16 V9 H8 Z M6,9 H18 V18 A3,3 0 0 1 15,21 H9 A3,3 0 0 1 6,18 Z M10.5,5.8 V6.2 M13.5,5.8 V6.2";
    internal const string IconNetwork = "M12,3 A9,9 0 1,0 12,21 A9,9 0 1,0 12,3 M3,12 H21 M12,3 A13,13 0 0,1 12,21 M12,3 A13,13 0 0,0 12,21";
    private const string IconBookmark = "M12,4.5 L14.3,9.4 L19.6,10 L15.6,13.6 L16.8,18.9 L12,16.2 L7.2,18.9 L8.4,13.6 L4.4,10 L9.7,9.4 Z";
    private const string IconPast = "M12,3.5 A8.5,8.5 0 1,0 12.01,3.5 M12,7.5 V12 L15.2,14";
    private const string IconPhone = "M7,2 H17 A2,2 0 0,1 19,4 V20 A2,2 0 0,1 17,22 H7 A2,2 0 0,1 5,20 V4 A2,2 0 0,1 7,2 Z M10,18 H14";

    private static readonly (string Name, string Folder)[] CloudFolders = { ("OneDrive", "OneDrive"), ("Google Drive", "Google Drive"), ("Dropbox", "Dropbox"), ("iCloud Drive", "iCloudDrive"), ("MEGA", "MEGA") };

    private static List<(string Name, string Path)> Clouds() =>
        CloudFolders.Select(c => (c.Name, Path: Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), c.Folder))).Where(c => Directory.Exists(c.Path)).ToList();

    private static string DriveIcon(DriveType type) => type switch { DriveType.Removable => IconUsb, DriveType.Network => IconNetwork, _ => IconDisk };

    private List<DriveEntry> _drives = new() { new DriveEntry { Root = @"C:\", Type = DriveType.Fixed } };
    private readonly List<(Button Row, string Path)> _sidebarRows = new();
    private bool _sidebarVisible = true;

    /// <summary>
    /// Reads the disks in the background. A sleeping network disk can take many seconds to answer,
    /// so each one is asked on its own thread and shows its letter until then.
    /// </summary>
    private async Task RefreshDrivesAsync(bool notify = false)
    {
        var before = _drives;
        var found = await Task.Run(() => DriveInfo.GetDrives()
            .Where(d => d.DriveType is DriveType.Fixed or DriveType.Removable or DriveType.Network or DriveType.CDRom or DriveType.Ram)
            .Select(d => (Drive: d, Task: Reading(d))).ToList());
        await Task.WhenAny(Task.WhenAll(found.Select(x => x.Task)), Task.Delay(1500));
        ShowDrives(found.Select(x => x.Task.Status == TaskStatus.RanToCompletion ? x.Task.Result : before.FirstOrDefault(d => d.Root == x.Drive.Name) ?? new DriveEntry { Root = x.Drive.Name, Type = x.Drive.DriveType }));

        if (notify)
        {
            _ = Task.Run(PhoneTasks.ForgetChecks);
            _ = PhoneTasks.ResumeAsync();
            foreach (var d in _drives.Where(d => before.All(b => b.Root != d.Root)))
                ShowToast($"{T("Connected")}: {d.Letter} {d.Label}");
            foreach (var d in before.Where(b => _drives.All(x => x.Root != b.Root)))
                ShowToast($"{T("Disconnected")}: {d.Letter} {d.Label}");
        }

        if (found.Any(x => !x.Task.IsCompleted))
        {
            await Task.WhenAll(found.Select(x => x.Task));
            ShowDrives(found.Select(x => x.Task.Result));
        }
    }

    /// <summary>A disk that has not answered yet is not asked again meanwhile.</summary>
    private Task<DriveEntry?> Reading(DriveInfo d)
    {
        lock (_reading)
        {
            if (!_reading.TryGetValue(d.Name, out var task) || task.IsCompleted) _reading[d.Name] = task = Task.Run(() => ReadDrive(d));
            return task;
        }
    }
    private readonly Dictionary<string, Task<DriveEntry?>> _reading = new();

    private void ShowDrives(IEnumerable<DriveEntry?> drives)
    {
        _drives = drives.Where(d => d != null).Select(d => d!).ToList();
        BuildSidebar();
    }

    private static DriveEntry? ReadDrive(DriveInfo d)
    {
        try
        {
            if (!d.IsReady) return d.DriveType == DriveType.Network ? new DriveEntry { Root = d.Name, Type = d.DriveType } : null;
            return new DriveEntry { Root = d.RootDirectory.FullName, Label = d.VolumeLabel ?? "", Free = d.AvailableFreeSpace, Total = d.TotalSize, Type = d.DriveType };
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private void BuildSidebar()
    {
        if (SidebarStack == null) return;
        SidebarStack.Children.Clear();
        _sidebarRows.Clear();
        string user = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string Special(Environment.SpecialFolder f) => Environment.GetFolderPath(f);

        AddHeading(T("Places"));
        AddPlace(IconHome, T("Home"), user);
        AddPlace(IconDesktop, T("Desktop"), Special(Environment.SpecialFolder.DesktopDirectory));
        AddPlace(IconDownloads, T("Downloads"), Path.Combine(user, "Downloads"));
        AddPlace(IconDocuments, T("Documents"), Special(Environment.SpecialFolder.MyDocuments));
        AddPlace(IconPictures, T("Pictures"), Special(Environment.SpecialFolder.MyPictures));
        AddPlace(IconMusic, T("Music"), Special(Environment.SpecialFolder.MyMusic));
        AddPlace(IconVideos, T("Videos"), Special(Environment.SpecialFolder.MyVideos));

        if (Bookmarks.All.Count > 0)
        {
            AddHeading(T("Bookmarks"));
            foreach (string path in Bookmarks.All)
                AddRow(IconBookmark, Bookmarks.NameOf(path), path, menu =>
                {
                    AddMenuItem(menu, T("Rename Bookmark…"), () => { RenameBookmark(path); return Task.CompletedTask; });
                    AddMenuItem(menu, T("Remove from Bookmarks"), () => { ToggleBookmark(path); return Task.CompletedTask; });
                });
        }

        AddProjects();

        var clouds = Clouds();
        if (clouds.Count > 0)
        {
            AddHeading(T("Cloud"));
            foreach (var c in clouds) AddRow(IconCloud, c.Name, c.Path);
        }

        AddServers();
        AddPhones();

        AddHeading(T("Disks"));
        foreach (var d in _drives) AddDrive(d);

        MarkSidebar();
    }

    private TextBlock AddHeading(string text)
    {
        var t = new TextBlock { Text = text, FontSize = 11, FontWeight = FontWeights.SemiBold, Margin = new Thickness(10, SidebarStack.Children.Count == 0 ? 2 : 12, 4, 3) };
        t.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondary");
        SidebarStack.Children.Add(t);
        return t;
    }

    private void AddPlace(string icon, string label, string path)
    {
        if (!string.IsNullOrWhiteSpace(path) && Directory.Exists(path)) AddRow(icon, label, path);
    }

    private void AddRow(string icon, string label, string path, Action<ContextMenu>? more = null) => AddRow(RowContent(icon, label), path, path, more);

    private Button AddRow(UIElement content, string path, string tip, Action<ContextMenu>? more, string? name = null)
    {
        var row = MakeRow(content, $"{tip}\n{T("Click: active panel • Alt+click: opposite panel")}", name);
        GoesTo(row, path, more);
        SidebarStack.Children.Add(row);
        return row;
    }

    /// <param name="more">Adds to the menu of the right button what only this row can do.</param>
    private void GoesTo(Button row, string path, Action<ContextMenu>? more = null)
    {
        AcceptFiles(row, path);
        row.MouseRightButtonUp += (_, e) =>
        {
            e.Handled = true;
            var menu = new ContextMenu();
            AddMenuItem(menu, T("Open"), () => NavigateAsync(_leftActive, path));
            AddMenuItem(menu, T("Open in the Other Panel"), () => NavigateAsync(!_leftActive, path));
            more?.Invoke(menu);
            menu.IsOpen = true;
        };
        row.Click += async (_, _) => await NavigateAsync(Keyboard.Modifiers.HasFlag(ModifierKeys.Alt) ? !_leftActive : _leftActive, path);
        _sidebarRows.Add((row, path));
    }

    /// <param name="name">For a screen reader, when the words that are seen are not enough.</param>
    private Button MakeRow(UIElement content, string tip, string? name = null)
    {
        var row = new Button { Content = content, Style = (Style)FindResource("SidebarRow"), ToolTip = tip };
        System.Windows.Automation.AutomationProperties.SetName(row, name ?? Controls.Ui.TextIn(content));
        return row;
    }

    private static UIElement RowContent(string icon, string label)
    {
        var dock = new DockPanel();
        dock.Children.Add(RowIcon(icon));
        var text = new TextBlock { Text = label, FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        text.SetResourceReference(TextBlock.ForegroundProperty, "TextPrimary");
        dock.Children.Add(text);
        return dock;
    }

    private static System.Windows.Shapes.Path RowIcon(string data)
    {
        var p = new System.Windows.Shapes.Path
        {
            Width = 16, Height = 16, Stretch = Stretch.Uniform, StrokeThickness = 1.6,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round,
            Data = Geometry.Parse(data), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0)
        };
        p.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "AccentBlue");
        return p;
    }

    private void AddDrive(DriveEntry d)
    {
        var info = new StackPanel();
        info.Children.Add(Line(d.Label.Length > 0 ? $"{d.Letter}  {d.Label}" : d.Letter, 12.5, "TextPrimary"));
        if (d.Total > 0)
        {
            int percent = (int)Math.Round(100.0 * (d.Total - d.Free) / d.Total);
            var use = new DockPanel { Margin = new Thickness(0, 3, 0, 1) };
            var number = Line($"{percent}%", 11, "TextSecondary");
            number.Margin = new Thickness(8, 0, 0, 0);
            DockPanel.SetDock(number, Dock.Right);
            use.Children.Add(number);
            var bar = new ProgressBar { Value = percent, Height = 5, VerticalAlignment = VerticalAlignment.Center };
            System.Windows.Automation.AutomationProperties.SetName(bar, d.Letter);
            bar.SetResourceReference(ForegroundProperty, percent >= 90 ? "AccentRed" : "AccentBlue");
            bar.SetResourceReference(BackgroundProperty, "BorderSubtle");
            use.Children.Add(bar);
            info.Children.Add(use);
            info.Children.Add(Line($"{Models.FileEntryItem.FormatSpace(d.Total - d.Free, d.Total)} / {Models.FileEntryItem.FormatSpace(d.Total)}", 11, "TextSecondary"));
            info.Children.Add(Line(T("Free {0}", Models.FileEntryItem.FormatSpace(d.Free)), 11, "TextSecondary"));
        }

        var dock = new DockPanel();
        var icon = RowIcon(DriveIcon(d.Type));
        icon.VerticalAlignment = VerticalAlignment.Top;
        icon.Margin = new Thickness(0, 1, 10, 0);
        dock.Children.Add(icon);
        bool canEject = d.Type is DriveType.Removable or DriveType.CDRom;
        if (canEject)
        {
            var eject = new Button { Content = "⏏", Style = (Style)FindResource("QuietButton"), VerticalAlignment = VerticalAlignment.Top, ToolTip = $"{T("Safely eject")} {d.Letter}" };
            System.Windows.Automation.AutomationProperties.SetName(eject, (string)eject.ToolTip);
            eject.Click += async (_, e) => { e.Handled = true; await EjectDriveAsync(d.Root); };
            DockPanel.SetDock(eject, Dock.Right);
            dock.Children.Add(eject);
        }
        dock.Children.Add(info);

        var row = MakeRow(dock, T("Click: active panel • Alt+click: opposite panel"));
        GoesTo(row, d.Root, menu => { if (canEject) AddMenuItem(menu, T("Eject"), () => EjectDriveAsync(d.Root)); });
        SidebarStack.Children.Add(row);

        static TextBlock Line(string text, double size, string color)
        {
            var t = new TextBlock { Text = text, FontSize = size, TextTrimming = TextTrimming.CharacterEllipsis };
            t.SetResourceReference(TextBlock.ForegroundProperty, color);
            return t;
        }
    }

    /// <summary>Marks the place in which the active panel is: the folder itself, or the disk that holds it.</summary>
    private void MarkSidebar()
    {
        if (_leftTabs.Count == 0 || _rightTabs.Count == 0) return;
        string path = ActiveTab.Path;
        var best = _sidebarRows.FirstOrDefault(r => string.Equals(r.Path.TrimEnd('\\'), path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase));
        if (best.Row == null && path.Length > 0)
        {
            string root = ActiveTab.Place != null ? ActiveTab.Place.Parts(path)[0].Path : Path.GetPathRoot(path) ?? "";
            best = _sidebarRows.LastOrDefault(r => r.Path.Equals(root, StringComparison.OrdinalIgnoreCase));
        }
        foreach (var (row, _) in _sidebarRows)
            if (row == best.Row) row.SetResourceReference(BackgroundProperty, "SelectionIdleBg");
            else row.ClearValue(BackgroundProperty);
    }
}
