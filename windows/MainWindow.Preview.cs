using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media.Imaging;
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
            TxtPreviewTitle.Text = TxtPreviewMeta.Text = "";
            ShowPreview(null, null);
            return;
        }

        TxtPreviewTitle.Text = item.Name;
        TxtPreviewMeta.Text = $"{item.SizeDisplay} • {item.ModifiedDisplay}\n{item.FullPath}";
        if (ActiveTab.Place is { } place)
        {
            // Only pictures that come quickly, and only when the cursor stays on them
            ShowPreview(null, item.IsDirectory ? "" : T("Press Space for Quick Look."));
            if (item.FileKind != "img" || item.SizeBytes > PhoneInPanel.SmallFile) return;
            await Task.Delay(300);
            if (load != _previewLoad) return;
            var (_, file, why) = (await place.FetchAsync(new[] { item }, (_, _) => { }, default))[0];
            var picture = file != null && load == _previewLoad ? await Task.Run(() => Pictures.Load(file, 560, out _)) : null;
            if (load == _previewLoad) ShowPreview(picture, picture == null ? why ?? T("Press Space for Quick Look.") : null);
            return;
        }
        await Task.Delay(60); // holding an arrow key does not read every file on the way
        if (load != _previewLoad) return;

        string path = item.FullPath, kind = item.FileKind, ext = item.Extension.ToLowerInvariant();
        BitmapSource? image = null;
        string? text = null;
        if (item.IsCloudOnly)
            text = T("This file is only in the cloud. Open it to download it.");
        else if (!item.IsDirectory)
            (image, text) = await Task.Run(() => (
                kind == "img" && ext != "svg" ? Pictures.Load(path, 560, out _) : kind == "pdf" ? PdfFile.Open(path)?.Draw(0, 560) : null,
                kind is "text" or "code" || ext is "csv" or "bat" or "ps1" or "cmd" or "srt" or "svg" ? ReadTextStart(path) : null));
        if (load != _previewLoad) return;

        ShowPreview(image, image != null ? null : text ?? (item.IsDirectory
            ? T("Press Space to see what is inside.")
            : T("Press Space for Quick Look.")));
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
