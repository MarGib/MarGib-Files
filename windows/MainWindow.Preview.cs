using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>The preview pane on the right (Ctrl+Q). Files are read in the background, and only as much as is shown.</summary>
public partial class MainWindow
{
    private const int PreviewTextBytes = 16 * 1024;
    private int _previewLoad;

    private async void UpdateInlinePreview(FileEntryItem? item)
    {
        int load = ++_previewLoad;
        if (!_showPreviewPane) return;
        if (item == null || item.IsParentEntry || item.IsRemote && ActiveTab.Place == null)
        {
            TxtPreviewTitle.Text = "";
            ShowFacts(new string[5]);
            ShowPreview(null, T("Nothing selected"));
            return;
        }

        string path = item.FullPath, kind = item.FileKind, ext = item.Extension.ToLowerInvariant();
        TxtPreviewTitle.Text = item.Name;
        TxtPreviewTitle.ToolTip = path;
        var facts = new[] { item.IsDirectory ? T("folder") : ShellFile.Kind(item.Name), item.IsDirectory && item.SizeBytes <= 0 ? "" : item.SizeDisplay, "", "", item.ModifiedDisplay };
        ShowFacts(facts);
        if (ActiveTab.Place is { } place)
        {
            // Only pictures that come quickly, and only when the cursor stays on them
            ShowPreview(null, item.IsDirectory ? "" : T("Press Space for Quick Look."));
            if (kind != "img" || item.SizeBytes > PhoneInPanel.SmallFile) return;
            await Task.Delay(300);
            if (load != _previewLoad) return;
            var (_, file, why) = (await place.FetchAsync(new[] { item }, (_, _) => { }, default))[0];
            var picture = file != null && load == _previewLoad ? await Task.Run(() => Pictures.Load(file, 560, out facts[2])) : null;
            if (load != _previewLoad) return;
            ShowFacts(facts);
            ShowPreview(picture, picture == null ? why ?? T("Press Space for Quick Look.") : null);
            return;
        }
        // Holding an arrow key does not read every file on the way, and a film is more work
        await Task.Delay(kind == "video" ? 200 : 60);
        if (load != _previewLoad) return;

        BitmapSource? image = null;
        string? text = item.IsCloudOnly ? T("This file is only in the cloud. Open it to download it.") : null;
        await Task.Run(() =>
        {
            try { facts[3] = (item.IsDirectory ? Directory.GetCreationTime(path) : File.GetCreationTime(path)).ToString("yyyy-MM-dd HH:mm"); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
            if (item.IsDirectory || text != null) return;
            if (kind == "img" && ext != "svg") image = Pictures.Load(path, 560, out facts[2]);
            else if (kind == "pdf") image = PdfFile.Open(path)?.Draw(0, 560);
            else if (kind == "video" && !IsFar(path)) image = ShellFile.Frame(path, 560);
            else if (kind is "text" or "code" || ext is "csv" or "bat" or "ps1" or "cmd" or "srt" or "svg") text = ReadTextStart(path);
        });
        if (load != _previewLoad) return;

        ShowFacts(facts);
        ShowPreview(image, image != null ? null : text ?? T(item.IsDirectory ? "Press Space to see what is inside." : "Press Space for Quick Look."));
    }

    /// <summary>A film on a server would have to be read in part before one frame of it is known.</summary>
    private static bool IsFar(string path)
    {
        try { return path.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(Path.GetPathRoot(path)!).DriveType == DriveType.Network; }
        catch (ArgumentException) { return true; }
    }

    /// <summary>A small table. What is not known takes no line.</summary>
    private void ShowFacts(string[] facts)
    {
        string[] names = { "Kind", "Size", "Dimensions", "Created", "Modified" };
        for (int row = 0; row < names.Length; row++)
        {
            if (PreviewFacts.Children.Count <= row * 2)
            {
                PreviewFacts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                foreach (var cell in new[] { Ui.Text("", "TextSecondary", 11.5), Ui.Text("", size: 11.5) })
                {
                    Grid.SetRow(cell, row);
                    Grid.SetColumn(cell, PreviewFacts.Children.Count % 2);
                    cell.Margin = new Thickness(0, 0, 12, 4);
                    PreviewFacts.Children.Add(cell);
                }
            }
            var (name, fact) = ((TextBlock)PreviewFacts.Children[row * 2], (TextBlock)PreviewFacts.Children[row * 2 + 1]);
            (name.Text, fact.Text) = (T(names[row]), facts[row]);
            name.Visibility = fact.Visibility = string.IsNullOrEmpty(facts[row]) ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private void ShowPreview(BitmapSource? image, string? text)
    {
        ImgLivePreview.Source = image;
        ImgLivePreview.Visibility = image != null ? Visibility.Visible : Visibility.Collapsed;
        TxtLivePreview.Text = text ?? "";
        TxtLivePreview.Visibility = text != null ? Visibility.Visible : Visibility.Collapsed;
    }

    private static string? ReadTextStart(string path)
    {
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[Math.Min(PreviewTextBytes, file.Length)];
            int read = file.Read(bytes, 0, bytes.Length);
            string text = TextFiles.Decode(bytes, read, isCut: file.Length > read).Text;
            return file.Length > read ? text + "\n…" : text;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ex.Message; }
    }
}
