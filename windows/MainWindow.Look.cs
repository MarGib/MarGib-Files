using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using MarGibFiles.Controls;
using MarGibFiles.Models;
using MarGibFiles.Services;

namespace MarGibFiles;

/// <summary>The preview, and what it asks of the panels.</summary>
public partial class MainWindow : IPreviewHost
{
    private event Action? FolderShown;
    event Action? IPreviewHost.FolderShown { add => FolderShown += value; remove => FolderShown -= value; }

    /// <summary>The window in which the user works now: this one, or a preview above it.</summary>
    private Window Front => System.Windows.Application.Current.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive) ?? this;

    private async void BtnQuickLook_Click(object sender, RoutedEventArgs e) => await LookAsync();

    private async Task LookAsync()
    {
        var (isLeft, grid, place) = (_leftActive, ActiveGrid, ActiveTab.Place);
        if (grid.SelectedItem is not { IsParentEntry: false } item || place != null && item.IsDirectory) return;
        var view = View(isLeft);
        string key = view.Key;
        IReadOnlyList<FileEntryItem> All() => isLeft ? _leftItems : _rightItems;
        var files = item.IsDirectory ? null : new PreviewFiles
        {
            Folder = ActiveTab.Path, IsFlat = view.IsFlat || view.IsResults, Rows = grid.Items, All = All(), Selected = GetSelectedItems(grid), Current = item,
            PointTo = entry => { if (view.Key == key) grid.PointTo(entry.Path); },
            Now = () => view.Key == key ? (grid.Items, All()) : null
        };
        if (await ((IPreviewHost)this).FetchAsync(this, item) is { } path) QuickLookWindow.Show(this, path, files: files, host: this);
    }

    Task<string?> IPreviewHost.FetchAsync(Window window, FileEntryItem item) => Places.Of(item.FullPath) is { } place ? FetchFromPlaceAsync(window, place, item) : Task.FromResult<string?>(item.FullPath);

    string? IPreviewHost.OtherFolder => OppositeTab.Place == null ? OppositeTab.Path : null;
    bool IPreviewHost.AsksBeforeTrash => _confirmDelete;

    async Task<TransferJob?> IPreviewHost.CarryAsync(List<string> files, string folder, bool isMove)
    {
        var job = await RunTransferAsync(files.ConvertAll(f => new TransferService.Source(f, Path.Combine(folder, Path.GetFileName(f)), isDirectory: false)), folder, isMove);
        await ((IPreviewHost)this).RefreshAsync();
        return job;
    }

    Task IPreviewHost.RefreshAsync() => Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
}
