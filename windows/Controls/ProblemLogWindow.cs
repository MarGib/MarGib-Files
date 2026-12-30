using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Comfort;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>The problem log as it is copied or saved: what is seen here is all that leaves the computer.</summary>
internal static class ProblemLogWindow
{
    private static Window? _open;

    /// <param name="turn">Remembers whether problems are recorded.</param>
    public static async void Show(Window owner, Action<bool> turn, string looks)
    {
        if (_open != null)
        {
            if (_open.WindowState == WindowState.Minimized) _open.WindowState = WindowState.Normal;
            _open.Activate();
            return;
        }
        var win = _open = Ui.Dialog(owner, T("Problem Log"), 860, 560);
        win.Closed += (_, _) => { _open = null; owner.Activate(); };
        string text = "";
        var shown = new TextBox
        {
            IsReadOnly = true, IsReadOnlyCaretVisible = true, IsUndoEnabled = false, AcceptsReturn = true, TextWrapping = TextWrapping.NoWrap, FontFamily = ProgramFonts.Code, FontSize = 12, Padding = new Thickness(8), Margin = new Thickness(0, 12, 0, 4),
            VerticalContentAlignment = VerticalAlignment.Top, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        System.Windows.Automation.AutomationProperties.SetName(shown, T("Problem Log"));
        var records = Ui.Check(T("Record problems"), ProblemLog.IsOn);
        var hides = Ui.Check(T("Hide names"), false);
        records.Margin = new Thickness(0, 0, 20, 0);
        hides.Margin = new Thickness(0);
        void Fill()
        {
            shown.Text = text.Length == 0 ? T("No problems have been recorded.") : hides.IsChecked == true ? ProblemLine.Hide(text) : text;
            shown.ScrollToEnd();
        }
        async Task ReadAsync()
        {
            string version = UpdateService.CurrentVersion;
            text = await Task.Run(() => ProblemLog.Read() is { Length: > 0 } log ? ProblemLog.Header(version, looks) + log.TrimEnd('\n') : "");
            Fill();
        }
        Ui.OnTurned(records, turn);
        Ui.OnTurned(hides, _ => Fill());
        var delete = Ui.Danger(Ui.Button(win, T("Delete Log"), async () => { await Task.Run(ProblemLog.Clear); text = ""; Fill(); }));
        var copy = Ui.Button(win, T("Copy"), () =>
        {
            try { System.Windows.Clipboard.SetDataObject(shown.Text, true); }
            catch (System.Runtime.InteropServices.ExternalException) { } // another program holds it
        });
        var save = Ui.Button(win, T("Save as…"), () =>
        {
            var dialog = new Microsoft.Win32.SaveFileDialog
            {
                Title = T("Problem Log"), FileName = $"MarGib-Files-log-{DateTime.Now:yyyy-MM-dd-HHmm}.txt", Filter = "TXT|*.txt", OverwritePrompt = true,
                InitialDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")
            };
            if (dialog.ShowDialog(win) != true) return;
            try { File.WriteAllText(dialog.FileName, shown.Text + "\n"); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(win, T("Problem Log"), ex.Message, "✕", "#EF4444"); }
        });
        var boxes = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, Children = { records, hides } };
        win.Content = Ui.Rows(shown, Ui.Note(T("It stays on this computer. It holds names of files and error messages, never passwords or the contents of files.")), shown, Ui.Bottom(boxes, delete, copy, save, Ui.Close(win)));
        win.Show();
        shown.Focus();
        await ReadAsync();
    }
}
