using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Image = System.Windows.Controls.Image;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Services;

/// <summary>Shows a file large without opening its program: pictures, PDF, text, sound, films, and what fills a folder.</summary>
public static class QuickLookService
{
    private const int TextLimit = 2 * 1024 * 1024;

    public static void Show(Window owner, string path)
    {
        bool isFolder = Directory.Exists(path);
        if (!isFolder && !File.Exists(path)) return;
        var file = new FileInfo(path);
        string name = Path.GetFileName(path.TrimEnd('\\')) is { Length: > 0 } own ? own : path;
        string kind = isFolder ? "dir" : new FileEntryItem { Name = name, FullPath = path, Extension = file.Extension.TrimStart('.').ToUpperInvariant() }.FileKind;

        var area = SystemParameters.WorkArea;
        var win = new Window
        {
            Title = name, Owner = owner, WindowStartupLocation = WindowStartupLocation.CenterOwner, MinWidth = 520, MinHeight = 300,
            Width = Math.Min(area.Width, kind == "audio" ? 620 : 980), Height = Math.Min(area.Height, kind == "audio" ? 350 : 680)
        };
        ThemeService.UseDarkColors(win);
        win.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "BgPrimary");
        win.SetResourceReference(System.Windows.Controls.Control.ForegroundProperty, "TextPrimary");

        var info = Ui.Note("");
        info.TextWrapping = TextWrapping.NoWrap;
        info.TextTrimming = TextTrimming.CharacterEllipsis;
        info.VerticalAlignment = VerticalAlignment.Center;
        void Describe(string more) => info.Text = string.Join("   •   ",
            new[] { isFolder ? "" : FileEntryItem.FormatBytes(file.Length), more, file.LastWriteTime.ToString("g") }.Where(x => x.Length > 0));
        Describe("");

        void OpenElsewhere()
        {
            try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }); }
            catch (System.ComponentModel.Win32Exception ex) { DialogsService.ShowInfo(win, name, ex.Message, "✕", "#EF4444"); }
        }
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Ui.Button(win, T("Show in Explorer"), () => Process.Start("explorer.exe", $"/select,\"{path}\"")));
        buttons.Children.Add(Ui.Button(win, T("Open"), OpenElsewhere));
        foreach (UIElement b in buttons.Children) b.Focusable = false; // Space closes the window
        var bottom = new DockPanel { Margin = new Thickness(14, 8, 14, 9) };
        DockPanel.SetDock(buttons, Dock.Right);
        bottom.Children.Add(buttons);
        bottom.Children.Add(info);
        var bar = new Border { Child = bottom, BorderThickness = new Thickness(0, 1, 0, 0) };
        bar.SetResourceReference(Border.BackgroundProperty, "BgCard");
        bar.SetResourceReference(Border.BorderBrushProperty, "BorderSubtle");

        var body = new Border();
        var root = new DockPanel();
        DockPanel.SetDock(bar, Dock.Bottom);
        root.Children.Add(bar);
        root.Children.Add(body);
        win.Content = root;

        using var closed = new CancellationTokenSource();
        PlayerView? player = null;
        if (kind is "audio" or "video")
        {
            player = new PlayerView(win, path, kind == "audio", OpenElsewhere);
            player.FullScreenChanged += on => bar.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
            body.Child = player;
        }
        win.PreviewKeyDown += (_, e) =>
        {
            if (e.Handled || (e.Key != Key.Escape && (e.Key != Key.Space || player != null))) return;
            e.Handled = true;
            win.Close();
        };
        win.Closed += (_, _) => { closed.Cancel(); player?.Dispose(); };
        if (isFolder) win.Loaded += async (_, _) => await ShowFolderAsync(body, path, closed.Token);
        else if (player == null) win.Loaded += async (_, _) => await ShowFileAsync(win, body, path, kind, Describe, closed.Token);
        win.ShowDialog();
    }

    private static async Task ShowFileAsync(Window win, Border body, string path, string kind, Action<string> describe, CancellationToken closed)
    {
        body.Child = Center(Ui.Note(T("Opening…")));
        int width = (int)(SystemParameters.WorkArea.Width * VisualTreeHelper.GetDpi(win).DpiScaleX);
        string size = "";
        var picture = kind == "img" ? await Task.Run(() => Pictures.Load(path, width, out size)) : null;
        if (closed.IsCancellationRequested) return;
        if (picture != null)
        {
            describe(size);
            var image = new Image { Source = picture, StretchDirection = StretchDirection.DownOnly, Margin = new Thickness(12) };
            RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
            body.Child = image;
            return;
        }

        if (kind == "pdf" && await Task.Run(() => PdfFile.Open(path)) is { PageCount: > 0 } pdf)
        {
            if (closed.IsCancellationRequested) return;
            describe(T("Pages: {0}", pdf.PageCount));
            var pages = new PdfView(pdf);
            body.Child = pages;
            pages.Focus();
            return;
        }

        var (text, isCut) = await Task.Run(() => ReadText(path));
        if (closed.IsCancellationRequested) return;
        if (text != null && kind != "pdf")
        {
            if (isCut) describe(T("The first {0} are shown.", FileEntryItem.FormatBytes(TextLimit)));
            var box = MakeTextBox(text);
            body.Child = box;
            box.Focus();
            return;
        }

        var about = new StackPanel();
        about.Children.Add(new Image { Source = new DrawingImage(FileIcons.Get(kind, usual: !ThemeService.IsDark)), Width = 96, Height = 96, Margin = new Thickness(0, 0, 0, 16) });
        var name = Ui.Text(Path.GetFileName(path), size: 16, bold: true);
        var note = Ui.Note(T("There is no preview for this kind of file."));
        name.TextAlignment = note.TextAlignment = TextAlignment.Center;
        note.Margin = new Thickness(0, 6, 0, 0);
        about.Children.Add(name);
        about.Children.Add(note);
        body.Child = Center(about);
    }

    private static FrameworkElement Center(FrameworkElement content)
    {
        content.HorizontalAlignment = HorizontalAlignment.Center;
        content.VerticalAlignment = VerticalAlignment.Center;
        content.MaxWidth = 640;
        content.Margin = new Thickness(24);
        return content;
    }

    private static TextBox MakeTextBox(string text)
    {
        var box = new TextBox
        {
            Text = text, IsReadOnly = true, IsUndoEnabled = false, BorderThickness = new Thickness(0), Padding = new Thickness(14, 10, 14, 10), VerticalContentAlignment = VerticalAlignment.Top,
            FontFamily = new System.Windows.Media.FontFamily("Cascadia Mono, Consolas"), FontSize = 12.5,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        box.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "BgInput");
        return box;
    }

    /// <summary>Null when the file is not text: text has no zero bytes, except in UTF-16, which begins with a mark.</summary>
    private static (string? Text, bool IsCut) ReadText(string path)
    {
        try
        {
            using var file = new FileStream(SafeCopy.Long(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[Math.Min(TextLimit, file.Length)];
            int read = 0, n;
            while (read < bytes.Length && (n = file.Read(bytes, read, bytes.Length - read)) > 0) read += n;
            bool isUnicode = read >= 2 && (bytes[0], bytes[1]) is (0xFF, 0xFE) or (0xFE, 0xFF);
            if (!isUnicode && Array.IndexOf(bytes, (byte)0, 0, Math.Min(read, 1 << 16)) >= 0) return (null, false);
            bool isCut = file.Length > read;
            return (TextFiles.Decode(bytes, read, isCut).Text, isCut);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return (ex.Message, false); }
    }

    // ── A folder ──

    /// <summary>Counts everything inside and lists the largest files; the numbers grow while the disk is being read.</summary>
    private static async Task ShowFolderAsync(Border body, string path, CancellationToken closed)
    {
        const int shown = 40;
        var largest = new List<(string Name, long Size, DateTime Modified)>();
        long files = 0, folders = 0, bytes = 0;
        var box = MakeTextBox(T("Calculating…"));
        body.Child = box;
        box.Focus();

        string Report()
        {
            var sb = new StringBuilder();
            sb.AppendLine(T("Files: {0}, folders: {1}, together {2}", files.ToString("N0"), folders.ToString("N0"), FileEntryItem.FormatBytes(bytes)));
            sb.AppendLine().AppendLine(T("The largest files:"));
            lock (largest)
                foreach (var (name, size, modified) in largest) sb.AppendLine($"{FileEntryItem.FormatBytes(size),12}   {modified:d}   {name}");
            return sb.ToString();
        }

        var work = Task.Run(() =>
        {
            var stack = new Stack<string>();
            stack.Push(path);
            while (stack.Count > 0 && !closed.IsCancellationRequested)
            {
                string folder = stack.Pop();
                foreach (var e in DirectoryReader.TryRead(folder))
                {
                    string full = Path.Combine(folder, e.Name);
                    if (e.IsDirectory)
                    {
                        folders++;
                        if (!e.IsLink) stack.Push(full);
                        continue;
                    }
                    files++;
                    bytes += e.Size;
                    if (largest.Count == shown && e.Size <= largest[shown - 1].Size) continue;
                    lock (largest)
                    {
                        int at = largest.FindIndex(x => x.Size < e.Size);
                        largest.Insert(at < 0 ? largest.Count : at, (full.Substring(path.Length).TrimStart('\\'), e.Size, e.Modified));
                        if (largest.Count > shown) largest.RemoveAt(shown);
                    }
                }
            }
        });
        while (await Task.WhenAny(work, Task.Delay(300)) != work && !closed.IsCancellationRequested) box.Text = Report() + "\n" + T("Calculating…");
        if (!closed.IsCancellationRequested) box.Text = Report();
    }
}
