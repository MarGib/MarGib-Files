using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media.Imaging;
using MarGibFiles.Models;
using MarGibFiles.Services;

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
        if (item == null || item.IsParentEntry || item.IsRemote)
        {
            TxtPreviewTitle.Text = TxtPreviewMeta.Text = "";
            ShowPreview(null, null);
            return;
        }

        TxtPreviewTitle.Text = item.Name;
        TxtPreviewMeta.Text = $"{item.SizeDisplay} • {item.ModifiedDisplay}\n{item.FullPath}";
        await Task.Delay(60); // holding an arrow key does not read every file on the way
        if (load != _previewLoad) return;

        string path = item.FullPath, kind = item.FileKind, ext = item.Extension.ToLowerInvariant();
        BitmapSource? image = null;
        string? text = null;
        if (item.IsCloudOnly)
            text = UiStrings.Pick("This file is only in the cloud. Open it to download it.", "Ten plik jest tylko w chmurze. Otwórz go, aby go pobrać.", "Diese Datei liegt nur in der Cloud. Zum Herunterladen öffnen.", "Ce fichier est uniquement dans le cloud. Ouvrez-le pour le télécharger.", "Questo file è solo nel cloud. Aprilo per scaricarlo.", "Este archivo solo está en la nube. Ábrelo para descargarlo.", "Dit bestand staat alleen in de cloud. Open het om het te downloaden.", "Este ficheiro está só na nuvem. Abra-o para o transferir.", "Tento soubor je jen v cloudu. Otevřením ho stáhnete.", "Цей файл лише в хмарі. Відкрийте його, щоб завантажити.");
        else if (!item.IsDirectory)
            (image, text) = await Task.Run(() => (
                kind == "img" && ext != "svg" ? ReadImage(path) : null,
                kind is "text" or "code" || ext is "csv" or "bat" or "ps1" or "cmd" or "srt" or "svg" ? ReadTextStart(path) : null));
        if (load != _previewLoad) return;

        ShowPreview(image, image != null ? null : text ?? (item.IsDirectory
            ? UiStrings.Pick("Press Space to see what is inside.", "Naciśnij Spację, aby zobaczyć zawartość.", "Leertaste zeigt den Inhalt.", "Appuyez sur Espace pour voir le contenu.", "Premi Spazio per vedere il contenuto.", "Pulsa Espacio para ver el contenido.", "Druk op Spatie om de inhoud te zien.", "Prima Espaço para ver o conteúdo.", "Mezerníkem zobrazíte obsah.", "Натисніть Пробіл, щоб побачити вміст.")
            : UiStrings.Pick("Press Space for Quick Look.", "Naciśnij Spację, aby otworzyć podgląd.", "Leertaste öffnet die Schnellansicht.", "Appuyez sur Espace pour l’aperçu.", "Premi Spazio per l’anteprima.", "Pulsa Espacio para la vista previa.", "Druk op Spatie voor de voorvertoning.", "Prima Espaço para a pré-visualização.", "Mezerníkem otevřete náhled.", "Натисніть Пробіл для перегляду.")));
    }

    private void ShowPreview(BitmapSource? image, string? text)
    {
        ImgLivePreview.Source = image;
        ImgLivePreview.Visibility = image != null ? Visibility.Visible : Visibility.Collapsed;
        TxtLivePreview.Text = text ?? "";
        TxtLivePreview.Visibility = text != null ? Visibility.Visible : Visibility.Collapsed;
    }

    private static BitmapSource? ReadImage(string path)
    {
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.StreamSource = file;
            bmp.DecodePixelWidth = 560;
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch (Exception) { return null; } // damaged, or a format without a codec
    }

    private static string? ReadTextStart(string path)
    {
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var bytes = new byte[Math.Min(PreviewTextBytes, file.Length)];
            int read = file.Read(bytes, 0, bytes.Length);
            string text = Decode(bytes, read);
            return file.Length > read ? text + "\n…" : text;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return ex.Message; }
    }

    /// <summary>UTF-8 or UTF-16 when the bytes say so, otherwise the code page of this Windows.</summary>
    private static string Decode(byte[] bytes, int count)
    {
        if (count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return Encoding.Unicode.GetString(bytes, 2, count - 2);
        if (count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return Encoding.BigEndianUnicode.GetString(bytes, 2, count - 2);
        int start = count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF ? 3 : 0;
        int end = count;
        // The cut may fall in the middle of a character
        for (int back = 1; back <= 3 && end - back >= start; back++)
            if ((bytes[end - back] & 0xC0) == 0xC0) { if (count == PreviewTextBytes) end -= back; break; }
        try { return new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes, start, end - start); }
        catch (DecoderFallbackException) { return Encoding.Default.GetString(bytes, start, count - start); }
    }
}
