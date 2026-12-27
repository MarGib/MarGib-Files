using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ProgressBar = System.Windows.Controls.ProgressBar;

namespace MarGibFiles.Services;

/// <summary>
/// Copies photos and films from memory cards, cameras and other disks with a letter. An interrupted file is
/// continued where it stopped, photos that are already in the folder are skipped, and a photo with the same
/// name as another one gets a number instead of replacing it.
/// </summary>
public static class PhotoImportService
{
    private static readonly HashSet<string> MediaExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf",
        ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".mts", ".m2ts"
    };

    public sealed class MissedFile
    {
        public string Name { get; set; } = "";
        public string Reason { get; set; } = "";
    }

    /// <summary>Memory cards and other removable disks; on a camera card the folder with photos.</summary>
    public static List<string> DetectMediaSources()
    {
        var found = new List<string>();
        foreach (var d in DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Removable))
        {
            try
            {
                if (!d.IsReady) continue;
                string photos = Path.Combine(d.RootDirectory.FullName, "DCIM");
                found.Add(Directory.Exists(photos) ? photos : d.RootDirectory.FullName);
            }
            catch (IOException) { }
        }
        return found;
    }

    public static void ShowImportDialog(Window owner, string folder)
    {
        var win = Ui.Dialog(owner, T("Photos from a phone"), 640);
        var from = Ui.Input();
        var to = Ui.Input(folder);
        var monthly = Ui.Check(T("A folder for every month"), true);
        var bar = new ProgressBar { Height = 6, Margin = new Thickness(0, 16, 0, 6), Visibility = Visibility.Hidden };
        var status = Ui.Note("");
        CancellationTokenSource? running = null;

        FrameworkElement WithChoice(System.Windows.Controls.TextBox box)
        {
            var row = new DockPanel();
            var choose = new Button { Content = T("Choose…"), Style = (Style)win.FindResource("ActionButton"), Padding = new Thickness(12, 4, 12, 5), Margin = new Thickness(8, 0, 0, 0) };
            choose.Click += (_, _) =>
            {
                using var dialog = new System.Windows.Forms.FolderBrowserDialog { SelectedPath = box.Text, ShowNewFolderButton = true };
                if (dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK) box.Text = dialog.SelectedPath;
            };
            DockPanel.SetDock(choose, Dock.Right);
            row.Children.Add(choose);
            row.Children.Add(box);
            return row;
        }

        Button start = null!;
        async void Start()
        {
            string source = from.Text.Trim(), target = to.Text.Trim();
            if (source.Length == 0 || !Directory.Exists(source)) { status.Text = T("Choose the folder with photos."); from.Focus(); return; }
            using var work = FileWorkGate.TryEnter();
            if (work == null) { status.Text = FileWorkGate.BlockedMessage; return; }
            start.IsEnabled = false;
            bar.Visibility = Visibility.Visible;
            running = new CancellationTokenSource();
            var progress = new Progress<(int Percent, string Text)>(p => { bar.Value = p.Percent; status.Text = p.Text; });
            bool byMonth = monthly.IsChecked == true;
            var token = running.Token;
            try
            {
                var (copied, skipped, missed) = await Task.Run(() => RunImport(source, target, byMonth, progress, token));
                await Task.Yield();
                status.Text = $"{T("Copied: {0}", copied)}, {T("already there: {0}", skipped)}" + (missed.Count > 0 ? $", {T("Not copied: {0}", missed.Count)}" : "");
                if (missed.Count > 0) DialogsService.ShowInfo(win, T("Everything else has arrived. These files have not:"), string.Join("\n", missed.Take(20).Select(m => $"{m.Name}: {m.Reason}")), "⚠", "#F59E0B");
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { status.Text = ex.Message; }
            running = null;
            start.IsEnabled = true;
        }

        start = Ui.Button(win, T("Copy"), Start, main: true);
        win.Closing += (_, _) => running?.Cancel();
        var hint = Ui.Note(T("Works with memory cards, cameras and phones that appear as a disk with a letter. Photos that are already in the folder are skipped, and an interrupted copy goes on where it stopped."));
        win.Content = Ui.Rows(null, hint, Ui.Field(T("From where"), WithChoice(from)), Ui.Field(T("Where to"), WithChoice(to)), monthly, bar, status, Ui.Bottom(null, Ui.Close(win), start));
        win.Loaded += async (_, _) =>
        {
            // A card reader can take seconds to answer
            var sources = await Task.Run(DetectMediaSources);
            if (from.Text.Length == 0 && sources.Count > 0) from.Text = sources[0];
        };
        win.ShowDialog();
    }

    private static (int Copied, int Skipped, List<MissedFile> Missed) RunImport(
        string sourceRoot, string targetRoot, bool byMonth, IProgress<(int, string)> progress, CancellationToken cancel)
    {
        int copied = 0, skipped = 0;
        var missed = new List<MissedFile>();
        progress.Report((0, T("Reading the list of photos…")));
        var files = new List<(string Path, DirectoryEntry Entry)>();
        var stack = new Stack<string>();
        stack.Push(sourceRoot);
        while (stack.Count > 0 && !cancel.IsCancellationRequested)
        {
            string folder = stack.Pop();
            foreach (var e in DirectoryReader.TryRead(folder))
            {
                string path = Path.Combine(folder, e.Name);
                if (e.IsDirectory) { if (!e.IsLink) stack.Push(path); }
                else if (MediaExts.Contains(Path.GetExtension(e.Name))) files.Add((path, e));
            }
        }
        files.Sort((a, b) => string.CompareOrdinal(a.Path, b.Path));

        long total = Math.Max(1, files.Sum(f => f.Entry.Size)), done = 0;
        var clock = System.Diagnostics.Stopwatch.StartNew();
        long lastReport = -1000;
        var buffer = new byte[1 << 20];
        for (int i = 0; i < files.Count && !cancel.IsCancellationRequested; i++)
        {
            var (path, e) = files[i];
            void Report(long extra)
            {
                if (clock.ElapsedMilliseconds - lastReport < 100) return;
                lastReport = clock.ElapsedMilliseconds;
                progress.Report(((int)((done + extra) * 100 / total), $"{T("files: {0} of {1}", i + 1, files.Count)} · {FileEntryItem.FormatBytes(done + extra)} / {FileEntryItem.FormatBytes(total)} · {e.Name}"));
            }
            Report(0);
            try
            {
                string folder = byMonth ? Path.Combine(targetRoot, e.Modified.ToString("yyyy-MM")) : targetRoot;
                Directory.CreateDirectory(folder);
                // Cameras start numbering again, so another photo may already have this name
                string stem = Path.Combine(folder, Path.GetFileNameWithoutExtension(e.Name)), ext = Path.GetExtension(e.Name), target = stem + ext;
                bool present = false;
                for (int n = 1; File.Exists(target) && !present; n++)
                {
                    var there = new FileInfo(target);
                    present = there.Length == e.Size && Math.Abs((there.LastWriteTime - e.Modified).TotalSeconds) <= 2;
                    if (!present) target = $"{stem} ({n}){ext}";
                }
                if (present) { skipped++; done += e.Size; continue; }

                // The size in the name keeps an interrupted photo from being continued with a different one
                string part = $"{target}.{e.Size}.part";
                using (var from = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.SequentialScan))
                using (var to = new FileStream(part, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
                {
                    if (to.Length > e.Size) to.SetLength(0);
                    from.Position = to.Position = to.Length;
                    int read;
                    while (!cancel.IsCancellationRequested && (read = from.Read(buffer, 0, buffer.Length)) > 0)
                    {
                        to.Write(buffer, 0, read);
                        Report(to.Position);
                    }
                }
                if (cancel.IsCancellationRequested) break;
                if (new FileInfo(part).Length != e.Size) { missed.Add(new MissedFile { Name = e.Name, Reason = T("The connection ended before the whole file arrived.") }); continue; }
                File.SetLastWriteTime(part, e.Modified);
                File.Move(part, target);
                copied++;
                done += e.Size;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                missed.Add(new MissedFile { Name = e.Name, Reason = ex.Message });
                if (!Directory.Exists(sourceRoot)) break; // the card was taken out
            }
        }
        return (copied, skipped, missed);
    }
}
