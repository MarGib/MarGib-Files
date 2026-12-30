using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Input;
using MarGibFiles.Controls;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;

namespace MarGibFiles;

/// <summary>For those who come from Total Commander: its keys, and its folders and servers.</summary>
public partial class MainWindow
{
    private bool _commanderKeys, _isCommanderAsked;

    internal bool HasCommanderKeys => _commanderKeys;

    /// <summary>The key that opens the preview now.</summary>
    private string LookKey => ShowKeys(_commands[_commanderKeys ? "view" : "quickLook"].KeyText);

    /// <summary>Only three keys differ, so the rest of the program and its manual stay true for everybody.</summary>
    private void SetCommanderKeys(bool isOn)
    {
        _commanderKeys = isOn;
        foreach (var (key, own, other) in new[] { ("Ctrl+D", "duplicate", "bookmarks"), ("Ctrl+L", "editPath", "folderSizes"), ("Space", "quickLook", "mark") })
        {
            SetKeys(own, isOn ? "" : key);
            SetKeys(other, isOn ? key : "");
        }

        void SetKeys(string id, string keys)
        {
            var command = _commands[id];
            command.AllKeys = keys.Length == 0 ? Array.Empty<string>() : new[] { keys };
            command.Gestures = command.AllKeys.Select(ParseKeys).ToArray();
        }
    }

    internal void UseCommanderKeys(bool isOn) => ApplySetup(ReadSetup() with { CommanderKeys = isOn });

    /// <summary>Marks the row under the cursor without going down, and tells how big a folder is.</summary>
    private async Task MarkAndStayAsync()
    {
        if (ActiveGrid.SelectedIndex < 0) return;
        bool isLeft = _leftActive;
        var item = ActiveGrid.Items[ActiveGrid.SelectedIndex];
        ActiveGrid.Toggle(0);
        if (!item.IsDirectory || item.IsParentEntry || item.SizeBytes > 0 || !IsOnDiskOrServer(ActiveTab)) return;
        var stop = View(isLeft).Sizes = new CancellationTokenSource();
        try { await FileSystemService.CalculateFolderSizesAsync(new[] { item }, stop.Token, () => Dispatcher.BeginInvoke(new Action(() => List(isLeft).Refresh())), force: true); }
        catch (OperationCanceledException) { return; }
        catch (Win32Exception ex) { ShowToast(ex.Message); return; }
        List(isLeft).Refresh();
        UpdatePanelFooter(isLeft);
    }

    /// <summary>Once, when Total Commander has settings here. Never over another window: then at the next start.</summary>
    private async Task OfferCommanderAsync()
    {
        if (_isCommanderAsked || !await Task.Run(CommanderWindow.HasSettings)) return;
        await Task.Delay(1500);
        if (OwnedWindows.Count > 0 || !IsActive || _isCommanderAsked) return;
        _isCommanderAsked = true;
        SavePreferences();
        CommanderWindow.Show(this);
    }

    /// <summary>After bookmarks or servers have changed elsewhere.</summary>
    internal void ShowPlacesAgain()
    {
        BuildSidebar();
        UpdateNavButtons(true, Tab(true));
        UpdateNavButtons(false, Tab(false));
    }
}
