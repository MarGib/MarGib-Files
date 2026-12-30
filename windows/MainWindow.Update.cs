using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>New versions: when they are looked for, and how one is offered and installed.</summary>
public partial class MainWindow
{
    private enum UpdateStage { None, Preparing, Starting, Done }

    private UpdateStage _updateStage;
    /// <summary>What is newer than this version, the highest first.</summary>
    private List<Release>? _pendingUpdate;

    /// <summary>When a place has answered last; null when that has to be tried again soon.</summary>
    private Stopwatch? _sinceCheck;

    private async Task<(List<Release> Newer, bool HasAnswer)> FindUpdateAsync()
    {
        var answers = await Task.WhenAll(UpdateOptions.Places.Select(p => Releases.AskAsync(p, UpdateOptions.OwnServer)));
        return (Remember(answers), answers.Any(a => a.HasAnswer));
    }

    private List<Release> Remember(IReadOnlyList<PlaceAnswer> answers)
    {
        // The choice can have changed meanwhile
        var newer = Releases.After(UpdateService.CurrentVersion, answers.Where(a => UpdateOptions.Uses(a.Place)).Select(a => a.Newest));
        if (answers.Any(a => a.HasAnswer)) _sinceCheck = Stopwatch.StartNew();
        if (newer.Count > 0) ShowUpdateButton(newer);
        return newer;
    }

    /// <summary>Every six hours, and never in the version from the Microsoft Store. When no place answers, it says nothing and tries again after ten minutes.</summary>
    private void LookForUpdate()
    {
        if (!StorePackage.IsUsed && _checkUpdates && _pendingUpdate == null && UpdateOptions.Places.Count > 0 && !(_sinceCheck?.Elapsed < TimeSpan.FromHours(6))) _ = FindUpdateAsync();
    }

    /// <summary>After another choice of places.</summary>
    private void OnUpdatePlacesChanged()
    {
        _sinceCheck = null;
        _pendingUpdate?.RemoveAll(r => !UpdateOptions.Uses(r.Place) || r.Place == ReleasePlace.Own);
        if (_pendingUpdate is not { Count: 0 }) return;
        _pendingUpdate = null;
        BtnUpdateAvailable.Visibility = Visibility.Collapsed;
    }

    private void ShowUpdateButton(List<Release> found)
    {
        _pendingUpdate = found;
        BtnUpdateAvailable.Content = "⬆ " + T("Update and Restart");
        BtnUpdateAvailable.ToolTip = T("MarGib Files {0} is available.", found[0].Version);
        BtnUpdateAvailable.Visibility = Visibility.Visible;
    }

    private async void BtnCheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (StorePackage.IsUsed)
        {
            try { StorePackage.ShowUpdates(); }
            catch (System.ComponentModel.Win32Exception ex) { ShowProblem(T("Check for Updates…"), ex.Message); }
            return;
        }
        if (UpdateOptions.Places.Count == 0) { ShowProblem(T("Check for Updates…"), T("No place is selected, so MarGib Files does not look for new versions.")); return; }
        if (UpdateOptions.Places.Count > 1) { await ChooseUpdateAsync(); return; }
        ShowToast(T("Looking for a new version…"));
        var (newer, hasAnswer) = await FindUpdateAsync();
        ToastBorder.Visibility = Visibility.Collapsed;
        if (newer.Count > 0) await OfferUpdateAsync(newer);
        else if (!hasAnswer) ShowProblem(T("Check for Updates…"), T("New versions cannot be checked now. Try again later."));
        else DialogsService.ShowInfo(this, T("Check for Updates…"), T("You have the newest version, {0}.", UpdateService.CurrentVersion), "✓", "#22C55E");
    }

    private async void BtnUpdateAvailable_Click(object sender, RoutedEventArgs e)
    {
        if (_pendingUpdate == null) return;
        if (_pendingUpdate.Exists(r => r.Version != _pendingUpdate[0].Version)) await ChooseUpdateAsync();
        else await OfferUpdateAsync(_pendingUpdate);
    }

    private async Task ChooseUpdateAsync()
    {
        if (_updateStage != UpdateStage.None) { ShowToast(FileWorkGate.BlockedMessage); return; }
        var chosen = UpdateWindow.Show(this, UpdateOptions.Places, answers => Remember(answers));
        if (chosen.Count > 0) await InstallUpdateAsync(chosen);
    }

    private async Task OfferUpdateAsync(List<Release> newer)
    {
        if (_updateStage != UpdateStage.None) { ShowToast(FileWorkGate.BlockedMessage); return; }
        if (DialogsService.ShowConfirm(this, T("MarGib Files {0} is available.", newer[0].Version), T("You have version {0}. Folders, tabs, theme and settings stay.", UpdateService.CurrentVersion), yes: T("Update and Restart")))
            await InstallUpdateAsync(Releases.Same(newer[0], newer));
    }

    /// <param name="found">Where to take it from; all have the same version.</param>
    private async Task InstallUpdateAsync(List<Release> found)
    {
        _updateStage = UpdateStage.Preparing;
        var (ok, err) = await UpdateService.InstallAsync(
            found,
            WaitUntilIdleAsync,
            () =>
            {
                SavePreferences(wait: true);
                RecentFolders.Save();
                OwnFiles.Flush();
                _updateStage = UpdateStage.Starting;
                IsEnabled = false;
            },
            m => Dispatcher.Invoke(() => ShowToast(m)));
        if (ok)
        {
            _updateStage = UpdateStage.Done;
            System.Windows.Application.Current.Shutdown();
            return;
        }

        _updateStage = UpdateStage.None;
        IsEnabled = true;
        DialogsService.ShowInfo(this, T("MarGib Files was not updated."), err, "✕", "#EF4444");
    }

    /// <summary>Waits until no file operation runs and no dialog, such as the text editor, is open.</summary>
    private async Task WaitUntilIdleAsync()
    {
        bool Busy() => !FileWorkGate.IsIdle || OwnedWindows.Count > 0;
        if (Busy())
        {
            ShowToast(T("Update downloaded. It will be installed when copying ends and open windows are closed."));
        }
        while (Busy()) await Task.Delay(300);
    }
}
