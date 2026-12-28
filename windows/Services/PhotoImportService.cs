using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using MarGibFiles.Controls;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ComboBox = System.Windows.Controls.ComboBox;
using ProgressBar = System.Windows.Controls.ProgressBar;

namespace MarGibFiles.Services;

/// <summary>The window that copies photos from a phone, a camera or a memory card.</summary>
public static class PhotoImportService
{
    /// <summary>A phone, a disk or a folder in the list of sources.</summary>
    private sealed class Choice
    {
        public string Key = "", Title = "";
        public Func<IPhotoSource> Open = null!;
        public override string ToString() => Title;
    }

    private static Choice ChoiceOf(PortableDevices.Device d) => new() { Key = d.Id, Title = d.Name, Open = () => new PhonePhotos(d) };
    private static Choice ChoiceOf(string folder) => new() { Key = folder, Title = folder, Open = () => new FolderPhotos(folder) };

    /// <summary>Phones first, then memory cards and other removable disks; on the card of a camera the folder with photos.</summary>
    private static List<Choice> FindSources()
    {
        var found = PortableDevices.List().Select(ChoiceOf).ToList();
        foreach (var d in DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Removable))
        {
            try
            {
                if (!d.IsReady) continue;
                string photos = Path.Combine(d.RootDirectory.FullName, "DCIM");
                found.Add(ChoiceOf(Directory.Exists(photos) ? photos : d.RootDirectory.FullName));
            }
            catch (IOException) { }
        }
        return found;
    }

    /// <param name="device">The phone that was clicked, if any.</param>
    public static void ShowImportDialog(Window owner, string folder, string? device = null)
    {
        var win = Ui.Dialog(owner, T("Photos from a phone"), 660);
        var from = new ComboBox { Height = 30 };
        var to = Ui.Input(folder);
        var monthly = Ui.Check(T("A folder for every month"), true);
        var bar = new ProgressBar { Height = 6, Margin = new Thickness(0, 16, 0, 8), Visibility = Visibility.Hidden };
        var status = Ui.Note("");
        status.MinHeight = 36;
        Choice? own = null; // a folder chosen by the user
        CancellationTokenSource? running = null;
        IPhotoSource? source = null;

        void Say(string text, string color = "TextSecondary")
        {
            status.Text = text;
            status.SetResourceReference(TextBlock.ForegroundProperty, color);
        }

        string? AskFolder(string selected)
        {
            using var dialog = new System.Windows.Forms.FolderBrowserDialog { SelectedPath = selected, ShowNewFolderButton = true };
            return dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK ? dialog.SelectedPath : null;
        }

        FrameworkElement WithChoice(FrameworkElement field, Action choose)
        {
            var row = new DockPanel();
            var button = new Button { Content = T("Choose…"), Style = (Style)win.FindResource("ActionButton"), Padding = new Thickness(12, 4, 12, 5), Margin = new Thickness(8, 0, 0, 0) };
            button.Click += (_, _) => choose();
            DockPanel.SetDock(button, Dock.Right);
            row.Children.Add(button);
            row.Children.Add(field);
            return row;
        }

        // ── What is connected ──

        bool looking = false;
        async Task LookAsync()
        {
            // A card reader or a phone can take seconds to answer
            if (looking || running != null || from.IsDropDownOpen) return;
            looking = true;
            var found = await Task.Run(FindSources);
            looking = false;
            if (running != null || from.IsDropDownOpen) return;
            if (own != null) found.Add(own);
            if (!found.Select(c => c.Key).SequenceEqual(from.Items.Cast<Choice>().Select(c => c.Key)))
            {
                string? selected = (from.SelectedItem as Choice)?.Key ?? device;
                from.Items.Clear();
                foreach (var c in found) from.Items.Add(c);
                from.SelectedItem = found.FirstOrDefault(c => c.Key == selected) ?? found.FirstOrDefault();
            }
            if (bar.Visibility == Visibility.Visible) return; // the result of the last import stays
            Say(found.Count == 0 ? T("Connect the phone with a cable. iPhone: unlock it and tap “Trust”. Android: choose “Transfer photos (PTP)” in the USB message.") : "");
        }
        var watch = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        watch.Tick += async (_, _) => await LookAsync();

        // ── Copying ──

        Button start = null!, stop = null!;
        async void Start()
        {
            string target = to.Text.Trim();
            if (from.SelectedItem is not Choice choice) { from.Focus(); return; }
            if (target.Length == 0) { to.Focus(); return; }
            using var work = FileWorkGate.TryEnter();
            if (work == null) { Say(FileWorkGate.BlockedMessage, "AccentAmber"); return; }

            start.IsEnabled = from.IsEnabled = false;
            stop.Content = T("Cancel");
            bar.Visibility = Visibility.Visible;
            running = new CancellationTokenSource();
            var token = running.Token;
            bool byMonth = monthly.IsChecked == true;
            var progress = new Progress<PhotoImport.Progress>(p =>
            {
                if (running == null) return;
                bar.Value = p.Percent;
                Say(p.Waiting ?? p.Text, p.Waiting != null ? "AccentAmber" : "TextSecondary");
            });
            using var opened = source = choice.Open();
            try
            {
                var r = await Task.Factory.StartNew(() =>
                {
                    using var awake = TransferService.StayAwake();
                    return new PhotoImport(opened, target, byMonth, ((IProgress<PhotoImport.Progress>)progress).Report, token).Run();
                }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
                running = null;
                string text = r.Copied + r.Skipped + r.Missed.Count == 0 && !r.IsCancelled ? T("There are no photos on this phone.")
                    : (r.IsCancelled ? T("Cancelled") + ". " : "") + $"{T("Copied: {0}", r.Copied)}, {T("already there: {0}", r.Skipped)}" + (r.Missed.Count > 0 ? $", {T("Not copied: {0}", r.Missed.Count)}" : "");
                bar.Value = r.IsCancelled ? bar.Value : 100;
                Say(text, r.Missed.Count > 0 ? "AccentAmber" : "TextPrimary");
                if (r.Missed.Count > 0 && win.IsVisible)
                {
                    string list = string.Join("\n", r.Missed.Take(200).Select(m => $"{m.Name}: {m.Reason}"));
                    if (opened.MayConvert) list += "\n\n" + T("iPhone: in Settings › Apps › Photos › Transfer to Mac or PC choose “Keep Originals”, then copy again.");
                    DialogsService.ShowInfo(win, T("Everything else has arrived. These files have not:"), list, "⚠", "#F59E0B");
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { Say(ex.Message, "AccentRed"); }
            running = null;
            source = null;
            start.IsEnabled = from.IsEnabled = true;
            stop.Content = T("Close");
        }

        void Cancel()
        {
            running?.Cancel();
            source?.Interrupt();
        }

        start = Ui.Button(win, T("Copy"), Start, main: true);
        stop = Ui.Button(win, T("Close"), () => { if (running != null) Cancel(); else win.Close(); });
        win.Closing += (_, _) => { watch.Stop(); Cancel(); };
        var hint = Ui.Note(T("Photos that are already in the folder are skipped. If the cable comes loose or the phone locks itself, copying waits and goes on where it stopped."));
        win.Content = Ui.Rows(null, hint,
            Ui.Field(T("From where"), WithChoice(from, () =>
            {
                if (running != null || AskFolder("") is not { } chosen) return;
                own = ChoiceOf(chosen);
                from.Items.Add(own);
                from.SelectedItem = own;
                Say("");
            })),
            Ui.Field(T("Where to"), WithChoice(to, () => to.Text = AskFolder(to.Text) ?? to.Text)),
            monthly, bar, status, Ui.Bottom(null, stop, start));
        win.Loaded += async (_, _) =>
        {
            watch.Start();
            await LookAsync();
        };
        win.ShowDialog();
    }
}
