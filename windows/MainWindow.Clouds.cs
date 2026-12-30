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
        var without = Clouds.WithoutFolder.ToList();
        if (clouds.Count + without.Count == 0) return;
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
                AddMenuItem(menu, T("Copy a Folder Here Regularly…"), () => { NewBackup(cloud.Path); return Task.CompletedTask; });
            });
            // The disk is asked only when somebody wants to know
            row.ToolTipOpening += (_, _) => row.ToolTip = $"{TipOf(cloud)}\n{T("Click: active panel • Alt+click: opposite panel")}";
        }

        foreach (var cloud in without)
        {
            string tip = T("The program of {0} is installed, but it does not tell where its folder is. Click and choose the folder.", cloud.Service);
            var row = MakeRow(RowContent(IconCloud, cloud.Service + "…"), tip, cloud.Service);
            row.Opacity = 0.7;
            row.Click += (_, _) => AddCloud(this, cloud.Service);
            var menu = new System.Windows.Controls.ContextMenu();
            AddMenuItem(menu, T("Add a Cloud Folder…"), () => { AddCloud(this, cloud.Service); return Task.CompletedTask; });
            AddMenuItem(menu, T("Hide in the Sidebar"), () => { HideCloud(cloud, true); return Task.CompletedTask; });
            row.ContextMenu = menu;
            _sidebarRows.Add((row, ""));
            SidebarStack.Children.Add(row);
        }

        static string TipOf(Cloud cloud) => Clouds.FreeInAccount(cloud) is { } room ? cloud.Path + "\n" + T("Free in the account: {0}", FileEntryItem.FormatSpace(room))
            : string.Join("\n", new[] { cloud.Address, cloud.Path, T("How much is free in the account is not known."), FileSystemService.GetDriveFreeText(cloud.Path) is { Length: > 0 } free ? T("On this computer {0} are free.", free) : "" }.Where(l => l.Length > 0));
    }

    /// <summary>Only a cloud that tells Windows about its files can keep them in the account alone.</summary>
    private void AddCloudItems(System.Windows.Controls.ContextMenu menu, bool isLeft)
    {
        if (Tab(isLeft).IsRemote || Clouds.Of(Tab(isLeft).Path) is not { } cloud || !Backups.BackupDisk.Tells(cloud.Path)) return;
        menu.Items.Add(new System.Windows.Controls.Separator());
        AddMenuItem(menu, T("Always Keep on This Computer"), () => KeepAsync(isHere: true));
        AddMenuItem(menu, T("Free Up Space on This Computer"), () => KeepAsync(isHere: false));

        async Task KeepAsync(bool isHere)
        {
            var items = GetSelectedItems(List(isLeft));
            int failed = await Task.Run(() => items.Sum(i => Backups.BackupDisk.KeepAll(i.FullPath, i.IsDirectory, isHere)));
            ShowToast(failed > 0 ? T("It did not work for {0}.", failed.ToString("N0")) : T(isHere ? "{0} will bring the files here." : "{0} will leave the files only in the account.", cloud.Service));
        }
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
    /// <param name="service">When it is known already.</param>
    internal void AddCloud(Window owner, string? service = null)
    {
        if (Ui.AskFolder(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) is not { } folder) return;
        var win = Ui.Dialog(owner, T("Add a Cloud Folder…").TrimEnd('…'), 420);
        string name = Bookmarks.FolderName(folder);
        var choice = Ui.Choice(CloudSettings.Services.Append(name).Distinct().Select(s => (s, s)), service ?? CloudSettings.ServiceOf(name) ?? name);
        var add = Ui.Button(win, T("Add"), () => { win.DialogResult = true; }, main: true);
        win.Content = Ui.Rows(null, Ui.Text(folder), Ui.Field(T("Service:"), choice), Ui.Bottom(null, Ui.Cancel(win), add));
        win.Loaded += (_, _) => choice.Focus();
        if (win.ShowDialog() != true) return;
        Clouds.Add((string)choice.SelectedValue, folder);
        ShowCloudsAgain();
    }
}
