using System.Diagnostics;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using MarGibFiles.Models;
using MarGibFiles.Phone;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using ProgressBar = System.Windows.Controls.ProgressBar;

namespace MarGibFiles;

/// <summary>Panels that show something else than a folder of a disk, such as a phone.</summary>
public partial class MainWindow
{
    // ── Phones that are connected ──

    private List<PortableDevices.Device> _phones = new();
    private int _phoneLook;

    /// <summary>Phones and cameras without a letter. Windows announces every device many times, so only the last one counts.</summary>
    private async Task RefreshPhonesAsync()
    {
        int look = ++_phoneLook;
        await Task.Delay(700);
        if (look != _phoneLook) return;
        var found = await Task.Run(PortableDevices.List);
        if (look != _phoneLook) return;
        if (!found.Select(p => p.Id).SequenceEqual(_phones.Select(p => p.Id)))
        {
            foreach (var gone in Places.Phones.Where(p => p.Device.Length > 0 && found.All(f => f.Id != p.Device)).ToList()) gone.Leave();
            _phones = found;
        }
        // A phone that was only charged may share its files now, without being connected anew
        foreach (var device in found.Where(d => Places.Phones.All(p => p.Device != d.Id))) await PhoneInPanel.MeetAsync(device.Id, device.Name);
        if (look != _phoneLook) return;
        BuildSidebar();
        foreach (bool isLeft in new[] { true, false })
            if (Tab(isLeft).Place != null) await RefreshPanelAsync(isLeft);
        await PhoneTasks.ResumeAsync();
    }

    private void AddPhones()
    {
        AddHeading(T("Phones"));
        var import = MakeRow(RowContent(IconPhone, T("Photo Import")), T("Copy photos and videos…"));
        import.Click += (_, _) => ImportPhotos(null);
        SidebarStack.Children.Add(import);
        foreach (var device in _phones)
        {
            var place = Places.Phones.FirstOrDefault(p => p.Device == device.Id);
            var info = new StackPanel();
            info.Children.Add(Controls.Ui.Text(device.Name, size: 12.5));
            if (place is { Storages.Count: > 0 })
                foreach (var (name, free, total) in place.Storages.Where(s => s.Total > 0))
                {
                    var bar = new ProgressBar { Value = 100.0 * (total - free) / total, Height = 5, Margin = new Thickness(0, 3, 0, 2) };
                    System.Windows.Automation.AutomationProperties.SetName(bar, name);
                    bar.SetResourceReference(ForegroundProperty, bar.Value >= 90 ? "AccentRed" : "AccentBlue");
                    bar.SetResourceReference(BackgroundProperty, "BorderSubtle");
                    info.Children.Add(bar);
                    var left = Controls.Ui.Text((place.Storages.Count > 1 ? name + ": " : "") + T("Free {0}", FileEntryItem.FormatSpace(free)), "TextSecondary", 11);
                    info.Children.Add(left);
                }
            else info.Children.Add(Controls.Ui.Text(T("does not share its files yet"), "AccentAmber", 11));
            var dock = new DockPanel();
            var icon = RowIcon(IconPhone);
            icon.VerticalAlignment = VerticalAlignment.Top;
            dock.Children.Add(icon);
            dock.Children.Add(info);
            var row = MakeRow(dock, place != null ? T("Click: active panel • Alt+click: opposite panel") : T("Click to see how to connect the phone"));
            if (place != null) GoesTo(row, PhoneInPanel.PathOf(place.Serial), menu => AddMenuItem(menu, T("Copy photos and videos…"), () => { ImportPhotos(device.Id); return Task.CompletedTask; }));
            else row.Click += (_, _) => ImportPhotos(device.Id);
            SidebarStack.Children.Add(row);
        }
    }

    // ── Servers that are connected ──

    private void AddServers()
    {
        if (!Places.Servers.Any()) return;
        AddHeading(T("Servers"));
        foreach (var server in Places.Servers)
        {
            var dock = new DockPanel();
            var leave = new System.Windows.Controls.Button { Content = "✕", Style = (Style)FindResource("QuietButton"), Height = 18, Margin = new Thickness(0, -2, 0, -2), ToolTip = T("Disconnect") };
            System.Windows.Automation.AutomationProperties.SetName(leave, T("Disconnect") + " " + server.Title);
            leave.Click += async (_, e) => { e.Handled = true; await DisconnectAsync(server); };
            DockPanel.SetDock(leave, Dock.Right);
            dock.Children.Add(leave);
            dock.Children.Add(RowContent(IconNetwork, server.Title));
            var row = MakeRow(dock, $"{server.PathOf("/")}\n{T("Click: active panel • Alt+click: opposite panel")}");
            GoesTo(row, server.Home, menu => AddMenuItem(menu, T("Disconnect"), () => DisconnectAsync(server)));
            SidebarStack.Children.Add(row);
        }
    }

    // ── All photos and films ──

    /// <summary>What the buttons above the list of all photos and films let through; nothing chosen shows everything.</summary>
    private sealed class MediaFilter { public bool Photos, Films, Large, WithoutCopy; }
    private readonly MediaFilter _leftMedia = new(), _rightMedia = new();

    private List<FileEntryItem> OnlyMedia(bool isLeft, List<FileEntryItem> items)
    {
        var f = isLeft ? _leftMedia : _rightMedia;
        if (!PhoneInPanel.IsMedia(Tab(isLeft).Path) || !(f.Photos || f.Films || f.Large || f.WithoutCopy)) return items;
        return items.FindAll(x => x.IsParentEntry || (f.Photos == f.Films || (f.Films ? MediaKind.Video : MediaKind.Photo) == PhoneMedia.KindOf(x.Name)) && (!f.Large || x.SizeBytes > 1L << 30) && (!f.WithoutCopy || x.AttributesText.Length == 0));
    }

    private void RenderMediaBar(bool isLeft)
    {
        var bar = isLeft ? LeftMediaBar : RightMediaBar;
        bool isShown = PhoneInPanel.IsMedia(Tab(isLeft).Path);
        bar.Visibility = isShown ? Visibility.Visible : Visibility.Collapsed;
        string language = CurrentCode;
        if (!isShown || bar.Tag as string == language) return;
        bar.Tag = language;
        bar.Children.Clear();
        var f = isLeft ? _leftMedia : _rightMedia;
        void Add(string text, bool isOn, Action<bool> set)
        {
            var b = new ToggleButton { Content = text, IsChecked = isOn, Style = (Style)FindResource("SignToggle"), Focusable = false, Margin = new Thickness(0, 0, 5, 4) };
            b.Checked += (_, _) => { set(true); ApplyFilter(isLeft); UpdatePanelFooter(isLeft); };
            b.Unchecked += (_, _) => { set(false); ApplyFilter(isLeft); UpdatePanelFooter(isLeft); };
            bar.Children.Add(b);
        }
        Add(T("Photos"), f.Photos, on => f.Photos = on);
        Add(T("Videos|phone"), f.Films, on => f.Films = on);
        Add("> 1 GB", f.Large, on => f.Large = on);
        Add(T("Without a copy"), f.WithoutCopy, on => f.WithoutCopy = on);
    }

    /// <summary>A server without a connection: what was seen last stays, dimmed, with a button that connects again.</summary>
    private void ShowAway(bool isLeft, bool isAway, string why = "")
    {
        var bar = isLeft ? LeftMediaBar : RightMediaBar;
        List(isLeft).Opacity = isAway && why.Length > 0 ? 0.45 : 1;
        if (!isAway)
        {
            if (bar.Tag is not true) return;
            bar.Tag = null;
            RenderMediaBar(isLeft);
            return;
        }
        bar.Tag = true;
        bar.Children.Clear();
        if (why.Length > 0)
        {
            var text = new TextBlock { Text = T("Connection interrupted"), ToolTip = why, FontSize = 12.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 12, 4) };
            text.SetResourceReference(TextBlock.ForegroundProperty, "AccentRed");
            bar.Children.Add(text);
        }
        var again = new System.Windows.Controls.Button { Content = T("Connect again"), Style = (Style)FindResource("ActionButton"), Padding = new Thickness(12, 3, 12, 4), Margin = new Thickness(0, 0, 0, 4), FontSize = 12.5 };
        again.Click += async (_, _) => await ReloadAsync(isLeft);
        bar.Children.Add(again);
        bar.Visibility = Visibility.Visible;
    }

    // ── Copying and looking ──

    private async Task CopyFromPlaceAsync(IPlace place, List<FileEntryItem> items, bool isMove, string? to = null, CopyWish? wish = null)
    {
        if (to == null && IsFixed(OppositeTab)) { await RefuseAsync(OppositeTab); return; }
        to ??= OppositeTab.Path;
        if (place is PhoneInPanel && OppositeTab.IsRemote) { ShowToast(T("Copy through a local folder.")); return; }
        if (isMove && place.WhyNot(PlaceAction.Delete) is { } why && (place is not PhoneInPanel || !PhoneRules.ChangesPhones)) { ShowToast(why); return; }
        bool isLeft = _leftActive;
        if (place is ServerPlace) QueueBorder.Visibility = Visibility.Visible;
        try
        {
            if (await place.CopyAsync(this, items, ActiveTab.Path, to, isMove, wish) is { } job)
            {
                if (job.Errors.Count > 0) ShowErrors(job); else if (job.IsDone) TellArrived(to, items.Count, isMove);
                RemoveJobLater(job);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, place.Title, ex is PhoneException ? PhoneTexts.Reason(ex.Message) : ex.Message, "✕", "#EF4444"); }
        FileSystemService.ForgetSizesIn(to);
        await Task.WhenAll(RefreshPanelAsync(!isLeft), isMove && place is ServerPlace ? RefreshPanelAsync(isLeft) : Task.CompletedTask);
    }

    // ── Changing ──

    /// <summary>Brings files of a disk into a place. The caller holds the gate for work with files.</summary>
    private async Task SendToPlaceAsync(IPlace place, IReadOnlyList<FileEntryItem> items, string to, bool isMove, CopyWish? wish = null)
    {
        if (!await MaySendAsync(items.Select(i => i.FullPath).ToList(), to)) return;
        if (isMove && !await MayMoveAsync(items.Select(i => new TransferService.Source(i.FullPath, to, i.IsDirectory)).ToList())) return;
        QueueBorder.Visibility = Visibility.Visible;
        try
        {
            if (await place.SendAsync(this, items, to, isMove, wish) is { } job)
            {
                if (job.Errors.Count > 0) ShowErrors(job); else if (job.IsDone) TellArrived(to, items.Count, isMove);
                RemoveJobLater(job);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, place.Title, ex.Message, "✕", "#EF4444"); }
        await Task.WhenAll(RefreshPanelAsync(true), RefreshPanelAsync(false));
    }

    /// <summary>One change in the place of the active panel, and the panel shows it.</summary>
    private async Task ChangePlaceAsync(IPlace place, Func<Task> change, string? select = null)
    {
        bool isLeft = _leftActive;
        using (var work = BeginFileWork())
        {
            if (work == null) return;
            try
            {
                var changing = change();
                // A large archive is written for a while
                if (await Task.WhenAny(changing, Task.Delay(400)) != changing && TransferService.Jobs.Count > 0) QueueBorder.Visibility = Visibility.Visible;
                await changing;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(this, place.Title, ex.Message, "✕", "#EF4444"); }
            finally { if (TransferService.Jobs.Count == 0) QueueBorder.Visibility = Visibility.Collapsed; }
        }
        await RefreshPanelAsync(isLeft, focusGrid: _leftActive == isLeft, selectName: select);
    }

    private CancellationTokenSource? _fetching;

    /// <summary>Fetches a file from a place and shows it. A large one only when the user wants to wait for it.</summary>
    private async Task<string?> FetchFromPlaceAsync(Window window, IPlace place, FileEntryItem item)
    {
        if (place.AskBeforeFetching(item) is { } question && !DialogsService.ShowConfirm(window, item.Name, question, yes: T("Fetch for the preview"))) return null;
        _fetching?.Cancel();
        var cancel = _fetching = new CancellationTokenSource();
        _toastTimer.Stop();
        var progress = new Progress<(long Done, long All)>(p => { if (!cancel.IsCancellationRequested && _fetching == cancel) SayFetching(item, p.Done, p.All); });
        SayFetching(item, 0, item.SizeBytes);
        string? file = null, why = null;
        try { (_, file, why) = (await place.FetchAsync(new[] { item }, (done, all) => ((IProgress<(long, long)>)progress).Report((done, all)), cancel.Token))[0]; }
        catch (OperationCanceledException) { }
        if (_fetching != cancel) return null;
        _fetching = null;
        ToastBorder.Visibility = Visibility.Collapsed;
        if (why != null) ShowToast(why);
        if (file != null) Places.Remember(file, item);
        return file;
    }

    /// <summary>Opens a file of a server in the program that Windows has for it, and every save goes back.</summary>
    private async Task OpenFromServerAsync(Window window, ServerPlace place, FileEntryItem item, string? copy = null)
    {
        if ((copy ?? await FetchFromPlaceAsync(window, place, item)) is not { } file || await place.DraftOf(item, (_, _) => { }, default) is not { } draft) return;
        if (IsProgram(file) && !DialogsService.ShowConfirm(window, item.Name, T("This is a program from a server. Start it on this computer?"), isDanger: true, yes: T("Start"), enterCancels: true)) return;
        draft.Watch();
        OpenWithWindows(file, window);
    }

    /// <summary>F4 in the preview of a file that is not on this computer.</summary>
    internal async void EditReal(Window owner, FileEntryItem item)
    {
        if (Places.Of(item.FullPath) is { } place) await ChangePlaceAsync(place, () => place.EditAsync(owner, item, ShowToast), item.Name);
    }

    /// <summary>Opens such a file in its program. Where a change cannot go back, Windows lets nobody save it in the copy.</summary>
    internal async void OpenReal(Window window, FileEntryItem item, string copy)
    {
        try
        {
            var place = Places.Of(item.FullPath);
            if (place is ServerPlace { IsServer: true } server) { await OpenFromServerAsync(window, server, item, copy); return; }
            if (place is ArchivePlace && IsProgram(item.Name)) { DialogsService.ShowInfo(window, item.Name, T("A program in an archive is not started. Unpack it first."), "⚠", "#F59E0B"); return; }
            File.SetAttributes(copy, File.GetAttributes(copy) | FileAttributes.ReadOnly);
            OpenWithWindows(copy, window);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { DialogsService.ShowInfo(window, item.Name, ex.Message, "✕", "#EF4444"); }
    }

    /// <summary>A file was saved on its server, from the editor or from another program.</summary>
    private void OnDraftSent(ServerDraft draft)
    {
        ShowToast(T("Saved on the server: {0}", draft.Name));
        foreach (bool isLeft in new[] { true, false })
            if (Tab(isLeft).Place == draft.Place && draft.Place.Above(draft.Address)?.Path.TrimEnd('/') == Tab(isLeft).Path.TrimEnd('/')) _ = RefreshPanelAsync(isLeft);
    }

    private void SayFetching(FileEntryItem item, long done, long all)
    {
        TxtToast.Text = $"{T("Fetching {0}…", item.Name)}  {(all > 0 ? done * 100 / all : 0)}%   Esc";
        ToastBorder.Visibility = Visibility.Visible;
    }

    private bool StopFetching()
    {
        if (_fetching == null) return false;
        _fetching.Cancel();
        _fetching = null;
        ToastBorder.Visibility = Visibility.Collapsed;
        return true;
    }
}
