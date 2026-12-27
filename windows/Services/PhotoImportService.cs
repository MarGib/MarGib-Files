using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Button = System.Windows.Controls.Button;
using CheckBox = System.Windows.Controls.CheckBox;
using Orientation = System.Windows.Controls.Orientation;

namespace MarGibFiles.Services;

/// <summary>
/// Resilient photo & video importer for cameras, SD cards and USB storage.
/// Supports resume via .part files, skipping existing exact-size files,
/// full byte-size verification, optional YYYY-MM sorting, and missed-file reports.
/// </summary>
public static class PhotoImportService
{
    private static readonly HashSet<string> MediaExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".raw", ".cr2", ".nef", ".arw", ".dng",
        ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".mts"
    };

    public sealed class MissedFile
    {
        public string Name { get; set; } = "";
        public string Reason { get; set; } = "";
    }

    public static List<string> DetectMediaSources()
    {
        var results = new List<string>();
        try
        {
            foreach (var d in DriveInfo.GetDrives())
            {
                if (!d.IsReady) continue;
                if (d.DriveType == DriveType.Removable)
                {
                    string dcim = Path.Combine(d.RootDirectory.FullName, "DCIM");
                    results.Add(Directory.Exists(dcim) ? dcim : d.RootDirectory.FullName);
                }
            }
        }
        catch { }
        return results;
    }

    public static void ShowImportDialog(Window owner, string defaultDestFolder)
    {
        bool pl = LocalizationService.CurrentCode == "pl";
        var sources = DetectMediaSources();

        var win = new Window
        {
            Title = pl ? "Import zdjęć i filmów — MarGib Files" : "Import Photos & Videos — MarGib Files",
            Width = 560, Height = 360,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = owner,
            Background = (System.Windows.Media.Brush)owner.FindResource("BgPopup"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            FontFamily = new System.Windows.Media.FontFamily("Segoe UI")
        };

        var root = new Grid { Margin = new Thickness(18) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var hdr = new TextBlock
        {
            Text = pl ? "📷 Odporny import zdjęć i filmów (USB / karta SD / DCIM)" : "📷 Resilient Photo & Video Import (USB / SD / DCIM)",
            FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 12)
        };
        Grid.SetRow(hdr, 0); root.Children.Add(hdr);

        var srcPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        srcPanel.Children.Add(new TextBlock { Text = pl ? "Folder źródłowy (np. karta SD, DCIM, telefon):" : "Source folder (e.g. SD card, DCIM, phone):", FontSize = 11.5, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 0, 0, 4) });
        var tbSrc = new System.Windows.Controls.TextBox
        {
            Text = sources.FirstOrDefault() ?? Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),
            Height = 28, Padding = new Thickness(6, 3, 6, 3),
            Background = (System.Windows.Media.Brush)owner.FindResource("BgInput"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            BorderBrush = (System.Windows.Media.Brush)owner.FindResource("BorderSubtle")
        };
        srcPanel.Children.Add(tbSrc);
        Grid.SetRow(srcPanel, 1); root.Children.Add(srcPanel);

        var dstPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 10) };
        dstPanel.Children.Add(new TextBlock { Text = pl ? "Folder docelowy:" : "Destination folder:", FontSize = 11.5, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 0, 0, 4) });
        var tbDst = new System.Windows.Controls.TextBox
        {
            Text = defaultDestFolder,
            Height = 28, Padding = new Thickness(6, 3, 6, 3),
            Background = (System.Windows.Media.Brush)owner.FindResource("BgInput"),
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            BorderBrush = (System.Windows.Media.Brush)owner.FindResource("BorderSubtle")
        };
        dstPanel.Children.Add(tbDst);
        Grid.SetRow(dstPanel, 2); root.Children.Add(dstPanel);

        var chkMonth = new CheckBox
        {
            Content = pl ? "Sortuj do podfolderów według miesiąca (YYYY-MM)" : "Organize into month folders (YYYY-MM)",
            IsChecked = true,
            Foreground = (System.Windows.Media.Brush)owner.FindResource("TextPrimary"),
            Margin = new Thickness(0, 0, 0, 10)
        };
        Grid.SetRow(chkMonth, 3); root.Children.Add(chkMonth);

        var statusStack = new StackPanel();
        var txtStatus = new TextBlock { Text = sources.Count > 0 ? (pl ? $"Wykryto nośnik: {sources[0]}" : $"Detected media source: {sources[0]}") : (pl ? "Nie wykryto karty SD/USB — wpisz ścieżkę ręcznie." : "No removable drive detected — enter path manually."), FontSize = 11.5, TextWrapping = TextWrapping.Wrap, Foreground = (System.Windows.Media.Brush)owner.FindResource("TextSecondary"), Margin = new Thickness(0, 0, 0, 8) };
        var pb = new System.Windows.Controls.ProgressBar { Height = 10, Minimum = 0, Maximum = 100, Value = 0 };
        statusStack.Children.Add(txtStatus); statusStack.Children.Add(pb);
        Grid.SetRow(statusStack, 4); root.Children.Add(statusStack);

        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
        var bCancel = new Button { Content = pl ? "Zamknij" : "Close", Style = (Style)owner.FindResource("ActionButton"), Margin = new Thickness(0, 0, 8, 0), Padding = new Thickness(14, 6, 14, 6) };
        var bStart = new Button { Content = pl ? "Start importu" : "Start Import", Style = (Style)owner.FindResource("PrimaryButton"), Padding = new Thickness(16, 6, 16, 6) };
        btnRow.Children.Add(bCancel); btnRow.Children.Add(bStart);
        Grid.SetRow(btnRow, 5); root.Children.Add(btnRow);

        CancellationTokenSource? cts = null;
        bCancel.Click += (_, _) => { cts?.Cancel(); win.Close(); };

        bStart.Click += async (_, _) =>
        {
            string src = tbSrc.Text.Trim();
            string dst = tbDst.Text.Trim();
            if (!Directory.Exists(src)) { txtStatus.Text = pl ? "Folder źródłowy nie istnieje." : "Source folder does not exist."; return; }
            using var work = FileWorkGate.TryEnter();
            if (work == null) { txtStatus.Text = FileWorkGate.BlockedMessage; return; }
            Directory.CreateDirectory(dst);
            bool byMonth = chkMonth.IsChecked == true;
            bStart.IsEnabled = false;
            cts = new CancellationTokenSource();
            var token = cts.Token;

            var progress = new Progress<(int pct, string msg)>(p => { pb.Value = p.pct; txtStatus.Text = p.msg; });
            var res = await Task.Run(() => RunImport(src, dst, byMonth, progress, token));
            bStart.IsEnabled = true;
            txtStatus.Text = pl
                ? $"Gotowe! Skopiowano: {res.Copied}, pominięto (już były): {res.Skipped}, błędów: {res.Missed.Count}."
                : $"Done! Copied: {res.Copied}, skipped (already present): {res.Skipped}, failed: {res.Missed.Count}.";
            if (res.Missed.Count > 0)
            {
                string detail = string.Join("\n", res.Missed.Take(15).Select(m => $"• {m.Name}: {m.Reason}"));
                DialogsService.ShowInfo(win, pl ? "Pominięte pliki z błędem" : "Failed Files", detail, "⚠", "#F59E0B");
            }
        };

        win.Content = root;
        win.ShowDialog();
    }

    private static (int Copied, int Skipped, List<MissedFile> Missed) RunImport(
        string srcRoot, string dstRoot, bool byMonth,
        IProgress<(int pct, string msg)> progress, CancellationToken ct)
    {
        int copied = 0, skipped = 0;
        var missed = new List<MissedFile>();

        var files = new List<FileInfo>();
        try
        {
            foreach (var f in Directory.EnumerateFiles(srcRoot, "*", SearchOption.AllDirectories))
            {
                if (ct.IsCancellationRequested) break;
                string ext = Path.GetExtension(f);
                if (!MediaExts.Contains(ext)) continue;
                try { files.Add(new FileInfo(f)); } catch { }
            }
        }
        catch (Exception ex)
        {
            missed.Add(new MissedFile { Name = srcRoot, Reason = ex.Message });
        }

        int total = Math.Max(1, files.Count);
        byte[] buf = new byte[256 * 1024];

        for (int i = 0; i < files.Count; i++)
        {
            if (ct.IsCancellationRequested) break;
            var fi = files[i];
            int pct = (i * 100) / total;
            progress.Report((pct, $"{i + 1}/{files.Count}: {fi.Name}"));

            string targetDir = byMonth
                ? Path.Combine(dstRoot, fi.LastWriteTime.ToString("yyyy-MM"))
                : dstRoot;
            string targetPath = Path.Combine(targetDir, fi.Name);

            try
            {
                Directory.CreateDirectory(targetDir);
                // Cameras start numbering again, so another photo may already have this name; it must not be lost
                bool present = false;
                string plain = Path.Combine(targetDir, Path.GetFileNameWithoutExtension(fi.Name));
                for (int n = 1; File.Exists(targetPath) && !present; n++)
                {
                    var there = new FileInfo(targetPath);
                    present = there.Length == fi.Length && Math.Abs((there.LastWriteTimeUtc - fi.LastWriteTimeUtc).TotalSeconds) <= 2;
                    if (!present) targetPath = $"{plain} ({n}){fi.Extension}";
                }
                if (present)
                {
                    skipped++;
                    continue;
                }
                // The size in the name keeps an interrupted photo from being continued with a different one
                string partPath = $"{targetPath}.{fi.Length}.part";

                long resumeFrom = File.Exists(partPath) ? new FileInfo(partPath).Length : 0;
                if (resumeFrom > fi.Length) resumeFrom = 0;

                using (var inS = new FileStream(fi.FullName, FileMode.Open, FileAccess.Read, FileShare.Read))
                using (var outS = new FileStream(partPath, resumeFrom > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    if (resumeFrom > 0) inS.Position = resumeFrom;
                    int read;
                    while ((read = inS.Read(buf, 0, buf.Length)) > 0)
                    {
                        if (ct.IsCancellationRequested) break;
                        outS.Write(buf, 0, read);
                    }
                }

                if (ct.IsCancellationRequested) break;

                long got = new FileInfo(partPath).Length;
                if (got != fi.Length)
                {
                    missed.Add(new MissedFile { Name = fi.Name, Reason = $"Incomplete ({got}/{fi.Length} B)" });
                    continue;
                }

                File.Move(partPath, targetPath);
                File.SetLastWriteTimeUtc(targetPath, fi.LastWriteTimeUtc);
                copied++;
            }
            catch (Exception ex)
            {
                missed.Add(new MissedFile { Name = fi.Name, Reason = ex.Message });
            }
        }

        progress.Report((100, "100%"));
        return (copied, skipped, missed);
    }
}
