using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Comfort;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>Clouds in the sidebar.</summary>
public partial class MainWindow
{
    private readonly Stopwatch _sinceClouds = new();

    /// <summary>Looks again when the window comes to the front, as a cloud can have been installed meanwhile.</summary>
    private async Task LookForCloudsAsync(bool isAlways = false)
    {
        if (!isAlways && _sinceClouds.IsRunning && _sinceClouds.Elapsed.TotalSeconds < 30) return;
        _sinceClouds.Restart();
        if (await Clouds.LookAsync()) ShowCloudsAgain();
    }

    private void ShowCloudsAgain()
    {
        BuildSidebar();
        foreach (bool isLeft in new[] { true, false })
        {
            if (Tab(isLeft).IsRemote) continue;
            RenderBreadcrumbs(isLeft);
            UpdatePanelFooter(isLeft);
        }
    }

    private void AddClouds()
    {
        var clouds = Clouds.Shown.ToList();
        if (clouds.Count == 0) return;
        AddHeading(T("Clouds")).MouseRightButtonUp += (_, e) =>
        {
            e.Handled = true;
            var menu = new System.Windows.Controls.ContextMenu();
            AddMenuItem(menu, T("Add a Cloud Folder…"), () => { AddCloud(this); return Task.CompletedTask; });
            menu.IsOpen = true;
        };
        foreach (var cloud in clouds)
        {
            var row = AddRow(RowContent(IconCloud, cloud.Name), cloud.Path, TipOf(cloud), menu =>
            {
                AddMenuItem(menu, T(cloud.IsOwn ? "Remove from the Sidebar" : "Hide in the Sidebar"), () =>
                {
                    if (cloud.IsOwn) RemoveCloud(cloud);
                    else
                    {
                        HideCloud(cloud, true);
                        ShowToast(T("Hidden clouds come back in Settings."));
                    }
                    return Task.CompletedTask;
                });
                AddMenuItem(menu, T("Add a Cloud Folder…"), () => { AddCloud(this); return Task.CompletedTask; });
            });
            // The disk is asked only when somebody wants to know
            row.ToolTipOpening += (_, _) => row.ToolTip = $"{TipOf(cloud)}\n{T("Click: active panel • Alt+click: opposite panel")}";
        }

        static string TipOf(Cloud cloud) => string.Join("\n", new[] { cloud.Address, cloud.Path, T("How much is free in the account is not known."), FileSystemService.GetDriveFreeText(cloud.Path) is { Length: > 0 } free ? T("On this computer {0} are free.", free) : "" }.Where(l => l.Length > 0));
    }

    internal void HideCloud(Cloud cloud, bool isHidden)
    {
        Clouds.Hide(cloud, isHidden);
        BuildSidebar();
    }

    internal void RemoveCloud(Cloud cloud)
    {
        Clouds.Remove(cloud.Path);
        ShowCloudsAgain();
        _ = LookForCloudsAsync(isAlways: true);
    }

    /// <summary>A folder and the service that looks after it. Its name often says which one.</summary>
    internal void AddCloud(Window owner)
    {
        if (Ui.AskFolder(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) is not { } folder) return;
        var win = Ui.Dialog(owner, T("Add a Cloud Folder…").TrimEnd('…'), 420);
        string name = Bookmarks.FolderName(folder);
        var service = Ui.Choice(CloudSettings.Services.Append(name).Distinct().Select(s => (s, s)), CloudSettings.ServiceOf(name) ?? name);
        var add = Ui.Button(win, T("Add"), () => { win.DialogResult = true; }, main: true);
        win.Content = Ui.Rows(null, Ui.Text(folder), Ui.Field(T("Service:"), service), Ui.Bottom(null, Ui.Cancel(win), add));
        win.Loaded += (_, _) => service.Focus();
        if (win.ShowDialog() != true) return;
        Clouds.Add((string)service.SelectedValue, folder);
        ShowCloudsAgain();
    }
}
