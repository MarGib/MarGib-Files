using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using MarGibFiles.Git;
using MarGibFiles.Phone;
using MarGibFiles.Services;
using static MarGibFiles.Services.LocalizationService;
using TextBox = System.Windows.Controls.TextBox;

namespace MarGibFiles.Controls;

/// <summary>Bringing a repository from a server, or beginning one in a folder.</summary>
internal static class CloneWindow
{
    /// <param name="folder">Where it is offered to go.</param>
    /// <returns>The folder to show, or null, and whether it came from a server.</returns>
    public static async Task<(string? Folder, bool IsCloned)> ShowAsync(Window owner, string folder)
    {
        if (GitService.Program is not { } program) { GitService.ShowInstall(owner); return default; }
        (string Address, string Folder)? wanted = null;
        string? begun = null;

        var win = Ui.Dialog(owner, T("Clone Repository"), 580);
        TextBox address = Ui.Input(), into = Ui.Input(folder), name = Ui.Input();
        var problem = Ui.Text("", "AccentRed");
        problem.Margin = new Thickness(0, 12, 0, 0);
        void Say(string text, TextBox field) { problem.Text = text; field.Focus(); }

        // The name follows the address until somebody writes another one
        bool follows = true, isOurs = false;
        address.TextChanged += (_, _) =>
        {
            problem.Text = "";
            if (!follows) return;
            isOurs = true;
            var (url, refusal) = GitClone.AddressIn(address.Text);
            name.Text = refusal == GitRefusal.None ? GitClone.NameOf(url) : "";
            isOurs = false;
        };
        name.TextChanged += (_, _) => { if (!isOurs) follows = name.Text.Length == 0; };

        string? Folder()
        {
            string path = into.Text.Trim();
            try { if (path.Length > 2 && Path.IsPathRooted(path) && Path.GetFullPath(path) is var full && Directory.Exists(full)) return full; }
            catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { }
            Say(T("This folder is not there now."), into);
            return null;
        }
        var clone = Ui.Button(win, T("Clone"), () =>
        {
            var (url, refusal) = GitClone.AddressIn(address.Text);
            string title = name.Text.Trim();
            if (refusal == GitRefusal.Password) Say(T("Take the password out of the address. Git would keep it in a file that anybody can read, and asks for it by itself."), address);
            else if (refusal != GitRefusal.None) Say(T("Enter an address that begins with https:// or ssh://, or like git@server:path."), address);
            else if (title.Length == 0 || title is "." or ".." || PhonePlace.SafeName(title) != title) Say(T("Enter a name."), name);
            else if (Folder() is { } place)
            {
                string to = Path.Combine(place, title);
                if (Directory.Exists(to) || File.Exists(to)) { Say(T("“{0}” already exists.", title), name); return; }
                wanted = (url, to);
                win.Close();
            }
        }, main: true);
        var create = Ui.Button(win, T("Create Here"), () => { if ((begun = Folder()) != null) win.Close(); });
        create.VerticalAlignment = VerticalAlignment.Center;
        var choose = Ui.Button(win, T("Choose…"), () => { if (Ui.AskFolder(into.Text) is { } chosen) into.Text = chosen; });

        var place = new DockPanel();
        DockPanel.SetDock(choose, Dock.Right);
        place.Children.Add(choose);
        place.Children.Add(into);
        System.Windows.Automation.AutomationProperties.SetName(into, T("Into Folder"));
        var or = new DockPanel { Margin = new Thickness(0, 14, 0, 0) };
        DockPanel.SetDock(create, Dock.Right);
        or.Children.Add(create);
        var words = Ui.Note(T("Or begin a new repository in this folder, with the files that are in it."));
        words.VerticalAlignment = VerticalAlignment.Center;
        or.Children.Add(words);
        var line = new Border { Height = 1, Margin = new Thickness(0, 16, 0, 0) };
        line.SetResourceReference(Border.BackgroundProperty, "BorderSubtle");
        win.Content = Ui.Rows(null, Ui.Field(T("Address"), Ui.Hinted(address, "https://github.com/…"), top: 0), Ui.Field(T("Into Folder"), place), Ui.Field(T("Name"), name), problem, Ui.Bottom(null, Ui.Cancel(win), clone), line, or);
        System.Windows.Automation.AutomationProperties.SetName(address, T("Address"));
        win.Loaded += (_, _) =>
        {
            address.Focus();
            // What was copied on the page of the repository is what is wanted
            try { if (System.Windows.Clipboard.ContainsText() && System.Windows.Clipboard.GetText() is { Length: < 2000 } text && GitClone.IsLikely(text)) address.Text = GitClone.AddressIn(text).Address; }
            catch (System.Runtime.InteropServices.ExternalException) { } // another program holds the clipboard
            address.SelectAll();
        };
        win.ShowDialog();

        if (begun != null) return (await BeginAsync(owner, program, begun), false);
        if (wanted is not var (from, to)) return default;
        var state = GitState.Outside(Path.GetDirectoryName(to)!, from);
        return await GitService.WorkAsync(owner, state, (_, cancel, tell) => GitClone.Clone(program, from, to, cancel, tell), T("Cloning…")) ? (to, true) : default;
    }

    private static async Task<string?> BeginAsync(Window owner, GitProgram program, string folder)
    {
        string? above = null;
        bool isDone = await GitService.WorkAsync(owner, GitState.Outside(folder, ""), (_, _, _) =>
        {
            above = GitPlace.Find(folder)?.Root;
            if (above == null) GitClone.Create(program, folder);
        });
        if (above != null) DialogsService.ShowInfo(owner, T("New Repository"), T("This folder already belongs to a repository: {0}", above));
        return isDone && above == null ? folder : null;
    }

    /// <summary>They come from addresses that the authors of the repository have written, so they wait for a yes.</summary>
    /// <returns>Whether they were brought.</returns>
    public static async Task<bool> OfferSubmodulesAsync(Window owner, GitState state)
    {
        if (state.Repository is not { WantsSubmodules: true } repository) return false;
        string text = T("This repository uses others inside of it (submodules). They can be brought from their servers too.");
        if (!repository.IsSafeForSubmodules) text += "\n\n" + T("This version of Git had a known hole in this: a hostile repository could write outside of its folder. Bring them only from people you trust, and install the newest Git first.");
        return DialogsService.ShowConfirm(owner, T("Submodules"), text, yes: T("Bring Them")) && await GitService.WorkAsync(owner, state, (r, cancel, tell) => r.GetSubmodules(cancel, tell), T("Cloning…"));
    }
}
