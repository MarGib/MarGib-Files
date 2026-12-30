using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using RadioButton = System.Windows.Controls.RadioButton;

namespace MarGibFiles.Controls;

/// <summary>
/// The version that each place has, when several are chosen in the settings. A place that does not answer holds nothing up:
/// rows are filled as the answers come, and the highest version is chosen as long as the user has not chosen another one.
/// </summary>
internal static class UpdateWindow
{
    /// <param name="onAnswers">Gets what the places had when the window closes.</param>
    /// <returns>Where to take the chosen version from, the chosen place first; empty when nothing is to be installed.</returns>
    public static List<Release> Show(Window owner, IReadOnlyList<ReleasePlace> places, Action<IReadOnlyList<PlaceAnswer>> onAnswers)
    {
        var win = Ui.Dialog(owner, T("Check for Updates…").TrimEnd('…'), 520);
        var answers = new List<PlaceAnswer>();
        var result = new List<Release>();
        var rows = places.Select(place => new RadioButton { Tag = place, GroupName = "version", IsEnabled = false, Margin = new Thickness(0, 8, 0, 0), Content = $"{UpdateService.NameOf(place)}: {T("Checking…")}" }).ToList();
        bool hasChosen = false, isOurs = false;

        var heading = Ui.Text(T("Looking for a new version…"), size: 13.5, bold: true);
        AutomationProperties.SetLiveSetting(heading, AutomationLiveSetting.Polite);
        var note = Ui.Note(T("You have version {0}. Folders, tabs, theme and settings stay.", UpdateService.CurrentVersion));
        note.Margin = new Thickness(0, 14, 0, 0);
        var list = new StackPanel();
        rows.ForEach(r => list.Children.Add(r));

        Release? Of(RadioButton row) => answers.Find(a => a.Place == (ReleasePlace)row.Tag)?.Newest;
        var install = Ui.Button(win, T("Update and Restart"), () =>
        {
            var chosen = Of(rows.Find(r => r.IsChecked == true)!)!;
            result = Releases.Same(chosen, answers.Select(a => a.Newest));
            win.Close();
        }, main: true);
        install.IsEnabled = false;
        rows.ForEach(r => r.Checked += (_, _) => { install.IsEnabled = true; hasChosen |= !isOurs; });

        void Take(PlaceAnswer answer)
        {
            answers.Add(answer);
            var row = rows.Find(r => (ReleasePlace)r.Tag == answer.Place)!;
            string place = UpdateService.NameOf(answer.Place);
            var newer = Releases.After(UpdateService.CurrentVersion, answers.Select(a => a.Newest));
            row.IsEnabled = answer.Newest != null && newer.Contains(answer.Newest);
            row.Content = row.IsEnabled ? $"{answer.Newest!.Version}   {place}"
                : answer.Newest != null ? $"{answer.Newest.Version}   {place}: {T("not newer than yours")}"
                : $"{place}: {T(answer.HasAnswer ? "There is no version for this system at this address." : "no answer")}";
            if (newer.Count > 0)
            {
                heading.Text = T("Choose the version to install:");
                if (hasChosen) return;
                isOurs = true;
                rows.Find(r => (ReleasePlace)r.Tag == newer[0].Place)!.IsChecked = true;
                isOurs = false;
            }
            else if (answers.Count == places.Count)
                heading.Text = answers.Exists(a => a.HasAnswer) ? T("You have the newest version, {0}.", UpdateService.CurrentVersion) : T("New versions cannot be checked now. Try again later.");
        }
        async void Ask(ReleasePlace place)
        {
            var answer = await Releases.AskAsync(place, UpdateOptions.OwnServer);
            if (win.IsLoaded) Take(answer);
        }
        win.Loaded += (_, _) => { foreach (var place in places) Ask(place); };
        win.Content = Ui.Rows(null, heading, list, note, Ui.Bottom(null, Ui.Close(win), install));
        win.ShowDialog();
        onAnswers(answers);
        return result;
    }
}
