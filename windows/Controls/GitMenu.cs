using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Git;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using Button = System.Windows.Controls.Button;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;

namespace MarGibFiles.Controls;

/// <summary>What opens under the branch, in the panels and in the Git window.</summary>
internal static class GitMenu
{
    public static MenuItem Item(string title, Action action, bool isOn = true)
    {
        var item = new MenuItem { Header = title, IsEnabled = isOn };
        item.Click += (_, _) => action();
        return item;
    }

    public static ContextMenu Under(UIElement target) => new() { PlacementTarget = target, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom, VerticalOffset = 4, MinWidth = 330 };

    /// <summary>In the Git window everything else is in sight already.</summary>
    public static void Show(Window owner, GitState state, UIElement target, MenuItem? undo = null)
    {
        var menu = Under(target);
        menu.Items.Add(Header(owner, state, menu));
        var branches = new MenuItem { Header = T("Branch") };
        branches.Items.Add(new MenuItem { Header = "…", IsEnabled = false });
        branches.SubmenuOpened += async (_, e) => { if (ReferenceEquals(e.OriginalSource, branches)) await FillBranchesAsync(branches, owner, state, null); };
        menu.Items.Add(branches);
        if (undo != null) menu.Items.Add(undo);
        menu.Items.Add(new Separator());
        if (state.Address.Page is { } page) menu.Items.Add(Item(T(state.Address.Kind == ServerKind.GitHub ? "Open on GitHub" : "Open the Page of the Repository"), () => GitService.OpenPage(page)));
        menu.Items.Add(Item(T("Terminal Here"), () => GitService.OpenTerminal(owner, state.Place.Root)));
        menu.IsOpen = true;
    }

    /// <summary>The latest branches, a new one, and the way to all of them.</summary>
    public static async Task FillBranchesAsync(MenuItem menu, Window owner, GitState state, Action? showAll)
    {
        if (state.Repository is not { } repository) return;
        List<GitReference> branches;
        try
        {
            var all = await Task.Run(repository.References);
            branches = all.Branches.Concat(all.Remotes).ToList();
        }
        catch (Exception ex) when (ex is GitException or IOException) { branches = new(); }
        const int most = 20;
        menu.Items.Clear();
        foreach (var branch in branches.Take(most))
        {
            var item = new MenuItem { Header = branch.Shown.Replace("_", "__"), IsChecked = branch.IsCurrent };
            item.Click += async (_, _) => { if (!branch.IsCurrent) await GitService.SwitchAsync(owner, state, branch); };
            menu.Items.Add(item);
        }
        if (menu.Items.Count > 0) menu.Items.Add(new Separator());
        menu.Items.Add(Item(T("New Branch…"), () => _ = GitService.CreateBranchAsync(owner, state)));
        if (branches.Count > most && showAll != null) menu.Items.Add(Item(T("All Branches…"), showAll));
    }

    /// <summary>Where the repository lives, how it stands, and three buttons for the server.</summary>
    public static MenuItem Header(Window owner, GitState state, ContextMenu menu)
    {
        var lines = new StackPanel { Margin = new Thickness(10, 6, 10, 4) };
        lines.Children.Add(Ui.Text(state.Address.Kind == ServerKind.OnlyHere ? state.Name : GitBadge.PlaceOf(state.Address), size: 14, bold: true));
        var status = state.Status;
        string about = T("Branch: {0}", state.BranchName);
        if (status != null) about += "   •   " + (status.IsPartial ? T("Large repository") : status.Changes.Count == 0 ? T("no changes|Git") : T("Changed files: {0}", status.Changes.Count));
        lines.Children.Add(Ui.Note(about));
        var (ahead, behind) = status?.Distance ?? (0, 0);
        if (ahead + behind > 0) lines.Children.Add(Ui.Note(string.Join("   •   ", new[] { ahead > 0 ? T("To push: {0}", ahead) : "", behind > 0 ? T("To pull: {0}", behind) : "" }.Where(x => x.Length > 0))));
        if (state.Place.Unfinished is { } unfinished) lines.Children.Add(Ui.Text(T("Git: something is not finished yet"), "AccentAmber", 12));
        if (state.Address.Kind != ServerKind.OnlyHere && GitService.Program != null)
        {
            lines.Children.Add(Ui.Note(GitBadge.LastFetch(state)));
            var buttons = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(-3, 9, -3, 2) };
            var advice = GitAdvisor.For(status, state.Place.Unfinished, true);
            bool canPush = ahead > 0 || status != null && GitAdvisor.IsNewBranch(status);
            foreach (var (title, hint, isOn, isMain, action) in new (string, string, bool, bool, Func<Task>)[]
            {
                (T("Check|Git"), T("Check the Server"), true, false, () => GitService.FetchAsync(owner, state)),
                (behind > 0 ? $"{T("Pull|Git")} {behind}" : T("Pull|Git"), T("Pull from the Server"), behind > 0, advice == GitAdvice.Pull, () => GitService.PullAsync(owner, state)),
                (ahead > 0 ? $"{T("Push|Git")} {ahead}" : T("Push|Git"), T("Push to the Server"), canPush, advice is GitAdvice.Push or GitAdvice.PushBranch, () => GitService.PushAsync(owner, state))
            })
            {
                var button = new Button { Content = title, IsEnabled = isOn, Style = (Style)owner.FindResource(isMain ? "PrimaryButton" : "ActionButton"), Margin = new Thickness(3, 0, 3, 0), Padding = new Thickness(8, 6, 8, 7), FontSize = 12.5, ToolTip = hint };
                button.Click += async (_, _) => { menu.IsOpen = false; await action(); };
                buttons.Children.Add(button);
            }
            lines.Children.Add(buttons);
            if (state.WasRefused && state.Address.Kind == ServerKind.GitHub)
            {
                var login = new Button { Content = T("Log In to GitHub…"), Style = (Style)owner.FindResource("ActionButton"), Margin = new Thickness(0, 7, 0, 0), Padding = new Thickness(8, 6, 8, 7), FontSize = 12.5 };
                login.Click += async (_, _) => { menu.IsOpen = false; await GitService.FetchAsync(owner, state); };
                lines.Children.Add(login);
            }
        }
        return Plain(lines);
    }

    /// <summary>A row without the background and the highlight of the others.</summary>
    public static MenuItem Plain(UIElement content)
    {
        var host = new FrameworkElementFactory(typeof(ContentPresenter));
        host.SetValue(ContentPresenter.ContentSourceProperty, "Header");
        return new MenuItem { Header = content, Template = new ControlTemplate(typeof(MenuItem)) { VisualTree = host }, Focusable = false, StaysOpenOnClick = true };
    }
}
